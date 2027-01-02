import 'dart:async';

import 'package:flspeak/core/platform/desktop_window.dart';
import 'package:flspeak/core/power_mode.dart';
import 'package:flspeak/core/providers.dart';
import 'package:flspeak/core/stream_viewer.dart';
import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../support/fake_android_app_lifecycle.dart';

class _FakeCoreSession extends Fake implements CoreSession {
  _FakeCoreSession(this.eventsController);

  final StreamController<CoreEvent> eventsController;
  final joinedStreams = <({String streamId, int sourceClid})>[];
  final leftStreams = <String>[];
  final sentAnswers = <({String streamId, int targetClid, String sdp})>[];
  final sentIceCandidates =
      <
        ({String streamId, int targetClid, String sdp, String? mid, int? mLine})
      >[];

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
  }) async {
    sentAnswers.add((streamId: streamId, targetClid: targetClid, sdp: sdp));
  }

  @override
  Future<void> sendStreamIceCandidate({
    required String streamId,
    required int targetClid,
    required String sdp,
    String? mid,
    int? mLine,
  }) async {
    sentIceCandidates.add((
      streamId: streamId,
      targetClid: targetClid,
      sdp: sdp,
      mid: mid,
      mLine: mLine,
    ));
  }
}

class _FakeTransceiver extends Fake implements RTCRtpTransceiver {
  _FakeTransceiver({
    required this.kind,
    required this.midValue,
    required this.directionValue,
  });

  final RTCRtpMediaType kind;
  final String midValue;
  final TransceiverDirection directionValue;
  List<RTCRtpCodecCapability>? preferredCodecs;

  @override
  String get mid => midValue;

  @override
  Future<void> setCodecPreferences(List<RTCRtpCodecCapability> codecs) async {
    preferredCodecs = codecs;
  }
}

class _FakeMediaStreamTrack extends Fake implements MediaStreamTrack {
  _FakeMediaStreamTrack({required this.trackId, required this.trackKind});

  final String trackId;
  final String trackKind;
  bool isEnabled = true;
  bool isStopped = false;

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
  Future<void> stop() async {
    isStopped = true;
  }
}

class _FakeMediaStream extends Fake implements MediaStream {
  _FakeMediaStream(
    this.streamId, {
    List<MediaStreamTrack> audioTracks = const [],
    List<MediaStreamTrack> videoTracks = const [],
  }) : _audioTracks = List<MediaStreamTrack>.of(audioTracks),
       _videoTracks = List<MediaStreamTrack>.of(videoTracks);

  final String streamId;
  final List<MediaStreamTrack> _audioTracks;
  final List<MediaStreamTrack> _videoTracks;
  bool disposed = false;

  @override
  String get id => streamId;

  @override
  String get ownerTag => 'remote';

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
  }

  @override
  Future<void> dispose() async {
    disposed = true;
  }
}

class _FakeVideoRenderer extends RTCVideoRenderer {
  _FakeVideoRenderer({this.onInitialize, this.initializeGate});

  final void Function()? onInitialize;
  final Completer<void>? initializeGate;
  bool initialized = false;
  bool isDisposed = false;
  MediaStream? attachedStream;
  final List<({String? streamId, int videoTracks})> srcObjectAssignments = [];

  @override
  int? get textureId => initialized && !isDisposed ? 1 : null;

  @override
  bool get renderVideo => initialized && !isDisposed && attachedStream != null;

  @override
  MediaStream? get srcObject => attachedStream;

  @override
  set srcObject(MediaStream? stream) {
    attachedStream = stream;
    srcObjectAssignments.add((
      streamId: stream?.id,
      videoTracks: stream?.getVideoTracks().length ?? 0,
    ));
    value = stream == null
        ? RTCVideoValue.empty
        : value.copyWith(width: 1920, height: 1080, renderVideo: true);
  }

  @override
  Future<void> initialize() async {
    if (initializeGate != null) {
      await initializeGate!.future;
    }
    initialized = true;
    onInitialize?.call();
  }

  @override
  Future<void> dispose() async {
    if (isDisposed) return;
    isDisposed = true;
    attachedStream = null;
    await super.dispose();
  }
}

class _FakeRtpReceiver extends Fake implements RTCRtpReceiver {}

class _FakePeerConnection extends Fake implements RTCPeerConnection {
  _FakePeerConnection({
    required this.configuration,
    required this.answerSdp,
    this.remoteDescriptionGate,
    this.throwOnModifiedSetLocalDescription = false,
  });

  final Map<String, dynamic> configuration;
  final String answerSdp;
  final Completer<void>? remoteDescriptionGate;
  final bool throwOnModifiedSetLocalDescription;

  final List<_FakeTransceiver> addedTransceivers = [];
  final List<String> callOrder = [];
  final List<RTCIceCandidate> addedCandidates = [];
  List<StatsReport> statsReports = const [];
  int getStatsCalls = 0;
  RTCSessionDescription? remoteDescription;
  RTCSessionDescription? localDescription;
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
  }) async {
    final transceiver = _FakeTransceiver(
      kind: kind ?? RTCRtpMediaType.RTCRtpMediaTypeVideo,
      midValue: '${addedTransceivers.length}',
      directionValue: init?.direction ?? TransceiverDirection.RecvOnly,
    );
    addedTransceivers.add(transceiver);
    return transceiver;
  }

  @override
  Future<void> setRemoteDescription(RTCSessionDescription description) async {
    if (remoteDescriptionGate != null) {
      await remoteDescriptionGate!.future;
    }
    remoteDescription = description;
    callOrder.add('setRemoteDescription');
  }

  @override
  Future<void> addCandidate(RTCIceCandidate candidate) async {
    addedCandidates.add(candidate);
    callOrder.add('addCandidate:${candidate.candidate}');
  }

  @override
  Future<RTCSessionDescription> createAnswer([
    Map<String, dynamic>? constraints,
  ]) async {
    callOrder.add('createAnswer');
    return RTCSessionDescription(answerSdp, 'answer');
  }

  @override
  Future<void> setLocalDescription(RTCSessionDescription description) async {
    if (throwOnModifiedSetLocalDescription && description.sdp != answerSdp) {
      throw Exception('INVALID_MODIFICATION: modified local answer');
    }
    localDescription = description;
    callOrder.add('setLocalDescription');
  }

  @override
  Future<List<StatsReport>> getStats([MediaStreamTrack? track]) async {
    getStatsCalls++;
    return statsReports;
  }

  @override
  Future<void> close() async {
    closed = true;
    callOrder.add('close');
  }

  @override
  Future<void> dispose() async {
    disposed = true;
    callOrder.add('dispose');
  }
}

class _FakeWebRtcBindings extends WebRtcBindings {
  _FakeWebRtcBindings({
    this.remoteDescriptionGate,
    this.answerSdp,
    this.throwOnModifiedSetLocalDescription = false,
  });

  final Completer<void>? remoteDescriptionGate;
  final String? answerSdp;
  final bool throwOnModifiedSetLocalDescription;
  final List<Completer<void>> rendererInitializeGates = [];
  final List<Completer<void>> createPeerGates = [];
  Future<void> Function(double volume, MediaStreamTrack track)?
  onSetTrackVolume;
  final List<_FakePeerConnection> createdPeers = [];
  final List<_FakeVideoRenderer> createdRenderers = [];
  final List<({double volume, String? trackId})> volumeUpdates = [];
  final List<String> lifecycleEvents = [];

  @override
  Future<void> ensureInitialized() async {
    lifecycleEvents.add('ensureInitialized');
  }

  @override
  Future<RTCPeerConnection> createPeer(
    Map<String, dynamic> configuration, [
    Map<String, dynamic> constraints = const {},
  ]) async {
    lifecycleEvents.add('createPeer');
    if (createPeerGates.isNotEmpty) {
      final gate = createPeerGates.removeAt(0);
      await gate.future;
    }
    final peer = _FakePeerConnection(
      configuration: configuration,
      answerSdp: answerSdp ?? _sampleNonVp8FirstAnswerSdp,
      remoteDescriptionGate: remoteDescriptionGate,
      throwOnModifiedSetLocalDescription: throwOnModifiedSetLocalDescription,
    );
    createdPeers.add(peer);
    return peer;
  }

  @override
  RTCVideoRenderer createVideoRenderer() {
    final gate = rendererInitializeGates.isNotEmpty
        ? rendererInitializeGates.removeAt(0)
        : null;
    final renderer = _FakeVideoRenderer(
      onInitialize: () => lifecycleEvents.add('rendererInitialize'),
      initializeGate: gate,
    );
    createdRenderers.add(renderer);
    return renderer;
  }

  @override
  Future<MediaStream> createMediaStream(String label) async {
    return _FakeMediaStream(label);
  }

  @override
  Future<RTCRtpCapabilities?> getVideoReceiverCapabilities() async {
    return RTCRtpCapabilities(
      codecs: [
        RTCRtpCodecCapability(
          clockRate: 90000,
          mimeType: 'video/H264',
          sdpFmtpLine: 'profile-level-id=42e01f',
        ),
        RTCRtpCodecCapability(clockRate: 90000, mimeType: 'video/VP8'),
      ],
      headerExtensions: const [],
      fecMechanisms: const [],
    );
  }

  @override
  Future<void> setTrackVolume(double volume, MediaStreamTrack track) async {
    volumeUpdates.add((volume: volume, trackId: track.id));
    await onSetTrackVolume?.call(volume, track);
  }
}

const _sampleOfferSdp =
    'v=0\r\n'
    'o=- 1 2 IN IP4 127.0.0.1\r\n'
    's=-\r\n'
    't=0 0\r\n'
    'a=group:BUNDLE 0 1\r\n'
    'm=video 9 UDP/TLS/RTP/SAVPF 102 103 96 97\r\n'
    'c=IN IP4 0.0.0.0\r\n'
    'a=mid:0\r\n'
    'a=sendonly\r\n'
    'a=rtpmap:102 H264/90000\r\n'
    'a=rtpmap:103 rtx/90000\r\n'
    'a=fmtp:103 apt=102\r\n'
    'a=rtpmap:96 VP8/90000\r\n'
    'a=rtpmap:97 rtx/90000\r\n'
    'a=fmtp:97 apt=96\r\n'
    'm=audio 9 UDP/TLS/RTP/SAVPF 111\r\n'
    'c=IN IP4 0.0.0.0\r\n'
    'a=mid:1\r\n'
    'a=sendonly\r\n'
    'a=rtpmap:111 opus/48000/2\r\n';

const _sampleNonVp8FirstAnswerSdp =
    'v=0\r\n'
    'o=- 3 4 IN IP4 127.0.0.1\r\n'
    's=-\r\n'
    't=0 0\r\n'
    'a=group:BUNDLE 0 1\r\n'
    'm=video 9 UDP/TLS/RTP/SAVPF 102 103 96 97\r\n'
    'c=IN IP4 0.0.0.0\r\n'
    'a=mid:0\r\n'
    'a=recvonly\r\n'
    'a=rtpmap:102 H264/90000\r\n'
    'a=rtpmap:103 rtx/90000\r\n'
    'a=fmtp:103 apt=102\r\n'
    'a=rtpmap:96 VP8/90000\r\n'
    'a=rtpmap:97 rtx/90000\r\n'
    'a=fmtp:97 apt=96\r\n'
    'm=audio 9 UDP/TLS/RTP/SAVPF 111\r\n'
    'c=IN IP4 0.0.0.0\r\n'
    'a=mid:1\r\n'
    'a=recvonly\r\n'
    'a=rtpmap:111 opus/48000/2\r\n';

