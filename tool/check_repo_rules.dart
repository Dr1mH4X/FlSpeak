import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// 仓库结构、安全边界、界面约束、CI 版本一致性与文档完整性的静态检查门禁。
void main(List<String> arguments) {
  final root = Directory(arguments.isEmpty ? '.' : arguments.first);
  final violations = scanRepository(root);
  if (violations.isEmpty) {
    stdout.writeln('repo rules check passed');
    return;
  }
  for (final violation in violations) {
    stderr.writeln(violation);
  }
  stderr.writeln('${violations.length} repo rule violation(s) found');
  exitCode = 1;
}

class RuleViolation {
  const RuleViolation(this.path, this.line, this.rule, this.detail);

  final String path;
  final int line;
  final String rule;
  final String detail;

  @override
  String toString() => '$path:$line: [$rule] $detail';
}

List<RuleViolation> scanRepository(Directory root) {
  final violations = <RuleViolation>[
    ...checkRustBoundaries(root),
    ...checkDartRules(root),
    ...checkTestL10nRules(root),
    ...checkArbKeyParity(root),
    ...checkNoticeCenterNoPeriods(root),
    ...checkPlatformSecurity(root),
    ...checkCiVersionConsistency(root),
    ...checkAppVersionConsistency(root),
    ...checkMarkdownIntegrity(root),
  ];
  final unique = <String, RuleViolation>{};
  for (final v in violations) {
    unique.putIfAbsent(v.toString(), () => v);
  }
  return unique.values.toList();
}

