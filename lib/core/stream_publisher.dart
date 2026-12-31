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
import 'stream_quality_stats.dart';
import 'webrtc_bindings.dart';
import 'webrtc_sdp.dart';

export 'platform/screen_audio_channel.dart' show ScreenAudioCapabilities;

part 'stream_publisher_peers.dart';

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
  if (sourceWidth <= targetWidth && sourceHeight <= targetHeight) {
    return 1.0;
  }
  final widthRatio = sourceWidth / targetWidth;
  final heightRatio = sourceHeight / targetHeight;
  final scale = widthRatio > heightRatio ? widthRatio : heightRatio;
  return scale > 1.0 ? scale : 1.0;
}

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

void _logNativeCapturePipeline(MediaStreamTrack track, SourceType sourceType) {
  Map<String, dynamic> settings;
  try {
    settings = track.getSettings();
  } catch (e) {
    _logIgnoredPublisherError('read_video_track_settings', e);
    return;
  }
  final capturePath = settings['hdrCapturePath'];
  if (capturePath is! String || capturePath.isEmpty) {
    return;
  }
  final fields = <String, dynamic>{
    'source_type': sourceType == SourceType.Window ? 'window' : 'screen',
    'capture_path': capturePath,
  };
  final colorSpace = settings['hdrColorSpace'];
  if (colorSpace is num) {
    fields['color_space'] = colorSpace.toInt();
  }
  final sdrWhiteLevel = settings['hdrSdrWhiteLevel'];
  if (sdrWhiteLevel is num && sdrWhiteLevel > 0) {
    fields['sdr_white_level'] = sdrWhiteLevel.toInt();
  }
  final borderless = settings['hdrBorderless'];
  if (borderless is bool) {
    fields['borderless'] = borderless;
  }
  final reason = settings['hdrCaptureReason'];
  if (reason is String && reason.isNotEmpty) {
    fields['reason'] = reason;
  }
  final error = settings['hdrCaptureError'];
  final hasError = error is String && error.isNotEmpty;
  if (hasError) {
    fields['error'] = error;
  }
  if (capturePath == 'default_fallback' ||
      capturePath == 'default_probe_failed' ||
      hasError) {
    logWarn(
      'Screen capture HDR pipeline degraded or fell back',
      target: 'stream',
      fields: fields,
    );
  } else {
    logInfo(
      'Screen capture pipeline selected',
      target: 'stream',
      fields: fields,
    );
  }
}

/// Manages local desktop media capture and 1-to-N viewer `RTCPeerConnection`s
/// for TS6 screen sharing.

abstract class _StreamPublisherControllerBase
    extends Notifier<StreamPublisherState> {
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

  bool get _hasKnownSourceDimensions =>
      _lastKnownSourceWidth > 0 && _lastKnownSourceHeight > 0;

  bool _isCurrentGeneration(int generation) => _generation == generation;
}

class StreamPublisherController extends _StreamPublisherControllerBase
    with _StreamPublisherPeersMixin {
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
    // Desktop and Android flutter_webrtc getDisplayMedia tracks do not populate
    // getSettings() width/height. Attach the local renderer briefly until the
    // first frame reports real capture dimensions so sender downscaling (and
    // H.264 Level 4.1 compliance on Retina displays) works while collapsed.
    final needsDimensionProbe = !_hasKnownSourceDimensions;
    final shouldAttach =
        state.isActive &&
        !_backgroundPreviewSuspended &&
        _localStream != null &&
        (state.isPreviewExpanded || needsDimensionProbe);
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
      if (needsDimensionProbe &&
          renderer.videoWidth > 0 &&
          renderer.videoHeight > 0) {
        _lastKnownSourceWidth = renderer.videoWidth;
        _lastKnownSourceHeight = renderer.videoHeight;
        if (!state.isPreviewExpanded || _backgroundPreviewSuspended) {
          try {
            renderer.srcObject = null;
          } catch (e) {
            _logIgnoredPublisherError('detach_preview_renderer', e);
          }
        }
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
      _logNativeCapturePipeline(videoTrack, effectiveSourceType);
      final trackDimensions = _readVideoTrackDimensions(videoTrack);
      if (trackDimensions != null) {
        _lastKnownSourceWidth = trackDimensions.$1;
        _lastKnownSourceHeight = trackDimensions.$2;
      }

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
          final wasProbing = !_hasKnownSourceDimensions;
          _lastKnownSourceWidth = width;
          _lastKnownSourceHeight = height;
          if (wasProbing) {
            logDebug(
              'Probed screen share source dimensions',
              target: 'stream',
              fields: <String, dynamic>{'width': width, 'height': height},
            );
          }
          _syncPreviewTexture();
        }
        unawaited(_reapplyAllViewerVideoSenderParameters(currentGeneration));
      };

      state = state.copyWith(
        hasAudio: hasAudioTrack,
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
        if (e is CoreError_ScreenShareUnsupported) {
          logWarn(
            'Screen share rejected: server does not support screen sharing',
            target: 'stream',
            fields: <String, dynamic>{'code': 'screen_share_unsupported'},
          );
        } else {
          logError(
            'Screen share start failed',
            target: 'stream',
            error: e,
            stackTrace: st,
          );
        }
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
      _clearViewerDiagnosticsTimer(session);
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
