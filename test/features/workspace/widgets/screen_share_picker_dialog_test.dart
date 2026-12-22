import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:material_ui/material_ui.dart'
    hide
        ButtonStyle,
        FilledButton,
        IconButton,
        OutlinedButton,
        Switch,
        TextButton;
import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import 'package:flspeak/core/models.dart';
import 'package:flspeak/core/platform/android_audio_permission.dart';
import 'package:flspeak/core/platform/android_session_service.dart';
import 'package:flspeak/core/providers.dart';
import 'package:flspeak/core/stream_publisher.dart';
import 'package:flspeak/core/stream_viewer.dart';
import 'package:flspeak/features/workspace/widgets/screen_share_picker_dialog.dart';
import 'package:flspeak/l10n/app_localizations.dart';
import 'package:flspeak/localization.dart';
import 'package:flspeak/theme/app_theme.dart';
import 'package:flspeak/widgets/prism.dart';

class _PickerCore extends Fake implements CoreSession {
  final startedShares =
      <({String name, bool audio, int bitrate, int viewerLimit})>[];

  @override
  Future<AccessView> access() async => const AccessView();

  @override
  Future<void> startScreenShare({
    required String name,
    required bool audio,
    required int bitrate,
    required int viewerLimit,
  }) async {
    startedShares.add((
      name: name,
      audio: audio,
      bitrate: bitrate,
      viewerLimit: viewerLimit,
    ));
  }

  @override
  Future<void> stopScreenShare() async {}
}

class _FakeRenderer extends RTCVideoRenderer {
  bool disposed = false;

  @override
  int? get textureId => disposed ? null : 11;

  @override
  bool get renderVideo => !disposed;

  @override
  set srcObject(MediaStream? stream) {}

  @override
  Future<void> initialize() async {}

  @override
  Future<void> dispose() async {
    if (disposed) return;
    disposed = true;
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
    : _videoTracks = [_FakeTrack(trackId: 'video-1', trackKind: 'video')],
      _audioTracks = [
        if (withAudio) _FakeTrack(trackId: 'audio-1', trackKind: 'audio'),
      ];

  final List<MediaStreamTrack> _videoTracks;
  final List<MediaStreamTrack> _audioTracks;

  @override
  String get id => 'picker-stream';

  @override
  Future<void> addTrack(
    MediaStreamTrack track, {
    bool addToNative = true,
  }) async {
    if (track.kind == 'audio') {
      _audioTracks.add(track);
    } else {
      _videoTracks.add(track);
    }
  }

  @override
  List<MediaStreamTrack> getVideoTracks() => _videoTracks;

  @override
  List<MediaStreamTrack> getAudioTracks() => _audioTracks;

  @override
  List<MediaStreamTrack> getTracks() => [..._videoTracks, ..._audioTracks];

  @override
  Future<void> dispose() async {}
}

class _FakeAndroidService implements AndroidSessionServiceGateway {
  _FakeAndroidService({required this.isSupported});

  @override
  final bool isSupported;

  @override
  Stream<AndroidSessionServiceAction> get actions => const Stream.empty();

  @override
  Future<bool> requestNotificationPermission() async => true;

  @override
  Future<bool> syncSession(AndroidSessionNotificationState state) async => true;

  @override
  Future<void> stopSession() async {}
}

class _FakeMicPermission implements MicrophonePermissionGateway {
  int requestCalls = 0;

  @override
  bool get enforcesRuntimePermission => true;

  @override
  Future<MicrophonePermissionStatus> request() async {
    requestCalls++;
    return MicrophonePermissionStatus.granted;
  }

  @override
  Future<bool> openSettings() async => true;
}

class _FakeBindings extends WebRtcBindings {
  _FakeBindings({
    required this.capabilities,
    List<DesktopCapturerSource>? sources,
    this.hostAudioTrack,
  }) : sources =
           sources ??
           [
             DesktopSourceEntry(
               id: 'screen:1',
               name: 'Display 1',
               type: SourceType.Screen,
             ),
             DesktopSourceEntry(
               id: 'window:42',
               name: 'Music Player',
               type: SourceType.Window,
             ),
           ];

  final ScreenAudioCapabilities capabilities;
  final List<DesktopCapturerSource> sources;
  final MediaStreamTrack? hostAudioTrack;
  int desktopSourceRequests = 0;
  int capturePermissionRequests = 0;
  Map<String, dynamic>? lastDisplayMediaConstraints;
  final List<({String sourceId, SourceType sourceType, String streamId})>
  hostAudioStartCalls = [];

