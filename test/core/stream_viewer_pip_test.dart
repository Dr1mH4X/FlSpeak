import 'dart:async';

import 'package:flspeak/app.dart';
import 'package:flspeak/core/platform/android_app_lifecycle.dart';
import 'package:flspeak/core/power_mode.dart';
import 'package:flspeak/core/preferences.dart';
import 'package:flspeak/core/providers.dart';
import 'package:flspeak/core/stream_viewer.dart';
import 'package:flspeak/features/workspace/widgets/stream_viewer_pip_overlay.dart';
import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../support/fake_android_app_lifecycle.dart';

class _PipCoreSession extends Fake implements CoreSession {
  _PipCoreSession(this.eventsController);

  final StreamController<CoreEvent> eventsController;

  @override
  Stream<CoreEvent> events() => eventsController.stream;

  @override
  Future<List<ServerProfileView>> listServers() async => const [];

  @override
  Future<List<ServerIconView>> listServerIcons() async => const [];

  @override
  Future<IdentityListView> listIdentities() async =>
      const IdentityListView(activeIdentityId: '', identities: []);

  @override
  Future<AudioDevicesView> listAudioDevices() async =>
      const AudioDevicesView(inputs: [], outputs: []);

  @override
  Future<AccessView> access() async => const AccessView();

  @override
  Future<void> setPowerMode({required CorePowerMode mode}) async {}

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
  Future<void> sendStreamIceCandidate({
    required String streamId,
    required int targetClid,
    required String sdp,
    String? mid,
    int? mLine,
  }) async {}
}

class _FakeTrack extends Fake implements MediaStreamTrack {
  _FakeTrack({required this.trackId, required this.trackKind});

  final String trackId;
  final String trackKind;
  @override
  bool enabled = true;
  bool stopped = false;

  @override
  String? get id => trackId;

  @override
  String? get kind => trackKind;

  @override
  Future<void> stop() async {
    stopped = true;
  }
}

class _FakeMediaStream extends Fake implements MediaStream {
  _FakeMediaStream(this._id, this._tracks);

  final String _id;
  final List<_FakeTrack> _tracks;

  @override
  String get id => _id;

  @override
  List<MediaStreamTrack> getTracks() => List<MediaStreamTrack>.of(_tracks);

  @override
  List<MediaStreamTrack> getVideoTracks() =>
      _tracks.where((t) => t.trackKind == 'video').toList();

  @override
  List<MediaStreamTrack> getAudioTracks() =>
      _tracks.where((t) => t.trackKind == 'audio').toList();

  @override
  Future<void> dispose() async {}
}

class _FakeRenderer extends RTCVideoRenderer {
  bool initialized = false;
  bool isDisposed = false;
  MediaStream? _srcObject;

  @override
  int? get textureId => initialized && !isDisposed ? 7 : null;

  @override
  bool get renderVideo => initialized && !isDisposed && _srcObject != null;

  @override
  MediaStream? get srcObject => _srcObject;

  @override
  set srcObject(MediaStream? value) {
    _srcObject = value;
    this.value = value == null
        ? RTCVideoValue.empty
        : this.value.copyWith(width: 1280, height: 720, renderVideo: true);
  }

  void setVideoSize(double width, double height) {
    value = value.copyWith(width: width, height: height, renderVideo: true);
  }

  @override
  Future<void> initialize() async {
    initialized = true;
  }

  @override
  Future<void> dispose() async {
    if (isDisposed) return;
    isDisposed = true;
    _srcObject = null;
    await super.dispose();
  }
}

class _FakeTransceiver extends Fake implements RTCRtpTransceiver {
  @override
  String get mid => '0';

  @override
  Future<void> setCodecPreferences(List<RTCRtpCodecCapability> codecs) async {}
}

class _FakePeer extends Fake implements RTCPeerConnection {
  @override
  void Function(RTCIceCandidate candidate)? onIceCandidate;

  @override
  void Function(RTCPeerConnectionState state)? onConnectionState;

  @override
  void Function(RTCIceConnectionState state)? onIceConnectionState;

  @override
  void Function(RTCTrackEvent event)? onTrack;

  @override
  void Function(MediaStream stream)? onAddStream;

  @override
  Future<RTCRtpTransceiver> addTransceiver({
    MediaStreamTrack? track,
    RTCRtpMediaType? kind,
    RTCRtpTransceiverInit? init,
  }) async => _FakeTransceiver();

  @override
  Future<RTCSessionDescription> createAnswer([
    Map<String, dynamic>? constraints,
  ]) async => RTCSessionDescription('v=0\r\nm=video 9\r\n', 'answer');

  @override
  Future<void> setLocalDescription(RTCSessionDescription description) async {}

  @override
  Future<void> setRemoteDescription(RTCSessionDescription description) async {}

  @override
  Future<void> close() async {}

  @override
  Future<void> dispose() async {}
}

class _FakeWebRtcBindings extends WebRtcBindings {
  final List<_FakePeer> createdPeers = <_FakePeer>[];
  final List<_FakeRenderer> createdRenderers = <_FakeRenderer>[];

