import 'dart:async';

import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:material_ui/material_ui.dart'
    hide
        ButtonStyle,
        FilledButton,
        IconButton,
        OutlinedButton,
        Switch,
        TextButton,
        TextField;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import 'package:flspeak/core/models.dart';
import 'package:flspeak/core/notices.dart';
import 'package:flspeak/core/platform/android_session_service.dart';
import 'package:flspeak/core/preferences.dart';
import 'package:flspeak/core/providers.dart';
import 'package:flspeak/core/stream_publisher.dart';
import 'package:flspeak/core/stream_viewer.dart';
import 'package:flspeak/l10n/app_localizations.dart';
import 'package:flspeak/localization.dart';
import 'package:flspeak/theme/app_theme.dart';
import 'package:flspeak/features/workspace/widgets/channel_pane.dart';
import 'package:flspeak/features/workspace/widgets/chat_pane.dart';
import 'package:flspeak/features/workspace/widgets/chat_scope_picker.dart';
import 'package:flspeak/features/workspace/widgets/member_avatar.dart';
import 'package:flspeak/features/workspace/widgets/screen_share_picker_dialog.dart';
import 'package:flspeak/features/workspace/workspace_page.dart';
import 'package:flspeak/features/workspace/workspace_shell.dart';
import 'package:flspeak/features/workspace/workspace_state.dart';
import 'package:flspeak/widgets/ai_aura.dart';
import 'package:flspeak/widgets/app_navigation_sidebar.dart';
import 'package:flspeak/widgets/glyph_segmented_control.dart';
import 'package:flspeak/widgets/monogram.dart';
import 'package:flspeak/widgets/prism.dart';
import 'package:flspeak/widgets/remote_image.dart';
import 'package:flspeak/widgets/scaffold/scaffold.dart' as app_scaffold;

import '../../support/fake_android_app_lifecycle.dart';

final _zh = lookupAppLocalizations(const Locale('zh'));

class _Core extends Fake implements CoreSession {
  final joined = <({String streamId, int sourceClid})>[];
  final left = <String>[];
  final startedShares =
      <({String name, bool audio, int bitrate, int viewerLimit})>[];
  int stoppedShares = 0;

  @override
  Future<AccessView> access() async => const AccessView();

  @override
  Future<void> queryPeerIdentity({required int targetClid}) async {}

  @override
  Future<void> fetchBotCommands({
    required int targetClid,
    required String targetUid,
  }) async {}

  @override
  Future<void> joinStream({
    required String streamId,
    required int sourceClid,
  }) async {
    joined.add((streamId: streamId, sourceClid: sourceClid));
  }

  @override
  Future<void> leaveStream({required String streamId}) async {
    left.add(streamId);
  }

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
  }) async {
    startedShares.add((
      name: name,
      audio: audio,
      bitrate: bitrate,
      viewerLimit: viewerLimit,
    ));
  }

  @override
  Future<void> stopScreenShare() async {
    stoppedShares++;
  }

  @override
  Future<void> respondStreamJoinRequest({
    required int viewerClid,
    required bool accept,
    required String offerSdp,
  }) async {}

  @override
  Future<Uint8List> fetchAvatar({required String uid}) async => Uint8List(0);

  @override
  Future<List<ChannelFileView>> listFiles({
    required int channelId,
    required String path,
    String? password,
  }) async => const [];
}

class _FakeWidgetRenderer extends RTCVideoRenderer {
  bool disposed = false;
  MediaStream? attached;

  @override
  int? get textureId => disposed ? null : 7;

  @override
  bool get renderVideo => !disposed && attached != null;

  @override
  MediaStream? get srcObject => attached;

  @override
  set srcObject(MediaStream? stream) {
    attached = stream;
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
    attached = null;
    await super.dispose();
  }
}

class _FakeWidgetTransceiver extends Fake implements RTCRtpTransceiver {
  @override
  String get mid => '0';

  @override
  Future<void> setCodecPreferences(List<RTCRtpCodecCapability> codecs) async {}
}

class _FakeWidgetPeer extends Fake implements RTCPeerConnection {
  bool closed = false;
  bool disposed = false;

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
  Future<RTCRtpTransceiver> addTransceiver({
    MediaStreamTrack? track,
    RTCRtpMediaType? kind,
    RTCRtpTransceiverInit? init,
  }) async => _FakeWidgetTransceiver();

  @override
  Future<void> setRemoteDescription(RTCSessionDescription description) async {}

  @override
  Future<RTCSessionDescription> createAnswer([
    Map<String, dynamic>? constraints,
  ]) async => RTCSessionDescription(
    'v=0\r\nm=video 9 UDP/TLS/RTP/SAVPF 96\r\na=mid:0\r\na=rtpmap:96 VP8/90000\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\na=mid:1\r\na=rtpmap:111 opus/48000/2\r\n',
    'answer',
  );

  @override
  Future<void> setLocalDescription(RTCSessionDescription description) async {}

  @override
  Future<void> close() async {
    closed = true;
  }

  @override
  Future<void> dispose() async {
    disposed = true;
  }
}

class _FakeWidgetVideoTrack extends Fake implements MediaStreamTrack {
  @override
  StreamTrackCallback? onEnded;

  @override
  String? get id => 'widget-video-track';

  @override
  String? get kind => 'video';

  @override
  Future<void> applyConstraints([Map<String, dynamic>? constraints]) async {}

  @override
  Future<void> stop() async {}
}

class _FakeWidgetMediaStream extends Fake implements MediaStream {
  final _videoTrack = _FakeWidgetVideoTrack();

  @override
  String get id => 'widget-stream';

  @override
  List<MediaStreamTrack> getAudioTracks() => const [];

  @override
  List<MediaStreamTrack> getVideoTracks() => [_videoTrack];

  @override
  List<MediaStreamTrack> getTracks() => [_videoTrack];

  @override
  Future<void> dispose() async {}
}

class _FakeAndroidSessionService implements AndroidSessionServiceGateway {
  @override
  bool get isSupported => true;

  final syncedStates = <AndroidSessionNotificationState>[];
  int stopCalls = 0;

  @override
  Stream<AndroidSessionServiceAction> get actions => const Stream.empty();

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
}

class _FakeWidgetWebRtcBindings extends WebRtcBindings {
  final renderers = <_FakeWidgetRenderer>[];
  final peers = <_FakeWidgetPeer>[];
  bool failDesktopSources = false;
  bool capturePermissionGranted = true;
  int desktopSourceRequests = 0;
  int capturePermissionRequests = 0;
  Map<String, dynamic>? lastDisplayMediaConstraints;

  @override
  Future<List<DesktopCapturerSource>> getDesktopSources({
    List<SourceType> types = const [SourceType.Screen, SourceType.Window],
    ThumbnailSize? thumbnailSize,
  }) async {
    desktopSourceRequests++;
    if (failDesktopSources) {
      throw StateError('desktop source enumeration failed');
    }
    return [
      DesktopSourceEntry(
        id: 'screen:1',
        name: 'Display 1',
        type: SourceType.Screen,
      ),
    ];
  }

  @override
  Future<bool> requestCapturePermission() async {
    capturePermissionRequests++;
    return capturePermissionGranted;
  }

  @override
  Future<MediaStream> getDisplayMedia(
    Map<String, dynamic> mediaConstraints,
  ) async {
    lastDisplayMediaConstraints = mediaConstraints;
    return _FakeWidgetMediaStream();
  }

  @override
  Future<RTCPeerConnection> createPeer(
    Map<String, dynamic> configuration, [
    Map<String, dynamic> constraints = const {},
  ]) async {
    final peer = _FakeWidgetPeer();
    peers.add(peer);
    return peer;
  }

  @override
  RTCVideoRenderer createVideoRenderer() {
    final renderer = _FakeWidgetRenderer();
    renderers.add(renderer);
    return renderer;
  }

  @override
  Future<MediaStream> createMediaStream(String label) async =>
      _FakeWidgetMediaStream();

  @override
  Future<RTCRtpCapabilities?> getVideoReceiverCapabilities() async => null;

  @override
  Future<void> setTrackVolume(double volume, MediaStreamTrack track) async {}
}

class _Session extends SessionController {
  _Session({this.screenShareSupported = true});

  final bool screenShareSupported;

  @override
  SessionView build() => SessionView(
    state: CoreSessionState.connected(
      clientId: 1,
      channelId: 5,
      screenShareSupported: screenShareSupported,
    ),
    activeServerId: 'test',
    connectionEpoch: 1,
    channels: const [
      ChannelView(
        id: 5,
        parentId: 0,
        name: 'Lounge',
        description: '',
        order: 0,
      ),
      ChannelView(
        id: 6,
        parentId: 0,
        name: 'Studio',
        description: '',
        order: 0,
      ),
    ],
    clients: const [
      ClientView(id: 1, nickname: 'Me', uid: 'uid-me', channelId: 5),
      ClientView(id: 2, nickname: 'Alice', uid: 'uid-alice', channelId: 5),
    ],
  );

