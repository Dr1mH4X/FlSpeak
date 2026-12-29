part of '../providers.dart';

mixin _SessionVoiceStreamsMixin on _SessionControllerBase {
  /// 静音只停发送；deafen 同时停发送并静音播放。状态以 Rust 的 Voice 事件为准。
  @override
  Future<void> setMuted(bool muted) async {
    try {
      final session = ref.read(coreSessionProvider);
      final permission = ref.read(microphonePermissionProvider);
      if (!muted && permission.enforcesRuntimePermission) {
        final status = await permission.request();
        if (!ref.mounted) return;
        switch (status) {
          case MicrophonePermissionStatus.granted:
            await session.setMicrophonePermission(granted: true);
          case MicrophonePermissionStatus.denied:
            _notify(
              ref.read(appLocalizationsProvider).voiceMicPermissionDenied,
              tone: NoticeTone.info,
            );
            return;
          case MicrophonePermissionStatus.permanentlyDenied:
            _notify(
              ref.read(appLocalizationsProvider).voiceMicPermissionSettings,
              tone: NoticeTone.info,
            );
            await permission.openSettings();
            return;
        }
      }
      await session.setMuted(muted: muted);
    } on CoreError catch (error) {
      _notifyCoreError(error);
    }
  }

  Future<void> setDeafened(bool deafened) async {
    try {
      await ref.read(coreSessionProvider).setDeafened(deafened: deafened);
    } on CoreError catch (error) {
      _notifyCoreError(error);
    }
  }

  Future<void> setAway(bool away) async {
    try {
      await ref.read(coreSessionProvider).setAway(away: away);
    } on CoreError catch (error) {
      _notifyCoreError(error);
    }
  }

  /// 测试麦克风：本地回环试听，已连接时对外声明离开并附当前语言的测试文案。
  /// 只在操作者点停止、离开「语音」设置页或会话关闭时结束，不设超时。
  Future<void> setMicTest(bool enabled) async {
    try {
      final session = ref.read(coreSessionProvider);
      if (enabled) {
        final permission = ref.read(microphonePermissionProvider);
        if (permission.enforcesRuntimePermission) {
          final status = await permission.request();
          if (!ref.mounted) return;
          switch (status) {
            case MicrophonePermissionStatus.granted:
              await session.setMicrophonePermission(granted: true);
            case MicrophonePermissionStatus.denied:
              _notify(
                ref.read(appLocalizationsProvider).voiceMicPermissionDenied,
                tone: NoticeTone.info,
              );
              return;
            case MicrophonePermissionStatus.permanentlyDenied:
              _notify(
                ref.read(appLocalizationsProvider).voiceMicPermissionSettings,
                tone: NoticeTone.info,
              );
              await permission.openSettings();
              return;
          }
        }
        if (!ref.mounted) return;
      }
      await session.setMicTest(
        enabled: enabled,
        awayMessage: ref.read(appLocalizationsProvider).micTestAwayMessage,
      );
    } on CoreError catch (error) {
      _notifyCoreError(error);
    }
  }

  /// 「语音」设置页销毁时调用：仅在测试进行中才停止。
  Future<void> stopMicTestIfActive() async {
    if (!ref.mounted || !state.testingMic) return;
    await setMicTest(false);
  }

  /// 测试进行中切换界面语言时，把新语言的离开文案同步给 Rust。
  void _syncMicTestAwayMessage(String message) {
    if (!state.testingMic) return;
    unawaited(_sendMicTestAwayMessage(message));
  }

  Future<void> _sendMicTestAwayMessage(String message) async {
    try {
      await ref
          .read(coreSessionProvider)
          .setMicTest(enabled: true, awayMessage: message);
    } on CoreError catch (error) {
      if (ref.mounted) _notifyCoreError(error);
    }
  }

  Future<void> setPttMode(bool enabled) async {
    try {
      await ref.read(coreSessionProvider).setPttMode(enabled: enabled);
    } on CoreError catch (error) {
      _notifyCoreError(error);
    }
  }

  /// 调整当前输入设备的麦克风增益（dB，-20..=20）；拖动时 `persist: false` 仅实时下发引擎，松手或重置时 `persist: true` 写盘。
  Future<void> setMicGain(int gainDb, {required bool persist}) async {
    final clamped = gainDb.clamp(-20, 20);
    if (ref.mounted && state.micGainDb != clamped) {
      state = state.copyWith(micGainDb: clamped);
    }
    final existing = _pendingMicGain;
    _pendingMicGain = (
      gainDb: clamped,
      persist: (existing?.persist ?? false) || persist,
    );
    if (_syncingMicGain) return;
    _syncingMicGain = true;
    try {
      while (_pendingMicGain != null) {
        final next = _pendingMicGain!;
        _pendingMicGain = null;
        final session =
            _session ?? (ref.mounted ? ref.read(coreSessionProvider) : null);
        if (session == null) break;
        try {
          await session.setMicGain(gainDb: next.gainDb, persist: next.persist);
        } on CoreError catch (error) {
          if (ref.mounted) _notifyCoreError(error);
        }
      }
    } finally {
      _syncingMicGain = false;
    }
  }

  /// 调整远端成员的本地音量偏移（-100..=100）与本地静音；拖动时 `persist: false`，松手或重置时 `persist: true` 写盘。
  Future<void> setMemberAudio(
    String uid, {
    required int volumeOffsetPercent,
    required bool muted,
    required bool persist,
  }) async {
    final trimmed = uid.trim();
    if (trimmed.isEmpty) return;
    final clamped = volumeOffsetPercent.clamp(-100, 100);
    if (ref.mounted) {
      final currentOverride = state.memberAudioByUid[trimmed];
      final nextOverride = (clamped == 0 && !muted)
          ? null
          : CoreMemberAudioOverride(
              uid: trimmed,
              volumeOffsetPercent: clamped,
              muted: muted,
            );
      if (currentOverride != nextOverride) {
        final nextMap = Map<String, CoreMemberAudioOverride>.of(
          state.memberAudioByUid,
        );
        if (nextOverride == null) {
          nextMap.remove(trimmed);
        } else {
          nextMap[trimmed] = nextOverride;
        }
        state = state.copyWith(memberAudioByUid: Map.unmodifiable(nextMap));
      }
    }
    final existing = _pendingMemberAudio[trimmed];
    _pendingMemberAudio[trimmed] = (
      volumeOffsetPercent: clamped,
      muted: muted,
      persist: (existing?.persist ?? false) || persist,
    );
    if (!_syncingMemberAudio.add(trimmed)) return;
    try {
      while (_pendingMemberAudio.containsKey(trimmed)) {
        final next = _pendingMemberAudio.remove(trimmed)!;
        final session =
            _session ?? (ref.mounted ? ref.read(coreSessionProvider) : null);
        if (session == null) break;
        try {
          await session.setMemberAudio(
            uid: trimmed,
            volumeOffsetPercent: next.volumeOffsetPercent,
            muted: next.muted,
            persist: next.persist,
          );
        } on CoreError catch (error) {
          if (ref.mounted) _notifyCoreError(error);
        }
      }
    } finally {
      _syncingMemberAudio.remove(trimmed);
    }
  }

  /// 更新本地提示音总开关、音量与分事件开关，保留既有自定义文件映射；拖动音量时 `persist: false`。
  Future<void> setSoundCuesConfig(
    CoreSoundCuesSettings config, {
    required bool persist,
  }) async {
    final clamped = config.volumePercent.clamp(0, 100);
    final normalized = CoreSoundCuesSettings(
      enabled: config.enabled,
      volumePercent: clamped,
      events: config.events,
      customFiles: ref.mounted
          ? state.soundCues.customFiles
          : config.customFiles,
    );
    if (ref.mounted && state.soundCues != normalized) {
      state = state.copyWith(soundCues: normalized);
    }
    final existing = _pendingSoundCues;
    _pendingSoundCues = (
      config: normalized,
      persist: (existing?.persist ?? false) || persist,
    );
    if (_syncingSoundCues) return;
    _syncingSoundCues = true;
    try {
      while (_pendingSoundCues != null) {
        final next = _pendingSoundCues!;
        _pendingSoundCues = null;
        final session =
            _session ?? (ref.mounted ? ref.read(coreSessionProvider) : null);
        if (session == null) break;
        try {
          await session.setSoundCuesConfig(
            config: next.config,
            persist: next.persist,
          );
        } on CoreError catch (error) {
          if (ref.mounted) _notifyCoreError(error);
        }
      }
    } finally {
      _syncingSoundCues = false;
    }
  }

  Future<bool> setCustomSoundCue(String cueId, String sourcePath) async {
    try {
      await ref
          .read(coreSessionProvider)
          .setCustomSoundCue(cueId: cueId, sourcePath: sourcePath);
      return ref.mounted;
    } on CoreError catch (error) {
      if (ref.mounted) _notifyCoreError(error);
      return false;
    }
  }

  Future<bool> clearCustomSoundCue(String cueId) async {
    try {
      await ref.read(coreSessionProvider).clearCustomSoundCue(cueId: cueId);
      return ref.mounted;
    } on CoreError catch (error) {
      if (ref.mounted) _notifyCoreError(error);
      return false;
    }
  }

  Future<void> previewSoundCue(String cueId) async {
    try {
      await ref.read(coreSessionProvider).previewSoundCue(cueId: cueId);
    } on CoreError catch (error) {
      if (ref.mounted) _notifyCoreError(error);
    }
  }

  Future<void> setPttActive(bool active) async {
    if (!ref.mounted || (active && (!state.connected || !state.pttMode))) {
      return;
    }
    try {
      await ref.read(coreSessionProvider).setPttActive(active: active);
    } on CoreError catch (error) {
      _notifyCoreError(error);
    }
  }

  Future<void> cancelIdentityUpgrade() async {
    try {
      await ref.read(coreSessionProvider).cancelIdentityUpgrade();
      if (ref.mounted &&
          (state.identityUpgradeTarget != null ||
              state.identityUpgradeIdentityId != null)) {
        state = state.copyWith(
          identityUpgradeTarget: null,
          identityUpgradeIdentityId: null,
        );
      }
    } on CoreError catch (error) {
      _notifyCoreError(error);
    }
  }

  /// 掉线后是否自动重连。策略在 Rust 侧，这里只转发开关。
  Future<void> setAutoReconnect(bool enabled) async {
    await _run(
      () => ref.read(coreSessionProvider).setAutoReconnect(enabled: enabled),
    );
  }

  /// 加入指定成员正在共享的屏幕流并准备 WebRTC 观看会话。
  Future<bool> watchStream(StreamView stream) async {
    if (!state.connected) return false;
    if (!state.screenShareSupported) {
      _notifyScreenShareUnsupported();
      return false;
    }
    final previousId = state.watchingStreamId;
    if (previousId != null && previousId != stream.id) {
      try {
        await ref.read(coreSessionProvider).leaveStream(streamId: previousId);
      } on CoreError catch (_) {
        // 切换观看流时旧流退出失败不阻塞新流加入。
      }
    }
    await ref
        .read(streamViewerProvider.notifier)
        .prepareWatch(streamId: stream.id, sourceClientId: stream.clientId);
    if (!ref.mounted) return false;
    state = state.copyWith(watchingStreamId: stream.id);
    try {
      await ref
          .read(coreSessionProvider)
          .joinStream(streamId: stream.id, sourceClid: stream.clientId);
      return ref.mounted;
    } on CoreError catch (error) {
      if (ref.mounted) {
        state = state.copyWith(watchingStreamId: null);
        await ref.read(streamViewerProvider.notifier).closeSession();
        _notifyCoreError(error);
      }
      return false;
    }
  }

  /// 关闭当前正在观看的屏幕流并销毁 WebRTC 与渲染器资源。
  Future<void> leaveStream([String? streamId]) async {
    final targetId =
        streamId ??
        state.watchingStreamId ??
        ref.read(streamViewerProvider).streamId;
    if (state.watchingStreamId != null) {
      state = state.copyWith(watchingStreamId: null);
    }
    await ref.read(streamViewerProvider.notifier).closeSession();
    if (targetId == null || !ref.mounted) return;
    try {
      await ref.read(coreSessionProvider).leaveStream(streamId: targetId);
    } on CoreError catch (error) {
      _notifyCoreError(error);
    }
  }

  void _handlePowerModeChanged(AppPowerMode? previous, AppPowerMode next) {
    if (!ref.mounted || previous == next) return;
    if (next != AppPowerMode.foreground) {
      _latestLevels = VoiceLevels.silent;
      _levels.add(_latestLevels);
    }
    _enqueuePowerModeSync(next);
  }

  void _enqueuePowerModeSync(AppPowerMode mode) {
    _pendingPowerMode = mode;
    if (_syncingPowerMode) return;
    _syncingPowerMode = true;
    unawaited(_drainPowerModeSync());
  }

  Future<void> _drainPowerModeSync() async {
    try {
      while (ref.mounted) {
        final target = _pendingPowerMode;
        if (target == null) return;
        _pendingPowerMode = null;
        try {
          await ref
              .read(coreSessionProvider)
              .setPowerMode(mode: target.toCorePowerMode());
        } on CoreError {
          // 后端已退出或通道关闭时不弹出前台提示。
        }
      }
    } finally {
      _syncingPowerMode = false;
    }
  }

  /// 开启屏幕或窗口共享。
  Future<bool> startScreenShare({
    required String sourceId,
    required String sourceName,
    SourceType sourceType = SourceType.Screen,
    ScreenShareResolutionPreset? resolution,
    ScreenShareFrameRatePreset? frameRate,
    bool audio = false,
  }) async {
    if (!state.connected) return false;
    if (!state.screenShareSupported) {
      _notifyScreenShareUnsupported();
      return false;
    }
    try {
      return await ref
          .read(streamPublisherProvider.notifier)
          .startScreenShare(
            sourceId: sourceId,
            sourceName: sourceName,
            sourceType: sourceType,
            resolution: resolution,
            frameRate: frameRate,
            audio: audio,
            onAndroidMediaProjectionChanged: setAndroidMediaProjectionActive,
          );
    } on CoreError catch (error) {
      if (ref.mounted) {
        _notifyCoreError(error);
      }
      return false;
    } on Object {
      if (ref.mounted) {
        _notify(ref.read(appLocalizationsProvider).streamPublishFailed);
      }
      return false;
    }
  }

  /// 停止当前屏幕共享并释放全部推流 WebRTC 资源。
  @override
  Future<void> stopScreenShare() async {
    await ref.read(streamPublisherProvider.notifier).stopScreenShare();
  }
}
