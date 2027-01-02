import 'dart:async';

import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import 'logging/logger.dart';
import 'platform/android_app_lifecycle.dart';
import 'platform/desktop_window.dart';
import 'power_mode.dart';
import 'preferences.dart';
import 'providers.dart';
import 'stream_quality_stats.dart';
import 'webrtc_bindings.dart';
import 'webrtc_sdp.dart';

export 'platform/screen_audio_channel.dart' show ScreenAudioCapabilities;
export 'stream_quality_stats.dart';
export 'webrtc_bindings.dart';
export 'webrtc_sdp.dart';

part 'stream_viewer_android.dart';
part 'stream_viewer_controls.dart';
part 'stream_viewer_webrtc.dart';

/// Reason why a screen share viewing session ended or failed.
enum StreamEndNotice { stopped, rejected, removed, negotiationFailed }

/// Fullscreen presentation mode for the screen-share viewer.
enum StreamFullScreenMode {
  /// Embedded inside the channel stream banner.
  none,

  /// Fills the current application window without changing OS window state.
  window,

  /// Fills the application window and enters OS fullscreen or Android immersive mode.
  screen,
}

/// Immutable state for the screen-share viewer.
@immutable
class StreamViewerState {
  const StreamViewerState({
    this.streamId,
    this.sourceClientId,
    this.renderer,
    this.isConnecting = false,
    this.hasVideo = false,
    this.volume = 1.0,
    StreamFullScreenMode? fullScreenMode,
    bool isFullScreen = false,
    this.showQualityOverlay = false,
    this.endNotice,
  }) : fullScreenMode =
           fullScreenMode ??
           (isFullScreen
               ? StreamFullScreenMode.screen
               : StreamFullScreenMode.none);

  final String? streamId;
  final int? sourceClientId;
  final RTCVideoRenderer? renderer;
  final bool isConnecting;
  final bool hasVideo;
  final double volume;
  final StreamFullScreenMode fullScreenMode;
  final bool showQualityOverlay;
  final StreamEndNotice? endNotice;

  bool get isActive => streamId != null;

  bool get isMuted => volume <= 0.0;

  bool get isFullScreen => fullScreenMode != StreamFullScreenMode.none;

  bool get isWindowFullScreen => fullScreenMode == StreamFullScreenMode.window;

  bool get isSystemFullScreen => fullScreenMode == StreamFullScreenMode.screen;

  StreamViewerState copyWith({
    String? streamId,
    bool clearStreamId = false,
    int? sourceClientId,
    bool clearSourceClientId = false,
    RTCVideoRenderer? renderer,
    bool clearRenderer = false,
    bool? isConnecting,
    bool? hasVideo,
    double? volume,
    StreamFullScreenMode? fullScreenMode,
    bool? isFullScreen,
    bool? showQualityOverlay,
    StreamEndNotice? endNotice,
    bool clearEndNotice = false,
  }) {
    final nextFullScreenMode =
        fullScreenMode ??
        (isFullScreen == null
            ? this.fullScreenMode
            : (isFullScreen
                  ? StreamFullScreenMode.screen
                  : StreamFullScreenMode.none));
    return StreamViewerState(
      streamId: clearStreamId ? null : (streamId ?? this.streamId),
      sourceClientId: clearSourceClientId
          ? null
          : (sourceClientId ?? this.sourceClientId),
      renderer: clearRenderer ? null : (renderer ?? this.renderer),
      isConnecting: isConnecting ?? this.isConnecting,
      hasVideo: hasVideo ?? this.hasVideo,
      volume: volume ?? this.volume,
      fullScreenMode: nextFullScreenMode,
      showQualityOverlay: showQualityOverlay ?? this.showQualityOverlay,
      endNotice: clearEndNotice ? null : (endNotice ?? this.endNotice),
    );
  }
}

final streamViewerProvider =
    NotifierProvider<StreamViewerController, StreamViewerState>(
      StreamViewerController.new,
    );

/// Records a benign, intentionally ignored viewer failure at debug level.
void _logIgnoredViewerError(String operation, Object error) {
  logDebug(
    'Ignored stream viewer error',
    target: 'stream',
    fields: <String, dynamic>{'operation': operation},
    error: error,
  );
}