  @override
  Future<RTCPeerConnection> createPeer(
    Map<String, dynamic> configuration, [
    Map<String, dynamic> constraints = const {},
  ]) async {
    final peer = _FakePeer();
    createdPeers.add(peer);
    return peer;
  }

  @override
  RTCVideoRenderer createVideoRenderer() {
    final renderer = _FakeRenderer();
    createdRenderers.add(renderer);
    return renderer;
  }

  @override
  Future<MediaStream> createMediaStream(String label) async {
    return _FakeMediaStream(label, <_FakeTrack>[]);
  }

  @override
  Future<RTCRtpCapabilities?> getVideoReceiverCapabilities() async => null;

  @override
  Future<void> setTrackVolume(double volume, MediaStreamTrack track) async {}
}

Future<void> _startWatchingStream(
  ProviderContainer container,
  _FakeWebRtcBindings webrtc,
) async {
  final viewer = container.read(streamViewerProvider.notifier);
  await viewer.handleOffer(
    streamId: 'stream-1',
    sourceClientId: 42,
    sdp: 'v=0\r\nm=video 9 UDP/TLS/RTP/SAVPF 96\r\na=mid:0\r\na=sendonly\r\n',
  );
  final mediaStream = _FakeMediaStream('remote-1', [
    _FakeTrack(trackId: 'video-1', trackKind: 'video'),
  ]);
  webrtc.createdPeers.last.onAddStream?.call(mediaStream);
}