  @override
  Future<ScreenAudioCapabilities> getScreenAudioCapabilities() async =>
      capabilities;

  @override
  Future<MediaStreamTrack?> startHostScreenAudioCapture({
    required String sourceId,
    required SourceType sourceType,
    required String streamId,
  }) async {
    hostAudioStartCalls.add((
      sourceId: sourceId,
      sourceType: sourceType,
      streamId: streamId,
    ));
    return hostAudioTrack;
  }

  @override
  Future<List<DesktopCapturerSource>> getDesktopSources({
    List<SourceType> types = const [SourceType.Screen, SourceType.Window],
    ThumbnailSize? thumbnailSize,
  }) async {
    desktopSourceRequests++;
    return sources;
  }

  @override
  Future<bool> requestCapturePermission() async {
    capturePermissionRequests++;
    return true;
  }

  @override
  Future<MediaStream> getDisplayMedia(
    Map<String, dynamic> mediaConstraints,
  ) async {
    lastDisplayMediaConstraints = mediaConstraints;
    final audioRequested =
        mediaConstraints['audio'] == true || mediaConstraints['audio'] is Map;
    return _FakeMediaStream(withAudio: audioRequested);
  }

  @override
  Future<RTCPeerConnection> createPeer(
    Map<String, dynamic> configuration, [
    Map<String, dynamic> constraints = const {},
  ]) => throw UnimplementedError();

  @override
  RTCVideoRenderer createVideoRenderer() => _FakeRenderer();

  @override
  Future<MediaStream> createMediaStream(String label) async =>
      _FakeMediaStream(withAudio: false);

  @override
  Future<RTCRtpCapabilities?> getVideoReceiverCapabilities() async => null;

  @override
  Future<void> setTrackVolume(double volume, MediaStreamTrack track) async {}
}

class _ConnectedSession extends SessionController {
  @override
  SessionView build() => const SessionView(
    state: CoreSessionState.connected(clientId: 1, channelId: 5),
    activeServerId: 'test',
    connectionEpoch: 1,
  );
}

class _PickerTrigger extends ConsumerWidget {
  const _PickerTrigger();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Center(
      child: FilledButton(
        key: const ValueKey('open-screen-share-picker'),
        onPressed: () => showScreenSharePickerAndStart(context, ref),
        child: const Text('Open'),
      ),
    );
  }
}

