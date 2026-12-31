import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide IconButton;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import 'package:flspeak/core/notices.dart';
import 'package:flspeak/core/platform/desktop_window.dart';
import 'package:flspeak/core/platform/file_export.dart';
import 'package:flspeak/core/power_mode.dart';
import 'package:flspeak/features/workspace/widgets/media_viewer.dart';
import 'package:flspeak/l10n/app_localizations.dart';
import 'package:flspeak/localization.dart';
import 'package:flspeak/widgets/prism.dart'
    show IconButton, LiquidGlass, LiquidGlassQuality, PrismRootScope, ViewScope;
import 'package:flspeak/widgets/remote_image.dart';
import 'package:flspeak/widgets/window_header.dart';

import '../../../support/fake_rust_lib_api.dart';

final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGNIcznzHwAFAAJ2x7r4FgAAAABJRU5ErkJggg==',
);

class _MockRustApi extends FakeRustLibApi {
  final cachedImages = <String, Uint8List>{};
  final fetchImageRequests = <String>[];
  Stream<CoreImageTransferEvent> Function(String url)? streamHandler;

  @override
  Future<Uint8List?> crateApiSessionLoadCachedImage({
    required String url,
  }) async => cachedImages[url];

  @override
  Future<Uint8List> crateApiSessionFetchImage({
    required String url,
    required bool allowUntrustedNetwork,
    required bool bypassNegativeCache,
  }) async {
    fetchImageRequests.add(url);
    return _png;
  }

  @override
  Stream<CoreImageTransferEvent> crateApiSessionFetchImageStream({
    required String url,
    required bool allowUntrustedNetwork,
    required bool bypassNegativeCache,
  }) async* {
    if (streamHandler != null) {
      yield* streamHandler!(url);
      return;
    }
    yield* super.crateApiSessionFetchImageStream(
      url: url,
      allowUntrustedNetwork: allowUntrustedNetwork,
      bypassNegativeCache: bypassNegativeCache,
    );
  }
}

class _FakePathProvider extends PathProviderPlatform {
  _FakePathProvider(this.root);
  final String root;
  @override
  Future<String?> getTemporaryPath() async => root;
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() predicate, {
  int maxAttempts = 50,
}) async {
  for (var i = 0; i < maxAttempts; i++) {
    if (predicate()) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
  }
}

Future<void> _waitForViewerImageLoaded(WidgetTester tester) async {
  for (var i = 0; i < 50; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
    final saveButton = tester.widget<IconButton>(
      find.byKey(const ValueKey('media-viewer-save')),
    );
    if (saveButton.onPressed != null) {
      return;
    }
  }
}