String _posix(String path) => path.replaceAll(r'\', '/');

String _relPosix(String fullPath, String rootPath) =>
    _posix(p.relative(fullPath, from: rootPath));

// ── 1. Rust crate dependency & ownership boundaries ─────────────────────────

List<RuleViolation> checkRustBoundaries(Directory root) {
  final violations = <RuleViolation>[];

  void forbidDeps(String relPath, Set<String> forbidden, String rule) {
    final file = File(p.join(root.path, relPath));
    if (!file.existsSync()) return;
    final deps = _parseCargoDeps(file.readAsStringSync());
    for (final entry in deps) {
      if (forbidden.contains(entry.name)) {
        violations.add(
          RuleViolation(
            relPath,
            entry.line,
            rule,
            'forbidden crate dependency "${entry.name}"',
          ),
        );
      }
    }
  }

  forbidDeps('core/server/Cargo.toml', const {
    'tokio',
    'tsclient-rs',
    'reqwest',
    'hickory-resolver',
    'proto',
    'session',
    'audio',
    'df3-weights',
  }, 'rust-server-pure');
  forbidDeps('core/audio/Cargo.toml', const {
    'server',
    'proto',
    'session',
    'tsclient-rs',
    'tokio',
    'reqwest',
  }, 'rust-audio-isolated');
  forbidDeps('core/proto/Cargo.toml', const {
    'session',
    'audio',
    'df3-weights',
  }, 'rust-proto-direction');
  forbidDeps('core/session/Cargo.toml', const {
    'df3-weights',
  }, 'rust-df3-weights-audio-only');
  forbidDeps('plugins/flspeak_ffi/rust/Cargo.toml', const {
    'tsclient-rs',
  }, 'rust-ffi-no-tsclient');
  forbidDeps('plugins/flspeak_ffi/rust/Cargo.toml', const {
    'df3-weights',
  }, 'rust-df3-weights-audio-only');

  // core/df3-weights must stay a zero-dependency embedded weights crate.
  final df3Cargo = File(p.join(root.path, 'core/df3-weights/Cargo.toml'));
  if (df3Cargo.existsSync()) {
    for (final entry in _parseCargoDeps(df3Cargo.readAsStringSync())) {
      violations.add(
        RuleViolation(
          'core/df3-weights/Cargo.toml',
          entry.line,
          'rust-df3-weights-pure',
          'df3-weights must stay a zero-dependency crate; found "${entry.name}"',
        ),
      );
    }
  }

  // FFI hand-written Rust must not reference tsclient_rs or call unwrap().
  final ffiSrc = Directory(
    p.join(root.path, 'plugins', 'flspeak_ffi', 'rust', 'src'),
  );
  if (ffiSrc.existsSync()) {
    for (final file in _filesWithExtension(ffiSrc, '.rs')) {
      final rel = _relPosix(file.path, root.path);
      if (rel.endsWith('frb_generated.rs')) continue;
      violations.addAll(scanRustFfiFile(rel, file.readAsStringSync()));
    }
  }

  // core/audio must log only through its static-literal logging macros.
  final audioSrc = Directory(p.join(root.path, 'core', 'audio', 'src'));
  if (audioSrc.existsSync()) {
    for (final file in _filesWithExtension(audioSrc, '.rs')) {
      final rel = _relPosix(file.path, root.path);
      if (rel == 'core/audio/src/logging.rs') continue;
      final source = file.readAsStringSync();
      final stripped = _stripComments(source, isDart: false);
      for (final match in RegExp(r'\btracing::').allMatches(stripped)) {
        violations.add(
          RuleViolation(
            rel,
            _lineAt(source, match.start),
            'rust-audio-static-logging',
            'use core/audio log_*! static literal macros instead of tracing::',
          ),
        );
      }
    }
  }

  // core/session/src/logging.rs must stay non-blocking lossy and named backend.
  final sessionLog = File(
    p.join(root.path, 'core', 'session', 'src', 'logging.rs'),
  );
  if (sessionLog.existsSync()) {
    const rel = 'core/session/src/logging.rs';
    final source = _stripComments(sessionLog.readAsStringSync(), isDart: false);
    if (!source.contains('.lossy(true)')) {
      violations.add(
        const RuleViolation(
          rel,
          1,
          'rust-logging-lossy',
          'NonBlockingBuilder must keep .lossy(true)',
        ),
      );
    }
    if (!source.contains('.filename_prefix("backend")')) {
      violations.add(
        const RuleViolation(
          rel,
          1,
          'rust-logging-naming',
          'backend log files must use filename_prefix("backend")',
        ),
      );
    }
  }

  violations.addAll(checkTsclientDepAlignment(root));

  return violations;
}

/// Checks Cargo.lock for direct dependencies shared between workspace crates
/// and `tsclient-rs` that resolved to different versions when no third-party
/// crate forces the workspace version (unavoidable transitive duplicates pass).
List<RuleViolation> checkTsclientDepAlignment(Directory root) {
  final lockFile = File(p.join(root.path, 'Cargo.lock'));
  if (!lockFile.existsSync()) return const [];

  final packages = _parseCargoLockPackages(lockFile.readAsStringSync());
  final tsPackages = packages.where((pkg) => pkg.name == 'tsclient-rs');
  if (tsPackages.isEmpty) return const [];

  final rootCargo = File(p.join(root.path, 'Cargo.toml'));
  final workspaceCrates = rootCargo.existsSync()
      ? _collectWorkspaceCrateNames(root.path, rootCargo.readAsStringSync())
      : const <String>{};

  final versionsByName = <String, Set<String>>{};
  for (final pkg in packages) {
    versionsByName.putIfAbsent(pkg.name, () => <String>{}).add(pkg.version);
  }

  (String, String)? resolveDep(String raw) {
    final parts = raw.trim().split(RegExp(r'\s+'));
    if (parts.isEmpty || parts.first.isEmpty) return null;
    final name = parts.first;
    if (parts.length >= 2 && !parts[1].startsWith('(')) {
      return (name, parts[1]);
    }
    final versions = versionsByName[name];
    if (versions != null && versions.length == 1) {
      return (name, versions.single);
    }
    return null;
  }

  final tsDirectDeps = <String, Set<String>>{};
  for (final pkg in tsPackages) {
    for (final raw in pkg.dependencies) {
      final resolved = resolveDep(raw);
      if (resolved == null) continue;
      tsDirectDeps.putIfAbsent(resolved.$1, () => <String>{}).add(resolved.$2);
    }
  }

  bool isWorkspaceMember(_LockPackage pkg) =>
      !pkg.hasSource &&
      pkg.name != 'tsclient-rs' &&
      (workspaceCrates.isEmpty || workspaceCrates.contains(pkg.name));

  final forcedByThirdParty = <String>{};
  for (final pkg in packages) {
    if (pkg.name == 'tsclient-rs' || isWorkspaceMember(pkg)) continue;
    for (final raw in pkg.dependencies) {
      final resolved = resolveDep(raw);
      if (resolved == null) continue;
      forcedByThirdParty.add('${resolved.$1}@${resolved.$2}');
    }
  }

  final violations = <RuleViolation>[];
  for (final pkg in packages) {
    if (!isWorkspaceMember(pkg)) continue;
    for (final raw in pkg.dependencies) {
      final resolved = resolveDep(raw);
      if (resolved == null) continue;
      final depName = resolved.$1;
      final memberVersion = resolved.$2;
      final tsVersions = tsDirectDeps[depName];
      if (tsVersions == null || tsVersions.contains(memberVersion)) continue;
      if (forcedByThirdParty.contains('$depName@$memberVersion')) continue;
      final expected = (tsVersions.toList()..sort()).join(', ');
      violations.add(
        RuleViolation(
          'Cargo.lock',
          pkg.line,
          'rust-tsclient-dep-align',
          'workspace crate "${pkg.name}" depends on "$depName $memberVersion" while tsclient-rs uses "$expected" and no third-party crate requires "$depName $memberVersion"',
        ),
      );
    }
  }

  return violations;
}

class _LockPackage {
  const _LockPackage({
    required this.name,
    required this.version,
    required this.hasSource,
    required this.dependencies,
    required this.line,
  });

  final String name;
  final String version;
  final bool hasSource;
  final List<String> dependencies;
  final int line;
}

List<_LockPackage> _parseCargoLockPackages(String lockContent) {
  final packages = <_LockPackage>[];
  final lines = lockContent.split('\n');
  var i = 0;
  while (i < lines.length) {
    if (lines[i].trim() != '[[package]]') {
      i++;
      continue;
    }
    var end = i + 1;
    while (end < lines.length && !lines[end].trim().startsWith('[')) {
      end++;
    }
    String? name;
    String? version;
    var hasSource = false;
    final deps = <String>[];
    var inDeps = false;
    final quoted = RegExp(r'"([^"]+)"');
    for (var j = i + 1; j < end; j++) {
      final trimmed = lines[j].trim();
      if (inDeps) {
        final closeIdx = trimmed.indexOf(']');
        final slice = closeIdx >= 0 ? trimmed.substring(0, closeIdx) : trimmed;
        for (final match in quoted.allMatches(slice)) {
          deps.add(match.group(1)!);
        }
        if (closeIdx >= 0) inDeps = false;
        continue;
      }
      final nameMatch = RegExp(r'^name\s*=\s*"([^"]+)"$').firstMatch(trimmed);
      if (nameMatch != null) {
        name = nameMatch.group(1);
      } else if (trimmed.startsWith('source') && trimmed.contains('=')) {
        hasSource = true;
      } else if (RegExp(r'^dependencies\s*=\s*\[').hasMatch(trimmed)) {
        final rest = trimmed.substring(trimmed.indexOf('[') + 1);
        final closeIdx = rest.indexOf(']');
        final slice = closeIdx >= 0 ? rest.substring(0, closeIdx) : rest;
        for (final match in quoted.allMatches(slice)) {
          deps.add(match.group(1)!);
        }
        inDeps = closeIdx < 0;
      } else {
        final verMatch = RegExp(r'^version\s*=\s*"([^"]+)"$')
            .firstMatch(trimmed);
        if (verMatch != null) {
          version = verMatch.group(1);
        }
      }
    }
    if (name != null && version != null) {
      packages.add(
        _LockPackage(
          name: name,
          version: version,
          hasSource: hasSource,
          dependencies: deps,
          line: i + 1,
        ),
      );
    }
    i = end;
  }
  return packages;
}

List<RuleViolation> scanRustFfiFile(String rawRel, String source) {
  final rel = _posix(rawRel);
  final violations = <RuleViolation>[];
  final prod = _stripRustTests(_stripComments(source, isDart: false));
  for (final match in RegExp(r'\btsclient_rs\b').allMatches(prod)) {
    violations.add(
      RuleViolation(
        rel,
        _lineAt(source, match.start),
        'rust-ffi-no-tsclient',
        'FFI layer must not reference tsclient_rs directly',
      ),
    );
  }
  for (final match in RegExp(r'\.unwrap\s*\(').allMatches(prod)) {
    violations.add(
      RuleViolation(
        rel,
        _lineAt(source, match.start),
        'rust-no-unwrap',
        'production Rust code must not call .unwrap()',
      ),
    );
  }
  return violations;
}

class _CargoDep {
  const _CargoDep(this.name, this.line);
  final String name;
  final int line;
}

List<_CargoDep> _parseCargoDeps(String toml) {
  final deps = <_CargoDep>[];
  var inDepsSection = false;
  final lines = toml.split('\n');
  for (var i = 0; i < lines.length; i++) {
    final raw = lines[i].split('#').first.trim();
    if (raw.isEmpty) continue;
    if (raw.startsWith('[')) {
      inDepsSection =
          raw == '[dependencies]' ||
          raw == '[dev-dependencies]' ||
          raw == '[build-dependencies]' ||
          raw.endsWith('.dependencies]') ||
          raw.endsWith('.dev-dependencies]') ||
          raw.endsWith('.build-dependencies]');
      continue;
    }
    if (!inDepsSection) continue;
    final eq = raw.indexOf('=');
    if (eq <= 0) continue;
    final key = raw.substring(0, eq).trim().split('.').first;
    if (key.isNotEmpty) {
      deps.add(_CargoDep(key, i + 1));
    }
  }
  return deps;
}

// ── 2. Flutter / Dart UI, timing & logging rules ────────────────────────────

List<RuleViolation> checkDartRules(Directory root) {
  final violations = <RuleViolation>[];
  final libDir = Directory(p.join(root.path, 'lib'));
  if (!libDir.existsSync()) return violations;

  for (final file in _filesWithExtension(libDir, '.dart')) {
    final rel = _relPosix(file.path, root.path);
    if (rel.startsWith('lib/l10n/')) continue;
    violations.addAll(scanDartFile(rel, file.readAsStringSync()));
  }
  return violations;
}

List<RuleViolation> scanDartFile(String rawRel, String source) {
  final rel = _posix(rawRel);
  final violations = <RuleViolation>[];
  final stripped = _stripComments(source, isDart: true);
  final codeOnly = _maskStringLiterals(stripped, isDart: true);
  final isVendoredScaffold = rel.startsWith('lib/widgets/scaffold/');

  void checkPattern(
    RegExp pattern,
    String rule,
    String detail, {
    bool scanStrings = false,
  }) {
    final haystack = scanStrings ? stripped : codeOnly;
    for (final match in pattern.allMatches(haystack)) {
      violations.add(
        RuleViolation(rel, _lineAt(source, match.start), rule, detail),
      );
    }
  }

  if (!isVendoredScaffold) {
    checkPattern(
      RegExp(r'\bTooltip\s*\(|\btooltip\s*:'),
      'dart-no-tooltip',
      'tooltips are forbidden in Flutter UI; provide semanticLabel or Semantics instead',
    );
  }

  checkPattern(
    RegExp(r'\bSnackBar\b|\bshowSnackBar\b'),
    'dart-no-snackbar',
    'use NoticeCenter / BannerHost instead of SnackBar',
  );

  checkPattern(
    RegExp(r'''import\s+['"]package:flutter/material\.dart['"]'''),
    'dart-no-flutter-material-import',
    'import package:material_ui/material_ui.dart and lib/widgets/prism.dart instead of package:flutter/material.dart',
    scanStrings: true,
  );

  final allowArcCorners =
      rel == 'lib/widgets/window_header.dart' ||
      rel == 'lib/widgets/prism.dart';
  if (!allowArcCorners) {
    checkPattern(
      RegExp(r'\bClipRRect\s*\(|\bRoundedRectangleBorder\s*\('),
      'dart-no-arc-corners',
      'use continuous superellipse primitives (AppShape / RoundedSuperellipseBorder / ClipRSuperellipse)',
    );
    for (final offset in _findBoxDecorationWithBorderRadius(codeOnly)) {
      violations.add(
        RuleViolation(
          rel,
          _lineAt(source, offset),
          'dart-no-arc-corners',
          'use ShapeDecoration with RoundedSuperellipseBorder instead of BoxDecoration(borderRadius: ...)',
        ),
      );
    }
  }

  checkPattern(
    RegExp(
      r'\bFuture(?:<[^>]*>)?\.delayed\s*\(|\bscheduleMicrotask\s*\(|\bFuture(?:<[^>]*>)?\.microtask\s*\(|\bPriority\.idle\b',
    ),
    'dart-no-timing-hacks',
    'do not rely on Future.delayed, microtasks, or Priority.idle for ordering',
  );

  if (rel != 'lib/core/platform/android_app_lifecycle.dart') {
    checkPattern(
      RegExp(
        r'\bdefaultTargetPlatform\s*(?:==|!=)\s*TargetPlatform\.android\b',
      ),
      'dart-no-raw-android-platform-check',
      'use isAndroidPlatform() from lib/core/platform/android_app_lifecycle.dart instead of raw defaultTargetPlatform checks',
    );
  }

  if (rel != 'lib/core/platform/android_app_lifecycle.dart' &&
      rel != 'lib/main.dart') {
    checkPattern(
      RegExp(r'\bSystemChrome\.setEnabledSystemUIMode\s*\('),
      'dart-no-direct-system-ui-mode',
      'route SystemChrome.setEnabledSystemUIMode through AndroidAppLifecycleGateway.setImmersiveSystemUi',
    );
  }

  if (rel == 'lib/core/providers.dart' ||
      rel.startsWith('lib/core/providers/')) {
    checkPattern(
      RegExp(r'\b(?:logDebug|logInfo|logWarn|logError)\s*\('),
      'dart-session-controller-no-logging',
      'SessionController must not log backend domain state; Rust core/session is the single source of truth',
    );
  }

  return violations;
}

List<int> _findBoxDecorationWithBorderRadius(String codeOnly) {
  final hits = <int>[];
  final boxDecPattern = RegExp(r'\bBoxDecoration\s*\(');
  final borderRadiusPattern = RegExp(r'\bborderRadius\s*:');
  for (final match in boxDecPattern.allMatches(codeOnly)) {
    final openParen = match.end - 1;
    var depth = 0;
    var i = openParen;
    var found = false;
    while (i < codeOnly.length) {
      final ch = codeOnly[i];
      if (ch == '(') {
        depth++;
      } else if (ch == ')') {
        depth--;
        if (depth == 0) break;
      } else if (depth == 1 && ch == 'b') {
        final sub = borderRadiusPattern.matchAsPrefix(codeOnly, i);
        if (sub != null &&
            (i == 0 || !_isIdentChar(codeOnly.codeUnitAt(i - 1)))) {
          found = true;
          break;
        }
      }
      i++;
    }
    if (found) hits.add(match.start);
  }
  return hits;
}

// ── 3b. Test localization copy-assertion guardrails ─────────────────────────

const _l10nDefaultAliases = <String>{
  'l10n',
  '_l10n',
  'localizations',
  'zhL10n',
  'enL10n',
};

const _l10nLocaleAliases = <String>{'zh', '_zh', 'en', '_en'};

const _l10nNonMessageMembers = <String>{
  'localeName',
  'toString',
  'runtimeType',
  'hashCode',
};

final _l10nAliasPattern = RegExp(r'^[A-Za-z_]\w*[lL]10n\w*$');

final _l10nBindingPattern = RegExp(
  r'\b(?:late\s+)?(?:final|var)\s+(?:[A-Za-z_]\w*\??\s+)?([A-Za-z_]\w*)\s*=\s*(?:lookupAppLocalizations|AppLocalizations\.of)\b',
);

final _l10nFileMarkerPattern = RegExp(
  r'\b(?:lookupAppLocalizations|AppLocalizations)\b',
);

final _expectCallPattern = RegExp(r'\bexpect\s*\(');
final _inlineLookupPattern = RegExp(
  r'(?:lookupAppLocalizations|AppLocalizations\.of)\s*\(',
);
final _identPattern = RegExp(r'[A-Za-z_]\w*');
final _equalsCallPattern = RegExp(r'equals\s*\(');

List<RuleViolation> checkTestL10nRules(Directory root) {
  final violations = <RuleViolation>[];
  final testDir = Directory(p.join(root.path, 'test'));
  if (!testDir.existsSync()) return violations;

  for (final file in _filesWithExtension(testDir, '.dart')) {
    final rel = _relPosix(file.path, root.path);
    violations.addAll(scanTestFile(rel, file.readAsStringSync()));
  }
  return violations;
}

List<RuleViolation> scanTestFile(String rawRel, String source) {
  final rel = _posix(rawRel);
  final violations = <RuleViolation>[];
  final stripped = _stripComments(source, isDart: true);
  final stringSpans = _stringLiterals(stripped, isDart: true).toList();
  var spanCursor = 0;

  bool isInsideString(int offset) {
    while (spanCursor < stringSpans.length &&
        stringSpans[spanCursor].end <= offset) {
      spanCursor++;
    }
    return spanCursor < stringSpans.length &&
        stringSpans[spanCursor].start <= offset &&
        offset < stringSpans[spanCursor].end;
  }

  final hasL10nMarker = _l10nFileMarkerPattern
      .allMatches(stripped)
      .any((m) => !isInsideString(m.start));
  spanCursor = 0;

  final receivers = <String>{
    ..._l10nDefaultAliases,
    if (hasL10nMarker) ..._l10nLocaleAliases,
  };
  for (final m in _l10nBindingPattern.allMatches(stripped)) {
    if (!isInsideString(m.start)) {
      receivers.add(m.group(1)!);
    }
  }
  spanCursor = 0;

  int skipWs(int i) {
    while (i < stripped.length && stripped.codeUnitAt(i) <= 0x20) {
      i++;
    }
    return i;
  }

  for (final match in _expectCallPattern.allMatches(stripped)) {
    if (isInsideString(match.start)) continue;
    var i = skipWs(match.end);

    final inlineMatch = _inlineLookupPattern.matchAsPrefix(stripped, i);
    if (inlineMatch != null) {
      final close = _skipBalancedParens(stripped, inlineMatch.end - 1);
      if (close == null) continue;
      i = close;
      if (i < stripped.length && (stripped[i] == '!' || stripped[i] == '?')) {
        i++;
      }
    } else {
      final recvMatch = _identPattern.matchAsPrefix(stripped, i);
      if (recvMatch == null) continue;
      final recv = recvMatch.group(0)!;
      if (!receivers.contains(recv) && !_l10nAliasPattern.hasMatch(recv)) {
        continue;
      }
      i = recvMatch.end;
    }

    i = skipWs(i);
    if (i >= stripped.length || stripped[i] != '.') continue;
    i = skipWs(i + 1);
    final memberMatch = _identPattern.matchAsPrefix(stripped, i);
    if (memberMatch == null) continue;
    final member = memberMatch.group(0)!;
    if (_l10nNonMessageMembers.contains(member)) continue;
    i = skipWs(memberMatch.end);

    if (i < stripped.length && stripped[i] == '(') {
      final close = _skipBalancedParens(stripped, i);
      if (close == null) continue;
      i = skipWs(close);
    }

    if (i >= stripped.length || stripped[i] != ',') continue;
    i = skipWs(i + 1);

    final equalsMatch = _equalsCallPattern.matchAsPrefix(stripped, i);
    if (equalsMatch != null) {
      i = skipWs(equalsMatch.end);
    }

    if (_matchStringLiteral(stripped, i, isDart: true) != null) {
      violations.add(
        RuleViolation(
          rel,
          _lineAt(source, match.start),
          'test-no-l10n-literal-assertion',
          'do not assert localized message "$member" against a string literal; delete pure copy-echo tests or assert dynamic parameters only (see docs/testing.md)',
        ),
      );
    }
  }

  return violations;
}

int? _skipBalancedParens(String source, int openParen) {
  if (openParen >= source.length || source[openParen] != '(') return null;
  var depth = 0;
  var i = openParen;
  while (i < source.length) {
    final span = _matchStringLiteral(source, i, isDart: true);
    if (span != null) {
      i = span.end;
      continue;
    }
    final ch = source[i];
    if (ch == '(') {
      depth++;
    } else if (ch == ')') {
      depth--;
      if (depth == 0) return i + 1;
    }
    i++;
  }
  return null;
}

// ── 4. ARB localization key parity ──────────────────────────────────────────

List<RuleViolation> checkArbKeyParity(Directory root) {
  final enFile = File(p.join(root.path, 'assets', 'arb', 'intl_en.arb'));
  final zhFile = File(p.join(root.path, 'assets', 'arb', 'intl_zh.arb'));
  if (!enFile.existsSync() || !zhFile.existsSync()) return const [];
  return scanArbPair(
    'assets/arb/intl_en.arb',
    enFile.readAsStringSync(),
    'assets/arb/intl_zh.arb',
    zhFile.readAsStringSync(),
  );
}

const _glossaryAvoidedZhTerms = <String>[
  '身份名',
  '用户名',
  '显示名',
  '当前账号',
  '当前用户',
  '本地头像',
  '资料头像',
  '账号头像',
  '快捷方式',
  '系统快捷键',
  '本地快捷键',
  '静音麦克风',
  '闭音',
  '按键说话',
  '自由麦',
  '开放麦',
  '麦克风增强',
  '麦克风加强',
  '话筒增益',
  '输入音量',
  '成员音量',
  '个人音量',
  '单独音量',
  '屏蔽语音',
  '拉黑语音',
  '音效包',
  '声音主题',
  '提示音效',
  '挂机',
  '账号',
  '访客',
];

final _glossaryAvoidedZhPatterns = <RegExp>[RegExp(r'(?<!关)闭麦')];

List<RuleViolation> scanArbPair(
  String enPath,
  String enJson,
  String zhPath,
  String zhJson,
) {
  final violations = <RuleViolation>[];
  final enMap = jsonDecode(enJson) as Map<String, dynamic>;
  final zhMap = jsonDecode(zhJson) as Map<String, dynamic>;

  final enKeys = enMap.keys.where((k) => !k.startsWith('@')).toSet();
  final zhKeys = zhMap.keys.where((k) => !k.startsWith('@')).toSet();

  for (final missing in enKeys.difference(zhKeys).toList()..sort()) {
    violations.add(
      RuleViolation(
        zhPath,
        1,
        'arb-key-parity',
        'missing key "$missing" present in $enPath',
      ),
    );
  }
  for (final missing in zhKeys.difference(enKeys).toList()..sort()) {
    violations.add(
      RuleViolation(
        enPath,
        1,
        'arb-key-parity',
        'missing key "$missing" present in $zhPath',
      ),
    );
  }

  for (final key in zhKeys) {
    final value = zhMap[key];
    if (value is! String) continue;
    for (final term in _glossaryAvoidedZhTerms) {
      if (value.contains(term)) {
        violations.add(
          RuleViolation(
            zhPath,
            1,
            'arb-glossary-avoided-term',
            'key "$key" uses avoided glossary term (see docs/GLOSSARY.md)',
          ),
        );
      }
    }
    for (final pattern in _glossaryAvoidedZhPatterns) {
      if (pattern.hasMatch(value)) {
        violations.add(
          RuleViolation(
            zhPath,
            1,
            'arb-glossary-avoided-term',
            'key "$key" uses avoided glossary term (see docs/GLOSSARY.md)',
          ),
        );
      }
    }
  }

  void checkOrphanMetadata(
    String path,
    Map<String, dynamic> map,
    Set<String> keys,
  ) {
    for (final k in map.keys) {
      if (!k.startsWith('@') || k.startsWith('@@')) continue;
      final base = k.substring(1);
      if (!keys.contains(base)) {
        violations.add(
          RuleViolation(
            path,
            1,
            'arb-orphan-metadata',
            'metadata key "$k" has no matching message key "$base"',
          ),
        );
      }
    }
  }

  checkOrphanMetadata(enPath, enMap, enKeys);
  checkOrphanMetadata(zhPath, zhMap, zhKeys);
  return violations;
}

// ── 4b. NoticeCenter notification copy must not contain periods ─────────────

final _noticePeriodPattern = RegExp(r'\u3002|\.(?:\s|$)');
final _noticeCallPattern = RegExp(
  r'(?:noticeCenterProvider\.notifier\)\s*\.\s*show|\b_notify(?:Failure)?)\s*\(',
);
final _noticeL10nBindingPattern = RegExp(
  r'\b(?:final|var)\s+(?:AppLocalizations\s+)?([A-Za-z_]\w*)\s*=\s*(?:AppLocalizations\.of\b|ref\.read\s*\(\s*appLocalizationsProvider\s*\))',
);
final _noticeInlineL10nMemberPattern = RegExp(
  r'(?:AppLocalizations\.of\s*\([^)]*\)|appLocalizationsProvider\s*\))\s*\.\s*([A-Za-z_]\w*)',
);
final _noticeHelperCallPattern = RegExp(r'\b([A-Za-z_]\w*)\s*\(');
const _noticeVarAssignPrefix = r'\b(?:final|var)\s+(?:String\s+)?';

List<RuleViolation> checkNoticeCenterNoPeriods(Directory root) {
  final enFile = File(p.join(root.path, 'assets', 'arb', 'intl_en.arb'));
  final zhFile = File(p.join(root.path, 'assets', 'arb', 'intl_zh.arb'));
  if (!enFile.existsSync() || !zhFile.existsSync()) return const [];
  final libDir = Directory(p.join(root.path, 'lib'));
  final dartSources = <String, String>{};
  if (libDir.existsSync()) {
    for (final file in _filesWithExtension(libDir, '.dart')) {
      final rel = _relPosix(file.path, root.path);
      if (rel.startsWith('lib/l10n/')) continue;
      dartSources[rel] = file.readAsStringSync();
    }
  }
  return scanNoticeCenterPeriods(
    dartSources,
    'assets/arb/intl_en.arb',
    enFile.readAsStringSync(),
    'assets/arb/intl_zh.arb',
    zhFile.readAsStringSync(),
  );
}

List<RuleViolation> scanNoticeCenterPeriods(
  Map<String, String> dartSources,
  String enPath,
  String enJson,
  String zhPath,
  String zhJson,
) {
  final violations = <RuleViolation>[];
  final enMap = jsonDecode(enJson) as Map<String, dynamic>;
  final zhMap = jsonDecode(zhJson) as Map<String, dynamic>;
  final allArbKeys = <String>{
    ...enMap.keys.where((k) => !k.startsWith('@')),
    ...zhMap.keys.where((k) => !k.startsWith('@')),
  };

  final noticeKeys = <String>{
    for (final key in allArbKeys)
      if (key.startsWith('notice')) key,
  };
  final helperNames = <String>{'_resolveMessage'};

  final strippedSources = <String, String>{};
  final receiversByFile = <String, Set<String>>{};
  for (final entry in dartSources.entries) {
    final stripped = _stripComments(entry.value, isDart: true);
    strippedSources[entry.key] = stripped;
    final receivers = <String>{'l10n', '_l10n', 'localizations'};
    for (final m in _noticeL10nBindingPattern.allMatches(stripped)) {
      receivers.add(m.group(1)!);
    }
    receiversByFile[entry.key] = receivers;
  }

  void collectKeysAndHelpers(
    String expr,
    Set<String> receivers, {
    required bool collectHelpers,
  }) {
    final masked = _maskStringLiterals(expr, isDart: true);
    for (final m in _noticeInlineL10nMemberPattern.allMatches(masked)) {
      final key = m.group(1)!;
      if (allArbKeys.contains(key)) {
        noticeKeys.add(key);
      }
    }
    for (final recv in receivers) {
      final memberPat = RegExp(
        '\\b${RegExp.escape(recv)}\\s*\\.\\s*([A-Za-z_]\\w*)',
      );
      for (final m in memberPat.allMatches(masked)) {
        final key = m.group(1)!;
        if (allArbKeys.contains(key)) {
          noticeKeys.add(key);
        }
      }
    }
    if (collectHelpers) {
      for (final m in _noticeHelperCallPattern.allMatches(masked)) {
        final fn = m.group(1)!;
        if (fn == 'if' ||
            fn == 'switch' ||
            fn == 'for' ||
            fn == 'while' ||
            fn == 'return' ||
            fn == 'show' ||
            fn == 'read' ||
            fn == 'of' ||
            allArbKeys.contains(fn)) {
          continue;
        }
        // Skip method calls (preceded by '.') and constructors (UpperCamelCase).
        if (m.start > 0 && masked[m.start - 1] == '.') continue;
        final firstUnit = fn.codeUnitAt(0);
        if (firstUnit >= 0x41 && firstUnit <= 0x5A) continue;
        helperNames.add(fn);
      }
    }
  }

  for (final entry in dartSources.entries) {
    final rel = _posix(entry.key);
    final raw = entry.value;
    final stripped = strippedSources[entry.key]!;
    final receivers = receiversByFile[entry.key]!;
    final masked = _maskStringLiterals(stripped, isDart: true);

    for (final m in _noticeCallPattern.allMatches(masked)) {
      // Skip declaration sites (`void _notify(...)` / `void _notifyFailure(...)`).
      final prefix = masked.substring(0, m.start).trimRight();
      if (prefix.endsWith('void') || prefix.endsWith('Future<void>')) {
        continue;
      }
      final openParen = m.end - 1;
      final closeEnd = _skipBalancedParens(stripped, openParen);
      if (closeEnd == null) continue;
      final args = stripped.substring(openParen + 1, closeEnd - 1);
      final firstArg = _firstCallArgument(args).trim();
      collectKeysAndHelpers(firstArg, receivers, collectHelpers: true);

      // Direct non-empty string literal passed into NoticeCenter.
      final literal = _matchStringLiteral(firstArg, 0, isDart: true);
      if (literal != null &&
          literal.end == firstArg.length &&
          _noticePeriodPattern.hasMatch(literal.value)) {
        violations.add(
          RuleViolation(
            rel,
            _lineAt(raw, m.start),
            'arb-notice-no-period',
            'NoticeCenter literal message must not contain period punctuation',
          ),
        );
      }

      // Bare local identifier (e.g. `show(message)` or `_notify(text)`): resolve
      // the nearest preceding `final/var <name> = ...;` assignment in the file.
      if (RegExp(r'^[A-Za-z_]\w*$').hasMatch(firstArg)) {
        final assignPat = RegExp(
          '$_noticeVarAssignPrefix${RegExp.escape(firstArg)}\\s*=',
        );
        RegExpMatch? lastAssign;
        for (final am in assignPat.allMatches(masked)) {
          if (am.start < m.start) {
            lastAssign = am;
          } else {
            break;
          }
        }
        if (lastAssign != null) {
          final stmtEnd = _scanDartStatementEnd(stripped, lastAssign.end);
          final rhs = stripped.substring(lastAssign.end, stmtEnd);
          collectKeysAndHelpers(rhs, receivers, collectHelpers: true);
        }
      }
    }
  }

  // Expand helper functions transitively across lib/ sources.
  final expandedHelpers = <String>{};
  while (true) {
    final pending = helperNames.difference(expandedHelpers);
    if (pending.isEmpty) break;
    for (final fn in pending) {
      expandedHelpers.add(fn);
      for (final entry in strippedSources.entries) {
        final body = _extractDartFunctionBody(entry.value, fn);
        if (body == null) continue;
        collectKeysAndHelpers(
          body,
          receiversByFile[entry.key]!,
          collectHelpers: true,
        );
      }
    }
  }

  void checkArbMap(String path, String rawJson, Map<String, dynamic> map) {
    final sortedKeys = noticeKeys.toList()..sort();
    for (final key in sortedKeys) {
      final value = map[key];
      if (value is! String) continue;
      if (_noticePeriodPattern.hasMatch(value)) {
        violations.add(
          RuleViolation(
            path,
            _arbKeyLine(rawJson, key),
            'arb-notice-no-period',
            'NoticeCenter message "$key" must not contain period punctuation',
          ),
        );
      }
    }
  }

  checkArbMap(enPath, enJson, enMap);
  checkArbMap(zhPath, zhJson, zhMap);
  return violations;
}

String _firstCallArgument(String args) {
  var paren = 0;
  var brace = 0;
  var bracket = 0;
  var i = 0;
  while (i < args.length) {
    final span = _matchStringLiteral(args, i, isDart: true);
    if (span != null) {
      i = span.end;
      continue;
    }
    final ch = args[i];
    if (ch == '(') {
      paren++;
    } else if (ch == ')') {
      paren--;
    } else if (ch == '{') {
      brace++;
    } else if (ch == '}') {
      brace--;
    } else if (ch == '[') {
      bracket++;
    } else if (ch == ']') {
      bracket--;
    } else if (ch == ',' && paren == 0 && brace == 0 && bracket == 0) {
      return args.substring(0, i);
    }
    i++;
  }
  return args;
}

int _scanDartStatementEnd(String source, int start) {
  var paren = 0;
  var brace = 0;
  var bracket = 0;
  var i = start;
  while (i < source.length) {
    final span = _matchStringLiteral(source, i, isDart: true);
    if (span != null) {
      i = span.end;
      continue;
    }
    final ch = source[i];
    if (ch == '(') {
      paren++;
    } else if (ch == ')') {
      paren--;
    } else if (ch == '{') {
      brace++;
    } else if (ch == '}') {
      brace--;
    } else if (ch == '[') {
      bracket++;
    } else if (ch == ']') {
      bracket--;
    } else if (ch == ';' && paren == 0 && brace == 0 && bracket == 0) {
      return i;
    }
    i++;
  }
  return source.length;
}

String? _extractDartFunctionBody(String stripped, String fnName) {
  final masked = _maskStringLiterals(stripped, isDart: true);
  final declPat = RegExp(
    '(?:^|\\n)[ \\t]*(?:static[ \\t]+)?(?:[A-Za-z_][\\w<>?, ]+[ \\t]+)${RegExp.escape(fnName)}\\s*\\(',
  );
  final match = declPat.firstMatch(masked);
  if (match == null) return null;
  final openParen = match.end - 1;
  final afterParams = _skipBalancedParens(stripped, openParen);
  if (afterParams == null) return null;
  var i = afterParams;
  while (i < stripped.length && stripped.codeUnitAt(i) <= 0x20) {
    i++;
  }
  if (stripped.startsWith('async', i)) {
    i += 5;
    while (i < stripped.length && stripped.codeUnitAt(i) <= 0x20) {
      i++;
    }
  }
  if (stripped.startsWith('=>', i)) {
    final end = _scanDartStatementEnd(stripped, i + 2);
    return stripped.substring(i + 2, end);
  }
  if (i < stripped.length && stripped[i] == '{') {
    var depth = 0;
    final start = i;
    while (i < stripped.length) {
      final span = _matchStringLiteral(stripped, i, isDart: true);
      if (span != null) {
        i = span.end;
        continue;
      }
      if (stripped[i] == '{') {
        depth++;
      } else if (stripped[i] == '}') {
        depth--;
        if (depth == 0) {
          return stripped.substring(start, i + 1);
        }
      }
      i++;
    }
  }
  return null;
}

int _arbKeyLine(String rawJson, String key) {
  final match = RegExp('"${RegExp.escape(key)}"\\s*:').firstMatch(rawJson);
  return match == null ? 1 : _lineAt(rawJson, match.start);
}

// ── 5. Platform security, sandbox & permission guardrails ───────────────────

List<RuleViolation> checkPlatformSecurity(Directory root) {
  final violations = <RuleViolation>[];

  // macOS entitlements must preserve App Sandbox and required keys without private exceptions.
  const requiredEntitlements = <String>[
    'com.apple.security.app-sandbox',
    'com.apple.security.network.client',
    'com.apple.security.network.server',
    'com.apple.security.device.audio-input',
    'com.apple.security.files.user-selected.read-write',
  ];
  for (final rel in const [
    'macos/Runner/DebugProfile.entitlements',
    'macos/Runner/Release.entitlements',
  ]) {
    final file = File(p.join(root.path, rel));
    if (!file.existsSync()) continue;
    final content = file.readAsStringSync();
    for (final key in requiredEntitlements) {
      if (!RegExp('<key>${RegExp.escape(key)}</key>\\s*<true/>')
          .hasMatch(content)) {
        violations.add(
          RuleViolation(
            rel,
            1,
            'macos-sandbox-entitlements',
            'missing required entitlement "$key" set to <true/>',
          ),
        );
      }
    }
    if (content.contains('temporary-exception')) {
      violations.add(
        RuleViolation(
          rel,
          1,
          'macos-sandbox-entitlements',
          'private temporary-exception entitlements are forbidden',
        ),
      );
    }
  }

  // macOS must not use NSEvent.addGlobalMonitorForEvents (requires Accessibility permission).
  final macosRunner = Directory(p.join(root.path, 'macos', 'Runner'));
  if (macosRunner.existsSync()) {
    for (final file in _filesWithExtension(macosRunner, '.swift')) {
      final rel = _relPosix(file.path, root.path);
      final source = file.readAsStringSync();
      final stripped = _stripComments(source, isDart: false);
      for (final match in RegExp(
        r'\baddGlobalMonitorForEvents\b',
      ).allMatches(stripped)) {
        violations.add(
          RuleViolation(
            rel,
            _lineAt(source, match.start),
            'macos-no-global-monitor',
            'use listen-only CGEventTap instead of NSEvent.addGlobalMonitorForEvents',
          ),
        );
      }
    }
  }

  // Android manifest must stay minimal and never request MANAGE_EXTERNAL_STORAGE.
  final manifest = File(
    p.join(root.path, 'android', 'app', 'src', 'main', 'AndroidManifest.xml'),
  );
  if (manifest.existsSync()) {
    const rel = 'android/app/src/main/AndroidManifest.xml';
    final content = manifest.readAsStringSync();
    for (final perm in const [
      'android.permission.INTERNET',
      'android.permission.ACCESS_NETWORK_STATE',
      'android.permission.RECORD_AUDIO',
    ]) {
      if (!content.contains(perm)) {
        violations.add(
          RuleViolation(
            rel,
            1,
            'android-permissions-minimal',
            'missing required permission "$perm"',
          ),
        );
      }
    }
    if (content.contains('MANAGE_EXTERNAL_STORAGE')) {
      violations.add(
        const RuleViolation(
          rel,
          1,
          'android-permissions-minimal',
          'MANAGE_EXTERNAL_STORAGE is forbidden; use MediaStore API',
        ),
      );
    }
  }

  // Android signing secrets must stay gitignored and never be tracked in git.
  final gitignore = File(p.join(root.path, '.gitignore'));
  if (gitignore.existsSync()) {
    final content = gitignore.readAsStringSync();
    if (!content.contains('.jks') || !content.contains('key.properties')) {
      violations.add(
        const RuleViolation(
          '.gitignore',
          1,
          'android-signing-gitignore',
          '.gitignore must exclude *.jks and key.properties',
        ),
      );
    }
  }
  if (Directory(p.join(root.path, '.git')).existsSync()) {
    final tracked = Process.runSync('git', [
      'ls-files',
      'android/key.properties',
      'android/app/*.jks',
    ], workingDirectory: root.path);
    if (tracked.exitCode == 0) {
      for (final raw in (tracked.stdout as String).split('\n')) {
        final path = raw.trim();
        if (path.isEmpty) continue;
        violations.add(
          RuleViolation(
            path,
            1,
            'android-no-tracked-keystore',
            'Android signing file "$path" must not be tracked in git',
          ),
        );
      }
    }
  }

  // Linux tray uses GDBus StatusNotifierItem without appindicator dependency.
  final linuxDir = Directory(p.join(root.path, 'linux'));
  if (linuxDir.existsSync()) {
    final files = <File>[
      File(p.join(linuxDir.path, 'CMakeLists.txt')),
      ..._filesWithExtension(Directory(p.join(linuxDir.path, 'runner')), '.cc'),
      ..._filesWithExtension(Directory(p.join(linuxDir.path, 'runner')), '.h'),
      File(p.join(linuxDir.path, 'runner', 'CMakeLists.txt')),
    ];
    for (final file in files) {
      if (!file.existsSync()) continue;
      final rel = _relPosix(file.path, root.path);
      final source = file.readAsStringSync();
      for (final match in RegExp(
        r'appindicator',
        caseSensitive: false,
      ).allMatches(source)) {
        violations.add(
          RuleViolation(
            rel,
            _lineAt(source, match.start),
            'linux-no-appindicator',
            'Linux tray must use GDBus StatusNotifierItem without appindicator',
          ),
        );
      }
    }
  }

  return violations;
}

// ── 6. CI & toolchain version consistency ───────────────────────────────────

List<RuleViolation> checkCiVersionConsistency(Directory root) {
  final violations = <RuleViolation>[];

  // FLUTTER_VERSION must match across workflows.
  const workflowFiles = <String>[
    '.github/workflows/checks.yml',
    '.github/workflows/tests.yml',
    '.github/workflows/ci.yml',
    '.github/workflows/nightly.yml',
    '.github/workflows/release.yml',
  ];
  final flutterVersions = <String, String>{};
  for (final rel in workflowFiles) {
    final file = File(p.join(root.path, rel));
    if (!file.existsSync()) continue;
    final match = RegExp(r'''FLUTTER_VERSION:\s*['"]?([^\s'"]+)['"]?''')
        .firstMatch(file.readAsStringSync());
    if (match != null) {
      flutterVersions[rel] = match.group(1)!;
    }
  }
  if (flutterVersions.values.toSet().length > 1) {
    final summary = flutterVersions.entries
        .map((e) => '${e.key}=${e.value}')
        .join(', ');
    violations.add(
      RuleViolation(
        '.github/workflows/checks.yml',
        1,
        'ci-flutter-version-sync',
        'FLUTTER_VERSION mismatch across workflows: $summary',
      ),
    );
  }

  // FRB_CODEGEN_VERSION must match pubspec.yaml and Cargo.toml.
  final frbVersions = <String, String>{};
  final checksFile = File(p.join(root.path, '.github/workflows/checks.yml'));
  if (checksFile.existsSync()) {
    final m = RegExp(r'''FRB_CODEGEN_VERSION:\s*['"]?([^\s'"]+)['"]?''')
        .firstMatch(checksFile.readAsStringSync());
    if (m != null) frbVersions['.github/workflows/checks.yml'] = m.group(1)!;
  }
  final ffiPubspec = File(
    p.join(root.path, 'plugins/flspeak_ffi/pubspec.yaml'),
  );
  if (ffiPubspec.existsSync()) {
    final m = RegExp(r'flutter_rust_bridge:\s*["\x27]?=?([^\s"\x27]+)["\x27]?')
        .firstMatch(ffiPubspec.readAsStringSync());
    if (m != null) {
      frbVersions['plugins/flspeak_ffi/pubspec.yaml'] = m.group(1)!;
    }
  }
  final ffiCargo = File(
    p.join(root.path, 'plugins/flspeak_ffi/rust/Cargo.toml'),
  );
  if (ffiCargo.existsSync()) {
    final m = RegExp(r'flutter_rust_bridge\s*=\s*"=?([^"]+)"')
        .firstMatch(ffiCargo.readAsStringSync());
    if (m != null) {
      frbVersions['plugins/flspeak_ffi/rust/Cargo.toml'] = m.group(1)!;
    }
  }
  if (frbVersions.values.toSet().length > 1) {
    final summary = frbVersions.entries
        .map((e) => '${e.key}=${e.value}')
        .join(', ');
    violations.add(
      RuleViolation(
        '.github/workflows/checks.yml',
        1,
        'ci-frb-version-sync',
        'flutter_rust_bridge version mismatch: $summary',
      ),
    );
  }

  // rust-toolchain.toml and rustfmt.toml must reside in plugins/flspeak_ffi/rust/.
  if (File(p.join(root.path, 'rust-toolchain.toml')).existsSync()) {
    violations.add(
      const RuleViolation(
        'rust-toolchain.toml',
        1,
        'rust-toolchain-location',
        'rust-toolchain.toml must live in plugins/flspeak_ffi/rust/ for native assets hook',
      ),
    );
  }
  for (final rel in const [
    'plugins/flspeak_ffi/rust/rust-toolchain.toml',
    'plugins/flspeak_ffi/rust/rustfmt.toml',
  ]) {
    if (!File(p.join(root.path, rel)).existsSync()) {
      violations.add(
        RuleViolation(
          rel,
          1,
          'rust-toolchain-location',
          'missing required Rust toolchain config $rel',
        ),
      );
    }
  }

  return violations;
}

// ── 6b. App version consistency across manifests & README download links ────

final _readmeReleaseUrlPattern = RegExp(
  r'https://github\.com/Dr1mH4X/FlSpeak/releases/download/v([^/]+)/([^)\s"'
  "'"
  r']+)',
);
final _readmeAssetVersionPattern = RegExp(
  r'^flspeak-(.+?)-(?:windows|macos|android|linux)-',
);

List<RuleViolation> checkAppVersionConsistency(Directory root) {
  final violations = <RuleViolation>[];
  final versions = <String, String>{};

  final rootPubspec = File(p.join(root.path, 'pubspec.yaml'));
  if (rootPubspec.existsSync()) {
    final m = RegExp(
      r'^version:\s*([^+\s]+)(?:\+\d+)?\s*$',
      multiLine: true,
    ).firstMatch(rootPubspec.readAsStringSync());
    if (m != null) {
      versions['pubspec.yaml'] = m.group(1)!;
    }
  }

  final ffiPubspec = File(
    p.join(root.path, 'plugins/flspeak_ffi/pubspec.yaml'),
  );
  if (ffiPubspec.existsSync()) {
    final m = RegExp(
      r'^version:\s*([^+\s]+)(?:\+\d+)?\s*$',
      multiLine: true,
    ).firstMatch(ffiPubspec.readAsStringSync());
    if (m != null) {
      versions['plugins/flspeak_ffi/pubspec.yaml'] = m.group(1)!;
    }
  }

  final rootCargo = File(p.join(root.path, 'Cargo.toml'));
  String? rootCargoContent;
  if (rootCargo.existsSync()) {
    rootCargoContent = rootCargo.readAsStringSync();
    final cargoVer = _parseWorkspaceCargoVersion(rootCargoContent);
    if (cargoVer != null) {
      versions['Cargo.toml'] = cargoVer;
    }
  }

  if (versions.values.toSet().length > 1) {
    final summary = versions.entries
        .map((e) => '${e.key}=${e.value}')
        .join(', ');
    violations.add(
      RuleViolation(
        'pubspec.yaml',
        1,
        'app-version-sync',
        'app version mismatch across manifests: $summary',
      ),
    );
  }

  final expected =
      versions['pubspec.yaml'] ??
      (versions.isEmpty ? null : versions.values.first);
  if (expected == null) {
    return violations;
  }

  for (final rel in const ['README.md', 'docs/README.zh.md']) {
    final file = File(p.join(root.path, rel));
    if (!file.existsSync()) continue;
    final content = file.readAsStringSync();
    for (final match in _readmeReleaseUrlPattern.allMatches(content)) {
      final tagVer = match.group(1)!;
      final assetName = match.group(2)!;
      final line = _lineAt(content, match.start);
      if (tagVer != expected) {
        violations.add(
          RuleViolation(
            rel,
            line,
            'readme-download-version-sync',
            'README download tag "v$tagVer" does not match app version "$expected"',
          ),
        );
      }
      final assetMatch = _readmeAssetVersionPattern.firstMatch(assetName);
      if (assetMatch != null && assetMatch.group(1) != expected) {
        violations.add(
          RuleViolation(
            rel,
            line,
            'readme-download-version-sync',
            'README download filename "$assetName" version "${assetMatch.group(1)}" does not match app version "$expected"',
          ),
        );
      }
    }
  }

  final cargoExpected = versions['Cargo.toml'];
  final cargoLockFile = File(p.join(root.path, 'Cargo.lock'));
  if (cargoExpected != null &&
      rootCargoContent != null &&
      cargoLockFile.existsSync()) {
    final workspaceCrates = _collectWorkspaceCrateNames(
      root.path,
      rootCargoContent,
    );
    if (workspaceCrates.isNotEmpty) {
      final lockLines = cargoLockFile.readAsStringSync().split('\n');
      var i = 0;
      while (i < lockLines.length) {
        if (lockLines[i].trim() != '[[package]]') {
          i++;
          continue;
        }
        var end = i + 1;
        while (end < lockLines.length &&
            !lockLines[end].trim().startsWith('[')) {
          end++;
        }
        String? name;
        String? actualVersion;
        var hasSource = false;
        var versionLine = i + 1;
        for (var j = i + 1; j < end; j++) {
          final trimmed = lockLines[j].trim();
          final nameMatch = RegExp(r'^name\s*=\s*"([^"]+)"$')
              .firstMatch(trimmed);
          if (nameMatch != null) {
            name = nameMatch.group(1);
          } else if (trimmed.startsWith('source') && trimmed.contains('=')) {
            hasSource = true;
          } else {
            final verMatch = RegExp(r'^version\s*=\s*"([^"]+)"$')
                .firstMatch(trimmed);
            if (verMatch != null) {
              actualVersion = verMatch.group(1);
              versionLine = j + 1;
            }
          }
        }
        if (!hasSource &&
            name != null &&
            workspaceCrates.contains(name) &&
            actualVersion != null &&
            actualVersion != cargoExpected) {
          violations.add(
            RuleViolation(
              'Cargo.lock',
              versionLine,
              'app-version-sync',
              'Cargo.lock workspace crate "$name" version "$actualVersion" does not match Cargo.toml "$cargoExpected"',
            ),
          );
        }
        i = end;
      }
    }
  }

  final ffiExpected = versions['plugins/flspeak_ffi/pubspec.yaml'];
  final pubspecLockFile = File(p.join(root.path, 'pubspec.lock'));
  if (ffiExpected != null && pubspecLockFile.existsSync()) {
    final found = _parsePubspecLockPathVersion(
      pubspecLockFile.readAsStringSync(),
      packageName: 'flspeak_ffi',
      expectedPath: 'plugins/flspeak_ffi',
    );
    if (found != null && found.$1 != ffiExpected) {
      violations.add(
        RuleViolation(
          'pubspec.lock',
          found.$2,
          'app-version-sync',
          'pubspec.lock path dependency "flspeak_ffi" version "${found.$1}" does not match plugins/flspeak_ffi/pubspec.yaml "$ffiExpected"',
        ),
      );
    }
  }

  return violations;
}

Set<String> _collectWorkspaceCrateNames(String rootDir, String rootCargoToml) {
  final members = _parseWorkspaceMembers(rootCargoToml);
  final crates = <String>{};
  for (final member in members) {
    final memberCargo = File(p.join(rootDir, member, 'Cargo.toml'));
    if (!memberCargo.existsSync()) continue;
    final name = _parseWorkspaceVersionCrateName(
      memberCargo.readAsStringSync(),
    );
    if (name != null) {
      crates.add(name);
    }
  }
  return crates;
}

List<String> _parseWorkspaceMembers(String toml) {
  final members = <String>[];
  var inWorkspace = false;
  var inMembersArray = false;
  final quotedPattern = RegExp(r'"([^"]+)"');
  for (final rawLine in toml.split('\n')) {
    final line = rawLine.split('#').first.trim();
    if (line.isEmpty) continue;
    if (!inMembersArray && line.startsWith('[') && line.endsWith(']')) {
      inWorkspace = (line == '[workspace]');
      continue;
    }
    if (!inWorkspace) continue;
    if (!inMembersArray) {
      final m = RegExp(r'^members\s*=\s*\[(.*)').firstMatch(line);
      if (m == null) continue;
      final rest = m.group(1)!;
      final closeIdx = rest.indexOf(']');
      final slice = closeIdx >= 0 ? rest.substring(0, closeIdx) : rest;
      for (final q in quotedPattern.allMatches(slice)) {
        members.add(q.group(1)!);
      }
      inMembersArray = closeIdx < 0;
    } else {
      final closeIdx = line.indexOf(']');
      final slice = closeIdx >= 0 ? line.substring(0, closeIdx) : line;
      for (final q in quotedPattern.allMatches(slice)) {
        members.add(q.group(1)!);
      }
      if (closeIdx >= 0) {
        inMembersArray = false;
      }
    }
  }
  return members;
}

String? _parseWorkspaceVersionCrateName(String toml) {
  var inPackage = false;
  String? name;
  var usesWorkspaceVersion = false;
  for (final rawLine in toml.split('\n')) {
    final line = rawLine.split('#').first.trim();
    if (line.isEmpty) continue;
    if (line.startsWith('[') && line.endsWith(']')) {
      inPackage = (line == '[package]');
      continue;
    }
    if (!inPackage) continue;
    final nameMatch = RegExp(r'^name\s*=\s*"([^"]+)"').firstMatch(line);
    if (nameMatch != null) {
      name = nameMatch.group(1);
    } else if (RegExp(
      r'^version\.workspace\s*=\s*true\b|^version\s*=\s*\{\s*workspace\s*=\s*true\b',
    ).hasMatch(line)) {
      usesWorkspaceVersion = true;
    }
  }
  return usesWorkspaceVersion ? name : null;
}

(String, int)? _parsePubspecLockPathVersion(
  String content, {
  required String packageName,
  required String expectedPath,
}) {
  final lines = content.split('\n');
  var inPackages = false;
  var i = 0;
  while (i < lines.length) {
    final line = lines[i];
    final trimmed = line.trim();
    if (!inPackages) {
      if (trimmed == 'packages:') {
        inPackages = true;
      }
      i++;
      continue;
    }
    if (trimmed.isNotEmpty &&
        !trimmed.startsWith('#') &&
        !line.startsWith(' ')) {
      break;
    }
    final pkgMatch = RegExp(r'^  ([A-Za-z0-9_]+):\s*$').firstMatch(line);
    if (pkgMatch == null) {
      i++;
      continue;
    }
    var end = i + 1;
    while (end < lines.length) {
      final next = lines[end];
      final nextTrimmed = next.trim();
      if (nextTrimmed.isNotEmpty &&
          !nextTrimmed.startsWith('#') &&
          !next.startsWith('    ')) {
        break;
      }
      end++;
    }
    if (pkgMatch.group(1) == packageName) {
      var isPathSource = false;
      var matchesPath = false;
      String? version;
      var versionLine = i + 1;
      for (var j = i + 1; j < end; j++) {
        final t = lines[j].trim();
        if (t == 'source: path') {
          isPathSource = true;
        } else {
          final pathMatch = RegExp(r'''^path:\s*["']?([^"']+)["']?\s*$''')
              .firstMatch(t);
          if (pathMatch != null && pathMatch.group(1) == expectedPath) {
            matchesPath = true;
          }
          final verMatch = RegExp(r'''^version:\s*["']?([^"']+)["']?\s*$''')
              .firstMatch(t);
          if (verMatch != null) {
            version = verMatch.group(1);
            versionLine = j + 1;
          }
        }
      }
      if (isPathSource && matchesPath && version != null) {
        return (version, versionLine);
      }
      return null;
    }
    i = end;
  }
  return null;
}

String? _parseWorkspaceCargoVersion(String toml) {
  var inWorkspacePackage = false;
  for (final rawLine in toml.split('\n')) {
    final line = rawLine.split('#').first.trim();
    if (line.isEmpty) continue;
    if (line.startsWith('[') && line.endsWith(']')) {
      inWorkspacePackage = (line == '[workspace.package]');
      continue;
    }
    if (!inWorkspacePackage) continue;
    final m = RegExp(r'^version\s*=\s*"([^"]+)"').firstMatch(line);
    if (m != null) {
      return m.group(1);
    }
  }
  return null;
}

// ── 7. Markdown links, release logs, agent notes & skill schemas ────────────

List<RuleViolation> checkMarkdownIntegrity(Directory root) {
  final violations = <RuleViolation>[];
  final mdFiles = _collectRepoMarkdownFiles(root);

  for (final file in mdFiles) {
    final rel = _relPosix(file.path, root.path);
    if (rel.startsWith('.agents/notes/archived/')) continue;
    final content = file.readAsStringSync();
    violations.addAll(scanMarkdownLinks(root, rel, content));

    final isAgentOrDoc =
        rel == 'AGENTS.md' ||
        rel.endsWith('/AGENTS.md') ||
        rel.startsWith('docs/') ||
        rel.startsWith('.agents/');
    if (isAgentOrDoc) {
      violations.addAll(scanDocHygiene(rel, content));
    }

    final base = p.posix.basename(rel);
    if (rel.startsWith('docs/release/') && base.startsWith('v')) {
      violations.addAll(scanReleaseLog(rel, content));
    }

    if (rel.startsWith('.agents/notes/') && base != 'AGENTS.md') {
      violations.addAll(scanAgentNote(rel, content));
    }

    if (rel.startsWith('.agents/skills/') && base == 'SKILL.md') {
      violations.addAll(scanSkillFile(rel, content));
    }
  }

  return violations;
}

List<RuleViolation> scanMarkdownLinks(
  Directory root,
  String rawRel,
  String content,
) {
  final rel = _posix(rawRel);
  final violations = <RuleViolation>[];
  final stripped = _stripMarkdownCode(content);
  final linkPattern = RegExp(r'!?\[[^\]]*\]\(([^)\s]+)(?:\s+"[^"]*")?\)');
  for (final match in linkPattern.allMatches(stripped)) {
    final rawHref = match.group(1)!.trim();
    if (rawHref.startsWith('http://') ||
        rawHref.startsWith('https://') ||
        rawHref.startsWith('mailto:') ||
        rawHref.startsWith('#')) {
      continue;
    }
    final targetPath = rawHref.split('#').first;
    if (targetPath.isEmpty) continue;
    final resolvedPosix = p.posix.normalize(
      p.posix.join(p.posix.dirname(rel), targetPath),
    );
    final resolved = p.joinAll([root.path, ...resolvedPosix.split('/')]);
    if (!File(resolved).existsSync() && !Directory(resolved).existsSync()) {
      violations.add(
        RuleViolation(
          rel,
          _lineAt(content, match.start),
          'md-relative-links',
          'broken relative link "$rawHref"',
        ),
      );
    }
  }
  return violations;
}

final _fileLineRef = RegExp(
  r'\b[\w./-]+\.(?:rs|dart|swift|cc|cpp|h|ts|tsx|kt|kts):\d+\b',
);
final _cotLeakagePattern = RegExp(
  r'\((?:decision|ruling|audit)\s*[0-9A-Z]|设计稿\s*§|plan\s*§|第\s*[0-9]+\s*稿|按审查意见',
);

List<RuleViolation> scanDocHygiene(String rawRel, String content) {
  final rel = _posix(rawRel);
  final violations = <RuleViolation>[];
  final stripped = _stripMarkdownCode(content);

  for (final match in _fileLineRef.allMatches(stripped)) {
    violations.add(
      RuleViolation(
        rel,
        _lineAt(content, match.start),
        'md-no-file-line-refs',
        'avoid file:line reference "${match.group(0)}"; use module path and symbol name',
      ),
    );
  }

  const cotSkill = '.agents/skills/fls-trim-cot-leakage/SKILL.md';
  if (rel != cotSkill) {
    for (final match in _cotLeakagePattern.allMatches(stripped)) {
      violations.add(
        RuleViolation(
          rel,
          _lineAt(content, match.start),
          'md-no-cot-leakage',
          'session/review leakage marker "${match.group(0)}"',
        ),
      );
    }
  }

  return violations;
}

const _releaseEnHeadings = <String>[
  '## Added',
  '## Fixed',
  '## Improved',
  '## Other',
  '## Upgrade Notes',
];

const _releaseZhHeadings = <String>[
  '## 新增',
  '## 修复',
  '## 优化',
  '## 其他',
  '## 升级注意',
];

List<String> _splitReleaseBlocks(String content) {
  final blocks = <String>[];
  final current = <String>[];
  var inFence = false;
  for (final line in content.split('\n')) {
    if (line.trimLeft().startsWith('```')) {
      inFence = !inFence;
    }
    if (!inFence && line.trim() == '---') {
      blocks.add(current.join('\n').trim());
      current.clear();
      continue;
    }
    current.add(line);
  }
  final tail = current.join('\n').trim();
  if (tail.isNotEmpty) {
    blocks.add(tail);
  }
  return blocks;
}

List<RuleViolation> scanReleaseLog(String rawRel, String content) {
  final rel = _posix(rawRel);
  final violations = <RuleViolation>[];
  final base = p.posix.basename(rel);
  final expectedVersion = base.substring(1, base.length - 3);
  final headerPattern = RegExp(
    '^# ${RegExp.escape(expectedVersion)} \\((\\d{4}-\\d{2}-\\d{2})\\): \\S',
  );
  final blocks = _splitReleaseBlocks(content);
  if (blocks.isEmpty || blocks.length > 2) {
    violations.add(
      RuleViolation(
        rel,
        1,
        'release-log-format',
        'release log must contain 1 block (legacy) or 2 blocks (English, ---, Chinese)',
      ),
    );
    return violations;
  }

  List<int>? validateBlock(
    String block,
    List<String> allowedHeadings,
    String label,
  ) {
    final lines = block.split('\n');
    final headerMatch = lines.isEmpty
        ? null
        : headerPattern.firstMatch(lines.first);
    if (headerMatch == null) {
      violations.add(
        RuleViolation(
          rel,
          1,
          'release-log-format',
          '$label block line 1 must match "# $expectedVersion (YYYY-MM-DD): <summary>"',
        ),
      );
    }

    var lastIdx = -1;
    final seen = <int>{};
    final order = <int>[];
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      if (!line.startsWith('## ')) continue;
      final trimmed = line.trim();
      final idx = allowedHeadings.indexOf(trimmed);
      if (idx < 0) {
        violations.add(
          RuleViolation(
            rel,
            i + 1,
            'release-log-format',
            'unknown $label release heading "$line"',
          ),
        );
        continue;
      }
      if (!seen.add(idx) || idx < lastIdx) {
        violations.add(
          RuleViolation(
            rel,
            i + 1,
            'release-log-format',
            'release heading "$line" is duplicated or out of order',
          ),
        );
      }
      lastIdx = idx;
      order.add(idx);
    }
    return order;
  }

  if (blocks.length == 1) {
    final firstLine = blocks.first.split('\n').first;
    final usesEn = blocks.first
        .split('\n')
        .any((l) => _releaseEnHeadings.contains(l.trim()));
    final allowed = usesEn ? _releaseEnHeadings : _releaseZhHeadings;
    if (firstLine.trim().isEmpty) {
      violations.add(
        RuleViolation(
          rel,
          1,
          'release-log-format',
          'line 1 must match "# $expectedVersion (YYYY-MM-DD): <summary>"',
        ),
      );
    } else {
      validateBlock(blocks.first, allowed, usesEn ? 'English' : 'Chinese');
    }
    return violations;
  }

  final enOrder = validateBlock(blocks[0], _releaseEnHeadings, 'English');
  final zhOrder = validateBlock(blocks[1], _releaseZhHeadings, 'Chinese');
  final enDate = headerPattern
      .firstMatch(blocks[0].split('\n').first)
      ?.group(1);
  final zhDate = headerPattern
      .firstMatch(blocks[1].split('\n').first)
      ?.group(1);
  if (enDate != null && zhDate != null && enDate != zhDate) {
    violations.add(
      RuleViolation(
        rel,
        1,
        'release-log-format',
        'English block date "$enDate" does not match Chinese block date "$zhDate"',
      ),
    );
  }
  if (enOrder != null &&
      zhOrder != null &&
      enOrder.join(',') != zhOrder.join(',')) {
    violations.add(
      RuleViolation(
        rel,
        1,
        'release-log-format',
        'English and Chinese blocks must contain matching sections in the same order',
      ),
    );
  }
  return violations;
}

