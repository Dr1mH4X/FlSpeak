import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:material_ui/material_ui.dart'
    hide FilledButton, IconButton, TextButton;
import 'package:flutter/services.dart' show MethodCall, SystemChannels;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flspeak/core/models.dart';
import 'package:flspeak/core/notices.dart';
import 'package:flspeak/core/platform/file_export.dart';
import 'package:flspeak/core/providers.dart';
import 'package:flspeak/features/workspace/widgets/media_grid.dart';
import 'package:flspeak/features/workspace/widgets/media_viewer.dart';
import 'package:flspeak/features/workspace/widgets/message_content.dart';
import 'package:flspeak/l10n/app_localizations.dart';
import 'package:flspeak/localization.dart';
import 'package:flspeak/widgets/prism.dart'
    show FilledButton, IconButton, PrismRootScope, TextButton;
import 'package:flspeak/widgets/progress_ring.dart';
import 'package:flspeak/widgets/remote_image.dart';

import '../support/fake_rust_lib_api.dart';

final _zh = lookupAppLocalizations(const Locale('zh'));
final _en = lookupAppLocalizations(const Locale('en'));

final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGNIcznzHwAFAAJ2x7r4FgAAAABJRU5ErkJggg==',
);

final _tallPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAoAAABGCAIAAAB6ypL9AAAAH0lEQVR4nGNowAsYRqVHpUelR6VHpUelR6VHpaknDQA/Rxo9dUgbEwAAAABJRU5ErkJggg==',
);

final _widePng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAHgAAAAKCAIAAADw7A1PAAAANElEQVR4nO3OMQEAAAiAMKIb3RZy4BKMeSewAxXYgQrsQAV2oAI7UIEdqMAOVGAHKrADFQtd5AhqwoDESwAAAABJRU5ErkJggg==',
);

class _Api extends FakeRustLibApi {
  final requests = <String>[];
  final calls =
      <({String url, bool allowUntrusted, bool bypassNegativeCache})>[];
  final cacheLookups = <String>[];
  final cachedImages = <String, Uint8List>{};
  final gatedUrls = <String>{};
  bool fail = false;
  Stream<CoreImageTransferEvent> Function(String url)? streamHandler;

  @override
  Future<Uint8List?> crateApiSessionLoadCachedImage({
    required String url,
  }) async {
    cacheLookups.add(url);
    return cachedImages[url];
  }

  @override
  Future<Uint8List> crateApiSessionFetchImage({
    required String url,
    required bool allowUntrustedNetwork,
    required bool bypassNegativeCache,
  }) async {
    requests.add(url);
    calls.add((
      url: url,
      allowUntrusted: allowUntrustedNetwork,
      bypassNegativeCache: bypassNegativeCache,
    ));
    if (gatedUrls.contains(url) && !allowUntrustedNetwork) {
      throw const CoreError.externalImageConfirmationRequired();
    }
    if (fail) throw const CoreError.connection(message: 'offline');
    return _png;
  }

  @override
  Stream<CoreImageTransferEvent> crateApiSessionFetchImageStream({
    required String url,
    required bool allowUntrustedNetwork,
    required bool bypassNegativeCache,
  }) async* {
    if (streamHandler != null) {
      requests.add(url);
      calls.add((
        url: url,
        allowUntrusted: allowUntrustedNetwork,
        bypassNegativeCache: bypassNegativeCache,
      ));
      yield* streamHandler!(url);
      return;
    }
    try {
      yield CoreImageTransferEvent.downloaded(
        bytes: await crateApiSessionFetchImage(
          url: url,
          allowUntrustedNetwork: allowUntrustedNetwork,
          bypassNegativeCache: bypassNegativeCache,
        ),
      );
    } on CoreError catch (error) {
      yield CoreImageTransferEvent.failed(error: error);
    }
  }
}

Future<void> _mount(WidgetTester tester, Widget child) async {
  await tester.pumpWidget(
    ProviderScope(
      child: MaterialApp(
        locale: const Locale('zh'),
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: child),
      ),
    ),
  );
  // Codec completion uses the engine's real clock, outside widget-test fake time.
  await tester.runAsync(() async {
    await precacheImage(
      MemoryImage(_png),
      tester.element(find.byType(Scaffold)),
    );
    await Future<void>.delayed(Duration.zero);
  });
  await tester.pump();
  final images = tester.widgetList<Image>(find.byType(Image)).toList();
  if (images.isNotEmpty) {
    final context = tester.element(find.byType(Scaffold));
    await tester.runAsync(
      () => Future.wait([
        for (final image in images)
          precacheImage(image.image, context, onError: (_, _) {}),
      ]),
    );
  }
}

