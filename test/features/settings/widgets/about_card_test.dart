import 'package:material_ui/material_ui.dart' hide AlertDialog;
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flspeak/core/notices.dart';
import 'package:flspeak/core/providers.dart';
import 'package:flspeak/core/update_check.dart';
import 'package:flspeak/features/settings/widgets/about_card.dart';
import 'package:flspeak/l10n/app_localizations.dart';
import 'package:flspeak/localization.dart';
import 'package:flspeak/theme/app_theme.dart';
import 'package:flspeak/widgets/prism.dart';
import 'package:flspeak/widgets/update_dot.dart';
import 'package:flspeak_ffi/flspeak_ffi.dart';

class _FixedUpdateController extends UpdateController {
  _FixedUpdateController(this.initial);

  final UpdateStateView initial;

  @override
  UpdateStateView build() => initial;
}

void main() {
  Widget buildTestWidget({
    Locale locale = const Locale('zh'),
    String? version,
    bool isDebug = false,
    Future<bool> Function(String url)? onOpenUrl,
    VoidCallback? onOpenNotices,
    UpdateStateView updateResult = const UpdateStateView(available: false),
    UpdateCheckClient? checkClient,
  }) {
    return ProviderScope(
      overrides: [
        appVersionProvider.overrideWithValue('0.1.0'),
        updateProvider.overrideWith(() => _FixedUpdateController(updateResult)),
        if (checkClient != null)
          updateCheckClientProvider.overrideWithValue(checkClient),
      ],
      child: MaterialApp(
        theme: buildAppTheme(Brightness.light),
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: locale,
        builder: (context, child) =>
            PrismRootScope(brightness: Brightness.light, child: child!),
        home: Scaffold(
          body: SingleChildScrollView(
            child: AboutCard(
              version: version,
              isDebug: isDebug,
              onOpenUrl: onOpenUrl ?? (_) async => true,
              onOpenNotices: onOpenNotices,
            ),
          ),
        ),
      ),
    );
  }

  test('rejects non-http external urls', () async {
    expect(await openExternalUrl('file:///tmp/flspeak'), isFalse);
    expect(await openExternalUrl('ftp://example.com/file'), isFalse);
    expect(await openExternalUrl('not a url'), isFalse);
  });

  testWidgets('renders about card elements correctly in Chinese and English', (
    tester,
  ) async {
    final zh = lookupAppLocalizations(const Locale('zh'));
    final en = lookupAppLocalizations(const Locale('en'));
    // 验证中文
    await tester.pumpWidget(buildTestWidget(locale: const Locale('zh')));
    await tester.pumpAndSettle();

    expect(find.byType(SurfaceCard), findsOneWidget);
    final iconImage = tester.widget<Image>(find.byType(Image));
    expect(
      (iconImage.image as AssetImage).assetName,
      'macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_256.png',
    );
    expect(find.text(zh.appName), findsOneWidget);
    expect(find.text('v0.1.0'), findsOneWidget);
    expect(find.text(zh.aboutSubtitle), findsOneWidget);
    expect(find.text(zh.aboutSourceAndFeedback), findsOneWidget);
    expect(find.byKey(const ValueKey('about-link-website')), findsOneWidget);
    expect(find.byKey(const ValueKey('about-link-source')), findsOneWidget);
    expect(find.byKey(const ValueKey('about-link-issues')), findsOneWidget);
    expect(
      tester.getTopLeft(find.byKey(const ValueKey('about-link-website'))).dy,
      lessThan(
        tester.getTopLeft(find.byKey(const ValueKey('about-link-source'))).dy,
      ),
    );
    expect(find.text(zh.aboutLicense), findsOneWidget);
    expect(find.byKey(const ValueKey('about-link-license')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('about-open-source-notices')),
      findsOneWidget,
    );
    expect(find.text(zh.aboutOpenSourceNotices), findsOneWidget);
    expect(find.byKey(const ValueKey('about-link-tsclient')), findsOneWidget);
    expect(find.byKey(const ValueKey('about-link-prism-ui')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('about-link-openprotocol')),
      findsOneWidget,
    );

    // 验证所有链接 MouseRegion 鼠标悬停均为可点击手型
    final mouseRegions = tester.widgetList<MouseRegion>(
      find.byWidgetPredicate(
        (widget) =>
            widget is MouseRegion && widget.cursor == SystemMouseCursors.click,
      ),
    );
    expect(mouseRegions.length, greaterThanOrEqualTo(4));

    // 严禁包含 Tooltip
    expect(find.byType(Tooltip), findsNothing);

    // 验证英文
    await tester.pumpWidget(buildTestWidget(locale: const Locale('en')));
    await tester.pumpAndSettle();
    expect(find.text(en.aboutSubtitle), findsOneWidget);
    expect(find.text(en.aboutSourceAndFeedback), findsOneWidget);
    expect(find.byKey(const ValueKey('about-link-website')), findsOneWidget);
    expect(find.byKey(const ValueKey('about-link-source')), findsOneWidget);
  });

  testWidgets(
    'clicking links triggers onOpenUrl callback with exact target urls including tsclient-rs',
    (tester) async {
      final opened = <String>[];
      await tester.pumpWidget(
        buildTestWidget(
          onOpenUrl: (url) async {
            opened.add(url);
            return true;
          },
        ),
      );
      await tester.pumpAndSettle();

      // 点击项目官网链接
      await tester.tap(find.byKey(const ValueKey('about-link-website')));
      await tester.pumpAndSettle();
      expect(opened, contains('https://flspeak.dreamhax.cc'));

      // 点击 GitHub 源码链接
      await tester.tap(find.byKey(const ValueKey('about-link-source')));
      await tester.pumpAndSettle();
      expect(opened, contains('https://github.com/Dr1mH4X/FlSpeak'));

      // 点击 Issue 链接
      await tester.tap(find.byKey(const ValueKey('about-link-issues')));
      await tester.pumpAndSettle();
      expect(opened, contains('https://github.com/Dr1mH4X/FlSpeak/issues'));

      // 点击许可证链接
      await tester.tap(find.byKey(const ValueKey('about-link-license')));
      await tester.pumpAndSettle();
      expect(
        opened,
        contains('https://github.com/Dr1mH4X/FlSpeak/blob/main/LICENSE'),
      );

      // 点击 tsclient-rs 链接
      final tsclientLink = find.byKey(const ValueKey('about-link-tsclient'));
      await tester.ensureVisible(tsclientLink);
      await tester.pumpAndSettle();
      await tester.tap(tsclientLink);
      await tester.pumpAndSettle();
      expect(opened, contains('https://github.com/Dr1mH4X/tsclient-rs'));

      // 点击 prism_ui 链接
      final prismUiLink = find.byKey(const ValueKey('about-link-prism-ui'));
      await tester.ensureVisible(prismUiLink);
      await tester.pumpAndSettle();
      await tester.tap(prismUiLink);
      await tester.pumpAndSettle();
      expect(opened, contains('https://github.com/chen08209/prism_ui'));

      // 点击 OpenProtocol 链接
      final openProtocolLink = find.byKey(
        const ValueKey('about-link-openprotocol'),
      );
      await tester.ensureVisible(openProtocolLink);
      await tester.pumpAndSettle();
      await tester.tap(openProtocolLink);
      await tester.pumpAndSettle();
      expect(
        opened,
        contains(
          'https://github.com/Dr1mH4X/tsclient-rs/blob/master/docs/open-protocol.md',
        ),
      );
    },
  );

  testWidgets('tapping open-source notices row invokes callback', (
    tester,
  ) async {
    var tapped = 0;
    await tester.pumpWidget(buildTestWidget(onOpenNotices: () => tapped++));
    await tester.pumpAndSettle();

    final row = find.byKey(const ValueKey('about-open-source-notices'));
    await tester.ensureVisible(row);
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(tapped, 1);
  });

  testWidgets('renders custom version in pill correctly', (tester) async {
    await tester.pumpWidget(buildTestWidget(version: '0.2.5'));
    await tester.pumpAndSettle();
    expect(find.text('v0.2.5'), findsOneWidget);

    await tester.pumpWidget(buildTestWidget(version: 'v1.0.0'));
    await tester.pumpAndSettle();
    expect(find.text('v1.0.0'), findsOneWidget);
  });

  testWidgets(
    'appends debug suffix only to version pill in debug mode without duplicating prerelease',
    (tester) async {
      final zh = lookupAppLocalizations(const Locale('zh'));
      await tester.pumpWidget(buildTestWidget(isDebug: true));
      await tester.pumpAndSettle();
      expect(find.text(zh.appName), findsOneWidget);
      expect(find.text('v0.1.0-debug'), findsOneWidget);

      await tester.pumpWidget(
        buildTestWidget(version: '0.1.15-main.123.abc1234', isDebug: true),
      );
      await tester.pumpAndSettle();
      expect(find.text(zh.appName), findsOneWidget);
      expect(find.text('v0.1.15-main.123.abc1234'), findsOneWidget);
    },
  );

  testWidgets('does not make the version pill actionable without an update', (
    tester,
  ) async {
    final opened = <String>[];
    await tester.pumpWidget(
      buildTestWidget(
        version: '0.1.0',
        onOpenUrl: (url) async {
          opened.add(url);
          return true;
        },
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(UpdateDot), findsNothing);
    await tester.tap(find.byKey(const ValueKey('about-version-pill')));
    await tester.pumpAndSettle();
    expect(opened, isEmpty);
  });

  testWidgets(
    'shows the update dot on version pill without making it clickable',
    (tester) async {
      final semantics = tester.ensureSemantics();
      final opened = <String>[];
      var refreshCalls = 0;
      await tester.pumpWidget(
        buildTestWidget(
          version: '0.1.0',
          updateResult: const UpdateStateView(
            available: true,
            latestVersion: '0.2.0',
            releaseUrl:
                'https://github.com/Dr1mH4X/FlSpeak/releases/tag/v0.2.0',
            releaseNotes: '## 新增\n\n- 更新日志',
          ),
          checkClient: ({bool force = false}) async {
            refreshCalls++;
            return const UpdateStateView(available: false);
          },
          onOpenUrl: (url) async {
            opened.add(url);
            return true;
          },
        ),
      );
      await tester.pumpAndSettle();

      expect(refreshCalls, 0);
      final zh = lookupAppLocalizations(const Locale('zh'));
      expect(find.byType(UpdateDot), findsOneWidget);
      final badge = find.bySemanticsLabel(zh.updateAvailableBadge('0.2.0'));
      expect(badge, findsOneWidget);
      expect(
        tester
            .getSemantics(badge)
            .getSemanticsData()
            .hasAction(SemanticsAction.tap),
        isFalse,
      );

      await tester.tap(find.byKey(const ValueKey('about-version-pill')));
      await tester.pumpAndSettle();
      expect(find.text(zh.updateDiscoverNewVersion), findsNothing);
      expect(opened, isEmpty);
      semantics.dispose();
    },
  );

  testWidgets(
    'manual check updates button handles available, up-to-date, and error results',
    (tester) async {
      final opened = <String>[];
      final forceFlags = <bool>[];
      var mode = 'available';

      final container = ProviderContainer(
        overrides: [
          appVersionProvider.overrideWithValue('0.1.0'),
          updateCheckClientProvider.overrideWithValue(({
            bool force = false,
          }) async {
            forceFlags.add(force);
            return switch (mode) {
              'available' => const UpdateStateView(
                available: true,
                latestVersion: '0.2.0',
                releaseUrl:
                    'https://github.com/Dr1mH4X/FlSpeak/releases/tag/v0.2.0',
                releaseNotes: '## 修复\n\n- 修复若干问题',
              ),
              'upToDate' => const UpdateStateView(available: false),
              _ => throw StateError('network failed'),
            };
          }),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildAppTheme(Brightness.light),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            locale: const Locale('zh'),
            builder: (context, child) =>
                PrismRootScope(brightness: Brightness.light, child: child!),
            home: Scaffold(
              body: SingleChildScrollView(
                child: AboutCard(
                  version: '0.1.0',
                  onOpenUrl: (url) async {
                    opened.add(url);
                    return true;
                  },
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final zh = lookupAppLocalizations(const Locale('zh'));
      // 1. 有更新：弹出更新弹窗（无「不再提醒」），点击「前往下载」打开链接
      await tester.tap(find.byKey(const ValueKey('about-check-update')));
      await tester.pumpAndSettle();
      expect(forceFlags, [true]);
      expect(find.text(zh.updateDiscoverNewVersion), findsOneWidget);
      expect(
        find.byKey(const ValueKey('update-dialog-no-remind')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('update-dialog-cancel')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('update-dialog-download')));
      await tester.pumpAndSettle();
      expect(opened, [
        'https://github.com/Dr1mH4X/FlSpeak/releases/tag/v0.2.0',
      ]);

      // 2. 已是最新：弹出单按钮提示框
      mode = 'upToDate';
      await tester.tap(find.byKey(const ValueKey('about-check-update')));
      await tester.pumpAndSettle();
      expect(forceFlags, [true, true]);
      expect(find.text(zh.updateUpToDate), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('update-dialog-close')));
      await tester.pumpAndSettle();
      expect(find.text(zh.updateUpToDate), findsNothing);

      // 3. 网络失败：通过 NoticeCenter 报错误横幅，不弹出「已是最新版」
      mode = 'error';
      await tester.tap(find.byKey(const ValueKey('about-check-update')));
      await tester.pumpAndSettle();
      expect(find.text(zh.updateUpToDate), findsNothing);
      final notices = container.read(noticeCenterProvider);
      expect(notices, isNotEmpty);
      expect(notices.first.message, zh.updateCheckFailed);
      expect(notices.first.tone, NoticeTone.error);
    },
  );

  testWidgets(
    'about links expose non-duplicated single-node link semantics without nested buttons',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        await tester.pumpWidget(buildTestWidget(locale: const Locale('zh')));
        await tester.pumpAndSettle();

        for (final keyName in const [
          'about-link-website',
          'about-link-source',
          'about-link-issues',
          'about-link-license',
          'about-link-tsclient',
          'about-link-prism-ui',
          'about-link-openprotocol',
        ]) {
          final node = tester.getSemantics(find.byKey(ValueKey(keyName)));
          final data = node.getSemanticsData();
          expect(data.flagsCollection.isLink, isTrue, reason: keyName);
          expect(data.hasAction(SemanticsAction.tap), isTrue, reason: keyName);
          expect(data.label, isNotEmpty, reason: keyName);
          final lines = data.label.split('\n');
          expect(
            lines.length == 2 && lines[0] == lines[1],
            isFalse,
            reason: '$keyName duplicated label: ${data.label}',
          );
          var hasButtonChild = false;
          void checkChildren(SemanticsNode current) {
            current.visitChildren((child) {
              if (child.getSemanticsData().flagsCollection.isButton) {
                hasButtonChild = true;
              }
              checkChildren(child);
              return true;
            });
          }

          checkChildren(node);
          expect(hasButtonChild, isFalse, reason: keyName);
        }
      } finally {
        semantics.dispose();
      }
    },
  );
}
