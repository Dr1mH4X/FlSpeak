import 'package:material_ui/material_ui.dart' hide AlertDialog, TextButton;
import 'package:flutter_test/flutter_test.dart';
import 'package:flspeak/l10n/app_localizations.dart';
import 'package:flspeak/localization.dart';
import 'package:flspeak/theme/app_theme.dart';
import 'package:flspeak/widgets/prism.dart';
import 'package:flspeak/widgets/update_dialog.dart';

void main() {
  final zh = lookupAppLocalizations(const Locale('zh'));
  test(
    'parseReleaseNotes parses FlSpeak release format and ignores contributors',
    () {
      const raw = '''
# 0.1.14 (2026-11-18): 主题定制、液态玻璃与 Android 窄屏体验优化

客户端重点改进 Android 与窄屏布局交互。

## 新增

- 新增外观与排版设置
- 新增液态玻璃材质

## 修复

- 修复音频初始化

## 贡献者

- @Dr1mH4X
''';

      final parsed = parseReleaseNotes(raw);
      expect(parsed.summary, '客户端重点改进 Android 与窄屏布局交互。');
      expect(parsed.sections.length, 2);
      expect(parsed.sections[0].title, '新增');
      expect(parsed.sections[0].entries, ['新增外观与排版设置', '新增液态玻璃材质']);
      expect(parsed.sections[1].title, '修复');
      expect(parsed.sections[1].entries, ['修复音频初始化']);
      expect(parsed.looseEntries, isEmpty);
    },
  );

  test(
    'parseReleaseNotes falls back to loose bullets when no h2 sections exist',
    () {
      const raw = '''
- 第一条改动
* 第二条改动
''';

      final parsed = parseReleaseNotes(raw);
      expect(parsed.summary, isNull);
      expect(parsed.sections, isEmpty);
      expect(parsed.looseEntries, ['第一条改动', '第二条改动']);
    },
  );

  testWidgets(
    'showUpdateAvailableDialog renders notes, respects showDoNotRemind, and has no Tooltip',
    (tester) async {
      bool? autoResult;
      bool? manualResult;

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('zh'),
          builder: (context, child) =>
              PrismRootScope(brightness: Brightness.light, child: child!),
          home: Builder(
            builder: (context) => Scaffold(
              body: Column(
                children: [
                  TextButton(
                    onPressed: () async {
                      autoResult = await showUpdateAvailableDialog(
                        context,
                        version: '0.2.0',
                        releaseNotes: '## 新增\n\n- 特性 A',
                        showDoNotRemind: true,
                      );
                    },
                    child: const Text('open-auto'),
                  ),
                  TextButton(
                    onPressed: () async {
                      manualResult = await showUpdateAvailableDialog(
                        context,
                        version: '0.2.0',
                        releaseNotes: null,
                        showDoNotRemind: false,
                      );
                    },
                    child: const Text('open-manual'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('open-auto'));
      await tester.pumpAndSettle();
      expect(find.byType(Tooltip), findsNothing);
      expect(find.text(zh.updateDiscoverNewVersion), findsOneWidget);
      expect(find.textContaining('v0.2.0'), findsOneWidget);
      expect(find.textContaining('特性 A'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('update-dialog-no-remind')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('update-dialog-download')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('update-dialog-no-remind')));
      await tester.pumpAndSettle();
      expect(autoResult, isFalse);

      await tester.tap(find.text('open-manual'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('update-dialog-no-remind')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('update-dialog-cancel')),
        findsOneWidget,
      );
      expect(find.textContaining('0.2.0'), findsWidgets);
      await tester.tap(find.byKey(const ValueKey('update-dialog-download')));
      await tester.pumpAndSettle();
      expect(manualResult, isTrue);
    },
  );

  testWidgets(
    'buildReleaseNotesSpan highlights upgrade notes heading with error color',
    (tester) async {
      late TextSpan span;
      late ColorScheme scheme;

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('zh'),
          home: Builder(
            builder: (context) {
              scheme = context.scheme;
              span = buildReleaseNotesSpan(
                context,
                version: '0.2.0',
                releaseNotes: '''
# 0.2.0 (2026-12-15): Example release

## 新增

- 新能力

## 升级注意

- 需重新安装应用
''',
                fallbackMessage: 'fallback',
              );
              return const SizedBox.shrink();
            },
          ),
        ),
      );

      final children = span.children!.whereType<TextSpan>().toList();
      final addedHeading = children.firstWhere((s) => s.text == '\n新增\n');
      final upgradeHeading = children.firstWhere((s) => s.text == '\n升级注意\n');
      expect(addedHeading.style?.color, scheme.primary);
      expect(upgradeHeading.style?.color, scheme.error);
    },
  );

  testWidgets(
    'parseReleaseNotes and buildReleaseNotesSpan select block matching locale',
    (tester) async {
      const raw = '''
# 0.2.0 (2026-12-25): Channel Upgrade

English summary.

## Added

- English item.

## Upgrade Notes

- Please re-grant permission.

## Contributors

- @alice

---

# 0.2.0 (2026-12-25): 频道体验升级

中文总述。

## 新增

- 中文条目。

## 升级注意

- 请重新授权限。

## 贡献者

- @alice

**Full Changelog**: https://github.com/Dr1mH4X/FlSpeak/compare/v0.1.0...v0.2.0
''';

      final zhParsed = parseReleaseNotes(raw, preferChinese: true);
      expect(zhParsed.summary, '中文总述。');
      expect(zhParsed.sections.map((s) => s.title).toList(), ['新增', '升级注意']);
      expect(zhParsed.sections.last.entries, ['请重新授权限。']);

      final enParsed = parseReleaseNotes(raw, preferChinese: false);
      expect(enParsed.summary, 'English summary.');
      expect(enParsed.sections.map((s) => s.title).toList(), [
        'Added',
        'Upgrade Notes',
      ]);

      late TextSpan zhSpan;
      late TextSpan enSpan;
      late ColorScheme scheme;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('zh'),
          home: Builder(
            builder: (context) {
              scheme = context.scheme;
              zhSpan = buildReleaseNotesSpan(
                context,
                version: '0.2.0',
                releaseNotes: raw,
                fallbackMessage: 'fallback',
              );
              return Localizations.override(
                context: context,
                locale: const Locale('en'),
                child: Builder(
                  builder: (enContext) {
                    enSpan = buildReleaseNotesSpan(
                      enContext,
                      version: '0.2.0',
                      releaseNotes: raw,
                      fallbackMessage: 'fallback',
                    );
                    return const SizedBox.shrink();
                  },
                ),
              );
            },
          ),
        ),
      );

      final zhChildren = zhSpan.children!.whereType<TextSpan>().toList();
      expect(
        zhChildren.firstWhere((s) => s.text == '\n新增\n').style?.color,
        scheme.primary,
      );
      expect(
        zhChildren.firstWhere((s) => s.text == '\n升级注意\n').style?.color,
        scheme.error,
      );
      final enChildren = enSpan.children!.whereType<TextSpan>().toList();
      expect(
        enChildren.firstWhere((s) => s.text == '\nAdded\n').style?.color,
        scheme.primary,
      );
      expect(
        enChildren.firstWhere((s) => s.text == '\nUpgrade Notes\n').style?.color,
        scheme.error,
      );
    },
  );
}