const _noteLifecycles = <String>{'proposed', 'implemented', 'rejected'};
const _noteClasses = <String>{
  'feature',
  'bug-fix',
  'simplification',
  'architecture',
  'process',
  'testing',
};

List<RuleViolation> scanAgentNote(String rawRel, String content) {
  final rel = _posix(rawRel);
  final violations = <RuleViolation>[];
  final parts = p.posix.split(rel);
  // Expected: ['.agents', 'notes', lifecycle, class, filename]
  if (parts.length != 5 ||
      !_noteLifecycles.contains(parts[2]) ||
      !_noteClasses.contains(parts[3]) ||
      !RegExp(r'^\d{4}-\d{2}-\d{2}-.+\.md$').hasMatch(parts[4])) {
    violations.add(
      RuleViolation(
        rel,
        1,
        'agent-note-format',
        'path must match .agents/notes/{proposed,implemented,rejected}/{class}/yyyy-mm-dd-*.md',
      ),
    );
    return violations;
  }

  final lifecycle = parts[2];
  final lines = content.split('\n');
  if (lines.length < 3 ||
      !lines[0].startsWith('# Agent Note: ') ||
      lines[1].trim().isNotEmpty) {
    violations.add(
      RuleViolation(
        rel,
        1,
        'agent-note-format',
        'note must start with "# Agent Note: <title>", blank line, "Status: <status>"',
      ),
    );
  } else {
    final statusLine = lines[2].trim();
    final statusOk = lifecycle == 'rejected'
        ? statusLine.startsWith('Status: rejected — ')
        : statusLine == 'Status: $lifecycle';
    if (!statusOk) {
      violations.add(
        RuleViolation(
          rel,
          3,
          'agent-note-format',
          'Status line "$statusLine" does not match lifecycle "$lifecycle"',
        ),
      );
    }
  }

  final headings = lines
      .where((l) => l.startsWith('## '))
      .map((l) => l.trim())
      .toList();
  if (!headings.contains('## Problem')) {
    violations.add(
      RuleViolation(
        rel,
        1,
        'agent-note-format',
        'missing "## Problem" heading',
      ),
    );
  }
  if (!headings.contains('## Alternatives considered')) {
    violations.add(
      RuleViolation(
        rel,
        1,
        'agent-note-format',
        'missing "## Alternatives considered" heading',
      ),
    );
  }
  if (lifecycle == 'implemented') {
    if (!headings.contains('## Decision')) {
      violations.add(
        RuleViolation(
          rel,
          1,
          'agent-note-format',
          'implemented note must contain "## Decision"',
        ),
      );
    }
    for (final forbidden in const [
      '## Proposal',
      '## Plan',
      '## Acceptance criteria',
    ]) {
      if (headings.contains(forbidden)) {
        violations.add(
          RuleViolation(
            rel,
            1,
            'agent-note-format',
            'implemented note must not contain spec heading "$forbidden"',
          ),
        );
      }
    }
  } else if (lifecycle == 'proposed') {
    if (!headings.contains('## Proposal')) {
      violations.add(
        RuleViolation(
          rel,
          1,
          'agent-note-format',
          'proposed note must contain "## Proposal"',
        ),
      );
    }
  }

  return violations;
}

