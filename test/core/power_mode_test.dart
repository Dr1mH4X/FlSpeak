import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flspeak/app.dart';
import 'package:flspeak/core/hotkeys.dart';
import 'package:flspeak/core/identity/avatars.dart';
import 'package:flspeak/core/logging/json_lines_file_observer.dart';
import 'package:flspeak/core/logging/logger.dart';
import 'package:flspeak/core/models.dart';
import 'package:flspeak/core/platform/android_session_service.dart';
import 'package:flspeak/core/platform/desktop_window.dart';
import 'package:flspeak/core/power_mode.dart';
import 'package:flspeak/core/preferences.dart';
import 'package:flspeak/core/providers.dart';
import 'package:flspeak/core/stream_publisher.dart';
import 'package:flspeak/core/stream_viewer.dart';
import 'package:flspeak/features/workspace/widgets/channel_pane.dart';
import 'package:flspeak/features/workspace/widgets/chat_pane.dart';
import 'package:flspeak/features/workspace/widgets/members_pane.dart';
import 'package:flspeak/features/workspace/widgets/voice_activity_ribbon.dart';
import 'package:flspeak/features/workspace/workspace_page.dart';
import 'package:flspeak/features/workspace/workspace_shell.dart';
import 'package:flspeak/features/workspace/workspace_state.dart';
import 'package:flspeak/l10n/app_localizations.dart';
import 'package:flspeak/localization.dart';
import 'package:flspeak/router.dart';
import 'package:flspeak/theme/app_theme.dart';
import 'package:flspeak/widgets/prism.dart';
import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:material_ui/material_ui.dart'
    hide
        ButtonStyle,
        FilledButton,
        IconButton,
        OutlinedButton,
        Switch,
        TextButton,
        TextField;

/// 1x1 transparent PNG bytes for avatar and imageCache tests.
final Uint8List _kTransparentPng = Uint8List.fromList(<int>[
  0x89,
  0x50,
  0x4E,
  0x47,
  0x0D,
  0x0A,
  0x1A,
  0x0A,
  0x00,
  0x00,
  0x00,
  0x0D,
  0x49,
  0x48,
  0x44,
  0x52,
  0x00,
  0x00,
  0x00,
  0x01,
  0x00,
  0x00,
  0x00,
  0x01,
  0x08,
  0x06,
  0x00,
  0x00,
  0x00,
  0x1F,
  0x15,
  0xC4,
  0x89,
  0x00,
  0x00,
  0x00,
  0x0A,
  0x49,
  0x44,
  0x41,
  0x54,
  0x78,
  0x9C,
  0x63,
  0x00,
  0x01,
  0x00,
  0x00,
  0x05,
  0x00,
  0x01,
  0x0D,
  0x0A,
  0x2D,
  0xB4,
  0x00,
  0x00,
  0x00,
  0x00,
  0x49,
  0x45,
  0x4E,
  0x44,
  0xAE,
  0x42,
  0x60,
  0x82,
]);

class _PowerCoreSession extends Fake implements CoreSession {
  _PowerCoreSession(this.eventsController);

  final StreamController<CoreEvent> eventsController;
  final List<CorePowerMode> powerModes = <CorePowerMode>[];
  final List<String> leftStreams = <String>[];
  final List<({String streamId, int sourceClid})> joinedStreams =
      <({String streamId, int sourceClid})>[];
  final List<({int viewerClid, bool accept, String offerSdp})> joinResponses =
      <({int viewerClid, bool accept, String offerSdp})>[];
  final List<bool> mutedCalls = <bool>[];
  final List<bool> pttActiveCalls = <bool>[];
  int startShareCalls = 0;
  int stopShareCalls = 0;
  int fetchAvatarCalls = 0;
  Completer<void>? powerModeGate;

  @override
  Stream<CoreEvent> events() => eventsController.stream;

  @override
  Future<List<ServerProfileView>> listServers() async => const [
    ServerProfileView(
      id: 'srv-1',
      label: 'Alpha',
      host: '127.0.0.1',
      port: 9987,
    ),
  ];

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
  Future<void> subscribeChannel({required int channelId}) async {}

  @override
  Future<void> disconnect() async {
    eventsController.add(
      const CoreEvent.state(state: CoreSessionState.disconnected()),
    );
  }

  @override
  Future<void> connect({
    required String id,
    required String nickname,
    ConnectAuthOptionsView? options,
  }) async {
    eventsController.add(
      const CoreEvent.state(
        state: CoreSessionState.connected(clientId: 1, channelId: 5),
      ),
    );
  }

  @override
  Future<void> setPowerMode({required CorePowerMode mode}) async {
    powerModes.add(mode);
    final gate = powerModeGate;
    if (gate != null && !gate.isCompleted) {
      await gate.future;
    }
  }

  @override
  Future<void> setMuted({required bool muted}) async {
    mutedCalls.add(muted);
  }

  @override
  Future<void> setPttActive({required bool active}) async {
    pttActiveCalls.add(active);
  }

  @override
  Future<void> joinStream({
    required String streamId,
    required int sourceClid,
  }) async {
    joinedStreams.add((streamId: streamId, sourceClid: sourceClid));
  }

  @override
  Future<void> leaveStream({required String streamId}) async {
    leftStreams.add(streamId);
  }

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

  @override
  Future<void> startScreenShare({
    required String name,
    required bool audio,
    required int bitrate,
    required int viewerLimit,
  }) async {
    startShareCalls++;
  }

  @override
  Future<void> stopScreenShare() async {
    stopShareCalls++;
  }

  @override
  Future<void> respondStreamJoinRequest({
    required int viewerClid,
    required bool accept,
    required String offerSdp,
  }) async {
    joinResponses.add((
      viewerClid: viewerClid,
      accept: accept,
      offerSdp: offerSdp,
    ));
  }

  @override
  Future<void> sendPublisherIceCandidate({
    required int viewerClid,
    required String sdp,
    String? mid,
    int? mLine,
  }) async {}

  @override
  Future<Uint8List> fetchAvatar({required String uid}) async {
    fetchAvatarCalls++;
    return _kTransparentPng;
  }

  @override
  Future<void> queryPeerIdentity({required int targetClid}) async {}

  @override
  Future<void> fetchBotCommands({
    required int targetClid,
    required String targetUid,
  }) async {}

