import 'dart:async';
import 'dart:ui' show Locale;

import 'package:fake_async/fake_async.dart';
import 'package:flspeak/core/logging/json_lines_file_observer.dart';
import 'package:flspeak/core/logging/logger.dart';
import 'package:flspeak/core/models.dart';
import 'package:flspeak/core/notices.dart';
import 'package:flspeak/core/platform/android_audio_permission.dart';
import 'package:flspeak/core/platform/android_session_service.dart';
import 'package:flspeak/core/power_mode.dart';
import 'package:flspeak/core/preferences.dart';
import 'package:flspeak/core/providers.dart';
import 'package:flspeak/core/stream_publisher.dart';
import 'package:flspeak/core/stream_viewer.dart';
import 'package:flspeak/l10n/app_localizations.dart';
import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:talker/talker.dart';

class _FakeCoreSession extends Fake implements CoreSession {
  _FakeCoreSession(this.eventsController, {this.callLog});

  final StreamController<CoreEvent> eventsController;
  final List<String>? callLog;
  final startedShares =
      <({String name, bool audio, int bitrate, int viewerLimit})>[];
  final joinedStreams = <({String streamId, int sourceClid})>[];
  int stopShareCalls = 0;
  Exception? startScreenShareError;
  final joinResponses = <({int viewerClid, bool accept, String offerSdp})>[];
  final sentPublisherCandidates =
      <({int viewerClid, String sdp, String? mid, int? mLine})>[];
  Completer<void>? respondJoinRequestGate;
  Completer<void>? sendPublisherCandidateGate;
  Exception? sendPublisherCandidateError;
  final List<int> kickedViewers = [];
  int? _activeViewerLimit;
  final Set<int> _acceptedViewers = {};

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
  Future<void> disconnect() async {
    callLog?.add('core.disconnect');
  }

  @override
  Future<void> setMuted({required bool muted}) async {
    callLog?.add('core.setMuted:$muted');
  }

  @override
  Future<void> setPowerMode({required CorePowerMode mode}) async {}

  @override
  Future<void> joinStream({
    required String streamId,
    required int sourceClid,
  }) async {
    joinedStreams.add((streamId: streamId, sourceClid: sourceClid));
  }

  @override
  Future<void> startScreenShare({
    required String name,
    required bool audio,
    required int bitrate,
    required int viewerLimit,
  }) async {
    callLog?.add('core.startScreenShare');
    if (startScreenShareError != null) {
      throw startScreenShareError!;
    }
    _activeViewerLimit = viewerLimit;
    _acceptedViewers.clear();
    startedShares.add((
      name: name,
      audio: audio,
      bitrate: bitrate,
      viewerLimit: viewerLimit,
    ));
  }

  @override
  Future<void> stopScreenShare() async {
    stopShareCalls++;
    _acceptedViewers.clear();
    _activeViewerLimit = null;
  }

  @override
  Future<void> respondStreamJoinRequest({
    required int viewerClid,
    required bool accept,
    required String offerSdp,
  }) async {
    if (respondJoinRequestGate != null) {
      await respondJoinRequestGate!.future;
    }
    joinResponses.add((
      viewerClid: viewerClid,
      accept: accept,
      offerSdp: offerSdp,
    ));
    if (accept) {
      final limit = _activeViewerLimit;
      if (limit != null &&
          limit > 0 &&
          !_acceptedViewers.contains(viewerClid) &&
          _acceptedViewers.length >= limit) {
        throw const CoreError.connection(
          message: 'screen share viewer limit reached',
        );
      }
      _acceptedViewers.add(viewerClid);
    }
  }

  @override
  Future<void> sendPublisherIceCandidate({
    required int viewerClid,
    required String sdp,
    String? mid,
    int? mLine,
  }) async {
    if (sendPublisherCandidateGate != null) {
      await sendPublisherCandidateGate!.future;
    }
    if (sendPublisherCandidateError != null) {
      throw sendPublisherCandidateError!;
    }
    sentPublisherCandidates.add((
      viewerClid: viewerClid,
      sdp: sdp,
      mid: mid,
      mLine: mLine,
    ));
  }

  @override
  Future<void> kickStreamViewer({required int viewerClid}) async {
    _acceptedViewers.remove(viewerClid);
    kickedViewers.add(viewerClid);
  }
}

class _FakeRtpSender extends Fake implements RTCRtpSender {
  _FakeRtpSender({this.track});

  @override
  final MediaStreamTrack? track;

  RTCRtpParameters _parameters = RTCRtpParameters(
    encodings: [RTCRtpEncoding()],
  );
  RTCRtpParameters? updatedParameters;

  @override
  RTCRtpParameters get parameters => _parameters;

  @override
  Future<bool> setParameters(RTCRtpParameters parameters) async {
    _parameters = parameters;
    updatedParameters = parameters;
    return true;
  }
}

class _FakeTransceiver extends Fake implements RTCRtpTransceiver {
  _FakeTransceiver({
    required this.kind,
    required this.midValue,
    required this.directionValue,
    this.senderValue,
    this.streamIds = const [],
  });

  final RTCRtpMediaType kind;
  final String midValue;
  TransceiverDirection directionValue;
  final _FakeRtpSender? senderValue;
  final List<String> streamIds;
  int setDirectionCalls = 0;
  List<RTCRtpCodecCapability>? preferredCodecs;

  @override
  String get mid => midValue;

  @override
  RTCRtpSender get sender => senderValue ?? _FakeRtpSender();

  @override
  Future<void> setDirection(TransceiverDirection direction) async {
    setDirectionCalls++;
    directionValue = direction;
  }

  @override
  Future<void> setCodecPreferences(List<RTCRtpCodecCapability> codecs) async {
    preferredCodecs = codecs;
  }
}

class _FakeMediaStreamTrack extends Fake implements MediaStreamTrack {
  _FakeMediaStreamTrack({
    required this.trackId,
    required this.trackKind,
    this.callLog,
    this.settings,
  });

  final String trackId;
  final String trackKind;
  final List<String>? callLog;
  final Map<String, dynamic>? settings;
  bool isEnabled = true;
  bool isStopped = false;
  Map<String, dynamic>? appliedConstraints;

  @override
  StreamTrackCallback? onEnded;

  @override
  String? get id => trackId;

  @override
  String? get kind => trackKind;

  @override
  bool get enabled => isEnabled;

  @override
  set enabled(bool value) {
    isEnabled = value;
  }

  @override
  Future<void> applyConstraints([Map<String, dynamic>? constraints]) async {
    appliedConstraints = constraints;
  }

  @override
  Map<String, dynamic> getSettings() =>
      settings ??
      (trackKind == 'video' ? const {'width': 1920, 'height': 1080} : const {});

  @override
  Future<void> stop() async {
    isStopped = true;
    callLog?.add('track.stop:$trackId');
  }
}

class _FakeMediaStream extends Fake implements MediaStream {
  _FakeMediaStream(
    this.streamId, {
    List<MediaStreamTrack> audioTracks = const [],
    List<MediaStreamTrack> videoTracks = const [],
    this.callLog,
  }) : _audioTracks = List<MediaStreamTrack>.of(audioTracks),
       _videoTracks = List<MediaStreamTrack>.of(videoTracks);

  final String streamId;
  final List<MediaStreamTrack> _audioTracks;
  final List<MediaStreamTrack> _videoTracks;
  final List<String>? callLog;
  bool disposed = false;

  @override
  String get id => streamId;

  @override
  String get ownerTag => 'local';

  @override
  List<MediaStreamTrack> getAudioTracks() => _audioTracks;

  @override
  List<MediaStreamTrack> getVideoTracks() => _videoTracks;

  @override
  List<MediaStreamTrack> getTracks() => [..._videoTracks, ..._audioTracks];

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
    callLog?.add('stream.addTrack:${track.id}:native=$addToNative');
  }

  @override
  Future<void> dispose() async {
    disposed = true;
    callLog?.add('stream.dispose:$streamId');
  }
}

class _FakeVideoRenderer extends RTCVideoRenderer {
  _FakeVideoRenderer({this.asyncFrameDimensions = false});

  final bool asyncFrameDimensions;
  bool initialized = false;
  bool isDisposed = false;
  MediaStream? attachedStream;

  @override
  int? get textureId => initialized && !isDisposed ? 1 : null;

  @override
  bool get renderVideo => initialized && !isDisposed && attachedStream != null;

  @override
  MediaStream? get srcObject => attachedStream;

  @override
  set srcObject(MediaStream? stream) {
    attachedStream = stream;
    if (stream == null) {
      value = RTCVideoValue.empty;
    } else if (asyncFrameDimensions) {
      value = value.copyWith(renderVideo: true);
    } else {
      value = value.copyWith(width: 1920, height: 1080, renderVideo: true);
    }
  }

  @override
  Future<void> initialize() async {
    initialized = true;
  }

  @override
  Future<void> dispose() async {
    if (isDisposed) return;
    isDisposed = true;
    attachedStream = null;
    await super.dispose();
  }
}

class _FakePeerConnection extends Fake implements RTCPeerConnection {
  _FakePeerConnection({
    required this.configuration,
    required this.offerSdp,
    this.remoteDescriptionGate,
  });

  final Map<String, dynamic> configuration;
  final String offerSdp;
  final Completer<void>? remoteDescriptionGate;
  bool throwOnModifiedSetLocalDescription = false;
  final List<String> mediaSetupOrder = [];
  final List<_FakeTransceiver> transceiversList = [];
  final List<_FakeRtpSender> sendersList = [];
  final List<RTCIceCandidate> addedCandidates = [];
  RTCSessionDescription? localDescription;
  RTCSessionDescription? remoteDescription;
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
  Future<RTCRtpSender> addTrack(
    MediaStreamTrack track, [
    MediaStream? stream,
  ]) async {
    final kind = track.kind == 'audio'
        ? RTCRtpMediaType.RTCRtpMediaTypeAudio
        : RTCRtpMediaType.RTCRtpMediaTypeVideo;
    final mid = '${transceiversList.length}';
    mediaSetupOrder.add('addTrack:${track.kind}:mid=$mid');
    final transceiver = _FakeTransceiver(
      kind: kind,
      midValue: mid,
      directionValue: TransceiverDirection.SendRecv,
    );
    transceiversList.add(transceiver);
    final sender = _FakeRtpSender(track: track);
    sendersList.add(sender);
    return sender;
  }

  @override
  Future<RTCRtpTransceiver> addTransceiver({
    MediaStreamTrack? track,
    RTCRtpMediaType? kind,
    RTCRtpTransceiverInit? init,
  }) async {
    final resolvedKind =
        kind ??
        (track?.kind == 'audio'
            ? RTCRtpMediaType.RTCRtpMediaTypeAudio
            : RTCRtpMediaType.RTCRtpMediaTypeVideo);
    final mid = '${transceiversList.length}';
    final label = resolvedKind == RTCRtpMediaType.RTCRtpMediaTypeAudio
        ? 'audio'
        : 'video';
    final direction = init?.direction ?? TransceiverDirection.SendOnly;
    final trackTag = track != null ? ':track=${track.id}' : '';
    mediaSetupOrder.add(
      'addTransceiver:$label:mid=$mid:${direction.name}$trackTag',
    );
    _FakeRtpSender? sender;
    if (track != null) {
      sender = _FakeRtpSender(track: track);
      sendersList.add(sender);
    }
    final transceiver = _FakeTransceiver(
      kind: resolvedKind,
      midValue: mid,
      directionValue: direction,
      senderValue: sender,
      streamIds: init?.streams?.map((s) => s.id).toList() ?? const [],
    );
    transceiversList.add(transceiver);
    return transceiver;
  }

  @override
  Future<List<RTCRtpTransceiver>> getTransceivers() async => transceiversList;

  @override
  Future<List<RTCRtpSender>> getSenders() async => sendersList;

  Map<String, dynamic>? createOfferConstraints;

  @override
  Future<RTCSessionDescription> createOffer([
    Map<String, dynamic>? constraints,
  ]) async {
    createOfferConstraints = constraints;
    mediaSetupOrder.add('createOffer');
    return RTCSessionDescription(offerSdp, 'offer');
  }

  @override
  Future<void> setLocalDescription(RTCSessionDescription description) async {
    if (throwOnModifiedSetLocalDescription && description.sdp != offerSdp) {
      throw Exception('INVALID_MODIFICATION: modified local description');
    }
    localDescription = description;
    mediaSetupOrder.add('setLocalDescription');
  }

  @override
  Future<void> setRemoteDescription(RTCSessionDescription description) async {
    if (remoteDescriptionGate != null) {
      await remoteDescriptionGate!.future;
    }
    remoteDescription = description;
    mediaSetupOrder.add('setRemoteDescription');
  }

  @override
  Future<void> addCandidate(RTCIceCandidate candidate) async {
    addedCandidates.add(candidate);
    mediaSetupOrder.add('addCandidate:${candidate.candidate}');
  }

  @override
  Future<void> close() async {
    closed = true;
    mediaSetupOrder.add('close');
  }

  @override
  Future<void> dispose() async {
    disposed = true;
    mediaSetupOrder.add('dispose');
  }
}

class _FakePublisherAndroidSessionService
    implements AndroidSessionServiceGateway {
  _FakePublisherAndroidSessionService({this.isSupported = true, this.callLog});

  @override
  final bool isSupported;

  final List<String>? callLog;
  final syncedStates = <AndroidSessionNotificationState>[];
  int permissionRequests = 0;
  int stopCalls = 0;
  bool nextSyncResult = true;
  bool? nextProjectionSyncResult;
  Completer<bool>? projectionSyncGate;
  final _actions = StreamController<AndroidSessionServiceAction>.broadcast();

  void emitAction(AndroidSessionServiceAction action) {
    _actions.add(action);
  }

  Future<void> dispose() => _actions.close();

  @override
  Stream<AndroidSessionServiceAction> get actions => _actions.stream;

  @override
  Future<bool> requestNotificationPermission() async {
    permissionRequests++;
    return true;
  }

  @override
  Future<bool> syncSession(AndroidSessionNotificationState state) async {
    syncedStates.add(state);
    callLog?.add(
      'syncSession:${state.includeMediaProjection}:${state.isSharingScreen}',
    );
    if (state.includeMediaProjection && projectionSyncGate != null) {
      return projectionSyncGate!.future;
    }
    if (state.includeMediaProjection && nextProjectionSyncResult != null) {
      return nextProjectionSyncResult!;
    }
    return nextSyncResult;
  }

  @override
  Future<void> stopSession() async {
    stopCalls++;
    callLog?.add('stopSession');
  }
}

class _FakePublisherMicrophonePermission
    implements MicrophonePermissionGateway {
  _FakePublisherMicrophonePermission({
    this.status = MicrophonePermissionStatus.granted,
    this.callLog,
  });

  @override
  bool get enforcesRuntimePermission => true;

  MicrophonePermissionStatus status;
  final List<String>? callLog;
  int requestCalls = 0;

  @override
  Future<MicrophonePermissionStatus> request() async {
    requestCalls++;
    callLog?.add('requestMicrophonePermission');
    return status;
  }

  @override
  Future<bool> openSettings() async => true;
}

