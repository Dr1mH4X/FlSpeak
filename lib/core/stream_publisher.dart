import 'dart:async';

import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import 'logging/logger.dart';
import 'models.dart';
import 'notices.dart';
import 'power_mode.dart';
import 'preferences.dart';
import 'providers.dart';
import 'stream_viewer.dart';

export 'stream_viewer.dart' show ScreenAudioCapabilities;

/// Lightweight, testable representation of a desktop screen or window source.
class DesktopSourceEntry extends DesktopCapturerSource {
  DesktopSourceEntry({
    required this.id,
    required this.name,
    required this.type,
    this.thumbnail,
    ThumbnailSize? thumbnailSize,
  }) : thumbnailSize = thumbnailSize ?? ThumbnailSize(320, 180);

  @override
  final String id;

  @override
  final String name;

  @override
  final SourceType type;

  @override
  final Uint8List? thumbnail;

  @override
  final ThumbnailSize thumbnailSize;
}

/// Why a viewer's screen-share negotiation ended without a connected peer.
enum _ViewerFailureReason {
  /// No Answer (or no usable Answer) arrived before `defaultStreamNegotiationTimeout`.
  answerTimeout,

  /// Applying the viewer's Answer or its ICE candidates failed.
  answerRejected,

  /// The peer connection reported `failed`/`closed` before media flowed.
  connectionFailed,
}

/// Immutable state for the screen-share publisher (`StreamPublisherController`).
@immutable
class StreamPublisherState {
  const StreamPublisherState({
    this.streamId,
    this.sourceId,
    this.sourceName,
    this.resolution = ScreenShareResolutionPreset.p720,
    this.frameRate = ScreenShareFrameRatePreset.fps30,
    this.hasAudio = false,
    this.isAudioMuted = false,
    this.isAudioEnded = false,
    this.isStarting = false,
    this.isSharing = false,
    this.isPreviewExpanded = false,
    this.viewerIds = const <int>{},
    this.kickingViewerIds = const <int>{},
    this.renderer,
  });

  final String? streamId;
  final String? sourceId;
  final String? sourceName;
  final ScreenShareResolutionPreset resolution;
  final ScreenShareFrameRatePreset frameRate;
  final bool hasAudio;
  final bool isAudioMuted;
  final bool isAudioEnded;
  final bool isStarting;
  final bool isSharing;
  final bool isPreviewExpanded;
  final Set<int> viewerIds;
  final Set<int> kickingViewerIds;
  final RTCVideoRenderer? renderer;

  bool get isActive => isSharing || isStarting;

  int get viewerCount => viewerIds.length;

  StreamPublisherState copyWith({
    String? streamId,
    bool clearStreamId = false,
    String? sourceId,
    bool clearSourceId = false,
    String? sourceName,
    bool clearSourceName = false,
    ScreenShareResolutionPreset? resolution,
    ScreenShareFrameRatePreset? frameRate,
    bool? hasAudio,
    bool? isAudioMuted,
    bool? isAudioEnded,
    bool? isStarting,
    bool? isSharing,
    bool? isPreviewExpanded,
    Set<int>? viewerIds,
    Set<int>? kickingViewerIds,
    RTCVideoRenderer? renderer,
    bool clearRenderer = false,
  }) {
    return StreamPublisherState(
      streamId: clearStreamId ? null : (streamId ?? this.streamId),
      sourceId: clearSourceId ? null : (sourceId ?? this.sourceId),
      sourceName: clearSourceName ? null : (sourceName ?? this.sourceName),
      resolution: resolution ?? this.resolution,
      frameRate: frameRate ?? this.frameRate,
      hasAudio: hasAudio ?? this.hasAudio,
      isAudioMuted: isAudioMuted ?? this.isAudioMuted,
      isAudioEnded: isAudioEnded ?? this.isAudioEnded,
      isStarting: isStarting ?? this.isStarting,
      isSharing: isSharing ?? this.isSharing,
      isPreviewExpanded: isPreviewExpanded ?? this.isPreviewExpanded,
      viewerIds: viewerIds ?? this.viewerIds,
      kickingViewerIds: kickingViewerIds ?? this.kickingViewerIds,
      renderer: clearRenderer ? null : (renderer ?? this.renderer),
    );
  }
}

final streamPublisherProvider =
    NotifierProvider<StreamPublisherController, StreamPublisherState>(
      StreamPublisherController.new,
    );

/// Synthetic source identifier used on Android where the system prompt owns source selection.
const String androidScreenShareSourceId = 'android-screen';

/// Computes the `RTCRtpEncoding.scaleResolutionDownBy` factor needed to fit a
/// captured desktop or mobile source of `[sourceWidth] x [sourceHeight]` within
/// [resolution], matching WebSpeak's sender scaling logic while aligning target
/// long/short edges for portrait mobile captures.
double computeScaleResolutionDownBy({
  required int sourceWidth,
  required int sourceHeight,
  required ScreenShareResolutionPreset resolution,
}) {
  if (sourceWidth <= 0 || sourceHeight <= 0) {
    return 1.0;
  }
  final portrait = sourceHeight > sourceWidth;
  final targetWidth = portrait ? resolution.height : resolution.width;
  final targetHeight = portrait ? resolution.width : resolution.height;
  final widthRatio = sourceWidth / targetWidth;
  final heightRatio = sourceHeight / targetHeight;
  final scale = widthRatio > heightRatio ? widthRatio : heightRatio;
  return scale > 1.01 ? scale : 1.0;
}

class _ViewerPeerSession {
  _ViewerPeerSession({required this.viewerClid, required this.peerGeneration});

  final int viewerClid;
  final int peerGeneration;
  RTCPeerConnection? peer;
  bool remoteDescriptionSet = false;
  bool failureReported = false;
  final List<RTCIceCandidate> pendingLocalCandidates = [];
  final List<RTCIceCandidate> pendingRemoteCandidates = [];

  /// Serializes Answer/ICE handling so a candidate can never be added before the
  /// Answer that established the remote description.
  Future<void> signalingTail = Future<void>.value();
  Timer? negotiationTimer;
}

/// Records a benign, intentionally ignored publisher failure at debug level.
void _logIgnoredPublisherError(String operation, Object error) {
  logDebug(
    'Ignored screen share error',
    target: 'stream',
    fields: <String, dynamic>{'operation': operation},
    error: error,
  );
}

/// Logs a capture source acquisition failure: user denial is informational,
/// everything else (native `PlatformException` included) is a warning.
void _logCaptureAcquireFailure(String operation, Object error) {
  final fields = <String, dynamic>{'operation': operation};
  var denied = false;
  if (error is PlatformException) {
    fields['code'] = error.code;
    fields['message'] = error.message;
    denied = _looksLikeUserDenial('${error.code} ${error.message}');
  } else {
    denied = _looksLikeUserDenial('$error');
  }
  if (denied) {
    logInfo(
      'Screen capture denied by user',
      target: 'stream',
      fields: fields,
      error: error,
    );
    return;
  }
  logWarn(
    'Screen capture source acquisition failed',
    target: 'stream',
    fields: fields,
    error: error,
  );
}