  @override
  Future<List<ChannelFileView>> listFiles({
    required int channelId,
    required String path,
    String? password,
  }) async => const [];
}

class _FakeTrack extends Fake implements MediaStreamTrack {
  _FakeTrack({required this.trackId, required this.trackKind});

  final String trackId;
  final String trackKind;
  bool stopped = false;

  @override
  String? get id => trackId;

  @override
  String? get kind => trackKind;

  @override
  bool enabled = true;

  @override
  Function()? onEnded;

  @override
  Future<void> applyConstraints([Map<String, dynamic>? constraints]) async {}

  @override
  Future<void> stop() async {
    stopped = true;
  }

  @override
  Map<String, dynamic> getSettings() => const {'width': 1280, 'height': 720};
}

class _FakeMediaStream extends Fake implements MediaStream {
  _FakeMediaStream(this._id, this._tracks);

  final String _id;
  final List<_FakeTrack> _tracks;
  bool disposed = false;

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
  Future<void> addTrack(
    MediaStreamTrack track, {
    bool addToNative = true,
  }) async {}

  @override
  Future<void> dispose() async {
    disposed = true;
  }
}

class _FakeRenderer extends Fake implements RTCVideoRenderer {
  bool initialized = false;
  bool disposed = false;
  MediaStream? _srcObject;

  @override
  Function? onResize;

  @override
  MediaStream? get srcObject => _srcObject;

  @override
  set srcObject(MediaStream? value) {
    _srcObject = value;
  }

  @override
  int get videoWidth => 1280;

  @override
  int get videoHeight => 720;

  @override
  Future<void> initialize() async {
    initialized = true;
  }

  @override
  Future<void> dispose() async {
    disposed = true;
  }
}

class _FakeSender extends Fake implements RTCRtpSender {
  _FakeSender([this._track]);

  final MediaStreamTrack? _track;

  @override
  MediaStreamTrack? get track => _track;

  @override
  RTCRtpParameters get parameters =>
      RTCRtpParameters(encodings: [RTCRtpEncoding()]);

  @override
  Future<bool> setParameters(RTCRtpParameters parameters) async => true;
}

class _FakeTransceiver extends Fake implements RTCRtpTransceiver {
  _FakeTransceiver(this._mid, [this._sender]);

  final String _mid;
  final RTCRtpSender? _sender;

  @override
  String get mid => _mid;

  @override
  RTCRtpSender get sender => _sender ?? _FakeSender();

  @override
  Future<void> setCodecPreferences(List<RTCRtpCodecCapability> codecs) async {}
}

class _FakePeer extends Fake implements RTCPeerConnection {
  bool closed = false;
  final List<_FakeTransceiver> _transceivers = <_FakeTransceiver>[];
  final List<_FakeSender> _senders = <_FakeSender>[];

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
  Future<RTCRtpSender> addTrack(
    MediaStreamTrack track, [
    MediaStream? stream,
  ]) async {
    final sender = _FakeSender(track);
    final transceiver = _FakeTransceiver('${_transceivers.length}', sender);
    _senders.add(sender);
    _transceivers.add(transceiver);
    return sender;
  }

  @override
  Future<RTCRtpTransceiver> addTransceiver({
    MediaStreamTrack? track,
    RTCRtpMediaType? kind,
    RTCRtpTransceiverInit? init,
  }) async {
    final sender = _FakeSender(track);
    final transceiver = _FakeTransceiver('${_transceivers.length}', sender);
    _transceivers.add(transceiver);
    return transceiver;
  }

  @override
  Future<List<RTCRtpTransceiver>> getTransceivers() async => _transceivers;

  @override
  Future<List<RTCRtpSender>> getSenders() async => _senders;

  @override
  Future<RTCSessionDescription> createOffer([
    Map<String, dynamic>? constraints,
  ]) async {
    return RTCSessionDescription(
      'v=0\r\nm=video 9 UDP/TLS/RTP/SAVPF 96\r\na=mid:0\r\na=sendonly\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\na=mid:1\r\na=sendonly\r\n',
      'offer',
    );
  }

  @override
  Future<RTCSessionDescription> createAnswer([
    Map<String, dynamic>? constraints,
  ]) async {
    return RTCSessionDescription('v=0\r\nm=video 9\r\n', 'answer');
  }

  @override
  Future<void> setLocalDescription(RTCSessionDescription description) async {}

  @override
  Future<void> setRemoteDescription(RTCSessionDescription description) async {}

  @override
  Future<void> addCandidate(RTCIceCandidate candidate) async {}

  @override
  Future<void> close() async {
    closed = true;
  }

  @override
  Future<void> dispose() async {
    closed = true;
  }
}

class _FakeWebRtcBindings extends WebRtcBindings {
  final List<_FakePeer> createdPeers = <_FakePeer>[];
  final List<_FakeRenderer> createdRenderers = <_FakeRenderer>[];
  final List<_FakeMediaStream> capturedStreams = <_FakeMediaStream>[];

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

  @override
  Future<MediaStream> getDisplayMedia(
    Map<String, dynamic> mediaConstraints,
  ) async {
    final stream = _FakeMediaStream('capture-${capturedStreams.length}', [
      _FakeTrack(trackId: 'video-0', trackKind: 'video'),
    ]);
    capturedStreams.add(stream);
    return stream;
  }

  @override
  Future<bool> requestCapturePermission() async => true;
}

class _FakeAndroidSessionService implements AndroidSessionServiceGateway {
  final _actions = StreamController<AndroidSessionServiceAction>.broadcast();
  final List<AndroidSessionNotificationState> syncedStates =
      <AndroidSessionNotificationState>[];
  int stopCalls = 0;

  @override
  bool get isSupported => true;

  @override
  Stream<AndroidSessionServiceAction> get actions => _actions.stream;

  @override
  Future<bool> requestNotificationPermission() async => true;

  @override
  Future<bool> syncSession(AndroidSessionNotificationState state) async {
    syncedStates.add(state);
    return true;
  }

  @override
  Future<void> stopSession() async {
    stopCalls++;
  }

  void dispose() {
    unawaited(_actions.close());
  }
}

