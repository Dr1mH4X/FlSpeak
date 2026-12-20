import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import 'logging/logger.dart';
import 'platform/screen_audio_channel.dart';

export 'platform/screen_audio_channel.dart' show ScreenAudioCapabilities;

/// Default STUN server configuration for TS6 screen-share viewer and publisher connections.
/// Matches WebSpeak's official TeamSpeak STUN pair so ICE gathering finishes
/// promptly without flooding signaling.
const List<Map<String, dynamic>> defaultStreamIceServers = [
  {
    'urls': ['stun:turn.teamspeak.com:3478', 'stun:turn2.teamspeak.com:3478'],
  },
];

/// Default timeout for WebRTC offer/answer + ICE negotiation.
const Duration defaultStreamNegotiationTimeout = Duration(seconds: 15);

Future<void>? _webRtcInitializeFuture;

/// Ensures `flutter_webrtc` is initialized once with screen-share-safe audio
/// options (bypass voice processing, 48 kHz input/output sample rates, Android
/// media audio attributes) before any native plugin call creates a
/// `PeerConnectionFactory`.
Future<void> ensureWebRtcInitialized() {
  if (kIsWeb) return Future<void>.value();
  return _webRtcInitializeFuture ??= _runWebRtcInitialize();
}

@visibleForTesting
void resetWebRtcInitializeForTest() {
  _webRtcInitializeFuture = null;
}

Future<void> _runWebRtcInitialize() async {
  try {
    await WebRTC.initialize(
      options: <String, dynamic>{
        'bypassVoiceProcessing': true,
        'audioSampleRate': 48000,
        'audioOutputSampleRate': 48000,
        'androidAudioConfiguration': <String, dynamic>{
          'androidAudioAttributesUsageType': 'media',
          'androidAudioAttributesContentType': 'music',
        },
      },
    );
  } catch (e, st) {
    logError(
      'WebRTC initialization failed',
      target: 'stream',
      error: e,
      stackTrace: st,
    );
    _webRtcInitializeFuture = null;
    rethrow;
  }
}

void _logIgnoredBindingsError(String operation, Object error) {
  logDebug(
    'Ignored stream viewer error',
    target: 'stream',
    fields: <String, dynamic>{'operation': operation},
    error: error,
  );
}

/// Abstraction over `flutter_webrtc` factory functions for testability.
abstract class WebRtcBindings {
  Future<void> ensureInitialized() async {}

  Future<RTCPeerConnection> createPeer(
    Map<String, dynamic> configuration, [
    Map<String, dynamic> constraints,
  ]);

  RTCVideoRenderer createVideoRenderer();

  Future<MediaStream> createMediaStream(String label);

  Future<RTCRtpCapabilities?> getVideoReceiverCapabilities();

  Future<RTCRtpCapabilities?> getVideoSenderCapabilities() async => null;

  Future<void> setTrackVolume(double volume, MediaStreamTrack track);

  Future<ScreenAudioCapabilities> getScreenAudioCapabilities() async =>
      ScreenAudioCapabilities.unsupported;

  Future<MediaStreamTrack?> startHostScreenAudioCapture({
    required String sourceId,
    required SourceType sourceType,
    required String streamId,
  }) async => null;

  Future<void> stopHostScreenAudioCapture({String? trackId}) async {}

  void setHostScreenAudioEndedHandler(void Function(String trackId)? handler) {}

  Future<List<DesktopCapturerSource>> getDesktopSources({
    List<SourceType> types = const [SourceType.Screen, SourceType.Window],
    ThumbnailSize? thumbnailSize,
  }) async => const [];

  Future<MediaStream> getDisplayMedia(Map<String, dynamic> mediaConstraints) {
    throw UnimplementedError('getDisplayMedia is not implemented');
  }

  Future<bool> requestCapturePermission() {
    throw UnimplementedError('requestCapturePermission is not implemented');
  }
}

/// Default production bindings backed by `flutter_webrtc`.
class FlutterWebRtcBindings implements WebRtcBindings {
  const FlutterWebRtcBindings({
    this.screenAudioChannel = const ScreenAudioChannel(),
  });

  final ScreenAudioChannel screenAudioChannel;

  @override
  Future<void> ensureInitialized() => ensureWebRtcInitialized();

  @override
  Future<RTCPeerConnection> createPeer(
    Map<String, dynamic> configuration, [
    Map<String, dynamic> constraints = const {},
  ]) async {
    await ensureWebRtcInitialized();
    return createPeerConnection(configuration, constraints);
  }

  @override
  RTCVideoRenderer createVideoRenderer() {
    return RTCVideoRenderer();
  }

  @override
  Future<MediaStream> createMediaStream(String label) async {
    await ensureWebRtcInitialized();
    return createLocalMediaStream(label);
  }

  @override
  Future<RTCRtpCapabilities?> getVideoReceiverCapabilities() async {
    await ensureWebRtcInitialized();
    try {
      return await getRtpReceiverCapabilities('video');
    } catch (e) {
      logWarn(
        'Failed to read video receiver capabilities',
        target: 'stream',
        error: e,
      );
      return null;
    }
  }

  @override
  Future<RTCRtpCapabilities?> getVideoSenderCapabilities() async {
    await ensureWebRtcInitialized();
    try {
      return await getRtpSenderCapabilities('video');
    } catch (e) {
      logWarn(
        'Failed to read video sender capabilities',
        target: 'stream',
        error: e,
      );
      return null;
    }
  }

  @override
  Future<void> setTrackVolume(double volume, MediaStreamTrack track) async {
    try {
      await Helper.setVolume(volume, track);
    } catch (e) {
      // Ignore platform errors if audio track was already stopped.
      _logIgnoredBindingsError('set_track_volume', e);
    }
  }

  @override
  Future<ScreenAudioCapabilities> getScreenAudioCapabilities() {
    return screenAudioChannel.getCapabilities();
  }

  @override
  Future<MediaStreamTrack?> startHostScreenAudioCapture({
    required String sourceId,
    required SourceType sourceType,
    required String streamId,
  }) async {
    await ensureWebRtcInitialized();
    return screenAudioChannel.startMacOsScreenAudioCapture(
      sourceId: sourceId,
      sourceType: sourceType,
      streamId: streamId,
    );
  }

  @override
  Future<void> stopHostScreenAudioCapture({String? trackId}) {
    return screenAudioChannel.stopMacOsScreenAudioCapture(trackId: trackId);
  }

  @override
  void setHostScreenAudioEndedHandler(void Function(String trackId)? handler) {
    screenAudioChannel.setAudioTrackEndedHandler(handler);
  }

  @override
  Future<List<DesktopCapturerSource>> getDesktopSources({
    List<SourceType> types = const [SourceType.Screen, SourceType.Window],
    ThumbnailSize? thumbnailSize,
  }) async {
    await ensureWebRtcInitialized();
    return desktopCapturer.getSources(
      types: types,
      thumbnailSize: thumbnailSize,
    );
  }

  @override
  Future<MediaStream> getDisplayMedia(
    Map<String, dynamic> mediaConstraints,
  ) async {
    await ensureWebRtcInitialized();
    return navigator.mediaDevices.getDisplayMedia(mediaConstraints);
  }

  @override
  Future<bool> requestCapturePermission() async {
    await ensureWebRtcInitialized();
    return Helper.requestCapturePermission();
  }
}

final webRtcBindingsProvider = Provider<WebRtcBindings>((ref) {
  return const FlutterWebRtcBindings();
});