const _skillHeadings = <String>[
  '## Sources of truth',
  '## 工作流步骤',
  '## 验证命令',
  '## 报告要求',
];

List<RuleViolation> scanSkillFile(String rawRel, String content) {
  final rel = _posix(rawRel);
  final violations = <RuleViolation>[];
  final parts = p.posix.split(rel);
  final expectedName = parts.length >= 4 ? parts[2] : '';

  final fmMatch = RegExp(r'^---\n([\s\S]*?)\n---\n').firstMatch(content);
  if (fmMatch == null) {
    violations.add(
      RuleViolation(rel, 1, 'skill-format', 'missing YAML frontmatter'),
    );
  } else {
    final fm = fmMatch.group(1)!;
    final nameMatch = RegExp(
      r'^name:\s*(\S+)\s*$',
      multiLine: true,
    ).firstMatch(fm);
    final descMatch = RegExp(
      r'^description:\s*\S',
      multiLine: true,
    ).firstMatch(fm);
    if (nameMatch == null ||
        nameMatch.group(1) != expectedName ||
        !RegExp(r'^fls-[a-z0-9-]+$').hasMatch(nameMatch.group(1)!)) {
      violations.add(
        RuleViolation(
          rel,
          1,
          'skill-format',
          'frontmatter name must match directory "$expectedName" with fls- ASCII prefix',
        ),
      );
    }
    if (descMatch == null) {
      violations.add(
        RuleViolation(
          rel,
          1,
          'skill-format',
          'frontmatter must include a non-empty description',
        ),
      );
    }
  }

  final headings = content
      .split('\n')
      .where((l) => l.startsWith('## '))
      .map((l) => l.trim())
      .toList();
  var cursor = -1;
  for (final required in _skillHeadings) {
    final idx = headings.indexOf(required);
    if (idx < 0) {
      violations.add(
        RuleViolation(
          rel,
          1,
          'skill-format',
          'missing required heading "$required"',
        ),
      );
    } else if (idx < cursor) {
      violations.add(
        RuleViolation(
          rel,
          1,
          'skill-format',
          'heading "$required" is out of required order',
        ),
      );
    } else {
      cursor = idx;
    }
  }

  return violations;
}

