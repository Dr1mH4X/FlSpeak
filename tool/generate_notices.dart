import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// Generates `assets/THIRD_PARTY_NOTICES.txt` from:
/// 1. Explicit source/weight attributions shipped directly in the repository.
/// 2. Runtime external Rust crates reachable from `flspeak_ffi`.
///
/// Format:
/// - `COMPONENTS:` lists each component with its single elected license name
///   (or `Multiple License` when multiple licenses apply simultaneously).
/// - `LICENSES:` outputs one copy of each license text, retaining unique
///   copyright and source attribution lines above the shared body.
void main(List<String> arguments) {
  final rootDir = Directory(
    arguments.isEmpty ? Directory.current.path : arguments.first,
  );
  final outputPath = p.join(rootDir.path, 'assets', 'THIRD_PARTY_NOTICES.txt');
  final manifestPath = p.join(
    rootDir.path,
    'plugins',
    'flspeak_ffi',
    'rust',
    'Cargo.toml',
  );

  final gpl3Text = _readPrismUiGpl3License(rootDir);
  final prismNotice = _readPrismUiNotice(rootDir);
  final metadata = _runCargoMetadata(manifestPath);
  final runtimeCrates = _collectRuntimeExternalCrates(metadata);

  final componentTitles = <String, Set<String>>{};
  final licenseGroups = <String, _LicenseGroup>{};
  final extraBlocks = <_ExtraBlock>[];

  void recordComponentTitle(String component, String title) {
    final normalizedTitle = _canonicalLicenseTitle(title);
    componentTitles.putIfAbsent(component, () => <String>{});
    if (normalizedTitle != 'NOTICE') {
      componentTitles[component]!.add(normalizedTitle);
    }
  }

  void addStandardGroup({
    required String title,
    required String componentName,
    required Iterable<String> attributions,
    required String body,
  }) {
    final canonicalTitle = _canonicalLicenseTitle(title);
    final group = licenseGroups.putIfAbsent(
      canonicalTitle,
      () => _LicenseGroup(title: canonicalTitle, body: _normalizeText(body)),
    );
    group.components.add(componentName);
    for (final line in attributions) {
      final trimmed = line.trim();
      if (trimmed.isNotEmpty && !_isBoilerplateAttribution(trimmed)) {
        group.attributions.add(trimmed);
      }
    }
    recordComponentTitle(componentName, canonicalTitle);
  }

  void addRawBlock({
    required String title,
    required String componentName,
    required String text,
  }) {
    final normalized = _normalizeText(text);
    if (normalized.isEmpty) return;
    final existing = extraBlocks.where(
      (b) => b.title == title && b.text == normalized,
    );
    if (existing.isNotEmpty) {
      existing.first.components.add(componentName);
    } else {
      extraBlocks.add(
        _ExtraBlock(title: title, text: normalized)
          ..components.add(componentName),
      );
    }
    recordComponentTitle(componentName, title);
  }

  // Bundled/adapted sources and weights shipped directly in the repository.
  addStandardGroup(
    title: 'GNU General Public License v3.0',
    componentName: 'FlClash',
    attributions: const [
      'FlClash: https://github.com/chen08209/FlClash (commits 7fd417fb9a9a277c6a9339a8ac87f907df7c25f7, be84736) - Copyright (c) FlClash authors.',
    ],
    body: gpl3Text,
  );
  addStandardGroup(
    title: 'MIT License',
    componentName: 'FlClash (plugins/window)',
    attributions: const [
      'Copyright (c) 2025 FlClash',
      'Copyright (c) 2022-present LiJianying <lijy91@foxmail.com>',
    ],
    body: _mitBody,
  );
  addStandardGroup(
    title: 'MIT License',
    componentName: 'FlClash (plugins/tray)',
    attributions: const [
      'Copyright (c) 2025 FlClash',
      'Copyright (c) 2022-present LiJianying <lijy91@foxmail.com>',
    ],
    body: _mitBody,
  );
  addStandardGroup(
    title: 'MIT License',
    componentName: 'DeepFilterNet',
    attributions: const [
      'DeepFilterNet: https://github.com/Rikorose/DeepFilterNet (commit 7b14b895fe7fc42cab72b4a4c1e49c982bd6404b) - Copyright (c) 2021 Hendrik Schröter',
    ],
    body: _mitBody,
  );
  addStandardGroup(
    title: 'GNU General Public License v3.0',
    componentName: 'prism_ui',
    attributions: [
      'prism_ui: https://github.com/chen08209/prism_ui (https://pub.dev/packages/prism_ui)',
      if (prismNotice != null)
        ...prismNotice
            .split('\n')
            .map((l) => l.trim())
            .where((l) => l.startsWith('- ')),
    ],
    body: gpl3Text,
  );

  // Author-free canonical license texts collected from bundled crate files.
  final canonicalTexts = _collectCanonicalTexts(runtimeCrates);

  for (final crate in runtimeCrates) {
    final dir = Directory(p.dirname(crate.manifestPath));
    final files = dir.existsSync()
        ? _findLicenseFiles(dir, crate.license)
        : const <File>[];

    final addedTitles = <String>[];

    if (files.isNotEmpty) {
      for (final file in files) {
        final raw = _readTextLossy(file);
        if (raw.trim().isEmpty) continue;
        final filename = p.basename(file.path);
        var title = _inferTitleFromFileAndExpr(filename, crate.license, raw);

        // `anymap3` COPYING only points to BlueOak/MIT/Apache-2.0; elect MIT.
        if (title == 'Blue Oak Model License 1.0.0' &&
            _exprMentions(crate.license ?? '', 'MIT')) {
          title = 'MIT License';
        }

        if (_standardBodyFor(title, canonicalTexts, gpl3Text)
            case final body?) {
          final attributions = _extractAttributions(raw);
          addStandardGroup(
            title: title,
            componentName: crate.name,
            attributions: attributions,
            body: body,
          );
        } else {
          final normalizedTitle = title == 'Apache-2.0 AND ISC'
              ? 'NOTICE'
              : title;
          addRawBlock(
            title: normalizedTitle,
            componentName: crate.name,
            text: raw,
          );
        }
        addedTitles.add(title);
      }

      // Some AND-licensed crates omit the secondary permissive license file.
      final exprUpper = (crate.license ?? '').toUpperCase();
      if (exprUpper.contains(' AND ') &&
          exprUpper.contains('MIT') &&
          !addedTitles.any((t) => t.toUpperCase().contains('MIT')) &&
          !addedTitles.any((t) => t.toUpperCase().contains('APACHE'))) {
        addStandardGroup(
          title: 'MIT License',
          componentName: crate.name,
          attributions: [_defaultCopyright(crate)],
          body: _mitBody,
        );
      }
    } else {
      final fallback = _resolveFallbackLicense(crate, canonicalTexts, gpl3Text);
      if (fallback == null) {
        stderr.writeln(
          'Warning: no license text found for ${crate.name} (${crate.version}) '
          '[${crate.license ?? crate.licenseFile ?? 'unknown'}]',
        );
        continue;
      }
      addStandardGroup(
        title: fallback.title,
        componentName: crate.name,
        attributions: fallback.attributions,
        body: fallback.body,
      );
    }
  }

  final sortedComponents =
      componentTitles.entries.map((entry) {
          final titles = entry.value;
          final display = titles.length > 1
              ? 'Multiple License'
              : titles.isEmpty
              ? 'Unknown License'
              : _shortComponentLicense(titles.first);
          return _NoticeComponent(name: entry.key, license: display);
        }).toList()
        ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

  final sortedGroups = licenseGroups.values.toList()
    ..sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
  for (final group in sortedGroups) {
    group.componentsList = group.components.toList()
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    group.attributionsList = group.attributions.toList();
  }
  extraBlocks.sort((a, b) {
    final cmp = a.title.toLowerCase().compareTo(b.title.toLowerCase());
    if (cmp != 0) return cmp;
    return a.components.first.toLowerCase().compareTo(
      b.components.first.toLowerCase(),
    );
  });

  final buf = StringBuffer()
    ..writeln(
      'NOTICES FOR THIRD PARTY SOFTWARE THAT MAY BE CONTAINED IN PORTIONS OF THIS PRODUCT.',
    )
    ..writeln()
    ..writeln('COMPONENTS:')
    ..writeln();

  for (final component in sortedComponents) {
    buf.writeln('${component.name} : ${component.license}');
  }

  buf
    ..writeln()
    ..writeln()
    ..writeln('LICENSES:')
    ..writeln();

  for (final group in sortedGroups) {
    buf
      ..writeln('---')
      ..writeln()
      ..writeln(group.title)
      ..writeln('(${group.componentsList.join(', ')})')
      ..writeln();
    if (group.attributionsList.isNotEmpty) {
      for (final line in group.attributionsList) {
        buf.writeln(line);
      }
      buf.writeln();
    }
    buf
      ..writeln(group.body)
      ..writeln();
  }

  for (final block in extraBlocks) {
    final comps = block.components.toList()
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    buf
      ..writeln('---')
      ..writeln()
      ..writeln(block.title)
      ..writeln('(${comps.join(', ')})')
      ..writeln()
      ..writeln(block.text)
      ..writeln();
  }

  final outFile = File(outputPath);
  outFile.parent.createSync(recursive: true);
  outFile.writeAsStringSync(buf.toString());

  stdout.writeln(
    'Generated ${p.relative(outputPath, from: rootDir.path)}: '
    '${sortedComponents.length} components, '
    '${sortedGroups.length + extraBlocks.length} license blocks '
    '(${outFile.lengthSync()} bytes)',
  );
}