bool _looksLikeUserDenial(String text) {
  final lower = text.toLowerCase();
  return lower.contains('denied') ||
      lower.contains('notallowed') ||
      lower.contains('not allowed') ||
      lower.contains('cancel');
}

/// Manages local desktop media capture and 1-to-N viewer `RTCPeerConnection`s
/// for TS6 screen sharing.
class StreamPublisherController extends Notifier<StreamPublisherState> {
  MediaStream? _localStream;
  RTCVideoRenderer? _previewRenderer;
  WebRtcBindings? _activeBindings;
  String? _hostAudioTrackId;
  final Map<int, _ViewerPeerSession> _viewerSessions = {};
  int _generation = 0;
  int _peerGenerationCounter = 0;
  bool _stopping = false;
  bool _enableStereoOpus = true;
  bool _backgroundPreviewSuspended = false;
  int _lastKnownSourceWidth = 0;
  int _lastKnownSourceHeight = 0;
  bool _androidMediaProjectionUpgraded = false;
  Future<bool> Function(bool active)? _androidMediaProjectionHandler;

  @visibleForTesting
  bool get isBackgroundPreviewSuspended => _backgroundPreviewSuspended;

  @visibleForTesting
  bool get isPreviewTextureAttached => _previewRenderer?.srcObject != null;

  /// Read-only view of active viewer `RTCPeerConnection`s keyed by `viewerClid`.
  Map<int, RTCPeerConnection> get activePeers => Map.unmodifiable({
    for (final entry in _viewerSessions.entries)
      if (entry.value.peer != null) entry.key: entry.value.peer!,
  });

  @override
  StreamPublisherState build() {
    _backgroundPreviewSuspended =
        ref.read(appPowerModeProvider) == AppPowerMode.deepSleep;
    ref.listen<AppPowerMode>(appPowerModeProvider, (previous, next) {
      setBackgroundPreviewSuspended(next == AppPowerMode.deepSleep);
    });
    ref.onDispose(() {
      unawaited(_disposeAllResources(updateState: false));
    });
    return const StreamPublisherState();
  }

  /// Suspends or resumes local preview texture attachment while keeping screen
  /// capture and viewer WebRTC encoders running during background deep sleep.
  void setBackgroundPreviewSuspended(bool suspended) {
    if (_backgroundPreviewSuspended == suspended) return;
    _backgroundPreviewSuspended = suspended;
    _syncPreviewTexture();
  }

  void _syncPreviewTexture() {
    final renderer = _previewRenderer;
    if (renderer == null || kIsWeb) return;
    final shouldAttach =
        state.isActive &&
        state.isPreviewExpanded &&
        !_backgroundPreviewSuspended &&
        _localStream != null;
    if (!shouldAttach) {
      if (renderer.srcObject != null) {
        try {
          renderer.srcObject = null;
        } catch (e) {
          // Ignore if native renderer was already detached or disposed.
          _logIgnoredPublisherError('detach_preview_renderer', e);
        }
      }
      return;
    }
    final stream = _localStream;
    if (stream != null && renderer.srcObject?.id != stream.id) {
      try {
        renderer.srcObject = stream;
      } catch (e) {
        // Ignore if native renderer cannot attach during teardown.
        _logIgnoredPublisherError('attach_preview_renderer', e);
      }
    }
  }

  /// Enumerates available desktop screens and application windows.
  Future<List<DesktopCapturerSource>> getDesktopSources({
    List<SourceType> types = const [SourceType.Screen, SourceType.Window],
    ThumbnailSize? thumbnailSize,
  }) async {
    final bindings = ref.read(webRtcBindingsProvider);
    try {
      return await bindings.getDesktopSources(
        types: types,
        thumbnailSize: thumbnailSize ?? ThumbnailSize(320, 180),
      );
    } catch (e) {
      _logCaptureAcquireFailure('getDesktopSources', e);
      rethrow;
    }
  }

  /// Queries native screen-share audio loopback capabilities for this host.
  Future<ScreenAudioCapabilities> getScreenAudioCapabilities() {
    return ref.read(webRtcBindingsProvider).getScreenAudioCapabilities();
  }