// ── Shared lexing & filesystem helpers ──────────────────────────────────────

Iterable<File> _filesWithExtension(Directory dir, String ext) sync* {
  if (!dir.existsSync()) return;
  for (final entity in dir.listSync(recursive: true)) {
    if (entity is File && entity.path.endsWith(ext)) {
      yield entity;
    }
  }
}

List<File> _collectRepoMarkdownFiles(Directory root) {
  final files = <File>[];
  void walk(Directory dir) {
    if (!dir.existsSync()) return;
    for (final entity in dir.listSync()) {
      final name = p.basename(entity.path);
      if (entity is Directory) {
        if (const {
          '.git',
          '.dart_tool',
          '.pi',
          'build',
          'dist',
          'target',
          'node_modules',
          'ephemeral',
        }.contains(name)) {
          continue;
        }
        walk(entity);
      } else if (entity is File && name.endsWith('.md')) {
        files.add(entity);
      }
    }
  }

  walk(root);
  files.sort((a, b) => a.path.compareTo(b.path));
  return files;
}

int _lineAt(String source, int offset) =>
    source.substring(0, offset).split('\n').length;

bool _isIdentChar(int unit) =>
    (unit >= 0x30 && unit <= 0x39) ||
    (unit >= 0x41 && unit <= 0x5A) ||
    (unit >= 0x61 && unit <= 0x7A) ||
    unit == 0x5F ||
    unit == 0x24;