class _FakePublisherWebRtcBindings extends WebRtcBindings {
  _FakePublisherWebRtcBindings({
    List<DesktopCapturerSource>? sources,
    _FakeMediaStream? displayStream,
    this.remoteDescriptionGate,
    this.offerSdp,
    this.callLog,
    this.capturePermissionGranted = true,
    this.capabilities = ScreenAudioCapabilities.unsupported,
    this.hostScreenAudioTrack,
    this.hostScreenAudioGate,
    this.asyncRendererFrameDimensions = false,
  }) : sources =
           sources ??
           [
             DesktopSourceEntry(
               id: 'screen:0',
               name: 'Entire Screen',
               type: SourceType.Screen,
             ),
             DesktopSourceEntry(
               id: 'window:42',
               name: 'Code Editor',
               type: SourceType.Window,
             ),
           ],
       displayStream =
           displayStream ??
           _FakeMediaStream(
             'local-display-stream',
             videoTracks: [
               _FakeMediaStreamTrack(
                 trackId: 'video-0',
                 trackKind: 'video',
                 callLog: callLog,
               ),
             ],
             callLog: callLog,
           );

  final List<DesktopCapturerSource> sources;
  final _FakeMediaStream displayStream;
  final Completer<void>? remoteDescriptionGate;
  final String? offerSdp;
  final List<String>? callLog;
  bool capturePermissionGranted;
  ScreenAudioCapabilities capabilities;
  MediaStreamTrack? hostScreenAudioTrack;
  Completer<MediaStreamTrack?>? hostScreenAudioGate;
  final bool asyncRendererFrameDimensions;
  Exception? capturePermissionError;
  Exception? displayMediaError;
  bool throwOnModifiedSetLocalDescription = false;
  final List<_FakePeerConnection> createdPeers = [];
  final List<_FakeVideoRenderer> createdRenderers = [];
  final List<({String sourceId, SourceType sourceType, String streamId})>
  hostAudioStartCalls = [];
  final List<String?> hostAudioStopCalls = [];
  void Function(String trackId)? hostAudioEndedHandler;
  Map<String, dynamic>? lastDisplayMediaConstraints;
  int capabilityRequests = 0;
  int capturePermissionRequests = 0;
  int displayMediaRequests = 0;

  void emitHostAudioEnded(String trackId) {
    hostAudioEndedHandler?.call(trackId);
  }

  @override
  Future<ScreenAudioCapabilities> getScreenAudioCapabilities() async {
    capabilityRequests++;
    return capabilities;
  }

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
    callLog?.add(
      'hostAudio.start:$sourceId:${sourceType == SourceType.Window ? 'window' : 'screen'}:$streamId',
    );
    if (hostScreenAudioGate != null) {
      return hostScreenAudioGate!.future;
    }
    return hostScreenAudioTrack;
  }

  @override
  Future<void> stopHostScreenAudioCapture({String? trackId}) async {
    hostAudioStopCalls.add(trackId);
    callLog?.add('hostAudio.stop:${trackId ?? ''}');
  }

  @override
  void setHostScreenAudioEndedHandler(void Function(String trackId)? handler) {
    hostAudioEndedHandler = handler;
  }

  @override
  Future<List<DesktopCapturerSource>> getDesktopSources({
    List<SourceType> types = const [SourceType.Screen, SourceType.Window],
    ThumbnailSize? thumbnailSize,
  }) async {
    return sources.where((s) => types.contains(s.type)).toList();
  }

  @override
  Future<bool> requestCapturePermission() async {
    capturePermissionRequests++;
    callLog?.add('requestCapturePermission');
    if (capturePermissionError != null) {
      throw capturePermissionError!;
    }
    return capturePermissionGranted;
  }

  @override
  Future<MediaStream> getDisplayMedia(
    Map<String, dynamic> mediaConstraints,
  ) async {
    displayMediaRequests++;
    callLog?.add('getDisplayMedia');
    lastDisplayMediaConstraints = mediaConstraints;
    if (displayMediaError != null) {
      throw displayMediaError!;
    }
    return displayStream;
  }

  @override
  Future<RTCPeerConnection> createPeer(
    Map<String, dynamic> configuration, [
    Map<String, dynamic> constraints = const {},
  ]) async {
    final peer = _FakePeerConnection(
      configuration: configuration,
      offerSdp: offerSdp ?? _samplePublisherRawOfferSdp,
      remoteDescriptionGate: remoteDescriptionGate,
    )..throwOnModifiedSetLocalDescription = throwOnModifiedSetLocalDescription;
    createdPeers.add(peer);
    return peer;
  }

  @override
  RTCVideoRenderer createVideoRenderer() {
    final renderer = _FakeVideoRenderer(
      asyncFrameDimensions: asyncRendererFrameDimensions,
    );
    createdRenderers.add(renderer);
    return renderer;
  }

  @override
  Future<MediaStream> createMediaStream(String label) async {
    return _FakeMediaStream(label);
  }

  @override
  Future<RTCRtpCapabilities?> getVideoReceiverCapabilities() async => null;

  @override
  Future<RTCRtpCapabilities?> getVideoSenderCapabilities() async {
    return RTCRtpCapabilities(
      codecs: [
        RTCRtpCodecCapability(
          clockRate: 90000,
          mimeType: 'video/H264',
          sdpFmtpLine: 'profile-level-id=42e01f',
        ),
        RTCRtpCodecCapability(clockRate: 90000, mimeType: 'video/rtx'),
        RTCRtpCodecCapability(clockRate: 90000, mimeType: 'video/VP8'),
        RTCRtpCodecCapability(clockRate: 90000, mimeType: 'video/rtx'),
        RTCRtpCodecCapability(clockRate: 90000, mimeType: 'video/ulpfec'),
      ],
      headerExtensions: const [],
      fecMechanisms: const [],
    );
  }

  @override
  Future<void> setTrackVolume(double volume, MediaStreamTrack track) async {}
}

/// The offer libwebrtc writes for a publisher: VP8 first (codec preferences),
/// then H.264, video MID 0 and a send-only audio section at MID 1.
const _samplePublisherRawOfferSdp =
    'v=0\r\n'
    'o=- 10 2 IN IP4 127.0.0.1\r\n'
    's=-\r\n'
    't=0 0\r\n'
    'a=group:BUNDLE 0 1\r\n'
    'm=video 9 UDP/TLS/RTP/SAVPF 96 97 102 103\r\n'
    'c=IN IP4 0.0.0.0\r\n'
    'a=mid:0\r\n'
    'a=sendonly\r\n'
    'a=rtpmap:96 VP8/90000\r\n'
    'a=rtcp-fb:96 nack\r\n'
    'a=rtpmap:97 rtx/90000\r\n'
    'a=fmtp:97 apt=96\r\n'
    'a=rtpmap:102 H264/90000\r\n'
    'a=fmtp:102 profile-level-id=42e01f\r\n'
    'a=rtpmap:103 rtx/90000\r\n'
    'a=fmtp:103 apt=102\r\n'
    'm=audio 9 UDP/TLS/RTP/SAVPF 111\r\n'
    'c=IN IP4 0.0.0.0\r\n'
    'a=mid:1\r\n'
    'a=sendonly\r\n'
    'a=rtpmap:111 opus/48000/2\r\n';

const _sampleViewerAnswerSdp =
    'v=0\r\n'
    'o=- 20 2 IN IP4 127.0.0.1\r\n'
    's=-\r\n'
    't=0 0\r\n'
    'a=group:BUNDLE 0 1\r\n'
    'm=video 9 UDP/TLS/RTP/SAVPF 96 97\r\n'
    'c=IN IP4 0.0.0.0\r\n'
    'a=mid:0\r\n'
    'a=recvonly\r\n'
    'a=rtpmap:96 VP8/90000\r\n'
    'a=rtpmap:97 rtx/90000\r\n'
    'a=fmtp:97 apt=96\r\n'
    'm=audio 9 UDP/TLS/RTP/SAVPF 111\r\n'
    'c=IN IP4 0.0.0.0\r\n'
    'a=mid:1\r\n'
    'a=recvonly\r\n'
    'a=rtpmap:111 opus/48000/2\r\n';