void main() {
  setUp(() {
    WindowChrome.resetStateForTest();
  });

  tearDown(() {
    WindowChrome.resetStateForTest();
  });

  group('AppPowerModeController state machine', () {
    test('desktop AppLifecycleState.inactive stays foreground and never arms deep sleep', () {
      fakeAsync((async) {
        final container = ProviderContainer();
        addTearDown(container.dispose);

        final controller = container.read(appPowerModeProvider.notifier);
        expect(container.read(appPowerModeProvider), AppPowerMode.foreground);

        controller.updateLifecycleState(AppLifecycleState.inactive);
        expect(container.read(appPowerModeProvider), AppPowerMode.foreground);
        expect(container.read(isAppForegroundProvider), isTrue);

        async.elapse(const Duration(seconds: 30));
        expect(container.read(appPowerModeProvider), AppPowerMode.foreground);
        expect(container.read(isAppDeepSleepProvider), isFalse);
      });
    });

    test('invisible surface enters shallowSleep immediately, deepSleep after 10s delay, and logs each transition', () {
      fakeAsync((async) {
        talker.cleanHistory();
        final container = ProviderContainer();
        addTearDown(container.dispose);

        final controller = container.read(appPowerModeProvider.notifier);
        controller.updateWindowState(minimized: true);
        expect(container.read(appPowerModeProvider), AppPowerMode.shallowSleep);
        expect(container.read(isAppForegroundProvider), isFalse);
        expect(container.read(isAppDeepSleepProvider), isFalse);

        async.elapse(const Duration(seconds: 9, milliseconds: 999));
        expect(container.read(appPowerModeProvider), AppPowerMode.shallowSleep);

        async.elapse(const Duration(milliseconds: 1));
        expect(container.read(appPowerModeProvider), AppPowerMode.deepSleep);
        expect(container.read(isAppDeepSleepProvider), isTrue);

        controller.updateWindowState(minimized: false);
        expect(container.read(appPowerModeProvider), AppPowerMode.foreground);
        expect(container.read(isAppForegroundProvider), isTrue);

        final powerLogs = talker.history
            .whereType<StructuredTalkerLog>()
            .where((entry) => entry.title == 'power')
            .toList();
        expect(
          powerLogs.map((e) => (e.fields?['from'], e.fields?['to'])).toList(),
          equals([
            ('foreground', 'shallowSleep'),
            ('shallowSleep', 'deepSleep'),
            ('deepSleep', 'foreground'),
          ]),
        );
        expect(
          powerLogs.first.message,
          contains('power mode foreground -> shallowSleep (minimized=true'),
        );
      });
    });

    test('brief switch-back before 10s cancels deepSleep timer with zero deepSleep transition', () {
      fakeAsync((async) {
        final container = ProviderContainer();
        addTearDown(container.dispose);

        final transitions = <AppPowerMode>[];
        container.listen<AppPowerMode>(
          appPowerModeProvider,
          (_, next) => transitions.add(next),
        );

        final controller = container.read(appPowerModeProvider.notifier);
        controller.updateLifecycleState(AppLifecycleState.hidden);
        expect(container.read(appPowerModeProvider), AppPowerMode.shallowSleep);

        async.elapse(const Duration(seconds: 3));
        controller.updateLifecycleState(AppLifecycleState.resumed);
        expect(container.read(appPowerModeProvider), AppPowerMode.foreground);

        async.elapse(const Duration(seconds: 20));
        expect(container.read(appPowerModeProvider), AppPowerMode.foreground);
        expect(transitions, [
          AppPowerMode.shallowSleep,
          AppPowerMode.foreground,
        ]);
      });
    });

    test('overlapping minimize, hidden, and trayHidden preserve countdown and wake only when all clear', () {
      fakeAsync((async) {
        final container = ProviderContainer();
        addTearDown(container.dispose);

        final controller = container.read(appPowerModeProvider.notifier);
        // t=0: window minimized -> shallowSleep
        WindowChrome.isMinimized.value = true;
        expect(container.read(appPowerModeProvider), AppPowerMode.shallowSleep);

        // t=4s: trayHidden also becomes true -> must NOT restart 10s countdown.
        async.elapse(const Duration(seconds: 4));
        controller.setTrayHidden(true);
        expect(container.read(appPowerModeProvider), AppPowerMode.shallowSleep);

        // t=10s (6s later): enters deepSleep from original t=0 timestamp.
        async.elapse(const Duration(seconds: 6));
        expect(container.read(appPowerModeProvider), AppPowerMode.deepSleep);

        // Restoring window while still hidden to tray keeps deepSleep.
        WindowChrome.isMinimized.value = false;
        expect(container.read(appPowerModeProvider), AppPowerMode.deepSleep);

        // Restoring from tray wakes immediately to foreground.
        controller.setTrayHidden(false);
        expect(container.read(appPowerModeProvider), AppPowerMode.foreground);
      });
    });

    test('inPictureInPictureMode keeps foreground while paused or hidden and resumes sleep when exited', () {
      fakeAsync((async) {
        final container = ProviderContainer();
        addTearDown(container.dispose);

        final controller = container.read(appPowerModeProvider.notifier);
        controller.setPictureInPictureMode(true);
        controller.updateLifecycleState(AppLifecycleState.paused);
        expect(container.read(appPowerModeProvider), AppPowerMode.foreground);
        expect(container.read(isAppForegroundProvider), isTrue);

        async.elapse(const Duration(seconds: 30));
        expect(container.read(appPowerModeProvider), AppPowerMode.foreground);
        expect(container.read(isAppDeepSleepProvider), isFalse);

        controller.updateLifecycleState(AppLifecycleState.hidden);
        expect(container.read(appPowerModeProvider), AppPowerMode.foreground);

        // Exiting PiP while still hidden transitions to shallowSleep -> deepSleep.
        controller.setPictureInPictureMode(false);
        expect(container.read(appPowerModeProvider), AppPowerMode.shallowSleep);

        async.elapse(defaultDeepSleepDelay);
        expect(container.read(appPowerModeProvider), AppPowerMode.deepSleep);

        // Re-entering PiP wakes immediately back to foreground.
        controller.setPictureInPictureMode(true);
        expect(container.read(appPowerModeProvider), AppPowerMode.foreground);

        // Detaching the activity always leaves foreground even if PiP flag is still set.
        controller.updateLifecycleState(AppLifecycleState.detached);
        expect(container.read(appPowerModeProvider), AppPowerMode.shallowSleep);
        async.elapse(defaultDeepSleepDelay);
        expect(container.read(appPowerModeProvider), AppPowerMode.shallowSleep);
      });
    });

    test('AppLifecycleState.detached cancels deepSleep timer and keeps existing deepSleep without remounting', () {
      fakeAsync((async) {
        final container = ProviderContainer();
        addTearDown(container.dispose);

        final controller = container.read(appPowerModeProvider.notifier);
        controller.updateLifecycleState(AppLifecycleState.detached);
        expect(container.read(appPowerModeProvider), AppPowerMode.shallowSleep);
        async.elapse(const Duration(seconds: 20));
        expect(container.read(appPowerModeProvider), AppPowerMode.shallowSleep);

        controller.updateLifecycleState(AppLifecycleState.resumed);
        expect(container.read(appPowerModeProvider), AppPowerMode.foreground);

        controller.setTrayHidden(true);
        async.elapse(defaultDeepSleepDelay);
        expect(container.read(appPowerModeProvider), AppPowerMode.deepSleep);

        // Quitting while in deepSleep must stay in deepSleep rather than remounting UI.
        controller.updateLifecycleState(AppLifecycleState.detached);
        expect(container.read(appPowerModeProvider), AppPowerMode.deepSleep);
      });
    });

    testWidgets(
      'WindowChrome flspeak/window channel events drive appPowerModeProvider',
      (tester) async {
        const channel = MethodChannel('flspeak/window');
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          (call) async => switch (call.method) {
            'isVisible' => true,
            'isMinimized' ||
            'isFullScreen' ||
            'isMaximized' ||
            'isAlwaysOnTop' => false,
            _ => null,
          },
        );
        addTearDown(() {
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            channel,
            null,
          );
        });

        WindowChrome.attach();
        final container = ProviderContainer();
        addTearDown(container.dispose);

        expect(container.read(appPowerModeProvider), AppPowerMode.foreground);

        Future<void> emitNativeWindowEvent(String name) async {
          final data = const StandardMethodCodec().encodeMethodCall(
            MethodCall('onEvent', <String, Object?>{'name': name}),
          );
          await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
            'flspeak/window',
            data,
            (_) {},
          );
        }

        await emitNativeWindowEvent('hide');
        expect(WindowChrome.isVisible.value, isFalse);
        expect(container.read(appPowerModeProvider), AppPowerMode.shallowSleep);

        await tester.pump(defaultDeepSleepDelay);
        expect(container.read(appPowerModeProvider), AppPowerMode.deepSleep);

        await emitNativeWindowEvent('show');
        expect(WindowChrome.isVisible.value, isTrue);
        expect(container.read(appPowerModeProvider), AppPowerMode.foreground);
      },
    );

    test('initialAppLifecycleStateProvider starting paused/hidden enters shallowSleep synchronously on frame 0 and arms deepSleep', () {
      for (final initial in [
        AppLifecycleState.paused,
        AppLifecycleState.hidden,
      ]) {
        fakeAsync((async) {
          final container = ProviderContainer(
            overrides: [
              initialAppLifecycleStateProvider.overrideWithValue(initial),
            ],
          );
          addTearDown(container.dispose);

          expect(
            container.read(appPowerModeProvider),
            AppPowerMode.shallowSleep,
          );
          expect(container.read(isAppForegroundProvider), isFalse);

          async.elapse(defaultDeepSleepDelay);
          expect(container.read(appPowerModeProvider), AppPowerMode.deepSleep);
        });
      }
    });

    testWidgets(
      'mounting a widget while host lifecycle is already paused/hidden resolves shallowSleep on frame 0 with zero microtask delay',
      (tester) async {
        for (final initial in [
          AppLifecycleState.paused,
          AppLifecycleState.hidden,
        ]) {
          tester.binding.handleAppLifecycleStateChanged(initial);
          addTearDown(
            () => tester.binding.handleAppLifecycleStateChanged(
              AppLifecycleState.resumed,
            ),
          );

          final levels = StreamController<VoiceLevels>.broadcast();
          addTearDown(levels.close);
          final events = StreamController<CoreEvent>.broadcast();
          addTearDown(events.close);
          final core = _PowerCoreSession(events);
          final container = ProviderContainer(
            overrides: [
              coreSessionProvider.overrideWithValue(core),
              voiceLevelsProvider.overrideWith((ref) => levels.stream),
              preferencesStoreProvider.overrideWithValue(
                PreferencesStore.inMemory(),
              ),
            ],
          );
          addTearDown(container.dispose);

          // Synchronously verify provider state before any frame or microtask runs.
          expect(
            container.read(appPowerModeProvider),
            AppPowerMode.shallowSleep,
          );
          expect(container.read(isAppForegroundProvider), isFalse);

          // Mount frame 0 synchronously with zero microtask flush while host is paused/hidden.
          AppPowerMode? frameZeroMode;
          tester.binding.attachRootWidget(
            tester.binding.wrapWithDefaultView(
              UncontrolledProviderScope(
                container: container,
                child: MaterialApp(
                  home: Consumer(
                    builder: (context, ref, _) {
                      frameZeroMode ??= ref.read(appPowerModeProvider);
                      return const SizedBox(
                        width: 200,
                        height: 48,
                        child: VoiceActivityRibbon(),
                      );
                    },
                  ),
                ),
              ),
            ),
          );
          tester.binding.handleBeginFrame(Duration.zero);
          tester.binding.handleDrawFrame();

          expect(frameZeroMode, AppPowerMode.shallowSleep);
          expect(
            container.read(appPowerModeProvider),
            AppPowerMode.shallowSleep,
          );
          expect(container.read(isAppForegroundProvider), isFalse);
          expect(levels.hasListener, isFalse);

          // Deep sleep timer was armed synchronously during build().
          await tester.pump(defaultDeepSleepDelay);
          expect(container.read(appPowerModeProvider), AppPowerMode.deepSleep);

          // Resuming wakes synchronously and attaches the level stream listener.
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          await tester.pump();
          expect(container.read(appPowerModeProvider), AppPowerMode.foreground);
          expect(levels.hasListener, isTrue);

          await tester.pumpWidget(const SizedBox.shrink());
        }
      },
    );
  });

  group('SessionController low-power integration and screen share background keepalive', () {
    test('serializes latest-wins CoreSession.setPowerMode and drops stale sleep levels until wakeup', () {
      fakeAsync((async) {
        final events = StreamController<CoreEvent>.broadcast();
        addTearDown(events.close);
        final core = _PowerCoreSession(events);
        final container = ProviderContainer(
          overrides: [
            coreSessionProvider.overrideWithValue(core),
            preferencesStoreProvider.overrideWithValue(
              PreferencesStore.inMemory(),
            ),
          ],
        );
        addTearDown(container.dispose);

        final session = container.read(sessionViewProvider.notifier);
        final receivedLevels = <VoiceLevels>[];
        final levelSub = session.levels.listen(receivedLevels.add);
        addTearDown(levelSub.cancel);

        events.add(
          const CoreEvent.state(
            state: CoreSessionState.connected(clientId: 1, channelId: 5),
          ),
        );
        async.flushMicrotasks();

        // Hold the first setPowerMode RPC in-flight to prove latest-wins serialization.
        final gate = Completer<void>();
        core.powerModeGate = gate;

        final power = container.read(appPowerModeProvider.notifier);
        power.updateWindowState(minimized: true);
        async.flushMicrotasks();
        expect(core.powerModes, [CorePowerMode.shallowSleep]);
        expect(receivedLevels.last, VoiceLevels.silent);

        // Stray in-flight level event while sleeping must be ignored.
        final countBeforeStray = receivedLevels.length;
        events.add(const CoreEvent.levels(mic: 0.9, received: 0.7));
        async.flushMicrotasks();
        expect(receivedLevels.length, countBeforeStray);

        // Transition rapidly to deepSleep then back to foreground while first RPC is still pending.
        async.elapse(defaultDeepSleepDelay);
        expect(container.read(appPowerModeProvider), AppPowerMode.deepSleep);
        power.updateWindowState(minimized: false);
        expect(container.read(appPowerModeProvider), AppPowerMode.foreground);
        async.flushMicrotasks();
        expect(core.powerModes, [CorePowerMode.shallowSleep]);

        // Completing the first RPC drains only the latest foreground mode, never out of order.
        gate.complete();
        async.flushMicrotasks();
        expect(core.powerModes, [
          CorePowerMode.shallowSleep,
          CorePowerMode.foreground,
        ]);

        // After waking, fresh levels flow normally again.
        events.add(const CoreEvent.levels(mic: 0.6, received: 0.3));
        async.flushMicrotasks();
        expect(receivedLevels.last.mic, closeTo(0.6, 1e-6));
        expect(receivedLevels.last.received, closeTo(0.3, 1e-6));
      });
    });

    test('deep sleep keeps both streamPublisher and streamViewer connected, suspends viewer video rendering, and keeps audio live', () {
      fakeAsync((async) {
        final events = StreamController<CoreEvent>.broadcast();
        addTearDown(events.close);
        final core = _PowerCoreSession(events);
        final webrtc = _FakeWebRtcBindings();
        final container = ProviderContainer(
          overrides: [
            coreSessionProvider.overrideWithValue(core),
            webRtcBindingsProvider.overrideWithValue(webrtc),
            preferencesStoreProvider.overrideWithValue(
              PreferencesStore.inMemory(),
            ),
          ],
        );
        addTearDown(container.dispose);

        final session = container.read(sessionViewProvider.notifier);
        events.add(
          const CoreEvent.state(
            state: CoreSessionState.connected(
              clientId: 1,
              channelId: 5,
              screenShareSupported: true,
            ),
          ),
        );
        async.flushMicrotasks();

        // 1. Start local screen share publishing (primary background gaming flow).
        unawaited(
          session.startScreenShare(
            sourceId: 'screen-0',
            sourceName: 'Game Monitor',
          ),
        );
        async.flushMicrotasks();
        events.add(const CoreEvent.screenSharePublished(streamId: 'pub-1'));
        async.flushMicrotasks();
        expect(container.read(streamPublisherProvider).isSharing, isTrue);

        // 2. Simultaneously watch a remote peer's screen share with audio + video.
        const remoteStream = StreamView(
          id: 'watch-1',
          clientId: 2,
          name: 'Teammate Screen',
          hasAudio: true,
        );
        unawaited(session.watchStream(remoteStream));
        async.flushMicrotasks();
        events.add(
          const CoreEvent.streamOffer(
            streamId: 'watch-1',
            sourceClientId: 2,
            sdp: 'v=0\r\nm=video 9 UDP/TLS/RTP/SAVPF 96\r\na=mid:0\r\na=sendonly\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\na=mid:1\r\na=sendonly\r\n',
          ),
        );
        async.flushMicrotasks();

        final viewerPeer = webrtc.createdPeers.last;
        final viewerRenderer = webrtc.createdRenderers.last;
        final remoteVideoTrack = _FakeTrack(
          trackId: 'remote-video-1',
          trackKind: 'video',
        );
        final remoteAudioTrack = _FakeTrack(
          trackId: 'remote-audio-1',
          trackKind: 'audio',
        );
        final remoteMediaStream = _FakeMediaStream('remote-watch-1', [
          remoteVideoTrack,
          remoteAudioTrack,
        ]);
        viewerPeer.onAddStream?.call(remoteMediaStream);
        async.flushMicrotasks();

        expect(container.read(sessionViewProvider).watchingStreamId, 'watch-1');
        expect(container.read(streamViewerProvider).isActive, isTrue);
        expect(container.read(streamViewerProvider).hasVideo, isTrue);
        expect(viewerRenderer.srcObject, same(remoteMediaStream));
        expect(remoteAudioTrack.enabled, isTrue);
        expect(remoteAudioTrack.stopped, isFalse);

        // 3. Shallow sleep (<10s): BOTH publisher and viewer remain active with video attached.
        final power = container.read(appPowerModeProvider.notifier);
        power.updateWindowState(minimized: true);
        async.elapse(const Duration(seconds: 5));
        expect(container.read(appPowerModeProvider), AppPowerMode.shallowSleep);
        expect(container.read(streamPublisherProvider).isSharing, isTrue);
        expect(container.read(streamViewerProvider).isActive, isTrue);
        expect(viewerRenderer.srcObject, same(remoteMediaStream));
        expect(remoteAudioTrack.enabled, isTrue);
        expect(core.leftStreams, isEmpty);
        expect(core.stopShareCalls, 0);

        // 4. Deep sleep (>=10s): BOTH publisher and viewer stay connected!
        // Viewer detaches video rendering to save resources while audio stays live.
        async.elapse(const Duration(seconds: 5));
        async.flushMicrotasks();
        expect(container.read(appPowerModeProvider), AppPowerMode.deepSleep);
        expect(container.read(sessionViewProvider).watchingStreamId, 'watch-1');
        expect(container.read(streamViewerProvider).isActive, isTrue);
        expect(viewerPeer.closed, isFalse);
        expect(viewerRenderer.disposed, isFalse);
        expect(viewerRenderer.srcObject, isNull);
        expect(remoteAudioTrack.enabled, isTrue);
        expect(remoteAudioTrack.stopped, isFalse);
        expect(core.leftStreams, isEmpty);

        // Publisher MUST remain completely active and accept new viewers during deep sleep!
        expect(container.read(streamPublisherProvider).isSharing, isTrue);
        expect(core.stopShareCalls, 0);
        events.add(
          const CoreEvent.streamViewerJoinRequested(
            streamId: 'pub-1',
            viewerClid: 77,
          ),
        );
        async.flushMicrotasks();
        expect(
          core.joinResponses.any((r) => r.viewerClid == 77 && r.accept),
          isTrue,
        );

        // 5. Wake to foreground -> video rendering resumes on the same viewer connection.
        power.updateWindowState(minimized: false);
        async.flushMicrotasks();
        expect(container.read(appPowerModeProvider), AppPowerMode.foreground);
        expect(viewerRenderer.srcObject, same(remoteMediaStream));
        expect(remoteAudioTrack.enabled, isTrue);
        expect(viewerPeer.closed, isFalse);

        // 6. An offer arriving while already in deep sleep still connects for audio and
        // defers video rendering until returning to foreground.
        power.updateWindowState(minimized: true);
        async.elapse(defaultDeepSleepDelay);
        async.flushMicrotasks();
        expect(container.read(appPowerModeProvider), AppPowerMode.deepSleep);

        events.add(
          const CoreEvent.streamOffer(
            streamId: 'watch-1',
            sourceClientId: 2,
            sdp: 'v=0\r\nm=video 9 UDP/TLS/RTP/SAVPF 96\r\na=mid:0\r\na=sendonly\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\na=mid:1\r\na=sendonly\r\n',
          ),
        );
        async.flushMicrotasks();
        final reopenedPeer = webrtc.createdPeers.last;
        final reopenedRenderer = webrtc.createdRenderers.last;
        final bgAudioTrack = _FakeTrack(
          trackId: 'bg-audio-1',
          trackKind: 'audio',
        );
        final bgVideoTrack = _FakeTrack(
          trackId: 'bg-video-1',
          trackKind: 'video',
        );
        final bgStream = _FakeMediaStream('remote-watch-bg', [
          bgVideoTrack,
          bgAudioTrack,
        ]);
        reopenedPeer.onAddStream?.call(bgStream);
        async.flushMicrotasks();

        expect(container.read(streamViewerProvider).isActive, isTrue);
        expect(container.read(streamViewerProvider).hasVideo, isTrue);
        expect(reopenedRenderer.srcObject, isNull);
        expect(bgAudioTrack.enabled, isTrue);

        power.updateWindowState(minimized: false);
        async.flushMicrotasks();
        expect(reopenedRenderer.srcObject, same(bgStream));
      });
    });

    test('chat messages, unread badges, and Android foreground notification stay live in deep sleep', () {
      fakeAsync((async) {
        final events = StreamController<CoreEvent>.broadcast();
        addTearDown(events.close);
        final core = _PowerCoreSession(events);
        final androidService = _FakeAndroidSessionService();
        addTearDown(androidService.dispose);
        final container = ProviderContainer(
          overrides: [
            coreSessionProvider.overrideWithValue(core),
            androidSessionServiceProvider.overrideWithValue(androidService),
            preferencesStoreProvider.overrideWithValue(
              PreferencesStore.inMemory(
                preferences: const SessionPreferences(
                  nickname: 'Self',
                  locale: 'en',
                ),
              ),
            ),
          ],
        );
        addTearDown(container.dispose);

        container.read(sessionViewProvider);
        events.add(
          const CoreEvent.state(
            state: CoreSessionState.connected(clientId: 1, channelId: 5),
          ),
        );
        events.add(
          const CoreEvent.snapshot(
            channels: [
              ChannelView(id: 5, parentId: 0, name: 'Lobby', description: ''),
            ],
            clients: [
              ClientView(
                id: 1,
                nickname: 'Self',
                uid: 'self-uid',
                channelId: 5,
                inputMuted: false,
                outputMuted: false,
                away: false,
                awayMessage: '',
                isStreaming: false,
              ),
            ],
          ),
        );
        async.flushMicrotasks();

        final power = container.read(appPowerModeProvider.notifier);
        power.updateLifecycleState(AppLifecycleState.paused);
        async.elapse(defaultDeepSleepDelay);
        async.flushMicrotasks();
        expect(container.read(appPowerModeProvider), AppPowerMode.deepSleep);

        // Incoming channel message while in deep sleep updates messages + unreadScopes.
        events.add(
          const CoreEvent.textMessage(
            from: 'Alice',
            fromUid: 'alice-uid',
            fromId: 2,
            message: 'Ready up!',
            targetMode: 2,
            targetId: 5,
            peerUid: '',
            fromSelf: false,
            at: 1700000000000,
          ),
        );
        // Voice mute change while in deep sleep keeps Android foreground notification accurate.
        events.add(
          const CoreEvent.voice(
            state: CoreVoiceState(
              muted: true,
              deafened: false,
              away: false,
              pttMode: false,
              pttActive: false,
              inputReady: true,
              outputReady: true,
              testingMic: false,
            ),
          ),
        );
        async.flushMicrotasks();

        final view = container.read(sessionViewProvider);
        expect(view.messages.any((m) => m.text == 'Ready up!'), isTrue);
        expect(view.unreadScopes, contains(ChatScope.channel));
        expect(androidService.stopCalls, 0);
        expect(androidService.syncedStates.last.isMuted, isTrue);
        expect(androidService.syncedStates.last.title, contains('Lobby'));
      });
    });
  });

  group('Deep sleep UI pruning, cache eviction, context preservation, and hotkeys', () {
    testWidgets(
      'deep sleep unmounts workspace heavy subtrees, clears image and avatar caches, and restores tab and chat draft on wakeup',
      (tester) async {
        tester.view.physicalSize = const Size(1400, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final events = StreamController<CoreEvent>.broadcast();
        addTearDown(events.close);
        final core = _PowerCoreSession(events);
        final container = ProviderContainer(
          overrides: [
            coreSessionProvider.overrideWithValue(core),
            storePathProvider.overrideWithValue(
              '/tmp/flspeak-power-test/preferences.json',
            ),
            preferencesStoreProvider.overrideWithValue(
              PreferencesStore.inMemory(
                preferences: const SessionPreferences(
                  nickname: 'Self',
                  locale: 'zh',
                ),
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
              locale: const Locale('zh'),
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              builder: (context, child) =>
                  PrismRootScope(brightness: Brightness.light, child: child!),
              home: const WorkspaceShell(
                location: AppRoutes.workspace,
                child: WorkspacePage(),
              ),
            ),
          ),
        );

        await container
            .read(sessionViewProvider.notifier)
            .connect(id: 'srv-1', nickname: 'Self');
        events.add(
          const CoreEvent.snapshot(
            channels: [
              ChannelView(id: 5, parentId: 0, name: 'Lobby', description: ''),
              ChannelView(id: 6, parentId: 0, name: 'Raid', description: ''),
            ],
            clients: [
              ClientView(
                id: 1,
                nickname: 'Self',
                uid: 'self-uid',
                channelId: 5,
                inputMuted: false,
                outputMuted: false,
                away: false,
                awayMessage: '',
                isStreaming: false,
              ),
              ClientView(
                id: 2,
                nickname: 'Bob',
                uid: 'bob-uid',
                channelId: 5,
                inputMuted: false,
                outputMuted: false,
                away: false,
                awayMessage: '',
                isStreaming: false,
              ),
            ],
          ),
        );
        await tester.pumpAndSettle();

        // Workspace heavy subtrees are mounted in foreground.
        expect(find.byType(ChannelPanel), findsOneWidget);
        expect(find.byType(ChatPane), findsOneWidget);
        expect(find.byType(MembersPane), findsOneWidget);

        // Pre-populate avatar cache and verify fetch count.
        final bobAvatarBefore = await container.read(
          memberAvatarProvider('bob-uid').future,
        );
        expect(bobAvatarBefore, isNotNull);
        final fetchCallsBeforeSleep = core.fetchAvatarCalls;

        // Type an unsent chat draft and switch to channel 6 (keeping draft on channel 5).
        final textField = find.byType(EditableText).first;
        await tester.enterText(textField, 'unsent tactical note');
        await tester.pump();
        container
            .read(workspaceMainTabProvider.notifier)
            .select(WorkspaceMainTab.files);
        await tester.pumpAndSettle();

        // Enter shallowSleep -> subtrees still mounted (zero flicker on short switch).
        WindowChrome.isMinimized.value = true;
        await tester.pump();
        expect(container.read(appPowerModeProvider), AppPowerMode.shallowSleep);
        expect(find.byType(ChannelPanel), findsOneWidget);

        // Advance 10s -> deepSleep unmounts heavy workspace subtrees and clears avatar cache.
        await tester.pump(defaultDeepSleepDelay);
        await tester.pump();
        expect(container.read(appPowerModeProvider), AppPowerMode.deepSleep);
        expect(find.byType(ChannelPanel), findsNothing);
        expect(find.byType(ChatPane), findsNothing);
        expect(find.byType(MembersPane), findsNothing);

        // Wake up -> heavy subtrees remount, tab & chat draft survive, avatar reloads cleanly.
        WindowChrome.isMinimized.value = false;
        await tester.pumpAndSettle();
        expect(container.read(appPowerModeProvider), AppPowerMode.foreground);
        expect(find.byType(ChannelPanel), findsOneWidget);
        expect(find.byType(MembersPane), findsOneWidget);
        expect(
          container.read(workspaceMainTabProvider),
          WorkspaceMainTab.files,
        );

        // Switch back to chat tab -> unsent draft is intact!
        container
            .read(workspaceMainTabProvider.notifier)
            .select(WorkspaceMainTab.chat);
        await tester.pumpAndSettle();
        expect(find.byType(ChatPane), findsOneWidget);
        expect(find.text('unsent tactical note'), findsOneWidget);

        // Avatar cache was evicted during deep sleep so waking reloads from Rust disk cache.
        await container.read(memberAvatarProvider('bob-uid').future);
        expect(core.fetchAvatarCalls, greaterThan(fetchCallsBeforeSleep));
      },
    );

    testWidgets(
      'TsClientApp disables TickerMode, clears imageCache in deepSleep, and keeps global hotkeys live',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);

        const hotkeyChannel = MethodChannel('flspeak/global_hotkey');
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          hotkeyChannel,
          (call) async {
            if (call.method == 'syncBindings') {
              final bindings = (call.arguments as List<dynamic>)
                  .cast<Map<dynamic, dynamic>>();
              return <String, Object?>{
                for (final item in bindings)
                  item['id'] as String: <String, Object?>{
                    'ok': true,
                    'reason': 'registered',
                    'code': null,
                  },
              };
            }
            return true;
          },
        );
        addTearDown(() {
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            hotkeyChannel,
            null,
          );
        });

        final events = StreamController<CoreEvent>.broadcast();
        addTearDown(events.close);
        final core = _PowerCoreSession(events);
        final container = ProviderContainer(
          overrides: [
            coreSessionProvider.overrideWithValue(core),
            storePathProvider.overrideWithValue(
              '/tmp/flspeak-power-hotkey/preferences.json',
            ),
            startupUpdateCheckEnabledProvider.overrideWithValue(false),
            preferencesStoreProvider.overrideWithValue(
              PreferencesStore.inMemory(
                preferences: SessionPreferences(
                  nickname: 'Gamer',
                  locale: 'zh',
                  hotkeys: {
                    HotkeyAction.pushToTalk: HotkeyBinding(
                      keyId: LogicalKeyboardKey.keyV.keyId,
                    ),
                    HotkeyAction.toggleMic: HotkeyBinding(
                      keyId: LogicalKeyboardKey.keyM.keyId,
                    ),
                  },
                ),
              ),
            ),
          ],
        );
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const TsClientApp(),
          ),
        );
        events.add(
          const CoreEvent.state(
            state: CoreSessionState.connected(clientId: 1, channelId: 5),
          ),
        );
        events.add(
          const CoreEvent.voice(
            state: CoreVoiceState(
              muted: false,
              deafened: false,
              away: false,
              pttMode: true,
              pttActive: false,
              inputReady: true,
              outputReady: true,
              testingMic: false,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Populate PaintingBinding.instance.imageCache with a decoded image entry.
        await tester.runAsync(() async {
          final imageProvider = MemoryImage(_kTransparentPng);
          final completer = Completer<void>();
          final stream = imageProvider.resolve(ImageConfiguration.empty);
          late final ImageStreamListener listener;
          listener = ImageStreamListener((_, _) {
            if (!completer.isCompleted) completer.complete();
          });
          stream.addListener(listener);
          await completer.future;
          stream.removeListener(listener);
        });
        expect(PaintingBinding.instance.imageCache.currentSize, greaterThan(0));

        // Minimize -> shallowSleep immediately disables TickerMode.
        WindowChrome.isMinimized.value = true;
        await tester.pump();
        final navContext = container
            .read(rootNavigatorKeyProvider)
            .currentContext!;
        expect(TickerMode.valuesOf(navContext).enabled, isFalse);

        // Advance 10s -> deepSleep clears decoded imageCache.
        await tester.pump(defaultDeepSleepDelay);
        await tester.pump();
        expect(container.read(appPowerModeProvider), AppPowerMode.deepSleep);
        expect(PaintingBinding.instance.imageCache.currentSize, 0);

        // Native global hotkeys (Push-to-Talk + Toggle Mic) MUST remain live in deep sleep!
        Future<void> dispatchNativeHotkey(String method, String id) async {
          final data = const StandardMethodCodec().encodeMethodCall(
            MethodCall(method, <String, Object?>{'id': id}),
          );
          await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
            'flspeak/global_hotkey',
            data,
            (_) {},
          );
        }

        await dispatchNativeHotkey('onKeyDown', HotkeyAction.pushToTalk.wireId);
        await dispatchNativeHotkey('onKeyUp', HotkeyAction.pushToTalk.wireId);
        await dispatchNativeHotkey('onKeyDown', HotkeyAction.toggleMic.wireId);
        await tester.pump();

        expect(core.pttActiveCalls, [true, false]);
        expect(core.mutedCalls, [true]);

        // Restore window -> TickerMode re-enables immediately.
        WindowChrome.isMinimized.value = false;
        await tester.pump();
        expect(container.read(appPowerModeProvider), AppPowerMode.foreground);
        expect(TickerMode.valuesOf(navContext).enabled, isTrue);
      },
    );

    testWidgets(
      'desktop narrow window pushed WorkspacePage (forceCompact: false) prunes in deepSleep and keeps disconnect maybePop active',
      (tester) async {
        tester.view.physicalSize = const Size(600, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final events = StreamController<CoreEvent>.broadcast();
        addTearDown(events.close);
        final core = _PowerCoreSession(events);
        final container = ProviderContainer(
          overrides: [
            coreSessionProvider.overrideWithValue(core),
            storePathProvider.overrideWithValue(
              '/tmp/flspeak-power-narrow/preferences.json',
            ),
            preferencesStoreProvider.overrideWithValue(
              PreferencesStore.inMemory(
                preferences: const SessionPreferences(
                  nickname: 'Self',
                  locale: 'zh',
                ),
              ),
            ),
          ],
        );
        addTearDown(container.dispose);

        final navKey = GlobalKey<NavigatorState>();
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              navigatorKey: navKey,
              theme: buildAppTheme(Brightness.light),
              locale: const Locale('zh'),
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              builder: (context, child) =>
                  PrismRootScope(brightness: Brightness.light, child: child!),
              home: const WorkspaceShell(
                location: AppRoutes.workspace,
                // Matches desktop /workspace route where forceCompact is false.
                child: WorkspacePage(),
              ),
            ),
          ),
        );

        await container
            .read(sessionViewProvider.notifier)
            .connect(id: 'srv-1', nickname: 'Self');
        events.add(
          const CoreEvent.snapshot(
            channels: [
              ChannelView(id: 5, parentId: 0, name: 'Lobby', description: ''),
            ],
            clients: [
              ClientView(
                id: 1,
                nickname: 'Self',
                uid: 'self-uid',
                channelId: 5,
                inputMuted: false,
                outputMuted: false,
                away: false,
                awayMessage: '',
                isStreaming: false,
              ),
            ],
          ),
        );
        await tester.pumpAndSettle();

        // Tap the channel row in narrow desktop mode to push the secondary CardPageRoute.
        await tester.tap(find.text('Lobby'));
        await tester.pumpAndSettle();
        expect(navKey.currentState!.canPop(), isTrue);
        expect(find.byType(ChatPane), findsOneWidget);

        // Deep sleep must prune the pushed WorkspacePage even when forceCompact == false.
        WindowChrome.isMinimized.value = true;
        await tester.pump(defaultDeepSleepDelay);
        await tester.pump();
        expect(container.read(appPowerModeProvider), AppPowerMode.deepSleep);
        expect(find.byType(ChatPane), findsNothing);
        expect(navKey.currentState!.canPop(), isTrue);

        // Waking up restores ChatPane on the pushed route.
        WindowChrome.isMinimized.value = false;
        await tester.pumpAndSettle();
        expect(find.byType(ChatPane), findsOneWidget);

        // Enter deep sleep again and disconnect: compact disconnect listener must still pop the route.
        WindowChrome.isMinimized.value = true;
        await tester.pump(defaultDeepSleepDelay);
        await tester.pump();
        expect(find.byType(ChatPane), findsNothing);

        events.add(
          const CoreEvent.state(state: CoreSessionState.disconnected()),
        );
        await tester.pumpAndSettle();
        expect(navKey.currentState!.canPop(), isFalse);
      },
    );
  });
}