void main() {
  final api = _MockRustApi();
  setUpAll(() => overrideRustLibApi(api));
  setUp(() {
    api.cachedImages.clear();
    api.fetchImageRequests.clear();
    api.streamHandler = null;
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  });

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
      });
      await _waitForViewerImageLoaded(tester);
      expect(
        tester
            .widget<IconButton>(find.byKey(const ValueKey('media-viewer-save')))
            .onPressed,
        isNotNull,
      );

      await tester.tap(find.byKey(const ValueKey('media-viewer-save')));
      List<FileSystemEntity>? leftovers;
      for (var i = 0; i < 50; i++) {
        await tester.pump();
        leftovers = await tester.runAsync(() async {
          final entries = await tempRoot.list().toList();
          if (exportedBytes == null || entries.isNotEmpty) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
          return entries;
        });
        if (exportedBytes != null &&
            container.read(noticeCenterProvider).isNotEmpty &&
            (leftovers?.isEmpty ?? false)) {
          break;
        }
      }
      await tester.pump();

      expect(exportedName, 'shot.png');
      expect(exportedBytes, _png);
      expect(container.read(noticeCenterProvider), isNotEmpty);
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
      });
      await _waitForViewerImageLoaded(tester);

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
      for (var i = 0; i < 50 && exportedName == null; i++) {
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

  testWidgets(
    'media viewer displays cached t_ placeholder while p_ loads, disables zoom and save until ready, keeps tap-on-placeholder open, and dismisses on scrim tap',
    (tester) async {
      const mainUrl =
          'https://i.146514.xyz/202612/p_9999aaaabbbbccccddddeeeeffff0000.webp';
      const thumbUrl =
          'https://i.146514.xyz/202612/t_9999aaaabbbbccccddddeeeeffff0000.webp';
      api.cachedImages[thumbUrl] = _png;
      final finishMain = Completer<void>();
      addTearDown(() {
        if (!finishMain.isCompleted) finishMain.complete();
      });
      api.streamHandler = (url) async* {
        if (url == mainUrl) {
          yield const CoreImageTransferEvent.progress(
            transferred: 0,
            total: null,
          );
          await finishMain.future;
          yield CoreImageTransferEvent.downloaded(bytes: _png);
        }
      };

      final tempRoot = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('fls-viewer-prog-save-'),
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
                onPressed: () =>
                    showMediaViewer(context, urls: const [mainUrl]),
                child: const Text('open', key: ValueKey('open-prog-viewer')),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(const ValueKey('open-prog-viewer')));
      await tester.pump();
      final placeholderFinder = find.byKey(
        const ValueKey('remote-image-progressive-placeholder'),
      );
      await _pumpUntil(tester, () => placeholderFinder.evaluate().isNotEmpty);
      await tester.pump();

      expect(placeholderFinder, findsOneWidget);
      expect(
        find.byKey(const ValueKey('remote-image-progressive-indicator')),
        findsOneWidget,
      );
      expect(
        tester
            .widget<IconButton>(
              find.byKey(const ValueKey('media-viewer-zoom-in')),
            )
            .onPressed,
        isNull,
      );
      expect(
        tester
            .widget<IconButton>(
              find.byKey(const ValueKey('media-viewer-zoom-out')),
            )
            .onPressed,
        isNull,
      );
      expect(
        tester
            .widget<IconButton>(find.byKey(const ValueKey('media-viewer-save')))
            .onPressed,
        isNull,
      );

      // Right-clicking while p_ is still loading must not expose Save menu item.
      final l10n = lookupAppLocalizations(const Locale('en'));
      final placeholderCenter = tester.getCenter(placeholderFinder);
      final secondaryBefore = await tester.createGesture(
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await secondaryBefore.down(placeholderCenter);
      await secondaryBefore.up();
      await tester.pump();
      expect(find.text(l10n.commonSave), findsNothing);

      // Tapping directly on the visible placeholder keeps viewer open.
      await tester.tapAt(placeholderCenter);
      await tester.pump();
      expect(find.byType(MediaViewer), findsOneWidget);

      // Completing p_ swaps out placeholder and enables zoom + save (exporting p_).
      finishMain.complete();
      await _waitForViewerImageLoaded(tester);
      await tester.pump();

      expect(placeholderFinder, findsNothing);
      expect(
        find.byKey(const ValueKey('remote-image-progressive-indicator')),
        findsNothing,
      );
      expect(
        tester
            .widget<IconButton>(
              find.byKey(const ValueKey('media-viewer-zoom-in')),
            )
            .onPressed,
        isNotNull,
      );
      expect(
        tester
            .widget<IconButton>(find.byKey(const ValueKey('media-viewer-save')))
            .onPressed,
        isNotNull,
      );

      await tester.tap(find.byKey(const ValueKey('media-viewer-save')));
      for (var i = 0; i < 50 && exportedName == null; i++) {
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
      expect(exportedName, 'p_9999aaaabbbbccccddddeeeeffff0000.webp');
      expect(api.fetchImageRequests, [mainUrl]);

      // Re-open with pending p_ and verify tapping outer scrim dismisses viewer.
      await tester.tap(find.byKey(const ValueKey('media-viewer-close')));
      await tester.pump();
      await tester.pump();
      expect(find.byType(MediaViewer), findsNothing);
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
      final pendingDismiss = Completer<void>();
      addTearDown(() {
        if (!pendingDismiss.isCompleted) pendingDismiss.complete();
      });
      api.streamHandler = (url) async* {
        yield const CoreImageTransferEvent.progress(
          transferred: 0,
          total: null,
        );
        await pendingDismiss.future;
        yield CoreImageTransferEvent.downloaded(bytes: _png);
      };

      await tester.tap(find.byKey(const ValueKey('open-prog-viewer')));
      await tester.pump();
      await _pumpUntil(tester, () => placeholderFinder.evaluate().isNotEmpty);
      await tester.pump();
      expect(placeholderFinder, findsOneWidget);

      // Tap outer scrim margin outside the centered 1:1 placeholder rect.
      await tester.tapAt(const Offset(24, 300));
      await tester.pump();
      await tester.pump();
      expect(find.byType(MediaViewer), findsNothing);
      pendingDismiss.complete();
    },
  );

  testWidgets(
    'media viewer unmounts RemoteImage in deep sleep and restores current page on wake',
    (tester) async {
      const url1 = 'https://example.com/sleep-1.png';
      const url2 = 'https://example.com/sleep-2.png';
      final container = ProviderContainer(
        overrides: [
          initialAppLifecycleStateProvider.overrideWithValue(
            AppLifecycleState.resumed,
          ),
          deepSleepDelayProvider.overrideWithValue(Duration.zero),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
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
                onPressed: () =>
                    showMediaViewer(context, urls: const [url1, url2]),
                child: const Text('open', key: ValueKey('open-sleep-viewer')),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(const ValueKey('open-sleep-viewer')));
      await tester.pump();
      await tester.pump();

      String pageCounter() => tester
          .widget<Text>(find.byKey(const ValueKey('media-viewer-page-counter')))
          .data!;
      expect(pageCounter(), '1 / 2');
      expect(find.byType(RemoteImage), findsOneWidget);
      expect(tester.widget<RemoteImage>(find.byType(RemoteImage)).url, url1);

      // Navigate to the second image before entering deep sleep.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      await tester.pump();
      expect(pageCounter(), '2 / 2');
      expect(tester.widget<RemoteImage>(find.byType(RemoteImage)).url, url2);

      // Enter deep sleep: route remains mounted, heavy media widgets unmount.
      final powerController = container.read(appPowerModeProvider.notifier);
      powerController.updateLifecycleState(AppLifecycleState.hidden);
      await tester.pump();

      expect(container.read(isAppDeepSleepProvider), isTrue);
      expect(find.byType(MediaViewer), findsOneWidget);
      expect(
        find.byKey(const ValueKey('media-viewer-deep-sleep')),
        findsOneWidget,
      );
      expect(find.byType(RemoteImage), findsNothing);
      expect(find.byType(PageView), findsNothing);
      final sleepPlaceholder = tester.widget<ColoredBox>(
        find.byKey(const ValueKey('media-viewer-deep-sleep')),
      );
      expect(
        sleepPlaceholder.color,
        Theme.of(
          tester.element(find.byKey(const ValueKey('media-viewer-deep-sleep'))),
        ).colorScheme.scrim,
      );
      final sleepSemantics = tester.getSemantics(
        find.byKey(const ValueKey('media-viewer-deep-sleep')),
      );
      expect(sleepSemantics.label, mediaFileName(url2));

      // Return to foreground: RemoteImage remounts at the second image, not initialIndex.
      powerController.updateLifecycleState(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump();

      expect(container.read(isAppDeepSleepProvider), isFalse);
      expect(
        find.byKey(const ValueKey('media-viewer-deep-sleep')),
        findsNothing,
      );
      expect(pageCounter(), '2 / 2');
      expect(find.byType(RemoteImage), findsOneWidget);
      expect(tester.widget<RemoteImage>(find.byType(RemoteImage)).url, url2);
      expect(tester.widget<PageView>(find.byType(PageView)).physics, isNull);

      // Escape still dismisses the viewer while in deep sleep.
      powerController.updateLifecycleState(AppLifecycleState.hidden);
      await tester.pump();
      expect(find.byType(RemoteImage), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      await tester.pump();
      expect(find.byType(MediaViewer), findsNothing);
    },
  );

  testWidgets(
    'same-frame deep sleep flicker keeps loaded state, zoom controls, and page navigation intact',
    (tester) async {
      const url1 = 'https://example.com/flicker-1.png';
      const url2 = 'https://example.com/flicker-2.png';
      final container = ProviderContainer(
        overrides: [
          initialAppLifecycleStateProvider.overrideWithValue(
            AppLifecycleState.resumed,
          ),
          deepSleepDelayProvider.overrideWithValue(Duration.zero),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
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
                onPressed: () =>
                    showMediaViewer(context, urls: const [url1, url2]),
                child: const Text('open', key: ValueKey('open-flicker-viewer')),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(const ValueKey('open-flicker-viewer')));
      await tester.pump();
      await tester.runAsync(() async {
        await precacheImage(
          MemoryImage(_png),
          tester.element(find.byType(MediaViewer)),
        );
      });
      await _waitForViewerImageLoaded(tester);

      // Flip false -> true -> false before the viewer rebuilds.
      final powerController = container.read(appPowerModeProvider.notifier);
      powerController.updateLifecycleState(AppLifecycleState.hidden);
      powerController.updateLifecycleState(AppLifecycleState.resumed);
      await tester.pump();

      expect(
        find.byKey(const ValueKey('media-viewer-deep-sleep')),
        findsNothing,
      );
      expect(
        tester
            .widget<IconButton>(find.byKey(const ValueKey('media-viewer-save')))
            .onPressed,
        isNotNull,
      );

      final viewerFinder = find.byKey(
        const ValueKey('media-interactive-$url1'),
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

      // Reset zoom and verify page navigation still works.
      await tester.tap(find.byKey(const ValueKey('media-viewer-zoom-out')));
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      await tester.pump();
      expect(
        tester
            .widget<Text>(
              find.byKey(const ValueKey('media-viewer-page-counter')),
            )
            .data,
        '2 / 2',
      );
    },
  );

  testWidgets(
    'deep sleep resets zoom and loaded state and preserves arrow navigation and Escape after wake',
    (tester) async {
      const url1 = 'https://example.com/zoom-sleep-1.png';
      const url2 = 'https://example.com/zoom-sleep-2.png';
      final container = ProviderContainer(
        overrides: [
          initialAppLifecycleStateProvider.overrideWithValue(
            AppLifecycleState.resumed,
          ),
          deepSleepDelayProvider.overrideWithValue(Duration.zero),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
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
                onPressed: () =>
                    showMediaViewer(context, urls: const [url1, url2]),
                child: const Text(
                  'open',
                  key: ValueKey('open-zoom-sleep-viewer'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(const ValueKey('open-zoom-sleep-viewer')));
      await tester.pump();
      await tester.runAsync(() async {
        await precacheImage(
          MemoryImage(_png),
          tester.element(find.byType(MediaViewer)),
        );
      });
      await _waitForViewerImageLoaded(tester);

      await tester.tap(find.byKey(const ValueKey('media-viewer-zoom-in')));
      await tester.pump();
      expect(
        tester.widget<PageView>(find.byType(PageView)).physics,
        isA<NeverScrollableScrollPhysics>(),
      );

      final powerController = container.read(appPowerModeProvider.notifier);
      powerController.updateLifecycleState(AppLifecycleState.hidden);
      await tester.pump();
      expect(
        find.byKey(const ValueKey('media-viewer-deep-sleep')),
        findsOneWidget,
      );

      // Pause fresh loads during wake check so reset loaded/zoom state is observable immediately.
      final holdReload = Completer<void>();
      addTearDown(() {
        if (!holdReload.isCompleted) holdReload.complete();
      });
      api.streamHandler = (url) async* {
        await holdReload.future;
        yield CoreImageTransferEvent.downloaded(bytes: _png);
      };
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();

      powerController.updateLifecycleState(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump();

      expect(
        tester
            .widget<IconButton>(find.byKey(const ValueKey('media-viewer-save')))
            .onPressed,
        isNull,
      );
      expect(
        tester
            .widget<IconButton>(
              find.byKey(const ValueKey('media-viewer-zoom-out')),
            )
            .onPressed,
        isNull,
      );
      expect(
        tester
            .widget<IconButton>(
              find.byKey(const ValueKey('media-viewer-zoom-in')),
            )
            .onPressed,
        isNull,
      );
      expect(tester.widget<PageView>(find.byType(PageView)).physics, isNull);

      // Keyboard focus stays attached after wake: arrows navigate and Escape closes.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      await tester.pump();
      expect(
        tester
            .widget<Text>(
              find.byKey(const ValueKey('media-viewer-page-counter')),
            )
            .data,
        '2 / 2',
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      await tester.pump();
      expect(find.byType(MediaViewer), findsNothing);
      holdReload.complete();
    },
  );

  testWidgets(
    'stale onLoaded callbacks during deep sleep do not mark image as loaded',
    (tester) async {
      const url = 'https://example.com/stale-loaded.png';
      final holdLoad = Completer<void>();
      addTearDown(() {
        if (!holdLoad.isCompleted) holdLoad.complete();
      });
      api.streamHandler = (requestedUrl) async* {
        yield const CoreImageTransferEvent.progress(
          transferred: 0,
          total: null,
        );
        await holdLoad.future;
        yield CoreImageTransferEvent.downloaded(bytes: _png);
      };

      final container = ProviderContainer(
        overrides: [
          initialAppLifecycleStateProvider.overrideWithValue(
            AppLifecycleState.resumed,
          ),
          deepSleepDelayProvider.overrideWithValue(Duration.zero),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            locale: const Locale('en'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: true),
              child: child!,
            ),
            home: const Scaffold(body: MediaViewer(urls: [url])),
          ),
        ),
      );
      await tester.pump();

      final staleOnLoaded = tester
          .widget<RemoteImage>(find.byType(RemoteImage))
          .onLoaded!;
      expect(
        tester
            .widget<IconButton>(find.byKey(const ValueKey('media-viewer-save')))
            .onPressed,
        isNull,
      );

      // Fire stale callback before deep sleep build runs (isAppDeepSleepProvider is already true).
      final powerController = container.read(appPowerModeProvider.notifier);
      powerController.updateLifecycleState(AppLifecycleState.hidden);
      staleOnLoaded();
      await tester.pump();

      // Fire stale callback again while suspended in deep sleep.
      expect(
        find.byKey(const ValueKey('media-viewer-deep-sleep')),
        findsOneWidget,
      );
      staleOnLoaded();

      // Wake up while load is still pending: buttons must remain disabled.
      powerController.updateLifecycleState(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump();

      expect(
        tester
            .widget<IconButton>(find.byKey(const ValueKey('media-viewer-save')))
            .onPressed,
        isNull,
      );
      expect(
        tester
            .widget<IconButton>(
              find.byKey(const ValueKey('media-viewer-zoom-in')),
            )
            .onPressed,
        isNull,
      );
      holdLoad.complete();
    },
  );
}