class _NoticeComponent {
  const _NoticeComponent({required this.name, required this.license});
  final String name;
  final String license;
}

class _LicenseGroup {
  _LicenseGroup({required this.title, required this.body});
  final String title;
  final String body;
  final Set<String> components = <String>{};
  final Set<String> attributions = <String>{};
  late List<String> componentsList;
  late List<String> attributionsList;
}

class _ExtraBlock {
  _ExtraBlock({required this.title, required this.text});
  final String title;
  final String text;
  final Set<String> components = <String>{};
}

class _CrateInfo {
  const _CrateInfo({
    required this.name,
    required this.version,
    required this.manifestPath,
    required this.license,
    required this.licenseFile,
    required this.authors,
  });

  final String name;
  final String version;
  final String manifestPath;
  final String? license;
  final String? licenseFile;
  final List<String> authors;
}

Map<String, Object?> _runCargoMetadata(String manifestPath) {
  final result = Process.runSync('cargo', [
    'metadata',
    '--format-version',
    '1',
    '--manifest-path',
    manifestPath,
  ], stdoutEncoding: utf8);
  if (result.exitCode != 0) {
    stderr.writeln(result.stderr);
    throw ProcessException(
      'cargo',
      ['metadata', '--format-version', '1', '--manifest-path', manifestPath],
      'cargo metadata failed with exit code ${result.exitCode}',
      result.exitCode,
    );
  }
  return jsonDecode(result.stdout as String) as Map<String, Object?>;
}

