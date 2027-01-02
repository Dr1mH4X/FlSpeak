import 'dart:async';

import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:material_ui/material_ui.dart'
    hide
        ButtonStyle,
        FilledButton,
        IconButton,
        OutlinedButton,
        Slider,
        Switch,
        TextButton;
import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/gestures.dart'
    show PointerDeviceKind, kSecondaryMouseButton;
import 'package:flutter/services.dart' show LogicalKeyboardKey, MethodChannel;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import 'package:flspeak/core/models.dart';
import 'package:flspeak/core/notices.dart';
import 'package:flspeak/core/platform/android_app_lifecycle.dart';
import 'package:flspeak/core/platform/desktop_window.dart';
import 'package:flspeak/core/power_mode.dart';
import 'package:flspeak/core/providers.dart';
import 'package:flspeak/core/stream_publisher.dart';
import 'package:flspeak/core/stream_viewer.dart';
import 'package:flspeak/features/workspace/widgets/stream_viewer_pane.dart';
import 'package:flspeak/l10n/app_localizations.dart';
import 'package:flspeak/localization.dart';
import 'package:flspeak/theme/app_theme.dart';
import 'package:flspeak/widgets/prism.dart';

import '../../../support/fake_android_app_lifecycle.dart';

class _ViewerCore extends Fake implements CoreSession {
  final kickedViewers = <int>[];
  Completer<void>? kickGate;

  @override
  Future<AccessView> access() async => const AccessView();

  @override
  Future<void> joinStream({
    required String streamId,
    required int sourceClid,
  }) async {}

  @override
  Future<void> leaveStream({required String streamId}) async {}

  @override
  Future<void> sendStreamAnswer({
    required String streamId,
    required int targetClid,
    required String sdp,
  }) async {}

  @override
  Future<void> startScreenShare({
    required String name,
    required bool audio,
    required int bitrate,
    required int viewerLimit,
  }) async {}

  @override
  Future<void> stopScreenShare() async {}

  @override
  Future<void> respondStreamJoinRequest({
    required int viewerClid,
    required bool accept,
    required String offerSdp,
  }) async {}

  @override
  Future<void> kickStreamViewer({required int viewerClid}) async {
    kickedViewers.add(viewerClid);
    if (kickGate != null) {
      await kickGate!.future;
    }
  }
}

class _FakeRenderer extends RTCVideoRenderer {
  bool disposed = false;
  MediaStream? _attached;

  @override
  int? get textureId => disposed ? null : 21;

  @override
  bool get renderVideo => !disposed && _attached != null;

  @override
  MediaStream? get srcObject => _attached;

  @override
  set srcObject(MediaStream? stream) {
    _attached = stream;
    value = stream == null
        ? RTCVideoValue.empty
        : value.copyWith(width: 1280, height: 720, renderVideo: true);
  }

  @override
  Future<void> initialize() async {}

  @override
  Future<void> dispose() async {
    if (disposed) return;
    disposed = true;
    _attached = null;
    await super.dispose();
  }
}

class _FakeTrack extends Fake implements MediaStreamTrack {
  _FakeTrack({required this.trackId, required this.trackKind});

  final String trackId;
  final String trackKind;

  @override
  bool enabled = true;

  @override
  StreamTrackCallback? onEnded;

  @override
  String? get id => trackId;

  @override
  String? get kind => trackKind;

  @override
  Future<void> applyConstraints([Map<String, dynamic>? constraints]) async {}

  @override
  Future<void> stop() async {}
}

class _FakeMediaStream extends Fake implements MediaStream {
  _FakeMediaStream({required bool withAudio})
    : videoTrack = _FakeTrack(trackId: 'vid-1', trackKind: 'video'),
      audioTrack = withAudio
          ? _FakeTrack(trackId: 'aud-1', trackKind: 'audio')
          : null;

  final _FakeTrack videoTrack;
  final _FakeTrack? audioTrack;

  @override
  String get id => 'viewer-pane-stream';

  @override
  List<MediaStreamTrack> getVideoTracks() => [videoTrack];

  @override
  List<MediaStreamTrack> getAudioTracks() =>
      audioTrack == null ? const [] : [audioTrack!];

  @override
  List<MediaStreamTrack> getTracks() => [videoTrack, ?audioTrack];

  @override
  Future<void> dispose() async {}
}

class _FakeSender extends Fake implements RTCRtpSender {
  _FakeSender(this.track);

  @override
  final MediaStreamTrack? track;

  @override
  RTCRtpParameters get parameters => RTCRtpParameters(encodings: []);

  @override
  Future<bool> setParameters(RTCRtpParameters parameters) async => true;
}

class _FakeTransceiver extends Fake implements RTCRtpTransceiver {
  @override
  String get mid => '0';

  @override
  RTCRtpSender get sender => _FakeSender(null);

  @override
  Future<void> setCodecPreferences(List<RTCRtpCodecCapability> codecs) async {}
}

class _FakePeer extends Fake implements RTCPeerConnection {
  @override
  void Function(RTCIceCandidate candidate)? onIceCandidate;

  @override
  void Function(RTCTrackEvent event)? onTrack;

  @override
  void Function(MediaStream stream)? onAddStream;

  @override
  void Function(RTCPeerConnectionState state)? onConnectionState;

  @override
  void Function(RTCIceConnectionState state)? onIceConnectionState;

  @override
  Future<RTCRtpSender> addTrack(
    MediaStreamTrack track, [
    MediaStream? stream,
  ]) async => _FakeSender(track);

  @override
  Future<RTCRtpTransceiver> addTransceiver({
    MediaStreamTrack? track,
    RTCRtpMediaType? kind,
    RTCRtpTransceiverInit? init,
  }) async => _FakeTransceiver();

  @override
  Future<void> setRemoteDescription(RTCSessionDescription description) async {}