  /// Captures the selected desktop or mobile source via `getDisplayMedia`,
  /// binds track end callbacks, and registers the stream on the TS6 server via
  /// FFI `startScreenShare`.
  Future<bool> startScreenShare({
    required String sourceId,
    required String sourceName,
    SourceType sourceType = SourceType.Screen,
    ScreenShareResolutionPreset? resolution,
    ScreenShareFrameRatePreset? frameRate,
    bool audio = false,
    int? maxViewers,
    Future<bool> Function(bool active)? onAndroidMediaProjectionChanged,
    bool enableStereoOpus = true,
  }) async {
    await _disposeAllResources();
    final currentGeneration = ++_generation;
    _stopping = false;
    _enableStereoOpus = enableStereoOpus;

    final viewerLimit = maxViewers ?? defaultMaxStreamViewers();
    final prefs = ref.read(preferencesProvider);
    final selectedResolution = resolution ?? prefs.screenShareResolution;
    final selectedFrameRate = frameRate ?? prefs.screenShareFrameRate;
    final normalizedName = sourceName.trim().isEmpty
        ? 'Screen Share'
        : sourceName.trim();

    final bindings = ref.read(webRtcBindingsProvider);
    _activeBindings = bindings;
    final coreSession = ref.read(coreSessionProvider);
    final isAndroidCapture = ref
        .read(androidSessionServiceProvider)
        .isSupported;
    final isMacOsCapture =
        !kIsWeb &&
        !isAndroidCapture &&
        defaultTargetPlatform == TargetPlatform.macOS;
    final effectiveSourceType = isAndroidCapture
        ? SourceType.Screen
        : sourceType;

    // Android screen-share publishing stays video-only under the zero-fork
    // host-override architecture; only desktop hosts expose screen audio.
    final capabilities = isAndroidCapture
        ? ScreenAudioCapabilities.unsupported
        : await bindings.getScreenAudioCapabilities();
    if (!_isCurrentGeneration(currentGeneration)) return false;

    final effectiveAudio =
        !isAndroidCapture &&
        audio &&
        capabilities.supportsSourceType(effectiveSourceType);

    state = StreamPublisherState(
      sourceId: sourceId,
      sourceName: normalizedName,
      resolution: selectedResolution,
      frameRate: selectedFrameRate,
      hasAudio: effectiveAudio,
      isStarting: true,
      isSharing: false,
    );

    var failureLogged = false;
    try {
      if (isAndroidCapture) {
        bool granted;
        try {
          granted = await bindings.requestCapturePermission();
        } catch (e) {
          failureLogged = true;
          _logCaptureAcquireFailure('requestCapturePermission', e);
          rethrow;
        }
        if (!_isCurrentGeneration(currentGeneration)) return false;
        if (!granted) {
          logInfo(
            'Screen capture permission denied by user',
            target: 'stream',
            fields: <String, dynamic>{'operation': 'requestCapturePermission'},
          );
          await _disposeAllResources();
          return false;
        }

        final projectionHandler = onAndroidMediaProjectionChanged;
        final promoted =
            projectionHandler != null && await projectionHandler(true);
        if (!_isCurrentGeneration(currentGeneration)) {
          if (promoted) {
            await _invokeAndroidMediaProjectionDowngrade(projectionHandler);
          }
          return false;
        }
        if (!promoted) {
          throw StateError(
            'Failed to promote Android foreground service for media projection',
          );
        }
        _androidMediaProjectionUpgraded = true;
        _androidMediaProjectionHandler = projectionHandler;
      }

      final mediaConstraints = isAndroidCapture
          ? <String, dynamic>{
              'video': <String, dynamic>{'frameRate': selectedFrameRate.fps},
              'audio': false,
            }
          : <String, dynamic>{
              'video': <String, dynamic>{
                'deviceId': <String, dynamic>{'exact': sourceId},
                'mandatory': <String, dynamic>{
                  'frameRate': selectedFrameRate.fps,
                },
              },
              // On macOS, official flutter_webrtc owns video capture while
              // screen/window audio is attached via flspeak/screen_audio.
              'audio': !isMacOsCapture && effectiveAudio
                  ? <String, dynamic>{
                      'sourceType': effectiveSourceType == SourceType.Window
                          ? 'window'
                          : 'screen',
                      'echoCancellation': false,
                      'autoGainControl': false,
                      'noiseSuppression': false,
                      'highpassFilter': false,
                    }
                  : false,
            };

      final MediaStream stream;
      try {
        stream = await bindings.getDisplayMedia(mediaConstraints);
      } catch (e) {
        failureLogged = true;
        _logCaptureAcquireFailure('getDisplayMedia', e);
        rethrow;
      }
      if (!_isCurrentGeneration(currentGeneration)) {
        await _disposeMediaStream(stream);
        if (isAndroidCapture) {
          await _downgradeAndroidMediaProjection();
        }
        return false;
      }

      final videoTracks = stream.getVideoTracks();
      if (videoTracks.isEmpty) {
        await _disposeMediaStream(stream);
        await _disposeAllResources();
        return false;
      }

      _localStream = stream;
      final videoTrack = videoTracks.first;

      // Apply ideal capture constraints if the platform supports it.
      try {
        await videoTrack.applyConstraints(<String, dynamic>{
          'frameRate': selectedFrameRate.fps,
        });
      } catch (e) {
        // Not all desktop platforms implement applyConstraints after capture.
        _logIgnoredPublisherError('apply_capture_constraints', e);
      }
      if (!_isCurrentGeneration(currentGeneration)) return false;

      // Automatically stop sharing when the user clicks "Stop sharing" in the
      // native OS screen-capture banner.
      videoTrack.onEnded = () {
        if (!_isCurrentGeneration(currentGeneration)) return;
        unawaited(stopScreenShare());
      };

      if (isMacOsCapture && effectiveAudio) {
        final hostAudioTrack = await bindings.startHostScreenAudioCapture(
          sourceId: sourceId,
          sourceType: effectiveSourceType,
          streamId: stream.id,
        );
        if (!_isCurrentGeneration(currentGeneration)) {
          if (hostAudioTrack != null) {
            await _stopHostAudioCaptureQuietly(
              bindings,
              trackId: hostAudioTrack.id,
            );
          }
          return false;
        }
        if (hostAudioTrack != null) {
          _hostAudioTrackId = hostAudioTrack.id;
          bindings.setHostScreenAudioEndedHandler((endedTrackId) {
            if (!_isCurrentGeneration(currentGeneration)) return;
            if (_hostAudioTrackId != endedTrackId) return;
            _handleLocalAudioTrackEnded(currentGeneration);
          });
          await stream.addTrack(hostAudioTrack, addToNative: false);
          if (!_isCurrentGeneration(currentGeneration)) return false;
        }
      }

      final audioTracks = stream.getAudioTracks();
      final hasAudioTrack = effectiveAudio && audioTracks.isNotEmpty;
      if (hasAudioTrack) {
        final audioTrack = audioTracks.first;
        audioTrack.onEnded = () {
          _handleLocalAudioTrackEnded(currentGeneration);
        };
      }

      final renderer = bindings.createVideoRenderer();
      _previewRenderer = renderer;
      await renderer.initialize();
      if (!_isCurrentGeneration(currentGeneration)) return false;
      renderer.onResize = () {
        if (!_isCurrentGeneration(currentGeneration)) return;
        final width = renderer.videoWidth;
        final height = renderer.videoHeight;
        if (width > 0 && height > 0) {
          _lastKnownSourceWidth = width;
          _lastKnownSourceHeight = height;
        }
        unawaited(_reapplyAllViewerVideoSenderParameters(currentGeneration));
      };

      state = state.copyWith(
        hasAudio: hasAudioTrack,
        isAudioMuted: false,
        isAudioEnded: false,
        isStarting: true,
        isSharing: true,
        renderer: renderer,
      );
      _syncPreviewTexture();

      await coreSession.startScreenShare(
        name: normalizedName,
        audio: hasAudioTrack,
        bitrate: selectedResolution.bitrateKbps,
        viewerLimit: viewerLimit,
      );
      if (!_isCurrentGeneration(currentGeneration)) return false;

      state = state.copyWith(isStarting: false, isSharing: true);

      if (effectiveAudio &&
          hasAudioTrack &&
          !capabilities.excludesSelfForSourceType(effectiveSourceType)) {
        ref
            .read(noticeCenterProvider.notifier)
            .showCode(
              NoticeCode.screenShareAudioEchoWarning,
              tone: NoticeTone.info,
            );
      } else if (!isAndroidCapture &&
          audio &&
          !hasAudioTrack &&
          effectiveSourceType == SourceType.Window) {
        ref
            .read(noticeCenterProvider.notifier)
            .showCode(
              NoticeCode.screenShareWindowAudioUnavailable,
              tone: NoticeTone.info,
            );
      }
      return true;
    } catch (e, st) {
      if (!failureLogged) {
        logError(
          'Screen share start failed',
          target: 'stream',
          error: e,
          stackTrace: st,
        );
      }
      if (_isCurrentGeneration(currentGeneration)) {
        await _disposeAllResources();
      }
      rethrow;
    }
  }

