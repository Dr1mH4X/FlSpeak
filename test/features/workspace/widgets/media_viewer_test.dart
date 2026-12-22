import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import 'package:flspeak/core/notices.dart';
import 'package:flspeak/core/platform/file_export.dart';
import 'package:flspeak/features/workspace/widgets/media_viewer.dart';
import 'package:flspeak/l10n/app_localizations.dart';
import 'package:flspeak/localization.dart';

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
}