List<_CrateInfo> _collectRuntimeExternalCrates(Map<String, Object?> metadata) {
  final rawPackages = (metadata['packages'] as List)
      .cast<Map<String, Object?>>();
  final resolve = metadata['resolve'] as Map<String, Object?>;
  final rawNodes = (resolve['nodes'] as List).cast<Map<String, Object?>>();

  final packagesById = <String, Map<String, Object?>>{
    for (final pkg in rawPackages) pkg['id']! as String: pkg,
  };
  final nodesById = <String, Map<String, Object?>>{
    for (final node in rawNodes) node['id']! as String: node,
  };

  final roots = <String>[
    for (final pkg in rawPackages)
      if (pkg['name'] == 'flspeak_ffi') pkg['id']! as String,
  ];
  if (roots.isEmpty) {
    throw StateError('Root crate flspeak_ffi not found in cargo metadata');
  }

  final seen = <String>{};
  final stack = [...roots];
  while (stack.isNotEmpty) {
    final id = stack.removeLast();
    if (!seen.add(id)) continue;
    final node = nodesById[id];
    if (node == null) continue;
    final deps = (node['deps'] as List).cast<Map<String, Object?>>();
    for (final dep in deps) {
      final depKinds = (dep['dep_kinds'] as List).cast<Map<String, Object?>>();
      // Include normal runtime dependencies only (`kind == null`).
      final isNormal = depKinds.any((dk) => dk['kind'] == null);
      if (isNormal) {
        stack.add(dep['pkg']! as String);
      }
    }
  }

  final crates = <_CrateInfo>[];
  for (final id in seen) {
    final pkg = packagesById[id];
    if (pkg == null || pkg['source'] == null) continue;
    final authors = ((pkg['authors'] as List?) ?? const [])
        .whereType<String>()
        .toList();
    crates.add(
      _CrateInfo(
        name: pkg['name']! as String,
        version: pkg['version']! as String,
        manifestPath: pkg['manifest_path']! as String,
        license: pkg['license'] as String?,
        licenseFile: pkg['license_file'] as String?,
        authors: authors,
      ),
    );
  }
  crates.sort((a, b) {
    final cmp = a.name.toLowerCase().compareTo(b.name.toLowerCase());
    return cmp != 0 ? cmp : a.version.compareTo(b.version);
  });
  return crates;
}

String _readPrismUiGpl3License(Directory rootDir) {
  final dir = _findPubPackageDir(rootDir, 'prism_ui');
  if (dir == null) {
    throw StateError(
      'prism_ui package directory not found in package_config.json',
    );
  }
  final licenseFile = File(p.join(dir.path, 'LICENSE'));
  if (!licenseFile.existsSync()) {
    throw StateError('prism_ui LICENSE file not found at ${licenseFile.path}');
  }
  return _normalizeText(_readTextLossy(licenseFile));
}

String? _readPrismUiNotice(Directory rootDir) {
  final dir = _findPubPackageDir(rootDir, 'prism_ui');
  if (dir == null) return null;
  final noticeFile = File(p.join(dir.path, 'NOTICE'));
  if (!noticeFile.existsSync()) return null;
  return _normalizeText(_readTextLossy(noticeFile));
}

Directory? _findPubPackageDir(Directory rootDir, String packageName) {
  final configFile = File(
    p.join(rootDir.path, '.dart_tool', 'package_config.json'),
  );
  if (!configFile.existsSync()) return null;
  final config =
      jsonDecode(configFile.readAsStringSync()) as Map<String, Object?>;
  final packages = (config['packages'] as List).cast<Map<String, Object?>>();
  for (final pkg in packages) {
    if (pkg['name'] != packageName) continue;
    final uri = Uri.parse(pkg['rootUri']! as String);
    final resolved = uri.isAbsolute
        ? uri
        : configFile.parent.uri.resolveUri(uri);
    return Directory.fromUri(resolved);
  }
  return null;
}

List<File> _findLicenseFiles(Directory dir, String? licenseExpr) {
  final candidates = dir.listSync(followLinks: false).whereType<File>().where((
    f,
  ) {
    final upper = p.basename(f.path).toUpperCase();
    if (upper.contains('COMMERCIAL')) return false;
    return upper.contains('LICENSE') ||
        upper.contains('LICENCE') ||
        upper.contains('COPYING') ||
        upper.contains('NOTICE');
  }).toList()..sort((a, b) => p.basename(a.path).compareTo(p.basename(b.path)));

  if (candidates.length <= 1) return candidates;

  // Keep all non-commercial license files for AND expressions to preserve terms.
  final hasAnd = (licenseExpr ?? '').toUpperCase().contains(' AND ');
  if (hasAnd) return candidates;

  // For OR dual-licensed crates, elect a single permissive license file.
  const preference = <String>[
    'MIT',
    'APACHE',
    'BSD-3',
    'BSD-2',
    'BSD',
    'ISC',
    'ZLIB',
    '0BSD',
    'UNLICENSE',
    'BLUEOAK',
    'MPL',
    'UNICODE',
    'CDLA',
    'BOOST',
    'BSL',
  ];
  for (final token in preference) {
    final match = candidates.where((f) {
      final upper = p.basename(f.path).toUpperCase();
      return !upper.contains('NOTICE') && upper.contains(token);
    });
    if (match.isNotEmpty) {
      final selected = <File>[match.first];
      if (token == 'APACHE') {
        selected.addAll(
          candidates.where(
            (f) => p.basename(f.path).toUpperCase().contains('NOTICE'),
          ),
        );
      }
      return selected;
    }
  }
  return [candidates.first];
}