/// 真实 libwebrtc（Chromium）生成的 2 条 m-line、约 5 KB Offer，含 VP8/VP9/AV1/H264
/// 与 RTX/red/ulpfec。用来验证 SDP 重写在真实载荷上仍自洽。
const _realLibwebrtcOfferSdp =
    'v=0\r\n'
    'o=- 8364204764808447283 2 IN IP4 127.0.0.1\r\n'
    's=-\r\n'
    't=0 0\r\n'
    'a=group:BUNDLE 0 1\r\n'
    'a=extmap-allow-mixed\r\n'
    'a=msid-semantic: WMS 5fab3177-825a-4f8e-a970-ad92889d3546\r\n'
    'm=video 9 UDP/TLS/RTP/SAVPF 96 97 102 103 104 107 108 109 114 115 116 117 39 40 45 46 98 99 100 101 118 119 120\r\n'
    'c=IN IP4 0.0.0.0\r\n'
    'a=rtcp:9 IN IP4 0.0.0.0\r\n'
    'a=ice-ufrag:HMHZ\r\n'
    'a=ice-pwd:VrAsNfLk/l06iEK3KQN2E1YO\r\n'
    'a=ice-options:trickle\r\n'
    'a=fingerprint:sha-256 6F:13:B0:DA:23:7F:CA:9C:D3:09:84:1D:64:68:F1:36:67:D3:E0:E1:B7:FB:42:1E:E1:20:04:B5:CB:A3:21:34\r\n'
    'a=setup:actpass\r\n'
    'a=mid:0\r\n'
    'a=extmap:1 urn:ietf:params:rtp-hdrext:toffset\r\n'
    'a=extmap:2 http://www.webrtc.org/experiments/rtp-hdrext/abs-send-time\r\n'
    'a=extmap:3 urn:3gpp:video-orientation\r\n'
    'a=extmap:4 http://www.ietf.org/id/draft-holmer-rmcat-transport-wide-cc-extensions-01\r\n'
    'a=extmap:5 http://www.webrtc.org/experiments/rtp-hdrext/playout-delay\r\n'
    'a=extmap:6 http://www.webrtc.org/experiments/rtp-hdrext/video-content-type\r\n'
    'a=extmap:7 http://www.webrtc.org/experiments/rtp-hdrext/video-timing\r\n'
    'a=extmap:8 http://www.webrtc.org/experiments/rtp-hdrext/color-space\r\n'
    'a=extmap:9 urn:ietf:params:rtp-hdrext:sdes:mid\r\n'
    'a=extmap:10 urn:ietf:params:rtp-hdrext:sdes:rtp-stream-id\r\n'
    'a=extmap:11 urn:ietf:params:rtp-hdrext:sdes:repaired-rtp-stream-id\r\n'
    'a=sendrecv\r\n'
    'a=msid:5fab3177-825a-4f8e-a970-ad92889d3546 1ebd1994-92bf-4fbd-9abc-082641e0fb6d\r\n'
    'a=rtcp-mux\r\n'
    'a=rtcp-rsize\r\n'
    'a=rtcp-xr:rcvr-rtt=all\r\n'
    'a=rtpmap:96 VP8/90000\r\n'
    'a=rtcp-fb:96 goog-remb\r\n'
    'a=rtcp-fb:96 transport-cc\r\n'
    'a=rtcp-fb:96 ccm fir\r\n'
    'a=rtcp-fb:96 nack\r\n'
    'a=rtcp-fb:96 nack pli\r\n'
    'a=rtpmap:97 rtx/90000\r\n'
    'a=fmtp:97 apt=96\r\n'
    'a=rtpmap:102 H264/90000\r\n'
    'a=rtcp-fb:102 goog-remb\r\n'
    'a=rtcp-fb:102 transport-cc\r\n'
    'a=rtcp-fb:102 ccm fir\r\n'
    'a=rtcp-fb:102 nack\r\n'
    'a=rtcp-fb:102 nack pli\r\n'
    'a=fmtp:102 level-asymmetry-allowed=1;packetization-mode=1;profile-level-id=42001f\r\n'
    'a=rtpmap:103 rtx/90000\r\n'
    'a=fmtp:103 apt=102\r\n'
    'a=rtpmap:104 H264/90000\r\n'
    'a=rtcp-fb:104 goog-remb\r\n'
    'a=rtcp-fb:104 transport-cc\r\n'
    'a=rtcp-fb:104 ccm fir\r\n'
    'a=rtcp-fb:104 nack\r\n'
    'a=rtcp-fb:104 nack pli\r\n'
    'a=fmtp:104 level-asymmetry-allowed=1;packetization-mode=0;profile-level-id=42001f\r\n'
    'a=rtpmap:107 rtx/90000\r\n'
    'a=fmtp:107 apt=104\r\n'
    'a=rtpmap:108 H264/90000\r\n'
    'a=rtcp-fb:108 goog-remb\r\n'
    'a=rtcp-fb:108 transport-cc\r\n'
    'a=rtcp-fb:108 ccm fir\r\n'
    'a=rtcp-fb:108 nack\r\n'
    'a=rtcp-fb:108 nack pli\r\n'
    'a=fmtp:108 level-asymmetry-allowed=1;packetization-mode=1;profile-level-id=42e01f\r\n'
    'a=rtpmap:109 rtx/90000\r\n'
    'a=fmtp:109 apt=108\r\n'
    'a=rtpmap:114 H264/90000\r\n'
    'a=rtcp-fb:114 goog-remb\r\n'
    'a=rtcp-fb:114 transport-cc\r\n'
    'a=rtcp-fb:114 ccm fir\r\n'
    'a=rtcp-fb:114 nack\r\n'
    'a=rtcp-fb:114 nack pli\r\n'
    'a=fmtp:114 level-asymmetry-allowed=1;packetization-mode=0;profile-level-id=42e01f\r\n'
    'a=rtpmap:115 rtx/90000\r\n'
    'a=fmtp:115 apt=114\r\n'
    'a=rtpmap:116 H264/90000\r\n'
    'a=rtcp-fb:116 goog-remb\r\n'
    'a=rtcp-fb:116 transport-cc\r\n'
    'a=rtcp-fb:116 ccm fir\r\n'
    'a=rtcp-fb:116 nack\r\n'
    'a=rtcp-fb:116 nack pli\r\n'
    'a=fmtp:116 level-asymmetry-allowed=1;packetization-mode=1;profile-level-id=4d001f\r\n'
    'a=rtpmap:117 rtx/90000\r\n'
    'a=fmtp:117 apt=116\r\n'
    'a=rtpmap:39 H264/90000\r\n'
    'a=rtcp-fb:39 goog-remb\r\n'
    'a=rtcp-fb:39 transport-cc\r\n'
    'a=rtcp-fb:39 ccm fir\r\n'
    'a=rtcp-fb:39 nack\r\n'
    'a=rtcp-fb:39 nack pli\r\n'
    'a=fmtp:39 level-asymmetry-allowed=1;packetization-mode=0;profile-level-id=4d001f\r\n'
    'a=rtpmap:40 rtx/90000\r\n'
    'a=fmtp:40 apt=39\r\n'
    'a=rtpmap:45 AV1/90000\r\n'
    'a=rtcp-fb:45 goog-remb\r\n'
    'a=rtcp-fb:45 transport-cc\r\n'
    'a=rtcp-fb:45 ccm fir\r\n'
    'a=rtcp-fb:45 nack\r\n'
    'a=rtcp-fb:45 nack pli\r\n'
    'a=fmtp:45 level-idx=5;profile=0;tier=0\r\n'
    'a=rtpmap:46 rtx/90000\r\n'
    'a=fmtp:46 apt=45\r\n'
    'a=rtpmap:98 VP9/90000\r\n'
    'a=rtcp-fb:98 goog-remb\r\n'
    'a=rtcp-fb:98 transport-cc\r\n'
    'a=rtcp-fb:98 ccm fir\r\n'
    'a=rtcp-fb:98 nack\r\n'
    'a=rtcp-fb:98 nack pli\r\n'
    'a=fmtp:98 profile-id=0\r\n'
    'a=rtpmap:99 rtx/90000\r\n'
    'a=fmtp:99 apt=98\r\n'
    'a=rtpmap:100 VP9/90000\r\n'
    'a=rtcp-fb:100 goog-remb\r\n'
    'a=rtcp-fb:100 transport-cc\r\n'
    'a=rtcp-fb:100 ccm fir\r\n'
    'a=rtcp-fb:100 nack\r\n'
    'a=rtcp-fb:100 nack pli\r\n'
    'a=fmtp:100 profile-id=2\r\n'
    'a=rtpmap:101 rtx/90000\r\n'
    'a=fmtp:101 apt=100\r\n'
    'a=rtpmap:118 red/90000\r\n'
    'a=rtpmap:119 rtx/90000\r\n'
    'a=fmtp:119 apt=118\r\n'
    'a=rtpmap:120 ulpfec/90000\r\n'
    'a=ssrc-group:FID 1531688491 1908866941\r\n'
    'a=ssrc:1531688491 cname:dwKVQolmiETMm27d\r\n'
    'a=ssrc:1531688491 msid:5fab3177-825a-4f8e-a970-ad92889d3546 1ebd1994-92bf-4fbd-9abc-082641e0fb6d\r\n'
    'a=ssrc:1908866941 cname:dwKVQolmiETMm27d\r\n'
    'a=ssrc:1908866941 msid:5fab3177-825a-4f8e-a970-ad92889d3546 1ebd1994-92bf-4fbd-9abc-082641e0fb6d\r\n'
    'm=audio 9 UDP/TLS/RTP/SAVPF 111 63 9 0 8 13 110 126\r\n'
    'c=IN IP4 0.0.0.0\r\n'
    'a=rtcp:9 IN IP4 0.0.0.0\r\n'
    'a=ice-ufrag:HMHZ\r\n'
    'a=ice-pwd:VrAsNfLk/l06iEK3KQN2E1YO\r\n'
    'a=ice-options:trickle\r\n'
    'a=fingerprint:sha-256 6F:13:B0:DA:23:7F:CA:9C:D3:09:84:1D:64:68:F1:36:67:D3:E0:E1:B7:FB:42:1E:E1:20:04:B5:CB:A3:21:34\r\n'
    'a=setup:actpass\r\n'
    'a=mid:1\r\n'
    'a=extmap:14 urn:ietf:params:rtp-hdrext:ssrc-audio-level\r\n'
    'a=extmap:2 http://www.webrtc.org/experiments/rtp-hdrext/abs-send-time\r\n'
    'a=extmap:4 http://www.ietf.org/id/draft-holmer-rmcat-transport-wide-cc-extensions-01\r\n'
    'a=extmap:9 urn:ietf:params:rtp-hdrext:sdes:mid\r\n'
    'a=sendonly\r\n'
    'a=msid:- 79963b1e-8f8f-4046-ab5c-40d7b21d1464\r\n'
    'a=rtcp-mux\r\n'
    'a=rtcp-rsize\r\n'
    'a=rtcp-xr:rcvr-rtt=all\r\n'
    'a=rtpmap:111 opus/48000/2\r\n'
    'a=rtcp-fb:111 transport-cc\r\n'
    'a=fmtp:111 minptime=10;useinbandfec=1\r\n'
    'a=rtpmap:63 red/48000/2\r\n'
    'a=fmtp:63 111/111\r\n'
    'a=rtpmap:9 G722/8000\r\n'
    'a=rtpmap:0 PCMU/8000\r\n'
    'a=rtpmap:8 PCMA/8000\r\n'
    'a=rtpmap:13 CN/8000\r\n'
    'a=rtpmap:110 telephone-event/48000\r\n'
    'a=rtpmap:126 telephone-event/8000\r\n'
    'a=ssrc:1117638041 cname:dwKVQolmiETMm27d\r\n'
    'a=ssrc:1117638041 msid:- 79963b1e-8f8f-4046-ab5c-40d7b21d1464\r\n';

List<List<String>> _sdpSections(String sdp) {
  final sections = <List<String>>[];
  for (final line in sdp.split(RegExp(r'\r?\n'))) {
    if (line.startsWith('m=')) {
      sections.add(<String>[]);
    }
    if (sections.isNotEmpty) {
      sections.last.add(line);
    }
  }
  return sections;
}

/// 每个 m= 段里用到的 PT 都必须有 rtpmap；RTX 的 apt 必须指向仍保留的编码；
/// 属性行不能引用已被裁剪的 PT；a=mid 数量与 m= 段数量一致。
void _expectSelfConsistentSdp(String sdp) {
  final sections = _sdpSections(sdp);
  expect(sections, hasLength(2));
  expect(
    sdp.split(RegExp(r'\r?\n')).where((line) => line.startsWith('a=mid:')),
    hasLength(sections.length),
  );
  for (final section in sections) {
    final pts = section.first.trim().split(RegExp(r'\s+')).sublist(3).toSet();
    final rtpmapPts = <String>{};
    for (final line in section.skip(1)) {
      final rtpmap = RegExp(r'^a=rtpmap:(\d+)\s').firstMatch(line);
      if (rtpmap != null) {
        rtpmapPts.add(rtpmap.group(1)!);
      }
    }
    expect(
      rtpmapPts,
      containsAll(pts),
      reason: 'PT in the m= section is missing a=rtpmap: ${section.first}',
    );
    for (final line in section.skip(1)) {
      final attr = RegExp(r'^a=(rtpmap|rtcp-fb|fmtp):(\d+)\b').firstMatch(line);
      if (attr != null) {
        expect(
          pts,
          contains(attr.group(2)!),
          reason: 'attribute references a pruned PT: $line',
        );
      }
      final apt = RegExp(r'^a=fmtp:(\d+)\s.*\bapt=(\d+)\b').firstMatch(line);
      if (apt != null) {
        expect(pts, contains(apt.group(1)!));
        expect(pts, contains(apt.group(2)!));
        expect(rtpmapPts, contains(apt.group(2)!));
      }
    }
  }
}