Future<void> _pumpEventQueue() async {
  for (var i = 0; i < 6; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  group('StreamPublisherController', () {
    test('enumerates desktop sources, captures local display stream, and auto-stops when video track onEnded fires', () async {
      final events = StreamController<CoreEvent>.broadcast();
      final core = _FakeCoreSession(events);
      final bindings = _FakePublisherWebRtcBindings();

      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          webRtcBindingsProvider.overrideWithValue(bindings),
        ],
      );
      addTearDown(() async {
        await events.close();
        container.dispose();
      });

      container.read(sessionViewProvider);
      events.add(
        const CoreEvent.state(
          state: CoreSessionState.connected(
            clientId: 1,
            channelId: 5,
            screenShareSupported: true,
          ),
        ),
      );
      await _pumpEventQueue();

      final publisher = container.read(streamPublisherProvider.notifier);
      final sources = await publisher.getDesktopSources();
      expect(sources, hasLength(2));
      expect(sources.first.id, 'screen:0');
      expect(sources.last.id, 'window:42');

      final started = await container
          .read(sessionViewProvider.notifier)
          .startScreenShare(
            sourceId: 'window:42',
            sourceName: 'Code Editor',
            resolution: ScreenShareResolutionPreset.p720,
            frameRate: ScreenShareFrameRatePreset.fps60,
          );
      expect(started, isTrue);
      expect(defaultMaxStreamViewers(), 0);
      expect(core.startedShares, [
        (name: 'Code Editor', audio: false, bitrate: 5000, viewerLimit: 0),
      ]);

      events.add(
        const CoreEvent.screenSharePublished(streamId: 'pub-stream-1'),
      );
      await _pumpEventQueue();

      final pubState = container.read(streamPublisherProvider);
      expect(pubState.isActive, isTrue);
      expect(pubState.streamId, 'pub-stream-1');
      expect(pubState.sourceName, 'Code Editor');
      expect(pubState.resolution, ScreenShareResolutionPreset.p720);
      expect(pubState.frameRate, ScreenShareFrameRatePreset.fps60);

      // Simulate user clicking "Stop sharing" in the native OS banner.
      final videoTrack =
          bindings.displayStream.getVideoTracks().single
              as _FakeMediaStreamTrack;
      expect(videoTrack.onEnded, isNotNull);
      videoTrack.onEnded!();
      await _pumpEventQueue();

      expect(core.stopShareCalls, 1);
      expect(container.read(streamPublisherProvider).isActive, isFalse);
      expect(bindings.displayStream.disposed, isTrue);
      expect(videoTrack.isStopped, isTrue);
    });

    test('manages 1-to-N viewer PeerConnections with strict MID 0=video, MID 1=audio, MAINTAIN_RESOLUTION, VP8 priority, and max viewer cap', () async {
      final events = StreamController<CoreEvent>.broadcast();
      final core = _FakeCoreSession(events);
      final remoteGate = Completer<void>();
      final bindings = _FakePublisherWebRtcBindings(
        remoteDescriptionGate: remoteGate,
      );

      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          webRtcBindingsProvider.overrideWithValue(bindings),
        ],
      );
      addTearDown(() async {
        await events.close();
        container.dispose();
      });

      container.read(sessionViewProvider);
      events.add(
        const CoreEvent.state(
          state: CoreSessionState.connected(
            clientId: 1,
            channelId: 5,
            screenShareSupported: true,
          ),
        ),
      );
      await _pumpEventQueue();

      await container
          .read(streamPublisherProvider.notifier)
          .startScreenShare(
            sourceId: 'screen:0',
            sourceName: 'Entire Screen',
            resolution: ScreenShareResolutionPreset.p1080,
            frameRate: ScreenShareFrameRatePreset.fps30,
            maxViewers: 5,
          );
      events.add(
        const CoreEvent.screenSharePublished(streamId: 'pub-stream-2'),
      );
      await _pumpEventQueue();

      // 1. Viewer 101 joins.
      events.add(
        const CoreEvent.streamViewerJoinRequested(
          streamId: 'pub-stream-2',
          viewerClid: 101,
        ),
      );
      await _pumpEventQueue();

      expect(bindings.createdPeers, hasLength(1));
      final peer101 = bindings.createdPeers.first;

      // Verify strict MID order: video added first (MID 0, SendOnly), audio SendOnly transceiver second (MID 1).
      expect(peer101.mediaSetupOrder, [
        'addTransceiver:video:mid=0:SendOnly:track=video-0',
        'addTransceiver:audio:mid=1:SendOnly',
        'createOffer',
        'setLocalDescription',
      ]);
      expect(
        peer101.transceiversList.every((t) => t.setDirectionCalls == 0),
        isTrue,
      );

      // flutter_webrtc's default SDP constraints add recvonly audio/video
      // sections; the TS6 client does not answer such a four-section offer.
      final offerConstraints = peer101.createOfferConstraints;
      expect(offerConstraints?['mandatory'], isEmpty);
      expect(offerConstraints?['optional'], isEmpty);

      // Verify video RtpSender parameters: default degradationPreference = MAINTAIN_FRAMERATE.
      final sender101 = peer101.sendersList.single;
      expect(
        sender101.updatedParameters?.degradationPreference,
        RTCDegradationPreference.MAINTAIN_FRAMERATE,
      );
      expect(
        sender101.updatedParameters?.encodings?.single.maxBitrate,
        8000 * 1000,
      );
      expect(sender101.updatedParameters?.encodings?.single.maxFramerate, 30);
      expect(
        sender101.updatedParameters?.encodings?.single.scaleResolutionDownBy,
        1.0,
      );

      // The offer is libwebrtc's own, sent unchanged; codec preferences already
      // kept it to VP8/H.264 so no rewriting is needed.
      expect(core.joinResponses, hasLength(1));
      final response101 = core.joinResponses.single;
      expect(response101.viewerClid, 101);
      expect(response101.accept, isTrue);
      expect(response101.offerSdp, _samplePublisherRawOfferSdp);
      expect(
        inspectSdpMediaLayout(response101.offerSdp).isTs6Compatible,
        isTrue,
      );

      // 2. Early ICE candidate from viewer 101 arrives before Answer setRemoteDescription completes.
      events.add(
        const CoreEvent.publisherSignalReceived(
          streamId: 'pub-stream-2',
          viewerClid: 101,
          signal: PublisherSignal.iceCandidate(
            sdp: 'candidate:viewer101 1 UDP 2122252543 192.0.2.10 50000 typ host',
            mid: '0',
            mLine: 0,
          ),
        ),
      );
      events.add(
        const CoreEvent.publisherSignalReceived(
          streamId: 'pub-stream-2',
          viewerClid: 101,
          signal: PublisherSignal.answer(sdp: _sampleViewerAnswerSdp),
        ),
      );
      await _pumpEventQueue();
      expect(peer101.addedCandidates, isEmpty);

      remoteGate.complete();
      await _pumpEventQueue();
      expect(peer101.remoteDescription?.type, 'answer');
      expect(peer101.remoteDescription?.sdp, _sampleViewerAnswerSdp);
      expect(peer101.addedCandidates, hasLength(1));
      expect(
        peer101.addedCandidates.single.candidate,
        'candidate:viewer101 1 UDP 2122252543 192.0.2.10 50000 typ host',
      );

      // 3. Add 4 more viewers (102, 103, 104, 105) -> reaches maxViewers (5).
      for (final clid in [102, 103, 104, 105]) {
        events.add(
          CoreEvent.streamViewerJoinRequested(
            streamId: 'pub-stream-2',
            viewerClid: clid,
          ),
        );
      }
      await _pumpEventQueue();

      expect(container.read(streamPublisherProvider).viewerCount, 5);
      expect(container.read(streamPublisherProvider).viewerIds, {
        101,
        102,
        103,
        104,
        105,
      });
      expect(bindings.createdPeers, hasLength(5));

      // 4. 6th viewer (106) requests to join -> Rust respondStreamJoinRequest rejects at limit,
      // and publisher cleans up the tentative PeerConnection for viewer 106.
      events.add(
        const CoreEvent.streamViewerJoinRequested(
          streamId: 'pub-stream-2',
          viewerClid: 106,
        ),
      );
      await _pumpEventQueue();

      expect(bindings.createdPeers, hasLength(6));
      expect(bindings.createdPeers[5].closed, isTrue);
      expect(bindings.createdPeers[5].disposed, isTrue);
      expect(container.read(streamPublisherProvider).viewerCount, 5);
      expect(container.read(streamPublisherProvider).viewerIds, {
        101,
        102,
        103,
        104,
        105,
      });
      expect(core.kickedViewers, contains(106));

      // 5. Viewer 102 leaves and viewer 103 ICE fails -> only 102 & 103 are closed; 101, 104, 105 stay active.
      final peer102 = bindings.createdPeers[1];
      final peer103 = bindings.createdPeers[2];
      events.add(
        const CoreEvent.streamViewerLeft(
          streamId: 'pub-stream-2',
          viewerClid: 102,
        ),
      );
      peer103.onIceConnectionState?.call(
        RTCIceConnectionState.RTCIceConnectionStateFailed,
      );
      await _pumpEventQueue();

      expect(peer102.closed, isTrue);
      expect(peer103.closed, isTrue);
      expect(peer101.closed, isFalse);
      expect(container.read(streamPublisherProvider).viewerIds, {
        101,
        104,
        105,
      });

      // 6. Channel move stops screen share and disposes all remaining viewer peers and local stream.
      events.add(
        const CoreEvent.clientMoved(
          client: ClientView(id: 1, nickname: 'Me', uid: 'self', channelId: 9),
        ),
      );
      await _pumpEventQueue();

      expect(container.read(streamPublisherProvider).isActive, isFalse);
      expect(container.read(streamPublisherProvider).viewerCount, 0);
      for (final peer in bindings.createdPeers) {
        expect(peer.closed, isTrue);
        expect(peer.disposed, isTrue);
      }
      expect(bindings.displayStream.disposed, isTrue);
    });

    test('holds local ICE candidates until the viewer Answer is applied and swallows server error id=5636', () async {
      final events = StreamController<CoreEvent>.broadcast();
      final core = _FakeCoreSession(events)
        ..respondJoinRequestGate = Completer<void>();
      final bindings = _FakePublisherWebRtcBindings();

      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          webRtcBindingsProvider.overrideWithValue(bindings),
        ],
      );
      addTearDown(() async {
        await events.close();
        container.dispose();
      });

      container.read(sessionViewProvider);
      events.add(
        const CoreEvent.state(
          state: CoreSessionState.connected(
            clientId: 1,
            channelId: 5,
            screenShareSupported: true,
          ),
        ),
      );
      await _pumpEventQueue();

      await container
          .read(sessionViewProvider.notifier)
          .startScreenShare(sourceId: 'screen:0', sourceName: 'Entire Screen');
      events.add(
        const CoreEvent.screenSharePublished(streamId: 'pub-stream-ice'),
      );
      await _pumpEventQueue();

      // Viewer 201 requests to join; respondStreamJoinRequest is gated.
      events.add(
        const CoreEvent.streamViewerJoinRequested(
          streamId: 'pub-stream-ice',
          viewerClid: 201,
        ),
      );
      await _pumpEventQueue();

      final peer = bindings.createdPeers.single;
      // Native WebRTC fires onIceCandidate immediately after setLocalDescription,
      // before respondStreamJoinRequest has finished on the server.
      peer.onIceCandidate?.call(
        RTCIceCandidate(
          'candidate:early-local 1 UDP 2122252543 198.51.100.8 50000 typ host',
          '0',
          0,
        ),
      );
      await _pumpEventQueue();

      // Must NOT be sent before the viewer's Answer establishes the remote description!
      expect(core.joinResponses, isEmpty);
      expect(core.sentPublisherCandidates, isEmpty);

      // Completing respondStreamJoinRequest sends the offer but still keeps the
      // candidate buffered: the viewer has no peer for it yet.
      core.respondJoinRequestGate!.complete();
      await _pumpEventQueue();

      expect(core.joinResponses, hasLength(1));
      expect(core.sentPublisherCandidates, isEmpty);

      // The Answer arrives -> buffered candidate flushes in order.
      events.add(
        const CoreEvent.publisherSignalReceived(
          streamId: 'pub-stream-ice',
          viewerClid: 201,
          signal: PublisherSignal.answer(sdp: _sampleViewerAnswerSdp),
        ),
      );
      await _pumpEventQueue();

      expect(core.sentPublisherCandidates, [
        (
          viewerClid: 201,
          sdp: 'candidate:early-local 1 UDP 2122252543 198.51.100.8 50000 typ host',
          mid: '0',
          mLine: 0,
        ),
      ]);

      // Late ICE candidate when server returns id=5636 ("You are not participating in this stream")
      // must be caught gracefully and never throw an unhandled exception.
      core.sendPublisherCandidateError = const CoreError.connection(
        message: 'TeamSpeak server error: You are not participating in this stream (id=5636)',
      );
      peer.onIceCandidate?.call(
        RTCIceCandidate(
          'candidate:late-local 1 UDP 2122252543 198.51.100.8 50001 typ host',
          '0',
          0,
        ),
      );
      await _pumpEventQueue();
    });

    test('passes raw Answer SDP to setRemoteDescription without normalization or audio injection and reapplies video sender parameters', () async {
      final events = StreamController<CoreEvent>.broadcast();
      final coreSession = _FakeCoreSession(events);
      final bindings = _FakePublisherWebRtcBindings();
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(coreSession),
          webRtcBindingsProvider.overrideWithValue(bindings),
        ],
      );
      addTearDown(() async {
        await events.close();
        container.dispose();
      });

      container.read(sessionViewProvider);
      events.add(
        const CoreEvent.state(
          state: CoreSessionState.connected(
            clientId: 1,
            channelId: 5,
            screenShareSupported: true,
          ),
        ),
      );
      await _pumpEventQueue();

      // 1. Start sharing and become active
      await container
          .read(streamPublisherProvider.notifier)
          .startScreenShare(
            sourceId: 'screen:0',
            sourceName: 'Entire Screen',
            resolution: ScreenShareResolutionPreset.p1080,
            frameRate: ScreenShareFrameRatePreset.fps30,
            maxViewers: 5,
          );
      events.add(
        const CoreEvent.screenSharePublished(streamId: 'pub-stream-4'),
      );
      await _pumpEventQueue();

      // 2. Viewer 301 requests join
      events.add(
        const CoreEvent.streamViewerJoinRequested(
          streamId: 'pub-stream-4',
          viewerClid: 301,
        ),
      );
      await _pumpEventQueue();

      expect(coreSession.joinResponses, hasLength(1));
      final joinResponse = coreSession.joinResponses.single;
      expect(joinResponse.viewerClid, 301);
      expect(joinResponse.accept, isTrue);

      // The offer is libwebrtc's own, with the TS6 media layout (MID 0 video, MID 1 audio).
      expect(joinResponse.offerSdp, _samplePublisherRawOfferSdp);
      final layout = inspectSdpMediaLayout(joinResponse.offerSdp);
      expect(layout.isTs6Compatible, isTrue);
      expect(layout.videoMid, '0');
      expect(layout.audioMid, '1');

      final peer301 = bindings.createdPeers.single;

      // 3. Raw Answer SDP without m=audio and non-VP8 payload order
      const rawVideoOnlyAnswerSdp =
          'v=0\r\n'
          'o=- 300 2 IN IP4 127.0.0.1\r\n'
          's=-\r\n'
          't=0 0\r\n'
          'm=video 9 UDP/TLS/RTP/SAVPF 102 103 96 97\r\n'
          'c=IN IP4 0.0.0.0\r\n'
          'a=mid:0\r\n'
          'a=recvonly\r\n'
          'a=rtpmap:102 H264/90000\r\n'
          'a=rtpmap:103 rtx/90000\r\n'
          'a=fmtp:103 apt=102\r\n'
          'a=rtpmap:96 VP8/90000\r\n'
          'a=rtpmap:97 rtx/90000\r\n'
          'a=fmtp:97 apt=96\r\n';

      events.add(
        const CoreEvent.publisherSignalReceived(
          streamId: 'pub-stream-4',
          viewerClid: 301,
          signal: PublisherSignal.answer(sdp: rawVideoOnlyAnswerSdp),
        ),
      );
      await _pumpEventQueue();

      // Must match raw Answer SDP byte-for-byte; MUST NOT inject m=audio or reorder codecs
      expect(peer301.remoteDescription?.type, 'answer');
      expect(peer301.remoteDescription?.sdp, rawVideoOnlyAnswerSdp);
      expect(peer301.remoteDescription?.sdp?.contains('m=audio'), isFalse);

      // Verify video sender parameters were reapplied after negotiation
      final videoSender = peer301.sendersList.first;
      expect(
        videoSender.updatedParameters?.degradationPreference,
        RTCDegradationPreference.MAINTAIN_FRAMERATE,
      );
      expect(
        videoSender.updatedParameters?.encodings?.single.maxBitrate,
        8000 * 1000,
      );
      expect(videoSender.updatedParameters?.encodings?.single.maxFramerate, 30);
    });

    test('prunes an over-long offer, and sends exactly the SDP that was applied locally', () async {
      final events = StreamController<CoreEvent>.broadcast();
      final core = _FakeCoreSession(events);
      // A raw offer far over the command line limit: the controller must rewrite
      // it first, and when the rewrite is rejected it must send the raw offer it
      // actually applied instead of a description the viewer never saw.
      final oversized = StringBuffer(_samplePublisherRawOfferSdp);
      for (var pt = 200; pt < 700; pt++) {
        oversized.write('a=rtpmap:$pt VP9/90000\r\n');
      }
      final bindings = _FakePublisherWebRtcBindings(
        offerSdp: oversized.toString(),
      )..throwOnModifiedSetLocalDescription = true;

      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          webRtcBindingsProvider.overrideWithValue(bindings),
        ],
      );
      addTearDown(() async {
        await events.close();
        container.dispose();
      });

      container.read(sessionViewProvider);
      events.add(
        const CoreEvent.state(
          state: CoreSessionState.connected(
            clientId: 1,
            channelId: 5,
            screenShareSupported: true,
          ),
        ),
      );
      await _pumpEventQueue();

      await container
          .read(sessionViewProvider.notifier)
          .startScreenShare(sourceId: 'screen:0', sourceName: 'Entire Screen');
      events.add(
        const CoreEvent.screenSharePublished(streamId: 'pub-stream-fallback'),
      );
      await _pumpEventQueue();

      events.add(
        const CoreEvent.streamViewerJoinRequested(
          streamId: 'pub-stream-fallback',
          viewerClid: 202,
        ),
      );
      await _pumpEventQueue();

      final peer202 = bindings.createdPeers.single;
      expect(core.joinResponses, hasLength(1));
      expect(core.joinResponses.single.accept, isTrue);
      // The viewer must receive the SDP that is actually applied locally; sending
      // the rejected pruned offer would make its Answer describe another session.
      expect(peer202.localDescription?.sdp, oversized.toString());
      expect(core.joinResponses.single.offerSdp, oversized.toString());
      expect(peer202.localDescription?.sdp, core.joinResponses.single.offerSdp);
    });

    test('applies Answer before ICE candidates in order', () async {
      final events = StreamController<CoreEvent>.broadcast();
      final core = _FakeCoreSession(events);
      final bindings = _FakePublisherWebRtcBindings();
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          webRtcBindingsProvider.overrideWithValue(bindings),
        ],
      );
      addTearDown(() async {
        await events.close();
        container.dispose();
      });

      container.read(sessionViewProvider);
      events.add(
        const CoreEvent.state(
          state: CoreSessionState.connected(
            clientId: 1,
            channelId: 5,
            screenShareSupported: true,
          ),
        ),
      );
      await _pumpEventQueue();
      await container
          .read(sessionViewProvider.notifier)
          .startScreenShare(sourceId: 'screen:0', sourceName: 'Entire Screen');
      events.add(
        const CoreEvent.screenSharePublished(streamId: 'pub-stream-order'),
      );
      await _pumpEventQueue();
      events.add(
        const CoreEvent.streamViewerJoinRequested(
          streamId: 'pub-stream-order',
          viewerClid: 404,
        ),
      );
      await _pumpEventQueue();

      const firstCandidate =
          'candidate:1 1 udp 2122260223 192.168.1.10 51000 typ host';
      const secondCandidate =
          'candidate:2 1 udp 2122260223 192.168.1.10 51001 typ host';

      // The official client's candidates may arrive before its Answer.
      events.add(
        const CoreEvent.publisherSignalReceived(
          streamId: 'pub-stream-order',
          viewerClid: 404,
          signal: PublisherSignal.iceCandidate(
            sdp: firstCandidate,
            mid: '0',
            mLine: 0,
          ),
        ),
      );
      events.add(
        const CoreEvent.publisherSignalReceived(
          streamId: 'pub-stream-order',
          viewerClid: 404,
          signal: PublisherSignal.iceCandidate(
            sdp: secondCandidate,
            mid: '1',
            mLine: 1,
          ),
        ),
      );
      await _pumpEventQueue();

      final peer = bindings.createdPeers.single;
      expect(
        peer.addedCandidates,
        isEmpty,
        reason: 'Answer has not been applied',
      );

      events.add(
        const CoreEvent.publisherSignalReceived(
          streamId: 'pub-stream-order',
          viewerClid: 404,
          signal: PublisherSignal.answer(sdp: _sampleViewerAnswerSdp),
        ),
      );
      await _pumpEventQueue();

      expect(peer.remoteDescription?.sdp, _sampleViewerAnswerSdp);
      expect(peer.addedCandidates.map((candidate) => candidate.candidate), [
        firstCandidate,
        secondCandidate,
      ]);
      expect(
        peer.mediaSetupOrder.indexOf('setRemoteDescription'),
        lessThan(peer.mediaSetupOrder.indexOf('addCandidate:$firstCandidate')),
      );

      peer.onConnectionState?.call(
        RTCPeerConnectionState.RTCPeerConnectionStateConnected,
      );
      await _pumpEventQueue();

      final state = container.read(streamPublisherProvider);
      expect(state.viewerIds, contains(404));
    });

    test('reports an explicit failure and releases the viewer when the Answer never arrives', () {
      fakeAsync((async) {
        final events = StreamController<CoreEvent>.broadcast();
        final core = _FakeCoreSession(events);
        final bindings = _FakePublisherWebRtcBindings();
        final container = ProviderContainer(
          overrides: [
            coreSessionProvider.overrideWithValue(core),
            webRtcBindingsProvider.overrideWithValue(bindings),
          ],
        );
        addTearDown(() async {
          await events.close();
          container.dispose();
        });

        void pump() {
          for (var i = 0; i < 6; i++) {
            async.elapse(const Duration(milliseconds: 1));
          }
        }

        container.read(sessionViewProvider);
        events.add(
          const CoreEvent.state(
            state: CoreSessionState.connected(
              clientId: 1,
              channelId: 5,
              screenShareSupported: true,
            ),
          ),
        );
        pump();
        container
            .read(sessionViewProvider.notifier)
            .startScreenShare(
              sourceId: 'screen:0',
              sourceName: 'Entire Screen',
            );
        pump();
        events.add(
          const CoreEvent.screenSharePublished(streamId: 'pub-stream-timeout'),
        );
        pump();
        events.add(
          const CoreEvent.streamViewerJoinRequested(
            streamId: 'pub-stream-timeout',
            viewerClid: 505,
          ),
        );
        pump();

        expect(
          container.read(streamPublisherProvider).viewerIds,
          contains(505),
        );

        async.elapse(defaultStreamNegotiationTimeout);
        pump();

        final state = container.read(streamPublisherProvider);
        expect(state.viewerIds, isEmpty);
        expect(bindings.createdPeers.single.closed, isTrue);
        expect(bindings.createdPeers.single.disposed, isTrue);
        expect(core.kickedViewers, [505]);
      });
    });

    test('orders H264 primary codecs first by default and VP8 primary codecs first when configured', () async {
      for (final configured in [null, ScreenShareCodecPreference.vp8]) {
        final events = StreamController<CoreEvent>.broadcast();
        final core = _FakeCoreSession(events);
        final bindings = _FakePublisherWebRtcBindings();

        final container = ProviderContainer(
          overrides: [
            coreSessionProvider.overrideWithValue(core),
            webRtcBindingsProvider.overrideWithValue(bindings),
            if (configured != null)
              preferencesStoreProvider.overrideWithValue(
                PreferencesStore.inMemory(
                  preferences: SessionPreferences(
                    nickname: 'TestUser',
                    screenShareCodec: configured,
                  ),
                ),
              ),
          ],
        );

        container.read(sessionViewProvider);
        events.add(
          const CoreEvent.state(
            state: CoreSessionState.connected(
              clientId: 1,
              channelId: 5,
              screenShareSupported: true,
            ),
          ),
        );
        await _pumpEventQueue();

        await container
            .read(sessionViewProvider.notifier)
            .startScreenShare(
              sourceId: 'screen:0',
              sourceName: 'Entire Screen',
            );
        events.add(
          const CoreEvent.screenSharePublished(streamId: 'pub-stream-codec'),
        );
        await _pumpEventQueue();

        events.add(
          const CoreEvent.streamViewerJoinRequested(
            streamId: 'pub-stream-codec',
            viewerClid: 606,
          ),
        );
        await _pumpEventQueue();

        final videoTransceiver =
            bindings.createdPeers.single.transceiversList.first;
        final expectedOrder = configured == ScreenShareCodecPreference.vp8
            ? ['video/VP8', 'video/H264']
            : ['video/H264', 'video/VP8'];
        final mimeOrder = videoTransceiver.preferredCodecs
            ?.map((c) => c.mimeType)
            .toList();
        expect(mimeOrder, expectedOrder);

        await events.close();
        container.dispose();
      }
    });

    test('computes scaleResolutionDownBy for Retina and 1080p sources and updates active viewers on resize', () async {
      expect(
        computeScaleResolutionDownBy(
          sourceWidth: 0,
          sourceHeight: 0,
          resolution: ScreenShareResolutionPreset.p720,
        ),
        1.0,
      );
      expect(
        computeScaleResolutionDownBy(
          sourceWidth: 1920,
          sourceHeight: 1080,
          resolution: ScreenShareResolutionPreset.p720,
        ),
        1.5,
      );
      expect(
        computeScaleResolutionDownBy(
          sourceWidth: 1920,
          sourceHeight: 1080,
          resolution: ScreenShareResolutionPreset.p1080,
        ),
        1.0,
      );
      expect(
        computeScaleResolutionDownBy(
          sourceWidth: 3024,
          sourceHeight: 1964,
          resolution: ScreenShareResolutionPreset.p720,
        ),
        closeTo(1964 / 720, 0.0001),
      );

      final events = StreamController<CoreEvent>.broadcast();
      final core = _FakeCoreSession(events);
      final bindings = _FakePublisherWebRtcBindings();

      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          webRtcBindingsProvider.overrideWithValue(bindings),
        ],
      );
      addTearDown(() async {
        await events.close();
        container.dispose();
      });

      container.read(sessionViewProvider);
      events.add(
        const CoreEvent.state(
          state: CoreSessionState.connected(
            clientId: 1,
            channelId: 5,
            screenShareSupported: true,
          ),
        ),
      );
      await _pumpEventQueue();

      await container
          .read(sessionViewProvider.notifier)
          .startScreenShare(
            sourceId: 'screen:0',
            sourceName: 'Entire Screen',
            resolution: ScreenShareResolutionPreset.p720,
            frameRate: ScreenShareFrameRatePreset.fps60,
          );
      events.add(
        const CoreEvent.screenSharePublished(streamId: 'pub-stream-scale'),
      );
      await _pumpEventQueue();

      events.add(
        const CoreEvent.streamViewerJoinRequested(
          streamId: 'pub-stream-scale',
          viewerClid: 808,
        ),
      );
      await _pumpEventQueue();

      // _FakeVideoRenderer reports 1920x1080 on srcObject assignment -> 720p scales down by 1.5x.
      final sender = bindings.createdPeers.single.sendersList.single;
      expect(
        sender.updatedParameters?.encodings?.single.maxBitrate,
        5000 * 1000,
      );
      expect(sender.updatedParameters?.encodings?.single.maxFramerate, 60);
      expect(
        sender.updatedParameters?.encodings?.single.scaleResolutionDownBy,
        1.5,
      );

      // When native capture later emits Retina dimensions via onResize, active viewer senders update.
      final renderer = bindings.createdRenderers.single;
      renderer.value = renderer.value.copyWith(width: 3024, height: 1964);
      renderer.onResize?.call();
      await _pumpEventQueue();

      expect(
        sender.updatedParameters?.encodings?.single.scaleResolutionDownBy,
        closeTo(1964 / 720, 0.0001),
      );
    });

    test(
      'does not block remote ICE candidates while local ICE candidates flush',
      () async {
        final events = StreamController<CoreEvent>.broadcast();
        final candidateGate = Completer<void>();
        final core = _FakeCoreSession(events)
          ..sendPublisherCandidateGate = candidateGate;
        final bindings = _FakePublisherWebRtcBindings();

        final container = ProviderContainer(
          overrides: [
            coreSessionProvider.overrideWithValue(core),
            webRtcBindingsProvider.overrideWithValue(bindings),
          ],
        );
        addTearDown(() async {
          if (!candidateGate.isCompleted) {
            candidateGate.complete();
          }
          await events.close();
          container.dispose();
        });

        container.read(sessionViewProvider);
        events.add(
          const CoreEvent.state(
            state: CoreSessionState.connected(
              clientId: 1,
              channelId: 5,
              screenShareSupported: true,
            ),
          ),
        );
        await _pumpEventQueue();
        await container
            .read(sessionViewProvider.notifier)
            .startScreenShare(
              sourceId: 'screen:0',
              sourceName: 'Entire Screen',
            );
        events.add(
          const CoreEvent.screenSharePublished(
            streamId: 'pub-stream-ice-filter',
          ),
        );
        await _pumpEventQueue();
        events.add(
          const CoreEvent.streamViewerJoinRequested(
            streamId: 'pub-stream-ice-filter',
            viewerClid: 707,
          ),
        );
        await _pumpEventQueue();

        final peer = bindings.createdPeers.single;
        peer.onIceCandidate?.call(RTCIceCandidate('', '0', 0));
        peer.onIceCandidate?.call(
          RTCIceCandidate(
            'candidate:1001 1 udp 1686052607 203.0.113.5 41234 typ srflx raddr 192.168.1.10 rport 54321',
            '0',
            0,
          ),
        );
        await _pumpEventQueue();

        // Answer starts async flush (blocked on candidateGate), then remote ICE arrives immediately.
        events.add(
          const CoreEvent.publisherSignalReceived(
            streamId: 'pub-stream-ice-filter',
            viewerClid: 707,
            signal: PublisherSignal.answer(sdp: _sampleViewerAnswerSdp),
          ),
        );
        events.add(
          const CoreEvent.publisherSignalReceived(
            streamId: 'pub-stream-ice-filter',
            viewerClid: 707,
            signal: PublisherSignal.iceCandidate(
              sdp: 'candidate:viewer707 1 udp 2122252543 198.51.100.20 50000 typ host',
              mid: '0',
              mLine: 0,
            ),
          ),
        );
        await _pumpEventQueue();

        // Remote ICE candidate must be applied even while local candidate flush is pending.
        expect(peer.addedCandidates.map((c) => c.candidate), [
          'candidate:viewer707 1 udp 2122252543 198.51.100.20 50000 typ host',
        ]);
        expect(core.sentPublisherCandidates, isEmpty);

        candidateGate.complete();
        await _pumpEventQueue();

        expect(core.sentPublisherCandidates, [
          (
            viewerClid: 707,
            sdp: 'candidate:1001 1 udp 1686052607 203.0.113.5 41234 typ srflx raddr 192.168.1.10 rport 54321',
            mid: '0',
            mLine: 0,
          ),
        ]);
      },
    );

    test('rebuilds RTCPeerConnection cleanly when an accepted viewer reconnects with or without prior left event', () async {
      final events = StreamController<CoreEvent>.broadcast();
      final core = _FakeCoreSession(events);
      final bindings = _FakePublisherWebRtcBindings();

      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          webRtcBindingsProvider.overrideWithValue(bindings),
        ],
      );
      addTearDown(() async {
        await events.close();
        container.dispose();
      });

      container.read(sessionViewProvider);
      events.add(
        const CoreEvent.state(
          state: CoreSessionState.connected(
            clientId: 1,
            channelId: 5,
            screenShareSupported: true,
          ),
        ),
      );
      await _pumpEventQueue();

      await container
          .read(sessionViewProvider.notifier)
          .startScreenShare(sourceId: 'screen:0', sourceName: 'Entire Screen');
      events.add(
        const CoreEvent.screenSharePublished(streamId: 'pub-stream-reconn'),
      );
      await _pumpEventQueue();

      // 1. Initial join & complete negotiation for viewer 909.
      events.add(
        const CoreEvent.streamViewerJoinRequested(
          streamId: 'pub-stream-reconn',
          viewerClid: 909,
        ),
      );
      await _pumpEventQueue();
      events.add(
        const CoreEvent.publisherSignalReceived(
          streamId: 'pub-stream-reconn',
          viewerClid: 909,
          signal: PublisherSignal.answer(sdp: _sampleViewerAnswerSdp),
        ),
      );
      await _pumpEventQueue();

      expect(bindings.createdPeers, hasLength(1));
      final peer1 = bindings.createdPeers[0];
      peer1.onConnectionState?.call(
        RTCPeerConnectionState.RTCPeerConnectionStateConnected,
      );
      await _pumpEventQueue();
      expect(core.joinResponses, hasLength(1));

      // 2. Reconnect path A: Actor emits StreamViewerLeft followed immediately by StreamViewerJoinRequested.
      events.add(
        const CoreEvent.streamViewerLeft(
          streamId: 'pub-stream-reconn',
          viewerClid: 909,
        ),
      );
      events.add(
        const CoreEvent.streamViewerJoinRequested(
          streamId: 'pub-stream-reconn',
          viewerClid: 909,
        ),
      );
      await _pumpEventQueue();

      expect(peer1.closed, isTrue);
      expect(peer1.disposed, isTrue);
      expect(bindings.createdPeers, hasLength(2));
      final peer2 = bindings.createdPeers[1];
      expect(peer2.closed, isFalse);
      expect(core.joinResponses, hasLength(2));
      expect(core.joinResponses.last.viewerClid, 909);
      expect(core.joinResponses.last.accept, isTrue);
      expect(container.read(streamPublisherProvider).viewerIds, {909});

      // Complete negotiation on peer2.
      events.add(
        const CoreEvent.publisherSignalReceived(
          streamId: 'pub-stream-reconn',
          viewerClid: 909,
          signal: PublisherSignal.answer(sdp: _sampleViewerAnswerSdp),
        ),
      );
      events.add(
        const CoreEvent.publisherSignalReceived(
          streamId: 'pub-stream-reconn',
          viewerClid: 909,
          signal: PublisherSignal.iceCandidate(
            sdp: 'candidate:reconn2 1 udp 1 198.51.100.30 50002 typ host',
            mid: '0',
            mLine: 0,
          ),
        ),
      );
      await _pumpEventQueue();
      expect(peer2.remoteDescription?.sdp, _sampleViewerAnswerSdp);
      expect(peer2.addedCandidates.map((c) => c.candidate), [
        'candidate:reconn2 1 udp 1 198.51.100.30 50002 typ host',
      ]);

      // 3. Reconnect path B: Direct StreamViewerJoinRequested without prior StreamViewerLeft.
      events.add(
        const CoreEvent.streamViewerJoinRequested(
          streamId: 'pub-stream-reconn',
          viewerClid: 909,
        ),
      );
      await _pumpEventQueue();

      expect(peer2.closed, isTrue);
      expect(peer2.disposed, isTrue);
      expect(bindings.createdPeers, hasLength(3));
      final peer3 = bindings.createdPeers[2];
      expect(peer3.closed, isFalse);
      expect(peer3.disposed, isFalse);
      expect(core.joinResponses, hasLength(3));
      expect(container.read(streamPublisherProvider).viewerIds, {909});
    });

    test('Android screen share runs consent -> awaited FGS promotion -> getDisplayMedia, preserves projection across voice updates, and rescales portrait/rotated frames', () async {
      final callLog = <String>[];
      final events = StreamController<CoreEvent>.broadcast(sync: true);
      final core = _FakeCoreSession(events, callLog: callLog);
      final bindings = _FakePublisherWebRtcBindings(callLog: callLog);
      final projectionGate = Completer<bool>();
      final androidService = _FakePublisherAndroidSessionService(
        isSupported: true,
        callLog: callLog,
      )..projectionSyncGate = projectionGate;

      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          webRtcBindingsProvider.overrideWithValue(bindings),
          androidSessionServiceProvider.overrideWithValue(androidService),
        ],
      );
      addTearDown(() async {
        if (!projectionGate.isCompleted) {
          projectionGate.complete(false);
        }
        container.dispose();
        await androidService.dispose();
        await events.close();
      });

      final sub = container.listen(sessionViewProvider, (_, _) {});
      addTearDown(sub.close);

      events.add(
        const CoreEvent.state(
          state: CoreSessionState.connected(
            clientId: 1,
            channelId: 5,
            screenShareSupported: true,
          ),
        ),
      );
      await _pumpEventQueue();
      callLog.clear();

      final startFuture = container
          .read(sessionViewProvider.notifier)
          .startScreenShare(
            sourceId: androidScreenShareSourceId,
            sourceName: 'Device screen',
            resolution: ScreenShareResolutionPreset.p720,
            frameRate: ScreenShareFrameRatePreset.fps60,
            audio: true,
          );
      await _pumpEventQueue();

      // Must pause after FGS promotion request before calling getDisplayMedia.
      expect(callLog, ['requestCapturePermission', 'syncSession:true:false']);
      expect(bindings.displayMediaRequests, 0);

      projectionGate.complete(true);
      expect(await startFuture, isTrue);

      expect(callLog, [
        'requestCapturePermission',
        'syncSession:true:false',
        'getDisplayMedia',
        'syncSession:true:true',
        'core.startScreenShare',
      ]);
      expect(bindings.lastDisplayMediaConstraints, {
        'video': {'frameRate': 60},
        'audio': false,
      });
      expect(
        bindings.lastDisplayMediaConstraints!['video'],
        isNot(contains('deviceId')),
      );
      expect(core.startedShares, [
        (
          name: 'Device screen',
          audio: false,
          bitrate: 5000,
          viewerLimit: defaultMaxStreamViewers(),
        ),
      ]);

      // Reactive mute update during active sharing must preserve includeMediaProjection: true.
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
          ),
        ),
      );
      await _pumpEventQueue();
      expect(androidService.syncedStates.last.isMuted, isTrue);
      expect(androidService.syncedStates.last.isSharingScreen, isTrue);
      expect(androidService.syncedStates.last.includeMediaProjection, isTrue);

      // Portrait & single-app resize updates scaleResolutionDownBy symmetrically.
      events.add(
        const CoreEvent.screenSharePublished(streamId: 'android-pub-1'),
      );
      await _pumpEventQueue();
      events.add(
        const CoreEvent.streamViewerJoinRequested(
          streamId: 'android-pub-1',
          viewerClid: 303,
        ),
      );
      await _pumpEventQueue();

      final sender = bindings.createdPeers.single.sendersList.single;
      final renderer = bindings.createdRenderers.single;

      // Portrait 1080x2400 within 720p -> target box flips to 720x1280 -> scale = 2400/1280 = 1.875.
      expect(
        computeScaleResolutionDownBy(
          sourceWidth: 1080,
          sourceHeight: 2400,
          resolution: ScreenShareResolutionPreset.p720,
        ),
        closeTo(2400 / 1280, 0.0001),
      );
      renderer.value = renderer.value.copyWith(width: 1080, height: 2400);
      renderer.onResize?.call();
      await _pumpEventQueue();
      expect(
        sender.updatedParameters?.encodings?.single.scaleResolutionDownBy,
        closeTo(2400 / 1280, 0.0001),
      );

      // Rotating to landscape 2400x1080 -> target box is 1280x720 -> scale = 2400/1280 = 1.875.
      renderer.value = renderer.value.copyWith(width: 2400, height: 1080);
      renderer.onResize?.call();
      await _pumpEventQueue();
      expect(
        sender.updatedParameters?.encodings?.single.scaleResolutionDownBy,
        closeTo(2400 / 1280, 0.0001),
      );

      // Single-app share smaller than 720p portrait -> no upscaling, factor = 1.0.
      renderer.value = renderer.value.copyWith(width: 640, height: 960);
      renderer.onResize?.call();
      await _pumpEventQueue();
      expect(
        sender.updatedParameters?.encodings?.single.scaleResolutionDownBy,
        1.0,
      );
    });

    test('Android screen share user consent denial skips FGS upgrade, getDisplayMedia, and error notices', () async {
      final events = StreamController<CoreEvent>.broadcast(sync: true);
      final core = _FakeCoreSession(events);
      final bindings = _FakePublisherWebRtcBindings(
        capturePermissionGranted: false,
      );
      final androidService = _FakePublisherAndroidSessionService(
        isSupported: true,
      );

      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          webRtcBindingsProvider.overrideWithValue(bindings),
          androidSessionServiceProvider.overrideWithValue(androidService),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await androidService.dispose();
        await events.close();
      });

      final sub = container.listen(sessionViewProvider, (_, _) {});
      addTearDown(sub.close);
      events.add(
        const CoreEvent.state(
          state: CoreSessionState.connected(
            clientId: 1,
            channelId: 5,
            screenShareSupported: true,
          ),
        ),
      );
      await _pumpEventQueue();

      final started = await container
          .read(sessionViewProvider.notifier)
          .startScreenShare(
            sourceId: androidScreenShareSourceId,
            sourceName: 'Device screen',
          );

      expect(started, isFalse);
      expect(bindings.capturePermissionRequests, 1);
      expect(bindings.displayMediaRequests, 0);
      expect(core.startedShares, isEmpty);
      expect(
        androidService.syncedStates.any((s) => s.includeMediaProjection),
        isFalse,
      );
      expect(container.read(noticeCenterProvider), isEmpty);
      expect(container.read(streamPublisherProvider).isActive, isFalse);
    });

    test('Android screen share FGS promotion failure aborts before getDisplayMedia and shows notice', () async {
      final events = StreamController<CoreEvent>.broadcast(sync: true);
      final core = _FakeCoreSession(events);
      final bindings = _FakePublisherWebRtcBindings();
      final androidService = _FakePublisherAndroidSessionService(
        isSupported: true,
      )..nextProjectionSyncResult = false;

      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          webRtcBindingsProvider.overrideWithValue(bindings),
          androidSessionServiceProvider.overrideWithValue(androidService),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await androidService.dispose();
        await events.close();
      });

      final sub = container.listen(sessionViewProvider, (_, _) {});
      addTearDown(sub.close);
      events.add(
        const CoreEvent.state(
          state: CoreSessionState.connected(
            clientId: 1,
            channelId: 5,
            screenShareSupported: true,
          ),
        ),
      );
      await _pumpEventQueue();

      final started = await container
          .read(sessionViewProvider.notifier)
          .startScreenShare(
            sourceId: androidScreenShareSourceId,
            sourceName: 'Device screen',
          );

      expect(started, isFalse);
      expect(bindings.capturePermissionRequests, 1);
      expect(
        androidService.syncedStates.where((s) => s.includeMediaProjection),
        hasLength(1),
      );
      expect(bindings.displayMediaRequests, 0);
      expect(core.startedShares, isEmpty);
      expect(container.read(streamPublisherProvider).isActive, isFalse);
      expect(container.read(noticeCenterProvider), hasLength(1));

      // Subsequent voice updates must remain downgraded (includeMediaProjection == false).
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
          ),
        ),
      );
      await _pumpEventQueue();
      expect(androidService.syncedStates.last.includeMediaProjection, isFalse);
      expect(androidService.syncedStates.last.isSharingScreen, isFalse);
    });

    test('Android screen share downgrades FGS cleanly when getDisplayMedia or core startScreenShare fails', () async {
      // Failure 1: getDisplayMedia throws after FGS promotion.
      {
        final callLog = <String>[];
        final events = StreamController<CoreEvent>.broadcast(sync: true);
        final core = _FakeCoreSession(events, callLog: callLog);
        final bindings = _FakePublisherWebRtcBindings(callLog: callLog)
          ..displayMediaError = Exception('capture failed');
        final androidService = _FakePublisherAndroidSessionService(
          isSupported: true,
          callLog: callLog,
        );

        final container = ProviderContainer(
          overrides: [
            coreSessionProvider.overrideWithValue(core),
            webRtcBindingsProvider.overrideWithValue(bindings),
            androidSessionServiceProvider.overrideWithValue(androidService),
          ],
        );
        final sub = container.listen(sessionViewProvider, (_, _) {});

        events.add(
          const CoreEvent.state(
            state: CoreSessionState.connected(
              clientId: 1,
              channelId: 5,
              screenShareSupported: true,
            ),
          ),
        );
        await _pumpEventQueue();
        callLog.clear();

        final started = await container
            .read(sessionViewProvider.notifier)
            .startScreenShare(
              sourceId: androidScreenShareSourceId,
              sourceName: 'Device screen',
            );

        expect(started, isFalse);
        expect(callLog, [
          'requestCapturePermission',
          'syncSession:true:false',
          'getDisplayMedia',
          'syncSession:false:false',
        ]);
        expect(
          androidService.syncedStates.last.includeMediaProjection,
          isFalse,
        );
        expect(androidService.syncedStates.last.isSharingScreen, isFalse);
        expect(container.read(streamPublisherProvider).isActive, isFalse);
        expect(container.read(noticeCenterProvider), hasLength(1));

        sub.close();
        container.dispose();
        await androidService.dispose();
        await events.close();
      }

      // Failure 2: coreSession.startScreenShare throws after local capture started.
      {
        final callLog = <String>[];
        final events = StreamController<CoreEvent>.broadcast(sync: true);
        final core = _FakeCoreSession(events, callLog: callLog)
          ..startScreenShareError = const CoreError.connection(
            message: 'server rejected share',
          );
        final bindings = _FakePublisherWebRtcBindings(callLog: callLog);
        final androidService = _FakePublisherAndroidSessionService(
          isSupported: true,
          callLog: callLog,
        );

        final container = ProviderContainer(
          overrides: [
            coreSessionProvider.overrideWithValue(core),
            webRtcBindingsProvider.overrideWithValue(bindings),
            androidSessionServiceProvider.overrideWithValue(androidService),
          ],
        );
        final sub = container.listen(sessionViewProvider, (_, _) {});

        events.add(
          const CoreEvent.state(
            state: CoreSessionState.connected(
              clientId: 1,
              channelId: 5,
              screenShareSupported: true,
            ),
          ),
        );
        await _pumpEventQueue();
        callLog.clear();

        final started = await container
            .read(sessionViewProvider.notifier)
            .startScreenShare(
              sourceId: androidScreenShareSourceId,
              sourceName: 'Device screen',
            );

        expect(started, isFalse);
        expect(callLog, [
          'requestCapturePermission',
          'syncSession:true:false',
          'getDisplayMedia',
          'syncSession:true:true',
          'core.startScreenShare',
          'track.stop:video-0',
          'stream.dispose:local-display-stream',
          'syncSession:false:false',
        ]);
        expect(
          androidService.syncedStates.last.includeMediaProjection,
          isFalse,
        );
        expect(androidService.syncedStates.last.isSharingScreen, isFalse);
        expect(container.read(streamPublisherProvider).isActive, isFalse);

        sub.close();
        container.dispose();
        await androidService.dispose();
        await events.close();
      }
    });

    test('Android screen share releases stream before downgrading FGS on stopScreenShare, notification action, and videoTrack.onEnded while keeping voice alive', () async {
      // Scenario A: OS videoTrack.onEnded (e.g. Android 15 status bar pill / lock screen).
      {
        final callLog = <String>[];
        final events = StreamController<CoreEvent>.broadcast(sync: true);
        final core = _FakeCoreSession(events, callLog: callLog);
        final bindings = _FakePublisherWebRtcBindings(callLog: callLog);
        final androidService = _FakePublisherAndroidSessionService(
          isSupported: true,
          callLog: callLog,
        );

        final container = ProviderContainer(
          overrides: [
            coreSessionProvider.overrideWithValue(core),
            webRtcBindingsProvider.overrideWithValue(bindings),
            androidSessionServiceProvider.overrideWithValue(androidService),
          ],
        );
        final sub = container.listen(sessionViewProvider, (_, _) {});

        events.add(
          const CoreEvent.state(
            state: CoreSessionState.connected(
              clientId: 1,
              channelId: 5,
              screenShareSupported: true,
            ),
          ),
        );
        await _pumpEventQueue();

        expect(
          await container
              .read(sessionViewProvider.notifier)
              .startScreenShare(
                sourceId: androidScreenShareSourceId,
                sourceName: 'Device screen',
              ),
          isTrue,
        );
        callLog.clear();

        final track =
            bindings.displayStream.getVideoTracks().single
                as _FakeMediaStreamTrack;
        track.onEnded?.call();
        await _pumpEventQueue();

        expect(callLog, [
          'track.stop:video-0',
          'stream.dispose:local-display-stream',
          'syncSession:false:false',
        ]);
        expect(
          androidService.syncedStates.last.includeMediaProjection,
          isFalse,
        );
        expect(androidService.syncedStates.last.isSharingScreen, isFalse);
        expect(androidService.stopCalls, 0);
        expect(core.stopShareCalls, 1);

        sub.close();
        container.dispose();
        await androidService.dispose();
        await events.close();
      }

      // Scenario B: Notification stopScreenShare action, followed by second share & disconnect.
      {
        final callLog = <String>[];
        final events = StreamController<CoreEvent>.broadcast(sync: true);
        final core = _FakeCoreSession(events, callLog: callLog);
        final bindings = _FakePublisherWebRtcBindings(callLog: callLog);
        final androidService = _FakePublisherAndroidSessionService(
          isSupported: true,
          callLog: callLog,
        );

        final container = ProviderContainer(
          overrides: [
            coreSessionProvider.overrideWithValue(core),
            webRtcBindingsProvider.overrideWithValue(bindings),
            androidSessionServiceProvider.overrideWithValue(androidService),
          ],
        );
        final sub = container.listen(sessionViewProvider, (_, _) {});

        events.add(
          const CoreEvent.state(
            state: CoreSessionState.connected(
              clientId: 1,
              channelId: 5,
              screenShareSupported: true,
            ),
          ),
        );
        await _pumpEventQueue();

        expect(
          await container
              .read(sessionViewProvider.notifier)
              .startScreenShare(
                sourceId: androidScreenShareSourceId,
                sourceName: 'Device screen',
              ),
          isTrue,
        );
        callLog.clear();

        androidService.emitAction(AndroidSessionServiceAction.stopScreenShare);
        await _pumpEventQueue();

        expect(callLog, [
          'track.stop:video-0',
          'stream.dispose:local-display-stream',
          'syncSession:false:false',
        ]);
        expect(androidService.stopCalls, 0);
        expect(core.stopShareCalls, 1);

        // Start a second session, then disconnect -> stopSession once and no FGS restart.
        expect(
          await container
              .read(sessionViewProvider.notifier)
              .startScreenShare(
                sourceId: androidScreenShareSourceId,
                sourceName: 'Device screen',
              ),
          isTrue,
        );
        final syncsBeforeDisconnect = androidService.syncedStates.length;
        events.add(
          const CoreEvent.state(state: CoreSessionState.disconnected()),
        );
        await _pumpEventQueue();

        expect(androidService.stopCalls, 1);
        expect(androidService.syncedStates.length, syncsBeforeDisconnect);

        sub.close();
        container.dispose();
        await androidService.dispose();
        await events.close();
      }
    });

    test('Android screen share always stays video-only without requesting RECORD_AUDIO even when audio is requested', () async {
      final callLog = <String>[];
      final events = StreamController<CoreEvent>.broadcast(sync: true);
      final core = _FakeCoreSession(events, callLog: callLog);
      final videoTrack = _FakeMediaStreamTrack(
        trackId: 'android-video-0',
        trackKind: 'video',
        callLog: callLog,
      );
      final bindings = _FakePublisherWebRtcBindings(
        callLog: callLog,
        capabilities: ScreenAudioCapabilities.unsupported,
        displayStream: _FakeMediaStream(
          'android-stream-video',
          videoTracks: [videoTrack],
          callLog: callLog,
        ),
      );
      final androidService = _FakePublisherAndroidSessionService(
        isSupported: true,
        callLog: callLog,
      );
      final micPerm = _FakePublisherMicrophonePermission(
        status: MicrophonePermissionStatus.granted,
        callLog: callLog,
      );

      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          webRtcBindingsProvider.overrideWithValue(bindings),
          androidSessionServiceProvider.overrideWithValue(androidService),
          microphonePermissionProvider.overrideWithValue(micPerm),
        ],
      );
      final sub = container.listen(sessionViewProvider, (_, _) {});

      events.add(
        const CoreEvent.state(
          state: CoreSessionState.connected(
            clientId: 1,
            channelId: 5,
            screenShareSupported: true,
          ),
        ),
      );
      await _pumpEventQueue();
      callLog.clear();

      expect(
        await container
            .read(sessionViewProvider.notifier)
            .startScreenShare(
              sourceId: androidScreenShareSourceId,
              sourceName: 'Device screen',
              audio: true,
            ),
        isTrue,
      );
      expect(callLog, [
        'requestCapturePermission',
        'syncSession:true:false',
        'getDisplayMedia',
        'syncSession:true:true',
        'core.startScreenShare',
      ]);
      expect(micPerm.requestCalls, 0);
      expect(bindings.capabilityRequests, 0);
      expect(bindings.hostAudioStartCalls, isEmpty);
      expect(bindings.lastDisplayMediaConstraints, {
        'video': {'frameRate': 30},
        'audio': false,
      });
      expect(container.read(streamPublisherProvider).hasAudio, isFalse);
      expect(core.startedShares.single.audio, isFalse);
      expect(container.read(noticeCenterProvider), isEmpty);

      events.add(
        const CoreEvent.screenSharePublished(streamId: 'android-video-1'),
      );
      events.add(
        const CoreEvent.streamViewerJoinRequested(
          streamId: 'android-video-1',
          viewerClid: 404,
        ),
      );
      await _pumpEventQueue();

      final peer = bindings.createdPeers.single;
      expect(peer.mediaSetupOrder, [
        'addTransceiver:video:mid=0:SendOnly:track=android-video-0',
        'addTransceiver:audio:mid=1:SendOnly',
        'createOffer',
        'setLocalDescription',
      ]);

      sub.close();
      container.dispose();
      await androidService.dispose();
      await events.close();
    });

    test('macOS screen share captures video via getDisplayMedia(audio:false) and attaches ScreenCaptureKit audio via host channel', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      final callLog = <String>[];
      final events = StreamController<CoreEvent>.broadcast();
      final core = _FakeCoreSession(events, callLog: callLog);
      final hostAudioTrack = _FakeMediaStreamTrack(
        trackId: 'mac-sck-audio-1',
        trackKind: 'audio',
        callLog: callLog,
      );
      final videoTrack = _FakeMediaStreamTrack(
        trackId: 'mac-sck-video-1',
        trackKind: 'video',
        callLog: callLog,
      );
      final bindings = _FakePublisherWebRtcBindings(
        callLog: callLog,
        capabilities: const ScreenAudioCapabilities(
          screenAudioSupported: true,
          screenAudioExcludesSelf: true,
          windowAudioSupported: true,
          windowAudioExcludesSelf: true,
          backend: 'screencapturekit',
        ),
        displayStream: _FakeMediaStream(
          'mac-display-stream',
          videoTracks: [videoTrack],
          callLog: callLog,
        ),
        hostScreenAudioTrack: hostAudioTrack,
      );

      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          webRtcBindingsProvider.overrideWithValue(bindings),
        ],
      );
      addTearDown(() async {
        await events.close();
        container.dispose();
      });

      container.read(sessionViewProvider);
      events.add(
        const CoreEvent.state(
          state: CoreSessionState.connected(
            clientId: 1,
            channelId: 5,
            screenShareSupported: true,
          ),
        ),
      );
      await _pumpEventQueue();

      final publisher = container.read(streamPublisherProvider.notifier);
      expect(
        await publisher.startScreenShare(
          sourceId: '69733248',
          sourceName: 'Main Display',
          sourceType: SourceType.Screen,
          audio: true,
        ),
        isTrue,
      );

      expect(bindings.lastDisplayMediaConstraints, {
        'video': {
          'deviceId': {'exact': '69733248'},
          'mandatory': {'frameRate': 30},
        },
        'audio': false,
      });
      expect(bindings.hostAudioStartCalls, [
        (
          sourceId: '69733248',
          sourceType: SourceType.Screen,
          streamId: 'mac-display-stream',
        ),
      ]);
      expect(callLog, contains('stream.addTrack:mac-sck-audio-1:native=false'));
      expect(container.read(streamPublisherProvider).hasAudio, isTrue);
      expect(core.startedShares.single.audio, isTrue);
      expect(container.read(noticeCenterProvider), isEmpty);

      // Viewer gets MID 0 = video and MID 1 = macOS host audio track.
      events.add(const CoreEvent.screenSharePublished(streamId: 'mac-pub-1'));
      events.add(
        const CoreEvent.streamViewerJoinRequested(
          streamId: 'mac-pub-1',
          viewerClid: 701,
        ),
      );
      await _pumpEventQueue();

      final peer1 = bindings.createdPeers.single;
      expect(peer1.mediaSetupOrder, [
        'addTransceiver:video:mid=0:SendOnly:track=mac-sck-video-1',
        'addTransceiver:audio:mid=1:SendOnly:track=mac-sck-audio-1',
        'createOffer',
        'setLocalDescription',
      ]);
      expect(peer1.transceiversList[1].streamIds, ['mac-display-stream']);

      // Unrelated trackId onAudioTrackEnded is ignored.
      bindings.emitHostAudioEnded('other-track-id');
      expect(container.read(streamPublisherProvider).isAudioEnded, isFalse);

      // Matching onAudioTrackEnded ends audio only and keeps video running.
      bindings.emitHostAudioEnded('mac-sck-audio-1');
      expect(container.read(streamPublisherProvider).isSharing, isTrue);
      expect(container.read(streamPublisherProvider).isAudioEnded, isTrue);
      expect(videoTrack.isStopped, isFalse);
      expect(core.stopShareCalls, 0);
      expect(container.read(noticeCenterProvider).map((n) => n.code), [
        NoticeCode.screenShareAudioEnded,
      ]);

      // Subsequent viewer gets trackless SendOnly audio transceiver.
      events.add(
        const CoreEvent.streamViewerJoinRequested(
          streamId: 'mac-pub-1',
          viewerClid: 702,
        ),
      );
      await _pumpEventQueue();
      expect(bindings.createdPeers.last.mediaSetupOrder, [
        'addTransceiver:video:mid=0:SendOnly:track=mac-sck-video-1',
        'addTransceiver:audio:mid=1:SendOnly',
        'createOffer',
        'setLocalDescription',
      ]);

      // Stopping share stops host ScreenCaptureKit audio capture and clears handler.
      await publisher.stopScreenShare();
      expect(bindings.hostAudioStopCalls, ['mac-sck-audio-1']);
      expect(bindings.hostAudioEndedHandler, isNull);
      expect(peer1.closed, isTrue);
      expect(peer1.disposed, isTrue);
    });

    test('macOS window audio fallback emits unavailable notice and degrades to video-only when host returns null', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      final events = StreamController<CoreEvent>.broadcast();
      final core = _FakeCoreSession(events);
      final bindings = _FakePublisherWebRtcBindings(
        capabilities: const ScreenAudioCapabilities(
          screenAudioSupported: true,
          screenAudioExcludesSelf: true,
          windowAudioSupported: true,
          windowAudioExcludesSelf: true,
          backend: 'screencapturekit',
        ),
        hostScreenAudioTrack: null,
      );

      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          webRtcBindingsProvider.overrideWithValue(bindings),
        ],
      );
      addTearDown(() async {
        await events.close();
        container.dispose();
      });

      container.read(sessionViewProvider);
      events.add(
        const CoreEvent.state(
          state: CoreSessionState.connected(
            clientId: 1,
            channelId: 5,
            screenShareSupported: true,
          ),
        ),
      );
      await _pumpEventQueue();

      expect(
        await container
            .read(sessionViewProvider.notifier)
            .startScreenShare(
              sourceId: '4200',
              sourceName: 'Music Player',
              sourceType: SourceType.Window,
              audio: true,
            ),
        isTrue,
      );

      expect(bindings.lastDisplayMediaConstraints?['audio'], isFalse);
      expect(bindings.hostAudioStartCalls, [
        (
          sourceId: '4200',
          sourceType: SourceType.Window,
          streamId: 'local-display-stream',
        ),
      ]);
      expect(container.read(streamPublisherProvider).hasAudio, isFalse);
      expect(core.startedShares.single.audio, isFalse);
      expect(container.read(noticeCenterProvider).map((n) => n.code), [
        NoticeCode.screenShareWindowAudioUnavailable,
      ]);
    });

    test('macOS stops host audio capture when core startScreenShare fails or share is cancelled mid-start', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      // Case 1: core.startScreenShare throws after host audio capture started.
      {
        final events = StreamController<CoreEvent>.broadcast();
        final core = _FakeCoreSession(events)
          ..startScreenShareError = Exception('server rejected');
        final hostAudioTrack = _FakeMediaStreamTrack(
          trackId: 'mac-audio-err-1',
          trackKind: 'audio',
        );
        final bindings = _FakePublisherWebRtcBindings(
          capabilities: const ScreenAudioCapabilities(
            screenAudioSupported: true,
            screenAudioExcludesSelf: true,
            windowAudioSupported: true,
            windowAudioExcludesSelf: true,
            backend: 'screencapturekit',
          ),
          hostScreenAudioTrack: hostAudioTrack,
        );

        final container = ProviderContainer(
          overrides: [
            coreSessionProvider.overrideWithValue(core),
            webRtcBindingsProvider.overrideWithValue(bindings),
          ],
        );

        await expectLater(
          container
              .read(streamPublisherProvider.notifier)
              .startScreenShare(
                sourceId: '69733248',
                sourceName: 'Main Display',
                audio: true,
              ),
          throwsA(isA<Exception>()),
        );

        expect(bindings.hostAudioStopCalls, ['mac-audio-err-1']);
        expect(bindings.hostAudioEndedHandler, isNull);
        expect(container.read(streamPublisherProvider).isActive, isFalse);

        container.dispose();
        await events.close();
      }

      // Case 2: stopScreenShare cancels while startHostScreenAudioCapture is awaiting.
      {
        final events = StreamController<CoreEvent>.broadcast();
        final core = _FakeCoreSession(events);
        final gate = Completer<MediaStreamTrack?>();
        final lateAudioTrack = _FakeMediaStreamTrack(
          trackId: 'mac-audio-late-1',
          trackKind: 'audio',
        );
        final bindings = _FakePublisherWebRtcBindings(
          capabilities: const ScreenAudioCapabilities(
            screenAudioSupported: true,
            screenAudioExcludesSelf: true,
            windowAudioSupported: true,
            windowAudioExcludesSelf: true,
            backend: 'screencapturekit',
          ),
          hostScreenAudioGate: gate,
        );

        final container = ProviderContainer(
          overrides: [
            coreSessionProvider.overrideWithValue(core),
            webRtcBindingsProvider.overrideWithValue(bindings),
          ],
        );

        final startFuture = container
            .read(streamPublisherProvider.notifier)
            .startScreenShare(
              sourceId: '69733248',
              sourceName: 'Main Display',
              audio: true,
            );
        await _pumpEventQueue();
        expect(bindings.hostAudioStartCalls, hasLength(1));

        await container
            .read(streamPublisherProvider.notifier)
            .stopScreenShare(notifyServer: false);

        gate.complete(lateAudioTrack);
        expect(await startFuture, isFalse);
        expect(bindings.hostAudioStopCalls, ['mac-audio-late-1']);
        expect(bindings.hostAudioEndedHandler, isNull);

        container.dispose();
        await events.close();
      }
    });

    test('Desktop window audio passes sourceType=window with APM off and dispatches notice when unavailable without falling back to system audio', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      const desktopCaps = ScreenAudioCapabilities(
        screenAudioSupported: true,
        screenAudioExcludesSelf: true,
        windowAudioSupported: true,
        windowAudioExcludesSelf: true,
        backend: 'wasapi_process_loopback',
      );

      final events = StreamController<CoreEvent>.broadcast();
      final core = _FakeCoreSession(events);
      // Native returned video-only stream even though window audio was requested.
      final bindings = _FakePublisherWebRtcBindings(capabilities: desktopCaps);

      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          webRtcBindingsProvider.overrideWithValue(bindings),
        ],
      );
      addTearDown(() async {
        await events.close();
        container.dispose();
      });

      container.read(sessionViewProvider);
      events.add(
        const CoreEvent.state(
          state: CoreSessionState.connected(
            clientId: 1,
            channelId: 5,
            screenShareSupported: true,
          ),
        ),
      );
      await _pumpEventQueue();

      expect(
        await container
            .read(sessionViewProvider.notifier)
            .startScreenShare(
              sourceId: 'window:42',
              sourceName: 'Code Editor',
              sourceType: SourceType.Window,
              audio: true,
            ),
        isTrue,
      );

      expect(bindings.lastDisplayMediaConstraints?['audio'], {
        'sourceType': 'window',
        'echoCancellation': false,
        'autoGainControl': false,
        'noiseSuppression': false,
        'highpassFilter': false,
      });
      expect(container.read(streamPublisherProvider).hasAudio, isFalse);
      expect(core.startedShares.single.audio, isFalse);
      expect(container.read(noticeCenterProvider).map((n) => n.code), [
        NoticeCode.screenShareWindowAudioUnavailable,
      ]);

      // When host reports windowAudioSupported=false (e.g. Wayland/Win<19041),
      // audio constraint must be false (never fallback to screen audio) + notice.
      bindings.capabilities = const ScreenAudioCapabilities(
        screenAudioSupported: true,
        screenAudioExcludesSelf: true,
        windowAudioSupported: false,
        windowAudioExcludesSelf: false,
        windowUnsupportedReason: 'wayland_portal',
        backend: 'pipewire',
      );
      expect(
        await container
            .read(sessionViewProvider.notifier)
            .startScreenShare(
              sourceId: 'window:42',
              sourceName: 'Code Editor',
              sourceType: SourceType.Window,
              audio: true,
            ),
        isTrue,
      );
      expect(bindings.lastDisplayMediaConstraints?['audio'], isFalse);
      expect(
        container.read(noticeCenterProvider).first.code,
        NoticeCode.screenShareWindowAudioUnavailable,
      );
    });

    test(
      'Desktop screen audio without self-exclusion emits echo warning notice',
      () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.linux;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);

        final events = StreamController<CoreEvent>.broadcast();
        final core = _FakeCoreSession(events);
        final audioTrack = _FakeMediaStreamTrack(
          trackId: 'pulse-audio-0',
          trackKind: 'audio',
        );
        final videoTrack = _FakeMediaStreamTrack(
          trackId: 'pulse-video-0',
          trackKind: 'video',
        );
        final bindings = _FakePublisherWebRtcBindings(
          capabilities: const ScreenAudioCapabilities(
            screenAudioSupported: true,
            screenAudioExcludesSelf: false,
            windowAudioSupported: false,
            windowAudioExcludesSelf: false,
            windowUnsupportedReason: 'no_pipewire',
            backend: 'pulseaudio',
          ),
          displayStream: _FakeMediaStream(
            'pulse-stream',
            videoTracks: [videoTrack],
            audioTracks: [audioTrack],
          ),
        );

        final container = ProviderContainer(
          overrides: [
            coreSessionProvider.overrideWithValue(core),
            webRtcBindingsProvider.overrideWithValue(bindings),
          ],
        );
        addTearDown(() async {
          await events.close();
          container.dispose();
        });

        container.read(sessionViewProvider);
        events.add(
          const CoreEvent.state(
            state: CoreSessionState.connected(
              clientId: 1,
              channelId: 5,
              screenShareSupported: true,
            ),
          ),
        );
        await _pumpEventQueue();

        expect(
          await container
              .read(sessionViewProvider.notifier)
              .startScreenShare(
                sourceId: 'screen:0',
                sourceName: 'Entire Screen',
                sourceType: SourceType.Screen,
                audio: true,
              ),
          isTrue,
        );

        expect(bindings.lastDisplayMediaConstraints?['audio'], {
          'sourceType': 'screen',
          'echoCancellation': false,
          'autoGainControl': false,
          'noiseSuppression': false,
          'highpassFilter': false,
        });
        expect(container.read(streamPublisherProvider).hasAudio, isTrue);
        expect(core.startedShares.single.audio, isTrue);
        expect(container.read(noticeCenterProvider).map((n) => n.code), [
          NoticeCode.screenShareAudioEchoWarning,
        ]);
      },
    );

    test(
      'audioTrack.onEnded keeps video alive and emits audio ended notice',
      () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);

        final events = StreamController<CoreEvent>.broadcast();
        final core = _FakeCoreSession(events);
        final audioTrack = _FakeMediaStreamTrack(
          trackId: 'audio-live-1',
          trackKind: 'audio',
        );
        final videoTrack = _FakeMediaStreamTrack(
          trackId: 'video-live-1',
          trackKind: 'video',
        );
        final bindings = _FakePublisherWebRtcBindings(
          capabilities: const ScreenAudioCapabilities(
            screenAudioSupported: true,
            screenAudioExcludesSelf: true,
            windowAudioSupported: true,
            windowAudioExcludesSelf: true,
            backend: 'wasapi_process_loopback',
          ),
          displayStream: _FakeMediaStream(
            'av-stream',
            videoTracks: [videoTrack],
            audioTracks: [audioTrack],
          ),
        );

        final container = ProviderContainer(
          overrides: [
            coreSessionProvider.overrideWithValue(core),
            webRtcBindingsProvider.overrideWithValue(bindings),
          ],
        );
        addTearDown(() async {
          await events.close();
          container.dispose();
        });

        container.read(sessionViewProvider);
        events.add(
          const CoreEvent.state(
            state: CoreSessionState.connected(
              clientId: 1,
              channelId: 5,
              screenShareSupported: true,
            ),
          ),
        );
        await _pumpEventQueue();

        final publisher = container.read(streamPublisherProvider.notifier);
        expect(
          await publisher.startScreenShare(
            sourceId: 'screen:0',
            sourceName: 'Entire Screen',
            audio: true,
          ),
          isTrue,
        );
        expect(core.startedShares, hasLength(1));
        expect(audioTrack.enabled, isTrue);

        // Audio track ends mid-stream: video keeps sharing, notice emitted.
        audioTrack.onEnded?.call();
        await _pumpEventQueue();

        final pubState = container.read(streamPublisherProvider);
        expect(pubState.isSharing, isTrue);
        expect(pubState.hasAudio, isTrue);
        expect(pubState.isAudioEnded, isTrue);
        expect(videoTrack.isStopped, isFalse);
        expect(core.stopShareCalls, 0);
        expect(container.read(noticeCenterProvider).map((n) => n.code), [
          NoticeCode.screenShareAudioEnded,
        ]);
      },
    );

    test('fixes a=inactive -> a=sendonly on verbatim publisher offer and enables stereo Opus by default when audio is active', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      final inactiveRawOffer = _samplePublisherRawOfferSdp.replaceFirst(
        'a=mid:1\r\na=sendonly\r\n',
        'a=mid:1\r\na=inactive\r\n',
      );
      final events = StreamController<CoreEvent>.broadcast();
      final core = _FakeCoreSession(events);
      final localAudioTrack = _FakeMediaStreamTrack(
        trackId: 'a-0',
        trackKind: 'audio',
      );
      final bindings = _FakePublisherWebRtcBindings(
        offerSdp: inactiveRawOffer,
        capabilities: const ScreenAudioCapabilities(
          screenAudioSupported: true,
          screenAudioExcludesSelf: true,
          windowAudioSupported: true,
          windowAudioExcludesSelf: true,
          backend: 'wasapi_process_loopback',
        ),
        displayStream: _FakeMediaStream(
          'stereo-stream',
          videoTracks: [
            _FakeMediaStreamTrack(trackId: 'v-0', trackKind: 'video'),
          ],
          audioTracks: [localAudioTrack],
        ),
      );

      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          webRtcBindingsProvider.overrideWithValue(bindings),
        ],
      );
      addTearDown(() async {
        await events.close();
        container.dispose();
      });

      container.read(sessionViewProvider);
      events.add(
        const CoreEvent.state(
          state: CoreSessionState.connected(
            clientId: 1,
            channelId: 5,
            screenShareSupported: true,
          ),
        ),
      );
      await _pumpEventQueue();

      final publisher = container.read(streamPublisherProvider.notifier);
      // Video-only share fixes a=inactive -> a=sendonly without adding stereo fmtp.
      expect(
        await publisher.startScreenShare(
          sourceId: 'screen:0',
          sourceName: 'Entire Screen',
          audio: false,
        ),
        isTrue,
      );
      events.add(const CoreEvent.screenSharePublished(streamId: 'pub-sdp-1'));
      events.add(
        const CoreEvent.streamViewerJoinRequested(
          streamId: 'pub-sdp-1',
          viewerClid: 501,
        ),
      );
      await _pumpEventQueue();

      expect(
        inspectAudioDirectionInSdp(core.joinResponses.single.offerSdp),
        'sendonly',
      );
      expect(core.joinResponses.single.offerSdp, isNot(contains('stereo=1')));

      // Default enableStereoOpus=true injects stereo=1;sprop-stereo=1 when audio is active.
      core.joinResponses.clear();
      expect(
        await publisher.startScreenShare(
          sourceId: 'screen:0',
          sourceName: 'Entire Screen',
          audio: true,
        ),
        isTrue,
      );
      events.add(const CoreEvent.screenSharePublished(streamId: 'pub-sdp-2'));
      events.add(
        const CoreEvent.streamViewerJoinRequested(
          streamId: 'pub-sdp-2',
          viewerClid: 502,
        ),
      );
      await _pumpEventQueue();

      expect(
        inspectAudioDirectionInSdp(core.joinResponses.single.offerSdp),
        'sendonly',
      );
      expect(
        core.joinResponses.single.offerSdp,
        contains('a=fmtp:111 stereo=1;sprop-stereo=1\r\n'),
      );

      // Explicit enableStereoOpus=false opts out of stereo fmtp injection.
      core.joinResponses.clear();
      expect(
        await publisher.startScreenShare(
          sourceId: 'screen:0',
          sourceName: 'Entire Screen',
          audio: true,
          enableStereoOpus: false,
        ),
        isTrue,
      );
      events.add(const CoreEvent.screenSharePublished(streamId: 'pub-sdp-3'));
      events.add(
        const CoreEvent.streamViewerJoinRequested(
          streamId: 'pub-sdp-3',
          viewerClid: 504,
        ),
      );
      await _pumpEventQueue();

      expect(
        inspectAudioDirectionInSdp(core.joinResponses.single.offerSdp),
        'sendonly',
      );
      expect(core.joinResponses.single.offerSdp, isNot(contains('stereo=1')));

      // Restart with default stereo enabled, then end local audio mid-stream:
      // later viewers get trackless SendOnly without stereo Opus fmtp injection.
      core.joinResponses.clear();
      expect(
        await publisher.startScreenShare(
          sourceId: 'screen:0',
          sourceName: 'Entire Screen',
          audio: true,
        ),
        isTrue,
      );
      events.add(const CoreEvent.screenSharePublished(streamId: 'pub-sdp-4'));
      localAudioTrack.onEnded?.call();
      await _pumpEventQueue();
      expect(container.read(streamPublisherProvider).isAudioEnded, isTrue);

      events.add(
        const CoreEvent.streamViewerJoinRequested(
          streamId: 'pub-sdp-4',
          viewerClid: 503,
        ),
      );
      await _pumpEventQueue();

      expect(
        inspectAudioDirectionInSdp(core.joinResponses.single.offerSdp),
        'sendonly',
      );
      expect(core.joinResponses.single.offerSdp, isNot(contains('stereo=1')));
    });

    test('prunes over-limit multi-NIC publisher offer while preserving stereo Opus fmtp and falls back if rejected', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      final extraVideoPts = <String>[];
      final extraVideoAttrs = StringBuffer();
      for (var pt = 112; pt <= 165; pt++) {
        extraVideoPts.add('$pt');
        extraVideoAttrs
          ..write('a=rtpmap:$pt VP9/90000\r\n')
          ..write('a=rtcp-fb:$pt goog-remb\r\n')
          ..write('a=rtcp-fb:$pt transport-cc\r\n')
          ..write('a=rtcp-fb:$pt ccm fir\r\n')
          ..write('a=rtcp-fb:$pt nack\r\n')
          ..write('a=rtcp-fb:$pt nack pli\r\n');
      }
      final candidateLines = StringBuffer();
      for (var i = 0; i < 8; i++) {
        candidateLines.write(
          'a=candidate:${2000000000 + i} 1 udp 2122260223 192.168.${i + 1}.15 '
          '${51000 + i} typ host generation 0 ufrag efgh network-id ${i + 1} network-cost 10\r\n',
        );
      }
      final oversizedStereoRawOffer =
          'v=0\r\n'
          'o=- 10 2 IN IP4 127.0.0.1\r\n'
          's=-\r\n'
          't=0 0\r\n'
          'a=group:BUNDLE 0 1\r\n'
          'm=video 9 UDP/TLS/RTP/SAVPF 96 97 102 103 ${extraVideoPts.join(' ')}\r\n'
          'c=IN IP4 0.0.0.0\r\n'
          'a=mid:0\r\n'
          'a=sendonly\r\n'
          'a=rtpmap:96 VP8/90000\r\n'
          'a=rtcp-fb:96 nack\r\n'
          'a=rtpmap:97 rtx/90000\r\n'
          'a=fmtp:97 apt=96\r\n'
          'a=rtpmap:102 H264/90000\r\n'
          'a=fmtp:102 profile-level-id=42e01f\r\n'
          'a=rtpmap:103 rtx/90000\r\n'
          'a=fmtp:103 apt=102\r\n'
          '$extraVideoAttrs'
          '$candidateLines'
          'm=audio 9 UDP/TLS/RTP/SAVPF 111 9 0 8\r\n'
          'c=IN IP4 0.0.0.0\r\n'
          'a=mid:1\r\n'
          'a=sendonly\r\n'
          'a=rtpmap:111 opus/48000/2\r\n'
          'a=fmtp:111 minptime=10;useinbandfec=1\r\n'
          'a=rtpmap:9 G722/8000\r\n'
          'a=rtpmap:0 PCMU/8000\r\n'
          'a=rtpmap:8 PCMA/8000\r\n'
          '$candidateLines';

      expect(streamOfferFitsCommand(sdp: oversizedStereoRawOffer), isFalse);

      final events = StreamController<CoreEvent>.broadcast();
      final core = _FakeCoreSession(events);
      final bindings = _FakePublisherWebRtcBindings(
        offerSdp: oversizedStereoRawOffer,
        capabilities: const ScreenAudioCapabilities(
          screenAudioSupported: true,
          screenAudioExcludesSelf: true,
          windowAudioSupported: true,
          windowAudioExcludesSelf: true,
          backend: 'wasapi_process_loopback',
        ),
        displayStream: _FakeMediaStream(
          'oversized-stereo-stream',
          videoTracks: [
            _FakeMediaStreamTrack(trackId: 'v-0', trackKind: 'video'),
          ],
          audioTracks: [
            _FakeMediaStreamTrack(trackId: 'a-0', trackKind: 'audio'),
          ],
        ),
      );
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          webRtcBindingsProvider.overrideWithValue(bindings),
        ],
      );
      addTearDown(() async {
        await events.close();
        container.dispose();
      });

      container.read(sessionViewProvider);
      events.add(
        const CoreEvent.state(
          state: CoreSessionState.connected(
            clientId: 1,
            channelId: 5,
            screenShareSupported: true,
          ),
        ),
      );
      await _pumpEventQueue();

      final publisher = container.read(streamPublisherProvider.notifier);
      expect(
        await publisher.startScreenShare(
          sourceId: 'screen:0',
          sourceName: 'Entire Screen',
          audio: true,
        ),
        isTrue,
      );
      events.add(const CoreEvent.screenSharePublished(streamId: 'pub-pruned'));
      events.add(
        const CoreEvent.streamViewerJoinRequested(
          streamId: 'pub-pruned',
          viewerClid: 601,
        ),
      );
      await _pumpEventQueue();

      final prunedSentOffer = core.joinResponses.single.offerSdp;
      expect(streamOfferFitsCommand(sdp: prunedSentOffer), isTrue);
      expect(
        prunedSentOffer,
        contains(
          'a=fmtp:111 minptime=10;useinbandfec=1;stereo=1;sprop-stereo=1\r\n',
        ),
      );
      expect(prunedSentOffer, isNot(contains('VP9')));
      expect(prunedSentOffer, isNot(contains('G722')));
      expect(
        bindings.createdPeers.single.localDescription?.sdp,
        prunedSentOffer,
      );

      // If setLocalDescription rejects the rewritten stereo/pruned offer, fall back
      // to rawOffer and send the exact locally applied SDP.
      core.joinResponses.clear();
      bindings.throwOnModifiedSetLocalDescription = true;
      events.add(
        const CoreEvent.streamViewerJoinRequested(
          streamId: 'pub-pruned',
          viewerClid: 602,
        ),
      );
      await _pumpEventQueue();

      final fallbackPeer = bindings.createdPeers.last;
      expect(fallbackPeer.localDescription?.sdp, oversizedStereoRawOffer);
      expect(core.joinResponses.single.offerSdp, oversizedStereoRawOffer);
    });

    test('keeps local preview video texture unmounted when collapsed and detaches it during deep sleep', () async {
      final events = StreamController<CoreEvent>.broadcast();
      final core = _FakeCoreSession(events);
      final bindings = _FakePublisherWebRtcBindings();

      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          webRtcBindingsProvider.overrideWithValue(bindings),
          deepSleepDelayProvider.overrideWithValue(Duration.zero),
        ],
      );
      addTearDown(() async {
        await events.close();
        container.dispose();
      });

      container.read(sessionViewProvider);
      events.add(
        const CoreEvent.state(
          state: CoreSessionState.connected(
            clientId: 1,
            channelId: 5,
            screenShareSupported: true,
          ),
        ),
      );
      await _pumpEventQueue();

      final publisher = container.read(streamPublisherProvider.notifier);
      expect(
        await publisher.startScreenShare(
          sourceId: 'screen:0',
          sourceName: 'Display 0',
        ),
        isTrue,
      );
      final renderer = bindings.createdRenderers.single;

      // Collapsed by default: renderer must NOT attach the local video texture.
      expect(
        container.read(streamPublisherProvider).isPreviewExpanded,
        isFalse,
      );
      expect(renderer.srcObject, isNull);

      // Expanding preview attaches local stream to renderer.
      publisher.togglePreviewExpanded();
      expect(container.read(streamPublisherProvider).isPreviewExpanded, isTrue);
      expect(renderer.srcObject, isNotNull);

      // Entering deep sleep detaches local texture while preserving expanded preference.
      container
          .read(appPowerModeProvider.notifier)
          .updateWindowState(minimized: true);
      expect(container.read(appPowerModeProvider), AppPowerMode.deepSleep);
      expect(container.read(streamPublisherProvider).isPreviewExpanded, isTrue);
      expect(renderer.srcObject, isNull);

      // Waking back to foreground re-attaches local preview texture.
      container
          .read(appPowerModeProvider.notifier)
          .updateWindowState(minimized: false);
      expect(container.read(appPowerModeProvider), AppPowerMode.foreground);
      expect(renderer.srcObject, isNotNull);

      // Collapsing preview detaches local texture immediately, and deep sleep wake keeps it detached.
      publisher.togglePreviewExpanded();
      expect(renderer.srcObject, isNull);
      container
          .read(appPowerModeProvider.notifier)
          .updateWindowState(minimized: true);
      container
          .read(appPowerModeProvider.notifier)
          .updateWindowState(minimized: false);
      expect(renderer.srcObject, isNull);
    });

    test('cleans up local capture and surfaces info notice when core startScreenShare throws screenShareUnsupported', () async {
      final previousTalker = talker;
      final testTalker = Talker(
        logger: TalkerLogger(formatter: const PlainLoggerFormatter()),
        settings: TalkerSettings(useConsoleLogs: false),
      );
      talker = testTalker;
      addTearDown(() => talker = previousTalker);

      final events = StreamController<CoreEvent>.broadcast();
      final core = _FakeCoreSession(events)
        ..startScreenShareError = const CoreError.screenShareUnsupported();
      final videoTrack = _FakeMediaStreamTrack(
        trackId: 'video-unsupported',
        trackKind: 'video',
      );
      final displayStream = _FakeMediaStream(
        'unsupported-display-stream',
        videoTracks: [videoTrack],
      );
      final bindings = _FakePublisherWebRtcBindings(
        displayStream: displayStream,
      );

      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          webRtcBindingsProvider.overrideWithValue(bindings),
        ],
      );
      addTearDown(() async {
        await events.close();
        container.dispose();
      });

      container.read(sessionViewProvider);
      events.add(
        const CoreEvent.state(
          state: CoreSessionState.connected(
            clientId: 1,
            channelId: 5,
            screenShareSupported: true,
          ),
        ),
      );
      await _pumpEventQueue();

      final started = await container
          .read(sessionViewProvider.notifier)
          .startScreenShare(sourceId: 'screen:0', sourceName: 'Display 0');
      expect(started, isFalse);
      expect(videoTrack.isStopped, isTrue);
      expect(displayStream.disposed, isTrue);
      expect(container.read(streamPublisherProvider).isActive, isFalse);
      final notices = container.read(noticeCenterProvider);
      expect(notices, hasLength(1));
      expect(notices.single.code, NoticeCode.screenShareUnsupported);
      expect(notices.single.tone, NoticeTone.info);

      final errorLogs = testTalker.history
          .where((entry) => entry.logLevel == LogLevel.error)
          .toList();
      expect(errorLogs, isEmpty);
      final unsupportedLogs = testTalker.history
          .whereType<StructuredTalkerLog>()
          .where(
            (entry) =>
                entry.title == 'stream' &&
                entry.logLevel == LogLevel.warning &&
                entry.fields?['code'] == 'screen_share_unsupported',
          )
          .toList();
      expect(unsupportedLogs, hasLength(1));
    });

    test('SessionController short-circuits startScreenShare and watchStream when screenShareSupported is false', () async {
      final events = StreamController<CoreEvent>.broadcast();
      final core = _FakeCoreSession(events);
      final bindings = _FakePublisherWebRtcBindings();

      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          webRtcBindingsProvider.overrideWithValue(bindings),
        ],
      );
      addTearDown(() async {
        await events.close();
        container.dispose();
      });

      container.read(sessionViewProvider);
      events.add(
        const CoreEvent.state(
          state: CoreSessionState.connected(
            clientId: 1,
            channelId: 5,
            screenShareSupported: false,
          ),
        ),
      );
      await _pumpEventQueue();

      final started = await container
          .read(sessionViewProvider.notifier)
          .startScreenShare(sourceId: 'screen:0', sourceName: 'Display 0');
      expect(started, isFalse);
      expect(bindings.displayMediaRequests, 0);
      expect(core.startedShares, isEmpty);
      expect(container.read(streamPublisherProvider).isActive, isFalse);
      expect(container.read(noticeCenterProvider), hasLength(1));
      expect(
        container.read(noticeCenterProvider).single.code,
        NoticeCode.screenShareUnsupported,
      );
      expect(container.read(noticeCenterProvider).single.tone, NoticeTone.info);

      const stream = StreamView(
        id: 'stream-unsupported',
        clientId: 2,
        name: 'Peer Screen',
        hasAudio: false,
      );
      final watched = await container
          .read(sessionViewProvider.notifier)
          .watchStream(stream);
      expect(watched, isFalse);
      expect(core.joinedStreams, isEmpty);
      expect(container.read(sessionViewProvider).watchingStreamId, isNull);
      expect(container.read(noticeCenterProvider), hasLength(1));
      expect(
        container.read(noticeCenterProvider).single.code,
        NoticeCode.screenShareUnsupported,
      );
      expect(container.read(noticeCenterProvider).single.tone, NoticeTone.info);
    });

    test(
      'describeCoreError maps screenShareUnsupported to localized notice copy',
      () {
        final en = lookupAppLocalizations(const Locale('en'));
        final zh = lookupAppLocalizations(const Locale('zh'));

        expect(
          describeCoreError(const CoreError.screenShareUnsupported(), en),
          en.noticeScreenShareUnsupported,
        );
        expect(
          describeCoreError(const CoreError.screenShareUnsupported(), zh),
          zh.noticeScreenShareUnsupported,
        );
      },
    );

    test('probes Retina source dimensions when getSettings is empty, detaches preview once measured, and scales viewers', () async {
      expect(
        computeScaleResolutionDownBy(
          sourceWidth: 1936,
          sourceHeight: 1088,
          resolution: ScreenShareResolutionPreset.p1080,
        ),
        closeTo(1936 / 1920, 0.0001),
      );

      final events = StreamController<CoreEvent>.broadcast();
      final core = _FakeCoreSession(events);
      final displayStream = _FakeMediaStream(
        'retina-display-stream',
        videoTracks: [
          _FakeMediaStreamTrack(
            trackId: 'video-retina',
            trackKind: 'video',
            settings: const {},
          ),
        ],
      );
      final bindings = _FakePublisherWebRtcBindings(
        displayStream: displayStream,
        asyncRendererFrameDimensions: true,
      );

      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          webRtcBindingsProvider.overrideWithValue(bindings),
          deepSleepDelayProvider.overrideWithValue(Duration.zero),
        ],
      );
      addTearDown(() async {
        await events.close();
        container.dispose();
      });

      container.read(sessionViewProvider);
      events.add(
        const CoreEvent.state(
          state: CoreSessionState.connected(
            clientId: 1,
            channelId: 5,
            screenShareSupported: true,
          ),
        ),
      );
      await _pumpEventQueue();

      final publisher = container.read(streamPublisherProvider.notifier);
      expect(
        await publisher.startScreenShare(
          sourceId: 'screen:0',
          sourceName: 'Retina Display',
          resolution: ScreenShareResolutionPreset.p720,
          frameRate: ScreenShareFrameRatePreset.fps30,
        ),
        isTrue,
      );
      events.add(
        const CoreEvent.screenSharePublished(streamId: 'pub-retina-probe'),
      );
      await _pumpEventQueue();

      final renderer = bindings.createdRenderers.single;
      expect(
        container.read(streamPublisherProvider).isPreviewExpanded,
        isFalse,
      );
      // Temporarily attached while probing unknown capture dimensions.
      expect(renderer.srcObject, same(displayStream));

      // Entering deep sleep before the first frame still detaches the preview texture.
      container
          .read(appPowerModeProvider.notifier)
          .updateWindowState(minimized: true);
      expect(renderer.srcObject, isNull);
      container
          .read(appPowerModeProvider.notifier)
          .updateWindowState(minimized: false);
      expect(renderer.srcObject, same(displayStream));

      // A viewer joining before the first frame starts at 1.0 until the probe lands.
      events.add(
        const CoreEvent.streamViewerJoinRequested(
          streamId: 'pub-retina-probe',
          viewerClid: 211,
        ),
      );
      await _pumpEventQueue();
      final earlySender = bindings.createdPeers.single.sendersList.single;
      expect(
        earlySender.updatedParameters?.encodings?.single.scaleResolutionDownBy,
        1.0,
      );

      // First captured Retina frame reports 2940x1912: immediately detaches collapsed
      // preview texture and updates the active viewer's sender scaling.
      renderer.value = renderer.value.copyWith(width: 2940, height: 1912);
      renderer.onResize?.call();
      await _pumpEventQueue();

      expect(renderer.srcObject, isNull);
      expect(
        earlySender.updatedParameters?.encodings?.single.scaleResolutionDownBy,
        closeTo(1912 / 720, 0.0001),
      );

      // Subsequent viewers immediately receive the cached Retina scale factor
      // without re-attaching the collapsed preview renderer.
      events.add(
        const CoreEvent.streamViewerJoinRequested(
          streamId: 'pub-retina-probe',
          viewerClid: 212,
        ),
      );
      await _pumpEventQueue();
      expect(renderer.srcObject, isNull);
      final laterSender = bindings.createdPeers.last.sendersList.single;
      expect(
        laterSender.updatedParameters?.encodings?.single.scaleResolutionDownBy,
        closeTo(1912 / 720, 0.0001),
      );
    });

    test('preserves probed source dimensions over stale track getSettings after collapsing preview', () async {
      final events = StreamController<CoreEvent>.broadcast();
      final core = _FakeCoreSession(events);
      final bindings = _FakePublisherWebRtcBindings(
        asyncRendererFrameDimensions: true,
      );

      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          webRtcBindingsProvider.overrideWithValue(bindings),
        ],
      );
      addTearDown(() async {
        await events.close();
        container.dispose();
      });

      container.read(sessionViewProvider);
      events.add(
        const CoreEvent.state(
          state: CoreSessionState.connected(
            clientId: 1,
            channelId: 5,
            screenShareSupported: true,
          ),
        ),
      );
      await _pumpEventQueue();

      final publisher = container.read(streamPublisherProvider.notifier);
      expect(
        await publisher.startScreenShare(
          sourceId: 'window:42',
          sourceName: 'Code Editor',
          resolution: ScreenShareResolutionPreset.p1080,
        ),
        isTrue,
      );
      events.add(
        const CoreEvent.screenSharePublished(streamId: 'pub-resize-preserve'),
      );
      await _pumpEventQueue();

      // Expand preview, receive real Retina resize, then collapse preview.
      publisher.togglePreviewExpanded();
      final renderer = bindings.createdRenderers.single;
      renderer.value = renderer.value.copyWith(width: 2940, height: 1912);
      renderer.onResize?.call();
      await _pumpEventQueue();
      publisher.togglePreviewExpanded();
      expect(renderer.srcObject, isNull);

      // New viewer after collapsing must use 2940x1912 instead of stale 1920x1080 track settings.
      events.add(
        const CoreEvent.streamViewerJoinRequested(
          streamId: 'pub-resize-preserve',
          viewerClid: 301,
        ),
      );
      await _pumpEventQueue();
      final sender = bindings.createdPeers.single.sendersList.single;
      expect(
        sender.updatedParameters?.encodings?.single.scaleResolutionDownBy,
        closeTo(1912 / 1080, 0.0001),
      );
    });

    Future<List<StructuredTalkerLog>> runTelemetryCase(
      Map<String, dynamic> trackSettings,
    ) async {
      final previousTalker = talker;
      final testTalker = Talker(
        logger: TalkerLogger(formatter: const PlainLoggerFormatter()),
        settings: TalkerSettings(useConsoleLogs: false),
      );
      talker = testTalker;
      addTearDown(() => talker = previousTalker);

      final events = StreamController<CoreEvent>.broadcast();
      final core = _FakeCoreSession(events);
      final videoTrack = _FakeMediaStreamTrack(
        trackId: 'video-hdr-telemetry',
        trackKind: 'video',
        settings: trackSettings,
      );
      final bindings = _FakePublisherWebRtcBindings(
        displayStream: _FakeMediaStream(
          'hdr-telemetry-stream',
          videoTracks: [videoTrack],
        ),
      );
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          webRtcBindingsProvider.overrideWithValue(bindings),
        ],
      );
      addTearDown(() async {
        await events.close();
        container.dispose();
      });

      final started = await container
          .read(streamPublisherProvider.notifier)
          .startScreenShare(
            sourceId: '0',
            sourceName: 'Display 1',
            sourceType: SourceType.Screen,
          );
      expect(started, isTrue);
      return testTalker.history
          .whereType<StructuredTalkerLog>()
          .where((entry) => entry.title == 'stream')
          .toList();
    }

    test('logs info telemetry when Windows WGC FP16 HDR capture activates', () async {
      final logs = await runTelemetryCase(const <String, dynamic>{
        'hdrCapturePath': 'wgc_fp16',
        'hdrColorSpace': 12,
        'hdrSdrWhiteLevel': 3000,
        'hdrBorderless': true,
      });

      final matching = logs
          .where((entry) => entry.fields?['capture_path'] == 'wgc_fp16')
          .toList();
      expect(matching, hasLength(1));
      expect(matching.single.logLevel, LogLevel.info);
      expect(matching.single.fields?['source_type'], 'screen');
      expect(matching.single.fields?['color_space'], 12);
      expect(matching.single.fields?['sdr_white_level'], 3000);
      expect(matching.single.fields?['borderless'], isTrue);
    });

    test('logs warning telemetry when Windows HDR capture degrades to WGC BGRA8 or falls back', () async {
      final degradedLogs = await runTelemetryCase(const <String, dynamic>{
        'hdrCapturePath': 'wgc_bgra8',
        'hdrColorSpace': 12,
        'hdrSdrWhiteLevel': 2500,
        'hdrBorderless': true,
        'hdrCaptureError': 'CreateFreeThreaded_fp16=0x887A0004',
      });
      final degraded = degradedLogs
          .where((entry) => entry.fields?['capture_path'] == 'wgc_bgra8')
          .toList();
      expect(degraded, hasLength(1));
      expect(degraded.single.logLevel, LogLevel.warning);
      expect(
        degraded.single.fields?['error'],
        'CreateFreeThreaded_fp16=0x887A0004',
      );

      final fallbackLogs = await runTelemetryCase(const <String, dynamic>{
        'hdrCapturePath': 'default_fallback',
        'hdrColorSpace': 12,
        'hdrSdrWhiteLevel': 2500,
        'hdrCaptureError': 'CreateForMonitor=0x80070057',
      });
      final fallback = fallbackLogs
          .where((entry) => entry.fields?['capture_path'] == 'default_fallback')
          .toList();
      expect(fallback, hasLength(1));
      expect(fallback.single.logLevel, LogLevel.warning);
      expect(fallback.single.fields?['error'], 'CreateForMonitor=0x80070057');
    });

    test('logs warning telemetry when Windows HDR DXGI probe fails', () async {
      final logs = await runTelemetryCase(const <String, dynamic>{
        'hdrCapturePath': 'default_probe_failed',
        'hdrCaptureReason': 'output6_unavailable',
      });

      final probeFailed = logs
          .where(
            (entry) => entry.fields?['capture_path'] == 'default_probe_failed',
          )
          .toList();
      expect(probeFailed, hasLength(1));
      expect(probeFailed.single.logLevel, LogLevel.warning);
      expect(probeFailed.single.fields?['reason'], 'output6_unavailable');
    });
  });
}