void main() {
  tearDown(AndroidAppLifecycle.resetForTest);

  testWidgets(
    'syncs PiP config with active viewer stream and resolution changes on Android',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final events = StreamController<CoreEvent>.broadcast();
      addTearDown(events.close);
      final core = _PipCoreSession(events);
      final webrtc = _FakeWebRtcBindings();
      final lifecycle = FakeAndroidAppLifecycle();
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          webRtcBindingsProvider.overrideWithValue(webrtc),
          androidAppLifecycleProvider.overrideWithValue(lifecycle),
          preferencesStoreProvider.overrideWithValue(
            PreferencesStore.inMemory(),
          ),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const Directionality(
            textDirection: TextDirection.ltr,
            child: Stack(children: [StreamViewerPipOverlay()]),
          ),
        ),
      );
      expect(lifecycle.attachPictureInPictureHandlerCalls, 1);
      expect(lifecycle.pipConfigCalls, isEmpty);

      await _startWatchingStream(container, webrtc);
      await tester.pump();
      expect(lifecycle.pipConfigCalls, [
        (enabled: true, width: null, height: null),
        (enabled: true, width: 1280, height: 720),
      ]);

      // Same dimensions do not emit duplicate config updates.
      final renderer = webrtc.createdRenderers.last;
      renderer.setVideoSize(1280, 720);
      await tester.pump();
      expect(lifecycle.pipConfigCalls, hasLength(2));

      // Resolution change pushes updated aspect ratio.
      renderer.setVideoSize(1920, 1080);
      await tester.pump();
      expect(lifecycle.pipConfigCalls.last, (
        enabled: true,
        width: 1920,
        height: 1080,
      ));

      // Invalid dimension clears width/height so native falls back to 16:9.
      renderer.setVideoSize(0, 720);
      await tester.pump();
      expect(lifecycle.pipConfigCalls.last, (
        enabled: true,
        width: null,
        height: null,
      ));

      // Stopping the stream disables PiP config cleanly before renderer dispose.
      await container.read(streamViewerProvider.notifier).closeSession();
      await tester.pump();
      expect(lifecycle.pipConfigCalls.last, (
        enabled: false,
        width: null,
        height: null,
      ));
    },
  );

  testWidgets(
    'renders video-only overlay during PiP, prevents deep sleep while paused, and cleans up on exit or dispose',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final events = StreamController<CoreEvent>.broadcast();
      addTearDown(events.close);
      final core = _PipCoreSession(events);
      final webrtc = _FakeWebRtcBindings();
      final lifecycle = FakeAndroidAppLifecycle();
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          webRtcBindingsProvider.overrideWithValue(webrtc),
          androidAppLifecycleProvider.overrideWithValue(lifecycle),
          preferencesStoreProvider.overrideWithValue(
            PreferencesStore.inMemory(),
          ),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const Directionality(
            textDirection: TextDirection.ltr,
            child: Stack(children: [StreamViewerPipOverlay()]),
          ),
        ),
      );

      await _startWatchingStream(container, webrtc);
      await tester.pump();
      final renderer = webrtc.createdRenderers.last;
      final attachedStream = renderer.srcObject;
      expect(attachedStream, isNotNull);
      expect(find.byKey(const ValueKey('stream-pip-overlay')), findsNothing);

      // Entering PiP while paused keeps power mode foreground and keeps video attached.
      lifecycle.setPictureInPictureModeForTest(true);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      addTearDown(
        () => tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        ),
      );
      await tester.pump();
      await tester.pump(defaultDeepSleepDelay + const Duration(seconds: 5));

      expect(container.read(appPowerModeProvider), AppPowerMode.foreground);
      expect(renderer.srcObject, same(attachedStream));
      final overlayFinder = find.byKey(const ValueKey('stream-pip-overlay'));
      expect(overlayFinder, findsOneWidget);
      expect(
        find.descendant(of: overlayFinder, matching: find.byType(RTCVideoView)),
        findsOneWidget,
      );
      expect(
        find.descendant(of: overlayFinder, matching: find.byType(Text)),
        findsNothing,
      );

      // Exiting PiP while paused transitions immediately to shallowSleep -> deepSleep.
      // (Flutter suspends frames while lifecycle is paused, so overlay unmount is asserted once resumed.)
      lifecycle.setPictureInPictureModeForTest(false);
      expect(container.read(appPowerModeProvider), AppPowerMode.shallowSleep);

      await tester.pump(defaultDeepSleepDelay);
      expect(container.read(appPowerModeProvider), AppPowerMode.deepSleep);
      expect(renderer.srcObject, isNull);

      // Re-entering PiP wakes back to foreground and reattaches video.
      lifecycle.setPictureInPictureModeForTest(true);
      expect(container.read(appPowerModeProvider), AppPowerMode.foreground);
      expect(renderer.srcObject, same(attachedStream));

      // Resuming and expanding out of PiP hides the overlay while staying foreground.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      lifecycle.setPictureInPictureModeForTest(false);
      await tester.pump();
      expect(overlayFinder, findsNothing);
      expect(container.read(appPowerModeProvider), AppPowerMode.foreground);

      // Stopping the stream while in PiP hides the overlay cleanly.
      lifecycle.setPictureInPictureModeForTest(true);
      await tester.pump();
      expect(overlayFinder, findsOneWidget);
      await container.read(streamViewerProvider.notifier).closeSession();
      await tester.pump();
      expect(overlayFinder, findsNothing);

      // Restarting stream and unmounting widget resets PiP config and power-mode flag.
      await _startWatchingStream(container, webrtc);
      await tester.pump();
      lifecycle.pipConfigCalls.clear();
      await tester.pumpWidget(const SizedBox.shrink());
      expect(lifecycle.pipConfigCalls, [
        (enabled: false, width: null, height: null),
      ]);
      expect(
        container
            .read(appPowerModeProvider.notifier)
            .visibilityInput
            .inPictureInPictureMode,
        isFalse,
      );
    },
  );

  testWidgets(
    'skips PiP registration, config updates, and overlay outside Android',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final events = StreamController<CoreEvent>.broadcast();
      addTearDown(events.close);
      final core = _PipCoreSession(events);
      final webrtc = _FakeWebRtcBindings();
      final lifecycle = FakeAndroidAppLifecycle();
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          webRtcBindingsProvider.overrideWithValue(webrtc),
          androidAppLifecycleProvider.overrideWithValue(lifecycle),
          preferencesStoreProvider.overrideWithValue(
            PreferencesStore.inMemory(),
          ),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const Directionality(
            textDirection: TextDirection.ltr,
            child: Stack(children: [StreamViewerPipOverlay()]),
          ),
        ),
      );

      await _startWatchingStream(container, webrtc);
      lifecycle.setPictureInPictureModeForTest(true);
      await tester.pump();

      expect(lifecycle.attachPictureInPictureHandlerCalls, 0);
      expect(lifecycle.pipConfigCalls, isEmpty);
      expect(find.byKey(const ValueKey('stream-pip-overlay')), findsNothing);
      expect(
        container
            .read(appPowerModeProvider.notifier)
            .visibilityInput
            .inPictureInPictureMode,
        isFalse,
      );
    },
  );

  testWidgets('TsClientApp mounts StreamViewerPipOverlay on Android', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final events = StreamController<CoreEvent>.broadcast();
    addTearDown(events.close);
    final core = _PipCoreSession(events);
    final webrtc = _FakeWebRtcBindings();
    final lifecycle = FakeAndroidAppLifecycle();
    final container = ProviderContainer(
      overrides: [
        coreSessionProvider.overrideWithValue(core),
        webRtcBindingsProvider.overrideWithValue(webrtc),
        androidAppLifecycleProvider.overrideWithValue(lifecycle),
        storePathProvider.overrideWithValue(
          '/tmp/flspeak-pip-app/preferences.json',
        ),
        startupUpdateCheckEnabledProvider.overrideWithValue(false),
        preferencesStoreProvider.overrideWithValue(PreferencesStore.inMemory()),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const TsClientApp(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(StreamViewerPipOverlay), findsOneWidget);
    expect(lifecycle.attachPictureInPictureHandlerCalls, 1);

    await _startWatchingStream(container, webrtc);
    lifecycle.setPictureInPictureModeForTest(true);
    await tester.pump();

    expect(find.byKey(const ValueKey('stream-pip-overlay')), findsOneWidget);
    // Rendered above Navigator/rootOverlay so it covers OverlayPortal fullscreen stage.
    expect(
      find.ancestor(
        of: find.byKey(const ValueKey('stream-pip-overlay')),
        matching: find.byType(Navigator),
      ),
      findsNothing,
    );
  });
}