class _StringSpan {
  const _StringSpan(this.start, this.end, this.value);
  final int start;
  final int end;
  final String value;
}

/// 尝试在 [source] 的 [index] 处匹配字符串（含 Dart/Rust 原始字符串与三引号）。
_StringSpan? _matchStringLiteral(
  String source,
  int index, {
  required bool isDart,
}) {
  if (index >= source.length) return null;
  if (isDart) {
    final c = source[index];
    final isRaw =
        c == 'r' &&
        (index == 0 || !_isIdentChar(source.codeUnitAt(index - 1))) &&
        index + 1 < source.length &&
        (source[index + 1] == "'" || source[index + 1] == '"');
    final quotePos = isRaw ? index + 1 : index;
    if (quotePos >= source.length) return null;
    final q = source[quotePos];
    if (q != "'" && q != '"') return null;
    final triple = q * 3;
    final isTriple = source.startsWith(triple, quotePos);
    final delimLen = isTriple ? 3 : 1;
    var i = quotePos + delimLen;
    final buf = StringBuffer();
    while (i < source.length) {
      if (isTriple) {
        if (source.startsWith(triple, i)) {
          return _StringSpan(index, i + 3, buf.toString());
        }
        if (!isRaw && source[i] == r'\') {
          if (i + 1 < source.length) buf.write(source[i + 1]);
          i += 2;
          continue;
        }
        buf.write(source[i]);
        i++;
      } else {
        if (source[i] == q) {
          return _StringSpan(index, i + 1, buf.toString());
        }
        if (!isRaw && source[i] == r'\') {
          if (i + 1 < source.length) buf.write(source[i + 1]);
          i += 2;
          continue;
        }
        buf.write(source[i]);
        i++;
      }
    }
    return _StringSpan(index, source.length, buf.toString());
  }

  // Rust raw string: r"...", r#"..."#, br#"..."#, cr#"..."#
  final c = source[index];
  if ((c == 'r' || c == 'b' || c == 'c') &&
      (index == 0 || !_isIdentChar(source.codeUnitAt(index - 1)))) {
    var cursor = index;
    if ((c == 'b' || c == 'c') &&
        cursor + 1 < source.length &&
        source[cursor + 1] == 'r') {
      cursor += 2;
    } else if (c == 'r') {
      cursor += 1;
    } else {
      cursor = -1;
    }
    if (cursor > 0) {
      var hashes = 0;
      while (cursor < source.length && source[cursor] == '#') {
        hashes++;
        cursor++;
      }
      if (cursor < source.length && source[cursor] == '"') {
        final contentStart = cursor + 1;
        final closing = '"${'#' * hashes}';
        final endIdx = source.indexOf(closing, contentStart);
        if (endIdx < 0) {
          return _StringSpan(
            index,
            source.length,
            source.substring(contentStart),
          );
        }
        return _StringSpan(
          index,
          endIdx + closing.length,
          source.substring(contentStart, endIdx),
        );
      }
    }
  }

  // Rust normal/byte/c string: "..."
  if (c == '"') {
    var i = index + 1;
    final buf = StringBuffer();
    while (i < source.length) {
      final ch = source[i];
      if (ch == r'\') {
        if (i + 1 < source.length) buf.write(source[i + 1]);
        i += 2;
        continue;
      }
      if (ch == '"') {
        return _StringSpan(index, i + 1, buf.toString());
      }
      buf.write(ch);
      i++;
    }
    return _StringSpan(index, source.length, buf.toString());
  }

  return null;
}