  void publishStreams(List<StreamView> streams, {String? watching}) {
    state = state.copyWith(streams: streams, watchingStreamId: watching);
  }

  void publishMessages(List<ChatMessage> messages) {
    state = state.copyWith(messages: messages);
  }

  void publishView(SessionView next) {
    state = next;
  }
}

class _ConnectingSession extends _Session {
  @override
  SessionView build() => const SessionView(
    state: CoreSessionState.connecting(),
    activeServerId: 'test',
    connectionEpoch: 0,
  );
}

class _ActiveStreamPublisher extends StreamPublisherController {
  @override
  StreamPublisherState build() => const StreamPublisherState(isSharing: true);
}

Future<ProviderContainer> _mount(
  WidgetTester tester, {
  Size size = const Size(1000, 800),
  _Core? core,
  _FakeWidgetWebRtcBindings? bindings,
  bool screenShareSupported = true,
  bool initiallySharing = false,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final container = ProviderContainer(
    overrides: [
      coreSessionProvider.overrideWithValue(core ?? _Core()),
      androidAppLifecycleProvider.overrideWithValue(FakeAndroidAppLifecycle()),
      if (bindings != null) webRtcBindingsProvider.overrideWithValue(bindings),
      sessionViewProvider.overrideWith(
        () => _Session(screenShareSupported: screenShareSupported),
      ),
      if (initiallySharing)
        streamPublisherProvider.overrideWith(_ActiveStreamPublisher.new),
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
        home: const Scaffold(body: WorkspacePage()),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

Future<ProviderContainer> _mountChannelPanel(
  WidgetTester tester, {
  required _Core core,
  required _FakeWidgetWebRtcBindings bindings,
  AndroidSessionServiceGateway? androidService,
  PreferencesStore? prefsStore,
  bool screenShareSupported = true,
  bool initiallySharing = false,
}) async {
  tester.view.physicalSize = const Size(1000, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final container = ProviderContainer(
    overrides: [
      coreSessionProvider.overrideWithValue(core),
      webRtcBindingsProvider.overrideWithValue(bindings),
      if (androidService != null)
        androidSessionServiceProvider.overrideWithValue(androidService),
      if (prefsStore != null)
        preferencesStoreProvider.overrideWithValue(prefsStore),
      sessionViewProvider.overrideWith(
        () => _Session(screenShareSupported: screenShareSupported),
      ),
      if (initiallySharing)
        streamPublisherProvider.overrideWith(_ActiveStreamPublisher.new),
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
        home: const Scaffold(body: SizedBox(width: 288, child: ChannelPanel())),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

void main() {
  testWidgets(
    'channel switch cross-fades and the exiting input area cannot receive focus or taps',
    (tester) async {
      final container = await _mount(tester);
      final field = find.descendant(
        of: find.byType(ChatPane),
        matching: find.byType(TextField),
      );
      await tester.tap(field);
      await tester.pump();
      final input = tester.widget<EditableText>(
        find.descendant(of: field, matching: find.byType(EditableText)),
      );
      expect(input.focusNode.hasFocus, isTrue);
      container
          .read(selectedChannelProvider.notifier)
          .select(6, serverId: 'test');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(find.byType(ChatPane, skipOffstage: false), findsNWidgets(2));
      final outgoing = find.byWidgetPredicate(
        (widget) => widget is ChatPane && widget.channelName == 'Lounge',
        skipOffstage: false,
      );
      expect(
        find.ancestor(
          of: outgoing,
          matching: find.byWidgetPredicate(
            (widget) => widget is IgnorePointer && widget.ignoring,
          ),
        ),
        findsWidgets,
      );
      expect(input.focusNode.hasFocus, isFalse);
      await tester.pumpAndSettle();
      expect(find.byType(ChatPane), findsOneWidget);
      expect(
        tester.widget<ChatPane>(find.byType(ChatPane)).channelName,
        'Studio',
      );
    },
  );

  testWidgets(
    'shows the screen share entry and supports watching, mute toggling, and closing',
    (tester) async {
      final core = _Core();
      final bindings = _FakeWidgetWebRtcBindings();
      final container = await _mount(tester, core: core, bindings: bindings);

      const stream = StreamView(
        id: 'stream-1',
        clientId: 2,
        name: 'Alice Screen',
        hasAudio: true,
      );
      (container.read(sessionViewProvider.notifier) as _Session).publishStreams(
        [stream],
      );
      await tester.pump();

      // Top banner and member row indicator are both shown.
      expect(
        find.byKey(const ValueKey('stream-banner-stream-1')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('member-stream-2')), findsOneWidget);
      // Remote stream banner reuses compact icon button and does not use big button.
      expect(find.byType(FilledButton), findsNothing);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('stream-banner-stream-1')),
          matching: find.byType(IconButton),
        ),
        findsOneWidget,
      );
      // When no video is expanded, resize handle is not shown.
      expect(
        find.byKey(const ValueKey('stream-viewer-resize-handle')),
        findsNothing,
      );

      // Click watch button in top banner -> triggers JoinStream.
      await tester.tap(find.byKey(const ValueKey('stream-watch-stream-1')));
      await tester.pump();
      expect(core.joined, [(streamId: 'stream-1', sourceClid: 2)]);
      expect(find.byKey(const ValueKey('stream-viewer-stage')), findsOneWidget);
      // Resize handle appears at the bottom of the expanded screen share section.
      expect(
        find.byKey(const ValueKey('stream-viewer-resize-handle')),
        findsOneWidget,
      );

      // Drag handle downwards to resize video area towards the bottom.
      await tester.drag(
        find.byKey(const ValueKey('stream-viewer-resize-handle')),
        const Offset(0, 300),
      );
      await tester.pump(const Duration(milliseconds: 200));
      expect(container.read(preferencesProvider).streamViewerHeight, isNotNull);
      expect(
        container.read(preferencesProvider).streamViewerHeight!,
        greaterThan(250.0),
      );

      // Verify stage card is not clipped when pulled towards the bottom:
      // the card container's bottom edge plus bottom padding must remain above the resize handle.
      final stageRect = tester.getRect(
        find.byKey(const ValueKey('stream-viewer-stage')),
      );
      final handleRect = tester.getRect(
        find.byKey(const ValueKey('stream-viewer-resize-handle')),
      );
      expect(handleRect.top, greaterThanOrEqualTo(stageRect.bottom + 6.0));

      // Double-tap handle to reset height to default adaptive calculation.
      await tester.tap(
        find.byKey(const ValueKey('stream-viewer-resize-handle')),
      );
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(
        find.byKey(const ValueKey('stream-viewer-resize-handle')),
      );
      await tester.pump(const Duration(milliseconds: 200));
      expect(container.read(preferencesProvider).streamViewerHeight, isNull);

      // Receive Offer and attach remote stream -> renders RTCVideoView.
      await container
          .read(streamViewerProvider.notifier)
          .handleOffer(
            streamId: 'stream-1',
            sourceClientId: 2,
            sdp: 'v=0\r\nm=video 9 UDP/TLS/RTP/SAVPF 96\r\na=mid:0\r\na=rtpmap:96 VP8/90000\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\na=mid:1\r\na=rtpmap:111 opus/48000/2\r\n',
          );
      bindings.peers.single.onAddStream?.call(_FakeWidgetMediaStream());
      await tester.pump();

      expect(find.byType(RTCVideoView), findsOneWidget);
      expect(container.read(streamViewerProvider).isMuted, isFalse);

      // Toggle mute button.
      await tester.tap(find.byKey(const ValueKey('stream-mute-toggle')));
      await tester.pump();
      expect(container.read(streamViewerProvider).isMuted, isTrue);

      // Enter fullscreen -> opens full-window stage with floating bottom bar.
      await tester.tap(find.byKey(const ValueKey('stream-fullscreen-toggle')));
      await tester.pump();
      await tester.pump();
      expect(container.read(streamViewerProvider).isFullScreen, isTrue);
      expect(
        find.byKey(const ValueKey('stream-fullscreen-stage')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('stream-fullscreen-controls')),
        findsOneWidget,
      );

      // Exit fullscreen via floating bottom bar button.
      await tester.tap(
        find.byKey(const ValueKey('stream-fullscreen-exit-button')),
      );
      await tester.pump();
      await tester.pump();
      expect(container.read(streamViewerProvider).isFullScreen, isFalse);
      expect(
        find.byKey(const ValueKey('stream-fullscreen-stage')),
        findsNothing,
      );

      // Click close button -> leaves stream and disposes renderer & peer.
      await tester.tap(find.byKey(const ValueKey('stream-close-button')));
      await tester.pump();

      expect(
        find.byKey(const ValueKey('stream-viewer-resize-handle')),
        findsNothing,
      );
      expect(core.left, ['stream-1']);
      expect(find.byType(RTCVideoView), findsNothing);
      expect(bindings.renderers.single.disposed, isTrue);
      expect(bindings.peers.single.closed, isTrue);
      expect(bindings.peers.single.disposed, isTrue);
    },
  );

  testWidgets('viewer negotiation timeout is reported through NoticeCenter', (
    tester,
  ) async {
    final core = _Core();
    final bindings = _FakeWidgetWebRtcBindings();
    final container = await _mount(tester, core: core, bindings: bindings);

    const stream = StreamView(
      id: 'stream-1',
      clientId: 2,
      name: 'Alice Screen',
      hasAudio: true,
    );
    (container.read(sessionViewProvider.notifier) as _Session).publishStreams([
      stream,
    ]);
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('stream-watch-stream-1')));
    await tester.pump();

    await container
        .read(streamViewerProvider.notifier)
        .handleOffer(
          streamId: 'stream-1',
          sourceClientId: 2,
          sdp: 'v=0\r\nm=video 9 UDP/TLS/RTP/SAVPF 96\r\na=mid:0\r\na=rtpmap:96 VP8/90000\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\na=mid:1\r\na=rtpmap:111 opus/48000/2\r\n',
        );
    await tester.pump(
      defaultStreamNegotiationTimeout + const Duration(seconds: 1),
    );

    final notices = container.read(noticeCenterProvider);
    expect(notices, hasLength(1));
    expect(notices.single.message, _zh.streamNegotiationFailed);
    expect(notices.single.tone, NoticeTone.error);
    expect(container.read(streamViewerProvider).endNotice, isNull);
    expect(core.left, ['stream-1']);
  });

  testWidgets(
    'multiple concurrent screen shares reuse one banner and switch smoothly between shares',
    (tester) async {
      final core = _Core();
      final bindings = _FakeWidgetWebRtcBindings();
      final container = await _mount(tester, core: core, bindings: bindings);

      const stream1 = StreamView(
        id: 'stream-1',
        clientId: 2,
        name: 'Alice Screen',
        hasAudio: true,
      );
      const stream2 = StreamView(
        id: 'stream-2',
        clientId: 3,
        name: 'Bob Screen',
        hasAudio: true,
      );
      (container.read(sessionViewProvider.notifier) as _Session).publishStreams(
        [stream1, stream2],
      );
      await tester.pump();

      // Both remote screen shares are rendered as banners using compact icon buttons.
      expect(
        find.byKey(const ValueKey('stream-banner-stream-1')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('stream-banner-stream-2')),
        findsOneWidget,
      );
      expect(find.byType(FilledButton), findsNothing);

      // Watch Alice's screen.
      await tester.tap(find.byKey(const ValueKey('stream-watch-stream-1')));
      await tester.pump();
      expect(core.joined, [(streamId: 'stream-1', sourceClid: 2)]);
      expect(find.byKey(const ValueKey('stream-viewer-stage')), findsOneWidget);
      // Bob's screen share remains available as a collapsed banner.
      expect(
        find.byKey(const ValueKey('stream-banner-stream-2')),
        findsOneWidget,
      );

      // Switch to watch Bob's screen.
      await tester.tap(find.byKey(const ValueKey('stream-watch-stream-2')));
      await tester.pump();
      expect(core.left, ['stream-1']);
      expect(core.joined, [
        (streamId: 'stream-1', sourceClid: 2),
        (streamId: 'stream-2', sourceClid: 3),
      ]);
      // Alice's screen share becomes a collapsed banner while Bob's is watching.
      expect(
        find.byKey(const ValueKey('stream-banner-stream-1')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('stream-viewer-stage')), findsOneWidget);
    },
  );

  testWidgets(
    'publisher bar shows the current source and local preview toggle and can stop sharing through the controller',
    (tester) async {
      final core = _Core();
      final bindings = _FakeWidgetWebRtcBindings();
      final container = await _mount(tester, core: core, bindings: bindings);

      final started = await container
          .read(sessionViewProvider.notifier)
          .startScreenShare(sourceId: 'screen:1', sourceName: 'Display 1');
      expect(started, isTrue);
      container
          .read(streamPublisherProvider.notifier)
          .handlePublished(streamId: 'pub-1');
      await tester.pump();

      expect(
        find.byKey(const ValueKey('stream-publisher-banner')),
        findsOneWidget,
      );
      expect(find.textContaining('Display 1'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('stream-publisher-viewer-count')),
        findsOneWidget,
      );
      final viewerCount = find.byKey(
        const ValueKey('stream-publisher-viewer-count'),
      );
      expect(
        find.descendant(of: viewerCount, matching: find.textContaining('0')),
        findsOneWidget,
      );

      // Toggle local preview stage.
      await tester.tap(
        find.byKey(const ValueKey('stream-publisher-preview-toggle')),
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey('stream-publisher-preview-stage')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('stream-viewer-resize-handle')),
        findsOneWidget,
      );

      // Drag handle downwards towards the bottom of the window.
      await tester.drag(
        find.byKey(const ValueKey('stream-viewer-resize-handle')),
        const Offset(0, 300),
      );
      await tester.pump(const Duration(milliseconds: 200));

      // The publisher banner card container must not be truncated / clipped at the bottom.
      final publisherCardRect = tester.getRect(
        find.byKey(const ValueKey('stream-publisher-banner')),
      );
      final publisherHandleRect = tester.getRect(
        find.byKey(const ValueKey('stream-viewer-resize-handle')),
      );
      expect(
        publisherHandleRect.top,
        greaterThanOrEqualTo(publisherCardRect.bottom + 6.0),
      );

      // Stop sharing via session controller.
      await container.read(sessionViewProvider.notifier).stopScreenShare();
      await tester.pump();
      expect(core.stoppedShares, 1);
      expect(
        find.byKey(const ValueKey('stream-publisher-banner')),
        findsNothing,
      );
    },
  );

  testWidgets(
    'expanding the local preview in a short window with other share banners does not overflow vertically',
    (tester) async {
      final core = _Core();
      final bindings = _FakeWidgetWebRtcBindings();
      final container = await _mount(
        tester,
        size: const Size(900, 420),
        core: core,
        bindings: bindings,
      );
      (container.read(sessionViewProvider.notifier) as _Session).publishStreams(
        const [
          StreamView(
            id: 'remote-stream-1',
            clientId: 2,
            name: 'Bob Screen',
            hasAudio: true,
          ),
        ],
      );
      await tester.pump();

      final started = await container
          .read(sessionViewProvider.notifier)
          .startScreenShare(sourceId: 'screen:1', sourceName: 'Display 1');
      expect(started, isTrue);
      container
          .read(streamPublisherProvider.notifier)
          .handlePublished(streamId: 'pub-1');
      await tester.pump();

      // Expand local preview on a 420px tall window -> must not overflow.
      await tester.tap(
        find.byKey(const ValueKey('stream-publisher-preview-toggle')),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const ValueKey('stream-publisher-preview-stage')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'the screen share button opens the source picker and starts with the selected resolution and frame rate',
    (tester) async {
      final core = _Core();
      final bindings = _FakeWidgetWebRtcBindings();
      final container = await _mountChannelPanel(
        tester,
        core: core,
        bindings: bindings,
      );

      // Tap "Share screen" toggle in voice footer -> opens picker modal.
      final shareBtn = find.byKey(const ValueKey('voice-screen-share-toggle'));
      expect(shareBtn, findsOneWidget);
      await tester.tap(shareBtn);
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('screen-share-confirm-start')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('screen-source-screen:1')),
        findsOneWidget,
      );
      expect(find.byType(Tooltip), findsNothing);

      // Choose 720p and 60 FPS in the picker.
      await tester.tap(find.byKey(const ValueKey('screen-share-res-720p')));
      await tester.tap(find.byKey(const ValueKey('screen-share-fps-60')));
      await tester.pump();

      // Confirm start sharing.
      await tester.tap(
        find.byKey(const ValueKey('screen-share-confirm-start')),
      );
      await tester.pumpAndSettle();

      expect(core.startedShares, [
        (
          name: 'Display 1',
          audio: false,
          bitrate: 5000,
          viewerLimit: defaultMaxStreamViewers(),
        ),
      ]);
      expect(container.read(streamPublisherProvider).isActive, isTrue);

      // Tap the highlighted voice control bar button again to stop sharing.
      await tester.tap(shareBtn);
      await tester.pumpAndSettle();
      expect(core.stoppedShares, 1);
      expect(container.read(streamPublisherProvider).isActive, isFalse);
    },
  );

  testWidgets(
    'source enumeration failure is reported through NoticeCenter and keeps the empty state',
    (tester) async {
      final core = _Core();
      final bindings = _FakeWidgetWebRtcBindings()..failDesktopSources = true;
      final container = await _mountChannelPanel(
        tester,
        core: core,
        bindings: bindings,
      );

      await tester.tap(find.byKey(const ValueKey('voice-screen-share-toggle')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('screen-share-confirm-start')),
        findsOneWidget,
      );
      expect(find.text(_zh.streamPickerEmpty), findsOneWidget);
      final notices = container.read(noticeCenterProvider);
      expect(notices, hasLength(1));
      expect(notices.single.message, _zh.streamPickerLoadFailed);
      expect(notices.single.tone, NoticeTone.error);
    },
  );

  testWidgets(
    'server chat starts with a welcome message containing ServerBadge and switches to channel chat after selecting a channel',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(_Core()),
          sessionViewProvider.overrideWith(_Session.new),
        ],
      );
      addTearDown(container.dispose);

      // 给 _Session 注入一条服务器欢迎消息
      (container.read(sessionViewProvider.notifier) as _Session)
          .publishMessages([
            ChatMessage(
              from: 'My Community',
              fromUid: '',
              fromId: 0,
              text: 'Welcome to the server',
              at: DateTime(2026, 1, 1, 12, 0),
              scope: ChatScope.server,
              targetId: 0,
            ),
          ]);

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
            home: const Scaffold(
              body: Row(
                children: [
                  SizedBox(width: 280, child: ChannelPanel()),
                  Expanded(child: WorkspacePage()),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(container.read(sessionViewProvider).chatScope, ChatScope.server);
      expect(find.text('Welcome to the server'), findsOneWidget);
      expect(find.text('My Community'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(ChatPane),
          matching: find.byType(ServerBadge),
        ),
        findsOneWidget,
      );

      // 点击频道树中的频道，聊天范围应切换到频道视图
      await tester.tap(find.text('Studio'));
      await tester.pumpAndSettle();
      expect(container.read(sessionViewProvider).chatScope, ChatScope.channel);
    },
  );

  testWidgets(
    'wide channel view switches through GlyphSegmentedControl and replaces content immediately',
    (tester) async {
      await _mount(tester);
      final control = find.byWidgetPredicate(
        (widget) => widget is GlyphSegmentedControl,
      );
      expect(control, findsOneWidget);
      expect(find.byType(ChatPane), findsOneWidget);

      Finder segment(String label) =>
          find.descendant(of: control, matching: find.bySemanticsLabel(label));

      await tester.tap(segment(_zh.chatTabMedia));
      await tester.pump();
      expect(find.byType(ChatPane), findsNothing);

      await tester.tap(segment(_zh.chatTabDetails));
      await tester.pump();
      expect(find.byType(ChatPane), findsNothing);

      await tester.tap(segment(_zh.chatTabMessages));
      await tester.pump();
      expect(find.byType(ChatPane), findsOneWidget);
    },
  );

  testWidgets(
    'GlyphSegmentedControl keeps state and animates smoothly across chat and other tabs',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        await _mount(tester, size: const Size(1280, 800));
        final control = find.byWidgetPredicate(
          (widget) => widget is GlyphSegmentedControl,
        );
        final alignFinder = find.descendant(
          of: control,
          matching: find.byType(AnimatedAlign),
        );
        Finder segment(String label) => find.descendant(
          of: control,
          matching: find.bySemanticsLabel(label),
        );
        double indicatorOffset() {
          final alignRect = tester.getRect(alignFinder);
          final indicatorRect = tester.getRect(
            find.descendant(
              of: alignFinder,
              matching: find.byType(FractionallySizedBox),
            ),
          );
          return indicatorRect.left - alignRect.left;
        }

        final searchSlotFinder = find.byKey(
          const ValueKey('scaffold-search-slot'),
        );
        List<double> glyphFills() => [
          for (final icon in tester.widgetList<GlyphIcon>(
            find.descendant(of: control, matching: find.byType(GlyphIcon)),
          ))
            icon.fill ?? -1,
        ];

        final initialAlign = tester.element(alignFinder);
        final chatCtrlLeft = tester.getRect(control).left;
        final chatIndOffset = indicatorOffset();
        final chatSlotWidth = tester.getSize(searchSlotFinder).width;
        expect(chatSlotWidth, greaterThan(0));
        expect(find.semantics.byLabel(_zh.chatSearchMessages), findsOne);

        // chat -> media: keeps AnimatedAlign state, slides indicator, animates glyph fill,
        // and smoothly collapses search slot without moving the segmented control.
        await tester.tap(segment(_zh.chatTabMedia));
        await tester.pump();
        expect(find.semantics.byLabel(_zh.chatSearchMessages), findsNothing);
        await tester.pump(const Duration(milliseconds: 50));
        expect(identical(tester.element(alignFinder), initialAlign), isTrue);
        expect(tester.getRect(control).left, closeTo(chatCtrlLeft, 0.5));
        final mediaMidSlotWidth = tester.getSize(searchSlotFinder).width;
        final mediaMidIndOffset = indicatorOffset();
        final mediaMidFills = glyphFills();
        expect(mediaMidSlotWidth, greaterThan(0));
        expect(mediaMidSlotWidth, lessThan(chatSlotWidth));
        expect(mediaMidIndOffset, greaterThan(chatIndOffset));
        expect(mediaMidFills[0], greaterThan(0));
        expect(mediaMidFills[0], lessThan(1));
        expect(mediaMidFills[1], greaterThan(0));
        expect(mediaMidFills[1], lessThan(1));
        await tester.pumpAndSettle();
        expect(find.bySemanticsLabel(_zh.chatSearchMessages), findsNothing);
        expect(tester.getSize(searchSlotFinder).width, closeTo(0, 0.5));
        expect(tester.getRect(control).left, closeTo(chatCtrlLeft, 0.5));
        final mediaIndOffset = indicatorOffset();
        expect(mediaMidIndOffset, lessThan(mediaIndOffset));

        // media -> files -> details: stays mounted and animates indicator.
        await tester.tap(segment(_zh.chatTabFiles));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(identical(tester.element(alignFinder), initialAlign), isTrue);
        final filesMidIndOffset = indicatorOffset();
        expect(filesMidIndOffset, greaterThan(mediaIndOffset));
        await tester.pumpAndSettle();
        final filesIndOffset = indicatorOffset();
        expect(filesMidIndOffset, lessThan(filesIndOffset));

        await tester.tap(segment(_zh.chatTabDetails));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(identical(tester.element(alignFinder), initialAlign), isTrue);
        final detailsMidIndOffset = indicatorOffset();
        expect(detailsMidIndOffset, greaterThan(filesIndOffset));
        await tester.pumpAndSettle();
        final detailsIndOffset = indicatorOffset();
        expect(detailsMidIndOffset, lessThan(detailsIndOffset));

        // details -> chat: keeps AnimatedAlign state, slides indicator, animates glyph fill,
        // and smoothly expands search slot without moving the segmented control.
        await tester.tap(segment(_zh.chatTabMessages));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(identical(tester.element(alignFinder), initialAlign), isTrue);
        expect(tester.getRect(control).left, closeTo(chatCtrlLeft, 0.5));
        final returnMidSlotWidth = tester.getSize(searchSlotFinder).width;
        final returnMidIndOffset = indicatorOffset();
        final returnMidFills = glyphFills();
        expect(returnMidSlotWidth, greaterThan(0));
        expect(returnMidSlotWidth, lessThan(chatSlotWidth));
        expect(returnMidIndOffset, lessThan(detailsIndOffset));
        expect(returnMidIndOffset, greaterThan(chatIndOffset));
        expect(returnMidFills[3], greaterThan(0));
        expect(returnMidFills[3], lessThan(1));
        expect(returnMidFills[0], greaterThan(0));
        expect(returnMidFills[0], lessThan(1));
        await tester.pumpAndSettle();
        expect(
          tester.getSize(searchSlotFinder).width,
          closeTo(chatSlotWidth, 0.5),
        );
        expect(tester.getRect(control).left, closeTo(chatCtrlLeft, 0.5));
        expect(indicatorOffset(), closeTo(chatIndOffset, 0.5));
        expect(find.semantics.byLabel(_zh.chatSearchMessages), findsOne);
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets('workspace view icons do not start window dragging', (
    tester,
  ) async {
    const channel = MethodChannel('flspeak/window');
    final calls = <MethodCall>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      calls.add(call);
      return null;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );

    await _mount(tester);
    calls.clear();

    // 标题区域继续承担窗口拖动。
    final titleGesture = await tester.startGesture(
      tester.getCenter(find.byKey(const ValueKey('workspace-header-title'))),
    );
    await titleGesture.moveBy(const Offset(30, 0));
    await titleGesture.up();
    await tester.pump();
    expect(calls.where((call) => call.method == 'startDragging'), isNotEmpty);
    // 双击识别器的判定窗口。
    await tester.pump(const Duration(milliseconds: 50));

    calls.clear();
    // 视图图标不在 WindowDragRegion 内，按住滑动不会开始窗口拖动。
    final segment = find.descendant(
      of: find.byWidgetPredicate((widget) => widget is GlyphSegmentedControl),
      matching: find.bySemanticsLabel(_zh.chatTabMedia),
    );
    final segmentGesture = await tester.startGesture(tester.getCenter(segment));
    await segmentGesture.moveBy(const Offset(30, 0));
    await segmentGesture.up();
    await tester.pump();
    expect(calls.where((call) => call.method == 'startDragging'), isEmpty);
    await tester.pump(const Duration(milliseconds: 50));
  });

  testWidgets('workspace detail pane titles use glyph icons', (tester) async {
    await _mount(tester);
    unawaited(
      showWorkspaceDetailSheet(
        tester.element(find.byType(WorkspacePage)),
        title: _zh.channelDetails,
        glyph: AppGlyphs.info,
        child: const SizedBox.shrink(),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.descendant(
        of: find.byType(ScaffoldBar),
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is GlyphIcon && identical(widget.glyph, AppGlyphs.info),
        ),
      ),
      findsOneWidget,
    );
  });

  testWidgets(
    'workspace clears the status bar in narrow and tablet-wide layouts',
    (tester) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      tester.view.devicePixelRatio = 1.0;

      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(_Core()),
          sessionViewProvider.overrideWith(_Session.new),
        ],
      );
      addTearDown(container.dispose);

      Future<void> mount(Size size) async {
        // 先卸掉上一轮页面，避免窄屏推入的频道路由盖住宽屏外壳。
        await tester.pumpWidget(const SizedBox.shrink());
        tester.view.physicalSize = size;
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: buildAppTheme(Brightness.light),
              locale: const Locale('zh'),
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(padding: const EdgeInsets.only(top: 40, bottom: 24)),
                child: PrismRootScope(
                  brightness: Brightness.light,
                  child: child!,
                ),
              ),
              home: const WorkspaceShell(
                location: '/workspace',
                child: WorkspacePage(),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      // 窄屏一级频道总览使用 FlClash Scaffold，顶栏语音/断开操作退避状态栏
      await mount(const Size(390, 844));
      expect(find.byType(app_scaffold.Scaffold), findsOneWidget);
      expect(find.byType(ChannelPanel), findsOneWidget);
      expect(find.byType(WorkspacePage), findsNothing);
      expect(
        tester.getTopLeft(find.byIcon(Icons.mic_rounded)).dy,
        greaterThanOrEqualTo(40.0),
      );
      expect(
        tester.getTopLeft(find.byIcon(Icons.call_end_rounded)).dy,
        greaterThanOrEqualTo(40.0),
      );

      // 点按频道推入二级频道页：无视图切换条，返回键与溢出菜单均退避状态栏
      await tester.tap(find.text('Lounge'));
      await tester.pumpAndSettle();
      expect(find.byType(WorkspacePage), findsOneWidget);
      expect(
        find.byWidgetPredicate((widget) => widget is GlyphSegmentedControl),
        findsNothing,
      );
      final backFinder = find.bySemanticsLabel(
        MaterialLocalizations.of(tester.element(find.byType(WorkspacePage)))
            .backButtonTooltip,
      );
      expect(tester.getTopLeft(backFinder).dy, greaterThanOrEqualTo(40.0));
      expect(
        tester
            .getTopLeft(
              find.descendant(
                of: find.byType(WorkspacePage),
                matching: find.byWidgetPredicate(
                  (w) => w is GlyphIcon && w.glyph == Glyphs.more,
                ),
              ),
            )
            .dy,
        greaterThanOrEqualTo(40.0),
      );

      // 宽屏（Android 平板）：全局侧栏、频道栏顶栏、主区域顶栏全部退避状态栏
      await mount(const Size(900, 800));
      expect(
        tester
            .getTopLeft(
              find.descendant(
                of: find.byType(AppNavigationSidebar),
                matching: find.byType(GlyphIcon),
              ),
            )
            .dy,
        greaterThanOrEqualTo(40.0),
      );
      expect(
        tester.getTopLeft(find.byIcon(Icons.dns_outlined)).dy,
        greaterThanOrEqualTo(40.0),
      );
      expect(
        tester
            .getTopLeft(
              find.byWidgetPredicate(
                (widget) => widget is GlyphSegmentedControl,
              ),
            )
            .dy,
        greaterThanOrEqualTo(40.0),
      );
    },
  );

  testWidgets(
    'Android screen share button skips the desktop picker, uses preferences, and downgrades FGS on stop',
    (tester) async {
      final core = _Core();
      final bindings = _FakeWidgetWebRtcBindings();
      final androidService = _FakeAndroidSessionService();
      final prefsStore = PreferencesStore.inMemory(
        preferences: const SessionPreferences(
          nickname: 'Me',
          screenShareResolution: ScreenShareResolutionPreset.p1080,
          screenShareFrameRate: ScreenShareFrameRatePreset.fps60,
        ),
      );
      final container = await _mountChannelPanel(
        tester,
        core: core,
        bindings: bindings,
        androidService: androidService,
        prefsStore: prefsStore,
      );

      final shareBtn = find.byKey(const ValueKey('voice-screen-share-toggle'));
      expect(shareBtn, findsOneWidget);
      expect(find.byType(Tooltip), findsNothing);

      await tester.tap(shareBtn);
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('screen-share-confirm-start')),
        findsNothing,
      );
      expect(bindings.desktopSourceRequests, 0);
      expect(bindings.capturePermissionRequests, 1);
      expect(bindings.lastDisplayMediaConstraints, {
        'video': {'frameRate': 60},
        'audio': false,
      });
      expect(core.startedShares, [
        (
          name: _zh.streamAndroidDefaultSourceName,
          audio: false,
          bitrate: 8000,
          viewerLimit: defaultMaxStreamViewers(),
        ),
      ]);
      expect(androidService.syncedStates.last.includeMediaProjection, isTrue);
      expect(container.read(streamPublisherProvider).isActive, isTrue);

      await tester.tap(shareBtn);
      await tester.pumpAndSettle();

      expect(core.stoppedShares, 1);
      expect(androidService.syncedStates.last.includeMediaProjection, isFalse);
      expect(container.read(streamPublisherProvider).isActive, isFalse);
    },
  );

  testWidgets(
    'compact Android channel page exposes screen share toggle without desktop picker or Tooltip',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final core = _Core();
      final bindings = _FakeWidgetWebRtcBindings();
      final androidService = _FakeAndroidSessionService();
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          webRtcBindingsProvider.overrideWithValue(bindings),
          androidSessionServiceProvider.overrideWithValue(androidService),
          sessionViewProvider.overrideWith(_Session.new),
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
            home: const WorkspacePage(forceCompact: true),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final compactShareBtn = find.byKey(
        const ValueKey('compact-screen-share-toggle'),
      );
      expect(compactShareBtn, findsOneWidget);
      expect(find.byType(Tooltip), findsNothing);

      await tester.tap(compactShareBtn);
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('screen-share-confirm-start')),
        findsNothing,
      );
      expect(bindings.desktopSourceRequests, 0);
      expect(bindings.capturePermissionRequests, 1);
      expect(androidService.syncedStates.last.includeMediaProjection, isTrue);
      expect(container.read(streamPublisherProvider).isActive, isTrue);

      await tester.tap(compactShareBtn);
      await tester.pumpAndSettle();

      expect(core.stoppedShares, 1);
      expect(androidService.syncedStates.last.includeMediaProjection, isFalse);
      expect(container.read(streamPublisherProvider).isActive, isFalse);
    },
  );

  testWidgets(
    'workspace clears external image approvals on cold connect, channel switch, scope switch, peer switch, and disconnect without selector errors',
    (tester) async {
      tester.view.physicalSize = const Size(1000, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(_Core()),
          sessionViewProvider.overrideWith(_ConnectingSession.new),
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
            home: const Scaffold(body: WorkspacePage()),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);

      final session = container.read(sessionViewProvider.notifier) as _Session;
      final approvals = container.read(externalImageApprovalsProvider.notifier);
      const url = 'https://external.example.com/pic.png';
      const connectedView = SessionView(
        state: CoreSessionState.connected(clientId: 1, channelId: 5),
        activeServerId: 'test',
        connectionEpoch: 1,
        channels: [
          ChannelView(
            id: 5,
            parentId: 0,
            name: 'Lounge',
            description: '',
            order: 0,
          ),
          ChannelView(
            id: 6,
            parentId: 0,
            name: 'Studio',
            description: '',
            order: 0,
          ),
        ],
        clients: [
          ClientView(id: 1, nickname: 'Me', uid: 'uid-me', channelId: 5),
          ClientView(id: 2, nickname: 'Alice', uid: 'uid-alice', channelId: 5),
          ClientView(id: 3, nickname: 'Bob', uid: 'uid-bob', channelId: 5),
        ],
      );

      // 1. Cold start connecting -> connected must not trigger Riverpod selector errors.
      session.publishView(connectedView);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // 2. Switching channel clears approval.
      approvals.approve(url);
      expect(container.read(externalImageApprovalsProvider), {url});
      container
          .read(selectedChannelProvider.notifier)
          .select(6, serverId: 'test');
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(container.read(externalImageApprovalsProvider), isEmpty);

      // 3. Switching chat scope to direct message clears approval.
      approvals.approve(url);
      session.publishView(
        connectedView.copyWith(
          chatScope: ChatScope.direct,
          directRecipientUid: 'uid-alice',
          directRecipientId: 2,
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(container.read(externalImageApprovalsProvider), isEmpty);

      // 4. Switching direct recipient clears approval.
      approvals.approve(url);
      session.publishView(
        connectedView.copyWith(
          chatScope: ChatScope.direct,
          directRecipientUid: 'uid-bob',
          directRecipientId: 3,
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(container.read(externalImageApprovalsProvider), isEmpty);

      // 5. Disconnect / reconnect epoch change clears approval.
      approvals.approve(url);
      session.publishView(
        const SessionView(
          state: CoreSessionState.disconnected(),
          activeServerId: 'test',
          connectionEpoch: 2,
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(container.read(externalImageApprovalsProvider), isEmpty);
    },
  );

  testWidgets(
    'channel tree collapses and expands parents persistently without changing selection',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final prefsStore = PreferencesStore.inMemory(
        preferences: const SessionPreferences(nickname: 'Me', locale: 'zh'),
      );
      final session = _Session();
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(_Core()),
          preferencesStoreProvider.overrideWithValue(prefsStore),
          sessionViewProvider.overrideWith(() => session),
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
            home: const Scaffold(
              body: SizedBox(width: 288, child: ChannelPanel()),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      session.publishView(
        const SessionView(
          state: CoreSessionState.connected(clientId: 1, channelId: 1),
          activeServerId: 'srv-1',
          connectionEpoch: 1,
          channels: [
            ChannelView(
              id: 1,
              parentId: 0,
              name: 'Parent',
              description: '',
              order: 0,
            ),
            ChannelView(
              id: 2,
              parentId: 1,
              name: 'Child',
              description: '',
              order: 0,
            ),
            ChannelView(
              id: 3,
              parentId: 0,
              name: 'Leaf',
              description: '',
              order: 1,
            ),
          ],
          clients: [
            ClientView(id: 1, nickname: 'Me', uid: 'uid-me', channelId: 1),
            ClientView(id: 2, nickname: 'Bob', uid: 'uid-bob', channelId: 2),
          ],
        ),
      );
      await tester.pumpAndSettle();

      final tree = find.byType(PrismListView);
      expect(
        find.descendant(of: tree, matching: find.text('Parent')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: tree, matching: find.text('Child')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: tree, matching: find.text('Bob')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: tree, matching: find.text('Leaf')),
        findsOneWidget,
      );
      // Only Parent has children, so exactly one collapse control exists.
      expect(find.bySemanticsLabel(_zh.channelCollapse), findsOneWidget);
      expect(find.byType(Tooltip), findsNothing);

      // Select Leaf first, then collapse Parent — selection must stay on Leaf.
      await tester.tap(find.descendant(of: tree, matching: find.text('Leaf')));
      await tester.pumpAndSettle();
      expect(container.read(selectedChannelProvider)?.channelId, equals(3));

      await tester.tap(find.bySemanticsLabel(_zh.channelCollapse));
      await tester.pumpAndSettle();

      expect(
        find.descendant(of: tree, matching: find.text('Child')),
        findsNothing,
      );
      expect(
        find.descendant(of: tree, matching: find.text('Bob')),
        findsNothing,
      );
      expect(
        find.descendant(of: tree, matching: find.text('Me')),
        findsNothing,
      );
      expect(container.read(selectedChannelProvider)?.channelId, equals(3));
      expect(
        container.read(preferencesProvider).collapsedChannelsFor('srv-1'),
        equals({1}),
      );
      expect(find.bySemanticsLabel(_zh.channelExpand), findsOneWidget);

      await tester.tap(find.bySemanticsLabel(_zh.channelExpand));
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: tree, matching: find.text('Child')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: tree, matching: find.text('Bob')),
        findsOneWidget,
      );
      expect(
        container.read(preferencesProvider).collapsedChannelsFor('srv-1'),
        isEmpty,
      );
    },
  );

  testWidgets(
    'channel tree displays unread badges, aggregates collapsed subtree unreads, and clears when viewed',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final prefsStore = PreferencesStore.inMemory(
        preferences: const SessionPreferences(nickname: 'Me', locale: 'zh'),
      );
      final session = _Session();
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(_Core()),
          preferencesStoreProvider.overrideWithValue(prefsStore),
          sessionViewProvider.overrideWith(() => session),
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
            home: const Scaffold(
              body: WorkspaceShell(
                location: '/workspace',
                child: WorkspacePage(),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      session.publishView(
        const SessionView(
          state: CoreSessionState.connected(clientId: 1, channelId: 1),
          activeServerId: 'srv-1',
          connectionEpoch: 1,
          chatScope: ChatScope.channel,
          channels: [
            ChannelView(
              id: 1,
              parentId: 0,
              name: 'Parent',
              description: '',
              order: 0,
            ),
            ChannelView(
              id: 2,
              parentId: 1,
              name: 'Child',
              description: '',
              order: 0,
            ),
            ChannelView(
              id: 3,
              parentId: 0,
              name: 'HugeUnread',
              description: '',
              order: 1,
            ),
          ],
          clients: [
            ClientView(id: 1, nickname: 'Me', uid: 'uid-me', channelId: 1),
          ],
          unreadChannelCounts: {2: 4, 3: 120},
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('4'), findsNothing);
      expect(find.bySemanticsLabel(_zh.channelUnreadCount(4)), findsOneWidget);
      expect(find.text('99+'), findsNothing);
      expect(
        find.bySemanticsLabel(_zh.channelUnreadCount(120)),
        findsOneWidget,
      );
      expect(find.byType(UnreadDot), findsNWidgets(2));
      expect(find.byType(Tooltip), findsNothing);
      final lightScheme = buildAppTheme(Brightness.light).colorScheme;
      final dotDecoration =
          tester
                  .widget<DecoratedBox>(
                    find
                        .descendant(
                          of: find.bySemanticsLabel(_zh.channelUnreadCount(4)),
                          matching: find.byType(DecoratedBox),
                        )
                        .first,
                  )
                  .decoration
              as BoxDecoration;
      expect(dotDecoration.color, lightScheme.primary);

      // Collapse Parent: Child unread (4) aggregates onto Parent.
      await tester.tap(find.bySemanticsLabel(_zh.channelCollapse));
      await tester.pumpAndSettle();
      expect(find.text('Child'), findsNothing);
      expect(find.text('4'), findsNothing);
      expect(find.bySemanticsLabel(_zh.channelUnreadCount(4)), findsOneWidget);
      expect(find.byType(UnreadDot), findsNWidgets(2));

      // Opening HugeUnread clears its unread dot.
      await tester.tap(find.text('HugeUnread'));
      await tester.pumpAndSettle();
      expect(
        container.read(sessionViewProvider).unreadChannelCounts.containsKey(3),
        isFalse,
      );
      expect(find.bySemanticsLabel(_zh.channelUnreadCount(120)), findsNothing);
      expect(find.byType(UnreadDot), findsOneWidget);
    },
  );

  testWidgets(
    'workspace header exposes chat search toggle on wide and compact layouts',
    (tester) async {
      await _mount(tester, size: const Size(1280, 800));
      expect(find.bySemanticsLabel(_zh.chatSearchMessages), findsOneWidget);
      await tester.tap(find.bySemanticsLabel(_zh.chatSearchMessages));
      await tester.pumpAndSettle();
      expect(find.byType(SearchField), findsOneWidget);

      await tester.enterText(find.byType(SearchField), 'no-match');
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(SearchField),
          matching: find.byKey(const ValueKey('chat-search-match-count')),
        ),
        findsOneWidget,
      );

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(SearchField), findsNothing);

      // Compact layout also exposes search action inside the top bar.
      await _mount(tester, size: const Size(390, 844));
      expect(find.bySemanticsLabel(_zh.chatSearchMessages), findsOneWidget);
      await tester.tap(find.bySemanticsLabel(_zh.chatSearchMessages));
      await tester.pumpAndSettle();
      expect(find.byType(SearchField), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(SearchField), findsNothing);
    },
  );

  testWidgets(
    'desktop channel header omits three-dots overflow menu next to server name',
    (tester) async {
      await _mount(tester, size: const Size(1280, 800));
      expect(
        find.byWidgetPredicate((w) => w is GlyphIcon && w.glyph == Glyphs.more),
        findsNothing,
      );
    },
  );

  testWidgets(
    'workspace chat header updates title and leading icon with chat scope, offline DM retention, and tabs on wide and compact layouts',
    (tester) async {
      final container = await _mount(tester, size: const Size(1280, 800));
      final session = container.read(sessionViewProvider.notifier) as _Session;

      String headerTitle() => tester
          .widget<Text>(find.byKey(const ValueKey('workspace-header-title')))
          .data!;

      // 1. Wide desktop starts in server scope -> shows server chat title.
      expect(headerTitle(), _zh.chatServerTitle);

      // 2. Switching to channel scope shows the active channel and follows channel changes.
      session.selectChatScope(ChatScope.channel);
      await tester.pumpAndSettle();
      expect(headerTitle(), 'Lounge');

      container
          .read(selectedChannelProvider.notifier)
          .select(6, serverId: 'test');
      await tester.pumpAndSettle();
      expect(headerTitle(), 'Studio');

      // 3. Direct chat shows recipient nickname and retains it if the peer goes offline.
      session.selectDirectRecipient('uid-alice', clientId: 2);
      await tester.pumpAndSettle();
      expect(headerTitle(), 'Alice');

      final current = container.read(sessionViewProvider);
      session.publishView(
        current.copyWith(
          clients: const [
            ClientView(id: 1, nickname: 'Me', uid: 'uid-me', channelId: 5),
          ],
        ),
      );
      await tester.pumpAndSettle();
      expect(headerTitle(), 'Alice');

      // 4. Direct chat with TeamSpeakClaw shows its nickname with the sparkle badge.
      const tsclaw = ClientView(
        id: 20,
        nickname: 'TSClaw',
        uid: 'uid-claw',
        channelId: 5,
        clientType: ClientType.bot,
        appName: 'TeamSpeakClaw',
        botCommandPrefix: '!claw',
      );
      session.publishView(
        container
            .read(sessionViewProvider)
            .copyWith(
              clients: const [
                ClientView(id: 1, nickname: 'Me', uid: 'uid-me', channelId: 5),
                tsclaw,
              ],
            ),
      );
      session.selectDirectRecipient('uid-claw', clientId: 20);
      await tester.pump(const Duration(milliseconds: 32));
      expect(headerTitle(), 'TSClaw');
      expect(find.byType(AiClientBadge), findsOneWidget);

      // Media follows chat scope; Files belongs to active channel; Details follows member target.
      container
          .read(workspaceMainTabProvider.notifier)
          .select(WorkspaceMainTab.media);
      await tester.pump();
      expect(headerTitle(), 'TSClaw');

      container
          .read(workspaceMainTabProvider.notifier)
          .select(WorkspaceMainTab.files);
      await tester.pump();
      expect(headerTitle(), 'Studio');

      container
          .read(workspaceMainTabProvider.notifier)
          .select(WorkspaceMainTab.details);
      await tester.pump();
      expect(headerTitle(), 'TSClaw');

      // 5. Compact mobile layout also updates its bar title with chat scope.
      final compactContainer = await _mount(tester, size: const Size(390, 844));
      final compactSession =
          compactContainer.read(sessionViewProvider.notifier) as _Session;
      expect(headerTitle(), _zh.chatServerTitle);

      compactSession.selectChatScope(ChatScope.channel);
      await tester.pumpAndSettle();
      expect(headerTitle(), 'Lounge');

      compactSession.selectDirectRecipient('uid-alice', clientId: 2);
      await tester.pumpAndSettle();
      expect(headerTitle(), 'Alice');
    },
  );

  testWidgets(
    'compact workspace groups screen share and more menu into one TonalButtonGroup with droplet popup',
    (tester) async {
      await _mount(tester, size: const Size(390, 844));

      final shareBtn = find.byKey(
        const ValueKey('compact-screen-share-toggle'),
      );
      final moreIcon = find.byWidgetPredicate(
        (w) => w is GlyphIcon && w.glyph == Glyphs.more,
      );
      final searchBtn = find.bySemanticsLabel(_zh.chatSearchMessages);

      expect(shareBtn, findsOneWidget);
      expect(moreIcon, findsOneWidget);
      expect(searchBtn, findsOneWidget);

      final shareGroup = find.ancestor(
        of: shareBtn,
        matching: find.byType(TonalButtonGroup),
      );
      final moreGroup = find.ancestor(
        of: moreIcon,
        matching: find.byType(TonalButtonGroup),
      );
      expect(shareGroup, findsOneWidget);
      expect(moreGroup, findsOneWidget);
      expect(
        tester.widget<TonalButtonGroup>(shareGroup),
        same(tester.widget<TonalButtonGroup>(moreGroup)),
      );
      expect(
        find.ancestor(of: searchBtn, matching: find.byType(TonalButtonGroup)),
        findsNothing,
      );

      await tester.tap(moreIcon);
      await tester.pumpAndSettle();
      expect(find.text(_zh.channelDetails), findsOneWidget);
      expect(find.text(_zh.chatTabFiles), findsOneWidget);
      expect(find.text(_zh.chatTabMedia), findsOneWidget);
    },
  );

  testWidgets(
    'desktop header opens flattened scope popover below title left-aligned with leading icon and switches to direct peer avatar',
    (tester) async {
      final container = await _mount(tester, size: const Size(1280, 800));
      final headerTitle = find.byKey(const ValueKey('workspace-header-title'));
      final buttonFinder = find.ancestor(
        of: headerTitle,
        matching: find.byType(PressSurface),
      );
      final leadingFinder = find.descendant(
        of: buttonFinder,
        matching: find.byType(UnreadDotBadge),
      );

      expect(
        find.descendant(
          of: buttonFinder,
          matching: find.byWidgetPredicate(
            (w) => w is GlyphIcon && w.glyph == Glyphs.chevronDown,
          ),
        ),
        findsOneWidget,
      );

      final buttonRect = tester.getRect(buttonFinder);
      final leadingRect = tester.getRect(leadingFinder);

      await tester.tap(headerTitle);
      await tester.pumpAndSettle();

      final popoverFinder = find.byType(ChatScopeList);
      expect(popoverFinder, findsOneWidget);
      final popoverRect = tester.getRect(popoverFinder);
      expect(popoverRect.left, closeTo(leadingRect.left, 0.5));
      expect(popoverRect.top, greaterThanOrEqualTo(buttonRect.bottom + 7.5));
      expect(popoverRect.width, inInclusiveRange(240.0, 280.0));
      expect(popoverRect.height, lessThanOrEqualTo(280.0));

      // 无重复「私聊」副标题，无二级折叠。
      expect(find.byType(ExpansionTile), findsNothing);
      final peerRow = find.byKey(const ValueKey('chat-scope-peer-2'));
      expect(peerRow, findsOneWidget);
      expect(
        find.descendant(
          of: peerRow,
          matching: find.byType(SessionMemberAvatar),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: peerRow, matching: find.text(_zh.chatDirectTag)),
        findsNothing,
      );

      await tester.tap(peerRow);
      await tester.pumpAndSettle();

      expect(find.byType(ChatScopeList), findsNothing);
      expect(container.read(sessionViewProvider).chatScope, ChatScope.direct);
      expect(tester.widget<Text>(headerTitle).data, 'Alice');
      expect(
        find.descendant(
          of: buttonFinder,
          matching: find.byType(SessionMemberAvatar),
        ),
        findsOneWidget,
      );

      // 点击 Files 页签后隐藏下拉箭头，不响应范围弹出。
      container
          .read(workspaceMainTabProvider.notifier)
          .select(WorkspaceMainTab.files);
      await tester.pumpAndSettle();
      expect(
        find.byWidgetPredicate(
          (w) => w is GlyphIcon && w.glyph == Glyphs.chevronDown,
        ),
        findsNothing,
      );
    },
  );

  testWidgets(
    'desktop header uses full available width without early ellipsis and keeps blank drag/zoom area',
    (tester) async {
      final calls = <MethodCall>[];
      const windowChannel = MethodChannel('flspeak/window');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        windowChannel,
        (call) async {
          calls.add(call);
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          windowChannel,
          null,
        ),
      );

      final container = await _mount(tester, size: const Size(1000, 800));
      final session = container.read(sessionViewProvider.notifier) as _Session;
      // Under Flutter's Ahem test font (~16px/char), 30 chars plus pill icons
      // exceeds the old 50/50 split limit (~360px) yet fits in the full ~720px
      // title slot at width=1000.
      const mediumLongName = 'Long Channel Name 0123456789AB';
      session.publishView(
        container
            .read(sessionViewProvider)
            .copyWith(
              channels: const [
                ChannelView(
                  id: 5,
                  parentId: 0,
                  name: mediumLongName,
                  description: '',
                  order: 0,
                ),
              ],
            ),
      );
      session.selectChatScope(ChatScope.channel);
      await tester.pumpAndSettle();

      final titleFinder = find.byKey(const ValueKey('workspace-header-title'));
      final buttonFinder = find.ancestor(
        of: titleFinder,
        matching: find.byType(PressSurface),
      );
      final searchBtnRect = tester.getRect(
        find.bySemanticsLabel(_zh.chatSearchMessages),
      );
      final buttonRect = tester.getRect(buttonFinder);
      final paragraph = tester.renderObject<RenderParagraph>(titleFinder);

      // Should exceed the old 50/50 split limit and render without ellipsis.
      expect(buttonRect.width, greaterThan((searchBtnRect.left - 16) / 2));
      expect(buttonRect.right, lessThanOrEqualTo(searchBtnRect.left - 12));
      expect(paragraph.didExceedMaxLines, isFalse);

      // Blank region between the title pill and the search button still drags
      // and double-taps to zoom.
      final blankPoint = Offset(
        (buttonRect.right + searchBtnRect.left) / 2,
        buttonRect.center.dy,
      );
      calls.clear();
      final dragGesture = await tester.startGesture(blankPoint);
      await dragGesture.moveBy(const Offset(24, 0));
      await dragGesture.up();
      await tester.pump();
      expect(calls.where((call) => call.method == 'startDragging'), isNotEmpty);
      await tester.pump(const Duration(milliseconds: 400));

      calls.clear();
      await tester.tapAt(blankPoint);
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tapAt(blankPoint);
      await tester.pump(const Duration(milliseconds: 400));
      expect(calls.where((call) => call.method == 'toggleZoom'), isNotEmpty);
    },
  );

  testWidgets(
    'desktop header search shrinks title clear of previous button and hides when too narrow',
    (tester) async {
      final container = await _mount(tester, size: const Size(1000, 800));
      final session = container.read(sessionViewProvider.notifier) as _Session;
      const veryLongName =
          'Very Long Channel Name That Always Exceeds Desktop Header Width '
          '0123456789 ABCDEFGHIJKLMNOPQRSTUVWXYZ 0123456789';
      session.publishView(
        container
            .read(sessionViewProvider)
            .copyWith(
              channels: const [
                ChannelView(
                  id: 5,
                  parentId: 0,
                  name: veryLongName,
                  description: '',
                  order: 0,
                ),
              ],
            ),
      );
      session.selectChatScope(ChatScope.channel);
      await tester.pumpAndSettle();

      final titleFinder = find.byKey(const ValueKey('workspace-header-title'));
      final buttonFinder = find.ancestor(
        of: titleFinder,
        matching: find.byType(PressSurface),
      );
      final normalRect = tester.getRect(buttonFinder);

      await tester.tap(find.bySemanticsLabel(_zh.chatSearchMessages));
      await tester.pumpAndSettle();

      final prevButtonRect = tester.getRect(
        find.bySemanticsLabel(_zh.chatSearchPrevious),
      );
      final searchTitleRect = tester.getRect(buttonFinder);

      expect(searchTitleRect.width, lessThan(normalRect.width));
      expect(
        prevButtonRect.left - searchTitleRect.right,
        greaterThanOrEqualTo(12),
      );

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(
        tester.getRect(buttonFinder).width,
        closeTo(normalRect.width, 0.5),
      );

      // Narrow desktop pane (< 120px remaining for title during search) hides
      // the title cleanly without overflow.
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
            home: const Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 500,
                  height: 800,
                  child: WorkspacePage(),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(titleFinder, findsOneWidget);

      await tester.tap(find.bySemanticsLabel(_zh.chatSearchMessages));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(titleFinder, findsNothing);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(titleFinder, findsOneWidget);
    },
  );

  testWidgets(
    'desktop and compact screen share toggles stay visible and post unsupported notice when server lacks STREAM_P2P',
    (tester) async {
      // Desktop voice status card keeps toggle visible and routes tap to NoticeCenter.
      final desktopCore = _Core();
      final desktopBindings = _FakeWidgetWebRtcBindings();
      final desktopContainer = await _mountChannelPanel(
        tester,
        core: desktopCore,
        bindings: desktopBindings,
        screenShareSupported: false,
      );
      final desktopToggle = find.byKey(
        const ValueKey('voice-screen-share-toggle'),
      );
      expect(desktopToggle, findsOneWidget);

      await tester.tap(desktopToggle);
      await tester.pumpAndSettle();

      expect(find.byType(ScreenSharePickerSheet), findsNothing);
      expect(desktopBindings.desktopSourceRequests, 0);
      expect(desktopBindings.lastDisplayMediaConstraints, isNull);
      expect(desktopCore.startedShares, isEmpty);
      final desktopNotices = desktopContainer.read(noticeCenterProvider);
      expect(desktopNotices, hasLength(1));
      expect(desktopNotices.single.code, NoticeCode.screenShareUnsupported);
      expect(desktopNotices.single.tone, NoticeTone.info);

      // Compact layout keeps toggle visible and routes tap to NoticeCenter.
      final compactContainer = await _mount(
        tester,
        size: const Size(390, 844),
        screenShareSupported: false,
      );
      final compactToggle = find.byKey(
        const ValueKey('compact-screen-share-toggle'),
      );
      expect(compactToggle, findsOneWidget);

      await tester.tap(compactToggle);
      await tester.pumpAndSettle();

      expect(find.byType(ScreenSharePickerSheet), findsNothing);
      final compactNotices = compactContainer.read(noticeCenterProvider);
      expect(compactNotices, hasLength(1));
      expect(compactNotices.single.code, NoticeCode.screenShareUnsupported);
      expect(compactNotices.single.tone, NoticeTone.info);

      // Active publisher keeps both desktop and compact toggles visible to allow stopping.
      await _mountChannelPanel(
        tester,
        core: _Core(),
        bindings: _FakeWidgetWebRtcBindings(),
        screenShareSupported: false,
        initiallySharing: true,
      );
      expect(desktopToggle, findsOneWidget);

      await _mount(
        tester,
        size: const Size(390, 844),
        screenShareSupported: false,
        initiallySharing: true,
      );
      expect(compactToggle, findsOneWidget);
    },
  );

  for (final size in [const Size(380, 600), const Size(360, 700)]) {
    testWidgets(
      'workspace shell and chat view render without overflow at ${size.width.toInt()}x${size.height.toInt()}',
      (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final container = ProviderContainer(
          overrides: [
            coreSessionProvider.overrideWithValue(_Core()),
            sessionViewProvider.overrideWith(_Session.new),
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
                location: '/workspace',
                child: WorkspacePage(),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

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
              home: const WorkspacePage(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'desktop ChannelPanel scrolls PrismListView under FloatingHeader while clearing header initially',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final session = _Session();
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(_Core()),
          sessionViewProvider.overrideWith(() => session),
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
            home: const Scaffold(
              body: SizedBox(width: 288, height: 600, child: ChannelPanel()),
            ),
          ),
        ),
      );
      session.publishView(
        SessionView(
          state: const CoreSessionState.connected(clientId: 1, channelId: 1),
          activeServerId: 'srv-1',
          connectionEpoch: 1,
          channels: [
            for (var i = 1; i <= 24; i++)
              ChannelView(
                id: i,
                parentId: 0,
                name: '频道 $i',
                description: '',
                order: i,
              ),
          ],
        ),
      );
      await tester.pumpAndSettle();

      final headerFinder = find.byType(FloatingHeader);
      final listFinder = find.byType(PrismListView);
      expect(headerFinder, findsOneWidget);
      expect(listFinder, findsOneWidget);

      final headerRect = tester.getRect(headerFinder);
      final listRect = tester.getRect(listFinder);
      expect(listRect.top, headerRect.top);
      final firstChannelFinder = find.descendant(
        of: listFinder,
        matching: find.text('频道 1'),
      );
      expect(
        tester.getRect(firstChannelFinder).top,
        greaterThanOrEqualTo(headerRect.bottom),
      );

      await tester.drag(listFinder, const Offset(0, -80));
      await tester.pumpAndSettle();

      final firstChannelRect = tester.getRect(firstChannelFinder);
      expect(firstChannelRect.top, lessThan(headerRect.bottom));
      expect(firstChannelRect.bottom, greaterThan(headerRect.top));
    },
  );

  testWidgets(
    'compact channel members strip shows ServerQuery badge and suppresses local mute and audio hardware flags',
    (tester) async {
      final l10n = lookupAppLocalizations(const Locale('zh'));
      final container = await _mount(tester, size: const Size(390, 844));
      final session = container.read(sessionViewProvider.notifier) as _Session;
      const queryPeer = ClientView(
        id: 30,
        nickname: 'serveradmin',
        uid: 'uid-query-30',
        channelId: 1,
        isServerQuery: true,
        hasInputHardware: false,
        hasOutputHardware: false,
        inputMuted: true,
        outputMuted: true,
      );
      session.publishView(
        const SessionView(
          state: CoreSessionState.connected(clientId: 1, channelId: 1),
          activeServerId: 'srv-1',
          connectionEpoch: 1,
          channels: [
            ChannelView(id: 1, parentId: 0, name: 'Lobby', description: ''),
          ],
          clients: [
            ClientView(id: 1, nickname: 'Self', uid: 'uid-self', channelId: 1),
            queryPeer,
          ],
          memberAudioByUid: {
            'uid-query-30': CoreMemberAudioOverride(
              uid: 'uid-query-30',
              volumeOffsetPercent: -40,
              muted: true,
            ),
          },
        ),
      );
      await tester.pumpAndSettle();

      final queryChip = find.byKey(const ValueKey(30));
      expect(queryChip, findsOneWidget);
      expect(
        find.descendant(
          of: queryChip,
          matching: find.byIcon(Icons.terminal_rounded),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: queryChip,
          matching: find.bySemanticsLabel(
            RegExp(RegExp.escape(l10n.clientTypeServerQuery)),
          ),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: queryChip,
          matching: find.byIcon(Icons.voice_over_off_rounded),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: queryChip,
          matching: find.byIcon(Icons.mic_external_off_rounded),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: queryChip,
          matching: find.byIcon(Icons.volume_off_outlined),
        ),
        findsNothing,
      );
    },
  );
}