abstract class _StreamViewerControllerBase extends Notifier<StreamViewerState> {
  RTCPeerConnection? _peer;
  RTCVideoRenderer? _renderer;
  MediaStream? _remoteVideoStream;
  MediaStream? _fallbackStream;
  final List<RTCIceCandidate> _pendingLocalCandidates = [];
  final List<RTCIceCandidate> _pendingRemoteCandidates = [];
  final List<MediaStreamTrack> _remoteAudioTracks = [];
  Timer? _negotiationTimer;
  Timer? _diagnosticsTimer;
  Stopwatch? _diagnosticsClock;
  WebRtcDiagnosticsSample? _diagnosticsSample;
  Timer? _qualityStatsTimer;
  InboundVideoSample? _lastVideoStatsSample;
  bool _qualityStatsSampling = false;
  bool _qualityOverlayTickerEnabled = true;
  bool _rendererInitialized = false;
  bool _backgroundVideoSuspended = false;
  bool _remoteDescriptionSet = false;
  bool _answerSent = false;
  bool _windowWasFullScreenBeforeStream = false;
  int _windowFullScreenMutationDepth = 0;
  int _fullScreenTransitionSeq = 0;
  bool get _changingWindowFullScreen => _windowFullScreenMutationDepth > 0;
  int _videoSurfaceCount = 0;
  bool _isForeground = true;
  bool _keepScreenOn = false;
  bool _androidImmersiveActive = false;
  bool _syncingAndroidSystemUi = false;
  bool? _desiredAndroidImmersive;
  Future<void>? _androidSystemUiFuture;
  late AndroidAppLifecycleGateway _androidAppLifecycle;
  double _lastNonZeroVolume = 1.0;
  int _generation = 0;
  bool _syncingVolume = false;
  bool _volumeSyncDirty = false;
  Future<void>? _volumeSyncFuture;

  @visibleForTesting
  bool get isQualityStatsPollingActive => _qualityStatsTimer != null;

  bool _isCurrentGeneration(int generation) => _generation == generation;

  Future<void> _setNativeWindowFullScreen(bool value) async {
    _windowFullScreenMutationDepth++;
    try {
      await WindowChrome.setFullScreen(value);
    } finally {
      _windowFullScreenMutationDepth--;
    }
  }

  void _syncQualityStatsPolling();
  Future<void> _syncRemoteAudioVolume();
  void _syncKeepScreenOn();
  Future<void> _syncAndroidSystemUi();
  Future<void> closeSession({StreamEndNotice? endNotice});
}