  void _handleLocalAudioTrackEnded(int generation) {
    if (!_isCurrentGeneration(generation) || !ref.mounted) return;
    if (!state.isActive || state.isAudioEnded) return;
    state = state.copyWith(isAudioEnded: true);
    logWarn(
      'Screen share audio track ended unexpectedly',
      target: 'stream',
      fields: <String, dynamic>{'stream_id': state.streamId},
    );
    ref
        .read(noticeCenterProvider.notifier)
        .showCode(NoticeCode.screenShareAudioEnded, tone: NoticeTone.info);
  }

  Future<void> _stopHostAudioCaptureQuietly(
    WebRtcBindings bindings, {
    String? trackId,
  }) async {
    try {
      await bindings.stopHostScreenAudioCapture(trackId: trackId);
    } catch (e) {
      // Ignore host cleanup errors during teardown.
      _logIgnoredPublisherError('stop_host_audio_capture', e);
    }
  }

  /// Mutes or unmutes the local shared audio track mid-stream without
  /// renegotiating or calling `setupstream` again.
  void setAudioMuted(bool muted) {
    if (!state.isActive || !state.hasAudio || state.isAudioEnded) return;
    if (state.isAudioMuted == muted) return;
    final audioTracks = _localStream?.getAudioTracks();
    if (audioTracks != null) {
      for (final track in audioTracks) {
        track.enabled = !muted;
      }
    }
    state = state.copyWith(isAudioMuted: muted);
  }

  /// Toggles local mute on the shared screen audio track.
  void toggleAudioMute() {
    setAudioMuted(!state.isAudioMuted);
  }

  /// Handles `CoreEvent_ScreenSharePublished` from the Rust session actor.
  void handlePublished({required String streamId}) {
    if (!state.isActive) return;
    state = state.copyWith(
      streamId: streamId,
      isStarting: false,
      isSharing: true,
    );
  }

  /// Handles `CoreEvent_ScreenShareStopped` from the Rust session actor.
  Future<void> handleStopped() async {
    await _disposeAllResources();
  }

  /// Stops screen sharing, closes all viewer `RTCPeerConnection`s, disposes the
  /// local capture stream, and notifies the server via FFI `stopScreenShare`.
  Future<void> stopScreenShare({bool notifyServer = true}) async {
    if (_stopping) return;
    final wasActive = state.isActive || _localStream != null;
    _stopping = true;
    try {
      await _disposeAllResources();
      if (notifyServer && wasActive) {
        try {
          await ref.read(coreSessionProvider).stopScreenShare();
        } catch (e) {
          // Ignore FFI errors if already disconnected or stopped.
          _logIgnoredPublisherError('stop_screen_share_ffi', e);
        }
      }
    } finally {
      _stopping = false;
    }
  }

  /// Toggles whether the local preview video stage is expanded in the workspace.
  void togglePreviewExpanded() {
    if (!state.isActive) return;
    state = state.copyWith(isPreviewExpanded: !state.isPreviewExpanded);
    _syncPreviewTexture();
  }

