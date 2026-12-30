import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'check_repo_rules.dart';

void main() {
  group('scanDartFile', () {
    test('flags tooltips, SnackBar, flutter/material, arc corners including BoxDecoration(borderRadius:), timing hacks, and controller logging', () {
      const source = '''
import 'package:flutter/material.dart';

void demo() {
  Tooltip(message: 'x', child: const SizedBox());
  IconButton(tooltip: 'y', onPressed: null, icon: const SizedBox());
  SnackBar(content: const Text('z'));
  ClipRRect(child: const SizedBox());
  RoundedRectangleBorder();
  BoxDecoration(color: Colors.red, borderRadius: BorderRadius.circular(8));
  Future.delayed(Duration.zero);
  Future.microtask(() {});
  scheduleMicrotask(() {});
  logInfo('connected');
}
''';

      final violations = scanDartFile('lib/core/providers.dart', source);
      final rules = violations.map((v) => v.rule).toSet();

      expect(rules, contains('dart-no-tooltip'));
      expect(rules, contains('dart-no-snackbar'));
      expect(rules, contains('dart-no-flutter-material-import'));
      expect(rules, contains('dart-no-arc-corners'));
      expect(
        violations.where((v) => v.rule == 'dart-no-arc-corners').length,
        3,
      );
      expect(rules, contains('dart-no-timing-hacks'));
      expect(rules, contains('dart-session-controller-no-logging'));

      final partViolations = scanDartFile(
        'lib/core/providers/session_events.dart',
        "void f() { logWarn('oops'); }",
      );
      expect(
        partViolations.map((v) => v.rule),
        contains('dart-session-controller-no-logging'),
      );
    });

    test('handles Dart raw strings ending in backslash without desynchronizing quotes', () {
      const source = r'''
const sep = r'\';
const escaped = r"trailing\";
void demo() {
  Tooltip(message: 'bad', child: const SizedBox());
  BoxDecoration(borderRadius: BorderRadius.circular(4));
}
''';
      final rules = scanDartFile(
        'lib/features/demo.dart',
        source,
      ).map((v) => v.rule).toSet();
      expect(rules, contains('dart-no-tooltip'));
      expect(rules, contains('dart-no-arc-corners'));
    });

    test(
      'allows BoxDecoration without borderRadius and ignores strings/comments',
      () {
        const source = r'''
// Tooltip SnackBar Future.delayed ClipRRect BoxDecoration(borderRadius: x)
import 'package:material_ui/material_ui.dart';
const doc = 'Tooltip(message: "ok") BoxDecoration(borderRadius: 1)';
final ok = BoxDecoration(border: Border(left: BorderSide(width: 2)));
''';
        expect(scanDartFile('lib/features/demo.dart', source), isEmpty);

        expect(
          scanDartFile(
            r'lib\widgets\scaffold\scaffold.dart',
            'IconButtonData(tooltip: localizations.back);',
          ),
          isEmpty,
        );

        expect(
          scanDartFile(
            r'lib\widgets\window_header.dart',
            'const WidgetStatePropertyAll(RoundedRectangleBorder());',
          ),
          isEmpty,
        );
      },
    );
  });

  group('Rust raw strings and scoped #[cfg(test)] stripping', () {
    test('strips top-level #[cfg(test)] imports without skipping subsequent production code', () {
      const source = '''
#[cfg(test)]
use tsclient_rs::Client;

#[cfg(test)]
fn helper() {
    let _ = Some(1).unwrap();
}

pub fn prod() {
    let _ = Some(2).unwrap();
    let _ = tsclient_rs::escape("x");
}

#[cfg(test)]
mod tests {
    #[test]
    fn ok() {
        let _ = Some(3).unwrap();
    }
}
''';
      final violations = scanRustFfiFile(
        'plugins/flspeak_ffi/rust/src/api/session.rs',
        source,
      );
      expect(violations.length, 2);
      expect(
        violations.map((v) => (v.line, v.rule)).toSet(),
        equals({(10, 'rust-no-unwrap'), (11, 'rust-ffi-no-tsclient')}),
      );
    });
  });

  group('scanTestFile', () {
    test('flags direct string-literal assertions on l10n messages and allows binding or dynamic-parameter checks', () {
      const bad = '''
import 'package:flspeak/l10n/app_localizations.dart';

void main() {
  final zh = lookupAppLocalizations(const Locale('zh'));
  final custom = AppLocalizations.of(context)!;
  expect(zh.aboutTitle, '关于');
  expect(zh.noticeBanDurationMinutes(calc(2)), equals('2 分钟'));
  expect(
    lookupAppLocalizations(const Locale('en')).appName,
    "FlSpeak",
  );
  expect(custom.connectGreetingMorning('Alice'), r'早上好');
  expect(e2eL10nZh.settingsTitle, '设置');
}
''';
      final violations = scanTestFile('test/sample_test.dart', bad);
      expect(violations, hasLength(5));
      expect(
        violations.every((v) => v.rule == 'test-no-l10n-literal-assertion'),
        isTrue,
      );

      const allowed = '''
void main() {
  // expect(l10n.aboutTitle, '关于');
  const note = "expect(l10n.aboutTitle, '关于')";
  final zh = DummyUser('Alice');
  expect(zh.name, 'Alice');
  expect(l10n.localeName, 'zh');
  expect(l10n.aboutTitle, isNotEmpty);
  expect(l10n.noticeBanDurationMinutes(2), contains('2'));
  expect(find.text(l10n.aboutTitle), findsOneWidget);
  expect(describe(l10n), l10n.aboutTitle);
}
''';
      expect(scanTestFile('test/allowed_test.dart', allowed), isEmpty);
    });
  });

  group('scanArbPair', () {
    test('passes when keys align and fails on drift or orphan metadata', () {
      expect(
        scanArbPair(
          'assets/arb/intl_en.arb',
          '{"@@locale": "en", "ok": "OK", "@ok": {}, "muteMic": "Mute microphone"}',
          'assets/arb/intl_zh.arb',
          '{"@@locale": "zh", "ok": "确定", "muteMic": "关闭麦克风"}',
        ),
        isEmpty,
      );

      final violations = scanArbPair(
        'assets/arb/intl_en.arb',
        '{"@@locale": "en", "a": "A", "c": "Undeafen", "@ghost": {}}',
        'assets/arb/intl_zh.arb',
        '{"@@locale": "zh", "b": "挂机", "c": "取消闭麦"}',
      );
      final rules = violations.map((v) => v.rule).toSet();
      expect(rules, contains('arb-key-parity'));
      expect(rules, contains('arb-orphan-metadata'));
      expect(rules, contains('arb-glossary-avoided-term'));
      expect(
        violations.where((v) => v.rule == 'arb-glossary-avoided-term').length,
        2,
      );

      final localAudioViolations = scanArbPair(
        'assets/arb/intl_en.arb',
        '{"@@locale": "en", "v": "Local volume", "m": "Local mute", "c": "Sound cues"}',
        'assets/arb/intl_zh.arb',
        '{"@@locale": "zh", "v": "成员音量", "m": "屏蔽语音", "c": "音效包"}',
      );
      expect(
        localAudioViolations
            .where((v) => v.rule == 'arb-glossary-avoided-term')
            .length,
        3,
      );
    });
  });

  group('scanNoticeCenterPeriods', () {
    test('flags periods across notice* keys, direct/indirect calls, helpers, and literals while allowing decimals, filenames, and ellipsis', () {
      const sources = <String, String>{
        'lib/app.dart': '''
class _Bridge {
  static String _resolveMessage(AppLocalizations l10n, AppNotice notice) =>
      switch (notice.code) {
        NoticeCode.a => l10n.resolvedViaCode,
      };
}
void notifyFromVar(WidgetRef ref, AppLocalizations l10n) {
  final msg = l10n.viaLocalVar;
  ref.read(noticeCenterProvider.notifier).show(msg);
  ref.read(noticeCenterProvider.notifier).show('Literal period.');
}
''',
        'lib/core/providers.dart': '''
String describeHelper(AppLocalizations l10n) => l10n.viaHelper;
void run(WidgetRef ref, AppLocalizations l10n) {
  ref.read(noticeCenterProvider.notifier).show(l10n.directShow);
  _notify(describeHelper(l10n));
  _notify(l10n.allowedDecimalAndFile);
}
''',
      };

      const enJson = '''{
  "@@locale": "en",
  "noticeAutoKey": "Server refused.",
  "directShow": "Failed. Try again",
  "viaLocalVar": "Could not save.",
  "viaHelper": "Helper failed.",
  "resolvedViaCode": "Code notice.",
  "allowedDecimalAndFile": "Limit 1.5 MiB in preferences.json; retrying…",
  "nonNoticeDialog": "Body paragraph with a period."
}''';
      const zhJson = '''{
  "@@locale": "zh",
  "noticeAutoKey": "服务器拒绝。",
  "directShow": "第一句。第二句",
  "viaLocalVar": "无法保存",
  "viaHelper": "辅助失败。",
  "resolvedViaCode": "代码提示。",
  "allowedDecimalAndFile": "上限 1.5 MiB，正在重试…",
  "nonNoticeDialog": "弹窗说明可以有句号。"
}''';

      final violations = scanNoticeCenterPeriods(
        sources,
        'assets/arb/intl_en.arb',
        enJson,
        'assets/arb/intl_zh.arb',
        zhJson,
      );
      expect(violations.every((v) => v.rule == 'arb-notice-no-period'), isTrue);
      final details = violations.map((v) => '${v.path}:${v.detail}').toSet();
      expect(
        details,
        containsAll(<String>[
          'lib/app.dart:NoticeCenter literal message must not contain period punctuation',
          'assets/arb/intl_en.arb:NoticeCenter message "noticeAutoKey" must not contain period punctuation',
          'assets/arb/intl_en.arb:NoticeCenter message "directShow" must not contain period punctuation',
          'assets/arb/intl_en.arb:NoticeCenter message "viaLocalVar" must not contain period punctuation',
          'assets/arb/intl_en.arb:NoticeCenter message "viaHelper" must not contain period punctuation',
          'assets/arb/intl_en.arb:NoticeCenter message "resolvedViaCode" must not contain period punctuation',
          'assets/arb/intl_zh.arb:NoticeCenter message "noticeAutoKey" must not contain period punctuation',
          'assets/arb/intl_zh.arb:NoticeCenter message "directShow" must not contain period punctuation',
          'assets/arb/intl_zh.arb:NoticeCenter message "viaHelper" must not contain period punctuation',
          'assets/arb/intl_zh.arb:NoticeCenter message "resolvedViaCode" must not contain period punctuation',
        ]),
      );
      expect(violations, hasLength(10));
    });
  });

  group('scanReleaseLog', () {
    test(
      'validates header format and heading order across path separators',
      () {
        const valid = '''
# 0.2.0 (2026-12-06): Voice update

Summary line.

## 新增

- Item one.

## 修复

- Item two. @alice
''';
        expect(scanReleaseLog('docs/release/v0.2.0.md', valid), isEmpty);
        expect(scanReleaseLog(r'docs\release\v0.2.0.md', valid), isEmpty);

        const bilingual = '''
# 0.2.0 (2026-12-06): Voice Upgrade

English summary.

## Added

- English item. @alice

## Fixed

- Fixed issue.

## Improved

- Improved experience.

## Other

- Maintenance update.

## Upgrade Notes

- Please restart.

---

# 0.2.0 (2026-12-06): 语音体验升级

中文总述。

## 新增

- 中文条目。@alice

## 修复

- 修复问题。

## 优化

- 提升体验。

## 其他

- 维护更新。

## 升级注意

- 请重新启动。
''';
        expect(scanReleaseLog('docs/release/v0.2.0.md', bilingual), isEmpty);

        const invalid = '''
# 0.2.1 (bad-date): Wrong version

## 修复

## 新增
''';
        final violations = scanReleaseLog('docs/release/v0.2.0.md', invalid);
        expect(violations.length, 2);
        expect(violations.every((v) => v.rule == 'release-log-format'), isTrue);

        const mismatched = '''
# 0.2.0 (2026-12-06): Voice Upgrade

## Added

- English item.

---

# 0.2.0 (2026-12-07): 语音体验升级

## 修复

- 中文修复。
''';
        final mismatchViolations = scanReleaseLog(
          'docs/release/v0.2.0.md',
          mismatched,
        );
        expect(mismatchViolations.length, 2);
        expect(
          mismatchViolations.every((v) => v.rule == 'release-log-format'),
          isTrue,
        );
      },
    );
  });

  group('scanAgentNote', () {
    test('validates path, status, and required sections on POSIX and Windows paths', () {
      const valid = '''
# Agent Note: Demo

Status: implemented

## Problem

Problem text.

## Decision

Decision text.

## Alternatives considered

- **Other**: rejected.
''';
      expect(
        scanAgentNote(
          '.agents/notes/implemented/architecture/2026-12-06-demo.md',
          valid,
        ),
        isEmpty,
      );
      expect(
        scanAgentNote(
          r'.agents\notes\implemented\architecture\2026-12-06-demo.md',
          valid,
        ),
        isEmpty,
      );

      const bad = '''
# Agent Note: Demo

Status: proposed

## Problem

## Proposal
''';
      final rules = scanAgentNote(
        '.agents/notes/implemented/architecture/2026-12-06-demo.md',
        bad,
      ).map((v) => v.rule).toSet();
      expect(rules, contains('agent-note-format'));
    });
  });

  group('scanSkillFile', () {
    test(
      'validates frontmatter and section order on POSIX and Windows paths',
      () {
        const valid = '''
---
name: fls-demo
description: Use when testing.
---

# Demo

## Sources of truth

- Ref

## 工作流步骤

1. Do it

## 验证命令

```sh
echo ok
```

## 报告要求

Report.
''';
        expect(
          scanSkillFile('.agents/skills/fls-demo/SKILL.md', valid),
          isEmpty,
        );
        expect(
          scanSkillFile(r'.agents\skills\fls-demo\SKILL.md', valid),
          isEmpty,
        );

        final violations = scanSkillFile(
          '.agents/skills/fls-demo/SKILL.md',
          '# No frontmatter\n',
        );
        expect(violations, isNotEmpty);
      },
    );
  });

  group('scanDocHygiene', () {
    test('flags file:line references and CoT leakage markers outside code', () {
      const bad = '''
See core/session/src/lib.rs:42 and (decision 7) or 设计稿 §3.
```text
core/session/src/lib.rs:99
```
''';
      final rules = scanDocHygiene(
        'docs/sample.md',
        bad,
      ).map((v) => v.rule).toSet();
      expect(rules, contains('md-no-file-line-refs'));
      expect(rules, contains('md-no-cot-leakage'));
    });
  });

  group('filesystem guards', () {
    test('catches Rust crate boundary, audio logging, host literal, platform security, and CI version drift', () {
      final tmp = Directory.systemTemp.createTempSync('flspeak_rules_test_');
      addTearDown(() => tmp.deleteSync(recursive: true));

      void write(String rel, String content) {
        final f = File(p.join(tmp.path, rel));
        f.parent.createSync(recursive: true);
        f.writeAsStringSync(content);
      }

      write('core/server/Cargo.toml', '[dependencies]\ntokio = "1"\n');
      write('core/audio/Cargo.toml', '[dependencies]\nsession = "0.1"\n');
      write('core/df3-weights/Cargo.toml', '[dependencies]\nserde = "1"\n');
      write('core/session/Cargo.toml', '[dependencies]\ndf3-weights = "0.1"\n');
      write('core/audio/src/capture.rs', 'fn f() { tracing::info!("x"); }\n');
      write(
        'core/session/src/logging.rs',
        'fn init() { NonBlockingBuilder::default().finish(a); }\n',
      );
      write(
        'plugins/flspeak_ffi/rust/src/api/session.rs',
        'use tsclient_rs::Client;\nfn f() { Some(1).unwrap(); }\n',
      );
      write(
        'macos/Runner/Release.entitlements',
        '<dict><key>com.apple.security.temporary-exception.sbpl</key></dict>',
      );
      write(
        'macos/Runner/MainFlutterWindow.swift',
        'NSEvent.addGlobalMonitorForEvents(matching: .keyDown)',
      );
      write(
        'android/app/src/main/AndroidManifest.xml',
        '<uses-permission android:name="android.permission.MANAGE_EXTERNAL_STORAGE"/>',
      );
      write(
        'linux/CMakeLists.txt',
        'pkg_check_modules(APPINDICATOR ayatana-appindicator3-0.1)',
      );
      write(
        '.github/workflows/checks.yml',
        "FLUTTER_VERSION: '3.50.2'\nFRB_CODEGEN_VERSION: '2.13.0'\n",
      );
      write('.github/workflows/ci.yml', "FLUTTER_VERSION: '3.49.0'\n");
      write(
        'plugins/flspeak_ffi/pubspec.yaml',
        'flutter_rust_bridge: 2.12.0\n',
      );
      write('rust-toolchain.toml', '[toolchain]\n');
      write('pubspec.yaml', 'name: flspeak\nversion: 0.1.20+1\n');
      write(
        'Cargo.toml',
        '[workspace]\nmembers = []\n[workspace.package]\nversion = "0.1.19"\n',
      );
      write(
        'README.md',
        '[Download](https://github.com/Dr1mH4X/FlSpeak/releases/download/v0.1.20/flspeak-0.1.19-macos-arm64.dmg)\n',
      );

      final rules = scanRepository(tmp).map((v) => v.rule).toSet();
      expect(rules, contains('rust-server-pure'));
      expect(rules, contains('rust-audio-isolated'));
      expect(rules, contains('rust-df3-weights-pure'));
      expect(rules, contains('rust-df3-weights-audio-only'));
      expect(rules, contains('rust-audio-static-logging'));
      expect(rules, contains('rust-logging-lossy'));
      expect(rules, contains('rust-ffi-no-tsclient'));
      expect(rules, contains('rust-no-unwrap'));
      expect(rules, contains('macos-sandbox-entitlements'));
      expect(rules, contains('macos-no-global-monitor'));
      expect(rules, contains('android-permissions-minimal'));
      expect(rules, contains('linux-no-appindicator'));
      expect(rules, contains('ci-flutter-version-sync'));
      expect(rules, contains('ci-frb-version-sync'));
      expect(rules, contains('app-version-sync'));
      expect(rules, contains('readme-download-version-sync'));
      expect(rules, contains('rust-toolchain-location'));
    });

    test('checkAppVersionConsistency passes when manifests and README links align and catches tag or filename drift', () {
      final tmp = Directory.systemTemp.createTempSync('flspeak_ver_test_');
      addTearDown(() => tmp.deleteSync(recursive: true));

      void write(String rel, String content) {
        final f = File(p.join(tmp.path, rel));
        f.parent.createSync(recursive: true);
        f.writeAsStringSync(content);
      }

      write('pubspec.yaml', 'name: flspeak\nversion: 0.2.0+1\n');
      write(
        'plugins/flspeak_ffi/pubspec.yaml',
        'name: flspeak_ffi\nversion: 0.2.0\n',
      );
      write(
        'core/proto/Cargo.toml',
        '[package]\nname = "proto"\nversion.workspace = true\n',
      );
      write(
        'Cargo.toml',
        '[workspace]\nmembers = ["core/proto"]\n[workspace.package]\nversion = "0.2.0"\nedition = "2024"\n',
      );
      write(
        'Cargo.lock',
        '[[package]]\nname = "proto"\nversion = "0.2.0"\n\n[[package]]\nname = "proto"\nversion = "0.9.9"\nsource = "registry+https://example.com"\n',
      );
      write(
        'pubspec.lock',
        'packages:\n  flspeak_ffi:\n    description:\n      path: "plugins/flspeak_ffi"\n    source: path\n    version: "0.2.0"\n',
      );
      write(
        'README.md',
        '[Download](https://github.com/Dr1mH4X/FlSpeak/releases/download/v0.2.0/flspeak-0.2.0-macos-arm64.dmg)\n',
      );
      write(
        'docs/README.zh.md',
        '[下载链接](https://github.com/Dr1mH4X/FlSpeak/releases/download/v0.2.0/flspeak-0.2.0-windows-amd64-setup.exe)\n',
      );

      expect(checkAppVersionConsistency(tmp), isEmpty);

      write(
        'Cargo.lock',
        '[[package]]\nname = "proto"\nversion = "0.1.9"\n\n[[package]]\nname = "proto"\nversion = "0.9.9"\nsource = "registry+https://example.com"\n',
      );
      write(
        'pubspec.lock',
        'packages:\n  flspeak_ffi:\n    description:\n      path: "plugins/flspeak_ffi"\n    source: path\n    version: "0.1.9"\n',
      );
      final lockViolations = checkAppVersionConsistency(tmp);
      expect(lockViolations, hasLength(2));
      expect(
        lockViolations.map((v) => v.path),
        containsAll(['Cargo.lock', 'pubspec.lock']),
      );
      expect(
        lockViolations.map((v) => v.rule),
        everyElement('app-version-sync'),
      );

      write('Cargo.lock', '[[package]]\nname = "proto"\nversion = "0.2.0"\n');
      write(
        'pubspec.lock',
        'packages:\n  flspeak_ffi:\n    description:\n      path: "plugins/flspeak_ffi"\n    source: path\n    version: "0.2.0"\n',
      );
      write(
        'docs/README.zh.md',
        '[下载链接](https://github.com/Dr1mH4X/FlSpeak/releases/download/v0.1.9/flspeak-0.2.0-windows-amd64-setup.exe)\n',
      );
      final tagViolations = checkAppVersionConsistency(tmp);
      expect(tagViolations, hasLength(1));
      expect(tagViolations.single.rule, 'readme-download-version-sync');
    });

    test('checkTsclientDepAlignment flags alignable direct mismatches and ignores transitive-forced versions', () {
      final tmp = Directory.systemTemp.createTempSync('flspeak_ts_dep_test_');
      addTearDown(() => tmp.deleteSync(recursive: true));

      void write(String rel, String content) {
        final f = File(p.join(tmp.path, rel));
        f.parent.createSync(recursive: true);
        f.writeAsStringSync(content);
      }

      write(
        'Cargo.toml',
        '[workspace]\nmembers = ["core/session"]\n[workspace.package]\nversion = "0.2.0"\nedition = "2024"\n',
      );
      write(
        'core/session/Cargo.toml',
        '[package]\nname = "session"\nversion.workspace = true\n',
      );
      write('Cargo.lock', '''
[[package]]
name = "session"
version = "0.2.0"
dependencies = [
 "base64 0.23.0",
 "rand 0.10.0",
 "serde",
]

[[package]]
name = "tsclient-rs"
version = "0.5.1"
source = "registry+https://github.com/rust-lang/crates.io-index"
dependencies = [
 "base64 0.22.0",
 "rand 0.8.0",
 "serde",
]

[[package]]
name = "hickory-resolver"
version = "0.26.3"
source = "registry+https://github.com/rust-lang/crates.io-index"
dependencies = [
 "rand 0.10.0",
]

[[package]]
name = "base64"
version = "0.22.0"
source = "registry+https://github.com/rust-lang/crates.io-index"

[[package]]
name = "base64"
version = "0.23.0"
source = "registry+https://github.com/rust-lang/crates.io-index"

[[package]]
name = "rand"
version = "0.8.0"
source = "registry+https://github.com/rust-lang/crates.io-index"

[[package]]
name = "rand"
version = "0.10.0"
source = "registry+https://github.com/rust-lang/crates.io-index"

[[package]]
name = "serde"
version = "1.0.229"
source = "registry+https://github.com/rust-lang/crates.io-index"
''');

      final violations = checkTsclientDepAlignment(tmp);
      expect(violations, hasLength(1));
      expect(violations.single.rule, 'rust-tsclient-dep-align');
      expect(violations.single.detail, contains('base64 0.23.0'));
      expect(violations.single.detail, contains('0.22.0'));
    });

    test('handles multi-backtick inline markdown code spans without false link errors', () {
      final tmp = Directory.systemTemp.createTempSync('flspeak_md_test_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      const sample = '| `` `code` `` / ` ``` ` |\n| `[text](url)` |\n';
      expect(scanMarkdownLinks(tmp, 'docs/sample.md', sample), isEmpty);
    });
  });

  test('repository passes all repo rules', () {
    expect(scanRepository(Directory.current), isEmpty);
  });
}
