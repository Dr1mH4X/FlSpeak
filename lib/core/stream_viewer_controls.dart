part of 'stream_viewer.dart';

mixin _StreamViewerControlsMixin on _StreamViewerControllerBase {
  /// Suspends or resumes native video frame rendering while keeping the WebRTC
  /// connection and remote audio playback alive during background deep sleep.
  void setBackgroundVideoSuspended(bool suspended) {
    if (_backgroundVideoSuspended == suspended) return;
    _backgroundVideoSuspended = suspended;
    _syncQualityStatsPolling();
    final renderer = _renderer;
    if (renderer == null || !_rendererInitialized || kIsWeb) return;
    if (suspended) {
      if (renderer.srcObject != null) {
        try {
          renderer.srcObject = null;
        } catch (e) {
          // Ignore if native renderer was already detached or disposed.
          _logIgnoredViewerError('detach_renderer', e);
        }
      }
      return;
    }
    final stream = _remoteVideoStream;
    if (stream != null && renderer.srcObject?.id != stream.id) {
      try {
        renderer.srcObject = stream;
      } catch (e) {
        // Ignore if native renderer cannot reattach during teardown.
        _logIgnoredViewerError('reattach_renderer', e);
      }
    }
  }

  /// Toggles remote stream audio mute, restoring the previous non-zero volume.
  Future<void> toggleMute() async {
    await setMuted(!state.isMuted);
  }

  /// Alias for [toggleMute] preserved for existing UI callers.
  Future<void> toggleMuted() => toggleMute();

  /// Sets remote stream audio mute state, preserving the last non-zero volume.
  Future<void> setMuted(bool muted) async {
    if (muted) {
      await setVolume(0.0);
    } else {
      await setVolume(_lastNonZeroVolume > 0.0 ? _lastNonZeroVolume : 1.0);
    }
  }

  /// Sets remote stream playback volume in `[0.0, 1.0]`.
  Future<void> setVolume(double volume) async {
    final normalized = volume.isNaN ? 0.0 : volume.clamp(0.0, 1.0).toDouble();
    if (normalized > 0.0) {
      _lastNonZeroVolume = normalized;
    }
    if (state.volume == normalized && !_syncingVolume && !_volumeSyncDirty) {
      return;
    }
    state = state.copyWith(volume: normalized);
    await _syncRemoteAudioVolume();
  }

  @override
  Future<void> _syncRemoteAudioVolume() {
    _volumeSyncDirty = true;
    final inFlight = _volumeSyncFuture;
    if (_syncingVolume && inFlight != null) {
      return inFlight;
    }
    final future = _drainRemoteAudioVolume();
    _volumeSyncFuture = future;
    return future;
  }

  Future<void> _drainRemoteAudioVolume() async {
    _syncingVolume = true;
    try {
      while (_volumeSyncDirty && ref.mounted) {
        _volumeSyncDirty = false;
        final targetVolume = state.volume;
        final generation = _generation;
        final tracks = List<MediaStreamTrack>.of(_remoteAudioTracks);
        if (tracks.isEmpty) {
          continue;
        }
        final bindings = ref.read(webRtcBindingsProvider);
        for (final track in tracks) {
          if (!ref.mounted || _generation != generation || _volumeSyncDirty) {
            break;
          }
          try {
            track.enabled = targetVolume > 0.0;
          } catch (e) {
            _logIgnoredViewerError('toggle_remote_audio_track', e);
          }
          try {
            await bindings.setTrackVolume(targetVolume, track);
          } catch (e) {
            _logIgnoredViewerError('set_remote_audio_volume', e);
          }
        }
      }
    } finally {
      _syncingVolume = false;
      _volumeSyncFuture = null;
    }
  }

  /// Toggles whether the viewer stage fills the current application window
  /// without entering OS screen fullscreen.
  Future<void> toggleWindowFullScreen() async {
    await setFullScreenMode(
      state.isWindowFullScreen
          ? StreamFullScreenMode.none
          : StreamFullScreenMode.window,
    );
  }

  /// Toggles whether the viewer stage occupies OS screen fullscreen.
  Future<void> toggleSystemFullScreen() async {
    await setFullScreenMode(
      state.isSystemFullScreen
          ? StreamFullScreenMode.none
          : StreamFullScreenMode.screen,
    );
  }

  /// Toggles whether the viewer stage occupies fullscreen presentation.
  Future<void> toggleFullScreen() async {
    await setFullScreen(!state.isFullScreen);
  }

  /// Enters or exits OS screen fullscreen for the active stream viewer.
  Future<void> setFullScreen(bool fullScreen) async {
    await setFullScreenMode(
      fullScreen ? StreamFullScreenMode.screen : StreamFullScreenMode.none,
    );
  }

  /// Sets the fullscreen presentation mode for the active stream viewer.
  Future<void> setFullScreenMode(StreamFullScreenMode mode) async {
    final previous = state.fullScreenMode;
    if (previous == mode) return;
    if (mode != StreamFullScreenMode.none && !state.isActive) return;

    final seq = ++_fullScreenTransitionSeq;
    if (mode == StreamFullScreenMode.screen) {
      final shouldEnterNativeWindow = !WindowChrome.fullScreen.value;
      _windowWasFullScreenBeforeStream = !shouldEnterNativeWindow;
      state = state.copyWith(fullScreenMode: StreamFullScreenMode.screen);
      await _syncAndroidSystemUi();
      if (_fullScreenTransitionSeq != seq || !ref.mounted) {
        return;
      }
      if (shouldEnterNativeWindow) {
        await _setNativeWindowFullScreen(true);
        if (_fullScreenTransitionSeq != seq &&
            ref.mounted &&
            state.fullScreenMode != StreamFullScreenMode.screen &&
            !_windowWasFullScreenBeforeStream &&
            WindowChrome.fullScreen.value) {
          await _setNativeWindowFullScreen(false);
        }
      }
      return;
    }

    final shouldExitNativeWindow =
        previous == StreamFullScreenMode.screen &&
        !_windowWasFullScreenBeforeStream;
    _windowWasFullScreenBeforeStream = false;
    state = state.copyWith(fullScreenMode: mode);
    await _syncAndroidSystemUi();
    if (_fullScreenTransitionSeq != seq || !ref.mounted) {
      return;
    }
    if (shouldExitNativeWindow && WindowChrome.fullScreen.value) {
      await _setNativeWindowFullScreen(false);
    }
  }

  /// Toggles visibility of the live stream quality stats HUD across embedded
  /// and fullscreen views.
  void toggleQualityOverlay() {
    setQualityOverlayVisible(!state.showQualityOverlay);
  }

  /// Sets visibility of the live stream quality stats HUD and starts/stops
  /// 1 Hz `getStats()` polling accordingly.
  void setQualityOverlayVisible(bool visible) {
    final effective = visible && state.isActive;
    if (state.showQualityOverlay == effective) {
      _syncQualityStatsPolling();
      return;
    }
    state = state.copyWith(showQualityOverlay: effective);
    _syncQualityStatsPolling();
  }

  /// Pauses quality stats polling when the video surface's `TickerMode` is off.
  void setQualityOverlayTickerEnabled(bool enabled) {
    if (_qualityOverlayTickerEnabled == enabled) return;
    _qualityOverlayTickerEnabled = enabled;
    _syncQualityStatsPolling();
  }

  @override
  void _syncQualityStatsPolling() {
    final shouldPoll =
        ref.mounted &&
        state.isActive &&
        state.showQualityOverlay &&
        !_backgroundVideoSuspended &&
        _qualityOverlayTickerEnabled &&
        _peer != null;
    if (!shouldPoll) {
      _qualityStatsTimer?.cancel();
      _qualityStatsTimer = null;
      if (!state.showQualityOverlay || !state.isActive) {
        _lastVideoStatsSample = null;
        if (ref.mounted) {
          ref.read(streamQualityStatsProvider.notifier).clear();
        }
      }
      return;
    }
    if (_qualityStatsTimer != null) return;
    final pollGeneration = _generation;
    unawaited(_pollQualityStats(pollGeneration));
    _qualityStatsTimer = Timer.periodic(
      const Duration(seconds: 1),
      (_) => unawaited(_pollQualityStats(pollGeneration)),
    );
  }

  Future<void> _pollQualityStats(int generation) async {
    if (_qualityStatsSampling ||
        !_isCurrentGeneration(generation) ||
        !ref.mounted ||
        !state.showQualityOverlay ||
        _backgroundVideoSuspended ||
        !_qualityOverlayTickerEnabled) {
      return;
    }
    final peer = _peer;
    if (peer == null) return;
    _qualityStatsSampling = true;
    try {
      final reports = await peer.getStats();
      if (!_isCurrentGeneration(generation) ||
          !ref.mounted ||
          !state.showQualityOverlay) {
        return;
      }
      final parsed = parseInboundVideoStats(
        reports,
        previous: _lastVideoStatsSample,
        fallbackWidth: _renderer?.videoWidth,
        fallbackHeight: _renderer?.videoHeight,
      );
      _lastVideoStatsSample = parsed.sample;
      ref.read(streamQualityStatsProvider.notifier).update(parsed.stats);
    } catch (e) {
      // Ignore transient getStats errors during renegotiation or teardown.
      _logIgnoredViewerError('get_stats', e);
    } finally {
      _qualityStatsSampling = false;
    }
  }
}