  /// Handles `CoreEvent_StreamViewerJoinRequested`:
  /// - Creates a dedicated `RTCPeerConnection` for `viewerClid`.
  /// - Strictly adds video first (`MID 0 = video`) and audio or `SendOnly`
  ///   audio transceiver second (`MID 1 = audio`) for TS6 compatibility.
  /// - Sets `RTCDegradationPreference` (default `MAINTAIN_RESOLUTION`) and
  ///   bitrate/framerate encoding parameters on the video `RTCRtpSender`.
  /// - Creates an Offer with VP8 preferred by default (or H.264 if configured),
  ///   calls `setLocalDescription`, and sends via FFI `respondStreamJoinRequest`.
  Future<void> handleViewerJoinRequested({
    required String streamId,
    required int viewerClid,
  }) async {
    final localStream = _localStream;
    if (!state.isActive || localStream == null) return;
    if (state.streamId != null && state.streamId != streamId) return;

    final videoTracks = localStream.getVideoTracks();
    if (videoTracks.isEmpty) return;

    final coreSession = ref.read(coreSessionProvider);
    final currentGeneration = _generation;

    logInfo(
      'Received join request for viewer $viewerClid (streamId=$streamId)',
      target: 'stream',
    );

    // If this viewer already had an existing session, clean it up before
    // re-negotiating so they don't consume two slots.
    if (_viewerSessions.containsKey(viewerClid)) {
      await _closeViewerSession(viewerClid);
      if (!_isCurrentGeneration(currentGeneration) ||
          !state.isActive ||
          _localStream == null) {
        return;
      }
    }

    final peerGeneration = ++_peerGenerationCounter;
    final viewerSession = _ViewerPeerSession(
      viewerClid: viewerClid,
      peerGeneration: peerGeneration,
    );
    _viewerSessions[viewerClid] = viewerSession;
    _syncViewerIds();

    final bindings = ref.read(webRtcBindingsProvider);
    final prefs = ref.read(preferencesProvider);
    final preferredCodec =
        prefs.screenShareCodec == ScreenShareCodecPreference.h264
        ? 'H264'
        : 'VP8';
    final preferredMime =
        prefs.screenShareCodec == ScreenShareCodecPreference.h264
        ? 'video/h264'
        : 'video/vp8';

    try {
      final peer = await bindings.createPeer({
        'iceServers': defaultStreamIceServers,
        'sdpSemantics': 'unified-plan',
      });
      viewerSession.peer = peer;
      if (!_isViewerSessionValid(
        currentGeneration,
        viewerClid,
        peerGeneration,
      )) {
        await _safeDisposePeer(peer);
        return;
      }

      // 1. Strict MID order: add video transceiver FIRST (MID 0, SendOnly).
      // Setting SendOnly in addTransceiver avoids calling setDirection before
      // negotiation (where Darwin maps blank MIDs to index 0).
      final videoTrack = videoTracks.first;
      final videoTransceiver = await peer.addTransceiver(
        track: videoTrack,
        init: RTCRtpTransceiverInit(
          direction: TransceiverDirection.SendOnly,
          streams: [localStream],
        ),
      );
      if (!_isViewerSessionValid(
        currentGeneration,
        viewerClid,
        peerGeneration,
      )) {
        return;
      }

      // 2. Add audio track or trackless SendOnly audio transceiver SECOND (MID 1).
      // Never omit m=audio or TS6 official clients will reject the Offer.
      final audioTracks = localStream.getAudioTracks();
      if (state.hasAudio && !state.isAudioEnded && audioTracks.isNotEmpty) {
        await peer.addTransceiver(
          track: audioTracks.first,
          init: RTCRtpTransceiverInit(
            direction: TransceiverDirection.SendOnly,
            streams: [localStream],
          ),
        );
      } else {
        await peer.addTransceiver(
          kind: RTCRtpMediaType.RTCRtpMediaTypeAudio,
          init: RTCRtpTransceiverInit(direction: TransceiverDirection.SendOnly),
        );
      }
      if (!_isViewerSessionValid(
        currentGeneration,
        viewerClid,
        peerGeneration,
      )) {
        return;
      }

      // Configure preferred video codecs directly on the video transceiver.
      final videoCapabilities = await bindings.getVideoSenderCapabilities();
      if (!_isViewerSessionValid(
        currentGeneration,
        viewerClid,
        peerGeneration,
      )) {
        return;
      }
      await _preferPrimaryVideoCodecs(
        capabilities: videoCapabilities,
        transceiver: videoTransceiver,
        preferredMimeType: preferredMime,
      );
      if (!_isViewerSessionValid(
        currentGeneration,
        viewerClid,
        peerGeneration,
      )) {
        return;
      }

      // Configure video RtpSender degradationPreference & encoding limits.
      await _configureVideoSenderParameters(
        videoSender: videoTransceiver.sender,
        resolution: state.resolution,
        frameRate: state.frameRate,
        degradationPreference: prefs.screenShareDegradation,
      );
      if (!_isViewerSessionValid(
        currentGeneration,
        viewerClid,
        peerGeneration,
      )) {
        return;
      }

      peer.onIceCandidate = (candidate) {
        if (!_isViewerSessionValid(
          currentGeneration,
          viewerClid,
          peerGeneration,
        )) {
          return;
        }
        final candidateSdp = candidate.candidate;
        if (candidateSdp == null || candidateSdp.isEmpty) return;
        // Trickle candidates only after the viewer's Answer established the remote
        // description; the official client otherwise receives a burst of signals
        // before it has a peer to apply them to.
        if (!viewerSession.remoteDescriptionSet) {
          viewerSession.pendingLocalCandidates.add(candidate);
          return;
        }
        unawaited(
          _sendLocalViewerCandidate(
            currentGeneration: currentGeneration,
            viewerSession: viewerSession,
            candidate: candidate,
          ),
        );
      };

      peer.onConnectionState = (connectionState) {
        if (!_isViewerSessionValid(
          currentGeneration,
          viewerClid,
          peerGeneration,
        )) {
          return;
        }
        if (kDebugMode) {
          logDebug(
            'viewer $viewerClid connection state: $connectionState',
            target: 'stream',
          );
        }
        if (connectionState ==
            RTCPeerConnectionState.RTCPeerConnectionStateConnected) {
          _clearViewerNegotiationTimer(viewerSession);
        } else if (connectionState ==
                RTCPeerConnectionState.RTCPeerConnectionStateFailed ||
            connectionState ==
                RTCPeerConnectionState.RTCPeerConnectionStateClosed) {
          unawaited(
            _failViewerSession(
              viewerClid,
              reason: _ViewerFailureReason.connectionFailed,
            ),
          );
        }
      };

      peer.onIceConnectionState = (iceState) {
        if (!_isViewerSessionValid(
          currentGeneration,
          viewerClid,
          peerGeneration,
        )) {
          return;
        }
        if (kDebugMode) {
          logDebug('viewer $viewerClid ICE state: $iceState', target: 'stream');
        }
        if (iceState == RTCIceConnectionState.RTCIceConnectionStateConnected ||
            iceState == RTCIceConnectionState.RTCIceConnectionStateCompleted) {
          _clearViewerNegotiationTimer(viewerSession);
        } else if (iceState ==
                RTCIceConnectionState.RTCIceConnectionStateFailed ||
            iceState == RTCIceConnectionState.RTCIceConnectionStateClosed) {
          unawaited(
            _failViewerSession(
              viewerClid,
              reason: _ViewerFailureReason.connectionFailed,
            ),
          );
        }
      };

      _armViewerNegotiationTimer(
        currentGeneration: currentGeneration,
        viewerSession: viewerSession,
      );

      // Never ask libwebrtc to "receive" audio/video implicitly: flutter_webrtc's
      // default SDP constraints add a recvonly audio and a recvonly video section,
      // so the offer would carry four m-lines. The TS6 client expects exactly the
      // two transceivers the publisher created (video, then audio) and does not
      // answer the four-section offer.
      final rawOffer = await peer.createOffer(<String, dynamic>{
        'mandatory': <String, dynamic>{},
        'optional': <dynamic>[],
      });
      if (!_isViewerSessionValid(
        currentGeneration,
        viewerClid,
        peerGeneration,
      )) {
        return;
      }

      final rawSdp = rawOffer.sdp ?? '';
      // Keep libwebrtc's own offer intact when it fits the command budget,
      // fixing trackless a=inactive -> a=sendonly (required by TS6) and
      // enabling stereo Opus parameters when audio is active.
      var candidateSdp = ensureAudioDirectionInSdp(rawSdp, 'sendonly');
      if (_enableStereoOpus && state.hasAudio && !state.isAudioEnded) {
        candidateSdp = enableStereoOpusInSdp(candidateSdp);
      }
      var appliedSdp = streamOfferFitsCommand(sdp: candidateSdp)
          ? candidateSdp
          : normalizeSdpForTs6(
              candidateSdp,
              preferredVideoCodec: preferredCodec,
              fallbackAudioDirection: 'sendonly',
            );
      try {
        await peer.setLocalDescription(
          RTCSessionDescription(appliedSdp, rawOffer.type ?? 'offer'),
        );
      } catch (e) {
        logWarn(
          'setLocalDescription with the rewritten offer failed, falling back to raw offer',
          target: 'stream',
          error: e,
        );
        await peer.setLocalDescription(rawOffer);
        appliedSdp = rawSdp;
      }
      if (!_isViewerSessionValid(
        currentGeneration,
        viewerClid,
        peerGeneration,
      )) {
        return;
      }

      logInfo(
        'Sending respondjoinstreamrequest for viewer $viewerClid '
        '(offer_sdp_len=${appliedSdp.length}, raw_len=${rawSdp.length})',
        target: 'stream',
      );

      await coreSession.respondStreamJoinRequest(
        viewerClid: viewerClid,
        accept: true,
        offerSdp: appliedSdp,
      );
      if (!_isViewerSessionValid(
        currentGeneration,
        viewerClid,
        peerGeneration,
      )) {
        return;
      }
    } catch (e, st) {
      logError(
        'Error negotiating stream with viewer $viewerClid',
        target: 'stream',
        error: e,
        stackTrace: st,
      );
      if (_isViewerSessionValid(
        currentGeneration,
        viewerClid,
        peerGeneration,
      )) {
        await _failViewerSession(
          viewerClid,
          reason: _ViewerFailureReason.answerRejected,
        );
      }
    }
  }

