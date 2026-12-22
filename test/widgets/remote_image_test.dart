import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:material_ui/material_ui.dart' hide IconButton, TextButton;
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
    show IconButton, PrismRootScope, TextButton;
import 'package:flspeak/widgets/progress_ring.dart';
import 'package:flspeak/widgets/remote_image.dart';

import '../support/fake_rust_lib_api.dart';

final _zh = lookupAppLocalizations(const Locale('zh'));
final _en = lookupAppLocalizations(const Locale('en'));

final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGNIcznzHwAFAAJ2x7r4FgAAAABJRU5ErkJggg==',
);

class _Api extends FakeRustLibApi {
  final requests = <String>[];
  final calls =
      <({String url, bool allowUntrusted, bool bypassNegativeCache})>[];
  final gatedUrls = <String>{};
  bool fail = false;
  Stream<CoreImageTransferEvent> Function(String url)? streamHandler;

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

void main() {
  final api = _Api();
  setUpAll(() => overrideRustLibApi(api));
  setUp(() {
    api.requests.clear();
    api.calls.clear();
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

      // Tap opens dialog showing full URL with cancel / copy link / load actions.
      await tester.tap(placeholder);
      await tester.pumpAndSettle();
      expect(find.text(_zh.chatExternalImageConfirmTitle), findsOneWidget);
      expect(find.text(url), findsOneWidget);
      final cancelButton = find.byKey(const ValueKey('external-image-cancel'));
      final copyButton = find.byKey(const ValueKey('external-image-copy'));
      final loadButton = find.byKey(const ValueKey('external-image-load'));
      expect(cancelButton, findsOneWidget);
      expect(copyButton, findsOneWidget);
      expect(loadButton, findsOneWidget);
      final cancelRect = tester.getRect(cancelButton);
      final copyRect = tester.getRect(copyButton);
      final loadRect = tester.getRect(loadButton);
      expect(cancelRect.left, lessThan(copyRect.left));
      expect(copyRect.left, lessThan(loadRect.left));
      expect(cancelRect.center.dy, closeTo(copyRect.center.dy, 0.5));
      expect(copyRect.center.dy, closeTo(loadRect.center.dy, 0.5));
      expect(cancelRect.height, closeTo(copyRect.height, 0.5));
      expect(copyRect.height, closeTo(loadRect.height, 0.5));
      expect(cancelRect.width, closeTo(copyRect.width, 0.5));
      expect(copyRect.width, closeTo(loadRect.width, 0.5));
      expect(
        tester
            .widget<TextButton>(loadButton)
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

      // Copy link copies full URL without dismissing dialog or loading image.
      await tester.tap(copyButton);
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
    'external image confirm dialog stacks buttons vertically on compact screens',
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

      final loadRect = tester.getRect(
        find.byKey(const ValueKey('external-image-load')),
      );
      final copyRect = tester.getRect(
        find.byKey(const ValueKey('external-image-copy')),
      );
      final cancelRect = tester.getRect(
        find.byKey(const ValueKey('external-image-cancel')),
      );
      expect(loadRect.top, lessThan(copyRect.top));
      expect(copyRect.top, lessThan(cancelRect.top));
      expect(loadRect.width, closeTo(copyRect.width, 0.5));
      expect(copyRect.width, closeTo(cancelRect.width, 0.5));
      expect(loadRect.height, closeTo(copyRect.height, 0.5));
      expect(copyRect.height, closeTo(cancelRect.height, 0.5));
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
