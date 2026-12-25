import 'dart:ui' show CheckedState;

import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flspeak/core/models.dart';
import 'package:flspeak/core/preferences.dart';
import 'package:flspeak/core/providers.dart';
import 'package:flspeak/l10n/app_localizations.dart';
import 'package:flspeak/localization.dart';
import 'package:flspeak/theme/app_theme.dart';
import 'package:flspeak/widgets/app_navigation_sidebar.dart';
import 'package:flspeak/widgets/prism.dart';

final _en = lookupAppLocalizations(const Locale('en'));

class _FakeCore extends Fake implements CoreSession {}

class _TestSessionController extends SessionController {
  @override
  SessionView build() => const SessionView();
}

void main() {
  testWidgets(
    'AppNavigationSidebar adapts width to macOS window controls and 48px baseline',
    (tester) async {
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(_FakeCore()),
          sessionViewProvider.overrideWith(_TestSessionController.new),
          storePathProvider.overrideWithValue('/tmp/flspeak/prefs.json'),
          preferencesStoreProvider.overrideWithValue(
            PreferencesStore.inMemory(
              preferences: const SessionPreferences(nickname: 'Test'),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      // 1. 无 window controls 时为 48px
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildAppTheme(Brightness.light),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) =>
                PrismRootScope(brightness: Brightness.light, child: child!),
            home: const Scaffold(
              body: ViewScope(
                size: Size(800, 600),
                isMobile: false,
                windowControls: Size.zero,
                child: Row(
                  children: [
                    AppNavigationSidebar(
                      selectedDestination: AppNavDestination.home,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final sidebarBox = tester.renderObject<RenderBox>(
        find.byType(AppNavigationSidebar),
      );
      expect(sidebarBox.size.width, 48.0);

      // 严禁包含 Tooltip (Rule 6)
      expect(find.byType(Tooltip), findsNothing);
    },
  );

  testWidgets(
    'AppNavigationSidebar adapts to macOS 78px traffic lights and toggles expansion in-place on desktop',
    (tester) async {
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(_FakeCore()),
          sessionViewProvider.overrideWith(_TestSessionController.new),
          storePathProvider.overrideWithValue('/tmp/flspeak/prefs.json'),
          preferencesStoreProvider.overrideWithValue(
            PreferencesStore.inMemory(
              preferences: const SessionPreferences(nickname: 'Test'),
            ),
          ),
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
            builder: (context, child) =>
                PrismRootScope(brightness: Brightness.light, child: child!),
            home: const Scaffold(
              body: ViewScope(
                size: Size(1000, 700),
                isMobile: false,
                windowControls: Size(78, 32),
                child: Row(
                  children: [
                    AppNavigationSidebar(
                      selectedDestination: AppNavDestination.home,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final sidebarBox = tester.renderObject<RenderBox>(
        find.byType(AppNavigationSidebar),
      );
      expect(sidebarBox.size.width, 78.0);

      // 桌面端点击折叠按钮就地展开至 220px
      final toggle = find.byKey(const ValueKey('sidebar-toggle'));
      if (toggle.evaluate().isNotEmpty) {
        expect(find.bySemanticsLabel(_en.sidebarExpand), findsOneWidget);
        await tester.tap(toggle);
        await tester.pumpAndSettle();
        expect(sidebarBox.size.width, 220.0);

        expect(find.bySemanticsLabel(_en.sidebarCollapse), findsOneWidget);
        await tester.tap(toggle);
        await tester.pumpAndSettle();
        expect(sidebarBox.size.width, 78.0);
      }
    },
  );

  testWidgets(
    'AppNavigationSidebar opens OverlayPortal in compact mode and dismisses via ESC',
    (tester) async {
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(_FakeCore()),
          sessionViewProvider.overrideWith(_TestSessionController.new),
          storePathProvider.overrideWithValue('/tmp/flspeak/prefs.json'),
          preferencesStoreProvider.overrideWithValue(
            PreferencesStore.inMemory(
              preferences: const SessionPreferences(nickname: 'Test'),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      tester.view.physicalSize = const Size(500, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildAppTheme(Brightness.light),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) =>
                PrismRootScope(brightness: Brightness.light, child: child!),
            home: const Scaffold(
              body: Row(
                children: [
                  AppNavigationSidebar(
                    selectedDestination: AppNavDestination.home,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 窄屏下初始保持收窄宽度 (48px)
      final sidebarBox = tester.renderObject<RenderBox>(
        find.byType(AppNavigationSidebar),
      );
      expect(sidebarBox.size.width, 48.0);

      // 点击展开按钮触发 OverlayPortal 浮层
      final toggle = find.byKey(const ValueKey('sidebar-toggle'));
      expect(toggle, findsOneWidget);
      expect(find.bySemanticsLabel(_en.sidebarExpand), findsOneWidget);
      await tester.tap(toggle);
      await tester.pumpAndSettle();

      // 底栏宽度不膨胀，浮层出现
      expect(sidebarBox.size.width, 48.0);
      expect(find.byType(FocusScope), findsWidgets);

      // 按 ESC 键关闭浮层
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();

      expect(sidebarBox.size.width, 48.0);
    },
  );

  testWidgets(
    'AppNavigationSidebar applies LiquidGlass only to compact overlay when enabled',
    (tester) async {
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(_FakeCore()),
          sessionViewProvider.overrideWith(_TestSessionController.new),
          storePathProvider.overrideWithValue('/tmp/flspeak/prefs.json'),
          preferencesStoreProvider.overrideWithValue(
            PreferencesStore.inMemory(
              preferences: const SessionPreferences(nickname: 'Test'),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      Future<void> mount({
        required Size size,
        required LiquidGlassQuality? quality,
      }) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              key: ValueKey((size, quality)),
              theme: buildAppTheme(Brightness.light),
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              builder: (context, child) => PrismRootScope(
                brightness: Brightness.light,
                liquidGlass: quality,
                child: child!,
              ),
              home: const Scaffold(
                body: Row(
                  children: [
                    AppNavigationSidebar(
                      selectedDestination: AppNavDestination.home,
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      // 桌面停靠侧栏保持实色 Surface，不施加 LiquidGlass。
      await mount(
        size: const Size(1200, 800),
        quality: LiquidGlassQuality.standard,
      );
      expect(find.byType(LiquidGlass), findsNothing);
      await tester.tap(find.byKey(const ValueKey('sidebar-toggle')));
      await tester.pumpAndSettle();
      expect(find.byType(LiquidGlass), findsNothing);

      // 收起桌面展开状态后再测窄屏浮层。
      await tester.tap(find.byKey(const ValueKey('sidebar-toggle')));
      await tester.pumpAndSettle();

      await mount(
        size: const Size(500, 800),
        quality: LiquidGlassQuality.standard,
      );
      expect(find.byType(LiquidGlass), findsNothing);
      await tester.tap(find.byKey(const ValueKey('sidebar-toggle')));
      await tester.pumpAndSettle();
      expect(find.byType(LiquidGlass), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(LiquidGlass), findsNothing);

      // 关闭玻璃开关时窄屏浮层回退为 Surface。
      await mount(size: const Size(500, 800), quality: null);
      await tester.tap(find.byKey(const ValueKey('sidebar-toggle')));
      await tester.pumpAndSettle();
      expect(find.byType(LiquidGlass), findsNothing);
    },
  );

  testWidgets(
    'AppNavigationSidebar animates Glyphs.sidebar divider with expansion progress',
    (tester) async {
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(_FakeCore()),
          sessionViewProvider.overrideWith(_TestSessionController.new),
          storePathProvider.overrideWithValue('/tmp/flspeak/prefs.json'),
          preferencesStoreProvider.overrideWithValue(
            PreferencesStore.inMemory(
              preferences: const SessionPreferences(nickname: 'Test'),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      double readSidebarDivider() {
        final icon = tester.widget<GlyphIcon>(
          find.descendant(
            of: find.byType(AppNavigationSidebar),
            matching: find.byType(GlyphIcon),
          ),
        );
        final divider = icon.glyph.shapes[1] as GlyphPolyline;
        return divider.vertices.first.x;
      }

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildAppTheme(Brightness.light),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) =>
                PrismRootScope(brightness: Brightness.light, child: child!),
            home: const Scaffold(
              body: ViewScope(
                size: Size(1000, 700),
                isMobile: false,
                windowControls: Size(78, 32),
                child: Row(
                  children: [
                    AppNavigationSidebar(
                      selectedDestination: AppNavDestination.home,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(readSidebarDivider(), closeTo(8.5, 0.001));

      await tester.tap(find.byKey(const ValueKey('sidebar-toggle')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 125));
      final expandingDivider = readSidebarDivider();
      expect(expandingDivider, greaterThan(8.5));
      expect(expandingDivider, lessThan(11.5));

      await tester.pumpAndSettle();
      expect(readSidebarDivider(), closeTo(11.5, 0.001));

      await tester.tap(find.byKey(const ValueKey('sidebar-toggle')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 125));
      final collapsingDivider = readSidebarDivider();
      expect(collapsingDivider, greaterThan(8.5));
      expect(collapsingDivider, lessThan(11.5));

      await tester.pumpAndSettle();
      expect(readSidebarDivider(), closeTo(8.5, 0.001));
    },
  );

  test('sidebarExpandedProvider isolates expansion state across ProviderContainers', () {
    final first = ProviderContainer();
    final second = ProviderContainer();
    addTearDown(first.dispose);
    addTearDown(second.dispose);

    expect(first.read(sidebarExpandedProvider), isFalse);
    expect(second.read(sidebarExpandedProvider), isFalse);

    first.read(sidebarExpandedProvider.notifier).toggle();
    expect(first.read(sidebarExpandedProvider), isTrue);
    expect(second.read(sidebarExpandedProvider), isFalse);

    first.read(sidebarExpandedProvider.notifier).setExpanded(false);
    expect(first.read(sidebarExpandedProvider), isFalse);
  });

  testWidgets(
    'sidebar items expose single-layer actionable semantics and mutually exclusive destination selection',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        final container = ProviderContainer(
          overrides: [
            coreSessionProvider.overrideWithValue(_FakeCore()),
            sessionViewProvider.overrideWith(_TestSessionController.new),
            storePathProvider.overrideWithValue('/tmp/flspeak/prefs.json'),
            preferencesStoreProvider.overrideWithValue(
              PreferencesStore.inMemory(
                preferences: const SessionPreferences(nickname: 'Test'),
              ),
            ),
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
              builder: (context, child) =>
                  PrismRootScope(brightness: Brightness.light, child: child!),
              home: const Scaffold(
                body: ViewScope(
                  size: Size(1000, 700),
                  isMobile: false,
                  windowControls: Size(78, 32),
                  child: Row(
                    children: [
                      AppNavigationSidebar(
                        selectedDestination: AppNavDestination.home,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        for (final (keyName, label) in [
          ('sidebar-toggle', _en.sidebarExpand),
          ('sidebar-home', _en.homeTitle),
          ('sidebar-add-server', _en.serverAdd),
          ('sidebar-settings', _en.settingsTitle),
        ]) {
          final node = tester.getSemantics(find.bySemanticsLabel(label));
          final data = node.getSemanticsData();
          expect(data.hasAction(SemanticsAction.tap), isTrue, reason: keyName);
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

        final homeData = tester
            .getSemantics(find.bySemanticsLabel(_en.homeTitle))
            .getSemanticsData();
        final settingsData = tester
            .getSemantics(find.bySemanticsLabel(_en.settingsTitle))
            .getSemanticsData();
        expect(homeData.flagsCollection.isInMutuallyExclusiveGroup, isTrue);
        expect(homeData.flagsCollection.isChecked, CheckedState.isTrue);
        expect(settingsData.flagsCollection.isInMutuallyExclusiveGroup, isTrue);
        expect(settingsData.flagsCollection.isChecked, CheckedState.isFalse);

        tester.semantics.tap(find.semantics.byLabel(_en.sidebarExpand));
        await tester.pumpAndSettle();
        expect(container.read(sidebarExpandedProvider), isTrue);
      } finally {
        semantics.dispose();
      }
    },
  );
}