/// 跳过 Rust 字符字面量（如 `'"'`、`'\\'`），避免误把 `'"'` 当作字符串起点。
int? _matchRustCharLiteral(String source, int index) {
  if (index >= source.length || source[index] != "'") return null;
  if (index + 2 >= source.length) return null;
  if (source[index + 1] == r'\') {
    var i = index + 2;
    while (i < source.length && source[i] != "'" && source[i] != '\n') {
      i++;
    }
    if (i < source.length && source[i] == "'") return i + 1;
    return null;
  }
  if (source[index + 1] != '\n' && source[index + 2] == "'") {
    return index + 3;
  }
  return null;
}

Iterable<_StringSpan> _stringLiterals(
  String source, {
  required bool isDart,
}) sync* {
  var i = 0;
  while (i < source.length) {
    if (!isDart) {
      final charEnd = _matchRustCharLiteral(source, i);
      if (charEnd != null) {
        i = charEnd;
        continue;
      }
    }
    final span = _matchStringLiteral(source, i, isDart: isDart);
    if (span != null) {
      yield span;
      i = span.end;
      continue;
    }
    i++;
  }
}

/// 将字符串内容替换为空格（保留换行），用于只扫描代码标识的规则。
String _maskStringLiterals(String source, {required bool isDart}) {
  final out = StringBuffer();
  var i = 0;
  while (i < source.length) {
    if (!isDart) {
      final charEnd = _matchRustCharLiteral(source, i);
      if (charEnd != null) {
        for (var k = i; k < charEnd; k++) {
          out.write(source[k] == '\n' ? '\n' : ' ');
        }
        i = charEnd;
        continue;
      }
    }
    final span = _matchStringLiteral(source, i, isDart: isDart);
    if (span != null) {
      for (var k = span.start; k < span.end; k++) {
        out.write(source[k] == '\n' ? '\n' : ' ');
      }
      i = span.end;
      continue;
    }
    out.write(source[i]);
    i++;
  }
  return out.toString();
}