Map<String, String> _collectCanonicalTexts(List<_CrateInfo> crates) {
  final result = <String, String>{};
  for (final crate in crates) {
    final dir = Directory(p.dirname(crate.manifestPath));
    if (!dir.existsSync()) continue;
    for (final file in dir.listSync(followLinks: false).whereType<File>()) {
      final upper = p.basename(file.path).toUpperCase();
      if (upper.contains('COMMERCIAL')) continue;
      if (!upper.contains('LICENSE') &&
          !upper.contains('LICENCE') &&
          !upper.contains('COPYING')) {
        continue;
      }
      final raw = _normalizeText(_readTextLossy(file));
      if (raw.isEmpty) continue;
      if (!result.containsKey('Apache-2.0') &&
          raw.contains('Apache License') &&
          raw.contains('Version 2.0, January 2004') &&
          raw.contains('END OF TERMS AND CONDITIONS')) {
        result['Apache-2.0'] = raw;
      }
      if (!result.containsKey('AGPL-3.0') &&
          raw.contains('GNU AFFERO GENERAL PUBLIC LICENSE')) {
        result['AGPL-3.0'] = raw;
      }
      if (!result.containsKey('MPL-2.0') &&
          raw.contains('Mozilla Public License Version 2.0')) {
        result['MPL-2.0'] = raw;
      }
      if (!result.containsKey('Unicode-3.0') &&
          raw.contains('UNICODE LICENSE V3')) {
        result['Unicode-3.0'] = raw;
      }
      if (!result.containsKey('Unlicense') &&
          raw.contains('This is free and unencumbered software')) {
        result['Unlicense'] = raw;
      }
      if (!result.containsKey('CDLA-Permissive-2.0') &&
          raw.contains('Community Data License Agreement')) {
        result['CDLA-Permissive-2.0'] = raw;
      }
    }
  }
  return result;
}

String? _standardBodyFor(
  String title,
  Map<String, String> canonicalTexts,
  String gpl3Text,
) {
  return switch (_canonicalLicenseTitle(title)) {
    'MIT License' => _mitBody,
    'Apache License 2.0' => canonicalTexts['Apache-2.0'],
    'BSD 3-Clause' => _bsd3Body,
    'BSD 2-Clause' => _bsd2Body,
    'ISC License' => _iscBody,
    'Zlib License' => _zlibBody,
    'Mozilla Public License 2.0' => canonicalTexts['MPL-2.0'] ?? _mpl2Text,
    'Unicode License 3.0' => canonicalTexts['Unicode-3.0'],
    'GNU General Public License v3.0' => gpl3Text,
    'GNU Affero General Public License v3.0' => canonicalTexts['AGPL-3.0'],
    'CDLA-Permissive-2.0' => canonicalTexts['CDLA-Permissive-2.0'],
    'The Unlicense' => canonicalTexts['Unlicense'],
    _ => null,
  };
}

({String title, List<String> attributions, String body})?
_resolveFallbackLicense(
  _CrateInfo crate,
  Map<String, String> canonicalTexts,
  String gpl3Text,
) {
  final expr = crate.license ?? '';
  final copyright = _defaultCopyright(crate);

  if (_exprMentions(expr, 'MIT')) {
    return (title: 'MIT License', attributions: [copyright], body: _mitBody);
  }
  if (_exprMentions(expr, 'Apache-2.0') &&
      canonicalTexts['Apache-2.0'] != null) {
    return (
      title: 'Apache License 2.0',
      attributions: const [],
      body: canonicalTexts['Apache-2.0']!,
    );
  }
  if (_exprMentions(expr, 'MPL-2.0')) {
    return (
      title: 'Mozilla Public License 2.0',
      attributions: const [],
      body: canonicalTexts['MPL-2.0'] ?? _mpl2Text,
    );
  }
  if (_exprMentions(expr, 'Unicode-3.0') &&
      canonicalTexts['Unicode-3.0'] != null) {
    return (
      title: 'Unicode License 3.0',
      attributions: const [],
      body: canonicalTexts['Unicode-3.0']!,
    );
  }
  if (_exprMentions(expr, 'Zlib')) {
    return (title: 'Zlib License', attributions: [copyright], body: _zlibBody);
  }
  if (_exprMentions(expr, 'BSD-3-Clause')) {
    return (title: 'BSD 3-Clause', attributions: [copyright], body: _bsd3Body);
  }
  if (_exprMentions(expr, 'BSD-2-Clause')) {
    return (title: 'BSD 2-Clause', attributions: [copyright], body: _bsd2Body);
  }
  if (_exprMentions(expr, 'ISC')) {
    return (title: 'ISC License', attributions: [copyright], body: _iscBody);
  }
  if (_exprMentions(expr, 'GPL-3.0-only') || _exprMentions(expr, 'GPL-3.0')) {
    return (
      title: 'GNU General Public License v3.0',
      attributions: [copyright],
      body: gpl3Text,
    );
  }
  if (_exprMentions(expr, 'Unlicense') && canonicalTexts['Unlicense'] != null) {
    return (
      title: 'The Unlicense',
      attributions: const [],
      body: canonicalTexts['Unlicense']!,
    );
  }
  return null;
}

String _defaultCopyright(_CrateInfo crate) {
  final authorLabel = crate.authors.isNotEmpty
      ? crate.authors.join(', ')
      : '${crate.name} contributors';
  return 'Copyright (c) $authorLabel';
}

final _copyrightPattern = RegExp(
  r'^(?:Copyright\b|\(c\)|\(C\)|©|Portions copyright\b|Written by\b|All rights reserved\b)',
  caseSensitive: false,
);