Future<ProviderContainer> _mountPickerHost(
  WidgetTester tester, {
  required _PickerCore core,
  required _FakeBindings bindings,
  _FakeMicPermission? micPermission,
  bool isAndroid = false,
  Locale locale = const Locale('zh'),
  Brightness brightness = Brightness.light,
  Size size = const Size(1000, 800),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final container = ProviderContainer(
    overrides: [
      coreSessionProvider.overrideWithValue(core),
      webRtcBindingsProvider.overrideWithValue(bindings),
      androidSessionServiceProvider.overrideWithValue(
        _FakeAndroidService(isSupported: isAndroid),
      ),
      microphonePermissionProvider.overrideWithValue(
        micPermission ?? _FakeMicPermission(),
      ),
      sessionViewProvider.overrideWith(_ConnectedSession.new),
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
        builder: (context, child) =>
            PrismRootScope(brightness: brightness, child: child!),
        home: const Scaffold(body: _PickerTrigger()),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

void main() {
  final zh = lookupAppLocalizations(const Locale('zh'));
  final en = lookupAppLocalizations(const Locale('en'));
  testWidgets('unsupported platform hides audio switch and shares video only', (
    tester,
  ) async {
    final core = _PickerCore();
    final bindings = _FakeBindings(
      capabilities: ScreenAudioCapabilities.unsupported,
    );
    await _mountPickerHost(tester, core: core, bindings: bindings);

    await tester.tap(find.byKey(const ValueKey('open-screen-share-picker')));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('screen-share-audio-section')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('screen-share-audio-toggle')),
      findsNothing,
    );
    expect(find.byType(Tooltip), findsNothing);

    await tester.tap(find.byKey(const ValueKey('screen-share-confirm-start')));
    await tester.pumpAndSettle();

    expect(core.startedShares, hasLength(1));
    expect(core.startedShares.single.audio, isFalse);
    expect(bindings.lastDisplayMediaConstraints?['audio'], isFalse);
  });

  testWidgets(
    'desktop platform with screen and window audio defaults toggle ON and threads sourceType',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      final core = _PickerCore();
      final bindings = _FakeBindings(
        capabilities: const ScreenAudioCapabilities(
          screenAudioSupported: true,
          screenAudioExcludesSelf: true,
          windowAudioSupported: true,
          windowAudioExcludesSelf: true,
          backend: 'wasapi_process_loopback',
        ),
      );
      await _mountPickerHost(
        tester,
        core: core,
        bindings: bindings,
        brightness: Brightness.dark,
      );

      await tester.tap(find.byKey(const ValueKey('open-screen-share-picker')));
      await tester.pumpAndSettle();

      final toggleFinder = find.byKey(
        const ValueKey('screen-share-audio-toggle'),
      );
      expect(toggleFinder, findsOneWidget);
      expect(find.byType(Tooltip), findsNothing);

      var audioSwitch = tester.widget<Switch>(toggleFinder);
      expect(audioSwitch.value, isTrue);
      expect(audioSwitch.onChanged, isNotNull);
      expect(find.text(zh.streamPickerAudioScopeSystem), findsOneWidget);

      // Switch to Window tab: stays enabled and updates scope text.
      await tester.tap(find.text(zh.streamPickerWindows));
      await tester.pumpAndSettle();

      audioSwitch = tester.widget<Switch>(toggleFinder);
      expect(audioSwitch.value, isTrue);
      expect(audioSwitch.onChanged, isNotNull);
      expect(find.text(zh.streamPickerAudioScopeWindow), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey('screen-share-confirm-start')),
      );
      await tester.pumpAndSettle();

      expect(core.startedShares, hasLength(1));
      expect(core.startedShares.single.name, 'Music Player');
      expect(core.startedShares.single.audio, isTrue);
      expect(
        (bindings.lastDisplayMediaConstraints?['audio']
            as Map<String, dynamic>?)?['sourceType'],
        'window',
      );
    },
  );

  testWidgets(
    'toggling audio switch off on supported desktop shares video only',
    (tester) async {
      final core = _PickerCore();
      final bindings = _FakeBindings(
        capabilities: const ScreenAudioCapabilities(
          screenAudioSupported: true,
          screenAudioExcludesSelf: true,
          windowAudioSupported: true,
          windowAudioExcludesSelf: true,
          backend: 'wasapi_process_loopback',
        ),
      );
      await _mountPickerHost(
        tester,
        core: core,
        bindings: bindings,
        locale: const Locale('en'),
      );

      await tester.tap(find.byKey(const ValueKey('open-screen-share-picker')));
      await tester.pumpAndSettle();

      expect(find.text(en.streamPickerAudioScopeSystem), findsOneWidget);
      final toggleFinder = find.byKey(
        const ValueKey('screen-share-audio-toggle'),
      );
      await tester.tap(toggleFinder);
      await tester.pumpAndSettle();

      expect(tester.widget<Switch>(toggleFinder).value, isFalse);

      await tester.tap(
        find.byKey(const ValueKey('screen-share-confirm-start')),
      );
      await tester.pumpAndSettle();

      expect(core.startedShares.single.audio, isFalse);
      expect(bindings.lastDisplayMediaConstraints?['audio'], isFalse);
    },
  );

  testWidgets(
    'desktop Wayland disables window audio switch with session reason and restores screen audio',
    (tester) async {
      final core = _PickerCore();
      final bindings = _FakeBindings(
        capabilities: const ScreenAudioCapabilities(
          screenAudioSupported: true,
          screenAudioExcludesSelf: true,
          windowAudioSupported: false,
          windowAudioExcludesSelf: false,
          windowUnsupportedReason: 'wayland_portal',
          backend: 'pipewire',
        ),
      );
      await _mountPickerHost(tester, core: core, bindings: bindings);

      await tester.tap(find.byKey(const ValueKey('open-screen-share-picker')));
      await tester.pumpAndSettle();

      final toggleFinder = find.byKey(
        const ValueKey('screen-share-audio-toggle'),
      );
      expect(tester.widget<Switch>(toggleFinder).value, isTrue);
      expect(tester.widget<Switch>(toggleFinder).onChanged, isNotNull);

      await tester.tap(find.text(zh.streamPickerWindows));
      await tester.pumpAndSettle();

      final disabledSwitch = tester.widget<Switch>(toggleFinder);
      expect(disabledSwitch.value, isFalse);
      expect(disabledSwitch.onChanged, isNull);
      expect(
        find.text(zh.streamPickerWindowAudioUnsupportedSession),
        findsOneWidget,
      );

      // Switching back to screen re-enables and restores default ON.
      await tester.tap(find.text(zh.streamPickerScreens));
      await tester.pumpAndSettle();
      expect(tester.widget<Switch>(toggleFinder).value, isTrue);
      expect(tester.widget<Switch>(toggleFinder).onChanged, isNotNull);

      // Switch back to window and confirm -> submits video-only.
      await tester.tap(find.text(zh.streamPickerWindows));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('screen-share-confirm-start')),
      );
      await tester.pumpAndSettle();

      expect(core.startedShares.single.audio, isFalse);
      expect(bindings.lastDisplayMediaConstraints?['audio'], isFalse);
    },
  );

  testWidgets(
    'desktop without self-exclusion shows echo scope note and disables unsupported window audio',
    (tester) async {
      final core = _PickerCore();
      final bindings = _FakeBindings(
        capabilities: const ScreenAudioCapabilities(
          screenAudioSupported: true,
          screenAudioExcludesSelf: false,
          windowAudioSupported: false,
          windowAudioExcludesSelf: false,
          windowUnsupportedReason: 'os_version_too_old',
          backend: 'wasapi_system_loopback',
        ),
      );
      await _mountPickerHost(tester, core: core, bindings: bindings);

      await tester.tap(find.byKey(const ValueKey('open-screen-share-picker')));
      await tester.pumpAndSettle();

      expect(
        find.text(zh.streamPickerAudioScopeSystemWithEcho),
        findsOneWidget,
      );

      await tester.tap(find.text(zh.streamPickerWindows));
      await tester.pumpAndSettle();

      final toggleFinder = find.byKey(
        const ValueKey('screen-share-audio-toggle'),
      );
      expect(tester.widget<Switch>(toggleFinder).value, isFalse);
      expect(tester.widget<Switch>(toggleFinder).onChanged, isNull);
      expect(
        find.text(zh.streamPickerWindowAudioUnsupportedSystem),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'macOS picker starts video with audio:false and attaches host ScreenCaptureKit window audio',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      final core = _PickerCore();
      final bindings = _FakeBindings(
        capabilities: const ScreenAudioCapabilities(
          screenAudioSupported: true,
          screenAudioExcludesSelf: true,
          windowAudioSupported: true,
          windowAudioExcludesSelf: true,
          backend: 'screencapturekit',
        ),
        hostAudioTrack: _FakeTrack(
          trackId: 'mac-win-audio',
          trackKind: 'audio',
        ),
      );
      await _mountPickerHost(tester, core: core, bindings: bindings);

      await tester.tap(find.byKey(const ValueKey('open-screen-share-picker')));
      await tester.pumpAndSettle();

      await tester.tap(find.text(zh.streamPickerWindows));
      await tester.pumpAndSettle();
      expect(find.text(zh.streamPickerAudioScopeWindow), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey('screen-share-confirm-start')),
      );
      await tester.pumpAndSettle();

      expect(bindings.lastDisplayMediaConstraints?['audio'], isFalse);
      expect(bindings.hostAudioStartCalls, [
        (
          sourceId: 'window:42',
          sourceType: SourceType.Window,
          streamId: 'picker-stream',
        ),
      ]);
      expect(core.startedShares.single.audio, isTrue);
    },
  );

  testWidgets(
    'Android bypasses picker sheet directly to video-only share with no audio toggle',
    (tester) async {
      final core = _PickerCore();
      final micPerm = _FakeMicPermission();
      final bindings = _FakeBindings(
        capabilities: ScreenAudioCapabilities.unsupported,
      );
      await _mountPickerHost(
        tester,
        core: core,
        bindings: bindings,
        micPermission: micPerm,
        isAndroid: true,
        size: const Size(390, 844),
      );

      await tester.tap(find.byKey(const ValueKey('open-screen-share-picker')));
      await tester.pumpAndSettle();

      expect(find.byType(ScreenSharePickerSheet), findsNothing);
      expect(
        find.byKey(const ValueKey('screen-share-audio-toggle')),
        findsNothing,
      );
      expect(bindings.desktopSourceRequests, 0);
      expect(bindings.capturePermissionRequests, 1);
      expect(micPerm.requestCalls, 0);
      expect(bindings.lastDisplayMediaConstraints, {
        'video': {'frameRate': 30},
        'audio': false,
      });
      expect(core.startedShares, hasLength(1));
      expect(core.startedShares.single.audio, isFalse);
    },
  );
}