String _stripComments(String source, {required bool isDart}) {
  final out = StringBuffer();
  var i = 0;
  while (i < source.length) {
    if (!isDart) {
      final charEnd = _matchRustCharLiteral(source, i);
      if (charEnd != null) {
        out.write(source.substring(i, charEnd));
        i = charEnd;
        continue;
      }
    }
    final span = _matchStringLiteral(source, i, isDart: isDart);
    if (span != null) {
      out.write(source.substring(span.start, span.end));
      i = span.end;
      continue;
    }
    if (source.startsWith('//', i)) {
      while (i < source.length && source[i] != '\n') {
        out.write(' ');
        i++;
      }
      continue;
    }
    if (source.startsWith('/*', i)) {
      var depth = 1;
      out.write('  ');
      i += 2;
      while (i < source.length && depth > 0) {
        if (!isDart && source.startsWith('/*', i)) {
          depth++;
          out.write('  ');
          i += 2;
        } else if (source.startsWith('*/', i)) {
          depth--;
          out.write('  ');
          i += 2;
        } else {
          out.write(source[i] == '\n' ? '\n' : ' ');
          i++;
        }
      }
      continue;
    }
    out.write(source[i]);
    i++;
  }
  return out.toString();
}

final _rustCfgTestAttr = RegExp(r'#\[\s*cfg\s*\(([^)]*)\)\s*\]');

bool _isCfgTestPredicate(String expr) {
  if (RegExp(r'\bnot\s*\(\s*test\s*\)').hasMatch(expr)) return false;
  return RegExp(r'\btest\b').hasMatch(expr);
}

/// 仅剥离单个 `#[cfg(test)]` 标注的 Rust 项（`use ...;` 或 `{ ... }` 块），保留换行与后续生产代码。
String _stripRustTests(String source) {
  final out = StringBuffer();
  var i = 0;
  while (i < source.length) {
    final charEnd = _matchRustCharLiteral(source, i);
    if (charEnd != null) {
      out.write(source.substring(i, charEnd));
      i = charEnd;
      continue;
    }
    final span = _matchStringLiteral(source, i, isDart: false);
    if (span != null) {
      out.write(source.substring(span.start, span.end));
      i = span.end;
      continue;
    }
    if (source[i] == '#' && i + 1 < source.length && source[i + 1] == '[') {
      final attrMatch = _rustCfgTestAttr.matchAsPrefix(source, i);
      if (attrMatch != null && _isCfgTestPredicate(attrMatch.group(1)!)) {
        final itemEnd = _scanRustAnnotatedItemEnd(source, attrMatch.end);
        for (var k = i; k < itemEnd; k++) {
          out.write(source[k] == '\n' ? '\n' : ' ');
        }
        i = itemEnd;
        continue;
      }
    }
    out.write(source[i]);
    i++;
  }
  return out.toString();
}

int _scanRustAnnotatedItemEnd(String source, int start) {
  var i = start;
  // Skip whitespace and sibling attributes #[...] attached to the same item.
  while (i < source.length) {
    while (i < source.length &&
        (source[i] == ' ' ||
            source[i] == '\t' ||
            source[i] == '\r' ||
            source[i] == '\n')) {
      i++;
    }
    if (i + 1 < source.length && source[i] == '#' && source[i + 1] == '[') {
      var bracketDepth = 0;
      i++; // point at '['
      while (i < source.length) {
        final span = _matchStringLiteral(source, i, isDart: false);
        if (span != null) {
          i = span.end;
          continue;
        }
        if (source[i] == '[') {
          bracketDepth++;
        } else if (source[i] == ']') {
          bracketDepth--;
          if (bracketDepth == 0) {
            i++;
            break;
          }
        }
        i++;
      }
      continue;
    }
    break;
  }

  // Advance through either a semicolon-terminated item or a braced block item.
  var braceDepth = 0;
  while (i < source.length) {
    final charEnd = _matchRustCharLiteral(source, i);
    if (charEnd != null) {
      i = charEnd;
      continue;
    }
    final span = _matchStringLiteral(source, i, isDart: false);
    if (span != null) {
      i = span.end;
      continue;
    }
    final ch = source[i];
    if (ch == ';' && braceDepth == 0) {
      return i + 1;
    }
    if (ch == '{') {
      braceDepth++;
    } else if (ch == '}') {
      braceDepth--;
      if (braceDepth == 0) {
        return i + 1;
      }
    }
    i++;
  }
  return source.length;
}

String _stripMarkdownCode(String source) {
  final out = StringBuffer();
  var i = 0;
  var inFence = false;
  var inlineTicks = 0;
  while (i < source.length) {
    if (inlineTicks == 0 &&
        (i == 0 || source[i - 1] == '\n') &&
        source.startsWith('```', i)) {
      inFence = !inFence;
      while (i < source.length && source[i] != '\n') {
        out.write(' ');
        i++;
      }
      continue;
    }
    if (inFence) {
      out.write(source[i] == '\n' ? '\n' : ' ');
      i++;
      continue;
    }
    if (source[i] == '`') {
      var run = 0;
      while (i + run < source.length && source[i + run] == '`') {
        run++;
      }
      if (inlineTicks == 0) {
        inlineTicks = run;
      } else if (run == inlineTicks) {
        inlineTicks = 0;
      }
      for (var k = 0; k < run; k++) {
        out.write(' ');
      }
      i += run;
      continue;
    }
    if (inlineTicks > 0) {
      out.write(source[i] == '\n' ? '\n' : ' ');
      i++;
      continue;
    }
    out.write(source[i]);
    i++;
  }
  return out.toString();
}
