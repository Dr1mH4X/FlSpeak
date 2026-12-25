import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide IconButton;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import 'package:flspeak/core/notices.dart';
import 'package:flspeak/core/platform/desktop_window.dart';
import 'package:flspeak/core/platform/file_export.dart';
import 'package:flspeak/features/workspace/widgets/media_viewer.dart';
import 'package:flspeak/l10n/app_localizations.dart';
import 'package:flspeak/localization.dart';
import 'package:flspeak/widgets/prism.dart'
    show IconButton, LiquidGlass, LiquidGlassQuality, PrismRootScope, ViewScope;
import 'package:flspeak/widgets/window_header.dart';

import '../../../support/fake_rust_lib_api.dart';

final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGNIcznzHwAFAAJ2x7r4FgAAAABJRU5ErkJggg==',
);

class _MockRustApi extends FakeRustLibApi {
  @override
  Future<Uint8List> crateApiSessionFetchImage({
    required String url,
    required bool allowUntrustedNetwork,
    required bool bypassNegativeCache,
  }) async => _png;
}

class _FakePathProvider extends PathProviderPlatform {
  _FakePathProvider(this.root);
  final String root;
  @override
  Future<String?> getTemporaryPath() async => root;
}

void main() {
  final api = _MockRustApi();
  setUpAll(() => overrideRustLibApi(api));

  test('filenames are decoded exactly once for http and tsfile URIs', () {
    expect(mediaFileName('https://example.com/100%25.png'), '100%.png');
    expect(mediaFileName('https://example.com/a%2520b.png'), 'a%20b.png');
    expect(mediaFileName('https://example.com/%E7%8C%AB.png'), '猫.png');
    expect(mediaFileName('https://example.com/'), '');
    expect(
      mediaFileName('tsfile://5/flspeak-images/my%20photo.png'),
      'my photo.png',
    );
  });

  test('suggestedMediaExportFileName appends magic-detected extension when missing', () {
    expect(
      suggestedMediaExportFileName('https://example.com/photo', _png),
      'photo.png',
    );
    expect(
      suggestedMediaExportFileName('https://example.com/photo.webp', _png),
      'photo.webp',
    );
    expect(
      suggestedMediaExportFileName(
        'https://example.com/',
        Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0]),
      ),
      'image.jpg',
    );
  });

  testWidgets(
    'media viewer saves loaded image via fileExportProvider and cleans temp dir',
    (tester) async {
      final tempRoot = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('fls-media-save-'),
      ))!;
      addTearDown(
        () => tester.runAsync(() => tempRoot.delete(recursive: true)),
      );
      final previous = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _FakePathProvider(tempRoot.path);
      addTearDown(() => PathProviderPlatform.instance = previous);

      String? exportedName;
      Uint8List? exportedBytes;
      final container = ProviderContainer(
        overrides: [
          fileExportProvider.overrideWithValue((path, name) async {
            exportedName = name;
            exportedBytes = await File(path).readAsBytes();
            return true;
          }),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            locale: Locale('en'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: MediaViewer(urls: ['https://example.com/shot']),
            ),
          ),
        ),
      );
      await tester.runAsync(() async {
        await precacheImage(
          MemoryImage(_png),
          tester.element(find.byType(Scaffold)),
        );
        await Future<void>.delayed(Duration.zero);
      });
      await tester.pump();
      await tester.pump();

      await tester.tap(find.byKey(const ValueKey('media-viewer-save')));
      for (var i = 0; i < 20 && exportedBytes == null; i++) {
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
      await tester.pump();
      await tester.pump();

      expect(exportedName, 'shot.png');
      expect(exportedBytes, _png);
      expect(container.read(noticeCenterProvider), isNotEmpty);
      final leftovers = await tester.runAsync(() => tempRoot.list().toList());
      expect(leftovers, isEmpty);
    },
  );

  testWidgets(
    'desktop keyboard arrows switch pages and Escape closes media viewer',
    (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          child: MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: MaterialApp(
              locale: const Locale('en'),
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: Builder(
                builder: (context) => TextButton(
                  onPressed: () => showMediaViewer(
                    context,
                    urls: const [
                      'https://example.com/one.png',
                      'https://example.com/two.png',
                    ],
                  ),
                  child: const Text('open', key: ValueKey('open-viewer')),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('open-viewer')));
      await tester.pump();
      await tester.runAsync(() async {
        await precacheImage(
          MemoryImage(_png),
          tester.element(find.byType(MediaViewer)),
        );
        await Future<void>.delayed(Duration.zero);
      });
      await tester.pump();
      await tester.pump();
      String pageCounter() => tester
          .widget<Text>(find.byKey(const ValueKey('media-viewer-page-counter')))
          .data!;
      final firstPage = pageCounter();
      expect(firstPage, allOf(contains('1'), contains('2')));

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      await tester.pump();
      final secondPage = pageCounter();
      expect(secondPage, isNot(firstPage));
      expect(secondPage, contains('2'));

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pump();
      await tester.pump();
      expect(pageCounter(), firstPage);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      await tester.pump();
      expect(find.byType(MediaViewer), findsNothing);
    },
  );

  testWidgets(
    'double-tap zooms image, locks page swiping while zoomed, and toggles back to 1x',
    (tester) async {
      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(
            locale: Locale('en'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: MediaQuery(
              data: MediaQueryData(disableAnimations: true),
              child: Scaffold(
                body: MediaViewer(
                  urls: [
                    'https://example.com/one.png',
                    'https://example.com/two.png',
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.runAsync(() async {
        await precacheImage(
          MemoryImage(_png),
          tester.element(find.byType(Scaffold)),
        );
        await Future<void>.delayed(Duration.zero);
      });
      await tester.pump();
      await tester.pump();

      final viewerFinder = find.byKey(
        const ValueKey('media-interactive-https://example.com/one.png'),
      );
      expect(viewerFinder, findsOneWidget);
      expect(
        tester.widget<InteractiveViewer>(viewerFinder).panEnabled,
        isFalse,
      );

      final center = tester.getCenter(viewerFinder);
      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(center);
      await tester.pump();
      await tester.pump();

      final zoomedWidget = tester.widget<InteractiveViewer>(viewerFinder);
      expect(zoomedWidget.panEnabled, isTrue);
      expect(
        zoomedWidget.transformationController!.value.getMaxScaleOnAxis(),
        greaterThan(2.0),
      );
      expect(
        tester.widget<PageView>(find.byType(PageView)).physics,
        isA<NeverScrollableScrollPhysics>(),
      );

      // Double-tap again resets zoom to 1.0x and re-enables page swiping.
      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 400));

      final resetWidget = tester.widget<InteractiveViewer>(viewerFinder);
      expect(resetWidget.panEnabled, isFalse);
      expect(
        resetWidget.transformationController!.value.getMaxScaleOnAxis(),
        closeTo(1.0, 0.01),
      );
      expect(tester.widget<PageView>(find.byType(PageView)).physics, isNull);
    },
  );

  testWidgets(
    'media viewer uses translucent scrim, clears macOS traffic lights, exposes WindowDragRegion, and closes on scrim tap',
    (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          child: ViewScope(
            size: const Size(1024, 768),
            isMobile: false,
            windowControls: macOSTrafficLightsArea,
            child: MaterialApp(
              locale: const Locale('en'),
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(disableAnimations: true),
                child: child!,
              ),
              home: Builder(
                builder: (context) => TextButton(
                  onPressed: () => showMediaViewer(
                    context,
                    urls: const ['https://example.com/mac-shot.png'],
                  ),
                  child: const Text('open', key: ValueKey('open-mac-viewer')),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(const ValueKey('open-mac-viewer')));
      await tester.pump();
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
        final zoomInButton = tester.widget<IconButton>(
          find.byKey(const ValueKey('media-viewer-zoom-in')),
        );
        if (zoomInButton.onPressed != null) {
          break;
        }
      }

      final backdrop = tester.widget<Material>(
        find.byKey(const ValueKey('media-viewer-backdrop')),
      );
      expect(backdrop.color!.a, lessThan(1.0));
      expect(find.byType(WindowDragRegion), findsOneWidget);

      final titleRect = tester.getRect(
        find.byKey(const ValueKey('media-viewer-title-pill')),
      );
      final actionsRect = tester.getRect(
        find.byKey(const ValueKey('media-viewer-actions-pill')),
      );
      final screenSize =
          tester.view.physicalSize / tester.view.devicePixelRatio;
      expect(
        titleRect.left,
        greaterThanOrEqualTo(macOSTrafficLightsArea.width),
      );
      expect(actionsRect.center.dx, closeTo(screenSize.width / 2, 1.0));
      expect(actionsRect.top, greaterThan(screenSize.height / 2));

      // Zoom in and zoom out buttons in bottom capsule control InteractiveViewer scale.
      final viewerFinder = find.byKey(
        const ValueKey('media-interactive-https://example.com/mac-shot.png'),
      );
      await tester.tap(find.byKey(const ValueKey('media-viewer-zoom-in')));
      await tester.pump();
      expect(
        tester
            .widget<InteractiveViewer>(viewerFinder)
            .transformationController!
            .value
            .getMaxScaleOnAxis(),
        greaterThan(1.4),
      );
      await tester.tap(find.byKey(const ValueKey('media-viewer-zoom-out')));
      await tester.pump();
      expect(
        tester
            .widget<InteractiveViewer>(viewerFinder)
            .transformationController!
            .value
            .getMaxScaleOnAxis(),
        closeTo(1.0, 0.01),
      );

      // Tapping empty scrim area outside the centered image dismisses viewer.
      await tester.tapAt(const Offset(40, 300));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump();
      expect(find.byType(MediaViewer), findsNothing);
    },
  );

  testWidgets(
    'right-clicking image inside MediaViewer saves via fileExportProvider',
    (tester) async {
      final tempRoot = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('fls-viewer-ctx-save-'),
      ))!;
      addTearDown(
        () => tester.runAsync(() => tempRoot.delete(recursive: true)),
      );
      final previous = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _FakePathProvider(tempRoot.path);
      addTearDown(() => PathProviderPlatform.instance = previous);

      String? exportedName;
      final container = ProviderContainer(
        overrides: [
          fileExportProvider.overrideWithValue((path, name) async {
            exportedName = name;
            return true;
          }),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            locale: Locale('en'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: MediaViewer(urls: ['https://example.com/ctx-viewer.png']),
            ),
          ),
        ),
      );
      await tester.runAsync(() async {
        await precacheImage(
          MemoryImage(_png),
          tester.element(find.byType(Scaffold)),
        );
        await Future<void>.delayed(Duration.zero);
      });
      await tester.pump();
      await tester.pump();

      final l10n = lookupAppLocalizations(const Locale('en'));
      final center = tester.getCenter(
        find.byKey(
          const ValueKey(
            'media-interactive-https://example.com/ctx-viewer.png',
          ),
        ),
      );
      final secondary = await tester.createGesture(
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await secondary.down(center);
      await secondary.up();
      await tester.pump();

      await tester.tap(find.text(l10n.commonSave));
      for (var i = 0; i < 20 && exportedName == null; i++) {
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
      await tester.pump();

      expect(exportedName, 'ctx-viewer.png');
    },
  );

  testWidgets(
    'media viewer chrome uses theme-aware LiquidGlass instead of hardcoded black tint in light mode',
    (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            locale: const Locale('en'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) => PrismRootScope(
              brightness: Brightness.light,
              liquidGlass: LiquidGlassQuality.standard,
              child: child!,
            ),
            home: const Scaffold(
              body: MediaViewer(
                urls: [
                  'https://example.com/one.png',
                  'https://example.com/two.png',
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final panes = tester
          .widgetList<LiquidGlass>(find.byType(LiquidGlass))
          .toList();
      // Title pill + bottom action capsule + next nav button.
      expect(panes.length, greaterThanOrEqualTo(3));
      for (final pane in panes) {
        expect(pane.style.tint.computeLuminance(), greaterThan(0.5));
      }
    },
  );

  testWidgets(
    'media viewer supports horizontal touch and mouse swipe to switch pages when unzoomed',
    (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            locale: const Locale('en'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: true),
              child: child!,
            ),
            home: const Scaffold(
              body: MediaViewer(
                urls: [
                  'https://example.com/swipe-1.png',
                  'https://example.com/swipe-2.png',
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
        if (tester
                .widget<IconButton>(
                  find.byKey(const ValueKey('media-viewer-zoom-in')),
                )
                .onPressed !=
            null) {
          break;
        }
      }

      String pageCounter() => tester
          .widget<Text>(find.byKey(const ValueKey('media-viewer-page-counter')))
          .data!;
      expect(pageCounter(), '1 / 2');

      // Touch swipe left switches to page 2.
      await tester.drag(find.byType(PageView), const Offset(-450, 0));
      await tester.pumpAndSettle();
      expect(pageCounter(), '2 / 2');

      // Mouse drag right switches back to page 1.
      await tester.drag(
        find.byType(PageView),
        const Offset(450, 0),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      expect(pageCounter(), '1 / 2');
    },
  );
}