  /// Handles `CoreEvent_PublisherSignalReceived` (viewer Answer or ICE candidate).
  Future<void> handlePublisherSignal({
    required String streamId,
    required int viewerClid,
    required PublisherSignal signal,
  }) async {
    if (!state.isActive) return;
    if (state.streamId != null && state.streamId != streamId) return;

    final viewerSession = _viewerSessions[viewerClid];
    if (viewerSession == null) return;

    // Signals arrive from the actor as separate unawaited calls. Chain them per
    // viewer so the Answer always establishes the remote description before its
    // ICE candidates are added, regardless of event ordering.
    final previous = viewerSession.signalingTail;
    final done = Completer<void>();
    viewerSession.signalingTail = done.future;
    try {
      await previous;
      if (!_isViewerSessionValid(
        _generation,
        viewerClid,
        viewerSession.peerGeneration,
      )) {
        return;
      }
      try {
        await _applyPublisherSignal(
          viewerSession: viewerSession,
          signal: signal,
        );
      } catch (e, st) {
        // Signaling is delivered fire-and-forget; never let one bad payload
        // surface as an unhandled async error.
        logWarn(
          'Failed to apply signal for viewer $viewerClid',
          target: 'stream',
          error: e,
          stackTrace: st,
        );
      }
    } finally {
      done.complete();
    }
  }

  Future<void> _applyPublisherSignal({
    required _ViewerPeerSession viewerSession,
    required PublisherSignal signal,
  }) async {
    final viewerClid = viewerSession.viewerClid;
    final currentGeneration = _generation;
    final peerGeneration = viewerSession.peerGeneration;

    switch (signal) {
      case PublisherSignal_Answer(:final sdp):
        if (sdp.trim().isEmpty) {
          logWarn(
            'Ignoring empty Answer for viewer $viewerClid',
            target: 'stream',
          );
          return;
        }
        if (viewerSession.remoteDescriptionSet) {
          logWarn(
            'Ignoring duplicate Answer for viewer $viewerClid',
            target: 'stream',
          );
          return;
        }
        final peer = viewerSession.peer;
        if (peer == null) return;
        logInfo(
          'Received Answer for viewer $viewerClid (sdp_len=${sdp.length})',
          target: 'stream',
        );
        try {
          // Pass the answer SDP directly without normalization; normalizing or
          // altering an answer SDP violates RFC 3264 / JSEP and corrupts payload
          // type mappings.
          await peer.setRemoteDescription(RTCSessionDescription(sdp, 'answer'));
          if (!_isViewerSessionValid(
            currentGeneration,
            viewerClid,
            peerGeneration,
          )) {
            return;
          }
          viewerSession.remoteDescriptionSet = true;
          await _flushPendingViewerCandidates(
            currentGeneration: currentGeneration,
            viewerSession: viewerSession,
          );
          if (!_isViewerSessionValid(
            currentGeneration,
            viewerClid,
            peerGeneration,
          )) {
            return;
          }
          // Safely reapply video sender parameters after answer negotiation.
          await _reapplyViewerVideoSenderParameters(
            generation: currentGeneration,
            viewerSession: viewerSession,
          );
          if (!_isViewerSessionValid(
            currentGeneration,
            viewerClid,
            peerGeneration,
          )) {
            return;
          }
          // Flush local candidates asynchronously so slow server command round-trips
          // do not block incoming remote ICE candidates on `signalingTail`.
          unawaited(
            _flushPendingLocalViewerCandidates(
              currentGeneration: currentGeneration,
              viewerSession: viewerSession,
            ),
          );
        } catch (e, st) {
          logError(
            'Failed to set remote answer for viewer $viewerClid',
            target: 'stream',
            error: e,
            stackTrace: st,
          );
          if (_isViewerSessionValid(
            currentGeneration,
            viewerClid,
            peerGeneration,
          )) {
            await _failViewerSession(
              viewerClid,
              reason: _ViewerFailureReason.answerRejected,
            );
          }
        }
      case PublisherSignal_IceCandidate(:final sdp, :final mid, :final mLine):
        if (sdp.trim().isEmpty) return;
        logInfo(
          'Received iceCandidate for viewer $viewerClid '
          '(mid=${mid ?? '-'}, mLine=${mLine ?? '-'})',
          target: 'stream',
        );
        final candidate = RTCIceCandidate(sdp, mid, mLine);
        final peer = viewerSession.peer;
        if (peer == null || !viewerSession.remoteDescriptionSet) {
          viewerSession.pendingRemoteCandidates.add(candidate);
          return;
        }
        try {
          await peer.addCandidate(candidate);
        } catch (e) {
          logWarn(
            'Failed to apply remote iceCandidate for viewer $viewerClid',
            target: 'stream',
            error: e,
          );
        }
    }
  }

  /// Handles `CoreEvent_StreamViewerLeft` by closing only that viewer's peer.
  Future<void> handleViewerLeft({
    required String streamId,
    required int viewerClid,
  }) async {
    if (state.streamId != null && state.streamId != streamId) return;
    await _closeViewerSession(viewerClid);
  }

  bool _isCurrentGeneration(int generation) => _generation == generation;

  bool _isViewerSessionValid(
    int generation,
    int viewerClid,
    int peerGeneration,
  ) {
    if (_generation != generation) return false;
    final current = _viewerSessions[viewerClid];
    return current != null && current.peerGeneration == peerGeneration;
  }

  /// Restricts the publisher's offer to H.264 and VP8 with the configured codec
  /// ordered first. libwebrtc then writes the offer itself, so no SDP rewriting
  /// is needed to stay inside the command line limit.
  Future<void> _preferPrimaryVideoCodecs({
    required RTCRtpCapabilities? capabilities,
    required RTCRtpTransceiver transceiver,
    required String preferredMimeType,
  }) async {
    await preferVideoCodecOnTransceiver(
      capabilities: capabilities,
      transceiver: transceiver,
      preferredMimeType: preferredMimeType,
      onError: (e) =>
          logWarn('setCodecPreferences failed', target: 'stream', error: e),
    );
  }

  Future<void> _reapplyAllViewerVideoSenderParameters(int generation) async {
    if (!_isCurrentGeneration(generation) || !state.isActive) return;
    final sessions = _viewerSessions.values.toList(growable: false);
    if (sessions.isEmpty) return;
    final degradationPreference = ref
        .read(preferencesProvider)
        .screenShareDegradation;
    for (final viewerSession in sessions) {
      await _reapplyViewerVideoSenderParameters(
        generation: generation,
        viewerSession: viewerSession,
        degradationPreference: degradationPreference,
      );
    }
  }

  Future<void> _reapplyViewerVideoSenderParameters({
    required int generation,
    required _ViewerPeerSession viewerSession,
    ScreenShareDegradationPreference? degradationPreference,
  }) async {
    if (!_isViewerSessionValid(
      generation,
      viewerSession.viewerClid,
      viewerSession.peerGeneration,
    )) {
      return;
    }
    final peer = viewerSession.peer;
    if (peer == null) return;
    try {
      final senders = await peer.getSenders();
      final videoSender = senders
          .where((s) => s.track?.kind == 'video')
          .firstOrNull;
      if (videoSender != null &&
          _isViewerSessionValid(
            generation,
            viewerSession.viewerClid,
            viewerSession.peerGeneration,
          )) {
        await _configureVideoSenderParameters(
          videoSender: videoSender,
          resolution: state.resolution,
          frameRate: state.frameRate,
          degradationPreference:
              degradationPreference ??
              ref.read(preferencesProvider).screenShareDegradation,
        );
      }
    } catch (e) {
      // Updating sender parameters is best-effort and must never trigger
      // viewer session teardown.
      _logIgnoredPublisherError('update_sender_parameters', e);
    }
  }

