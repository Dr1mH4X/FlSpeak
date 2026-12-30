part of '../providers.dart';

mixin _SessionAndroidBridgeMixin on _SessionControllerBase {
  void _syncAndroidSessionService(
    AndroidSessionServiceGateway service, {
    SessionView? view,
    bool? isSharingScreen,
    AppLocalizations? l10n,
  }) {
    unawaited(
      _syncAndroidSessionServiceAsync(
        service,
        view: view,
        isSharingScreen: isSharingScreen,
        l10n: l10n,
      ),
    );
  }

  Future<bool> _syncAndroidSessionServiceAsync(
    AndroidSessionServiceGateway service, {
    SessionView? view,
    bool? isSharingScreen,
    AppLocalizations? l10n,
  }) {
    if (!ref.mounted) return Future<bool>.value(false);
    final currentView = view ?? state;
    final shouldBeActive =
        currentView.connected ||
        (currentView.reconnecting && _androidSessionServiceActive);
    if (!shouldBeActive) {
      _stopAndroidSessionServiceIfNeeded(service);
      return Future<bool>.value(false);
    }

    final sharing =
        isSharingScreen ?? ref.read(streamPublisherProvider).isSharing;
    final AppLocalizations localizations =
        l10n ?? ref.read<AppLocalizations>(appLocalizationsProvider);
    final desired = buildAndroidSessionNotificationState(
      view: currentView,
      l10n: localizations,
      isSharingScreen: sharing,
      includeMediaProjection: _androidMediaProjectionActive,
    );
    if (desired == _lastAndroidNotificationState) {
      return _inFlightAndroidSync ??
          Future<bool>.value(_androidSessionServiceStarted);
    }
    _lastAndroidNotificationState = desired;
    _androidSessionServiceActive = true;
    final generation = ++_androidSessionServiceOpGen;
    final syncFuture = _applyAndroidSessionServiceSync(
      service,
      desired,
      generation,
    );
    _inFlightAndroidSync = syncFuture;
    syncFuture.whenComplete(() {
      if (identical(_inFlightAndroidSync, syncFuture)) {
        _inFlightAndroidSync = null;
      }
    });
    return syncFuture;
  }

  Future<bool> _applyAndroidSessionServiceSync(
    AndroidSessionServiceGateway service,
    AndroidSessionNotificationState desired,
    int generation,
  ) async {
    final ok = await service.syncSession(desired);
    if (!ref.mounted) {
      return false;
    }
    if (generation == _androidSessionServiceOpGen) {
      if (ok) {
        _androidSessionServiceStarted = true;
      } else {
        _lastAndroidNotificationState = null;
        if (!_androidSessionServiceStarted) {
          _androidSessionServiceActive = false;
        }
      }
    } else if (ok) {
      _androidSessionServiceStarted = true;
    }
    return ok;
  }

  void _stopAndroidSessionServiceIfNeeded(
    AndroidSessionServiceGateway service,
  ) {
    final hadState =
        _androidSessionServiceActive ||
        _androidMediaProjectionActive ||
        _lastAndroidNotificationState != null;
    _androidMediaProjectionActive = false;
    _inFlightAndroidSync = null;
    if (!hadState) {
      return;
    }
    _androidSessionServiceActive = false;
    _androidSessionServiceStarted = false;
    _lastAndroidNotificationState = null;
    _androidSessionServiceOpGen++;
    unawaited(service.stopSession());
  }

  /// 同步调整 Android 会话前台服务的 `mediaProjection` 类型位，并等待原生 `startForeground` 完成。
  @override
  Future<bool> setAndroidMediaProjectionActive(bool active) async {
    if (!ref.mounted) return false;
    final service = ref.read(androidSessionServiceProvider);
    if (!service.isSupported) return true;

    if (active) {
      if (!state.connected) return false;
      _androidMediaProjectionActive = true;
      final ok = await _syncAndroidSessionServiceAsync(service);
      if (!ref.mounted || !_androidMediaProjectionActive || !state.connected) {
        return false;
      }
      if (!ok) {
        _androidMediaProjectionActive = false;
        _lastAndroidNotificationState = null;
        return false;
      }
      return true;
    }

    if (!_androidMediaProjectionActive &&
        _lastAndroidNotificationState?.includeMediaProjection != true) {
      return true;
    }
    _androidMediaProjectionActive = false;
    if (!(state.connected ||
        (state.reconnecting && _androidSessionServiceActive))) {
      _stopAndroidSessionServiceIfNeeded(service);
      return true;
    }
    return _syncAndroidSessionServiceAsync(service, isSharingScreen: false);
  }

  void _handleAndroidSessionServiceAction(AndroidSessionServiceAction action) {
    if (!ref.mounted) return;
    switch (action) {
      case AndroidSessionServiceAction.toggleMute:
        if (state.connected) {
          unawaited(setMuted(!state.muted));
        }
      case AndroidSessionServiceAction.stopScreenShare:
        unawaited(stopScreenShare());
      case AndroidSessionServiceAction.disconnect:
        unawaited(disconnect());
    }
  }

  bool _shouldAndroidAudioRouteBeActive(SessionView currentView) =>
      currentView.connected ||
      currentView.testingMic ||
      (currentView.reconnecting &&
          (_androidSessionServiceActive || _androidAudioRouteActive));

  bool _isAndroidMicActive(SessionView currentView) =>
      (!currentView.muted && !currentView.deafened) || currentView.testingMic;

  void _syncAndroidAudioRouting(
    AndroidAudioRoutingController routing, {
    SessionView? view,
  }) {
    if (!ref.mounted || !routing.isSupported) return;
    final currentView = view ?? state;
    if (!_shouldAndroidAudioRouteBeActive(currentView)) {
      _resetAndroidAudioRoutingIfNeeded(routing);
      return;
    }

    final becameActive = !_androidAudioRouteActive;
    _androidAudioRouteActive = true;
    if (becameActive) {
      final generation = ++_androidAudioRouteOpGen;
      _androidAudioRoutePendingRefreshGen = generation;
      unawaited(
        _refreshAndroidAudioDevicesAndSync(routing, generation: generation),
      );
      return;
    }

    if (_androidAudioRoutePendingRefreshGen == _androidAudioRouteOpGen) {
      return;
    }

    unawaited(
      routing.syncRoute(
        sessionActive: true,
        outputDeviceId: _androidSelectedOutputDeviceId,
        inputDeviceId: _androidSelectedInputDeviceId,
        micActive: _isAndroidMicActive(currentView),
      ),
    );
  }

  Future<void> _refreshAndroidAudioDevicesAndSync(
    AndroidAudioRoutingController routing, {
    required int generation,
  }) async {
    try {
      final devices = await ref.read(coreSessionProvider).listAudioDevices();
      if (!ref.mounted || generation != _androidAudioRouteOpGen) {
        return;
      }
      _androidSelectedInputDeviceId = devices.currentInputId;
      _androidSelectedOutputDeviceId = devices.currentOutputId;
    } on CoreError {
      if (!ref.mounted || generation != _androidAudioRouteOpGen) {
        return;
      }
    } finally {
      if (_androidAudioRoutePendingRefreshGen == generation) {
        _androidAudioRoutePendingRefreshGen = null;
      }
    }

    if (!ref.mounted || generation != _androidAudioRouteOpGen) {
      return;
    }
    final currentView = state;
    if (!_shouldAndroidAudioRouteBeActive(currentView)) {
      _resetAndroidAudioRoutingIfNeeded(routing);
      return;
    }
    await routing.syncRoute(
      sessionActive: true,
      outputDeviceId: _androidSelectedOutputDeviceId,
      inputDeviceId: _androidSelectedInputDeviceId,
      micActive: _isAndroidMicActive(currentView),
    );
  }

  void _resetAndroidAudioRoutingIfNeeded(
    AndroidAudioRoutingController routing,
  ) {
    final hadActiveRoute =
        _androidAudioRouteActive || _androidAudioRoutePendingRefreshGen != null;
    _androidAudioRouteOpGen++;
    _androidAudioRoutePendingRefreshGen = null;
    if (!hadActiveRoute) {
      return;
    }
    _androidAudioRouteActive = false;
    unawaited(routing.resetRoute());
  }

  /// 设置页切换音频设备后立即同步 Android 系统路由与 `AudioManager.mode`。
  void notifyAndroidAudioDevicesChanged({
    String? inputDeviceId,
    String? outputDeviceId,
  }) {
    if (!ref.mounted) return;
    _androidSelectedInputDeviceId = inputDeviceId;
    _androidSelectedOutputDeviceId = outputDeviceId;
    final routing = ref.read(androidAudioRoutingProvider);
    if (!routing.isSupported) return;
    _androidAudioRouteOpGen++;
    _androidAudioRoutePendingRefreshGen = null;
    final currentView = state;
    if (!_shouldAndroidAudioRouteBeActive(currentView)) {
      return;
    }
    _androidAudioRouteActive = true;
    unawaited(
      routing.syncRoute(
        sessionActive: true,
        outputDeviceId: _androidSelectedOutputDeviceId,
        inputDeviceId: _androidSelectedInputDeviceId,
        micActive: _isAndroidMicActive(currentView),
      ),
    );
  }

  void _handleAndroidAudioDevicesChanged() {
    if (!ref.mounted) return;
    ref.read(coreSessionProvider).notifyAudioDevicesChanged();
  }

  @override
  void _handleAndroidAudioDevicesReset({
    required bool input,
    required bool output,
  }) {
    if (!input && !output) return;
    if (input) _androidSelectedInputDeviceId = null;
    if (output) _androidSelectedOutputDeviceId = null;
    final routing = ref.read(androidAudioRoutingProvider);
    if (!routing.isSupported || !_shouldAndroidAudioRouteBeActive(state)) {
      return;
    }
    _androidAudioRouteActive = true;
    final generation = ++_androidAudioRouteOpGen;
    _androidAudioRoutePendingRefreshGen = generation;
    unawaited(
      _refreshAndroidAudioDevicesAndSync(routing, generation: generation),
    );
  }
}