  @override
  Future<RTCSessionDescription> createOffer([
    Map<String, dynamic>? constraints,
  ]) async => RTCSessionDescription(
    'v=0\r\nm=video 9 UDP/TLS/RTP/SAVPF 96\r\na=mid:0\r\na=rtpmap:96 VP8/90000\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\na=mid:1\r\na=rtpmap:111 opus/48000/2\r\n',
    'offer',
  );

  @override
  Future<RTCSessionDescription> createAnswer([
    Map<String, dynamic>? constraints,
  ]) async => RTCSessionDescription(
    'v=0\r\nm=video 9 UDP/TLS/RTP/SAVPF 96\r\na=mid:0\r\na=rtpmap:96 VP8/90000\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\na=mid:1\r\na=rtpmap:111 opus/48000/2\r\n',
    'answer',
  );

  @override
  Future<List<StatsReport>> getStats([MediaStreamTrack? track]) async => [
    StatsReport('codec-vp8', 'codec', 1000.0, {'mimeType': 'video/VP8'}),
    StatsReport('inbound-video', 'inbound-rtp', 1000.0, {
      'kind': 'video',
      'frameWidth': 1920,
      'frameHeight': 1080,
      'framesPerSecond': 60,
      'codecId': 'codec-vp8',
      'bytesReceived': 250000,
      'packetsReceived': 100,
      'packetsLost': 0,
    }),
  ];

  @override
  Future<void> setLocalDescription(RTCSessionDescription description) async {}

  @override
  Future<void> close() async {}

  @override
  Future<void> dispose() async {}
}

class _FakeBindings extends WebRtcBindings {
  _FakeBindings({this.capabilities = ScreenAudioCapabilities.unsupported});

  final ScreenAudioCapabilities capabilities;
  final peers = <_FakePeer>[];
  final volumeCalls = <double>[];
  _FakeMediaStream? lastCapturedStream;

  @override
  Future<ScreenAudioCapabilities> getScreenAudioCapabilities() async =>
      capabilities;

  @override
  Future<MediaStream> getDisplayMedia(
    Map<String, dynamic> mediaConstraints,
  ) async {
    final withAudio =
        mediaConstraints['audio'] == true || mediaConstraints['audio'] is Map;
    final stream = _FakeMediaStream(withAudio: withAudio);
    lastCapturedStream = stream;
    return stream;
  }

  @override
  Future<RTCPeerConnection> createPeer(
    Map<String, dynamic> configuration, [
    Map<String, dynamic> constraints = const {},
  ]) async {
    final peer = _FakePeer();
    peers.add(peer);
    return peer;
  }

  @override
  RTCVideoRenderer createVideoRenderer() => _FakeRenderer();

  @override
  Future<MediaStream> createMediaStream(String label) async =>
      _FakeMediaStream(withAudio: false);

  @override
  Future<RTCRtpCapabilities?> getVideoReceiverCapabilities() async => null;

  @override
  Future<void> setTrackVolume(double volume, MediaStreamTrack track) async {
    volumeCalls.add(volume);
  }
}

class _ViewerSession extends SessionController {
  @override
  SessionView build() => const SessionView(
    state: CoreSessionState.connected(
      clientId: 1,
      channelId: 5,
      screenShareSupported: true,
    ),
    activeServerId: 'test',
    connectionEpoch: 1,
    clients: [
      ClientView(id: 1, nickname: 'Me', uid: 'uid-me', channelId: 5),
      ClientView(id: 2, nickname: 'Alice', uid: 'uid-alice', channelId: 5),
    ],
  );

  void publishStreams(List<StreamView> streams, {String? watching}) {
    state = state.copyWith(streams: streams, watchingStreamId: watching);
  }
}

class _StreamViewerHost extends ConsumerWidget {
  const _StreamViewerHost();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final view = ref.watch(sessionViewProvider);
    return Scaffold(
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [StreamViewerSection(view: view)],
      ),
    );
  }
}