  (int, int)? _readVideoTrackDimensions(MediaStreamTrack? track) {
    if (track == null) return null;
    try {
      final settings = track.getSettings();
      final rawWidth = settings['width'];
      final rawHeight = settings['height'];
      if (rawWidth is num && rawHeight is num) {
        final width = rawWidth.round();
        final height = rawHeight.round();
        if (width > 0 && height > 0) {
          return (width, height);
        }
      }
    } catch (_) {
      // Ignore platforms or fakes that do not expose track settings.
    }
    return null;
  }

  Future<void> _configureVideoSenderParameters({
    required RTCRtpSender videoSender,
    required ScreenShareResolutionPreset resolution,
    required ScreenShareFrameRatePreset frameRate,
    required ScreenShareDegradationPreference degradationPreference,
  }) async {
    try {
      var sourceWidth = _previewRenderer?.videoWidth ?? 0;
      var sourceHeight = _previewRenderer?.videoHeight ?? 0;
      if (sourceWidth > 0 && sourceHeight > 0) {
        _lastKnownSourceWidth = sourceWidth;
        _lastKnownSourceHeight = sourceHeight;
      } else {
        final fromTrack = _readVideoTrackDimensions(videoSender.track);
        if (fromTrack != null) {
          sourceWidth = fromTrack.$1;
          sourceHeight = fromTrack.$2;
          _lastKnownSourceWidth = sourceWidth;
          _lastKnownSourceHeight = sourceHeight;
        } else {
          sourceWidth = _lastKnownSourceWidth;
          sourceHeight = _lastKnownSourceHeight;
        }
      }
      final scaleResolutionDownBy = computeScaleResolutionDownBy(
        sourceWidth: sourceWidth,
        sourceHeight: sourceHeight,
        resolution: resolution,
      );

      final params = videoSender.parameters;
      params.degradationPreference =
          degradationPreference ==
              ScreenShareDegradationPreference.maintainFramerate
          ? RTCDegradationPreference.MAINTAIN_FRAMERATE
          : RTCDegradationPreference.MAINTAIN_RESOLUTION;

      final encodings = params.encodings;
      if (encodings == null || encodings.isEmpty) {
        params.encodings = [
          RTCRtpEncoding(
            active: true,
            maxBitrate: resolution.maxBitrateBps,
            maxFramerate: frameRate.fps,
            scaleResolutionDownBy: scaleResolutionDownBy,
          ),
        ];
      } else {
        for (final encoding in encodings) {
          encoding.maxBitrate = resolution.maxBitrateBps;
          encoding.maxFramerate = frameRate.fps;
          encoding.scaleResolutionDownBy = scaleResolutionDownBy;
        }
      }
      await videoSender.setParameters(params);
    } catch (e) {
      // Ignore platforms where sender.parameters is not mutable prior to negotiation.
      _logIgnoredPublisherError('set_sender_parameters', e);
    }
  }

  Future<void> _sendLocalViewerCandidate({
    required int currentGeneration,
    required _ViewerPeerSession viewerSession,
    required RTCIceCandidate candidate,
  }) async {
    if (!_isViewerSessionValid(
      currentGeneration,
      viewerSession.viewerClid,
      viewerSession.peerGeneration,
    )) {
      return;
    }
    final candidateSdp = candidate.candidate;
    if (candidateSdp == null || candidateSdp.isEmpty) return;
    logInfo(
      'Sending iceCandidate for viewer ${viewerSession.viewerClid} '
      '(mid=${candidate.sdpMid ?? '-'}, mLine=${candidate.sdpMLineIndex ?? '-'})',
      target: 'stream',
    );
    try {
      await ref
          .read(coreSessionProvider)
          .sendPublisherIceCandidate(
            viewerClid: viewerSession.viewerClid,
            sdp: candidateSdp,
            mid: candidate.sdpMid,
            mLine: candidate.sdpMLineIndex,
          );
    } catch (e) {
      logWarn(
        'Failed to send iceCandidate for viewer ${viewerSession.viewerClid}',
        target: 'stream',
        error: e,
      );
    }
  }

  Future<void> _flushPendingLocalViewerCandidates({
    required int currentGeneration,
    required _ViewerPeerSession viewerSession,
  }) async {
    if (viewerSession.pendingLocalCandidates.isEmpty) return;
    final pending = List<RTCIceCandidate>.of(
      viewerSession.pendingLocalCandidates,
    );
    viewerSession.pendingLocalCandidates.clear();
    for (final candidate in pending) {
      if (!_isViewerSessionValid(
        currentGeneration,
        viewerSession.viewerClid,
        viewerSession.peerGeneration,
      )) {
        return;
      }
      await _sendLocalViewerCandidate(
        currentGeneration: currentGeneration,
        viewerSession: viewerSession,
        candidate: candidate,
      );
    }
  }

  Future<void> _flushPendingViewerCandidates({
    required int currentGeneration,
    required _ViewerPeerSession viewerSession,
  }) async {
    final peer = viewerSession.peer;
    if (peer == null || viewerSession.pendingRemoteCandidates.isEmpty) return;
    final pending = List<RTCIceCandidate>.of(
      viewerSession.pendingRemoteCandidates,
    );
    viewerSession.pendingRemoteCandidates.clear();
    for (final candidate in pending) {
      if (!_isViewerSessionValid(
        currentGeneration,
        viewerSession.viewerClid,
        viewerSession.peerGeneration,
      )) {
        return;
      }
      try {
        await peer.addCandidate(candidate);
      } catch (e) {
        logWarn(
          'Failed to apply queued remote iceCandidate for viewer ${viewerSession.viewerClid}',
          target: 'stream',
          error: e,
        );
      }
    }
  }

  void _armViewerNegotiationTimer({
    required int currentGeneration,
    required _ViewerPeerSession viewerSession,
  }) {
    _clearViewerNegotiationTimer(viewerSession);
    viewerSession.negotiationTimer = Timer(defaultStreamNegotiationTimeout, () {
      if (!_isViewerSessionValid(
        currentGeneration,
        viewerSession.viewerClid,
        viewerSession.peerGeneration,
      )) {
        return;
      }
      unawaited(
        _failViewerSession(
          viewerSession.viewerClid,
          reason: _ViewerFailureReason.answerTimeout,
        ),
      );
    });
  }

