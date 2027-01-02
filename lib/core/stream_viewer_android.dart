part of 'stream_viewer.dart';

mixin _StreamViewerAndroidMixin on _StreamViewerControllerBase {
  void _applyKeepScreenOn(bool enabled) {
    if (_keepScreenOn == enabled) return;
    _keepScreenOn = enabled;
    unawaited(_androidAppLifecycle.setKeepScreenOn(enabled));
  }

  /// Registers a mounted viewer surface displaying the active screen share.
  void attachVideoSurface() {
    _videoSurfaceCount++;
    _syncKeepScreenOn();
  }

  /// Unregisters a disposed viewer surface and releases keep-screen-on
  /// immediately once no active viewer surface remains mounted.
  void detachVideoSurface() {
    if (_videoSurfaceCount > 0) {
      _videoSurfaceCount--;
    }
    _syncKeepScreenOn();
  }

  bool get _shouldKeepScreenOn =>
      isAndroidPlatform() &&
      ref.mounted &&
      state.isActive &&
      _videoSurfaceCount > 0 &&
      _isForeground;

  @override
  void _syncKeepScreenOn() {
    _applyKeepScreenOn(_shouldKeepScreenOn);
  }

  @override
  Future<void> _syncAndroidSystemUi({bool forceRestore = false}) {
    if (!isAndroidPlatform()) {
      return Future<void>.value();
    }
    final desiredImmersive =
        !forceRestore &&
        ref.mounted &&
        state.isActive &&
        state.isSystemFullScreen;
    if (!forceRestore &&
        !_syncingAndroidSystemUi &&
        desiredImmersive == _androidImmersiveActive) {
      return Future<void>.value();
    }
    _desiredAndroidImmersive = desiredImmersive;
    final inFlight = _androidSystemUiFuture;
    if (_syncingAndroidSystemUi && inFlight != null) {
      return inFlight;
    }
    final future = _drainAndroidSystemUi();
    _androidSystemUiFuture = future;
    return future;
  }

  Future<void> _drainAndroidSystemUi() async {
    _syncingAndroidSystemUi = true;
    try {
      while (true) {
        final target = _desiredAndroidImmersive;
        if (target == null || target == _androidImmersiveActive) {
          break;
        }
        _desiredAndroidImmersive = null;
        try {
          await _androidAppLifecycle.setImmersiveSystemUi(target);
          _androidImmersiveActive = target;
        } on PlatformException {
          // Stop draining so a persistent platform failure does not spin; the
          // gateway already logged the WARN and state stays unmutated for retry.
          break;
        }
      }
    } finally {
      _syncingAndroidSystemUi = false;
      _androidSystemUiFuture = null;
    }
  }
}