Future<ProviderContainer> _mountViewerPane(
  WidgetTester tester, {
  required _FakeBindings bindings,
  _ViewerCore? core,
  AndroidAppLifecycleGateway? lifecycle,
  Brightness brightness = Brightness.light,
  Locale locale = const Locale('zh'),
  Size size = const Size(900, 700),
  bool disableAnimations = false,
  Size windowControls = Size.zero,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final container = ProviderContainer(
    overrides: [
      coreSessionProvider.overrideWithValue(core ?? _ViewerCore()),
      webRtcBindingsProvider.overrideWithValue(bindings),
      sessionViewProvider.overrideWith(_ViewerSession.new),
      if (lifecycle != null)
        androidAppLifecycleProvider.overrideWithValue(lifecycle),
    ],
  );
  addTearDown(container.dispose);

  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildAppTheme(brightness),
        locale: locale,
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(disableAnimations: disableAnimations),
          child: PrismRootScope(
            brightness: brightness,
            child: ViewScope(
              size: size,
              isMobile: size.width < Breakpoints.compact,
              windowControls: windowControls,
              child: child!,
            ),
          ),
        ),
        home: const _StreamViewerHost(),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

const _sampleOfferSdp =
    'v=0\r\nm=video 9 UDP/TLS/RTP/SAVPF 96\r\na=mid:0\r\na=rtpmap:96 VP8/90000\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\na=mid:1\r\na=sendonly\r\na=rtpmap:111 opus/48000/2\r\n';

void main() {
  final zh = lookupAppLocalizations(const Locale('zh'));
  final en = lookupAppLocalizations(const Locale('en'));
  testWidgets(
    'viewer shows volume slider and mute button when stream hasAudio is true and restores previous volume on unmute',
    (tester) async {
      final bindings = _FakeBindings();
      final container = await _mountViewerPane(
        tester,
        bindings: bindings,
        brightness: Brightness.dark,
      );

      const stream = StreamView(
        id: 'stream-audio',
        clientId: 2,
        name: 'Alice Screen',
        hasAudio: true,
      );
      (container.read(sessionViewProvider.notifier) as _ViewerSession)
          .publishStreams([stream]);
      await tester.pump();

      await tester.tap(find.byKey(const ValueKey('stream-watch-stream-audio')));
      await tester.pump();
      await container
          .read(streamViewerProvider.notifier)
          .handleOffer(
            streamId: 'stream-audio',
            sourceClientId: 2,
            sdp: _sampleOfferSdp,
          );
      bindings.peers.single.onAddStream?.call(
        _FakeMediaStream(withAudio: true),
      );
      await tester.pump();

      final muteFinder = find.byKey(const ValueKey('stream-mute-toggle'));
      final sliderFinder = find.byKey(const ValueKey('stream-volume-slider'));
      expect(muteFinder, findsOneWidget);
      expect(sliderFinder, findsOneWidget);
      expect(find.bySemanticsLabel(zh.streamVolume), findsOneWidget);
      expect(find.byType(Tooltip), findsNothing);
      expect(tester.takeException(), isNull);

      // Tap center of volume slider -> volume changes to ~0.5.
      final sliderRect = tester.getRect(sliderFinder);
      await tester.tapAt(sliderRect.center);
      await tester.pump();

      final midVolume = container.read(streamViewerProvider).volume;
      expect(midVolume, closeTo(0.5, 0.08));
      expect(container.read(streamViewerProvider).isMuted, isFalse);
      expect(bindings.volumeCalls.last, closeTo(midVolume, 0.001));

      // Mute via button -> volume drops to 0.0.
      await tester.tap(muteFinder);
      await tester.pump();
      expect(container.read(streamViewerProvider).volume, 0.0);
      expect(container.read(streamViewerProvider).isMuted, isTrue);

      // Unmute via button -> restores previous non-zero volume.
      await tester.tap(muteFinder);
      await tester.pump();
      expect(
        container.read(streamViewerProvider).volume,
        closeTo(midVolume, 0.001),
      );
      expect(container.read(streamViewerProvider).isMuted, isFalse);

      // Enter fullscreen -> fullscreen overlay also exposes mute toggle and slider.
      await tester.tap(find.byKey(const ValueKey('stream-fullscreen-toggle')));
      await tester.pump();
      await tester.pump();

      final fsMuteFinder = find.byKey(
        const ValueKey('stream-fullscreen-mute-toggle'),
      );
      final fsSliderFinder = find.byKey(
        const ValueKey('stream-fullscreen-volume-slider'),
      );
      expect(fsMuteFinder, findsOneWidget);
      expect(fsSliderFinder, findsOneWidget);

      await tester.tap(fsMuteFinder);
      await tester.pump();
      expect(container.read(streamViewerProvider).isMuted, isTrue);

      final fsRect = tester.getRect(fsSliderFinder);
      await tester.tapAt(
        Offset(fsRect.left + fsRect.width * 0.8, fsRect.center.dy),
      );
      await tester.pump();
      expect(container.read(streamViewerProvider).isMuted, isFalse);
      expect(container.read(streamViewerProvider).volume, greaterThan(0.65));

      await tester.tap(
        find.byKey(const ValueKey('stream-fullscreen-exit-button')),
      );
      await tester.pump();
      await tester.pump();
    },
  );

  testWidgets(
    'viewer hides volume slider and mute controls in inline and fullscreen bars when stream hasAudio is false',
    (tester) async {
      final bindings = _FakeBindings();
      final container = await _mountViewerPane(tester, bindings: bindings);

      const stream = StreamView(
        id: 'stream-video-only',
        clientId: 2,
        name: 'Alice Video Only',
        hasAudio: false,
      );
      (container.read(sessionViewProvider.notifier) as _ViewerSession)
          .publishStreams([stream]);
      await tester.pump();

      await tester.tap(
        find.byKey(const ValueKey('stream-watch-stream-video-only')),
      );
      await tester.pump();
      await container
          .read(streamViewerProvider.notifier)
          .handleOffer(
            streamId: 'stream-video-only',
            sourceClientId: 2,
            sdp: _sampleOfferSdp,
          );
      bindings.peers.single.onAddStream?.call(
        _FakeMediaStream(withAudio: false),
      );
      await tester.pump();

      expect(find.byKey(const ValueKey('stream-mute-toggle')), findsNothing);
      expect(find.byKey(const ValueKey('stream-volume-slider')), findsNothing);
      expect(
        find.byKey(const ValueKey('stream-fullscreen-toggle')),
        findsOneWidget,
      );

      // Enter fullscreen -> audio controls stay hidden there too.
      await tester.tap(find.byKey(const ValueKey('stream-fullscreen-toggle')));
      await tester.pump();
      await tester.pump();

      expect(
        find.byKey(const ValueKey('stream-fullscreen-mute-toggle')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('stream-fullscreen-volume-slider')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('stream-fullscreen-exit-button')),
        findsOneWidget,
      );

      await tester.tap(
        find.byKey(const ValueKey('stream-fullscreen-exit-button')),
      );
      await tester.pump();
      await tester.pump();
    },
  );

  testWidgets(
    'fallback watching stream without StreamInfo metadata hides audio controls',
    (tester) async {
      final bindings = _FakeBindings();
      final container = await _mountViewerPane(tester, bindings: bindings);

      await container
          .read(streamViewerProvider.notifier)
          .prepareWatch(streamId: 'orphan-stream', sourceClientId: 2);
      await tester.pump();

      expect(find.byKey(const ValueKey('stream-viewer-stage')), findsOneWidget);
      expect(find.byKey(const ValueKey('stream-mute-toggle')), findsNothing);
      expect(find.byKey(const ValueKey('stream-volume-slider')), findsNothing);
    },
  );

  testWidgets(
    'compact narrow viewport renders inline and fullscreen volume controls without overflow',
    (tester) async {
      final bindings = _FakeBindings();
      final container = await _mountViewerPane(
        tester,
        bindings: bindings,
        size: const Size(360, 740),
      );

      const stream = StreamView(
        id: 'stream-narrow',
        clientId: 2,
        name: 'Alice Narrow Screen',
        hasAudio: true,
      );
      (container.read(sessionViewProvider.notifier) as _ViewerSession)
          .publishStreams([stream]);
      await tester.pump();

      await tester.tap(
        find.byKey(const ValueKey('stream-watch-stream-narrow')),
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey('stream-volume-slider')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);

      await tester.tap(find.byKey(const ValueKey('stream-fullscreen-toggle')));
      await tester.pump();
      await tester.pump();
      expect(
        find.byKey(const ValueKey('stream-fullscreen-volume-slider')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);

      await tester.tap(
        find.byKey(const ValueKey('stream-fullscreen-exit-button')),
      );
      await tester.pump();
      await tester.pump();
    },
  );

  testWidgets(
    'publisher banner omits speaker mute toggle when sharing audio and emits notice if audio ends',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      final bindings = _FakeBindings(
        capabilities: const ScreenAudioCapabilities(
          screenAudioSupported: true,
          screenAudioExcludesSelf: true,
          windowAudioSupported: true,
          windowAudioExcludesSelf: true,
          backend: 'wasapi_process_loopback',
        ),
      );
      final container = await _mountViewerPane(tester, bindings: bindings);

      final started = await container
          .read(sessionViewProvider.notifier)
          .startScreenShare(
            sourceId: 'screen:1',
            sourceName: 'Display 1',
            sourceType: SourceType.Screen,
            audio: true,
          );
      expect(started, isTrue);
      container
          .read(streamPublisherProvider.notifier)
          .handlePublished(streamId: 'pub-audio');
      await tester.pump();

      expect(
        find.byKey(const ValueKey('stream-publisher-banner')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('stream-publisher-audio-mute-toggle')),
        findsNothing,
      );
      expect(find.byIcon(Icons.volume_up_rounded), findsNothing);
      expect(find.byIcon(Icons.volume_off_rounded), findsNothing);
      expect(bindings.lastCapturedStream?.audioTrack?.enabled, isTrue);

      // When shared audio track ends unexpectedly, mark audio ended and emit notice.
      bindings.lastCapturedStream?.audioTrack?.onEnded?.call();
      await tester.pump();

      expect(container.read(streamPublisherProvider).isAudioEnded, isTrue);
      expect(
        container.read(noticeCenterProvider).first.code,
        NoticeCode.screenShareAudioEnded,
      );
    },
  );

  testWidgets(
    'publisher viewer badge opens popover, kicks viewer, and auto-closes at zero',
    (tester) async {
      final core = _ViewerCore();
      final bindings = _FakeBindings();
      final container = await _mountViewerPane(
        tester,
        bindings: bindings,
        core: core,
        locale: const Locale('en'),
      );

      final started = await container
          .read(sessionViewProvider.notifier)
          .startScreenShare(
            sourceId: 'screen:1',
            sourceName: 'Display 1',
            audio: false,
          );
      expect(started, isTrue);
      final publisher = container.read(streamPublisherProvider.notifier);
      publisher.handlePublished(streamId: 'pub-viewers');
      await publisher.handleViewerJoinRequested(
        streamId: 'pub-viewers',
        viewerClid: 2,
      );
      await tester.pumpAndSettle();

      final buttonGroup = find.byType(TonalButtonGroup);
      final viewerChip = find.byKey(
        const ValueKey('stream-publisher-viewer-count'),
      );
      final previewToggle = find.byKey(
        const ValueKey('stream-publisher-preview-toggle'),
      );
      expect(
        find.descendant(of: buttonGroup, matching: viewerChip),
        findsOneWidget,
      );
      expect(
        find.descendant(of: buttonGroup, matching: previewToggle),
        findsOneWidget,
      );
      expect(
        tester.getSize(viewerChip).height,
        tester.getSize(buttonGroup).height,
      );
      expect(
        find.descendant(of: viewerChip, matching: find.text('1')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: viewerChip,
          matching: find.text(en.streamViewerCount(1)),
        ),
        findsNothing,
      );

      // Open viewer list popover by tapping viewer count chip.
      await tester.tap(viewerChip);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('stream-publisher-viewer-list')),
        findsOneWidget,
      );
      expect(find.text('Alice'), findsOneWidget);

      // Kick Alice -> invokes FFI kickStreamViewer and auto-closes popover at 0 viewers.
      await tester.tap(find.byKey(const ValueKey('stream-viewer-kick-2')));
      await tester.pumpAndSettle();

      expect(core.kickedViewers, [2]);
      expect(container.read(streamPublisherProvider).viewerCount, 0);
      expect(
        find.byKey(const ValueKey('stream-publisher-viewer-list')),
        findsNothing,
      );
    },
  );

  testWidgets(
    'viewer quality stats HUD toggles via right-click and updates without rebuilding video canvas',
    (tester) async {
      final bindings = _FakeBindings();
      final container = await _mountViewerPane(
        tester,
        bindings: bindings,
        locale: const Locale('en'),
      );

      final session =
          container.read(sessionViewProvider.notifier) as _ViewerSession;
      session.publishStreams(const [
        StreamView(id: 's-1', clientId: 2, name: 'Display 1', hasAudio: false),
      ], watching: 's-1');
      await container
          .read(streamViewerProvider.notifier)
          .handleOffer(
            streamId: 's-1',
            sourceClientId: 2,
            sdp: 'v=0\r\nm=video 9 UDP/TLS/RTP/SAVPF 96\r\na=mid:0\r\na=rtpmap:96 VP8/90000\r\n',
          );
      bindings.peers.last.onAddStream?.call(_FakeMediaStream(withAudio: false));
      await tester.pump();
      await tester.pump();

      expect(
        find.byKey(const ValueKey('stream-quality-overlay')),
        findsNothing,
      );

      // Right-click video stage and toggle Stream stats on.
      final stageCenter = tester.getCenter(
        find.byKey(const ValueKey('stream-viewer-stage')),
      );
      await tester.tapAt(
        stageCenter + const Offset(0, 40),
        buttons: kSecondaryMouseButton,
      );
      await tester.pump(const Duration(milliseconds: 250));
      await tester.tap(find.text(en.streamQualityStats));
      await tester.pump();
      await tester.pump();

      expect(
        find.byKey(const ValueKey('stream-quality-overlay')),
        findsOneWidget,
      );
      expect(find.text('1920×1080'), findsOneWidget);
      expect(find.text('VP8'), findsOneWidget);

      // Emit 10 stats ticks -> HUD updates while the video surface element,
      // widget instance, and render object stay identical.
      final videoView = find.byType(RTCVideoView);
      final videoElement = tester.element(videoView);
      final videoWidget = videoElement.widget;
      final videoRenderObject = videoElement.renderObject;
      for (var i = 1; i <= 10; i++) {
        container
            .read(streamQualityStatsProvider.notifier)
            .update(
              StreamQualityStats(
                width: 1920,
                height: 1080,
                fps: 50.0 + i,
                bitrateKbps: 1500.0 + i * 100,
                packetLossPercent: 0.1 * i,
                codec: 'VP8',
              ),
            );
        await tester.pump();
        final currentElement = tester.element(videoView);
        expect(currentElement, same(videoElement));
        expect(currentElement.widget, same(videoWidget));
        expect(currentElement.renderObject, same(videoRenderObject));
      }
      expect(find.text('60 fps'), findsOneWidget);
      expect(find.text('2.5 Mbps'), findsOneWidget);
    },
  );

  testWidgets(
    'stream banners omit redundant sharing subtitle, align title with leading icon, and expose member watch semantics',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        final zh = lookupAppLocalizations(const Locale('zh'));
        final bindings = _FakeBindings();
        final container = await _mountViewerPane(
          tester,
          bindings: bindings,
          locale: const Locale('zh'),
        );

        final session =
            container.read(sessionViewProvider.notifier) as _ViewerSession;
        session.publishStreams(const [
          StreamView(
            id: 'stream-alice',
            clientId: 2,
            name: 'Alice Desktop',
            hasAudio: false,
          ),
        ]);
        await tester.pump();

        final remoteBanner = find.byKey(
          const ValueKey('stream-banner-stream-alice'),
        );
        expect(remoteBanner, findsOneWidget);
        expect(find.text(zh.streamSharing), findsNothing);
        expect(find.text(zh.streamWatching), findsNothing);

        final iconFinder = find.descendant(
          of: remoteBanner,
          matching: find.byIcon(Icons.screen_share_rounded),
        );
        final titleFinder = find.descendant(
          of: remoteBanner,
          matching: find.text('Alice'),
        );
        expect(iconFinder, findsOneWidget);
        expect(titleFinder, findsOneWidget);
        expect(
          (tester.getCenter(titleFinder).dy - tester.getCenter(iconFinder).dy)
              .abs(),
          lessThanOrEqualTo(1.0),
        );

        final watchButton = find.byKey(
          const ValueKey('stream-watch-stream-alice'),
        );
        expect(
          find.bySemanticsLabel(zh.streamWatchMember('Alice')),
          findsOneWidget,
        );
        expect(
          tester.getSemantics(watchButton).label,
          zh.streamWatchMember('Alice'),
        );

        // Publisher banner also omits redundant subtitle and aligns source name with leading icon.
        final started = await container
            .read(sessionViewProvider.notifier)
            .startScreenShare(
              sourceId: 'screen:1',
              sourceName: 'Display 1',
              audio: false,
            );
        expect(started, isTrue);
        container
            .read(streamPublisherProvider.notifier)
            .handlePublished(streamId: 'pub-1');
        await tester.pump();

        final publisherBanner = find.byKey(
          const ValueKey('stream-publisher-banner'),
        );
        expect(publisherBanner, findsOneWidget);
        expect(find.text(zh.streamPublishing), findsNothing);
        final pubIcon = find.descendant(
          of: publisherBanner,
          matching: find.byIcon(Icons.screen_share_rounded),
        );
        final pubTitle = find.descendant(
          of: publisherBanner,
          matching: find.text('Display 1'),
        );
        expect(
          (tester.getCenter(pubTitle).dy - tester.getCenter(pubIcon).dy).abs(),
          lessThanOrEqualTo(1.0),
        );
      } finally {
        semantics.dispose();
      }
    },
  );

  Future<void> enterFullscreenStream(
    WidgetTester tester,
    ProviderContainer container,
    _FakeBindings bindings, {
    bool hasAudio = true,
  }) async {
    final stream = StreamView(
      id: 'stream-fs',
      clientId: 2,
      name: 'Alice Fullscreen',
      hasAudio: hasAudio,
    );
    (container.read(sessionViewProvider.notifier) as _ViewerSession)
        .publishStreams([stream]);
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('stream-watch-stream-fs')));
    await tester.pump();
    await container
        .read(streamViewerProvider.notifier)
        .handleOffer(
          streamId: 'stream-fs',
          sourceClientId: 2,
          sdp: _sampleOfferSdp,
        );
    bindings.peers.single.onAddStream?.call(
      _FakeMediaStream(withAudio: hasAudio),
    );
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('stream-fullscreen-toggle')));
    await tester.pump();
    await tester.pump();
  }

  AnimatedOpacity fullscreenControlsOpacity(WidgetTester tester) =>
      tester.widget<AnimatedOpacity>(
        find
            .ancestor(
              of: find.byKey(const ValueKey('stream-fullscreen-controls')),
              matching: find.byType(AnimatedOpacity),
            )
            .first,
      );

  AnimatedSlide fullscreenControlsSlide(WidgetTester tester) =>
      tester.widget<AnimatedSlide>(
        find
            .ancestor(
              of: find.byKey(const ValueKey('stream-fullscreen-controls')),
              matching: find.byType(AnimatedSlide),
            )
            .first,
      );

  MouseRegion fullscreenStageMouseRegion(WidgetTester tester) =>
      tester.widget<MouseRegion>(
        find
            .descendant(
              of: find.byKey(const ValueKey('stream-fullscreen-stage')),
              matching: find.byType(MouseRegion),
            )
            .first,
      );

  testWidgets(
    'fullscreen controls auto-hide after inactivity without rebuilding video canvas and reveal on mouse movement',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        final bindings = _FakeBindings();
        final container = await _mountViewerPane(
          tester,
          bindings: bindings,
          locale: const Locale('en'),
        );
        await enterFullscreenStream(tester, container, bindings);

        final exitFinder = find.byKey(
          const ValueKey('stream-fullscreen-exit-button'),
        );
        final videoView = find.byType(RTCVideoView);
        final videoElement = tester.element(videoView);
        final videoRenderObject = videoElement.renderObject;

        final exitSemanticsFinder = find.semantics.byLabel(
          en.streamExitFullscreen,
        );

        // Visible and interactive immediately upon entering fullscreen (inline
        // banner + fullscreen overlay both expose exit-fullscreen semantics).
        expect(fullscreenControlsOpacity(tester).opacity, 1.0);
        expect(fullscreenControlsSlide(tester).offset, Offset.zero);
        expect(exitFinder.hitTestable(), findsOneWidget);
        expect(fullscreenStageMouseRegion(tester).cursor, MouseCursor.defer);
        expect(exitSemanticsFinder, findsExactly(2));

        // Still visible before the 3-second inactivity delay elapses.
        await tester.pump(const Duration(seconds: 2));
        expect(fullscreenControlsOpacity(tester).opacity, 1.0);
        expect(exitFinder.hitTestable(), findsOneWidget);

        // Auto-hides after 3 seconds and stops blocking hits or semantics.
        await tester.pump(const Duration(seconds: 1));
        await tester.pump(const Duration(milliseconds: 250));
        expect(fullscreenControlsOpacity(tester).opacity, 0.0);
        expect(fullscreenControlsSlide(tester).offset.dy, greaterThan(0.0));
        expect(exitFinder.hitTestable(), findsNothing);
        expect(
          fullscreenStageMouseRegion(tester).cursor,
          SystemMouseCursors.none,
        );
        expect(exitSemanticsFinder, findsOne);
        expect(tester.element(videoView), same(videoElement));
        expect(tester.element(videoView).renderObject, same(videoRenderObject));

        // Mouse movement over the stage wakes controls and cursor.
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        addTearDown(mouse.removePointer);
        await mouse.addPointer(location: const Offset(200, 200));
        await tester.pump();
        await mouse.moveTo(const Offset(240, 200));
        await tester.pump(const Duration(milliseconds: 250));

        expect(fullscreenControlsOpacity(tester).opacity, 1.0);
        expect(exitFinder.hitTestable(), findsOneWidget);
        expect(exitSemanticsFinder, findsExactly(2));
        expect(fullscreenStageMouseRegion(tester).cursor, MouseCursor.defer);
        expect(tester.element(videoView), same(videoElement));

        // Let controls hide again, then verify a zero-delta hover at the exact
        // same position does not spuriously wake them.
        await tester.pump(const Duration(seconds: 3));
        await tester.pump(const Duration(milliseconds: 250));
        expect(fullscreenControlsOpacity(tester).opacity, 0.0);

        await mouse.moveTo(const Offset(240, 200));
        await tester.pump(const Duration(milliseconds: 250));
        expect(fullscreenControlsOpacity(tester).opacity, 0.0);

        // Actual pointer movement reveals them again.
        await mouse.moveTo(const Offset(260, 210));
        await tester.pump(const Duration(milliseconds: 250));
        expect(fullscreenControlsOpacity(tester).opacity, 1.0);
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets(
    'fullscreen controls stay visible while hovered or dragged and toggle on canvas tap',
    (tester) async {
      final bindings = _FakeBindings();
      final container = await _mountViewerPane(
        tester,
        bindings: bindings,
        locale: const Locale('en'),
      );
      await enterFullscreenStream(tester, container, bindings);

      final controlsFinder = find.byKey(
        const ValueKey('stream-fullscreen-controls'),
      );
      final exitFinder = find.byKey(
        const ValueKey('stream-fullscreen-exit-button'),
      );
      final sliderFinder = find.byKey(
        const ValueKey('stream-fullscreen-volume-slider'),
      );

      // Hovering over the control capsule pauses auto-hide indefinitely.
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: const Offset(200, 200));
      await tester.pump();
      await mouse.moveTo(tester.getCenter(controlsFinder));
      await tester.pump();
      await tester.pump(const Duration(seconds: 5));
      expect(fullscreenControlsOpacity(tester).opacity, 1.0);
      expect(exitFinder.hitTestable(), findsOneWidget);

      // Leaving the capsule resumes auto-hide.
      await mouse.moveTo(const Offset(200, 180));
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));
      await tester.pump(const Duration(milliseconds: 250));
      expect(fullscreenControlsOpacity(tester).opacity, 0.0);

      // Tapping the video canvas reveals controls; tapping again hides immediately.
      await tester.tapAt(const Offset(450, 200));
      await tester.pump(const Duration(milliseconds: 250));
      expect(fullscreenControlsOpacity(tester).opacity, 1.0);

      // Tapping non-button space inside the capsule does not fall through to hide.
      final controlsRect = tester.getRect(controlsFinder);
      await tester.tapAt(
        Offset(controlsRect.left + 14, controlsRect.center.dy),
      );
      await tester.pump(const Duration(milliseconds: 250));
      expect(fullscreenControlsOpacity(tester).opacity, 1.0);

      // Dragging the volume slider outside the capsule bounds keeps controls visible
      // until release.
      final touch = await tester.startGesture(tester.getCenter(sliderFinder));
      await tester.pump();
      await touch.moveTo(const Offset(450, 120));
      await tester.pump(const Duration(seconds: 5));
      expect(fullscreenControlsOpacity(tester).opacity, 1.0);

      await touch.up();
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));
      await tester.pump(const Duration(milliseconds: 250));
      expect(fullscreenControlsOpacity(tester).opacity, 0.0);

      // Right-click while hidden still opens the stream stats context menu.
      await tester.tapAt(
        const Offset(450, 200),
        buttons: kSecondaryMouseButton,
      );
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text(en.streamQualityStats), findsOneWidget);
      await tester.tap(find.text(en.streamQualityStats));
      await tester.pump();
      expect(
        find.byKey(const ValueKey('stream-quality-overlay')),
        findsOneWidget,
      );

      // Dismiss the checked context menu, then tap canvas to toggle controls.
      await tester.tapAt(const Offset(100, 100));
      await tester.pumpAndSettle();

      await tester.tapAt(const Offset(450, 200));
      await tester.pump(const Duration(milliseconds: 250));
      expect(fullscreenControlsOpacity(tester).opacity, 1.0);

      await tester.tapAt(const Offset(450, 200));
      await tester.pump(const Duration(milliseconds: 250));
      expect(fullscreenControlsOpacity(tester).opacity, 0.0);
    },
  );

  testWidgets(
    'fullscreen controls cancel auto-hide timer during background sleep and honor reduced motion',
    (tester) async {
      final bindings = _FakeBindings();
      final container = await _mountViewerPane(
        tester,
        bindings: bindings,
        disableAnimations: true,
      );
      await enterFullscreenStream(tester, container, bindings);

      // Entering background sleep cancels the pending auto-hide timer.
      container
          .read(appPowerModeProvider.notifier)
          .updateLifecycleState(AppLifecycleState.hidden);
      await tester.pump();
      await tester.pump(const Duration(seconds: 5));
      expect(fullscreenControlsOpacity(tester).opacity, 1.0);

      // Returning to foreground re-arms auto-hide, and reduced motion snaps
      // without slide offset or animation duration.
      container
          .read(appPowerModeProvider.notifier)
          .updateLifecycleState(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));
      expect(fullscreenControlsOpacity(tester).opacity, 0.0);
      expect(fullscreenControlsOpacity(tester).duration, Duration.zero);
      expect(fullscreenControlsSlide(tester).offset, Offset.zero);
      expect(
        find
            .byKey(const ValueKey('stream-fullscreen-exit-button'))
            .hitTestable(),
        findsNothing,
      );
    },
  );

  testWidgets(
    'Android viewer keeps screen on across inline-fullscreen switch without flicker and toggles immersive system UI',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      final bindings = _FakeBindings();
      final lifecycle = FakeAndroidAppLifecycle();
      final container = await _mountViewerPane(
        tester,
        bindings: bindings,
        lifecycle: lifecycle,
      );

      const stream = StreamView(
        id: 'stream-android-keep-on',
        clientId: 2,
        name: 'Alice Android Screen',
        hasAudio: false,
      );
      (container.read(sessionViewProvider.notifier) as _ViewerSession)
          .publishStreams([stream]);
      await tester.pump();

      // Inline watching mounts _RemoteStreamBanner -> enables keep-screen-on, no immersive mode yet.
      await tester.tap(
        find.byKey(const ValueKey('stream-watch-stream-android-keep-on')),
      );
      await tester.pump();
      await container
          .read(streamViewerProvider.notifier)
          .handleOffer(
            streamId: 'stream-android-keep-on',
            sourceClientId: 2,
            sdp: _sampleOfferSdp,
          );
      bindings.peers.single.onAddStream?.call(
        _FakeMediaStream(withAudio: false),
      );
      await tester.pump();

      expect(lifecycle.keepScreenOnCalls, [true]);
      expect(lifecycle.immersiveSystemUiCalls, isEmpty);

      // Enter fullscreen -> banner stays mounted so keep-screen-on does not flicker,
      // and Android enters immersive mode.
      await tester.tap(find.byKey(const ValueKey('stream-fullscreen-toggle')));
      await tester.pump();
      await tester.pump();
      expect(lifecycle.keepScreenOnCalls, [true]);
      expect(lifecycle.immersiveSystemUiCalls, [true]);

      // Exit fullscreen -> exits immersive mode while keep-screen-on stays enabled.
      await tester.tap(
        find.byKey(const ValueKey('stream-fullscreen-exit-button')),
      );
      await tester.pump();
      await tester.pump();
      expect(lifecycle.keepScreenOnCalls, [true]);
      expect(lifecycle.immersiveSystemUiCalls, [true, false]);

      // Background turns keep-screen-on off; foreground restores it.
      container
          .read(appPowerModeProvider.notifier)
          .updateLifecycleState(AppLifecycleState.hidden);
      await tester.pump();
      expect(lifecycle.keepScreenOnCalls, [true, false]);

      container
          .read(appPowerModeProvider.notifier)
          .updateLifecycleState(AppLifecycleState.resumed);
      await tester.pump();
      expect(lifecycle.keepScreenOnCalls, [true, false, true]);

      // Unmounting the inline viewer widget releases keep-screen-on.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(lifecycle.keepScreenOnCalls, [true, false, true, false]);
    },
  );

  testWidgets(
    'desktop viewer separates window and system fullscreen toggles, preserves video stage across switches, exits on Escape, and clears macOS traffic lights for stats HUD',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      WindowChrome.resetStateForTest();
      final setFullScreenCalls = <bool>[];
      const windowChannel = MethodChannel('flspeak/window');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(windowChannel, (call) async {
            if (call.method == 'setFullScreen') {
              setFullScreenCalls.add(call.arguments == true);
            }
            return null;
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(windowChannel, null);
        WindowChrome.resetStateForTest();
      });

      final bindings = _FakeBindings();
      final container = await _mountViewerPane(
        tester,
        bindings: bindings,
        locale: const Locale('en'),
        windowControls: macOSTrafficLightsArea,
      );

      const stream = StreamView(
        id: 'stream-desktop-modes',
        clientId: 2,
        name: 'Alice Desktop',
        hasAudio: false,
      );
      (container.read(sessionViewProvider.notifier) as _ViewerSession)
          .publishStreams([stream]);
      await tester.pump();

      await tester.tap(
        find.byKey(const ValueKey('stream-watch-stream-desktop-modes')),
      );
      await tester.pump();
      await container
          .read(streamViewerProvider.notifier)
          .handleOffer(
            streamId: 'stream-desktop-modes',
            sourceClientId: 2,
            sdp: _sampleOfferSdp,
          );
      bindings.peers.single.onAddStream?.call(
        _FakeMediaStream(withAudio: false),
      );
      await tester.pump();

      expect(
        find.byKey(const ValueKey('stream-window-fullscreen-toggle')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('stream-fullscreen-toggle')),
        findsOneWidget,
      );

      // Enter window fullscreen -> does not invoke OS fullscreen.
      await tester.tap(
        find.byKey(const ValueKey('stream-window-fullscreen-toggle')),
      );
      await tester.pump();
      await tester.pump();

      expect(container.read(streamViewerProvider).isWindowFullScreen, isTrue);
      expect(setFullScreenCalls, isEmpty);
      expect(
        find.byKey(const ValueKey('stream-fullscreen-stage')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('stream-fullscreen-mode-toggle')),
        findsOneWidget,
      );

      // Stats HUD in macOS wide window fullscreen clears the traffic lights band.
      container.read(streamViewerProvider.notifier).toggleQualityOverlay();
      await tester.pump();
      final hudTop = tester
          .getTopLeft(find.byKey(const ValueKey('stream-quality-overlay')))
          .dy;
      expect(hudTop, greaterThanOrEqualTo(macOSTrafficLightsArea.height));

      final videoView = find.byType(RTCVideoView);
      final videoElement = tester.element(videoView);

      // Switch window -> system fullscreen inside the stage capsule.
      await tester.tap(
        find.byKey(const ValueKey('stream-fullscreen-mode-toggle')),
      );
      await tester.pump();
      await tester.pump();

      expect(container.read(streamViewerProvider).isSystemFullScreen, isTrue);
      expect(setFullScreenCalls, [true]);
      expect(tester.element(videoView), same(videoElement));

      // Switch system -> window fullscreen inside the stage capsule.
      await tester.tap(
        find.byKey(const ValueKey('stream-fullscreen-mode-toggle')),
      );
      await tester.pump();
      await tester.pump();

      expect(container.read(streamViewerProvider).isWindowFullScreen, isTrue);
      expect(setFullScreenCalls, [true, false]);
      expect(tester.element(videoView), same(videoElement));

      // Escape exits window fullscreen back to inline banner.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      await tester.pump();

      expect(
        container.read(streamViewerProvider).fullScreenMode,
        StreamFullScreenMode.none,
      );
      expect(
        find.byKey(const ValueKey('stream-fullscreen-stage')),
        findsNothing,
      );
      expect(setFullScreenCalls, [true, false]);
    },
  );

  testWidgets(
    'non-desktop viewer hides window fullscreen controls in inline banner and fullscreen stage',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      final bindings = _FakeBindings();
      final container = await _mountViewerPane(
        tester,
        bindings: bindings,
        lifecycle: FakeAndroidAppLifecycle(),
        locale: const Locale('en'),
      );

      const stream = StreamView(
        id: 'stream-mobile-single-fs',
        clientId: 2,
        name: 'Alice Mobile',
        hasAudio: false,
      );
      (container.read(sessionViewProvider.notifier) as _ViewerSession)
          .publishStreams([stream]);
      await tester.pump();

      await tester.tap(
        find.byKey(const ValueKey('stream-watch-stream-mobile-single-fs')),
      );
      await tester.pump();
      await container
          .read(streamViewerProvider.notifier)
          .handleOffer(
            streamId: 'stream-mobile-single-fs',
            sourceClientId: 2,
            sdp: _sampleOfferSdp,
          );
      bindings.peers.single.onAddStream?.call(
        _FakeMediaStream(withAudio: false),
      );
      await tester.pump();

      expect(
        find.byKey(const ValueKey('stream-window-fullscreen-toggle')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('stream-fullscreen-toggle')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey('stream-fullscreen-toggle')));
      await tester.pump();
      await tester.pump();

      expect(container.read(streamViewerProvider).isSystemFullScreen, isTrue);
      expect(
        find.byKey(const ValueKey('stream-fullscreen-mode-toggle')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('stream-fullscreen-exit-button')),
        findsOneWidget,
      );
      final exitIcon = tester.widget<Icon>(
        find.descendant(
          of: find.byKey(const ValueKey('stream-fullscreen-exit-button')),
          matching: find.byType(Icon),
        ),
      );
      expect(exitIcon.semanticLabel, en.streamExitFullscreen);
    },
  );
}