List<String> _extractAttributions(String raw) {
  final result = <String>[];
  final lines = raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n').split('\n');
  for (final rawLine in lines) {
    final trimmed = rawLine.trim();
    if (trimmed.isEmpty) continue;
    if (_copyrightPattern.hasMatch(trimmed) &&
        !_isBoilerplateAttribution(trimmed)) {
      result.add(trimmed);
    }
  }
  return result;
}

bool _isBoilerplateAttribution(String line) {
  final lower = line.toLowerCase();
  return lower.contains('[yyyy]') ||
      lower.contains('[name of copyright owner]') ||
      lower.contains('free software foundation, inc.') ||
      lower.contains('copyright notice and this permission notice') ||
      lower.contains('copyright notices, patent notices') ||
      lower.contains('copyright holder nor the names') ||
      lower.contains('copyright owner or entity') ||
      lower.contains('copyright license') ||
      lower.contains('copyright (c) <year>') ||
      lower.contains('copyright (c) 20xx');
}

bool _exprMentions(String expr, String token) =>
    RegExp('(?<![A-Za-z0-9.-])${RegExp.escape(token)}(?![A-Za-z0-9.-])')
        .hasMatch(expr);

String _canonicalLicenseTitle(String raw) => switch (raw.trim()) {
  'GPL-3.0' || 'GPL-3.0-only' => 'GNU General Public License v3.0',
  'AGPL-3.0' || 'AGPL-3.0-only' => 'GNU Affero General Public License v3.0',
  'GPL-2.0' || 'GPL-2.0-only' => 'GNU General Public License v2.0',
  _ => raw.trim(),
};

String _shortComponentLicense(String canonicalTitle) =>
    switch (canonicalTitle) {
      'GNU General Public License v3.0' => 'GPL-3.0',
      'GNU Affero General Public License v3.0' => 'AGPL-3.0',
      'GNU General Public License v2.0' => 'GPL-2.0',
      _ => canonicalTitle,
    };

String _inferTitleFromFileAndExpr(
  String filename,
  String? expr,
  String content,
) {
  final upperName = filename.toUpperCase();
  if (upperName.contains('NOTICE')) return 'NOTICE';
  if (upperName.contains('AGPL') ||
      content.contains('GNU AFFERO GENERAL PUBLIC LICENSE')) {
    return 'GNU Affero General Public License v3.0';
  }
  if (upperName.contains('GPLV3') ||
      upperName.contains('GPL-3') ||
      content.contains(
        'GNU GENERAL PUBLIC LICENSE\n                       Version 3',
      )) {
    return 'GNU General Public License v3.0';
  }
  if (upperName.contains('GPLV2') ||
      upperName.contains('GPL-2') ||
      content.contains(
        'GNU GENERAL PUBLIC LICENSE\n                       Version 2',
      )) {
    return 'GNU General Public License v2.0';
  }
  if (upperName.contains('APACHE') ||
      (content.contains('Apache License') &&
          content.contains('Version 2.0, January 2004'))) {
    return 'Apache License 2.0';
  }
  if (upperName.contains('MIT') ||
      content.contains('Permission is hereby granted, free of charge')) {
    return 'MIT License';
  }
  if (upperName.contains('MPL') ||
      content.contains('Mozilla Public License Version 2.0')) {
    return 'Mozilla Public License 2.0';
  }
  if (upperName.contains('UNICODE') || content.contains('UNICODE LICENSE V3')) {
    return 'Unicode License 3.0';
  }
  if (upperName.contains('0BSD') ||
      content.contains('Zero-Clause BSD') ||
      content.contains(
        'Permission to use, copy, modify, and/or distribute this software for any\npurpose with or without fee is hereby granted.',
      )) {
    return 'BSD Zero Clause License';
  }
  if (upperName.contains('BSD-3') ||
      (content.contains('Redistribution and use in source and binary forms') &&
          content.contains('Neither the name of'))) {
    return 'BSD 3-Clause';
  }
  if (upperName.contains('BSD-2') ||
      content.contains('Redistribution and use in source and binary forms')) {
    return 'BSD 2-Clause';
  }
  if (upperName.contains('ISC') ||
      content.contains(
        'Permission to use, copy, modify, and/or distribute this software',
      )) {
    return 'ISC License';
  }
  if (upperName.contains('ZLIB') ||
      content.contains("This software is provided 'as-is'")) {
    return 'Zlib License';
  }
  if (upperName.contains('UNLICENSE') ||
      content.contains('This is free and unencumbered software')) {
    return 'The Unlicense';
  }
  if (upperName.contains('CDLA') ||
      content.contains('Community Data License Agreement')) {
    return 'CDLA-Permissive-2.0';
  }
  if (upperName.contains('BOOST') ||
      content.contains('Boost Software License')) {
    return 'Boost Software License 1.0';
  }
  if (upperName.contains('BLUEOAK') ||
      content.contains('Blue Oak Model License')) {
    return 'Blue Oak Model License 1.0.0';
  }
  return expr?.trim().isNotEmpty == true ? expr!.trim() : filename;
}

String _readTextLossy(File file) =>
    utf8.decode(file.readAsBytesSync(), allowMalformed: true);

String _normalizeText(String text) {
  final lines = text
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n')
      .split('\n')
      .map((line) => line.trimRight())
      .toList();
  while (lines.isNotEmpty && lines.first.isEmpty) {
    lines.removeAt(0);
  }
  while (lines.isNotEmpty && lines.last.isEmpty) {
    lines.removeLast();
  }
  return lines.join('\n');
}