Future<void> _settleImages(WidgetTester tester) async {
  // Let dialog / PageView transitions mount the target page before decoding its image on the real clock.
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  final images = tester.widgetList<Image>(find.byType(Image)).toList();
  if (images.isNotEmpty) {
    final context = tester.element(find.byType(Scaffold).last);
    await tester.runAsync(
      () => Future.wait([
        for (final image in images)
          precacheImage(image.image, context, onError: (_, _) {}),
      ]),
    );
  }
  await tester.pumpAndSettle();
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

void main() {
  final api = _Api();
  setUpAll(() => overrideRustLibApi(api));
  setUp(() {
    api.requests.clear();
    api.calls.clear();
    api.cacheLookups.clear();
    api.cachedImages.clear();
    api.gatedUrls.clear();
    api.fail = false;
    api.streamHandler = null;
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  });

  for (final text in [
    'https://example.com/a.png',
    '[IMG]https://example.com/a.png[/IMG]',
    '![cat](https://example.com/a.png)',
  ]) {
    testWidgets('chat loads standalone image through Rust: $text', (
      tester,
    ) async {
      await _mount(
        tester,
        MessageContent(text: text, style: const TextStyle()),
      );
      await tester.pumpAndSettle();
      expect(api.requests, ['https://example.com/a.png']);
      expect(find.byType(Image), findsOneWidget);
    });
  }

  testWidgets('media wall and viewer share the guarded request', (
    tester,
  ) async {
    const url = 'https://example.com/shared.png';
    await _mount(
      tester,
      Row(
        children: [
          Expanded(
            child: MediaGrid(urls: const [url], onOpen: (_) {}),
          ),
          const Expanded(child: MediaViewer(urls: [url])),
        ],
      ),
    );
    await tester.pumpAndSettle();
    expect(api.requests, [url]);
    expect(find.byType(Image), findsNWidgets(2));
  });

  testWidgets('failed fetch retries in place and succeeds', (tester) async {
    api.fail = true;
    await _mount(
      tester,
      const RemoteImage(url: 'https://example.com/retry.png'),
    );
    await tester.pumpAndSettle();
    expect(find.text(_zh.chatImageLoadFailed), findsOneWidget);
    api.fail = false;
    await tester.tap(find.byKey(const ValueKey('remote-image-retry')));
    await _settleImages(tester);
    expect(api.requests, hasLength(2));
    expect(find.byType(Image), findsOneWidget);
    expect(find.text(_zh.chatImageLoadFailed), findsNothing);
  });

  testWidgets('viewer opens, changes page and closes', (tester) async {
    await _mount(
      tester,
      Builder(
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
    );
    await tester.tap(find.byKey(const ValueKey('open-viewer')));
    await _settleImages(tester);
    String counterText() => tester
        .widget<Text>(find.byKey(const ValueKey('media-viewer-page-counter')))
        .data!;
    expect(counterText(), allOf(contains('1'), contains('2')));
    final firstCounter = counterText();
    await tester.tap(find.byIcon(Icons.chevron_right_rounded));
    await _settleImages(tester);
    expect(counterText(), isNot(firstCounter));
    expect(counterText(), contains('2'));
    await tester.tap(find.byIcon(Icons.close_rounded));
    await tester.pumpAndSettle();
    expect(find.byType(MediaViewer), findsNothing);
  });

  testWidgets('grid and chat bound decode width while viewer stays full-res', (
    tester,
  ) async {
    await _mount(
      tester,
      const Row(
        children: [
          Expanded(
            child: SizedBox(
              width: 300,
              height: 300,
              child: MediaGrid(
                urls: ['https://example.com/grid.png'],
                onOpen: _noopOpen,
              ),
            ),
          ),
          Expanded(
            child: SizedBox(
              width: 400,
              height: 300,
              child: MessageContent(
                text: 'https://example.com/chat.png',
                style: TextStyle(),
              ),
            ),
          ),
          Expanded(child: MediaViewer(urls: ['https://example.com/full.png'])),
        ],
      ),
    );
    await tester.pumpAndSettle();

    final gridImage = tester.widget<Image>(
      find.descendant(of: find.byType(MediaGrid), matching: find.byType(Image)),
    );
    expect(gridImage.image, isA<ResizeImage>());
    expect((gridImage.image as ResizeImage).width, inInclusiveRange(1, 512));

    final chatImage = tester.widget<Image>(
      find.descendant(
        of: find.byType(MessageContent),
        matching: find.byType(Image),
      ),
    );
    expect(chatImage.image, isA<ResizeImage>());
    expect((chatImage.image as ResizeImage).width, inInclusiveRange(1, 1024));

    final viewerImage = tester.widget<Image>(
      find.descendant(
        of: find.byType(MediaViewer),
        matching: find.byType(Image),
      ),
    );
    expect(viewerImage.image, isNot(isA<ResizeImage>()));
  });

  testWidgets(
    'download ProgressRing displays determinate progress and ImageCache avoids duplicate fetch on remount',
    (tester) async {
      const url = 'https://example.com/progress.png';
      final stream = StreamController<CoreImageTransferEvent>();
      api.streamHandler = (_) => stream.stream;

      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(
            locale: Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(body: RemoteImage(url: url)),
          ),
        ),
      );
      stream.add(
        const CoreImageTransferEvent.progress(transferred: 50, total: 100),
      );
      await tester.pump();

      final ringFinder = find.byType(ProgressRing);
      expect(ringFinder, findsOneWidget);
      expect(
        tester.widget<ProgressRing>(ringFinder).progress,
        closeTo(0.5, 0.01),
      );

      stream.add(CoreImageTransferEvent.downloaded(bytes: _png));
      await stream.close();
      await tester.runAsync(() async {
        await precacheImage(
          const RemoteUrlImageProvider(url),
          tester.element(find.byType(Scaffold)),
        );
        await Future<void>.delayed(Duration.zero);
      });
      await tester.pumpAndSettle();
      expect(api.requests, [url]);
      expect(find.byType(ProgressRing), findsNothing);
      expect(find.byType(Image), findsOneWidget);

      // Unmount and remount the same URL: ImageCache serves the decoded image without refetching.
      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(
            locale: Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(body: RemoteImage(url: url)),
          ),
        ),
      );
      await tester.pump();
      expect(api.requests, [url]);
      expect(find.byType(Image), findsOneWidget);
    },
  );

  testWidgets(
    'tsfile image fetches within pinned channel, rejects cross-channel, and degrades in place when locked',
    (tester) async {
      final core = _TsImageCore();
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          sessionViewProvider.overrideWith(_ConnectedSession.new),
        ],
      );
      addTearDown(container.dispose);

      // Matching channelId succeeds.
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            locale: Locale('en'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: MessageContent(
                text: '![](<tsfile://5/flspeak-images/shot.png>)',
                channelId: 5,
                style: TextStyle(),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(core.fetches, [(5, '/flspeak-images/shot.png')]);
      expect(find.byType(Image), findsOneWidget);

      // Cross-channel tsfile:// must NOT call FFI and must render unavailable.
      core.fetches.clear();
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            locale: Locale('en'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: RemoteImage(
                url: 'tsfile://9/flspeak-images/secret.png',
                channelId: 5,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(core.fetches, isEmpty);
      expect(find.text(_en.chatImageChannelUnavailable), findsOneWidget);

      // Locked channel degrades in place with retry and no password dialog.
      core.locked = true;
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            locale: Locale('en'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: RemoteImage(
                url: 'tsfile://5/flspeak-images/locked.png',
                channelId: 5,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(_en.chatImageChannelLocked), findsOneWidget);
      expect(find.byType(TextField), findsNothing);

      // Retry succeeds after channel is unlocked.
      core.locked = false;
      await tester.tap(find.byKey(const ValueKey('remote-image-retry')));
      await tester.pumpAndSettle();
      expect(find.byType(Image), findsOneWidget);
    },
  );

  testWidgets(
    'external image placeholder hides URL and confirms with cancel, copy, and load',
    (tester) async {
      const url = 'https://tracker.example.com/pixel.png?token=secret-123';
      api.gatedUrls.add(url);
      String? copiedText;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (
            MethodCall call,
          ) async {
            if (call.method == 'Clipboard.setData') {
              copiedText = (call.arguments as Map)['text'] as String?;
            }
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null),
      );

      final container = ProviderContainer();
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            locale: Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: PrismRootScope(
              brightness: Brightness.light,
              crossFadeTheme: false,
              child: Scaffold(body: RemoteImage(url: url)),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Placeholder must not expose host or full URL before tap.
      final placeholder = find.byKey(
        const ValueKey('remote-image-placeholder'),
      );
      expect(placeholder, findsOneWidget);
      expect(find.text(_zh.chatExternalImageTapToLoad), findsOneWidget);
      expect(find.textContaining('tracker.example.com'), findsNothing);
      expect(find.textContaining('secret-123'), findsNothing);
      expect(api.calls.single.allowUntrusted, isFalse);

      // Tap opens dialog showing full URL (click-to-copy) with cancel / load actions.
      await tester.tap(placeholder);
      await tester.pumpAndSettle();
      expect(find.text(_zh.chatExternalImageConfirmTitle), findsOneWidget);
      expect(find.text(url), findsOneWidget);
      final urlBox = find.byKey(const ValueKey('external-image-url'));
      final cancelButton = find.byKey(const ValueKey('external-image-cancel'));
      final loadButton = find.byKey(const ValueKey('external-image-load'));
      expect(urlBox, findsOneWidget);
      expect(cancelButton, findsOneWidget);
      expect(loadButton, findsOneWidget);
      expect(find.byKey(const ValueKey('external-image-copy')), findsNothing);
      final cancelRect = tester.getRect(cancelButton);
      final loadRect = tester.getRect(loadButton);
      expect(cancelRect.left, lessThan(loadRect.left));
      expect(cancelRect.center.dy, closeTo(loadRect.center.dy, 0.5));
      expect(cancelRect.height, closeTo(loadRect.height, 0.5));
      expect(cancelRect.width, closeTo(loadRect.width, 0.5));
      expect(
        tester
            .widget<FilledButton>(loadButton)
            .style
            ?.backgroundColor
            ?.resolve(const <WidgetState>{}),
        isNot(
          tester
              .widget<TextButton>(cancelButton)
              .style
              ?.backgroundColor
              ?.resolve(const <WidgetState>{}),
        ),
      );

      // Tapping the URL box copies full URL without dismissing dialog or loading image.
      await tester.tap(urlBox);
      await tester.pump();
      expect(copiedText, url);
      expect(
        container.read(noticeCenterProvider).single.message,
        _zh.aboutCopySuccess,
      );
      expect(find.text(_zh.chatExternalImageConfirmTitle), findsOneWidget);
      expect(api.calls, hasLength(1));

      // Cancel closes dialog without approving or fetching.
      await tester.tap(cancelButton);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('external-image-load')), findsNothing);
      expect(placeholder, findsOneWidget);
      expect(api.calls, hasLength(1));

      // Re-open dialog and confirm load -> approves URL and bypasses negative cache.
      await tester.tap(placeholder);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('external-image-load')));
      await _settleImages(tester);
      expect(api.calls, hasLength(2));
      expect(api.calls.last.allowUntrusted, isTrue);
      expect(api.calls.last.bypassNegativeCache, isTrue);
      expect(find.byType(Image), findsOneWidget);
    },
  );

  testWidgets(
    'cached or whitelisted image loads directly without confirmation dialog',
    (tester) async {
      const url = 'https://i.146514.xyz/202612/cached.webp';
      await _mount(tester, const RemoteImage(url: url));
      await tester.pumpAndSettle();

      expect(api.calls.single.url, url);
      expect(api.calls.single.allowUntrusted, isFalse);
      expect(find.byType(Image), findsOneWidget);
      expect(
        find.byKey(const ValueKey('remote-image-placeholder')),
        findsNothing,
      );
      expect(find.byKey(const ValueKey('external-image-load')), findsNothing);
    },
  );

  testWidgets(
    'MessageContent external image placeholder confirms without triggering onImageTap until loaded',
    (tester) async {
      const url = 'https://external.example.com/chat.png';
      api.gatedUrls.add(url);
      String? tappedUrl;

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            locale: const Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: PrismRootScope(
              brightness: Brightness.light,
              crossFadeTheme: false,
              child: Scaffold(
                body: MessageContent(
                  text: url,
                  style: const TextStyle(),
                  onImageTap: (value) => tappedUrl = value,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final placeholder = find.byKey(
        const ValueKey('remote-image-placeholder'),
      );
      expect(placeholder, findsOneWidget);
      expect(find.textContaining('external.example.com'), findsNothing);
      await tester.tap(placeholder);
      await tester.pumpAndSettle();
      expect(tappedUrl, isNull);
      expect(find.text(_zh.chatExternalImageConfirmTitle), findsOneWidget);
      expect(find.text(url), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('external-image-load')));
      await _settleImages(tester);
      expect(tappedUrl, isNull);
      expect(find.byType(Image), findsOneWidget);

      await tester.tap(find.byType(Image));
      await tester.pump();
      expect(tappedUrl, url);
    },
  );

  testWidgets(
    'MediaGrid placeholder intercepts tap for confirmation instead of opening viewer',
    (tester) async {
      const url = 'https://external.example.com/pic.png';
      api.gatedUrls.add(url);
      var opened = false;
      final container = ProviderContainer();
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            locale: const Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: PrismRootScope(
              brightness: Brightness.light,
              crossFadeTheme: false,
              child: Scaffold(
                body: SizedBox(
                  width: 480,
                  height: 480,
                  child: MediaGrid(
                    urls: const [url],
                    onOpen: (_) => opened = true,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final placeholder = find.byKey(
        const ValueKey('remote-image-placeholder'),
      );
      expect(placeholder, findsOneWidget);
      await tester.tap(placeholder);
      await tester.pumpAndSettle();
      expect(opened, isFalse);
      expect(find.text(_zh.chatExternalImageConfirmTitle), findsOneWidget);
      expect(find.text(url), findsOneWidget);
    },
  );

  testWidgets(
    'MediaViewer keeps save disabled, ignores double-tap zoom, and opens confirm dialog immediately while unloaded',
    (tester) async {
      const url = 'https://external.example.com/save.png';
      api.gatedUrls.add(url);
      var exported = false;
      final container = ProviderContainer(
        overrides: [
          fileExportProvider.overrideWithValue((_, _) async {
            exported = true;
            return true;
          }),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            locale: Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: PrismRootScope(
              brightness: Brightness.light,
              crossFadeTheme: false,
              child: Scaffold(body: MediaViewer(urls: [url])),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final saveFinder = find.byKey(const ValueKey('media-viewer-save'));
      expect(tester.widget<IconButton>(saveFinder).onPressed, isNull);
      final placeholder = find.byKey(
        const ValueKey('remote-image-placeholder'),
      );
      expect(placeholder, findsOneWidget);

      // Double-tapping the viewer background while unloaded must not zoom.
      final viewerFinder = find.byKey(const ValueKey('media-interactive-$url'));
      final viewerTopLeft = tester.getTopLeft(viewerFinder);
      await tester.tapAt(viewerTopLeft + const Offset(20, 20));
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tapAt(viewerTopLeft + const Offset(20, 20));
      await tester.pumpAndSettle();
      final transform = tester
          .widget<InteractiveViewer>(viewerFinder)
          .transformationController!;
      expect(transform.value.getMaxScaleOnAxis(), closeTo(1.0, 0.001));
      expect(find.byKey(const ValueKey('external-image-load')), findsNothing);

      // Single-tapping the placeholder opens confirmation immediately (no double-tap delay).
      await tester.tap(placeholder);
      await tester.pump();
      expect(find.text(_zh.chatExternalImageConfirmTitle), findsOneWidget);
      expect(find.text(url), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('external-image-cancel')));
      await tester.pumpAndSettle();
      expect(tester.widget<IconButton>(saveFinder).onPressed, isNull);
      expect(api.calls.every((c) => !c.allowUntrusted), isTrue);

      await tester.tap(placeholder);
      await tester.pump();
      expect(find.text(_zh.chatExternalImageConfirmTitle), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('external-image-load')));
      await _settleImages(tester);
      expect(api.calls.any((c) => c.allowUntrusted), isTrue);
      expect(find.byType(Image), findsOneWidget);
      expect(tester.widget<IconButton>(saveFinder).onPressed, isNotNull);
      expect(exported, isFalse);
    },
  );

  testWidgets(
    'external image confirm dialog keeps two side-by-side buttons on compact screens',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      const url = 'https://external.example.com/compact.png';
      api.gatedUrls.add(url);
      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(
            locale: Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: PrismRootScope(
              brightness: Brightness.light,
              crossFadeTheme: false,
              child: Scaffold(body: RemoteImage(url: url)),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('remote-image-placeholder')));
      await tester.pumpAndSettle();

      final cancelRect = tester.getRect(
        find.byKey(const ValueKey('external-image-cancel')),
      );
      final loadRect = tester.getRect(
        find.byKey(const ValueKey('external-image-load')),
      );
      expect(cancelRect.left, lessThan(loadRect.left));
      expect(cancelRect.center.dy, closeTo(loadRect.center.dy, 0.5));
      expect(cancelRect.width, closeTo(loadRect.width, 0.5));
      expect(cancelRect.height, closeTo(loadRect.height, 0.5));
    },
  );

  testWidgets(
    'chat bubble and media grid prefer t_ thumbnail while viewer and callbacks keep p_ original URL',
    (tester) async {
      const mainUrl =
          'https://i.146514.xyz/202612/p_0123456789abcdef0123456789abcdef.webp';
      const thumbUrl =
          'https://i.146514.xyz/202612/t_0123456789abcdef0123456789abcdef.webp';
      String? tappedUrl;

      await _mount(
        tester,
        Row(
          children: [
            Expanded(
              child: SizedBox(
                width: 300,
                height: 300,
                child: MessageContent(
                  text: mainUrl,
                  style: const TextStyle(),
                  onImageTap: (u) => tappedUrl = u,
                ),
              ),
            ),
            const Expanded(
              child: SizedBox(
                width: 300,
                height: 300,
                child: MediaGrid(urls: [mainUrl], onOpen: _noopOpen),
              ),
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();

      expect(api.requests, [thumbUrl]);
      await tester.tap(
        find.descendant(
          of: find.byType(MessageContent),
          matching: find.byType(Image),
        ),
      );
      await tester.pump();
      expect(tappedUrl, mainUrl);

      api.requests.clear();
      await _mount(tester, const MediaViewer(urls: [mainUrl]));
      await tester.pumpAndSettle();
      expect(api.requests, [mainUrl]);
    },
  );

  testWidgets(
    'RemoteImage falls back to p_ original when t_ thumbnail fails, never exposes t_ on total failure, and resets cleanly on URL switch',
    (tester) async {
      const mainUrlA =
          'https://i.146514.xyz/202612/p_abcdef0123456789abcdef0123456789.webp';
      const thumbUrlA =
          'https://i.146514.xyz/202612/t_abcdef0123456789abcdef0123456789.webp';
      const mainUrlB =
          'https://i.146514.xyz/202612/p_fedcba9876543210fedcba9876543210.webp';
      const thumbUrlB =
          'https://i.146514.xyz/202612/t_fedcba9876543210fedcba9876543210.webp';

      api.streamHandler = (url) async* {
        if (url == thumbUrlA) {
          yield const CoreImageTransferEvent.failed(
            error: CoreError.connection(message: 'thumb missing'),
          );
          return;
        }
        yield CoreImageTransferEvent.downloaded(bytes: _png);
      };

      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(
            locale: Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: RemoteImage(url: mainUrlA, preferThumbnail: true),
            ),
          ),
        ),
      );
      await _settleImages(tester);

      expect(api.requests, [thumbUrlA, mainUrlA]);
      expect(find.byType(Image), findsOneWidget);
      expect(find.text(_zh.chatImageLoadFailed), findsNothing);

      // Reusing the same RemoteImage state for a new URL must still try its t_ thumbnail first.
      api.requests.clear();
      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(
            locale: Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: RemoteImage(url: mainUrlB, preferThumbnail: true),
            ),
          ),
        ),
      );
      await _settleImages(tester);

      expect(api.requests, [thumbUrlB]);
      expect(find.byType(Image), findsOneWidget);

      // When both t_ and p_ fail, error UI shows original p_ URL rather than internal t_ URL.
      api.requests.clear();
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
      api.streamHandler = (_) async* {
        yield const CoreImageTransferEvent.failed(
          error: CoreError.connection(message: 'both offline'),
        );
      };

      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(
            locale: Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: RemoteImage(
                key: ValueKey('both-fail'),
                url: mainUrlA,
                preferThumbnail: true,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(api.requests, [thumbUrlA, mainUrlA]);
      expect(find.text(_zh.chatImageLoadFailed), findsOneWidget);
      expect(find.text(mainUrlA), findsOneWidget);
      expect(find.text(thumbUrlA), findsNothing);
    },
  );

  testWidgets(
    'RemoteImage(preferThumbnail: true) uses cached p_ original without network fetch and falls back to t_ if cached bytes are corrupt',
    (tester) async {
      const mainUrl =
          'https://i.146514.xyz/202612/p_22223333444455556666777788889999.gif';
      api.cachedImages[mainUrl] = _png;

      await _mount(
        tester,
        const RemoteImage(url: mainUrl, preferThumbnail: true),
      );
      await tester.pumpAndSettle();

      expect(api.cacheLookups, [mainUrl]);
      expect(api.requests, isEmpty);
      expect(find.byType(Image), findsOneWidget);

      // Corrupt cached bytes fall back to t_ thumbnail instead of failing.
      const corruptMainUrl =
          'https://i.146514.xyz/202612/p_3333444455556666777788889999aaaa.webp';
      const corruptThumbUrl =
          'https://i.146514.xyz/202612/t_3333444455556666777788889999aaaa.webp';
      api.cacheLookups.clear();
      api.requests.clear();
      api.cachedImages[corruptMainUrl] = Uint8List.fromList([1, 2, 3, 4]);

      await _mount(
        tester,
        const RemoteImage(url: corruptMainUrl, preferThumbnail: true),
      );
      await tester.pumpAndSettle();

      expect(api.cacheLookups, [corruptMainUrl]);
      expect(api.requests, [corruptThumbUrl]);
      expect(find.byType(Image), findsOneWidget);
      expect(find.text(_zh.chatImageLoadFailed), findsNothing);
    },
  );

  testWidgets(
    'RemoteImage(progressiveThumbnail: true) skips t_ on direct p_ hit, shows cached t_ during p_ download, and swaps cleanly on p_ load',
    (tester) async {
      // Direct hit (no Progress event before Downloaded) must not read t_ from disk.
      const directMainUrl =
          'https://i.146514.xyz/202612/p_444455556666777788889999aaaabbbb.webp';
      const directThumbUrl =
          'https://i.146514.xyz/202612/t_444455556666777788889999aaaabbbb.webp';
      api.cachedImages[directThumbUrl] = _png;

      var directLoaded = false;
      await _mount(
        tester,
        RemoteImage(
          url: directMainUrl,
          progressiveThumbnail: true,
          onLoaded: () => directLoaded = true,
        ),
      );
      await tester.pumpAndSettle();

      expect(directLoaded, isTrue);
      expect(api.requests, [directMainUrl]);
      expect(api.cacheLookups, isEmpty);
      expect(
        find.byKey(const ValueKey('remote-image-progressive-placeholder')),
        findsNothing,
      );

      // Network miss (Progress emitted) shows cached t_ placeholder until p_ completes.
      api.requests.clear();
      api.cacheLookups.clear();
      const progMainUrl =
          'https://i.146514.xyz/202612/p_55556666777788889999aaaabbbbcccc.webp';
      const progThumbUrl =
          'https://i.146514.xyz/202612/t_55556666777788889999aaaabbbbcccc.webp';
      api.cachedImages[progThumbUrl] = _png;
      final finishMain = Completer<void>();
      addTearDown(() {
        if (!finishMain.isCompleted) finishMain.complete();
      });
      api.streamHandler = (url) async* {
        if (url == progMainUrl) {
          yield const CoreImageTransferEvent.progress(
            transferred: 0,
            total: null,
          );
          yield const CoreImageTransferEvent.progress(
            transferred: 40,
            total: 100,
          );
          await finishMain.future;
          yield CoreImageTransferEvent.downloaded(bytes: _png);
        }
      };

      var mainLoaded = false;
      final placeholderStates = <bool>[];
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            locale: const Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: Center(
                child: RemoteImage(
                  url: progMainUrl,
                  progressiveThumbnail: true,
                  onLoaded: () => mainLoaded = true,
                  onPlaceholderChanged: placeholderStates.add,
                ),
              ),
            ),
          ),
        ),
      );
      await _pumpUntil(
        tester,
        () =>
            find
                .byKey(const ValueKey('remote-image-progressive-placeholder'))
                .evaluate()
                .isNotEmpty &&
            placeholderStates.isNotEmpty,
      );

      expect(api.requests, [progMainUrl]);
      expect(api.cacheLookups, [progThumbUrl]);
      expect(mainLoaded, isFalse);
      expect(placeholderStates, [true]);
      expect(
        find.byKey(const ValueKey('remote-image-progressive-placeholder')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('remote-image-progressive-indicator')),
        findsOneWidget,
      );

      finishMain.complete();
      await _pumpUntil(tester, () => mainLoaded);
      await tester.pump();

      expect(mainLoaded, isTrue);
      expect(placeholderStates, [true, false]);
      expect(
        find.byKey(const ValueKey('remote-image-progressive-placeholder')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('remote-image-progressive-indicator')),
        findsNothing,
      );
    },
  );

  testWidgets(
    'RemoteImage(progressiveThumbnail: true) reuses in-flight t_ without duplicate fetch and does not fetch uncached t_',
    (tester) async {
      // In-flight t_ started by preview bubble is reused by progressive viewer.
      const mainUrl =
          'https://i.146514.xyz/202612/p_6666777788889999aaaabbbbccccdddd.webp';
      const thumbUrl =
          'https://i.146514.xyz/202612/t_6666777788889999aaaabbbbccccdddd.webp';
      final finishThumb = Completer<void>();
      final finishMain = Completer<void>();
      addTearDown(() {
        if (!finishThumb.isCompleted) finishThumb.complete();
        if (!finishMain.isCompleted) finishMain.complete();
      });
      api.streamHandler = (url) async* {
        if (url == thumbUrl) {
          yield const CoreImageTransferEvent.progress(
            transferred: 0,
            total: null,
          );
          await finishThumb.future;
          yield CoreImageTransferEvent.downloaded(bytes: _png);
          return;
        }
        if (url == mainUrl) {
          yield const CoreImageTransferEvent.progress(
            transferred: 0,
            total: null,
          );
          await finishMain.future;
          yield CoreImageTransferEvent.downloaded(bytes: _png);
        }
      };

      // First mount bubble alone and wait deterministically until t_ is in-flight.
      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(
            locale: Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: Column(
                children: [
                  Expanded(
                    child: RemoteImage(
                      key: ValueKey('bubble-thumb'),
                      url: mainUrl,
                      preferThumbnail: true,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await _pumpUntil(tester, () => api.requests.contains(thumbUrl));

      // Now mount progressive viewer while t_ is guaranteed in-flight.
      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(
            locale: Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: Column(
                children: [
                  Expanded(
                    child: RemoteImage(
                      key: ValueKey('bubble-thumb'),
                      url: mainUrl,
                      preferThumbnail: true,
                    ),
                  ),
                  Expanded(
                    child: RemoteImage(
                      key: ValueKey('viewer-prog'),
                      url: mainUrl,
                      progressiveThumbnail: true,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await _pumpUntil(tester, () => api.requests.contains(mainUrl));
      await tester.pump();

      // Finish thumb while main is still pending: progressive widget reuses in-flight thumb.
      finishThumb.complete();
      await _pumpUntil(
        tester,
        () => find
            .byKey(const ValueKey('remote-image-progressive-placeholder'))
            .evaluate()
            .isNotEmpty,
      );

      expect(api.requests.where((u) => u == thumbUrl).length, 1);
      expect(
        find.byKey(const ValueKey('remote-image-progressive-placeholder')),
        findsOneWidget,
      );

      finishMain.complete();
      await _pumpUntil(
        tester,
        () => find
            .byKey(const ValueKey('remote-image-progressive-placeholder'))
            .evaluate()
            .isEmpty,
      );

      // When t_ is neither cached nor in-flight, progressive viewer never fetches t_ over network.
      api.requests.clear();
      api.cacheLookups.clear();
      const uncachedMain =
          'https://i.146514.xyz/202612/p_777788889999aaaabbbbccccddddeeee.webp';
      const uncachedThumb =
          'https://i.146514.xyz/202612/t_777788889999aaaabbbbccccddddeeee.webp';
      final finishUncached = Completer<void>();
      addTearDown(() {
        if (!finishUncached.isCompleted) finishUncached.complete();
      });
      api.streamHandler = (url) async* {
        yield const CoreImageTransferEvent.progress(
          transferred: 10,
          total: 100,
        );
        await finishUncached.future;
        yield CoreImageTransferEvent.downloaded(bytes: _png);
      };

      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(
            locale: Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: RemoteImage(url: uncachedMain, progressiveThumbnail: true),
            ),
          ),
        ),
      );
      await _pumpUntil(tester, () => api.cacheLookups.contains(uncachedThumb));
      await tester.pump();

      expect(api.requests, [uncachedMain]);
      expect(api.cacheLookups, [uncachedThumb]);
      expect(
        find.byKey(const ValueKey('remote-image-progressive-placeholder')),
        findsNothing,
      );
      expect(find.byType(ProgressRing), findsOneWidget);

      finishUncached.complete();
      await _pumpUntil(
        tester,
        () => find.byType(ProgressRing).evaluate().isEmpty,
      );
    },
  );

  testWidgets(
    'RemoteImage(progressiveThumbnail: true) preserves cached t_ on p_ failure and recovers on retry',
    (tester) async {
      const mainUrl =
          'https://i.146514.xyz/202612/p_88889999aaaabbbbccccddddeeeeffff.webp';
      const thumbUrl =
          'https://i.146514.xyz/202612/t_88889999aaaabbbbccccddddeeeeffff.webp';
      api.cachedImages[thumbUrl] = _png;
      var attempt = 0;
      api.streamHandler = (url) async* {
        attempt++;
        if (attempt == 1) {
          // Simulate immediate failure (e.g. negative cache hit without Progress event).
          yield const CoreImageTransferEvent.failed(
            error: CoreError.connection(message: 'offline'),
          );
          return;
        }
        yield const CoreImageTransferEvent.progress(
          transferred: 50,
          total: 100,
        );
        yield CoreImageTransferEvent.downloaded(bytes: _png);
      };

      var loaded = false;
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            locale: const Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: Center(
                child: RemoteImage(
                  url: mainUrl,
                  progressiveThumbnail: true,
                  onLoaded: () => loaded = true,
                ),
              ),
            ),
          ),
        ),
      );
      await _pumpUntil(
        tester,
        () => find
            .byKey(const ValueKey('remote-image-progressive-error'))
            .evaluate()
            .isNotEmpty,
      );

      expect(loaded, isFalse);
      expect(
        find.byKey(const ValueKey('remote-image-progressive-placeholder')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('remote-image-progressive-error')),
        findsOneWidget,
      );
      expect(find.text(_zh.chatImageLoadFailed), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('remote-image-retry')));
      await _pumpUntil(tester, () => loaded);
      await tester.pump();

      expect(loaded, isTrue);
      expect(api.calls.last.bypassNegativeCache, isTrue);
      expect(
        find.byKey(const ValueKey('remote-image-progressive-placeholder')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('remote-image-progressive-error')),
        findsNothing,
      );
    },
  );

  testWidgets(
    'downloading p_ evicts same-session preview ImageCache entries so remount hits cached p_ without refreshing mounted preview',
    (tester) async {
      const mainUrl =
          'https://i.146514.xyz/202612/p_aaaa1111bbbb2222cccc3333dddd4444.webp';
      const thumbUrl =
          'https://i.146514.xyz/202612/t_aaaa1111bbbb2222cccc3333dddd4444.webp';

      // Initial bubble mount misses cached p_ and fetches t_.
      await _mount(
        tester,
        const RemoteImage(url: mainUrl, cacheWidth: 512, preferThumbnail: true),
      );
      await tester.pumpAndSettle();
      expect(api.requests, [thumbUrl]);

      // Downloading p_ (e.g. via MediaViewer) writes p_ to disk cache and evicts preview entry.
      api.requests.clear();
      api.cacheLookups.clear();
      api.streamHandler = (url) async* {
        if (url == mainUrl) {
          api.cachedImages[mainUrl] = _png;
          yield CoreImageTransferEvent.downloaded(bytes: _png);
        }
      };
      await _mount(
        tester,
        const RemoteImage(url: mainUrl, progressiveThumbnail: true),
      );
      await tester.pumpAndSettle();
      expect(api.requests, [mainUrl]);

      // Remounting preview with identical cacheWidth in the same session now reads cached p_ without network fetch.
      api.requests.clear();
      api.cacheLookups.clear();
      api.streamHandler = null;
      await _mount(
        tester,
        const RemoteImage(url: mainUrl, cacheWidth: 512, preferThumbnail: true),
      );
      await tester.pumpAndSettle();
      expect(api.cacheLookups, [mainUrl]);
      expect(api.requests, isEmpty);
    },
  );

  testWidgets(
    'RemoteImage(progressiveThumbnail: true) renders error card without overflow on extreme tall and wide aspect ratios',
    (tester) async {
      for (final (label, bytes, id) in [
        ('tall', _tallPng, 'bbbb1111cccc2222dddd3333eeee4444'),
        ('wide', _widePng, 'cccc1111dddd2222eeee3333ffff4444'),
      ]) {
        final mainUrl = 'https://i.146514.xyz/202612/p_$id.webp';
        final thumbUrl = 'https://i.146514.xyz/202612/t_$id.webp';
        api.cachedImages[thumbUrl] = bytes;
        api.streamHandler = (_) async* {
          yield const CoreImageTransferEvent.failed(
            error: CoreError.connection(message: 'offline'),
          );
        };

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              locale: const Locale('zh'),
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: Scaffold(
                body: Center(
                  child: RemoteImage(
                    key: ValueKey('extreme-$label'),
                    url: mainUrl,
                    progressiveThumbnail: true,
                  ),
                ),
              ),
            ),
          ),
        );
        await _pumpUntil(
          tester,
          () => find
              .byKey(const ValueKey('remote-image-progressive-error'))
              .evaluate()
              .isNotEmpty,
        );
        await tester.pump();

        expect(tester.takeException(), isNull, reason: label);
        expect(
          find.byKey(const ValueKey('remote-image-progressive-placeholder')),
          findsOneWidget,
          reason: label,
        );
        expect(
          find.byKey(const ValueKey('remote-image-retry')),
          findsOneWidget,
          reason: label,
        );
      }
    },
  );
}

class _TsImageCore extends Fake implements CoreSession {
  final fetches = <(int, String)>[];
  bool locked = false;

  @override
  Future<Uint8List> fetchChannelImage({
    required int channelId,
    required String remotePath,
  }) async {
    fetches.add((channelId, remotePath));
    if (locked) {
      throw const CoreError.channelPasswordRequired(message: 'locked');
    }
    return _png;
  }

  @override
  Stream<CoreImageTransferEvent> fetchChannelImageStream({
    required int channelId,
    required String remotePath,
  }) async* {
    fetches.add((channelId, remotePath));
    if (locked) {
      throw const CoreError.channelPasswordRequired(message: 'locked');
    }
    yield const CoreImageTransferEvent.progress(transferred: 1, total: 2);
    yield CoreImageTransferEvent.downloaded(bytes: _png);
  }
}

class _ConnectedSession extends SessionController {
  @override
  SessionView build() => const SessionView(
    state: CoreSessionState.connected(clientId: 1, channelId: 5),
    activeServerId: 'srv-1',
    connectionEpoch: 1,
  );
}

void _noopOpen(int _) {}