  /// Ends a viewer session that never reached `connected`, logs the reason, and
  /// releases the viewer on the server so the official client stops waiting on a
  /// stream that will not arrive.
  Future<void> _failViewerSession(
    int viewerClid, {
    required _ViewerFailureReason reason,
  }) async {
    final session = _viewerSessions[viewerClid];
    if (session == null || session.failureReported) return;
    session.failureReported = true;
    logWarn(
      'viewer $viewerClid negotiation failed: ${reason.name}',
      target: 'stream',
    );
    await _closeViewerSession(viewerClid);
    try {
      await ref
          .read(coreSessionProvider)
          .kickStreamViewer(viewerClid: viewerClid);
    } catch (e) {
      // The viewer may already have left or the stream may be stopping.
      _logIgnoredPublisherError('kick_stream_viewer', e);
    }
  }

  void _clearViewerNegotiationTimer(_ViewerPeerSession viewerSession) {
    viewerSession.negotiationTimer?.cancel();
    viewerSession.negotiationTimer = null;
  }

  void _syncViewerIds() {
    if (!ref.mounted) return;
    final activeIds = Set<int>.unmodifiable(_viewerSessions.keys);
    final remainingKicking = state.kickingViewerIds.intersection(activeIds);
    state = state.copyWith(
      viewerIds: activeIds,
      kickingViewerIds: Set<int>.unmodifiable(remainingKicking),
    );
  }

  /// Removes a viewer from the active screen share with per-viewer debounce.
  Future<bool> kickViewer(int viewerClid) async {
    if (!state.isActive ||
        !state.viewerIds.contains(viewerClid) ||
        state.kickingViewerIds.contains(viewerClid)) {
      return false;
    }
    state = state.copyWith(
      kickingViewerIds: Set<int>.unmodifiable({
        ...state.kickingViewerIds,
        viewerClid,
      }),
    );
    try {
      await ref
          .read(coreSessionProvider)
          .kickStreamViewer(viewerClid: viewerClid);
      if (!ref.mounted) return false;
      await _closeViewerSession(viewerClid);
      return true;
    } on CoreError catch (error) {
      if (ref.mounted) {
        ref
            .read(noticeCenterProvider.notifier)
            .show(describeCoreError(error, ref.read(appLocalizationsProvider)));
      }
      return false;
    } catch (error) {
      logWarn(
        'Failed to kick screen-share viewer $viewerClid',
        target: 'stream',
        error: error,
      );
      return false;
    } finally {
      if (ref.mounted && state.kickingViewerIds.contains(viewerClid)) {
        final next = {...state.kickingViewerIds}..remove(viewerClid);
        state = state.copyWith(kickingViewerIds: Set<int>.unmodifiable(next));
      }
    }
  }

  Future<void> _closeViewerSession(int viewerClid) async {
    final session = _viewerSessions.remove(viewerClid);
    if (session == null) return;
    _clearViewerNegotiationTimer(session);
    session.pendingLocalCandidates.clear();
    session.pendingRemoteCandidates.clear();
    _syncViewerIds();

    final peer = session.peer;
    session.peer = null;
    if (peer != null) {
      await _safeDisposePeer(peer);
    }
  }

  Future<void> _safeDisposePeer(RTCPeerConnection peer) async {
    peer.onIceCandidate = null;
    peer.onTrack = null;
    peer.onAddStream = null;
    peer.onConnectionState = null;
    peer.onIceConnectionState = null;
    // Upstream flutter_webrtc C++ erases `peerconnections_` on `close()` and
    // looks it up before erasing `peerconnection_observers_` in `dispose()`.
    // Disposing first then closing clears both maps cleanly across Windows,
    // Linux, macOS, and Android.
    try {
      await peer.dispose();
    } catch (e) {
      _logIgnoredPublisherError('dispose_peer', e);
    }
    try {
      await peer.close();
    } catch (e) {
      _logIgnoredPublisherError('close_peer', e);
    }
  }

  Future<void> _disposeMediaStream(MediaStream stream) async {
    try {
      for (final track in stream.getTracks()) {
        track.onEnded = null;
        try {
          await track.stop();
        } catch (e) {
          _logIgnoredPublisherError('stop_track', e);
        }
      }
    } catch (e) {
      _logIgnoredPublisherError('stop_stream_tracks', e);
    }
    try {
      await stream.dispose();
    } catch (e) {
      _logIgnoredPublisherError('dispose_stream', e);
    }
  }

  Future<void> _downgradeAndroidMediaProjection() async {
    final handler = _androidMediaProjectionHandler;
    _androidMediaProjectionUpgraded = false;
    _androidMediaProjectionHandler = null;
    if (handler == null) {
      return;
    }
    await _invokeAndroidMediaProjectionDowngrade(handler);
  }

  Future<void> _invokeAndroidMediaProjectionDowngrade(
    Future<bool> Function(bool active) handler,
  ) async {
    try {
      await handler(false);
    } catch (error) {
      logWarn(
        'Failed to downgrade Android media projection foreground service',
        target: 'stream',
        error: error,
      );
    }
  }

  Future<void> _disposeAllResources({bool updateState = true}) async {
    _generation++;
    final shouldDowngradeMediaProjection = _androidMediaProjectionUpgraded;
    final projectionHandler = _androidMediaProjectionHandler;
    _androidMediaProjectionUpgraded = false;
    _androidMediaProjectionHandler = null;
    final activeBindings = _activeBindings;
    final hostAudioTrackId = _hostAudioTrackId;
    _activeBindings = null;
    _hostAudioTrackId = null;
    activeBindings?.setHostScreenAudioEndedHandler(null);
    final sessions = _viewerSessions.values.toList(growable: false);
    _viewerSessions.clear();
    for (final session in sessions) {
      _clearViewerNegotiationTimer(session);
      session.pendingLocalCandidates.clear();
      session.pendingRemoteCandidates.clear();
    }

    final localStream = _localStream;
    final previewRenderer = _previewRenderer;
    _localStream = null;
    _previewRenderer = null;
    _lastKnownSourceWidth = 0;
    _lastKnownSourceHeight = 0;

    if (updateState && ref.mounted) {
      state = const StreamPublisherState();
    }

    for (final session in sessions) {
      final peer = session.peer;
      session.peer = null;
      if (peer != null) {
        await _safeDisposePeer(peer);
      }
    }

    if (previewRenderer != null) {
      previewRenderer.onResize = null;
      try {
        previewRenderer.srcObject = null;
      } catch (e) {
        _logIgnoredPublisherError('detach_preview_renderer', e);
      }
      try {
        await previewRenderer.dispose();
      } catch (e) {
        _logIgnoredPublisherError('dispose_preview_renderer', e);
      }
    }

    if (hostAudioTrackId != null && activeBindings != null) {
      await _stopHostAudioCaptureQuietly(
        activeBindings,
        trackId: hostAudioTrackId,
      );
    }

    if (localStream != null) {
      await _disposeMediaStream(localStream);
    }

    if (shouldDowngradeMediaProjection &&
        projectionHandler != null &&
        updateState &&
        ref.mounted) {
      await _invokeAndroidMediaProjectionDowngrade(projectionHandler);
    }
  }
}