const _mitBody =
    'Permission is hereby granted, free of charge, to any person obtaining a copy\n'
    'of this software and associated documentation files (the "Software"), to deal\n'
    'in the Software without restriction, including without limitation the rights\n'
    'to use, copy, modify, merge, publish, distribute, sublicense, and/or sell\n'
    'copies of the Software, and to permit persons to whom the Software is\n'
    'furnished to do so, subject to the following conditions:\n\n'
    'The above copyright notice and this permission notice shall be included in all\n'
    'copies or substantial portions of the Software.\n\n'
    'THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR\n'
    'IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,\n'
    'FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE\n'
    'AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER\n'
    'LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,\n'
    'OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE\n'
    'SOFTWARE.';

const _zlibBody =
    'This software is provided \'as-is\', without any express or implied\n'
    'warranty. In no event will the authors be held liable for any damages\n'
    'arising from the use of this software.\n\n'
    'Permission is granted to anyone to use this software for any purpose,\n'
    'including commercial applications, and to alter it and redistribute it\n'
    'freely, subject to the following restrictions:\n\n'
    '1. The origin of this software must not be misrepresented; you must not\n'
    '   claim that you wrote the original software. If you use this software\n'
    '   in a product, an acknowledgment in the product documentation would be\n'
    '   appreciated but is not required.\n'
    '2. Altered source versions must be plainly marked as such, and must not be\n'
    '   misrepresented as being the original software.\n'
    '3. This notice may not be removed or altered from any source distribution.';

const _bsd3Body =
    'Redistribution and use in source and binary forms, with or without\n'
    'modification, are permitted provided that the following conditions are met:\n\n'
    '1. Redistributions of source code must retain the above copyright notice, this\n'
    '   list of conditions and the following disclaimer.\n\n'
    '2. Redistributions in binary form must reproduce the above copyright notice,\n'
    '   this list of conditions and the following disclaimer in the documentation\n'
    '   and/or other materials provided with the distribution.\n\n'
    '3. Neither the name of the copyright holder nor the names of its\n'
    '   contributors may be used to endorse or promote products derived from\n'
    '   this software without specific prior written permission.\n\n'
    'THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"\n'
    'AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE\n'
    'IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE\n'
    'DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE\n'
    'FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL\n'
    'DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR\n'
    'SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER\n'
    'CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY,\n'
    'OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE\n'
    'OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.';

const _bsd2Body =
    'Redistribution and use in source and binary forms, with or without\n'
    'modification, are permitted provided that the following conditions are met:\n\n'
    '1. Redistributions of source code must retain the above copyright notice, this\n'
    '   list of conditions and the following disclaimer.\n\n'
    '2. Redistributions in binary form must reproduce the above copyright notice,\n'
    '   this list of conditions and the following disclaimer in the documentation\n'
    '   and/or other materials provided with the distribution.\n\n'
    'THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"\n'
    'AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE\n'
    'IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE\n'
    'DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE\n'
    'FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL\n'
    'DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR\n'
    'SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER\n'
    'CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY,\n'
    'OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE\n'
    'OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.';

const _iscBody =
    'Permission to use, copy, modify, and/or distribute this software for any\n'
    'purpose with or without fee is hereby granted, provided that the above\n'
    'copyright notice and this permission notice appear in all copies.\n\n'
    'THE SOFTWARE IS PROVIDED "AS IS" AND THE AUTHOR DISCLAIMS ALL WARRANTIES WITH\n'
    'REGARD TO THIS SOFTWARE INCLUDING ALL IMPLIED WARRANTIES OF MERCHANTABILITY\n'
    'AND FITNESS. IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR ANY SPECIAL, DIRECT,\n'
    'INDIRECT, OR CONSEQUENTIAL DAMAGES OR ANY DAMAGES WHATSOEVER RESULTING FROM\n'
    'LOSS OF USE, DATA OR PROFITS, WHETHER IN AN ACTION OF CONTRACT, NEGLIGENCE OR\n'
    'OTHER TORTIOUS ACTION, ARISING OUT OF OR IN CONNECTION WITH THE USE OR\n'
    'PERFORMANCE OF THIS SOFTWARE.';