class StreamViewerController extends _StreamViewerControllerBase
    with
        _StreamViewerAndroidMixin,
        _StreamViewerControlsMixin,
        _StreamViewerWebRtcMixin {
  @override
  StreamViewerState build() {
    _androidAppLifecycle = ref.read(androidAppLifecycleProvider);
    final initialPowerMode = ref.read(appPowerModeProvider);
    _isForeground = initialPowerMode == AppPowerMode.foreground;
    _backgroundVideoSuspended = initialPowerMode == AppPowerMode.deepSleep;
    ref.listen<AppPowerMode>(appPowerModeProvider, (previous, next) {
      _isForeground = next == AppPowerMode.foreground;
      setBackgroundVideoSuspended(next == AppPowerMode.deepSleep);
      _syncKeepScreenOn();
    });

    void handleWindowFullScreenChanged() {
      if (_changingWindowFullScreen || !ref.mounted) return;
      if (!WindowChrome.fullScreen.value &&
          state.fullScreenMode == StreamFullScreenMode.screen) {
        _fullScreenTransitionSeq++;
        _windowWasFullScreenBeforeStream = false;
        state = state.copyWith(fullScreenMode: StreamFullScreenMode.none);
        unawaited(_syncAndroidSystemUi());
      }
    }

    WindowChrome.fullScreen.addListener(handleWindowFullScreenChanged);
    ref.onDispose(() {
      WindowChrome.fullScreen.removeListener(handleWindowFullScreenChanged);
      _applyKeepScreenOn(false);
      if (_androidImmersiveActive || _syncingAndroidSystemUi) {
        unawaited(_syncAndroidSystemUi(forceRestore: true));
      }
      unawaited(_disposeResources(updateState: false));
    });
    return const StreamViewerState();
  }

  /// Prepares the viewer state when the user clicks to watch a stream (`JoinStream`).
  Future<void> prepareWatch({
    required String streamId,
    required int sourceClientId,
  }) async {
    logInfo(
      'Preparing to watch stream',
      target: 'stream',
      fields: <String, dynamic>{
        'stream_id': streamId,
        'source_client_id': sourceClientId,
      },
    );
    final currentGeneration = ++_generation;
    await _disposeResources(bumpGeneration: false);
    if (!_isCurrentGeneration(currentGeneration) || !ref.mounted) return;
    state = StreamViewerState(
      streamId: streamId,
      sourceClientId: sourceClientId,
      isConnecting: true,
      volume: state.volume,
      fullScreenMode: state.fullScreenMode,
    );
    _syncKeepScreenOn();
  }

  /// Synchronizes viewer state with `CoreEvent_Streams` updates.
  Future<void> syncStreams({
    required List<StreamView> streams,
    required String? watchingStreamId,
  }) async {
    final currentId = state.streamId;
    if (currentId == null) {
      if (watchingStreamId != null) {
        StreamView? target;
        for (final stream in streams) {
          if (stream.id == watchingStreamId) {
            target = stream;
            break;
          }
        }
        if (target != null) {
          state = state.copyWith(
            streamId: target.id,
            sourceClientId: target.clientId,
            isConnecting: _peer == null,
            clearEndNotice: true,
          );
          _syncKeepScreenOn();
        }
      }
      return;
    }

    final stillExists = streams.any((s) => s.id == currentId);
    if (!stillExists ||
        (watchingStreamId != null && watchingStreamId != currentId)) {
      await closeSession();
    }
  }

  /// optionally surfacing a status notice.
  Future<void> handleStreamEnded({
    required String streamId,
    required StreamEndReason reason,
  }) async {
    if (state.streamId != null && state.streamId != streamId) {
      return;
    }

    logInfo(
      'Stream ended',
      target: 'stream',
      fields: <String, dynamic>{'stream_id': streamId, 'reason': reason.name},
    );

    final notice = switch (reason) {
      StreamEndReason.sourceStopped => StreamEndNotice.stopped,
      StreamEndReason.rejected => StreamEndNotice.rejected,
      StreamEndReason.removed => StreamEndNotice.removed,
      StreamEndReason.sourceLeft ||
      StreamEndReason.sourceMoved ||
      StreamEndReason.selfMoved ||
      StreamEndReason.disconnected ||
      StreamEndReason.left => null,
    };

    await closeSession(endNotice: notice);
  }

  /// Clears any transient stream end notice.
  void clearEndNotice() {
    if (state.endNotice == null) return;
    state = state.copyWith(clearEndNotice: true);
  }

  /// Destroys the active `RTCPeerConnection` and `RTCVideoRenderer` immediately.
  @override
  Future<void> closeSession({StreamEndNotice? endNotice}) async {
    if (state.streamId != null || _peer != null) {
      logInfo(
        'Closing viewer session',
        target: 'stream',
        fields: <String, dynamic>{
          'stream_id': state.streamId,
          'end_notice': endNotice?.name,
        },
      );
    }
    final closeGeneration = ++_generation;
    final fullScreenSeq = ++_fullScreenTransitionSeq;
    final preserveVolume = state.volume;
    final wasSystemFullScreen =
        state.fullScreenMode == StreamFullScreenMode.screen;
    final shouldExitNativeWindow =
        wasSystemFullScreen && !_windowWasFullScreenBeforeStream;
    _windowWasFullScreenBeforeStream = false;
    await _disposeResources(bumpGeneration: false);
    if (!_isCurrentGeneration(closeGeneration) || !ref.mounted) {
      return;
    }
    state = StreamViewerState(volume: preserveVolume, endNotice: endNotice);
    _syncKeepScreenOn();
    await _syncAndroidSystemUi();
    if (_fullScreenTransitionSeq != fullScreenSeq || !ref.mounted) {
      return;
    }
    if (shouldExitNativeWindow && WindowChrome.fullScreen.value) {
      await _setNativeWindowFullScreen(false);
    }
  }
}