Future<void> _pumpEventQueue() async {
  for (var i = 0; i < 6; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  group('TS6 SDP compatibility helpers', () {
    test('preferVp8InSdp moves VP8 and its RTX payload types to the front while preserving m=audio', () {
      final result = preferVp8InSdp(_sampleOfferSdp);
      expect(result, contains('m=video 9 UDP/TLS/RTP/SAVPF 96 97 102 103\r\n'));
      final layout = inspectSdpMediaLayout(result);
      expect(layout.hasVideo, isTrue);
      expect(layout.hasAudio, isTrue);
      expect(layout.videoMid, '0');
      expect(layout.audioMid, '1');
      expect(layout.isTs6Compatible, isTrue);
    });

    test('normalizeSdpForTs6 appends a recvonly m=audio section if an SDP omitted audio', () {
      const videoOnlySdp =
          'v=0\r\n'
          'm=video 9 UDP/TLS/RTP/SAVPF 102 96\r\n'
          'a=mid:0\r\n'
          'a=rtpmap:102 H264/90000\r\n'
          'a=rtpmap:96 VP8/90000\r\n';
      final normalized = normalizeSdpForTs6(videoOnlySdp);
      expect(normalized, contains('m=video 9 UDP/TLS/RTP/SAVPF 96 102\r\n'));
      final layout = inspectSdpMediaLayout(normalized);
      expect(layout.hasVideo, isTrue);
      expect(layout.hasAudio, isTrue);
      expect(layout.videoMid, '0');
      expect(layout.audioMid, '1');
      expect(layout.isTs6Compatible, isTrue);
    });
  });

  group('StreamViewerController & SessionController integration', () {
    test('negotiates TS6 viewer offer/answer with MID 0=video, MID 1=audio, H264 priority, and cached early ICE candidates', () async {
      final events = StreamController<CoreEvent>.broadcast();
      final core = _FakeCoreSession(events);
      final remoteGate = Completer<void>();
      final bindings = _FakeWebRtcBindings(remoteDescriptionGate: remoteGate);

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
            channelId: 10,
            screenShareSupported: true,
          ),
        ),
      );
      const stream = StreamView(
        id: 'stream-42',
        clientId: 7,
        name: 'Alice Screen',
        hasAudio: false,
      );
      events.add(const CoreEvent.streams(streams: [stream]));
      await _pumpEventQueue();

      expect(container.read(sessionViewProvider).streams, [stream]);

      // 1. User clicks watch -> triggers JoinStream.
      final joined = await container
          .read(sessionViewProvider.notifier)
          .watchStream(stream);
      expect(joined, isTrue);
      expect(core.joinedStreams, [(streamId: 'stream-42', sourceClid: 7)]);
      expect(container.read(sessionViewProvider).watchingStreamId, 'stream-42');
      expect(container.read(streamViewerProvider).isConnecting, isTrue);

      // 2. Receive StreamOffer -> creates RTCPeerConnection and starts setRemoteDescription.
      events.add(
        const CoreEvent.streamOffer(
          streamId: 'stream-42',
          sourceClientId: 7,
          sdp: _sampleOfferSdp,
        ),
      );
      await _pumpEventQueue();

      expect(bindings.createdPeers, hasLength(1));
      final peer = bindings.createdPeers.single;
      expect(peer.configuration['iceServers'], defaultStreamIceServers);

      // Verify TS6 constraints: MID 0 = video (RecvOnly), MID 1 = audio (RecvOnly)
      // even though stream.hasAudio is false!
      expect(peer.addedTransceivers, hasLength(2));
      expect(
        peer.addedTransceivers[0].kind,
        RTCRtpMediaType.RTCRtpMediaTypeVideo,
      );
      expect(peer.addedTransceivers[0].mid, '0');
      expect(
        peer.addedTransceivers[0].directionValue,
        TransceiverDirection.RecvOnly,
      );
      expect(
        peer.addedTransceivers[0].preferredCodecs?.first.mimeType.toLowerCase(),
        'video/h264',
      );
      expect(
        peer.addedTransceivers[1].kind,
        RTCRtpMediaType.RTCRtpMediaTypeAudio,
      );
      expect(peer.addedTransceivers[1].mid, '1');
      expect(
        peer.addedTransceivers[1].directionValue,
        TransceiverDirection.RecvOnly,
      );

      // 3. Early remote ICE candidates arrive BEFORE setRemoteDescription completes.
      events.add(
        const CoreEvent.streamIceCandidate(
          streamId: 'stream-42',
          sourceClientId: 7,
          sdp: 'candidate:1 1 UDP 2122252543 192.0.2.1 50000 typ host',
          mid: '0',
          mLine: 0,
        ),
      );
      events.add(
        const CoreEvent.streamIceCandidate(
          streamId: 'stream-42',
          sourceClientId: 7,
          sdp: 'candidate:2 1 UDP 2122252543 192.0.2.1 50001 typ host',
          mid: '1',
          mLine: 1,
        ),
      );
      await _pumpEventQueue();
      expect(peer.addedCandidates, isEmpty);

      // 4. Complete setRemoteDescription -> cached candidates flush in order,
      // Answer is created with H264 first & m=audio preserved, and sent via FFI.
      remoteGate.complete();
      await _pumpEventQueue();

      expect(peer.callOrder, [
        'setRemoteDescription',
        'addCandidate:candidate:1 1 UDP 2122252543 192.0.2.1 50000 typ host',
        'addCandidate:candidate:2 1 UDP 2122252543 192.0.2.1 50001 typ host',
        'createAnswer',
        'setLocalDescription',
      ]);
      expect(core.sentAnswers, hasLength(1));
      final sentAnswer = core.sentAnswers.single;
      expect(sentAnswer.streamId, 'stream-42');
      expect(sentAnswer.targetClid, 7);
      expect(
        sentAnswer.sdp,
        contains('m=video 9 UDP/TLS/RTP/SAVPF 102 103 96 97\r\n'),
      );
      expect(inspectSdpMediaLayout(sentAnswer.sdp).isTs6Compatible, isTrue);

      // 5. Local ICE candidate -> forwarded via FFI SendStreamIceCandidate.
      peer.onIceCandidate?.call(
        RTCIceCandidate(
          'candidate:local 1 UDP 2122252543 198.51.100.2 60000 typ host',
          '0',
          0,
        ),
      );
      await _pumpEventQueue();
      expect(core.sentIceCandidates, [
        (
          streamId: 'stream-42',
          targetClid: 7,
          sdp: 'candidate:local 1 UDP 2122252543 198.51.100.2 60000 typ host',
          mid: '0',
          mLine: 0,
        ),
      ]);

      // 6. Remote track arrives -> attaches to renderer & supports mute toggle.
      final audioTrack = _FakeMediaStreamTrack(
        trackId: 'audio-track-1',
        trackKind: 'audio',
      );
      final videoTrack = _FakeMediaStreamTrack(
        trackId: 'video-track-1',
        trackKind: 'video',
      );
      final remoteStream = _FakeMediaStream(
        'remote-ms-1',
        audioTracks: [audioTrack],
        videoTracks: [videoTrack],
      );
      peer.onTrack?.call(
        RTCTrackEvent(
          receiver: _FakeRtpReceiver(),
          streams: [remoteStream],
          track: videoTrack,
          transceiver: peer.addedTransceivers.first,
        ),
      );
      await _pumpEventQueue();

      final viewerState = container.read(streamViewerProvider);
      expect(viewerState.hasVideo, isTrue);
      expect(viewerState.isConnecting, isFalse);
      expect(bindings.createdRenderers.single.srcObject, same(remoteStream));

      await container.read(streamViewerProvider.notifier).toggleMuted();
      expect(container.read(streamViewerProvider).isMuted, isTrue);
      expect(audioTrack.enabled, isFalse);
      expect(bindings.volumeUpdates.last, (
        volume: 0.0,
        trackId: 'audio-track-1',
      ));

      // 7. User closes viewer -> destroys RTCPeerConnection and RTCVideoRenderer.
      final renderer = bindings.createdRenderers.single;
      await container.read(sessionViewProvider.notifier).leaveStream();
      expect(core.leftStreams, ['stream-42']);
      expect(container.read(streamViewerProvider).renderer, isNull);
      expect(container.read(streamViewerProvider).isActive, isFalse);
      expect(renderer.isDisposed, isTrue);
      expect(peer.closed, isTrue);
      expect(peer.disposed, isTrue);
      expect(
        peer.callOrder.indexOf('dispose'),
        lessThan(peer.callOrder.indexOf('close')),
      );
    });

    test('destroys RTCPeerConnection and RTCVideoRenderer on StreamEnded and channel switch', () async {
      final events = StreamController<CoreEvent>.broadcast();
      final core = _FakeCoreSession(events);
      final bindings = _FakeWebRtcBindings();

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
            channelId: 10,
            screenShareSupported: true,
          ),
        ),
      );
      const stream = StreamView(
        id: 'stream-99',
        clientId: 8,
        name: 'Bob Screen',
        hasAudio: true,
      );
      events.add(const CoreEvent.streams(streams: [stream]));
      await _pumpEventQueue();

      await container.read(sessionViewProvider.notifier).watchStream(stream);
      events.add(
        const CoreEvent.streamOffer(
          streamId: 'stream-99',
          sourceClientId: 8,
          sdp: _sampleOfferSdp,
        ),
      );
      await _pumpEventQueue();

      final firstPeer = bindings.createdPeers.first;
      final firstRenderer = bindings.createdRenderers.first;
      expect(firstPeer.disposed, isFalse);
      expect(firstRenderer.isDisposed, isFalse);

      // StreamEnded destroys peer and renderer.
      events.add(
        const CoreEvent.streamEnded(
          streamId: 'stream-99',
          reason: StreamEndReason.sourceStopped,
        ),
      );
      await _pumpEventQueue();

      expect(firstPeer.closed, isTrue);
      expect(firstPeer.disposed, isTrue);
      expect(firstRenderer.isDisposed, isTrue);
      expect(container.read(streamViewerProvider).renderer, isNull);

      // Start watching again, then switch channels -> destroys peer and renderer.
      await container.read(sessionViewProvider.notifier).watchStream(stream);
      events.add(
        const CoreEvent.streamOffer(
          streamId: 'stream-99',
          sourceClientId: 8,
          sdp: _sampleOfferSdp,
        ),
      );
      await _pumpEventQueue();

      final secondPeer = bindings.createdPeers.last;
      final secondRenderer = bindings.createdRenderers.last;
      expect(secondPeer.disposed, isFalse);
      expect(secondRenderer.isDisposed, isFalse);

      events.add(
        const CoreEvent.clientMoved(
          client: ClientView(id: 1, nickname: 'Me', uid: 'self', channelId: 20),
        ),
      );
      await _pumpEventQueue();

      expect(secondPeer.closed, isTrue);
      expect(secondPeer.disposed, isTrue);
      expect(secondRenderer.isDisposed, isTrue);
      expect(container.read(streamViewerProvider).renderer, isNull);
    });

    test('preferVideoCodecOnTransceiver passes only primary codecs in preference order without RTX or RED/ULPFEC', () async {
      final vp8 = RTCRtpCodecCapability(
        clockRate: 90000,
        mimeType: 'video/VP8',
      );
      final rtxVp8 = RTCRtpCodecCapability(
        clockRate: 90000,
        mimeType: 'video/rtx',
      );
      final h264 = RTCRtpCodecCapability(
        clockRate: 90000,
        mimeType: 'video/H264',
        sdpFmtpLine: 'profile-level-id=42e01f',
      );
      final rtxH264 = RTCRtpCodecCapability(
        clockRate: 90000,
        mimeType: 'video/rtx',
      );
      final red = RTCRtpCodecCapability(
        clockRate: 90000,
        mimeType: 'video/red',
      );
      final ulpfec = RTCRtpCodecCapability(
        clockRate: 90000,
        mimeType: 'video/ulpfec',
      );

      final capabilities = RTCRtpCapabilities(
        codecs: [h264, rtxH264, vp8, rtxVp8, red, ulpfec],
      );

      final transceiver = _FakeTransceiver(
        kind: RTCRtpMediaType.RTCRtpMediaTypeVideo,
        midValue: '0',
        directionValue: TransceiverDirection.SendRecv,
      );

      await preferVideoCodecOnTransceiver(
        capabilities: capabilities,
        transceiver: transceiver,
        preferredMimeType: 'video/vp8',
      );

      expect(transceiver.preferredCodecs, [vp8, h264]);
    });

    test('ensureAudioDirectionInSdp replaces existing direction or inserts when absent', () {
      const sdpWithInactive =
          'v=0\r\n'
          'm=video 9 UDP/TLS/RTP/SAVPF 96\r\n'
          'a=mid:0\r\n'
          'a=sendonly\r\n'
          'm=audio 9 UDP/TLS/RTP/SAVPF 111\r\n'
          'a=mid:1\r\n'
          'a=inactive\r\n'
          'a=rtpmap:111 opus/48000/2\r\n';

      final resultSendonly = ensureAudioDirectionInSdp(
        sdpWithInactive,
        'sendonly',
      );
      expect(resultSendonly, contains('m=audio 9 UDP/TLS/RTP/SAVPF 111\r\n'));
      expect(resultSendonly, contains('a=mid:1\r\na=sendonly\r\n'));
      expect(resultSendonly, isNot(contains('a=inactive')));

      const sdpWithoutDirection =
          'v=0\r\n'
          'm=video 9 UDP/TLS/RTP/SAVPF 96\r\n'
          'a=mid:0\r\n'
          'a=sendonly\r\n'
          'm=audio 9 UDP/TLS/RTP/SAVPF 111\r\n'
          'a=mid:1\r\n'
          'a=rtpmap:111 opus/48000/2\r\n';

      final resultInserted = ensureAudioDirectionInSdp(
        sdpWithoutDirection,
        'sendonly',
      );
      expect(resultInserted, contains('a=mid:1\r\na=sendonly\r\n'));

      const sdpWithSendrecv =
          'v=0\r\n'
          'm=video 9 UDP/TLS/RTP/SAVPF 96\r\n'
          'a=mid:0\r\n'
          'a=sendrecv\r\n'
          'm=audio 9 UDP/TLS/RTP/SAVPF 111\r\n'
          'a=mid:1\r\n'
          'a=sendrecv\r\n'
          'a=rtpmap:111 opus/48000/2\r\n';

      final resultRecvonly = ensureAudioDirectionInSdp(
        sdpWithSendrecv,
        'recvonly',
      );
      expect(
        resultRecvonly,
        contains('m=video 9 UDP/TLS/RTP/SAVPF 96\r\na=mid:0\r\na=sendrecv'),
      );
      expect(
        resultRecvonly,
        contains('m=audio 9 UDP/TLS/RTP/SAVPF 111\r\na=mid:1\r\na=recvonly'),
      );
    });

    test('normalizeSdpForTs6 converts a=inactive in m=audio to sendonly for publisher offers', () {
      const offerWithInactiveAudio =
          'v=0\r\n'
          'm=video 9 UDP/TLS/RTP/SAVPF 102 96\r\n'
          'a=mid:0\r\n'
          'a=sendonly\r\n'
          'a=rtpmap:102 H264/90000\r\n'
          'a=rtpmap:96 VP8/90000\r\n'
          'm=audio 9 UDP/TLS/RTP/SAVPF 111\r\n'
          'a=mid:1\r\n'
          'a=inactive\r\n'
          'a=rtpmap:111 opus/48000/2\r\n';

      final normalized = normalizeSdpForTs6(
        offerWithInactiveAudio,
        preferredVideoCodec: 'VP8',
        fallbackAudioDirection: 'sendonly',
      );

      expect(normalized, contains('m=video 9 UDP/TLS/RTP/SAVPF 96 102\r\n'));
      expect(normalized, contains('a=mid:1\r\na=sendonly\r\n'));
      expect(normalized, isNot(contains('a=inactive')));
    });

    test('pruneSdpCodecsForTs6 prunes extraneous codecs and keeps target, fallback, RTX, and Opus', () {
      const sdpWithManyCodecs =
          'v=0\r\n'
          'o=- 123 2 IN IP4 127.0.0.1\r\n'
          's=-\r\n'
          't=0 0\r\n'
          'm=video 9 UDP/TLS/RTP/SAVPF 96 97 98 99 102 103 120 121\r\n'
          'c=IN IP4 0.0.0.0\r\n'
          'a=mid:0\r\n'
          'a=sendonly\r\n'
          'a=rtpmap:96 VP8/90000\r\n'
          'a=rtcp-fb:96 nack\r\n'
          'a=rtpmap:97 rtx/90000\r\n'
          'a=fmtp:97 apt=96\r\n'
          'a=rtpmap:98 VP9/90000\r\n'
          'a=rtcp-fb:98 nack\r\n'
          'a=rtpmap:99 rtx/90000\r\n'
          'a=fmtp:99 apt=98\r\n'
          'a=rtpmap:102 H264/90000\r\n'
          'a=rtcp-fb:102 nack\r\n'
          'a=rtpmap:103 rtx/90000\r\n'
          'a=fmtp:103 apt=102\r\n'
          'a=rtpmap:120 AV1/90000\r\n'
          'a=rtpmap:121 rtx/90000\r\n'
          'a=fmtp:121 apt=120\r\n'
          'm=audio 9 UDP/TLS/RTP/SAVPF 111 9 0 8 126\r\n'
          'c=IN IP4 0.0.0.0\r\n'
          'a=mid:1\r\n'
          'a=sendonly\r\n'
          'a=rtpmap:111 opus/48000/2\r\n'
          'a=rtcp-fb:111 transport-cc\r\n'
          'a=fmtp:111 minptime=10\r\n'
          'a=rtpmap:9 G722/8000\r\n'
          'a=rtpmap:0 PCMU/8000\r\n'
          'a=rtpmap:8 PCMA/8000\r\n'
          'a=rtpmap:126 telephone-event/8000\r\n';

      final pruned = pruneSdpCodecsForTs6(
        sdpWithManyCodecs,
        targetVideoCodec: 'VP8',
        fallbackVideoCodec: 'H264',
      );

      // Kept video: 96 (VP8), 97 (rtx), 102 (H264), 103 (rtx)
      expect(pruned, contains('m=video 9 UDP/TLS/RTP/SAVPF 96 97 102 103\r\n'));
      expect(pruned, contains('a=rtpmap:96 VP8/90000\r\n'));
      expect(pruned, contains('a=rtpmap:97 rtx/90000\r\n'));
      expect(pruned, contains('a=rtpmap:102 H264/90000\r\n'));
      expect(pruned, contains('a=rtpmap:103 rtx/90000\r\n'));

      // Discarded video: VP9 (98, 99), AV1 (120, 121)
      expect(pruned, isNot(contains('VP9')));
      expect(pruned, isNot(contains('AV1')));
      expect(pruned, isNot(contains('apt=98')));
      expect(pruned, isNot(contains('apt=120')));

      // Kept audio: 111 (opus)
      expect(pruned, contains('m=audio 9 UDP/TLS/RTP/SAVPF 111\r\n'));
      expect(pruned, contains('a=rtpmap:111 opus/48000/2\r\n'));

      // Discarded audio: G722 (9), PCMU (0), PCMA (8), telephone-event (126)
      expect(pruned, isNot(contains('G722')));
      expect(pruned, isNot(contains('PCMU')));
      expect(pruned, isNot(contains('PCMA')));
      expect(pruned, isNot(contains('telephone-event')));
    });

    test(
      'rewrites a real libwebrtc offer into a self-consistent TS6 offer',
      () {
        const realOffer = _realLibwebrtcOfferSdp;
        expect(realOffer.length, greaterThan(5000));

        final normalized = normalizeSdpForTs6(
          realOffer,
          preferredVideoCodec: 'VP8',
          fallbackAudioDirection: 'sendonly',
        );

        _expectSelfConsistentSdp(normalized);
        // 裁剪确实发生，且保留了已协商编码需要的 RTX。
        expect(normalized.length, lessThan(realOffer.length));
        expect(normalized, contains('a=rtpmap:96 VP8/90000'));
        expect(normalized, contains('a=fmtp:97 apt=96'));
        expect(normalized, isNot(contains('VP9')));
        expect(normalized, isNot(contains('AV1')));

        final layout = inspectSdpMediaLayout(normalized);
        expect(layout.hasVideo, isTrue);
        expect(layout.hasAudio, isTrue);
        expect(layout.videoMid, '0');
        expect(layout.audioMid, '1');

        // 没有系统音频时 libwebrtc 会写 a=inactive；推流端必须给官方客户端一个可接受的
        // a=sendonly，且改完仍自洽。
        final withoutAudioTrack = realOffer.replaceAll(
          'a=sendonly',
          'a=inactive',
        );
        final publisherOffer = normalizeSdpForTs6(
          withoutAudioTrack,
          preferredVideoCodec: 'VP8',
          fallbackAudioDirection: 'sendonly',
        );
        _expectSelfConsistentSdp(publisherOffer);
        expect(_sdpSections(publisherOffer).last, contains('a=sendonly'));
        expect(
          _sdpSections(publisherOffer).last,
          isNot(contains('a=inactive')),
        );
      },
    );

    test(
      'defaultStreamIceServers matches WebSpeak TeamSpeak official STUN pair',
      () {
        final urls = (defaultStreamIceServers.first['urls'] as List)
            .cast<String>();
        expect(urls, [
          'stun:turn.teamspeak.com:3478',
          'stun:turn2.teamspeak.com:3478',
        ]);
      },
    );

    test('StreamViewerController forwards non-empty local ICE candidates without dropping mid', () async {
      final events = StreamController<CoreEvent>.broadcast();
      final core = _FakeCoreSession(events);
      final bindings = _FakeWebRtcBindings();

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
            channelId: 10,
            screenShareSupported: true,
          ),
        ),
      );
      const stream = StreamView(
        id: 'stream-42',
        clientId: 7,
        name: 'Alice Screen',
        hasAudio: false,
      );
      events.add(const CoreEvent.streams(streams: [stream]));
      await _pumpEventQueue();

      expect(
        await container.read(sessionViewProvider.notifier).watchStream(stream),
        isTrue,
      );
      events.add(
        const CoreEvent.streamOffer(
          streamId: 'stream-42',
          sourceClientId: 7,
          sdp: _sampleOfferSdp,
        ),
      );
      await _pumpEventQueue();

      final peer = bindings.createdPeers.single;
      peer.onIceCandidate?.call(RTCIceCandidate('', '0', 0));
      peer.onIceCandidate?.call(
        RTCIceCandidate(
          'candidate:udp1 1 udp 1686052607 203.0.113.5 55000 typ srflx raddr 192.0.2.1 rport 55000',
          '0',
          0,
        ),
      );
      peer.onIceCandidate?.call(
        RTCIceCandidate(
          'candidate:udp2 1 UDP 1686052607 203.0.113.5 55000 typ srflx raddr 10.0.0.2 rport 55000',
          '1',
          1,
        ),
      );
      await _pumpEventQueue();

      expect(core.sentIceCandidates, [
        (
          streamId: 'stream-42',
          targetClid: 7,
          sdp: 'candidate:udp1 1 udp 1686052607 203.0.113.5 55000 typ srflx raddr 192.0.2.1 rport 55000',
          mid: '0',
          mLine: 0,
        ),
        (
          streamId: 'stream-42',
          targetClid: 7,
          sdp: 'candidate:udp2 1 UDP 1686052607 203.0.113.5 55000 typ srflx raddr 10.0.0.2 rport 55000',
          mid: '1',
          mLine: 1,
        ),
      ]);
    });

    test('handleOffer preserves remote Offer a=sendonly and emits a=recvonly Answer', () async {
      final events = StreamController<CoreEvent>.broadcast();
      final core = _FakeCoreSession(events);
      final bindings = _FakeWebRtcBindings();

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

      events.add(
        const CoreEvent.streamOffer(
          streamId: 'stream-audio-1',
          sourceClientId: 7,
          sdp: _sampleOfferSdp,
        ),
      );
      await _pumpEventQueue();

      final peer = bindings.createdPeers.single;
      // Remote Offer must NOT be rewritten from a=sendonly to a=recvonly.
      expect(peer.remoteDescription?.type, 'offer');
      expect(peer.remoteDescription?.sdp, _sampleOfferSdp);
      expect(
        inspectAudioDirectionInSdp(peer.remoteDescription!.sdp!),
        'sendonly',
      );

      // Outgoing Answer negotiates recvonly audio against the sendonly offer.
      expect(core.sentAnswers, hasLength(1));
      expect(
        inspectAudioDirectionInSdp(core.sentAnswers.single.sdp),
        'recvonly',
      );
    });

    test('handleOffer preserves a=inactive in Answer when remote Offer audio is inactive', () async {
      final events = StreamController<CoreEvent>.broadcast();
      final core = _FakeCoreSession(events);
      final bindings = _FakeWebRtcBindings();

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

      final inactiveOffer = _sampleOfferSdp.replaceFirst(
        'a=mid:1\r\na=sendonly\r\n',
        'a=mid:1\r\na=inactive\r\n',
      );
      events.add(
        CoreEvent.streamOffer(
          streamId: 'stream-audio-inactive',
          sourceClientId: 7,
          sdp: inactiveOffer,
        ),
      );
      await _pumpEventQueue();

      final peer = bindings.createdPeers.single;
      expect(peer.remoteDescription?.sdp, inactiveOffer);
      expect(
        inspectAudioDirectionInSdp(peer.remoteDescription!.sdp!),
        'inactive',
      );
      expect(
        inspectAudioDirectionInSdp(core.sentAnswers.single.sdp),
        'inactive',
      );
    });

    test('continuous volume slider and toggleMute restore previous non-zero volume across tracks and sessions', () async {
      final events = StreamController<CoreEvent>.broadcast();
      final core = _FakeCoreSession(events);
      final bindings = _FakeWebRtcBindings();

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

      events.add(
        const CoreEvent.streamOffer(
          streamId: 'stream-vol',
          sourceClientId: 7,
          sdp: _sampleOfferSdp,
        ),
      );
      await _pumpEventQueue();

      final peer = bindings.createdPeers.single;
      final audioTrack = _FakeMediaStreamTrack(
        trackId: 'audio-vol-1',
        trackKind: 'audio',
      );
      final videoTrack = _FakeMediaStreamTrack(
        trackId: 'video-vol-1',
        trackKind: 'video',
      );
      final remoteStream = _FakeMediaStream(
        'remote-vol-ms',
        audioTracks: [audioTrack],
        videoTracks: [videoTrack],
      );
      peer.onTrack?.call(
        RTCTrackEvent(
          receiver: _FakeRtpReceiver(),
          streams: [remoteStream],
          track: audioTrack,
          transceiver: peer.addedTransceivers[1],
        ),
      );
      await _pumpEventQueue();

      final viewerNotifier = container.read(streamViewerProvider.notifier);
      expect(container.read(streamViewerProvider).volume, 1.0);
      expect(container.read(streamViewerProvider).isMuted, isFalse);

      await viewerNotifier.setVolume(0.35);
      expect(container.read(streamViewerProvider).volume, closeTo(0.35, 1e-6));
      expect(container.read(streamViewerProvider).isMuted, isFalse);
      expect(audioTrack.enabled, isTrue);
      expect(bindings.volumeUpdates.last, (
        volume: 0.35,
        trackId: 'audio-vol-1',
      ));

      // Clamping checks.
      await viewerNotifier.setVolume(2.5);
      expect(container.read(streamViewerProvider).volume, 1.0);
      await viewerNotifier.setVolume(0.45);
      await viewerNotifier.setVolume(-0.2);
      expect(container.read(streamViewerProvider).volume, 0.0);
      expect(container.read(streamViewerProvider).isMuted, isTrue);
      expect(audioTrack.enabled, isFalse);

      // Unmuting restores previous non-zero volume (0.45), not hardcoded 1.0.
      await viewerNotifier.toggleMute();
      expect(container.read(streamViewerProvider).volume, closeTo(0.45, 1e-6));
      expect(container.read(streamViewerProvider).isMuted, isFalse);
      expect(audioTrack.enabled, isTrue);
      expect(bindings.volumeUpdates.last, (
        volume: 0.45,
        trackId: 'audio-vol-1',
      ));

      // Closing session mutes, disables, and stops remote audio track while
      // preserving the user's volume preference for the next watch session.
      await viewerNotifier.closeSession();
      expect(audioTrack.enabled, isFalse);
      expect(audioTrack.isStopped, isTrue);
      expect(bindings.volumeUpdates.last, (
        volume: 0.0,
        trackId: 'audio-vol-1',
      ));
      expect(container.read(streamViewerProvider).volume, closeTo(0.45, 1e-6));
    });

    test('audio-only track arrival before video does not falsely set hasVideo and onAddStream registers audio tracks', () async {
      final events = StreamController<CoreEvent>.broadcast();
      final core = _FakeCoreSession(events);
      final bindings = _FakeWebRtcBindings();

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

      await container.read(streamViewerProvider.notifier).setVolume(0.6);
      events.add(
        const CoreEvent.streamOffer(
          streamId: 'stream-audio-first',
          sourceClientId: 7,
          sdp: _sampleOfferSdp,
        ),
      );
      await _pumpEventQueue();

      final peer = bindings.createdPeers.single;
      final audioTrack = _FakeMediaStreamTrack(
        trackId: 'audio-first-1',
        trackKind: 'audio',
      );
      final audioOnlyStream = _FakeMediaStream(
        'remote-audio-only',
        audioTracks: [audioTrack],
      );
      peer.onTrack?.call(
        RTCTrackEvent(
          receiver: _FakeRtpReceiver(),
          streams: [audioOnlyStream],
          track: audioTrack,
          transceiver: peer.addedTransceivers[1],
        ),
      );
      await _pumpEventQueue();

      expect(container.read(streamViewerProvider).hasVideo, isFalse);
      expect(container.read(streamViewerProvider).isConnecting, isTrue);
      expect(bindings.volumeUpdates.last, (
        volume: 0.6,
        trackId: 'audio-first-1',
      ));

      // Legacy onAddStream delivers both video and an additional audio track.
      final legacyAudio = _FakeMediaStreamTrack(
        trackId: 'audio-legacy-2',
        trackKind: 'audio',
      );
      final videoTrack = _FakeMediaStreamTrack(
        trackId: 'video-arrived-1',
        trackKind: 'video',
      );
      final combinedStream = _FakeMediaStream(
        'remote-combined',
        audioTracks: [legacyAudio],
        videoTracks: [videoTrack],
      );
      peer.onAddStream?.call(combinedStream);
      await _pumpEventQueue();

      expect(container.read(streamViewerProvider).hasVideo, isTrue);
      expect(container.read(streamViewerProvider).isConnecting, isFalse);
      expect(bindings.volumeUpdates.last, (
        volume: 0.6,
        trackId: 'audio-legacy-2',
      ));

      await container.read(streamViewerProvider.notifier).setVolume(0.2);
      expect(
        bindings.volumeUpdates.where((u) => u.trackId == 'audio-legacy-2').last,
        (volume: 0.2, trackId: 'audio-legacy-2'),
      );
    });
  });

  group('ScreenAudioCapabilities & stereo Opus SDP helpers', () {
    test('parses platform capability maps and evaluates source-type support and self-exclusion', () {
      // Windows 10 19041+ (Process Loopback)
      final winModern = ScreenAudioCapabilities.fromMap(const {
        'screenAudioSupported': true,
        'screenAudioExcludesSelf': true,
        'windowAudioSupported': true,
        'windowAudioExcludesSelf': true,
        'unsupportedReason': null,
        'windowUnsupportedReason': null,
        'hasAppCaptureRestriction': false,
        'backend': 'wasapi_process_loopback',
      });
      expect(winModern.isAnyAudioSupported, isTrue);
      expect(winModern.supportsSourceType(SourceType.Screen), isTrue);
      expect(winModern.supportsSourceType(SourceType.Window), isTrue);
      expect(winModern.excludesSelfForSourceType(SourceType.Screen), isTrue);
      expect(winModern.excludesSelfForSourceType(SourceType.Window), isTrue);
      expect(winModern.backend, 'wasapi_process_loopback');

      // Windows <19041 (standard WASAPI loopback)
      final winLegacy = ScreenAudioCapabilities.fromMap(const {
        'screenAudioSupported': true,
        'screenAudioExcludesSelf': false,
        'windowAudioSupported': false,
        'windowAudioExcludesSelf': false,
        'unsupportedReason': null,
        'windowUnsupportedReason': 'os_version_too_old',
        'hasAppCaptureRestriction': false,
        'backend': 'wasapi_loopback',
      });
      expect(winLegacy.supportsSourceType(SourceType.Screen), isTrue);
      expect(winLegacy.excludesSelfForSourceType(SourceType.Screen), isFalse);
      expect(winLegacy.supportsSourceType(SourceType.Window), isFalse);
      expect(
        winLegacy.unsupportedReasonForSourceType(SourceType.Window),
        'os_version_too_old',
      );

      // macOS 13+ (ScreenCaptureKit) & macOS <13
      final macModern = ScreenAudioCapabilities.fromMap(const {
        'screenAudioSupported': true,
        'screenAudioExcludesSelf': true,
        'windowAudioSupported': true,
        'windowAudioExcludesSelf': true,
        'unsupportedReason': null,
        'windowUnsupportedReason': null,
        'hasAppCaptureRestriction': false,
        'backend': 'screencapturekit',
      });
      expect(macModern.supportsSourceType(SourceType.Window), isTrue);
      expect(macModern.excludesSelfForSourceType(SourceType.Screen), isTrue);

      final macOld = ScreenAudioCapabilities.fromMap(const {
        'screenAudioSupported': false,
        'screenAudioExcludesSelf': false,
        'windowAudioSupported': false,
        'windowAudioExcludesSelf': false,
        'unsupportedReason': 'os_version_too_old',
        'windowUnsupportedReason': 'os_version_too_old',
        'hasAppCaptureRestriction': false,
        'backend': 'none',
      });
      expect(macOld.isAnyAudioSupported, isFalse);
      expect(
        macOld.unsupportedReasonForSourceType(SourceType.Screen),
        'os_version_too_old',
      );

      // Linux PipeWire X11, PipeWire Wayland, and pure PulseAudio
      final linuxX11 = ScreenAudioCapabilities.fromMap(const {
        'screenAudioSupported': true,
        'screenAudioExcludesSelf': true,
        'windowAudioSupported': true,
        'windowAudioExcludesSelf': true,
        'backend': 'pipewire',
      });
      expect(linuxX11.supportsSourceType(SourceType.Window), isTrue);

      final linuxWayland = ScreenAudioCapabilities.fromMap(const {
        'screenAudioSupported': true,
        'screenAudioExcludesSelf': true,
        'windowAudioSupported': false,
        'windowAudioExcludesSelf': false,
        'windowUnsupportedReason': 'wayland_portal',
        'backend': 'pipewire',
      });
      expect(linuxWayland.supportsSourceType(SourceType.Screen), isTrue);
      expect(linuxWayland.supportsSourceType(SourceType.Window), isFalse);
      expect(linuxWayland.windowUnsupportedReason, 'wayland_portal');

      final linuxPulse = ScreenAudioCapabilities.fromMap(const {
        'screenAudioSupported': true,
        'screenAudioExcludesSelf': false,
        'windowAudioSupported': false,
        'windowAudioExcludesSelf': false,
        'windowUnsupportedReason': 'no_pipewire',
        'backend': 'pulseaudio',
      });
      expect(linuxPulse.supportsSourceType(SourceType.Screen), isTrue);
      expect(linuxPulse.excludesSelfForSourceType(SourceType.Screen), isFalse);
      expect(linuxPulse.supportsSourceType(SourceType.Window), isFalse);

      // Android publishing degrades to video-only (unsupported_platform).
      expect(ScreenAudioCapabilities.unsupported.isAnyAudioSupported, isFalse);
      expect(
        ScreenAudioCapabilities.unsupported.unsupportedReasonForSourceType(
          SourceType.Screen,
        ),
        'unsupported_platform',
      );
      expect(ScreenAudioCapabilities.unsupported.backend, 'none');
    });

    test('ensureWebRtcInitialized configures 48 kHz stereo bypass and Android media playback attributes idempotently', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      const webRtcChannel = MethodChannel('FlutterWebRTC.Method');
      final calls = <MethodCall>[];
      resetWebRtcInitializeForTest();
      WebRTC.initialized = false;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(webRtcChannel, (call) async {
            calls.add(call);
            return null;
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(webRtcChannel, null);
        resetWebRtcInitializeForTest();
        WebRTC.initialized = false;
      });

      await ensureWebRtcInitialized();
      await ensureWebRtcInitialized();

      expect(calls, hasLength(1));
      expect(calls.single.method, 'initialize');
      expect(calls.single.arguments, <String, dynamic>{
        'options': <String, dynamic>{
          'bypassVoiceProcessing': true,
          'audioSampleRate': 48000,
          'audioOutputSampleRate': 48000,
          'androidAudioConfiguration': <String, dynamic>{
            'androidAudioAttributesUsageType': 'media',
            'androidAudioAttributesContentType': 'music',
          },
        },
      });
    });

    test('ensureWebRtcInitialized rethrows on failure and retries cleanly on the next call', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      const webRtcChannel = MethodChannel('FlutterWebRTC.Method');
      final calls = <MethodCall>[];
      var failFirst = true;
      resetWebRtcInitializeForTest();
      WebRTC.initialized = false;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(webRtcChannel, (call) async {
            calls.add(call);
            if (failFirst) {
              failFirst = false;
              throw PlatformException(
                code: 'init_failed',
                message: 'temporary init failure',
              );
            }
            return null;
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(webRtcChannel, null);
        resetWebRtcInitializeForTest();
        WebRTC.initialized = false;
      });

      await expectLater(
        ensureWebRtcInitialized(),
        throwsA(isA<PlatformException>()),
      );
      expect(calls, hasLength(1));

      // Second call retries after cached future was cleared, third call is idempotent.
      await ensureWebRtcInitialized();
      await ensureWebRtcInitialized();
      expect(calls, hasLength(2));
      expect(calls.last.method, 'initialize');
      expect(calls.last.arguments, <String, dynamic>{
        'options': <String, dynamic>{
          'bypassVoiceProcessing': true,
          'audioSampleRate': 48000,
          'audioOutputSampleRate': 48000,
          'androidAudioConfiguration': <String, dynamic>{
            'androidAudioAttributesUsageType': 'media',
            'androidAudioAttributesContentType': 'music',
          },
        },
      });
    });

    test('enableStereoOpusInSdp appends, upgrades, or inserts stereo parameters on Opus idempotently', () {
      const withFmtp =
          'v=0\r\n'
          'm=video 9 UDP/TLS/RTP/SAVPF 96 111\r\n'
          'a=rtpmap:96 VP8/90000\r\n'
          'a=rtpmap:111 H264/90000\r\n'
          'a=fmtp:111 profile-level-id=42e01f\r\n'
          'm=audio 9 UDP/TLS/RTP/SAVPF 111\r\n'
          'a=mid:1\r\n'
          'a=sendonly\r\n'
          'a=rtpmap:111 opus/48000/2\r\n'
          'a=fmtp:111 minptime=10;useinbandfec=1\r\n'
          'a=rtpmap:112 opus/48000/2\r\n'
          'a=fmtp:112 minptime=10\r\n';
      final updated = enableStereoOpusInSdp(
        withFmtp,
        maxAverageBitrate: 128000,
      );
      expect(
        updated,
        contains(
          'a=fmtp:111 minptime=10;useinbandfec=1;stereo=1;sprop-stereo=1;maxaveragebitrate=128000\r\n',
        ),
      );
      // Must not touch m=video fmtp with same payload type or unlisted audio PT.
      expect(updated, contains('a=fmtp:111 profile-level-id=42e01f\r\n'));
      expect(updated, contains('a=fmtp:112 minptime=10\r\n'));
      // Idempotent when called again.
      expect(
        enableStereoOpusInSdp(updated, maxAverageBitrate: 128000),
        updated,
      );

      // Viewer Answer mode (includeSpropStereo: false) injects stereo=1 only.
      final viewerUpdated = enableStereoOpusInSdp(
        withFmtp,
        includeSpropStereo: false,
      );
      expect(
        viewerUpdated,
        contains('a=fmtp:111 minptime=10;useinbandfec=1;stereo=1\r\n'),
      );
      expect(viewerUpdated, isNot(contains('sprop-stereo')));
      expect(
        enableStereoOpusInSdp(viewerUpdated, includeSpropStereo: false),
        viewerUpdated,
      );

      // Existing stereo=0 / duplicate keys are upgraded cleanly in place.
      const withMonoFlags =
          'v=0\r\n'
          'm=audio 9 UDP/TLS/RTP/SAVPF 111\r\n'
          'a=rtpmap:111 opus/48000/2\r\n'
          'a=fmtp:111 minptime=10;stereo=0;sprop-stereo=0;stereo=0;useinbandfec=1\r\n';
      final upgradedOffer = enableStereoOpusInSdp(withMonoFlags);
      expect(
        upgradedOffer,
        contains(
          'a=fmtp:111 minptime=10;stereo=1;sprop-stereo=1;useinbandfec=1\r\n',
        ),
      );
      expect(enableStereoOpusInSdp(upgradedOffer), upgradedOffer);

      final upgradedAnswer = enableStereoOpusInSdp(
        'v=0\r\n'
        'm=audio 9 UDP/TLS/RTP/SAVPF 111\r\n'
        'a=rtpmap:111 opus/48000/2\r\n'
        'a=fmtp:111 minptime=10;stereo=0;useinbandfec=1\r\n',
        includeSpropStereo: false,
      );
      expect(
        upgradedAnswer,
        contains('a=fmtp:111 minptime=10;stereo=1;useinbandfec=1\r\n'),
      );
      expect(upgradedAnswer, isNot(contains('sprop-stereo')));

      // Missing or bare a=fmtp line inserts valid syntax.
      const withoutFmtp =
          'v=0\r\n'
          'm=audio 9 UDP/TLS/RTP/SAVPF 111\r\n'
          'a=mid:1\r\n'
          'a=sendonly\r\n'
          'a=rtpmap:111 opus/48000/2\r\n';
      final inserted = enableStereoOpusInSdp(withoutFmtp);
      expect(
        inserted,
        contains(
          'a=rtpmap:111 opus/48000/2\r\na=fmtp:111 stereo=1;sprop-stereo=1\r\n',
        ),
      );
      expect(enableStereoOpusInSdp(inserted), inserted);

      final insertedViewer = enableStereoOpusInSdp(
        withoutFmtp,
        includeSpropStereo: false,
      );
      expect(
        insertedViewer,
        contains('a=rtpmap:111 opus/48000/2\r\na=fmtp:111 stereo=1\r\n'),
      );
      expect(
        enableStereoOpusInSdp(insertedViewer, includeSpropStereo: false),
        insertedViewer,
      );

      const bareFmtp =
          'v=0\r\n'
          'm=audio 9 UDP/TLS/RTP/SAVPF 111\r\n'
          'a=rtpmap:111 opus/48000/2\r\n'
          'a=fmtp:111\r\n';
      expect(
        enableStereoOpusInSdp(bareFmtp, includeSpropStereo: false),
        contains('a=fmtp:111 stereo=1\r\n'),
      );
    });

    test('over-limit multi-NIC stereo Offer prunes below 9150-byte budget while preserving Opus stereo fmtp', () {
      final candidateLines = StringBuffer();
      for (var i = 0; i < 12; i++) {
        candidateLines.write(
          'a=candidate:${1000000000 + i} 1 udp 2122260223 192.168.${i + 1}.42 '
          '${50000 + i} typ host generation 0 ufrag abcd network-id ${i + 1} network-cost 10\r\n',
        );
      }
      final multiNicOffer = _realLibwebrtcOfferSdp
          .replaceFirst('m=audio ', '${candidateLines}m=audio ')
          .replaceFirst(
            'a=fmtp:111 minptime=10;useinbandfec=1\r\n',
            'a=fmtp:111 minptime=10;useinbandfec=1\r\n$candidateLines',
          );

      final stereoOffer = enableStereoOpusInSdp(
        ensureAudioDirectionInSdp(multiNicOffer, 'sendonly'),
      );
      expect(
        streamOfferFitsCommand(sdp: stereoOffer),
        isFalse,
        reason:
            'Multi-NIC unpruned Offer should exceed 9150-byte command limit',
      );

      final pruned = normalizeSdpForTs6(
        stereoOffer,
        preferredVideoCodec: 'VP8',
        fallbackAudioDirection: 'sendonly',
      );
      expect(
        streamOfferFitsCommand(sdp: pruned),
        isTrue,
        reason: 'Pruned stereo Offer must fit safely under 9150-byte limit',
      );
      expect(tsEscapedLen(text: pruned), lessThan(9000));
      _expectSelfConsistentSdp(pruned);
      expect(
        pruned,
        contains(
          'a=fmtp:111 minptime=10;useinbandfec=1;stereo=1;sprop-stereo=1\r\n',
        ),
      );
      expect(pruned, isNot(contains(';;')));
    });

    test('handleOffer injects stereo=1 only on recvonly audio Answers and falls back to raw Answer if rejected', () async {
      final events = StreamController<CoreEvent>.broadcast();
      final core = _FakeCoreSession(events);
      const answerWithFmtp =
          'v=0\r\n'
          'o=- 3 4 IN IP4 127.0.0.1\r\n'
          's=-\r\n'
          't=0 0\r\n'
          'a=group:BUNDLE 0 1\r\n'
          'm=video 9 UDP/TLS/RTP/SAVPF 102 103 96 97\r\n'
          'c=IN IP4 0.0.0.0\r\n'
          'a=mid:0\r\n'
          'a=recvonly\r\n'
          'a=rtpmap:102 H264/90000\r\n'
          'a=rtpmap:103 rtx/90000\r\n'
          'a=fmtp:103 apt=102\r\n'
          'a=rtpmap:96 VP8/90000\r\n'
          'a=rtpmap:97 rtx/90000\r\n'
          'a=fmtp:97 apt=96\r\n'
          'm=audio 9 UDP/TLS/RTP/SAVPF 111\r\n'
          'c=IN IP4 0.0.0.0\r\n'
          'a=mid:1\r\n'
          'a=recvonly\r\n'
          'a=rtpmap:111 opus/48000/2\r\n'
          'a=fmtp:111 minptime=10;useinbandfec=1\r\n';
      final bindings = _FakeWebRtcBindings(answerSdp: answerWithFmtp);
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

      final viewer = container.read(streamViewerProvider.notifier);

      // 1. Active sendonly audio Offer -> Answer gets stereo=1 (and not sprop-stereo).
      await viewer.handleOffer(
        streamId: 'stream-stereo-recvonly',
        sourceClientId: 7,
        sdp: _sampleOfferSdp,
      );
      final activePeer = bindings.createdPeers.last;
      expect(
        activePeer.localDescription?.sdp,
        contains('a=fmtp:111 minptime=10;useinbandfec=1;stereo=1\r\n'),
      );
      expect(activePeer.localDescription?.sdp, isNot(contains('sprop-stereo')));
      expect(core.sentAnswers.last.sdp, activePeer.localDescription?.sdp);

      // 2. Inactive audio Offer -> Answer stays a=inactive without stereo=1.
      final inactiveOffer = _sampleOfferSdp.replaceFirst(
        'a=mid:1\r\na=sendonly\r\n',
        'a=mid:1\r\na=inactive\r\n',
      );
      await viewer.handleOffer(
        streamId: 'stream-stereo-inactive',
        sourceClientId: 7,
        sdp: inactiveOffer,
      );
      final inactivePeer = bindings.createdPeers.last;
      expect(
        inspectAudioDirectionInSdp(inactivePeer.localDescription!.sdp!),
        'inactive',
      );
      expect(inactivePeer.localDescription?.sdp, isNot(contains('stereo=1')));
      expect(core.sentAnswers.last.sdp, isNot(contains('stereo=1')));

      // 3. Video-only Offer (no m=audio) -> no stereo=1 injected.
      const videoOnlyOffer =
          'v=0\r\n'
          'o=- 1 2 IN IP4 127.0.0.1\r\n'
          's=-\r\n'
          't=0 0\r\n'
          'a=group:BUNDLE 0\r\n'
          'm=video 9 UDP/TLS/RTP/SAVPF 96\r\n'
          'c=IN IP4 0.0.0.0\r\n'
          'a=mid:0\r\n'
          'a=sendonly\r\n'
          'a=rtpmap:96 VP8/90000\r\n';
      await viewer.handleOffer(
        streamId: 'stream-stereo-video-only',
        sourceClientId: 7,
        sdp: videoOnlyOffer,
      );
      expect(core.sentAnswers.last.sdp, isNot(contains('stereo=1')));

      // 4. If setLocalDescription rejects the rewritten stereo Answer, viewer
      // falls back to the raw Answer and sends the exact locally applied SDP.
      final fallbackCore = _FakeCoreSession(events);
      final fallbackBindings = _FakeWebRtcBindings(
        answerSdp: answerWithFmtp,
        throwOnModifiedSetLocalDescription: true,
      );
      final fallbackContainer = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(fallbackCore),
          webRtcBindingsProvider.overrideWithValue(fallbackBindings),
        ],
      );
      addTearDown(fallbackContainer.dispose);

      await fallbackContainer
          .read(streamViewerProvider.notifier)
          .handleOffer(
            streamId: 'stream-stereo-fallback',
            sourceClientId: 9,
            sdp: _sampleOfferSdp,
          );
      final fallbackPeer = fallbackBindings.createdPeers.single;
      expect(fallbackPeer.localDescription?.sdp, answerWithFmtp);
      expect(fallbackCore.sentAnswers.single.sdp, answerWithFmtp);
    });

    test('handleOffer ensures WebRTC initialization before renderer.initialize and createPeer', () async {
      final events = StreamController<CoreEvent>.broadcast();
      final fakeSession = _FakeCoreSession(events);
      final fakeBindings = _FakeWebRtcBindings();
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(fakeSession),
          webRtcBindingsProvider.overrideWithValue(fakeBindings),
        ],
      );
      addTearDown(() async {
        await events.close();
        container.dispose();
      });

      await container
          .read(streamViewerProvider.notifier)
          .handleOffer(
            streamId: 'stream-init-order',
            sourceClientId: 77,
            sdp: _sampleOfferSdp,
          );

      expect(fakeBindings.lifecycleEvents, [
        'ensureInitialized',
        'rendererInitialize',
        'createPeer',
      ]);
    });

    test('defers renderer.srcObject until video arrives when audio and video share the same MSID stream ID', () async {
      final events = StreamController<CoreEvent>.broadcast();
      final fakeSession = _FakeCoreSession(events);
      final fakeBindings = _FakeWebRtcBindings();
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(fakeSession),
          webRtcBindingsProvider.overrideWithValue(fakeBindings),
        ],
      );
      addTearDown(() async {
        await events.close();
        container.dispose();
      });

      await container.read(streamViewerProvider.notifier).setVolume(0.7);
      await container
          .read(streamViewerProvider.notifier)
          .handleOffer(
            streamId: 'stream-same-msid',
            sourceClientId: 88,
            sdp: _sampleOfferSdp,
          );

      final peer = fakeBindings.createdPeers.single;
      final renderer = fakeBindings.createdRenderers.single;
      final audioTrack = _FakeMediaStreamTrack(
        trackId: 'msid-audio-1',
        trackKind: 'audio',
      );
      final sharedStream = _FakeMediaStream(
        'shared-msid-stream',
        audioTracks: [audioTrack],
      );

      // Audio arrives first on shared-msid-stream before any video track exists.
      peer.onTrack?.call(
        RTCTrackEvent(
          receiver: _FakeRtpReceiver(),
          streams: [sharedStream],
          track: audioTrack,
          transceiver: peer.addedTransceivers[1],
        ),
      );
      await _pumpEventQueue();

      expect(renderer.srcObject, isNull);
      expect(renderer.srcObjectAssignments, isEmpty);
      expect(container.read(streamViewerProvider).hasVideo, isFalse);
      expect(container.read(streamViewerProvider).isConnecting, isTrue);
      expect(fakeBindings.volumeUpdates.last, (
        volume: 0.7,
        trackId: 'msid-audio-1',
      ));

      // Video then arrives on the exact same stream.id.
      final videoTrack = _FakeMediaStreamTrack(
        trackId: 'msid-video-1',
        trackKind: 'video',
      );
      await sharedStream.addTrack(videoTrack);
      peer.onTrack?.call(
        RTCTrackEvent(
          receiver: _FakeRtpReceiver(),
          streams: [sharedStream],
          track: videoTrack,
          transceiver: peer.addedTransceivers[0],
        ),
      );
      await _pumpEventQueue();

      expect(renderer.srcObject, same(sharedStream));
      expect(renderer.srcObjectAssignments, [
        (streamId: 'shared-msid-stream', videoTracks: 1),
      ]);
      expect(container.read(streamViewerProvider).hasVideo, isTrue);
      expect(container.read(streamViewerProvider).isConnecting, isFalse);
    });

    test('defers renderer.srcObject until video arrives on the MSID-less fallback stream', () async {
      final events = StreamController<CoreEvent>.broadcast();
      final fakeSession = _FakeCoreSession(events);
      final fakeBindings = _FakeWebRtcBindings();
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(fakeSession),
          webRtcBindingsProvider.overrideWithValue(fakeBindings),
        ],
      );
      addTearDown(() async {
        await events.close();
        container.dispose();
      });

      await container.read(streamViewerProvider.notifier).setVolume(0.4);
      await container
          .read(streamViewerProvider.notifier)
          .handleOffer(
            streamId: 'stream-fallback-order',
            sourceClientId: 89,
            sdp: _sampleOfferSdp,
          );

      final peer = fakeBindings.createdPeers.single;
      final renderer = fakeBindings.createdRenderers.single;
      final audioTrack = _FakeMediaStreamTrack(
        trackId: 'fallback-audio-1',
        trackKind: 'audio',
      );

      // Audio arrives first with no MSID stream container.
      peer.onTrack?.call(
        RTCTrackEvent(
          receiver: _FakeRtpReceiver(),
          streams: const [],
          track: audioTrack,
          transceiver: peer.addedTransceivers[1],
        ),
      );
      await _pumpEventQueue();

      expect(renderer.srcObject, isNull);
      expect(renderer.srcObjectAssignments, isEmpty);
      expect(container.read(streamViewerProvider).hasVideo, isFalse);
      expect(container.read(streamViewerProvider).isConnecting, isTrue);
      expect(fakeBindings.volumeUpdates.last, (
        volume: 0.4,
        trackId: 'fallback-audio-1',
      ));

      // Video then arrives on the same MSID-less fallback stream.
      final videoTrack = _FakeMediaStreamTrack(
        trackId: 'fallback-video-1',
        trackKind: 'video',
      );
      peer.onTrack?.call(
        RTCTrackEvent(
          receiver: _FakeRtpReceiver(),
          streams: const [],
          track: videoTrack,
          transceiver: peer.addedTransceivers[0],
        ),
      );
      await _pumpEventQueue();

      expect(renderer.srcObject, isNotNull);
      expect(renderer.srcObjectAssignments, [
        (streamId: 'flspeak-remote-stream-fallback-order', videoTracks: 1),
      ]);
      expect(container.read(streamViewerProvider).hasVideo, isTrue);
      expect(container.read(streamViewerProvider).isConnecting, isFalse);
    });

    test('suspends video rendering in deepSleep while keeping peer and audio active, then reattaches on wakeup', () async {
      final events = StreamController<CoreEvent>.broadcast();
      final fakeSession = _FakeCoreSession(events);
      final fakeBindings = _FakeWebRtcBindings();
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(fakeSession),
          webRtcBindingsProvider.overrideWithValue(fakeBindings),
          deepSleepDelayProvider.overrideWithValue(Duration.zero),
        ],
      );
      addTearDown(() async {
        await events.close();
        container.dispose();
      });

      await container.read(streamViewerProvider.notifier).setVolume(0.8);
      await container
          .read(streamViewerProvider.notifier)
          .handleOffer(
            streamId: 'stream-bg-audio',
            sourceClientId: 42,
            sdp: _sampleOfferSdp,
          );

      final peer = fakeBindings.createdPeers.single;
      final renderer = fakeBindings.createdRenderers.single;
      final audioTrack = _FakeMediaStreamTrack(
        trackId: 'bg-audio-track',
        trackKind: 'audio',
      );
      final videoTrack = _FakeMediaStreamTrack(
        trackId: 'bg-video-track',
        trackKind: 'video',
      );
      final remoteStream = _FakeMediaStream(
        'remote-bg-stream',
        audioTracks: [audioTrack],
        videoTracks: [videoTrack],
      );
      peer.onAddStream?.call(remoteStream);
      await _pumpEventQueue();

      expect(renderer.srcObject, same(remoteStream));
      expect(audioTrack.enabled, isTrue);
      expect(audioTrack.isStopped, isFalse);

      // Enter deep sleep: video renderer detaches, peer & audio stay alive.
      container
          .read(appPowerModeProvider.notifier)
          .updateWindowState(minimized: true);
      await _pumpEventQueue();
      expect(container.read(appPowerModeProvider), AppPowerMode.deepSleep);
      expect(renderer.srcObject, isNull);
      expect(peer.closed, isFalse);
      expect(renderer.isDisposed, isFalse);
      expect(audioTrack.enabled, isTrue);
      expect(audioTrack.isStopped, isFalse);
      expect(container.read(streamViewerProvider).isActive, isTrue);
      expect(container.read(streamViewerProvider).hasVideo, isTrue);

      // Wake up to foreground: video renderer reattaches to the same remote stream.
      container
          .read(appPowerModeProvider.notifier)
          .updateWindowState(minimized: false);
      await _pumpEventQueue();
      expect(container.read(appPowerModeProvider), AppPowerMode.foreground);
      expect(renderer.srcObject, same(remoteStream));
      expect(audioTrack.enabled, isTrue);

      // Stream ending during deep sleep still tears down cleanly.
      container
          .read(appPowerModeProvider.notifier)
          .updateWindowState(minimized: true);
      await _pumpEventQueue();
      expect(renderer.srcObject, isNull);
      await container
          .read(streamViewerProvider.notifier)
          .handleStreamEnded(
            streamId: 'stream-bg-audio',
            reason: StreamEndReason.sourceStopped,
          );
      expect(peer.closed, isTrue);
      expect(renderer.isDisposed, isTrue);
      expect(audioTrack.isStopped, isTrue);
      expect(container.read(streamViewerProvider).isActive, isFalse);
    });

    test('defers renderer attachment when offer and media arrive while already in deepSleep', () async {
      final events = StreamController<CoreEvent>.broadcast();
      final fakeSession = _FakeCoreSession(events);
      final fakeBindings = _FakeWebRtcBindings();
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(fakeSession),
          webRtcBindingsProvider.overrideWithValue(fakeBindings),
          deepSleepDelayProvider.overrideWithValue(Duration.zero),
        ],
      );
      addTearDown(() async {
        await events.close();
        container.dispose();
      });

      container
          .read(appPowerModeProvider.notifier)
          .updateWindowState(minimized: true);
      expect(container.read(appPowerModeProvider), AppPowerMode.deepSleep);

      await container.read(streamViewerProvider.notifier).setVolume(0.6);
      await container
          .read(streamViewerProvider.notifier)
          .handleOffer(
            streamId: 'stream-started-in-sleep',
            sourceClientId: 77,
            sdp: _sampleOfferSdp,
          );

      final peer = fakeBindings.createdPeers.single;
      final renderer = fakeBindings.createdRenderers.single;
      final audioTrack = _FakeMediaStreamTrack(
        trackId: 'sleep-audio-1',
        trackKind: 'audio',
      );
      final videoTrack = _FakeMediaStreamTrack(
        trackId: 'sleep-video-1',
        trackKind: 'video',
      );
      final remoteStream = _FakeMediaStream(
        'remote-sleep-stream',
        audioTracks: [audioTrack],
        videoTracks: [videoTrack],
      );
      peer.onAddStream?.call(remoteStream);
      await _pumpEventQueue();

      expect(fakeSession.sentAnswers, hasLength(1));
      expect(renderer.srcObject, isNull);
      expect(renderer.srcObjectAssignments, isEmpty);
      expect(audioTrack.enabled, isTrue);
      expect(fakeBindings.volumeUpdates.last, (
        volume: 0.6,
        trackId: 'sleep-audio-1',
      ));
      expect(container.read(streamViewerProvider).hasVideo, isTrue);
      expect(container.read(streamViewerProvider).isConnecting, isFalse);

      container
          .read(appPowerModeProvider.notifier)
          .updateWindowState(minimized: false);
      await _pumpEventQueue();
      expect(renderer.srcObject, same(remoteStream));
      expect(renderer.srcObjectAssignments, [
        (streamId: 'remote-sleep-stream', videoTracks: 1),
      ]);
    });

    test('concurrent re-offer and closeSession during renderer.initialize and createPeer dispose superseded resources without overwriting active session', () async {
      final events = StreamController<CoreEvent>.broadcast();
      final fakeSession = _FakeCoreSession(events);
      final firstInitGate = Completer<void>();
      final secondPeerGate = Completer<void>();
      final fakeBindings = _FakeWebRtcBindings()
        ..rendererInitializeGates.add(firstInitGate)
        ..createPeerGates.add(secondPeerGate);

      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(fakeSession),
          webRtcBindingsProvider.overrideWithValue(fakeBindings),
        ],
      );
      addTearDown(() async {
        if (!firstInitGate.isCompleted) firstInitGate.complete();
        if (!secondPeerGate.isCompleted) secondPeerGate.complete();
        await events.close();
        container.dispose();
      });

      final viewer = container.read(streamViewerProvider.notifier);

      // Offer 1 pauses inside renderer.initialize().
      final offer1 = viewer.handleOffer(
        streamId: 'stream-1',
        sourceClientId: 10,
        sdp: _sampleOfferSdp,
      );
      await _pumpEventQueue();
      expect(fakeBindings.createdRenderers, hasLength(1));

      // Offer 2 supersedes Offer 1 and pauses inside createPeer().
      final offer2 = viewer.handleOffer(
        streamId: 'stream-2',
        sourceClientId: 20,
        sdp: _sampleOfferSdp,
      );
      await _pumpEventQueue();
      expect(fakeBindings.createdRenderers, hasLength(2));

      // Complete Offer 1's renderer.initialize(): superseded renderer must be disposed immediately.
      firstInitGate.complete();
      await offer1;
      expect(fakeBindings.createdRenderers[0].isDisposed, isTrue);

      // Close session while Offer 2 is awaiting createPeer(), then complete createPeer().
      await viewer.closeSession();
      secondPeerGate.complete();
      await offer2;

      expect(fakeBindings.createdRenderers[1].isDisposed, isTrue);
      expect(fakeBindings.createdPeers, hasLength(1));
      expect(fakeBindings.createdPeers.single.disposed, isTrue);
      expect(fakeBindings.createdPeers.single.closed, isTrue);
      expect(container.read(streamViewerProvider).isActive, isFalse);
      expect(fakeSession.sentAnswers, isEmpty);
    });

    test('rapid volume slider drags serialize setTrackVolume and coalesce to the latest value without out-of-order write-back', () async {
      final events = StreamController<CoreEvent>.broadcast();
      final fakeSession = _FakeCoreSession(events);
      final firstVolumeGate = Completer<void>();
      var inFlightCount = 0;
      var maxConcurrent = 0;
      var gatedFirst = false;

      final fakeBindings = _FakeWebRtcBindings();
      fakeBindings.onSetTrackVolume = (volume, track) async {
        inFlightCount++;
        if (inFlightCount > maxConcurrent) {
          maxConcurrent = inFlightCount;
        }
        try {
          if (!gatedFirst && volume == 0.8) {
            gatedFirst = true;
            await firstVolumeGate.future;
          }
        } finally {
          inFlightCount--;
        }
      };

      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(fakeSession),
          webRtcBindingsProvider.overrideWithValue(fakeBindings),
        ],
      );
      addTearDown(() async {
        if (!firstVolumeGate.isCompleted) firstVolumeGate.complete();
        await events.close();
        container.dispose();
      });

      final viewer = container.read(streamViewerProvider.notifier);
      await viewer.handleOffer(
        streamId: 'stream-vol',
        sourceClientId: 30,
        sdp: _sampleOfferSdp,
      );
      final audioTrack = _FakeMediaStreamTrack(
        trackId: 'vol-audio-1',
        trackKind: 'audio',
      );
      fakeBindings.createdPeers.single.onAddStream?.call(
        _FakeMediaStream('remote-vol', audioTracks: [audioTrack]),
      );
      await _pumpEventQueue();
      fakeBindings.volumeUpdates.clear();

      final drag1 = viewer.setVolume(0.8);
      final drag2 = viewer.setVolume(0.5);
      final drag3 = viewer.setVolume(0.2);
      await _pumpEventQueue();

      // While 0.8 is in flight, no concurrent call ran for 0.5 or 0.2.
      expect(maxConcurrent, 1);
      expect(fakeBindings.volumeUpdates.map((u) => u.volume), [0.8]);

      firstVolumeGate.complete();
      await Future.wait([drag1, drag2, drag3]);

      // Coalesced directly to latest 0.2, never applying stale 0.5 or re-applying 0.8.
      expect(maxConcurrent, 1);
      expect(fakeBindings.volumeUpdates.map((u) => u.volume), [0.8, 0.2]);
      expect(container.read(streamViewerProvider).volume, 0.2);
      expect(audioTrack.enabled, isTrue);
    });

    test('parseInboundVideoStats computes resolution, fps, bitrate, loss, and codec', () {
      final codecReport = StatsReport('codec-1', 'codec', 1000000.0, {
        'mimeType': 'video/VP8',
      });
      final sample1 = StatsReport('inbound-1', 'inbound-rtp', 1000000.0, {
        'kind': 'video',
        'frameWidth': 1920,
        'frameHeight': 1080,
        'framesPerSecond': 60,
        'codecId': 'codec-1',
        'bytesReceived': 100000,
        'packetsReceived': 100,
        'packetsLost': 1,
      });

      final first = parseInboundVideoStats([codecReport, sample1]);
      expect(first.stats.width, 1920);
      expect(first.stats.height, 1080);
      expect(first.stats.fps, 60.0);
      expect(first.stats.codec, 'VP8');
      expect(first.stats.bitrateKbps, isNull);
      expect(first.stats.packetLossPercent, closeTo(0.99, 0.05));

      final sample2 = StatsReport('inbound-1', 'inbound-rtp', 2000000.0, {
        'kind': 'video',
        'frameWidth': 1920,
        'frameHeight': 1080,
        'framesPerSecond': 59.5,
        'codecId': 'codec-1',
        'bytesReceived': 400000, // +300,000 bytes in 1s = 2400 kbps
        'packetsReceived': 298, // +198 received
        'packetsLost': 3, // +2 lost -> 1.0% delta loss
      });
      final second = parseInboundVideoStats([
        codecReport,
        sample2,
      ], previous: first.sample);
      expect(second.stats.bitrateKbps, closeTo(2400.0, 0.1));
      expect(second.stats.packetLossPercent, closeTo(1.0, 0.05));
      expect(second.stats.codec, 'VP8');
    });

    test('quality stats polling runs only while overlay is visible, active, and awake', () async {
      final events = StreamController<CoreEvent>.broadcast();
      final fakeSession = _FakeCoreSession(events);
      final fakeBindings = _FakeWebRtcBindings();
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(fakeSession),
          webRtcBindingsProvider.overrideWithValue(fakeBindings),
        ],
      );
      addTearDown(() async {
        await events.close();
        container.dispose();
      });

      final viewer = container.read(streamViewerProvider.notifier);
      await viewer.handleOffer(
        streamId: 'stream-stats',
        sourceClientId: 40,
        sdp: _sampleOfferSdp,
      );
      final peer = fakeBindings.createdPeers.single;
      peer.statsReports = [
        StatsReport('c1', 'codec', 1000.0, {'mimeType': 'video/H264'}),
        StatsReport('v1', 'inbound-rtp', 1000.0, {
          'kind': 'video',
          'frameWidth': 1280,
          'frameHeight': 720,
          'framesPerSecond': 30,
          'codecId': 'c1',
          'bytesReceived': 50000,
          'packetsReceived': 50,
          'packetsLost': 0,
        }),
      ];

      // Hidden by default: never polls.
      expect(viewer.isQualityStatsPollingActive, isFalse);
      expect(peer.getStatsCalls, 0);

      // Toggle on -> polls immediately and arms periodic timer.
      viewer.toggleQualityOverlay();
      await _pumpEventQueue();
      expect(container.read(streamViewerProvider).showQualityOverlay, isTrue);
      expect(viewer.isQualityStatsPollingActive, isTrue);
      expect(peer.getStatsCalls, 1);
      final stats = container.read(streamQualityStatsProvider);
      expect(stats?.width, 1280);
      expect(stats?.height, 720);
      expect(stats?.codec, 'H264');

      // Deep sleep pauses polling without clearing user preference.
      viewer.setBackgroundVideoSuspended(true);
      expect(viewer.isQualityStatsPollingActive, isFalse);

      // Resuming from deep sleep resumes polling.
      viewer.setBackgroundVideoSuspended(false);
      await _pumpEventQueue();
      expect(viewer.isQualityStatsPollingActive, isTrue);

      // Toggle off stops timer and clears cached stats.
      viewer.toggleQualityOverlay();
      expect(viewer.isQualityStatsPollingActive, isFalse);
      expect(container.read(streamQualityStatsProvider), isNull);

      // Re-enable then close session -> resets showQualityOverlay to false.
      viewer.setQualityOverlayVisible(true);
      await _pumpEventQueue();
      await viewer.closeSession();
      expect(container.read(streamViewerProvider).showQualityOverlay, isFalse);
      expect(viewer.isQualityStatsPollingActive, isFalse);
      expect(container.read(streamQualityStatsProvider), isNull);
    });
  });

  group('Android keep-screen-on & immersive system UI', () {
    void usePlatform(TargetPlatform platform) {
      debugDefaultTargetPlatformOverride = platform;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
    }

    test('tracks mounted video surfaces, deduplicates calls, and releases immediately when last detaches', () async {
      usePlatform(TargetPlatform.android);
      final events = StreamController<CoreEvent>.broadcast();
      final core = _FakeCoreSession(events);
      final bindings = _FakeWebRtcBindings();
      final lifecycle = FakeAndroidAppLifecycle();
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          webRtcBindingsProvider.overrideWithValue(bindings),
          androidAppLifecycleProvider.overrideWithValue(lifecycle),
        ],
      );
      addTearDown(() async {
        await events.close();
        container.dispose();
      });

      final viewer = container.read(streamViewerProvider.notifier);
      await viewer.handleOffer(
        streamId: 'stream-keep-on',
        sourceClientId: 7,
        sdp: _sampleOfferSdp,
      );
      expect(lifecycle.keepScreenOnCalls, isEmpty);

      // Mounting first and second surface enables once (deduplicated).
      viewer.attachVideoSurface();
      viewer.attachVideoSurface();
      expect(lifecycle.keepScreenOnCalls, [true]);

      // Detaching one while another remains mounted keeps flag enabled.
      viewer.detachVideoSurface();
      expect(lifecycle.keepScreenOnCalls, [true]);

      // Detaching the last surface releases immediately without timer/microtask hacks.
      viewer.detachVideoSurface();
      expect(lifecycle.keepScreenOnCalls, [true, false]);
    });

    test(
      'non-Android keep-screen-on does not invoke lifecycle channel',
      () async {
        usePlatform(TargetPlatform.macOS);
        final events = StreamController<CoreEvent>.broadcast();
        final core = _FakeCoreSession(events);
        final bindings = _FakeWebRtcBindings();
        final lifecycle = FakeAndroidAppLifecycle();
        final container = ProviderContainer(
          overrides: [
            coreSessionProvider.overrideWithValue(core),
            webRtcBindingsProvider.overrideWithValue(bindings),
            androidAppLifecycleProvider.overrideWithValue(lifecycle),
          ],
        );
        addTearDown(() async {
          await events.close();
          container.dispose();
        });

        final viewer = container.read(streamViewerProvider.notifier);
        await viewer.handleOffer(
          streamId: 'stream-macos-keep-on',
          sourceClientId: 7,
          sdp: _sampleOfferSdp,
        );
        viewer.attachVideoSurface();
        viewer.detachVideoSurface();
        expect(lifecycle.keepScreenOnCalls, isEmpty);
      },
    );

    test('disables keep-screen-on on background/sleep AppPowerMode and restores on foreground', () async {
      usePlatform(TargetPlatform.android);
      final events = StreamController<CoreEvent>.broadcast();
      final core = _FakeCoreSession(events);
      final bindings = _FakeWebRtcBindings();
      final lifecycle = FakeAndroidAppLifecycle();
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          webRtcBindingsProvider.overrideWithValue(bindings),
          androidAppLifecycleProvider.overrideWithValue(lifecycle),
          deepSleepDelayProvider.overrideWithValue(const Duration(seconds: 30)),
        ],
      );
      addTearDown(() async {
        await events.close();
        container.dispose();
      });

      final viewer = container.read(streamViewerProvider.notifier);
      await viewer.handleOffer(
        streamId: 'stream-power-mode',
        sourceClientId: 7,
        sdp: _sampleOfferSdp,
      );
      viewer.attachVideoSurface();
      expect(lifecycle.keepScreenOnCalls, [true]);

      // Shallow sleep immediately releases keep-screen-on.
      container
          .read(appPowerModeProvider.notifier)
          .updateWindowState(minimized: true);
      expect(container.read(appPowerModeProvider), AppPowerMode.shallowSleep);
      expect(lifecycle.keepScreenOnCalls, [true, false]);

      // Returning to foreground restores keep-screen-on while surface is mounted.
      container
          .read(appPowerModeProvider.notifier)
          .updateWindowState(minimized: false);
      expect(container.read(appPowerModeProvider), AppPowerMode.foreground);
      expect(lifecycle.keepScreenOnCalls, [true, false, true]);
    });

    test('clears keep-screen-on on closeSession, StreamEnded, server disconnect, and provider dispose', () async {
      usePlatform(TargetPlatform.android);
      final events = StreamController<CoreEvent>.broadcast();
      final core = _FakeCoreSession(events);
      final bindings = _FakeWebRtcBindings();
      final lifecycle = FakeAndroidAppLifecycle();
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          webRtcBindingsProvider.overrideWithValue(bindings),
          androidAppLifecycleProvider.overrideWithValue(lifecycle),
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
            channelId: 10,
            screenShareSupported: true,
          ),
        ),
      );
      const stream = StreamView(
        id: 'stream-cleanup',
        clientId: 7,
        name: 'Alice Screen',
        hasAudio: false,
      );
      events.add(const CoreEvent.streams(streams: [stream]));
      await _pumpEventQueue();

      final viewer = container.read(streamViewerProvider.notifier);
      viewer.attachVideoSurface();

      // 1. closeSession clears immediately.
      await viewer.handleOffer(
        streamId: 'stream-cleanup',
        sourceClientId: 7,
        sdp: _sampleOfferSdp,
      );
      expect(lifecycle.keepScreenOnCalls, [true]);
      await viewer.closeSession();
      expect(lifecycle.keepScreenOnCalls, [true, false]);

      // 2. StreamEnded (sourceStopped) clears immediately.
      lifecycle.keepScreenOnCalls.clear();
      await container.read(sessionViewProvider.notifier).watchStream(stream);
      events.add(
        const CoreEvent.streamOffer(
          streamId: 'stream-cleanup',
          sourceClientId: 7,
          sdp: _sampleOfferSdp,
        ),
      );
      await _pumpEventQueue();
      expect(lifecycle.keepScreenOnCalls, [true]);
      events.add(
        const CoreEvent.streamEnded(
          streamId: 'stream-cleanup',
          reason: StreamEndReason.sourceStopped,
        ),
      );
      await _pumpEventQueue();
      expect(lifecycle.keepScreenOnCalls, [true, false]);

      // 3. Server disconnect clears immediately.
      lifecycle.keepScreenOnCalls.clear();
      await container.read(sessionViewProvider.notifier).watchStream(stream);
      events.add(
        const CoreEvent.streamOffer(
          streamId: 'stream-cleanup',
          sourceClientId: 7,
          sdp: _sampleOfferSdp,
        ),
      );
      await _pumpEventQueue();
      expect(lifecycle.keepScreenOnCalls, [true]);
      events.add(const CoreEvent.state(state: CoreSessionState.disconnected()));
      await _pumpEventQueue();
      expect(lifecycle.keepScreenOnCalls, [true, false]);

      // 4. Provider dispose fallback clears keep-screen-on if still enabled.
      final disposeLifecycle = FakeAndroidAppLifecycle();
      final disposeContainer = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          webRtcBindingsProvider.overrideWithValue(bindings),
          androidAppLifecycleProvider.overrideWithValue(disposeLifecycle),
        ],
      );
      final disposeViewer = disposeContainer.read(
        streamViewerProvider.notifier,
      );
      await disposeViewer.handleOffer(
        streamId: 'stream-dispose',
        sourceClientId: 7,
        sdp: _sampleOfferSdp,
      );
      disposeViewer.attachVideoSurface();
      expect(disposeLifecycle.keepScreenOnCalls, [true]);
      disposeContainer.dispose();
      expect(disposeLifecycle.keepScreenOnCalls, [true, false]);
    });

    test('Android fullscreen toggles immersiveSticky and restores edgeToEdge on exit, closeSession, and dispose', () async {
      usePlatform(TargetPlatform.android);

      final events = StreamController<CoreEvent>.broadcast();
      final core = _FakeCoreSession(events);
      final bindings = _FakeWebRtcBindings();
      final lifecycle = FakeAndroidAppLifecycle();
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          webRtcBindingsProvider.overrideWithValue(bindings),
          androidAppLifecycleProvider.overrideWithValue(lifecycle),
        ],
      );
      addTearDown(() async {
        await events.close();
        container.dispose();
      });

      final viewer = container.read(streamViewerProvider.notifier);
      await viewer.handleOffer(
        streamId: 'stream-android-fs',
        sourceClientId: 7,
        sdp: _sampleOfferSdp,
      );

      // Enter fullscreen -> immersiveSticky (deduped on repeat call).
      await viewer.setFullScreen(true);
      await viewer.setFullScreen(true);
      expect(lifecycle.immersiveSystemUiCalls, [true]);

      // Exit fullscreen -> edgeToEdge.
      await viewer.setFullScreen(false);
      expect(lifecycle.immersiveSystemUiCalls, [true, false]);

      // Re-enter fullscreen then closeSession -> restores edgeToEdge.
      await viewer.setFullScreen(true);
      await viewer.closeSession();
      expect(lifecycle.immersiveSystemUiCalls, [true, false, true, false]);

      // Provider dispose while in fullscreen restores edgeToEdge.
      final disposeLifecycle = FakeAndroidAppLifecycle();
      final disposeContainer = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          webRtcBindingsProvider.overrideWithValue(bindings),
          androidAppLifecycleProvider.overrideWithValue(disposeLifecycle),
        ],
      );
      final disposeViewer = disposeContainer.read(
        streamViewerProvider.notifier,
      );
      await disposeViewer.handleOffer(
        streamId: 'stream-android-dispose',
        sourceClientId: 7,
        sdp: _sampleOfferSdp,
      );
      await disposeViewer.setFullScreen(true);
      expect(disposeLifecycle.immersiveSystemUiCalls, [true]);
      disposeContainer.dispose();
      await _pumpEventQueue();
      expect(disposeLifecycle.immersiveSystemUiCalls, [true, false]);
    });

    test('retries Android immersive mode after PlatformException instead of sticking on optimistic state', () async {
      usePlatform(TargetPlatform.android);
      var shouldFail = true;
      final lifecycle = FakeAndroidAppLifecycle(
        onSetImmersiveSystemUi: (enabled) async {
          if (shouldFail) {
            shouldFail = false;
            throw PlatformException(code: 'unavailable', message: 'boom');
          }
        },
      );

      final events = StreamController<CoreEvent>.broadcast();
      final core = _FakeCoreSession(events);
      final bindings = _FakeWebRtcBindings();
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          webRtcBindingsProvider.overrideWithValue(bindings),
          androidAppLifecycleProvider.overrideWithValue(lifecycle),
        ],
      );
      addTearDown(() async {
        await events.close();
        container.dispose();
      });

      final viewer = container.read(streamViewerProvider.notifier);
      await viewer.handleOffer(
        streamId: 'stream-android-retry',
        sourceClientId: 7,
        sdp: _sampleOfferSdp,
      );

      await viewer.setFullScreen(true);
      await viewer.setFullScreen(false);
      await viewer.setFullScreen(true);
      expect(lifecycle.immersiveSystemUiCalls, [true, true]);
    });

    test('non-Android fullscreen does not call setImmersiveSystemUi', () async {
      usePlatform(TargetPlatform.macOS);

      final events = StreamController<CoreEvent>.broadcast();
      final core = _FakeCoreSession(events);
      final bindings = _FakeWebRtcBindings();
      final lifecycle = FakeAndroidAppLifecycle();
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          webRtcBindingsProvider.overrideWithValue(bindings),
          androidAppLifecycleProvider.overrideWithValue(lifecycle),
        ],
      );
      addTearDown(() async {
        await events.close();
        container.dispose();
      });

      final viewer = container.read(streamViewerProvider.notifier);
      await viewer.handleOffer(
        streamId: 'stream-macos-fs',
        sourceClientId: 7,
        sdp: _sampleOfferSdp,
      );
      await viewer.setFullScreen(true);
      await viewer.setFullScreen(false);
      expect(lifecycle.immersiveSystemUiCalls, isEmpty);
    });
  });

  group('StreamFullScreenMode & WindowChrome coordination', () {
    List<bool> mockWindowChannel() {
      TestWidgetsFlutterBinding.ensureInitialized();
      WindowChrome.resetStateForTest();
      final setFullScreenCalls = <bool>[];
      const channel = MethodChannel('flspeak/window');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'setFullScreen') {
              setFullScreenCalls.add(call.arguments == true);
            }
            return null;
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
        WindowChrome.resetStateForTest();
      });
      return setFullScreenCalls;
    }

    test('window mode never calls WindowChrome.setFullScreen and ignores external false updates', () async {
      final setFullScreenCalls = mockWindowChannel();
      final events = StreamController<CoreEvent>.broadcast();
      final core = _FakeCoreSession(events);
      final bindings = _FakeWebRtcBindings();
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

      final viewer = container.read(streamViewerProvider.notifier);
      await viewer.handleOffer(
        streamId: 'stream-win-fs',
        sourceClientId: 7,
        sdp: _sampleOfferSdp,
      );

      await viewer.setFullScreenMode(StreamFullScreenMode.window);
      expect(
        container.read(streamViewerProvider).fullScreenMode,
        StreamFullScreenMode.window,
      );
      expect(container.read(streamViewerProvider).isFullScreen, isTrue);
      expect(container.read(streamViewerProvider).isWindowFullScreen, isTrue);
      expect(container.read(streamViewerProvider).isSystemFullScreen, isFalse);
      expect(setFullScreenCalls, isEmpty);

      // External OS fullscreen=false notifications must not kick out window mode.
      WindowChrome.fullScreen.value = true;
      WindowChrome.fullScreen.value = false;
      expect(
        container.read(streamViewerProvider).fullScreenMode,
        StreamFullScreenMode.window,
      );

      // Exiting window mode or closing session leaves OS window untouched.
      await viewer.setFullScreenMode(StreamFullScreenMode.none);
      expect(
        container.read(streamViewerProvider).fullScreenMode,
        StreamFullScreenMode.none,
      );
      expect(setFullScreenCalls, isEmpty);

      await viewer.toggleWindowFullScreen();
      expect(container.read(streamViewerProvider).isWindowFullScreen, isTrue);
      await viewer.closeSession();
      expect(
        container.read(streamViewerProvider).fullScreenMode,
        StreamFullScreenMode.none,
      );
      expect(setFullScreenCalls, isEmpty);
    });

    test('transitions between window and screen update OS fullscreen only when owned', () async {
      final setFullScreenCalls = mockWindowChannel();
      final events = StreamController<CoreEvent>.broadcast();
      final core = _FakeCoreSession(events);
      final bindings = _FakeWebRtcBindings();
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

      final viewer = container.read(streamViewerProvider.notifier);
      await viewer.handleOffer(
        streamId: 'stream-mode-switch',
        sourceClientId: 7,
        sdp: _sampleOfferSdp,
      );

      // window -> screen enters OS fullscreen.
      await viewer.setFullScreenMode(StreamFullScreenMode.window);
      await viewer.setFullScreenMode(StreamFullScreenMode.screen);
      expect(container.read(streamViewerProvider).isSystemFullScreen, isTrue);
      expect(WindowChrome.fullScreen.value, isTrue);
      expect(setFullScreenCalls, [true]);

      // screen -> window exits OS fullscreen we entered and stays in window mode.
      await viewer.setFullScreenMode(StreamFullScreenMode.window);
      expect(container.read(streamViewerProvider).isWindowFullScreen, isTrue);
      expect(WindowChrome.fullScreen.value, isFalse);
      expect(setFullScreenCalls, [true, false]);

      // Pre-existing OS fullscreen is preserved across screen -> window, screen -> none, and closeSession.
      setFullScreenCalls.clear();
      WindowChrome.fullScreen.value = true;
      await viewer.setFullScreenMode(StreamFullScreenMode.screen);
      expect(setFullScreenCalls, isEmpty);
      await viewer.setFullScreenMode(StreamFullScreenMode.window);
      expect(container.read(streamViewerProvider).isWindowFullScreen, isTrue);
      expect(WindowChrome.fullScreen.value, isTrue);
      expect(setFullScreenCalls, isEmpty);

      await viewer.setFullScreenMode(StreamFullScreenMode.screen);
      await viewer.setFullScreenMode(StreamFullScreenMode.none);
      expect(WindowChrome.fullScreen.value, isTrue);
      expect(setFullScreenCalls, isEmpty);

      await viewer.setFullScreenMode(StreamFullScreenMode.screen);
      await viewer.closeSession();
      expect(WindowChrome.fullScreen.value, isTrue);
      expect(setFullScreenCalls, isEmpty);
    });

    test('external OS fullscreen exit leaves screen mode, and prepareWatch preserves window mode', () async {
      final setFullScreenCalls = mockWindowChannel();
      final events = StreamController<CoreEvent>.broadcast();
      final core = _FakeCoreSession(events);
      final bindings = _FakeWebRtcBindings();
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

      final viewer = container.read(streamViewerProvider.notifier);
      await viewer.handleOffer(
        streamId: 'stream-ext-exit',
        sourceClientId: 7,
        sdp: _sampleOfferSdp,
      );

      await viewer.setFullScreenMode(StreamFullScreenMode.screen);
      expect(WindowChrome.fullScreen.value, isTrue);
      expect(setFullScreenCalls, [true]);

      WindowChrome.fullScreen.value = false;
      expect(
        container.read(streamViewerProvider).fullScreenMode,
        StreamFullScreenMode.none,
      );

      await viewer.setFullScreenMode(StreamFullScreenMode.window);
      await viewer.prepareWatch(streamId: 'stream-next', sourceClientId: 8);
      expect(
        container.read(streamViewerProvider).fullScreenMode,
        StreamFullScreenMode.window,
      );

      // handleOffer must keep window fullscreen instead of promoting to screen mode.
      await viewer.handleOffer(
        streamId: 'stream-next',
        sourceClientId: 8,
        sdp: _sampleOfferSdp,
      );
      expect(
        container.read(streamViewerProvider).fullScreenMode,
        StreamFullScreenMode.window,
      );
      expect(WindowChrome.fullScreen.value, isFalse);
      expect(setFullScreenCalls, [true]);

      await viewer.closeSession();
      expect(setFullScreenCalls, [true]);

      // Boolean compatibility on StreamViewerState.copyWith remains intact.
      const base = StreamViewerState();
      expect(
        base.copyWith(isFullScreen: true).fullScreenMode,
        StreamFullScreenMode.screen,
      );
      expect(
        base
            .copyWith(fullScreenMode: StreamFullScreenMode.window)
            .copyWith(isFullScreen: false)
            .fullScreenMode,
        StreamFullScreenMode.none,
      );
    });

    test('closeSession during Android immersive sync cancels pending OS fullscreen entry', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final setFullScreenCalls = mockWindowChannel();
      final immersiveCompleter = Completer<void>();
      final lifecycle = FakeAndroidAppLifecycle(
        onSetImmersiveSystemUi: (enabled) =>
            enabled ? immersiveCompleter.future : Future<void>.value(),
      );
      final events = StreamController<CoreEvent>.broadcast();
      final core = _FakeCoreSession(events);
      final bindings = _FakeWebRtcBindings();
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          webRtcBindingsProvider.overrideWithValue(bindings),
          androidAppLifecycleProvider.overrideWithValue(lifecycle),
        ],
      );
      addTearDown(() async {
        await events.close();
        container.dispose();
      });

      final viewer = container.read(streamViewerProvider.notifier);
      await viewer.handleOffer(
        streamId: 'stream-race',
        sourceClientId: 7,
        sdp: _sampleOfferSdp,
      );

      // Window mode never turns on Android immersive system UI.
      await viewer.setFullScreenMode(StreamFullScreenMode.window);
      expect(lifecycle.immersiveSystemUiCalls, isEmpty);

      final enterFuture = viewer.setFullScreenMode(StreamFullScreenMode.screen);
      final closeFuture = viewer.closeSession();
      immersiveCompleter.complete();
      await Future.wait([enterFuture, closeFuture]);

      expect(
        container.read(streamViewerProvider).fullScreenMode,
        StreamFullScreenMode.none,
      );
      expect(setFullScreenCalls, isEmpty);
    });

    test('switching screen -> window while OS setFullScreen(true) is in flight reverts OS fullscreen', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      WindowChrome.resetStateForTest();
      final enterCompleter = Completer<void>();
      final setFullScreenCalls = <bool>[];
      const channel = MethodChannel('flspeak/window');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'setFullScreen') {
              final value = call.arguments == true;
              setFullScreenCalls.add(value);
              if (value) {
                await enterCompleter.future;
              }
            }
            return null;
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
        WindowChrome.resetStateForTest();
      });

      final events = StreamController<CoreEvent>.broadcast();
      final core = _FakeCoreSession(events);
      final bindings = _FakeWebRtcBindings();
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

      final viewer = container.read(streamViewerProvider.notifier);
      await viewer.handleOffer(
        streamId: 'stream-flight',
        sourceClientId: 7,
        sdp: _sampleOfferSdp,
      );

      final enterFuture = viewer.setFullScreenMode(StreamFullScreenMode.screen);
      await _pumpEventQueue();
      await viewer.setFullScreenMode(StreamFullScreenMode.window);
      enterCompleter.complete();
      await enterFuture;

      expect(
        container.read(streamViewerProvider).fullScreenMode,
        StreamFullScreenMode.window,
      );
      expect(WindowChrome.fullScreen.value, isFalse);
      expect(setFullScreenCalls, [true, false]);
    });
  });
}