const _mpl2Text = '''Mozilla Public License Version 2.0
==================================

1. Definitions
--------------

1.1. "Contributor"
    means each individual or legal entity that creates, contributes to
    the creation of, or owns Covered Software.

1.2. "Contributor Version"
    means the combination of the Contributions of others (if any) used
    by a Contributor and that particular Contributor's Contribution.

1.3. "Contribution"
    means Covered Software of a particular Contributor.

1.4. "Covered Software"
    means Source Code Form to which the initial Contributor has attached
    the notice in Exhibit A, the Executable Form of such Source Code
    Form, and Modifications of such Source Code Form, in each case
    including portions thereof.

1.5. "Incompatible With Secondary Licenses"
    means

    (a) that the initial Contributor has attached the notice described
        in Exhibit B to the Covered Software; or

    (b) that the Covered Software was made available under the terms of
        version 1.1 or earlier of the License, but not also under the
        terms of a Secondary License.

1.6. "Executable Form"
    means any form of the work other than Source Code Form.

1.7. "Larger Work"
    means a work that combines Covered Software with other material, in
    a separate file or files, that is not Covered Software.

1.8. "License"
    means this document.

1.9. "Licensable"
    means having the right to grant, to the maximum extent possible,
    whether at the time of the initial grant or subsequently, any and
    all of the rights conveyed by this License.

1.10. "Modifications"
    means any of the following:

    (a) any file in Source Code Form that results from an addition to,
        deletion from, or modification of the contents of Covered
        Software; or

    (b) any new file in Source Code Form that contains any Covered
        Software.

1.11. "Patent Claims" of a Contributor
    means any patent claim(s), including without limitation, method,
    process, and apparatus claims, in any patent Licensable by such
    Contributor that would be infringed, but for the grant of the
    License, by the making, using, selling, offering for sale, having
    made, import, or transfer of either its Contributions or its
    Contributor Version.

1.12. "Secondary License"
    means either the GNU General Public License, Version 2.0, the GNU
    Lesser General Public License, Version 2.1, the GNU Affero General
    Public License, Version 3.0, or any later versions of those
    licenses.

1.13. "Source Code Form"
    means the form of the work preferred for making modifications.

1.14. "You" (or "Your")
    means an individual or a legal entity exercising rights under this
    License. For legal entities, "You" includes any entity that
    controls, is controlled by, or is under common control with You. For
    purposes of this definition, "control" means (a) the power, direct
    or indirect, to cause the direction or management of such entity,
    whether by contract or otherwise, or (b) ownership of more than
    fifty percent (50%) of the outstanding shares or beneficial
    ownership of such entity.

2. License Grants and Conditions
--------------------------------

2.1. Grants

Each Contributor hereby grants You a world-wide, royalty-free,
non-exclusive license:

(a) under intellectual property rights (other than patent or trademark)
    Licensable by such Contributor to use, reproduce, make available,
    modify, display, perform, distribute, and otherwise exploit its
    Contributions, either on an unmodified basis, with Modifications, or
    as part of a Larger Work; and

(b) under Patent Claims of such Contributor to make, use, sell, offer
    for sale, have made, import, and otherwise transfer either its
    Contributions or its Contributor Version.

2.2. Effective Date

The licenses granted in Section 2.1 with respect to any Contribution
become effective for each Contribution on the date the Contributor first
distributes such Contribution.

2.3. Limitations on Grant Scope

The licenses granted in this Section 2 are the only rights granted under
this License. No additional rights or licenses will be implied from the
distribution or licensing of Covered Software under this License.
Notwithstanding Section 2.1(b) above, no patent license is granted by a
Contributor:

(a) for any code that a Contributor has removed from Covered Software;
    or

(b) for infringements caused by: (i) Your and any other third party's
    modifications of Covered Software, or (ii) the combination of its
    Contributions with other software (except as part of its Contributor
    Version); or

(c) under Patent Claims infringed by Covered Software in the absence of
    its Contributions.

This License does not grant any rights in the trademarks, service marks,
or logos of any Contributor (except as may be necessary to comply with
the notice requirements in Section 3.4).

2.4. Subsequent Licenses

No Contributor makes additional grants as a result of Your choice to
distribute the Covered Software under a subsequent version of this
License (see Section 10.2) or under the terms of a Secondary License (if
permitted under the terms of Section 3.3).

2.5. Representation

Each Contributor represents that the Contributor believes its
Contributions are its original creation(s) or it has sufficient rights
to grant the rights to its Contributions conveyed by this License.

2.6. Fair Use

This License is not intended to limit any rights You have under
applicable copyright doctrines of fair use, fair dealing, or other
equivalents.

2.7. Conditions

Sections 3.1, 3.2, 3.3, and 3.4 are conditions of the licenses granted
in Section 2.1.

3. Responsibilities
-------------------

3.1. Distribution of Source Form

All distribution of Covered Software in Source Code Form, including any
Modifications that You create or to which You contribute, must be under
the terms of this License. You must inform recipients that the Source
Code Form of the Covered Software is governed by the terms of this
License, and how they can obtain a copy of this License. You may not
attempt to alter or restrict the recipients' rights in the Source Code
Form.

3.2. Distribution of Executable Form

If You distribute Covered Software in Executable Form then:

(a) such Covered Software must also be made available in Source Code
    Form, as described in Section 3.1, and You must inform recipients of
    the Executable Form how they can obtain a copy of such Source Code
    Form by reasonable means in a timely manner, at a charge no more
    than the cost of distribution to the recipient; and

(b) You may distribute such Executable Form under the terms of this
    License, or sublicense it under different terms, provided that the
    license for the Executable Form does not attempt to limit or alter
    the recipients' rights in the Source Code Form under this License.

3.3. Distribution of a Larger Work

You may create and distribute a Larger Work under terms of Your choice,
provided that You also comply with the requirements of this License for
the Covered Software. If the Larger Work is a combination of Covered
Software with a work governed by one or more Secondary Licenses, and the
Covered Software is not Incompatible With Secondary Licenses, this
License permits You to additionally distribute such Covered Software
under the terms of such Secondary License(s), so that the recipient of
the Larger Work may, at their option, further distribute the Covered
Software under the terms of either this License or such Secondary
License(s).

3.4. Notices

You may not remove or alter the substance of any license notices
(including copyright notices, patent notices, disclaimers of warranty,
or limitations of liability) contained within the Source Code Form of
the Covered Software, except that You may alter any license notices to
the extent required to remedy known factual inaccuracies.

3.5. Application of Additional Terms

You may choose to offer, and to charge a fee for, warranty, support,
indemnity or liability obligations to one or more recipients of Covered
Software. However, You may do so only on Your own behalf, and not on
behalf of any Contributor. You must make it absolutely clear that any
such warranty, support, indemnity, or liability obligation is offered by
You alone, and You hereby agree to indemnify every Contributor for any
liability incurred by such Contributor as a result of warranty, support,
indemnity or liability terms You offer. You may include additional
disclaimers of warranty and limitations of liability specific to any
jurisdiction.

4. Inability to Comply Due to Statute or Regulation
---------------------------------------------------

If it is impossible for You to comply with any of the terms of this
License with respect to some or all of the Covered Software due to
statute, judicial order, or regulation then You must: (a) comply with
the terms of this License to the maximum extent possible; and (b)
describe the limitations and the code they affect. Such description must
be placed in a text file included with all distributions of the Covered
Software under this License. Except to the extent prohibited by statute
or regulation, such description must be sufficiently detailed for a
recipient of ordinary skill to be able to understand it.

5. Termination
--------------

5.1. The rights granted under this License will terminate automatically
if You fail to comply with any of its terms. However, if You become
compliant, then the rights granted under this License from a particular
Contributor are reinstated (a) provisionally, unless and until such
Contributor explicitly and finally terminates Your grants, and (b) on an
ongoing basis, if such Contributor fails to notify You of the
non-compliance by some reasonable means prior to 60 days after You have
come back into compliance. Moreover, Your grants from a particular
Contributor are reinstated on an ongoing basis if such Contributor
notifies You of the non-compliance by some reasonable means, this is the
first time You have received notice of non-compliance with this License
from such Contributor, and You become compliant prior to 30 days after
Your receipt of the notice.

5.2. If You initiate litigation against any entity by asserting a patent
infringement claim (excluding declaratory judgment actions,
counter-claims, and cross-claims) alleging that a Contributor Version
directly or indirectly infringes any patent, then the rights granted to
You by any and all Contributors for the Covered Software under Section
2.1 of this License shall terminate.

5.3. In the event of termination under Sections 5.1 or 5.2 above, all
end user license agreements (excluding distributors and resellers) which
have been validly granted by You or Your distributors under this License
prior to termination shall survive termination.

************************************************************************
*                                                                      *
*  6. Disclaimer of Warranty                                           *
*  -------------------------                                           *
*                                                                      *
*  Covered Software is provided under this License on an "as is"       *
*  basis, without warranty of any kind, either expressed, implied, or  *
*  statutory, including, without limitation, warranties that the       *
*  Covered Software is free of defects, merchantable, fit for a        *
*  particular purpose or non-infringing. The entire risk as to the     *
*  quality and performance of the Covered Software is with You.        *
*  Should any Covered Software prove defective in any respect, You     *
*  (not any Contributor) assume the cost of any necessary servicing,   *
*  repair, or correction. This disclaimer of warranty constitutes an   *
*  essential part of this License. No use of any Covered Software is   *
*  authorized under this License except under this disclaimer.         *
*                                                                      *
************************************************************************

************************************************************************
*                                                                      *
*  7. Limitation of Liability                                          *
*  --------------------------                                          *
*                                                                      *
*  Under no circumstances and under no legal theory, whether tort      *
*  (including negligence), contract, or otherwise, shall any           *
*  Contributor, or anyone who distributes Covered Software as          *
*  permitted above, be liable to You for any direct, indirect,         *
*  special, incidental, or consequential damages of any character      *
*  including, without limitation, damages for lost profits, loss of    *
*  goodwill, work stoppage, computer failure or malfunction, or any    *
*  and all other commercial damages or losses, even if such party      *
*  shall have been informed of the possibility of such damages. This   *
*  limitation of liability shall not apply to liability for death or   *
*  personal injury resulting from such party's negligence to the       *
*  extent applicable law prohibits such limitation. Some               *
*  jurisdictions do not allow the exclusion or limitation of           *
*  incidental or consequential damages, so this exclusion and          *
*  limitation may not apply to You.                                    *
*                                                                      *
************************************************************************

8. Litigation
-------------

Any litigation relating to this License may be brought only in the
courts of a jurisdiction where the defendant maintains its principal
place of business and such litigation shall be governed by laws of that
jurisdiction, without reference to its conflict-of-law provisions.
Nothing in this Section shall prevent a party's ability to bring
cross-claims or counter-claims.

9. Miscellaneous
----------------

This License represents the complete agreement concerning the subject
matter hereof. If any provision of this License is held to be
unenforceable, such provision shall be reformed only to the extent
necessary to make it enforceable. Any law or regulation which provides
that the language of a contract shall be construed against the drafter
shall not be used to construe this License against a Contributor.

10. Versions of the License
---------------------------

10.1. New Versions

Mozilla Foundation is the license steward. Except as provided in Section
10.3, no one other than the license steward has the right to modify or
publish new versions of this License. Each version will be given a
distinguishing version number.

10.2. Effect of New Versions

You may distribute the Covered Software under the terms of the version
of the License under which You originally received the Covered Software,
or under the terms of any subsequent version published by the license
steward.

10.3. Modified Versions

If you create software not governed by this License, and you want to
create a new license for such software, you may create and use a
modified version of this License if you rename the license and remove
any references to the name of the license steward (except to note that
such modified license differs from this License).

10.4. Distributing Source Code Form that is Incompatible With Secondary
Licenses

If You choose to distribute Source Code Form that is Incompatible With
Secondary Licenses under the terms of this version of the License, the
notice described in Exhibit B of this License must be attached.

Exhibit A - Source Code Form License Notice
-------------------------------------------

  This Source Code Form is subject to the terms of the Mozilla Public
  License, v. 2.0. If a copy of the MPL was not distributed with this
  file, You can obtain one at http://mozilla.org/MPL/2.0/.

If it is not possible or desirable to put the notice in a particular
file, then You may include the notice in a location (such as a LICENSE
file in a relevant directory) where a recipient would be likely to look
for such a notice.

You may add additional accurate notices of copyright ownership.

Exhibit B - "Incompatible With Secondary Licenses" Notice
---------------------------------------------------------

  This Source Code Form is "Incompatible With Secondary Licenses", as
  defined by the Mozilla Public License, v. 2.0.''';
