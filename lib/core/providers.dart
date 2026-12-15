import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' show SourceType;
import 'package:path_provider/path_provider.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flspeak_ffi/flspeak_ffi.dart';

import '../l10n/app_localizations.dart';
import 'audio_selection.dart';
import 'channel_display.dart';
import 'headless_tray.dart';
import 'identity/identity.dart';
import 'image_host.dart';
import 'models.dart';
import 'notices.dart';
import 'platform/android_app_lifecycle.dart';
import 'platform/android_audio_permission.dart';
import 'platform/android_audio_routing.dart';
import 'platform/android_session_service.dart';
import 'platform/file_export.dart';
import 'power_mode.dart';
import 'preferences.dart';
import 'session_bootstrap.dart';
import 'stream_publisher.dart';
import 'stream_viewer.dart';

final appLocalizationsProvider = Provider<AppLocalizations>((ref) {
  final code =
      ref.watch(preferencesProvider.select((p) => p.locale)) ??
      PlatformDispatcher.instance.locale.languageCode;
  return lookupAppLocalizations(Locale(code == 'zh' ? 'zh' : 'en'));
});

/// 在 `main()` 里用真实句柄覆盖；测试里用假的实现覆盖。
final coreSessionProvider = Provider<CoreSession>(
  (ref) => throw StateError(
    'coreSessionProvider must be overridden in ProviderScope',
  ),
);

final microphonePermissionProvider = Provider<MicrophonePermissionGateway>(
  (ref) => const AndroidAudioPermission(),
);

final androidAppLifecycleProvider = Provider<AndroidAppLifecycleGateway>(
  (ref) => const AndroidAppLifecycle(),
);

final androidSessionServiceProvider = Provider<AndroidSessionServiceGateway>(
  (ref) => const AndroidSessionService(),
);

AndroidSessionNotificationState buildAndroidSessionNotificationState({
  required SessionView view,
  required AppLocalizations l10n,
  required bool isSharingScreen,
  bool includeMediaProjection = false,
}) {
  final activeServer = view.activeServer;
  final rawLabel = activeServer?.label.trim() ?? '';
  final rawHost = activeServer?.host.trim() ?? '';
  final fallbackAddress = activeServer == null || rawHost.isEmpty
      ? ''
      : (rawHost.contains(':')
            ? '[$rawHost]:${activeServer.port}'
            : '$rawHost:${activeServer.port}');
  final serverName = rawLabel.isNotEmpty
      ? rawLabel
      : (fallbackAddress.isNotEmpty ? fallbackAddress : l10n.appName);

  final channelId = view.selfChannelId;
  final channel = channelId == null ? null : view.channelById(channelId);
  final channelName = channel == null ? null : channelDisplayName(channel);
  final title = channelName != null && channelName.isNotEmpty
      ? l10n.sessionNotificationTitle(serverName, channelName)
      : serverName;

  final String subtitle;
  if (view.reconnecting) {
    subtitle = l10n.sessionNotificationStatusReconnecting;
  } else {
    final voiceStatus = view.deafened
        ? l10n.sessionNotificationStatusDeafened
        : (view.muted
              ? l10n.sessionNotificationStatusMuted
              : l10n.sessionNotificationStatusInVoice);
    if (isSharingScreen) {
      subtitle = !view.deafened && !view.muted
          ? l10n.sessionNotificationStatusSharingScreen
          : l10n.sessionNotificationStatusCombined(
              l10n.sessionNotificationStatusSharingScreen,
              voiceStatus,
            );
    } else {
      subtitle = voiceStatus;
    }
  }

  return AndroidSessionNotificationState(
    title: title,
    subtitle: subtitle,
    channelName: l10n.sessionNotificationChannelName,
    muteActionLabel: view.muted ? l10n.voiceUnmute : l10n.voiceMute,
    stopScreenShareActionLabel: l10n.streamStopShare,
    disconnectActionLabel: l10n.sessionNotificationDisconnect,
    isMuted: view.muted,
    isSharingScreen: isSharingScreen,
    includeMediaProjection: includeMediaProjection,
    sessionEpoch: view.connectionEpoch,
  );
}

final clockProvider = Provider<DateTime Function()>((ref) => DateTime.now);

/// `preferences.json` 的绝对路径，设置页展示与复制用。同样在 `main()` 里覆盖。
final storePathProvider = Provider<String>(
  (ref) =>
      throw StateError('storePathProvider must be overridden in ProviderScope'),
);

/// 日志初始化失败的原因；null 表示文件日志可用。启动后提示一次。
final loggingFailureProvider = Provider<Object?>((ref) => null);

/// 启动阶段是否允许触发自动检查更新；测试可覆盖此标志验证启动更新流程。
final startupUpdateCheckEnabledProvider = Provider<bool>(
  (ref) => isRustLibInitialized,
);

/// 当前构建的版本号。Cargo workspace 与 Flutter 包版本由
/// `tool/bump_version.dart` 同步，这里以 Rust 侧为唯一来源。
final appVersionProvider = Provider<String>((ref) => appVersion());

/// `CoreEvent` 流收敛成的界面状态。
final sessionViewProvider = NotifierProvider<SessionController, SessionView>(
  SessionController.new,
);

/// 电平独立成流：50Hz 的更新只让电平条重建，并在无活跃订阅时自动释放底层监听。
final voiceLevelsProvider = Provider.autoDispose<Stream<VoiceLevels>>((ref) {
  return ref.watch(sessionViewProvider.notifier).levels;
});

final sessionAccessProvider = FutureProvider.autoDispose<AccessView>((
  ref,
) async {
  final target = ref.watch(
    sessionViewProvider.select(
      (v) =>
          (v.connected, v.connectionEpoch, v.selfChannelId, v.accessRevision),
    ),
  );
  if (!target.$1) return const AccessView();
  return ref.read(coreSessionProvider).access();
});

/// 频道文件操作权限与能力门控（如对象存储是否支持新建空目录）。
final channelFileAccessProvider = FutureProvider.autoDispose
    .family<ChannelFileAccessView, int>((ref, channelId) async {
      final target = ref.watch(
        sessionViewProvider.select(
          (v) => (
            v.connected,
            v.connectionEpoch,
            v.selfChannelId,
            v.accessRevision,
          ),
        ),
      );
      if (!target.$1) return const ChannelFileAccessView();
      return ref
          .read(coreSessionProvider)
          .channelFileAccess(channelId: channelId);
    });

extension AccessViewCapabilities on AccessView {
  bool canKick(KickTarget target) => switch (target) {
    KickTarget.channel => canKickChannel,
    KickTarget.server => canKickServer,
  };
}

typedef MemberGroupTarget = ({int clientId, String uid});

final memberGroupsProvider = FutureProvider.autoDispose
    .family<List<MemberGroupView>, MemberGroupTarget>((ref, target) {
      ref.watch(
        sessionViewProvider.select(
          (v) => (
            v.connectionEpoch,
            v.selfChannelId,
            v.connected,
            v.accessRevision,
          ),
        ),
      );
      return ref
          .read(coreSessionProvider)
          .memberGroups(uid: target.uid, clientId: target.clientId);
    });

/// 频道简介缓存；同一连接内共用，重连、切服或收到该频道失效通知时重查。
final channelDescriptionProvider = FutureProvider.autoDispose
    .family<String, int>((ref, channelId) async {
      final session = ref.watch(
        sessionViewProvider.select(
          (v) => (
            v.activeServerId,
            v.connectionEpoch,
            v.connected,
            v.channelDescriptionRevisions[channelId] ?? 0,
          ),
        ),
      );
      if (!session.$3 || session.$1 == null) {
        throw StateError('Channel description requires an active connection');
      }
      return ref
          .read(coreSessionProvider)
          .channelDescription(channelId: channelId);
    }, retry: (retryCount, error) => null);

/// 同一连接内共用图标；重连或切换服务器会销毁旧请求的缓存。
final channelIconProvider = FutureProvider.autoDispose.family<Uint8List, int>((
  ref,
  iconId,
) async {
  final session = ref.watch(
    sessionViewProvider.select(
      (view) => (view.activeServerId, view.connectionEpoch, view.connected),
    ),
  );
  if (!session.$3 || session.$1 == null) {
    throw StateError('Channel icon requires an active connection');
  }
  return ref.read(coreSessionProvider).fetchIcon(iconId: iconId);
}, retry: (retryCount, error) => null);

typedef ChannelImageKey = ({
  String? serverId,
  int connectionEpoch,
  int channelId,
  String remotePath,
});

/// 频道内 `tsfile://` 图片按服务器与连接周期缓存；切服、重连或离开视图时释放。
final channelImageProvider = FutureProvider.autoDispose
    .family<Uint8List, ChannelImageKey>((ref, key) async {
      final connected = ref.watch(
        sessionViewProvider.select(
          (view) =>
              view.connected &&
              view.activeServerId == key.serverId &&
              view.connectionEpoch == key.connectionEpoch,
        ),
      );
      if (!connected) {
        throw const CoreError.connection(
          message: 'Channel image requires an active connection',
        );
      }
      return ref
          .read(coreSessionProvider)
          .fetchChannelImage(
            channelId: key.channelId,
            remotePath: key.remotePath,
          );
    }, retry: (retryCount, error) => null);

typedef _TransferReply = ({bool ok, bool cancelled});

class SessionController extends Notifier<SessionView> {
  final _transferReplies = <int, Completer<_TransferReply>>{};
  final _activeDownloadCounts = <(int, int), int>{};
  final _inFlightDownloadKeys = <(int, int, String)>{};
  final _levels = StreamController<VoiceLevels>.broadcast();
  final _avatarUpdates = StreamController<String>.broadcast(sync: true);
  VoiceLevels _latestLevels = VoiceLevels.silent;
  int _pendingActions = 0;
  int _serversRevision = 0;
  int _serverIconsRevision = 0;
  String? _connectingServerId;
  bool _awaitingDisconnect = false;
  bool _samplingNetwork = false;
  bool _notificationPermissionRequested = false;
  bool _androidSessionServiceActive = false;
  bool _androidSessionServiceStarted = false;
  bool _androidMediaProjectionActive = false;
  AndroidSessionNotificationState? _lastAndroidNotificationState;
  int _androidSessionServiceOpGen = 0;
  Future<bool>? _inFlightAndroidSync;
  bool _androidAudioRouteActive = false;
  String? _androidSelectedInputDeviceId;
  String? _androidSelectedOutputDeviceId;
  int _androidAudioRouteOpGen = 0;
  int? _androidAudioRoutePendingRefreshGen;
  AppPowerMode? _pendingPowerMode;
  bool _syncingPowerMode = false;
  ({int gainDb, bool persist})? _pendingMicGain;
  bool _syncingMicGain = false;

  /// 最近一次已提示的语音错误；Voice 事件重复带同一句时不再刷新提示。
  String? _lastVoiceNotice;

  /// 最近一次已见或已折叠的聊天消息单调序号，用于无头重接后的未读判定与去重。
  int _lastSeenMessageSeq = 0;

  /// 自动重连建连密码弹窗事件的递增序号。
  int _connectPasswordSeq = 1;

  /// 视图初始化/水合完成之后才新建的文件传输 ID；其结束不得提前扣减 `hydratedActiveTransferCount`。
  final Set<int> _postHydrationTransferIds = <int>{};

  /// 仅在真实 `build()` 执行后持有会话句柄；测试子类重写 `build()` 时为空。
  CoreSession? _session;
  StreamSubscription<CoreEvent>? _eventSubscription;
  bool _eventsDetachedForUnload = false;

  int get lastSeenMessageSeq => _lastSeenMessageSeq;
  Stream<VoiceLevels> get levels => _levels.stream;
  Stream<String> get avatarUpdates => _avatarUpdates.stream;

  @override
  SessionView build() {
    _latestLevels = VoiceLevels.silent;
    _pendingActions = 0;
    _serversRevision = 0;
    _serverIconsRevision = 0;
    _connectingServerId = null;
    _awaitingDisconnect = false;
    _samplingNetwork = false;
    _notificationPermissionRequested = false;
    _androidSessionServiceActive = false;
    _androidSessionServiceStarted = false;
    _androidMediaProjectionActive = false;
    _lastAndroidNotificationState = null;
    _androidSessionServiceOpGen = 0;
    _inFlightAndroidSync = null;
    _androidAudioRouteActive = false;
    _androidSelectedInputDeviceId = null;
    _androidSelectedOutputDeviceId = null;
    _androidAudioRouteOpGen = 0;
    _androidAudioRoutePendingRefreshGen = null;
    _pendingPowerMode = null;
    _syncingPowerMode = false;
    _pendingMicGain = null;
    _syncingMicGain = false;
    _postHydrationTransferIds.clear();
    _activeDownloadCounts.clear();
    _inFlightDownloadKeys.clear();

    final session = ref.watch(coreSessionProvider);
    _session = session;
    _eventsDetachedForUnload = false;
    final bootstrap = ref.read(sessionBootstrapProvider);
    _lastSeenMessageSeq = bootstrap?.lastSeenMessageSeq ?? 0;
    _lastVoiceNotice = bootstrap?.initialVoiceMessage;

    _eventSubscription =
        bootstrap?.takeLiveSubscription() ?? session.events().listen(_onEvent);
    if (bootstrap != null) {
      _eventSubscription?.onData(_onEvent);
    }
    ref.onDispose(() {
      final activeSubscription = _eventSubscription;
      _eventSubscription = null;
      _eventsDetachedForUnload = false;
      if (activeSubscription != null) {
        unawaited(activeSubscription.cancel());
      }
    });
    ref.onDispose(_levels.close);
    ref.onDispose(_avatarUpdates.close);
    ref.onDispose(() {
      for (final reply in _transferReplies.values) {
        if (!reply.isCompleted) {
          reply.complete((ok: false, cancelled: false));
        }
      }
    });

    final androidSessionService = ref.watch(androidSessionServiceProvider);
    if (androidSessionService.isSupported) {
      final actionSub = androidSessionService.actions.listen(
        _handleAndroidSessionServiceAction,
      );
      ref.onDispose(actionSub.cancel);
      listenSelf((_, next) {
        _syncAndroidSessionService(androidSessionService, view: next);
      });
      ref.listen<bool>(streamPublisherProvider.select((s) => s.isSharing), (
        previous,
        isSharing,
      ) {
        if (previous == true && !isSharing && _androidMediaProjectionActive) {
          return;
        }
        _syncAndroidSessionService(
          androidSessionService,
          isSharingScreen: isSharing,
        );
      });
      ref.listen<AppLocalizations>(appLocalizationsProvider, (_, l10n) {
        _syncAndroidSessionService(androidSessionService, l10n: l10n);
      });
      ref.onDispose(() {
        _stopAndroidSessionServiceIfNeeded(androidSessionService);
      });
    }

    final androidAudioRouting = ref.watch(androidAudioRoutingProvider);
    if (androidAudioRouting.isSupported) {
      listenSelf((_, next) {
        _syncAndroidAudioRouting(androidAudioRouting, view: next);
      });
      ref.onDispose(() {
        _resetAndroidAudioRoutingIfNeeded(androidAudioRouting);
      });
    }

    ref.listen<String>(
      appLocalizationsProvider.select((l10n) => l10n.micTestAwayMessage),
      (_, message) => _syncMicTestAwayMessage(message),
    );

    final initialPowerMode = ref.read(appPowerModeProvider);
    ref.listen<AppPowerMode>(appPowerModeProvider, _handlePowerModeChanged);

    if (bootstrap != null) {
      var initialView = bootstrap.initialView;
      for (final event in bootstrap.takeBufferedEvents()) {
        initialView = _applyEvent(initialView, event, allowSideEffects: false);
      }
      if (bootstrap.hydratedPowerMode != initialPowerMode.toCorePowerMode()) {
        final hydratedAppMode = switch (bootstrap.hydratedPowerMode) {
          CorePowerMode.foreground => AppPowerMode.foreground,
          CorePowerMode.shallowSleep => AppPowerMode.shallowSleep,
          CorePowerMode.deepSleep => AppPowerMode.deepSleep,
        };
        _handlePowerModeChanged(hydratedAppMode, initialPowerMode);
      }
      return initialView;
    }

    if (initialPowerMode != AppPowerMode.foreground) {
      _handlePowerModeChanged(AppPowerMode.foreground, initialPowerMode);
    }

    // 初始档案在 spawn 时就广播过一次，广播通道不补发给订阅者；订阅后主动拉一遍，
    // 否则打开应用时已保存的服务器列表要等下一次增删才会出现。
    unawaited(_loadServers(session));
    unawaited(_loadServerIcons(session));
    return const SessionView();
  }

  /// 卸载桌面 UI 引擎前先断开前端事件流与 Rust 转发任务，避免引擎销毁与 `sink.add` 竞态。
  Future<void> suspendEventsForEngineUnload() async {
    final subscription = _eventSubscription;
    _eventSubscription = null;
    _eventsDetachedForUnload = true;
    await subscription?.cancel();
    if (!ref.mounted) {
      return;
    }
    final session = _session ?? ref.read<CoreSession>(coreSessionProvider);
    session.detachView();
  }

  /// 原生端拒绝卸载或卸载前取消时恢复事件流订阅，并尽量通过一次 hydrate 补齐期间变更。
  Future<void> resumeEventsAfterEngineUnloadRejected() async {
    if (!ref.mounted || !_eventsDetachedForUnload) {
      return;
    }
    _eventsDetachedForUnload = false;
    final session = _session;
    if (session == null) {
      return;
    }
    final buffered = <CoreEvent>[];
    var hydrating = true;
    final previous = _eventSubscription;
    _eventSubscription = session.events().listen((event) {
      if (hydrating) {
        buffered.add(event);
      } else {
        _onEvent(event);
      }
    });
    final currentSubscription = _eventSubscription;
    if (previous != null) {
      unawaited(previous.cancel());
    }
    try {
      final hydration = await session.hydrate();
      if (!ref.mounted || !identical(_eventSubscription, currentSubscription)) {
        return;
      }
      final hydrated = buildHydratedBootstrapData(hydration);
      _lastSeenMessageSeq = hydrated.lastSeenMessageSeq;
      _lastVoiceNotice = hydrated.initialVoiceMessage;
      var next = hydrated.initialView.copyWith(transfers: state.transfers);
      hydrating = false;
      for (final event in buffered) {
        next = _applyEvent(next, event, allowSideEffects: false);
      }
      buffered.clear();
      state = next;
    } catch (_) {
      if (!ref.mounted || !identical(_eventSubscription, currentSubscription)) {
        return;
      }
      hydrating = false;
      final pending = List<CoreEvent>.of(buffered);
      buffered.clear();
      for (final event in pending) {
        _onEvent(event);
      }
    }
  }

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

  Future<void> _loadServers(CoreSession session) async {
    final revision = _serversRevision;
    try {
      final servers = await session.listServers();
      if (ref.mounted && revision == _serversRevision) {
        state = state.copyWith(servers: servers);
      }
    } on CoreError catch (error) {
      if (ref.mounted && revision == _serversRevision) {
        _notifyCoreError(error);
      }
    }
  }

  Future<void> _loadServerIcons(CoreSession session) async {
    final revision = _serverIconsRevision;
    try {
      final icons = await session.listServerIcons();
      if (ref.mounted && revision == _serverIconsRevision) {
        state = state.copyWith(
          serverIconBytes: Map.unmodifiable({
            for (final icon in icons) icon.serverId: icon.bytes,
          }),
        );
      }
    } on CoreError catch (error) {
      if (ref.mounted && revision == _serverIconsRevision) {
        _notifyCoreError(error);
      }
    }
  }

  /// 录入服务器。地址被策略拒绝时把 `CoreError` 抛给调用方，由表单就地显示。
  Future<ServerProfileView> addServer({
    required String label,
    required String address,
    ServerProfileOptionsView? options,
  }) {
    return ref
        .read(coreSessionProvider)
        .registerServer(label: label, address: address, options: options);
  }

  Future<void> removeServer(String id) async {
    await _run(() => ref.read(coreSessionProvider).removeServer(id: id));
  }

  Future<ServerProfileView> updateServer({
    required String id,
    required String label,
    required String address,
    ServerProfileOptionsView? options,
  }) async {
    final profile = await ref
        .read(coreSessionProvider)
        .updateServer(id: id, label: label, address: address, options: options);
    if (ref.mounted && profile.id != id) {
      if (state.activeServerId == id) {
        state = state.copyWith(activeServerId: profile.id);
      }
      ref
          .read(preferencesProvider.notifier)
          .moveServerPreferences(id, profile.id);
    }
    return profile;
  }

  /// 重置受损的本地加密凭据库（归档旧文件并重建空凭据库）。
  Future<bool> resetSecretStore() async {
    final ok = await _run(
      () => ref.read(coreSessionProvider).resetSecretStore(),
    );
    if (ok && ref.mounted) {
      state = state.copyWith(secretsLocked: false);
      _notify(
        ref.read(appLocalizationsProvider).secretsResetSuccess,
        tone: NoticeTone.info,
      );
    }
    return ok;
  }

  void clearPendingConnectPassword() {
    if (state.pendingConnectPassword != null) {
      state = state.copyWith(pendingConnectPassword: null);
    }
  }

  Future<bool> connect({
    required String id,
    required String nickname,
    ConnectAuthOptionsView? options,
    bool passwordPrompt = false,
  }) async {
    if (!ref.mounted || state.busy || state.connecting) return false;
    if (state.connected && state.activeServerId == id) return true;
    clearPendingConnectPassword();
    _connectingServerId = id;
    _awaitingDisconnect = true;
    var attempted = false;
    final connected = await _run(
      () async {
        final session = ref.read(coreSessionProvider);
        // 核心可能已进入界面尚未收到的重连流程，显式重置句柄再连接。
        await session.disconnect();
        if (!ref.mounted || _connectingServerId != id) return;
        final permission = ref.read(microphonePermissionProvider);
        if (permission.enforcesRuntimePermission) {
          final status = await permission.request();
          if (!ref.mounted || _connectingServerId != id) return;
          final granted = status == MicrophonePermissionStatus.granted;
          await session.setMicrophonePermission(granted: granted);
          if (!granted) {
            await session.setMuted(muted: true);
            if (ref.mounted) {
              _notify(
                ref.read(appLocalizationsProvider).voiceMicPermissionDenied,
                tone: NoticeTone.info,
              );
            }
          }
        }
        if (!ref.mounted || _connectingServerId != id) return;
        final sessionService = ref.read(androidSessionServiceProvider);
        if (sessionService.isSupported && !_notificationPermissionRequested) {
          _notificationPermissionRequested = true;
          await sessionService.requestNotificationPermission();
          if (!ref.mounted || _connectingServerId != id) return;
        }
        attempted = true;
        await session.connect(id: id, nickname: nickname, options: options);
      },
      passwordPrompt: passwordPrompt,
      recordFailure: true,
    );
    return connected && attempted;
  }

  /// 在已连接状态下兑换权限密钥；无效密钥或权限不足直接抛出给表单就地校验。
  Future<void> usePrivilegeKey(String token) async {
    await ref.read(coreSessionProvider).usePrivilegeKey(token: token);
  }

  /// 私聊输入中状态（尽力而为，忽略未连接或协议拒绝）。
  void sendChatComposing(int clientId) {
    final session = _session;
    if (session == null || !state.connected || clientId <= 0) return;
    try {
      session.sendChatComposing(clientId: clientId);
    } on CoreError {
      // 忽略瞬态或协议拒绝错误。
    }
  }

  /// 私聊关闭状态（尽力而为，忽略未连接或协议拒绝）。
  void closePrivateChat(int clientId) {
    final session = _session;
    if (session == null || !state.connected || clientId <= 0) return;
    try {
      session.closePrivateChat(clientId: clientId);
    } on CoreError {
      // 忽略瞬态或协议拒绝错误。
    }
  }

  Future<bool> disconnect() {
    _connectingServerId = null;
    return _run(() => ref.read(coreSessionProvider).disconnect());
  }

  /// 返回是否真的换了频道：调用方要按结果决定要不要把界面停在目标频道。
  Future<bool> joinChannel(int channelId, {String? password}) async {
    final clientId = state.selfClientId;
    if (clientId == null) {
      return false;
    }
    return _run(() async {
      await ref
          .read(coreSessionProvider)
          .moveToChannel(
            clientId: clientId,
            channelId: channelId,
            password: password,
          );
    }, passwordPrompt: true);
  }

  /// 按需订阅模式下聚焦频道时触发单频道订阅；全服订阅生效时后端为空操作。
  Future<void> subscribeChannel(int channelId) async {
    final session = _session;
    if (session == null || !state.connected || channelId <= 0) return;
    try {
      await session.subscribeChannel(channelId: channelId);
    } on CoreError {
      // 按需订阅尽力而为，权限不足或超限由后端日志与 LRU 状态机处理。
    }
  }

  void selectChatScope(ChatScope scope) {
    state = state.copyWith(
      chatScope: scope,
      unreadScopes: scope == ChatScope.direct
          ? state.unreadScopes
          : ({...state.unreadScopes}..remove(scope)),
      unreadPeers: scope == ChatScope.direct
          ? _clearPeerUnread(state.unreadPeers, state.directRecipientUid)
          : state.unreadPeers,
    );
  }

  void selectDirectRecipient(String uid, {int? clientId}) {
    state = state.copyWith(
      chatScope: ChatScope.direct,
      directRecipientUid: uid,
      directRecipientId: clientId,
      unreadPeers: _clearPeerUnread(state.unreadPeers, uid),
    );
  }

  static Set<String> _clearPeerUnread(Set<String> peers, String? uid) {
    if (uid == null || !peers.contains(uid)) return peers;
    return {...peers}..remove(uid);
  }

  /// 新消息落在当前查看范围之外时，记录来源给输入框范围按钮显示红点。
  static ({Set<ChatScope> scopes, Set<String> peers}) computeUnreadFor(
    SessionView view,
    ChatMessage message,
  ) {
    if (message.fromSelf) {
      return (scopes: view.unreadScopes, peers: view.unreadPeers);
    }
    switch (message.scope) {
      case ChatScope.channel:
        if (view.chatScope == ChatScope.channel) {
          return (scopes: view.unreadScopes, peers: view.unreadPeers);
        }
        return (
          scopes: {...view.unreadScopes, ChatScope.channel},
          peers: view.unreadPeers,
        );
      case ChatScope.server:
        if (view.chatScope == ChatScope.server) {
          return (scopes: view.unreadScopes, peers: view.unreadPeers);
        }
        return (
          scopes: {...view.unreadScopes, ChatScope.server},
          peers: view.unreadPeers,
        );
      case ChatScope.direct:
        final peer = message.peerUid;
        if (peer.isEmpty ||
            (view.chatScope == ChatScope.direct &&
                peer == view.directRecipientUid)) {
          return (scopes: view.unreadScopes, peers: view.unreadPeers);
        }
        return (scopes: view.unreadScopes, peers: {...view.unreadPeers, peer});
    }
  }

  static ({Set<ChatScope> scopes, Set<String> peers}) _unreadFor(
    SessionView view,
    ChatMessage message,
  ) => computeUnreadFor(view, message);

  Future<bool> pokeClient(String uid, String message, {int? clientId}) async {
    if (!state.connected || state.busy) return false;
    final matches = state.clients
        .where(
          (client) =>
              client.uid == uid &&
              client.id != state.selfClientId &&
              (clientId == null || client.id == clientId),
        )
        .toList();
    final peer = matches.length == 1 ? matches.first : null;
    final l10n = ref.read(appLocalizationsProvider);
    if (peer == null) {
      _notify(l10n.chatRecipientUnavailable);
      return false;
    }
    final sent = await _run(
      () => ref
          .read(coreSessionProvider)
          .poke(clientId: peer.id, message: message),
    );
    if (sent && ref.mounted) {
      _notify(l10n.pokeSent(peer.nickname), tone: NoticeTone.info);
    }
    return sent;
  }

  Future<bool> kickClient(
    ClientView recipient,
    KickTarget target,
    String reason,
    int connectionEpoch,
  ) async {
    if (!state.connected || state.busy) return false;
    final peer = state.findKickablePeer(recipient, target);
    final l10n = ref.read(appLocalizationsProvider);
    if (peer == null) {
      _notify(l10n.kickTargetUnavailable);
      return false;
    }
    final sent = await _run(
      () => ref
          .read(coreSessionProvider)
          .kick(
            uid: recipient.uid,
            clientId: recipient.id,
            channelId: recipient.channelId,
            target: target,
            reason: reason.trim(),
            connectionEpoch: connectionEpoch,
          ),
    );
    if (sent && ref.mounted) {
      _notify(l10n.kickSent(peer.nickname), tone: NoticeTone.info);
    }
    return sent;
  }

  /// 静音只停发送；deafen 同时停发送并静音播放。状态以 Rust 的 Voice 事件为准。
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
  Future<void> stopScreenShare() async {
    await ref.read(streamPublisherProvider.notifier).stopScreenShare();
  }

  /// 上传可能跨越服务器/频道切换；发送闭包绑定用户发起操作时的目标。
  Future<bool> Function(String) prepareMessageSender() {
    final target = _messageDestination;
    return (text) {
      if (!ref.mounted) return Future.value(false);
      if (target != _messageDestination) {
        _notify(ref.read(appLocalizationsProvider).chatDestinationChanged);
        return Future.value(false);
      }
      return sendMessage(text);
    };
  }

  Object get _messageDestination => (
    state.activeServerId,
    state.connectionEpoch,
    state.chatScope,
    state.chatScope == ChatScope.direct
        ? (state.directRecipientUid, state.directRecipient?.id)
        : state.chatScope == ChatScope.channel
        ? state.selfChannelId
        : null,
  );

  Future<String?> uploadChatImage(Uint8List bytes) async {
    final l10n = ref.read(appLocalizationsProvider);
    ref.read(activeChatImageUploadsProvider.notifier).increment();
    try {
      final settings = await ref.read(imageUploadSettingsProvider.future);
      if (!ref.mounted) return null;
      final ChatImageUploader uploader;
      switch (settings.mode) {
        case ImageUploadMode.tsServer:
          final channelId = state.selfChannelId;
          if (!state.connected ||
              state.chatScope != ChatScope.channel ||
              channelId == null) {
            _notify(l10n.chatImageTsChannelOnly);
            return null;
          }
          uploader = TsServerChatImageUploader(
            core: ref.read(coreSessionProvider),
            channelId: channelId,
          );
        case ImageUploadMode.customHttpPut:
          final config = settings.httpPut;
          if (config == null) {
            _notify(l10n.imageHostRequired);
            return null;
          }
          uploader = HttpPutChatImageUploader(config);
      }
      return await uploader.upload(bytes);
    } on CoreError catch (error) {
      if (ref.mounted) {
        _notifyCoreError(error);
      }
      return null;
    } on Exception {
      if (ref.mounted) _notify(l10n.imageHostStorageFailed);
      return null;
    } finally {
      if (ref.mounted) {
        ref.read(activeChatImageUploadsProvider.notifier).decrement();
      }
    }
  }

  /// 上传当前服务器上的自己的头像；错误由 `_run` 统一转成 NoticeCenter 文案。
  Future<bool> uploadAvatar(Uint8List bytes) async {
    final saved = await _run(
      () => ref.read(coreSessionProvider).uploadAvatar(bytes: bytes),
    );
    if (saved && ref.mounted) {
      await ref.read(identityAvatarPreviewProvider.notifier).refresh();
    }
    return saved;
  }

  /// 删除当前服务器上的自己的头像。
  Future<bool> deleteAvatar() async {
    final deleted = await _run(
      () => ref.read(coreSessionProvider).deleteAvatar(),
    );
    if (deleted && ref.mounted) {
      await ref.read(identityAvatarPreviewProvider.notifier).refresh();
    }
    return deleted;
  }

  Future<bool> _ensureImageHostConfigured(AppLocalizations l10n) async {
    try {
      final settings = await ref.read(imageUploadSettingsProvider.future);
      if (!ref.mounted) return false;
      switch (settings.mode) {
        case ImageUploadMode.tsServer:
          if (!state.connected ||
              state.chatScope != ChatScope.channel ||
              state.selfChannelId == null) {
            _notify(l10n.chatImageTsChannelOnly);
            return false;
          }
          return true;
        case ImageUploadMode.customHttpPut:
          if (settings.httpPut == null) {
            _notify(l10n.imageHostRequired);
            return false;
          }
          return true;
      }
    } on Exception {
      if (ref.mounted) _notify(l10n.imageHostStorageFailed);
      return false;
    }
  }

  Future<PickedChatImage?> pickChatImage() async {
    final l10n = ref.read(appLocalizationsProvider);
    if (!await _ensureImageHostConfigured(l10n)) {
      return null;
    }
    try {
      return await ref.read(imageInputProvider).pick();
    } on ImageInputException catch (error) {
      if (ref.mounted) {
        _notify(switch (error.failure) {
          ImageInputFailure.tooLarge => l10n.chatImageTooLargeWithLimit(
            formatByteSize(maxChatImageBytes()),
          ),
        });
      }
    } on Exception {
      if (ref.mounted) _notify(l10n.chatImageInputFailed);
    }
    return null;
  }

  /// 聊天输入框快捷键粘贴：剪贴板无图时返回 `handled: false` 让文本粘贴继续；
  /// 有图时先校验图床配置和大小限制，再决定附带预览或报错拦截。
  Future<ChatImagePasteResult> pasteChatImage() async {
    final l10n = ref.read(appLocalizationsProvider);
    Uint8List? bytes;
    try {
      bytes = await ref.read(imageInputProvider).readClipboardImageBytes();
    } on Exception {
      return (handled: false, image: null);
    }
    if (!ref.mounted || bytes == null || bytes.isEmpty) {
      return (handled: false, image: null);
    }
    if (!await _ensureImageHostConfigured(l10n)) {
      return (handled: true, image: null);
    }
    if (bytes.length > maxChatImageBytes()) {
      if (ref.mounted) {
        _notify(
          l10n.chatImageTooLargeWithLimit(formatByteSize(maxChatImageBytes())),
        );
      }
      return (handled: true, image: null);
    }
    return (
      handled: true,
      image: PickedChatImage(bytes: bytes, name: 'clipboard.png'),
    );
  }

  Future<bool> setMemberGroup(
    String uid,
    MemberGroupView group,
    bool enabled, {
    int? clientId,
  }) async {
    final matches = state.clients
        .where(
          (client) =>
              client.uid == uid && (clientId == null || client.id == clientId),
        )
        .toList();
    if (matches.length != 1) {
      _notify(ref.read(appLocalizationsProvider).kickTargetUnavailable);
      return false;
    }
    final target = (clientId: matches.single.id, uid: uid);
    final sent = await _run(
      () => ref
          .read(coreSessionProvider)
          .setMemberGroup(
            uid: uid,
            clientId: target.clientId,
            groupId: group.id,
            channelId: group.channelId,
            kind: group.kind,
            enabled: enabled,
          ),
    );
    if (sent && ref.mounted) {
      state = state.copyWith(accessRevision: state.accessRevision + 1);
    }
    return sent;
  }

  void _trackChannelTransfer(int epoch, int channelId, int transferId) {
    if (!ref.mounted) return;
    final key = (epoch, channelId);
    final existing = state.channelTransferIds[key] ?? const <int>[];
    if (existing.contains(transferId)) return;
    state = state.copyWith(
      channelTransferIds: {
        ...state.channelTransferIds,
        key: [...existing, transferId],
      },
    );
  }

  Map<(int, int), List<int>> _withoutChannelTransfer(
    Map<(int, int), List<int>> current,
    int transferId,
  ) {
    var changed = false;
    final next = <(int, int), List<int>>{};
    for (final entry in current.entries) {
      if (entry.value.contains(transferId)) {
        changed = true;
        final remaining = entry.value
            .where((id) => id != transferId)
            .toList(growable: false);
        if (remaining.isNotEmpty) {
          next[entry.key] = remaining;
        }
      } else {
        next[entry.key] = entry.value;
      }
    }
    return changed ? next : current;
  }

  Future<bool> saveChannelFile(
    int channelId,
    String remotePath,
    String name, {
    String? password,
    ValueChanged<int>? onStarted,
  }) async {
    final l10n = ref.read(appLocalizationsProvider);
    final epoch = state.connectionEpoch;
    final key = (epoch, channelId);
    final fileKey = (epoch, channelId, remotePath);
    if (!_inFlightDownloadKeys.add(fileKey)) return false;
    final target = (state.activeServerId, epoch);
    final export = ref.read(fileExportProvider);
    _activeDownloadCounts[key] = (_activeDownloadCounts[key] ?? 0) + 1;
    state = state.copyWith(
      activeFileDownloads: {...state.activeFileDownloads, key: null},
    );
    Directory? directory;
    try {
      final root = await getTemporaryDirectory();
      directory = await Directory(root.path).createTemp('flspeak-download-');
      if (!ref.mounted) return false;
      if (!state.connected ||
          target != (state.activeServerId, state.connectionEpoch)) {
        _notify(l10n.fileConnectionChanged);
        return false;
      }
      final path = '${directory.path}/download';
      final downloaded = await downloadChannelFile(
        channelId,
        remotePath,
        path,
        password: password,
        onStarted: (id) {
          if (ref.mounted && state.activeFileDownloads.containsKey(key)) {
            state = state.copyWith(
              activeFileDownloads: {...state.activeFileDownloads, key: id},
            );
          }
          onStarted?.call(id);
        },
      );
      if (!downloaded || !ref.mounted) return false;
      final saved = await export(path, name);
      if (saved && ref.mounted) {
        _notify(l10n.fileDownloadSaved, tone: NoticeTone.info);
      }
      return saved;
    } on CoreError_ChannelPasswordRequired {
      rethrow;
    } on Exception {
      if (ref.mounted) _notify(l10n.fileDownloadFailed);
      return false;
    } finally {
      _inFlightDownloadKeys.remove(fileKey);
      final remaining = (_activeDownloadCounts[key] ?? 1) - 1;
      if (remaining <= 0) {
        _activeDownloadCounts.remove(key);
        if (ref.mounted && state.activeFileDownloads.containsKey(key)) {
          final next = {...state.activeFileDownloads}..remove(key);
          state = state.copyWith(activeFileDownloads: next);
        }
      } else {
        _activeDownloadCounts[key] = remaining;
      }
      try {
        if (directory != null && await directory.exists()) {
          await directory.delete(recursive: true);
        }
      } on FileSystemException {
        if (ref.mounted) _notify(l10n.fileCleanupFailed);
      }
    }
  }

  Future<bool> downloadChannelFile(
    int channelId,
    String path,
    String localPath, {
    String? password,
    ValueChanged<int>? onStarted,
  }) async {
    final epoch = state.connectionEpoch;
    int? transferId;
    final started = await _run(() async {
      transferId = await ref
          .read(coreSessionProvider)
          .downloadFile(
            remotePath: path,
            localPath: localPath,
            channelId: channelId,
            password: password,
          );
    }, passwordPrompt: true);
    if (!started || !ref.mounted) return false;
    final id = transferId!;
    final transfer = state.transfers[id];
    if (transfer?.finished != true) {
      _trackChannelTransfer(epoch, channelId, id);
    }
    onStarted?.call(id);
    final reply = transfer?.finished == true
        ? (
            ok: transfer!.error == null && !transfer.cancelled,
            cancelled: transfer.cancelled,
          )
        : await _transferReplies
              .putIfAbsent(id, Completer<_TransferReply>.new)
              .future;
    if (ref.mounted) {
      if (reply.cancelled) {
        _notify(
          ref.read(appLocalizationsProvider).fileTransferCancelled,
          tone: NoticeTone.info,
        );
      } else if (!reply.ok) {
        _notify(ref.read(appLocalizationsProvider).fileDownloadFailed);
      }
    }
    return reply.ok;
  }

  Future<bool> uploadChannelFile(
    int channelId,
    String localPath,
    String remotePath, {
    String? password,
    bool overwrite = false,
    ValueChanged<int>? onStarted,
  }) async {
    final epoch = state.connectionEpoch;
    final int id;
    try {
      id = await ref
          .read(coreSessionProvider)
          .uploadFile(
            localPath: localPath,
            remotePath: remotePath,
            channelId: channelId,
            password: password,
            overwrite: overwrite,
          );
    } on CoreError_ChannelPasswordRequired {
      rethrow;
    } on CoreError_FileAlreadyExists {
      rethrow;
    } on CoreError catch (error) {
      if (ref.mounted) _notifyCoreError(error);
      return false;
    }
    if (!ref.mounted) return false;
    final transfer = state.transfers[id];
    if (transfer?.finished != true) {
      _trackChannelTransfer(epoch, channelId, id);
    }
    onStarted?.call(id);
    final reply = transfer?.finished == true
        ? (
            ok: transfer!.error == null && !transfer.cancelled,
            cancelled: transfer.cancelled,
          )
        : await _transferReplies
              .putIfAbsent(id, Completer<_TransferReply>.new)
              .future;
    if (ref.mounted) {
      final l10n = ref.read(appLocalizationsProvider);
      if (reply.cancelled) {
        _notify(l10n.fileTransferCancelled, tone: NoticeTone.info);
      } else if (reply.ok) {
        _notify(l10n.fileUploadSuccess, tone: NoticeTone.info);
      } else {
        _notify(l10n.fileUploadFailed);
      }
    }
    return reply.ok;
  }

  Future<void> cancelFileTransfer(int transferId) async {
    try {
      await ref.read(coreSessionProvider).cancelTransfer(id: transferId);
    } on CoreError_TransferCancelled {
      return;
    } on CoreError catch (error) {
      if (ref.mounted) _notifyCoreError(error);
    }
  }

  Future<bool> createChannelDirectory(
    int channelId,
    String path, {
    String? password,
  }) async {
    try {
      await ref
          .read(coreSessionProvider)
          .createDirectory(
            channelId: channelId,
            path: path,
            password: password,
          );
      return true;
    } on CoreError_ChannelPasswordRequired {
      rethrow;
    } on CoreError catch (error) {
      if (ref.mounted) _notifyCoreError(error);
      return false;
    }
  }

  Future<DirectorySummaryView?> inspectChannelDirectory(
    int channelId,
    String path, {
    String? password,
  }) async {
    try {
      return await ref
          .read(coreSessionProvider)
          .inspectDirectory(
            channelId: channelId,
            path: path,
            password: password,
          );
    } on CoreError_ChannelPasswordRequired {
      rethrow;
    } on CoreError catch (error) {
      if (ref.mounted) _notifyCoreError(error);
      return null;
    }
  }

  Future<BatchFileOperationView?> renameChannelFile(
    int channelId,
    String oldPath,
    String newPath, {
    required bool isDirectory,
    String? password,
  }) async {
    try {
      return await ref
          .read(coreSessionProvider)
          .renameFile(
            channelId: channelId,
            oldPath: oldPath,
            newPath: newPath,
            isDirectory: isDirectory,
            password: password,
          );
    } on CoreError_ChannelPasswordRequired {
      rethrow;
    } on CoreError catch (error) {
      if (ref.mounted) _notifyCoreError(error);
      return null;
    }
  }

  Future<BatchFileOperationView?> deleteChannelFile(
    int channelId,
    String path, {
    required bool isDirectory,
    String? password,
  }) async {
    try {
      return await ref
          .read(coreSessionProvider)
          .deleteFile(
            channelId: channelId,
            path: path,
            isDirectory: isDirectory,
            password: password,
          );
    } on CoreError_ChannelPasswordRequired {
      rethrow;
    } on CoreError catch (error) {
      if (ref.mounted) _notifyCoreError(error);
      return null;
    }
  }

  /// 按当前范围发送。频道范围要求已进入某个频道，否则拒绝发送而不是发错地方。
  Future<bool> sendMessage(String text) async {
    final message = text.trim();
    if (message.isEmpty) {
      return false;
    }

    if (!state.connected || state.busy) return false;

    final scope = state.chatScope;
    final targetId = switch (scope) {
      ChatScope.channel => state.selfChannelId,
      ChatScope.server => 0,
      ChatScope.direct => state.directRecipient?.id,
    };
    if (targetId == null) {
      final l10n = ref.read(appLocalizationsProvider);
      _notify(
        scope == ChatScope.direct
            ? l10n.chatRecipientUnavailable
            : l10n.chatChannelUnavailable,
      );
      return false;
    }

    return _run(
      () => ref
          .read(coreSessionProvider)
          .sendText(
            targetMode: scope.protocolMode,
            targetId: targetId,
            message: message,
          ),
    );
  }

  /// 让 Rust 重新协调频道与成员；两路数据可独立降级，由 CoreEvent 统一更新界面。
  Future<void> refresh() async {
    try {
      await ref.read(coreSessionProvider).requestSnapshot();
    } on CoreError catch (error) {
      _notifyCoreError(error);
    }
  }

  /// 遥测面板打开期间的按需采样。失败时保留现有探测数据，不打断连接。
  Future<void> sampleNetwork() async {
    if (!state.connected || _samplingNetwork) return;
    _samplingNetwork = true;
    try {
      await ref.read(coreSessionProvider).sampleNetwork();
    } on CoreError {
      // 服务器不允许查询连接信息时，面板继续显示已有的探测统计。
    } finally {
      _samplingNetwork = false;
    }
  }

  void setNetworkPanelPinned(bool pinned) {
    state = state.copyWith(networkPanelPinned: pinned);
  }

  /// 对未识别身份的私聊节点发起单播身份查询。
  Future<void> queryPeerIdentity(int targetClid) async {
    if (!state.connected) return;
    try {
      await ref
          .read(coreSessionProvider)
          .queryPeerIdentity(targetClid: targetClid);
    } on CoreError {
      // 对端不支持或服务器禁用 plugincmd 时静默降级为普通客户端。
    }
  }

  /// 按需向声明支持 `chat:slash_commands` 的节点拉取命令清单。
  Future<void> fetchBotCommands(int targetClid, String targetUid) async {
    if (!state.connected || targetUid.isEmpty) return;
    try {
      await ref
          .read(coreSessionProvider)
          .fetchBotCommands(targetClid: targetClid, targetUid: targetUid);
    } on CoreError {
      // 拉取失败不阻塞输入框。
    }
  }

  void _notifyCoreError(CoreError error) {
    if (ref.mounted) {
      _notify(describeCoreError(error, ref.read(appLocalizationsProvider)));
    }
  }

  void _notify(String message, {NoticeTone tone = NoticeTone.error}) {
    ref.read(noticeCenterProvider.notifier).show(message, tone: tone);
  }

  /// 连接失败或被拒：除了提示，还要给连接页一个可以监听的序号。
  void _notifyFailure(String message) {
    _notify(message);
    state = state.copyWith(failureSeq: state.failureSeq + 1);
  }

  /// 命令的统一外壳：置忙，把 `CoreError` 收敛成右上角提示。返回命令是否成功，
  /// 让需要的调用方（如加入频道）能据此回滚自己先做的界面假设。
  Future<bool> _run(
    Future<void> Function() action, {
    bool passwordPrompt = false,
    bool recordFailure = false,
  }) async {
    if (!ref.mounted) return false;
    _pendingActions++;
    state = state.copyWith(busy: true);
    try {
      await action();
      return ref.mounted;
    } on CoreError catch (error) {
      if (passwordPrompt &&
          (error is CoreError_ChannelPasswordRequired ||
              error is CoreError_ServerPasswordRequired)) {
        rethrow;
      }
      if (ref.mounted) {
        if (recordFailure) {
          _notifyFailure(
            describeCoreError(error, ref.read(appLocalizationsProvider)),
          );
        } else {
          _notifyCoreError(error);
        }
      }
      return false;
    } finally {
      _pendingActions--;
      if (ref.mounted) state = state.copyWith(busy: _pendingActions != 0);
    }
  }

  void _onEvent(CoreEvent event) {
    final next = _applyEvent(state, event, allowSideEffects: true);
    if (!identical(next, state)) {
      state = next;
    }
  }

  SessionView _applyEvent(
    SessionView current,
    CoreEvent event, {
    required bool allowSideEffects,
  }) {
    switch (event) {
      case CoreEvent_Network(:final telemetry):
        return current.connected
            ? current.copyWith(network: telemetry)
            : current;
      case CoreEvent_AccessChanged():
        return current.copyWith(accessRevision: current.accessRevision + 1);
      case CoreEvent_State(state: final next):
        if (next is CoreSessionState_Disconnected) {
          _awaitingDisconnect = false;
          _postHydrationTransferIds.clear();
          _activeDownloadCounts.clear();
          _inFlightDownloadKeys.clear();
          for (final reply in _transferReplies.values) {
            if (!reply.isCompleted) {
              reply.complete((ok: false, cancelled: false));
            }
          }
          _transferReplies.clear();
        }
        if (allowSideEffects) {
          if (next is! CoreSessionState_Connected) {
            _latestLevels = VoiceLevels.silent;
            _levels.add(_latestLevels);
            unawaited(ref.read(streamViewerProvider.notifier).closeSession());
            unawaited(
              ref
                  .read(streamPublisherProvider.notifier)
                  .stopScreenShare(notifyServer: false),
            );
          } else if (current.selfChannelId != null &&
              next.channelId != current.selfChannelId) {
            unawaited(ref.read(streamViewerProvider.notifier).closeSession());
            unawaited(
              ref
                  .read(streamPublisherProvider.notifier)
                  .stopScreenShare(notifyServer: false),
            );
          }
        }
        final nextView = switch (next) {
          CoreSessionState_Disconnected() => current.copyWith(
            network: null,
            networkPanelPinned: false,
            state: next,
            activeServerId: null,
            channels: const [],
            clients: const [],
            streams: const [],
            watchingStreamId: null,
            speaking: const {},
            selfSpeaking: false,
            typingPeers: const [],
            channelDescriptionRevisions: const {},
            identityUpgradeTarget: null,
            chatScope: ChatScope.server,
            directRecipientUid: null,
            directRecipientId: null,
            activeFileDownloads: const {},
            channelTransferIds: const {},
            hydratedActiveTransferCount: 0,
            busy: _pendingActions != 0,
          ),
          CoreSessionState_Connecting() => current.copyWith(
            network: null,
            networkPanelPinned: false,
            state: next,
            activeServerId: _awaitingDisconnect
                ? current.activeServerId
                : _connectingServerId,
            channels: const [],
            clients: const [],
            streams: const [],
            watchingStreamId: null,
            messages: const [],
            chatScope: ChatScope.server,
            directRecipientUid: null,
            directRecipientId: null,
            unreadScopes: const {},
            unreadPeers: const {},
            speaking: const {},
            selfSpeaking: false,
            typingPeers: const [],
            channelDescriptionRevisions: const {},
          ),
          CoreSessionState_Reconnecting() => current.copyWith(
            network: null,
            networkPanelPinned: false,
            state: next,
            activeServerId:
                current.activeServerId ??
                (_awaitingDisconnect ? null : _connectingServerId),
            channels: const [],
            clients: const [],
            streams: const [],
            watchingStreamId: null,
            speaking: const {},
            selfSpeaking: false,
            typingPeers: const [],
          ),
          _ => current.copyWith(
            state: next,
            activeServerId: _awaitingDisconnect || current.connected
                ? current.activeServerId
                : _connectingServerId ?? current.activeServerId,
            chatScope: next is CoreSessionState_Connected && !current.connected
                ? ChatScope.server
                : current.chatScope,
            connectionEpoch:
                next is CoreSessionState_Connected && !current.connected
                ? current.connectionEpoch + 1
                : current.connectionEpoch,
          ),
        };
        if (next is CoreSessionState_Connected && !_awaitingDisconnect) {
          _connectingServerId = null;
        }
        return nextView;
      case CoreEvent_Servers(:final profiles):
        _serversRevision++;
        return current.copyWith(servers: profiles);
      case CoreEvent_SecretsStoreState(:final locked):
        return current.copyWith(secretsLocked: locked);
      case CoreEvent_ConnectPasswordRequired(:final serverId, :final kind):
        return current.copyWith(
          pendingConnectPassword: (
            serverId: serverId,
            kind: kind,
            seq: _connectPasswordSeq++,
          ),
        );
      case CoreEvent_ServerIconUpdated(:final serverId, :final bytes):
        _serverIconsRevision++;
        final next = {...current.serverIconBytes};
        if (bytes != null) {
          next[serverId] = bytes;
        } else {
          next.remove(serverId);
        }
        return current.copyWith(serverIconBytes: Map.unmodifiable(next));
      case CoreEvent_AvatarUpdated(:final uid):
        if (allowSideEffects && current.connected && uid.isNotEmpty) {
          _avatarUpdates.add(uid);
        }
        return current;
      case CoreEvent_Snapshot(:final channels, :final clients):
        return current.copyWith(
          channels: channels,
          clients: sortClients(clients),
          accessRevision: current.accessRevision + 1,
        );
      case CoreEvent_Channels(:final channels):
        // 纯频道目录变更不推进 accessRevision，避免无关权限探针缓存失效。
        return current.copyWith(channels: channels);
      case CoreEvent_ChannelDescriptionsInvalidated(:final channelIds):
        if (channelIds.isEmpty) return current;
        final nextRevisions = {...current.channelDescriptionRevisions};
        for (final id in channelIds) {
          nextRevisions[id] = (nextRevisions[id] ?? 0) + 1;
        }
        return current.copyWith(
          channelDescriptionRevisions: Map.unmodifiable(nextRevisions),
        );
      case CoreEvent_Typing(:final peers):
        return current.copyWith(
          typingPeers: List<TypingPeerView>.unmodifiable(peers),
        );
      case CoreEvent_History(:final messages):
        for (final message in messages) {
          if (message.seq > _lastSeenMessageSeq) {
            _lastSeenMessageSeq = message.seq;
          }
        }
        return current.copyWith(
          messages: messages.map(ChatMessage.fromCore).toList(),
          unreadScopes: const {},
          unreadPeers: const {},
        );
      case CoreEvent_TextMessage(
        :final seq,
        :final from,
        :final fromUid,
        :final fromId,
        :final message,
        :final targetMode,
        :final targetId,
        :final peerUid,
        :final fromSelf,
        :final at,
      ):
        if (seq > 0 && seq <= _lastSeenMessageSeq) {
          return current;
        }
        if (seq > _lastSeenMessageSeq) {
          _lastSeenMessageSeq = seq;
        }
        final received = ChatMessage(
          seq: seq,
          from: from,
          fromUid: fromUid,
          fromId: fromId,
          text: message,
          at: DateTime.fromMillisecondsSinceEpoch(at),
          scope: ChatScope.fromProtocol(targetMode),
          targetId: targetId,
          peerUid: peerUid,
          fromSelf: fromSelf,
        );
        final unread = _unreadFor(current, received);
        final appended = [...current.messages, received];
        final limit = historyLimit();
        return current.copyWith(
          messages: appended.length > limit
              ? appended.sublist(appended.length - limit)
              : appended,
          unreadScopes: unread.scopes,
          unreadPeers: unread.peers,
        );
      case CoreEvent_Poked(:final from, :final message):
        if (allowSideEffects) {
          _notify(
            ref.read(appLocalizationsProvider).pokeReceived(from, message),
            tone: NoticeTone.info,
          );
        }
        return current;
      case CoreEvent_ClientJoined(:final client):
        return current.copyWith(
          clients: sortClients([
            ...current.clients.where((existing) => existing.id != client.id),
            client,
          ]),
        );
      case CoreEvent_ClientLeft(:final id):
        return current.copyWith(
          clients: current.clients.where((client) => client.id != id).toList(),
        );
      case CoreEvent_ClientMoved(:final client):
        if (allowSideEffects &&
            client.id == current.selfClientId &&
            client.channelId != current.selfChannelId) {
          unawaited(ref.read(streamViewerProvider.notifier).closeSession());
          unawaited(
            ref
                .read(streamPublisherProvider.notifier)
                .stopScreenShare(notifyServer: false),
          );
        }
        return current.copyWith(
          clients: sortClients([
            for (final existing in current.clients)
              if (existing.id == client.id) client else existing,
          ]),
        );
      case CoreEvent_ClientUpdated(:final client):
        return current.copyWith(
          clients: sortClients([
            for (final existing in current.clients)
              if (existing.id == client.id) client else existing,
          ]),
        );
      case CoreEvent_Kicked(
        :final kind,
        :final invokerName,
        :final reason,
        :final banDurationMs,
      ):
        if (allowSideEffects) {
          final text = describeKickedNotice(
            kind: kind,
            invokerName: invokerName,
            reason: reason,
            banDurationMs: banDurationMs,
            l10n: ref.read(appLocalizationsProvider),
          );
          _notify(text);
        }
        if (kind == CoreKickKind.channel) {
          return current;
        }
        return current.copyWith(
          identityUpgradeTarget: null,
          failureSeq: current.failureSeq + 1,
        );
      case CoreEvent_Voice(state: final voice):
        final nextView = current.copyWith(
          muted: voice.muted,
          deafened: voice.deafened,
          away: voice.away,
          pttMode: voice.pttMode,
          testingMic: voice.testingMic,
          micGainDb: voice.micGainDb,
          voiceInputReady: voice.inputReady,
          voiceOutputReady: voice.outputReady,
        );
        // 未连接时停止测试麦克风，电平立即归零。
        if (allowSideEffects &&
            current.testingMic &&
            !voice.testingMic &&
            !current.connected) {
          _latestLevels = VoiceLevels.silent;
          _levels.add(_latestLevels);
        }
        final message = voice.message;
        if (message == null) {
          _lastVoiceNotice = null;
        } else if (message != _lastVoiceNotice) {
          _lastVoiceNotice = message;
          if (allowSideEffects) {
            _notify(
              describeBackendNotice(
                message,
                ref.read(appLocalizationsProvider),
              ),
            );
          }
        }
        return nextView;
      case CoreEvent_AudioDevicesReset(:final input, :final output):
        if (allowSideEffects) {
          ref.read(audioDeviceResetBusProvider).add((
            input: input,
            output: output,
          ));
          _handleAndroidAudioDevicesReset(input: input, output: output);
        }
        return current;
      case CoreEvent_Speaking(:final clientIds):
        return current.copyWith(speaking: clientIds.toSet());
      case CoreEvent_SelfSpeaking(:final speaking):
        return current.copyWith(selfSpeaking: speaking);
      case CoreEvent_Levels(:final mic, :final received):
        // 断开后或非前台休眠期间可能仍有在途的轻量指标，避免重新点亮电平条。
        if (!allowSideEffects ||
            (!current.connected && !current.testingMic) ||
            ref.read(appPowerModeProvider) != AppPowerMode.foreground) {
          return current;
        }
        _latestLevels = VoiceLevels(mic: mic, received: received);
        _levels.add(_latestLevels);
        return current;
      case CoreEvent_IdentityUpgrade(:final to):
        if (allowSideEffects) {
          _notify(
            ref.read(appLocalizationsProvider).identityUpgrading(to),
            tone: NoticeTone.info,
          );
        }
        return current.copyWith(identityUpgradeTarget: to);
      case CoreEvent_IdentityUpgraded(:final level):
        if (allowSideEffects) {
          _notify(
            ref.read(appLocalizationsProvider).identityUpgraded(level),
            tone: NoticeTone.info,
          );
        }
        return current.copyWith(identityUpgradeTarget: null);
      case CoreEvent_TransferStarted(
        :final id,
        :final direction,
        :final remotePath,
        :final total,
      ):
        if (allowSideEffects) {
          _postHydrationTransferIds.add(id);
        }
        final transfers = {...current.transfers};
        if (transfers.length >= 32) {
          final old = transfers.keys
              .where((key) => transfers[key]!.finished)
              .firstOrNull;
          if (old != null) transfers.remove(old);
        }
        transfers[id] = FileTransfer(
          direction: direction,
          remotePath: remotePath,
          total: total,
        );
        return current.copyWith(transfers: transfers);
      case CoreEvent_TransferProgress(
        :final id,
        :final transferred,
        :final total,
      ):
        final transfer = current.transfers[id];
        if (transfer != null) {
          return current.copyWith(
            transfers: {
              ...current.transfers,
              id: FileTransfer(
                direction: transfer.direction,
                remotePath: transfer.remotePath,
                total: total > 0 ? total : transfer.total,
                transferred: transferred,
              ),
            },
          );
        }
        return current;
      case CoreEvent_TransferFinished(
        :final id,
        :final error,
        :final cancelled,
      ):
        final isPostHydration = _postHydrationTransferIds.remove(id);
        final transfer =
            current.transfers[id] ??
            const FileTransfer(remotePath: '', total: 0);
        final nextHydratedActiveCount =
            !isPostHydration && current.hydratedActiveTransferCount > 0
            ? current.hydratedActiveTransferCount - 1
            : current.hydratedActiveTransferCount;
        final nextView = current.copyWith(
          transfers: {
            ...current.transfers,
            id: FileTransfer(
              direction: transfer.direction,
              remotePath: transfer.remotePath,
              total: transfer.total,
              transferred: error == null && !cancelled
                  ? transfer.total
                  : transfer.transferred,
              finished: true,
              cancelled: cancelled,
              error: error,
            ),
          },
          channelTransferIds: _withoutChannelTransfer(
            current.channelTransferIds,
            id,
          ),
          hydratedActiveTransferCount: nextHydratedActiveCount,
        );
        if (allowSideEffects) {
          _transferReplies.remove(id)?.complete((
            ok: error == null && !cancelled,
            cancelled: cancelled,
          ));
        }
        return nextView;
      case CoreEvent_Streams(:final streams, :final watching):
        if (allowSideEffects) {
          unawaited(
            ref
                .read(streamViewerProvider.notifier)
                .syncStreams(streams: streams, watchingStreamId: watching),
          );
        }
        return current.copyWith(streams: streams, watchingStreamId: watching);
      case CoreEvent_StreamOffer(
        :final streamId,
        :final sourceClientId,
        :final sdp,
      ):
        if (current.watchingStreamId == null ||
            current.watchingStreamId == streamId) {
          if (allowSideEffects) {
            unawaited(
              ref
                  .read(streamViewerProvider.notifier)
                  .handleOffer(
                    streamId: streamId,
                    sourceClientId: sourceClientId,
                    sdp: sdp,
                  ),
            );
          }
          return current.copyWith(watchingStreamId: streamId);
        }
        return current;
      case CoreEvent_StreamIceCandidate(
        :final streamId,
        :final sourceClientId,
        :final sdp,
        :final mid,
        :final mLine,
      ):
        if (allowSideEffects) {
          unawaited(
            ref
                .read(streamViewerProvider.notifier)
                .handleRemoteIceCandidate(
                  streamId: streamId,
                  sourceClientId: sourceClientId,
                  sdp: sdp,
                  mid: mid,
                  mLine: mLine,
                ),
          );
        }
        return current;
      case CoreEvent_StreamEnded(:final streamId, :final reason):
        final nextView = current.watchingStreamId == streamId
            ? current.copyWith(watchingStreamId: null)
            : current;
        if (allowSideEffects) {
          unawaited(
            ref
                .read(streamViewerProvider.notifier)
                .handleStreamEnded(streamId: streamId, reason: reason),
          );
          final l10n = ref.read(appLocalizationsProvider);
          switch (reason) {
            case StreamEndReason.sourceStopped:
              _notify(l10n.streamEndedStopped, tone: NoticeTone.info);
            case StreamEndReason.rejected:
              _notify(l10n.streamEndedRejected);
            case StreamEndReason.removed:
              _notify(l10n.streamEndedRemoved, tone: NoticeTone.info);
            case StreamEndReason.sourceLeft:
            case StreamEndReason.sourceMoved:
            case StreamEndReason.selfMoved:
            case StreamEndReason.disconnected:
            case StreamEndReason.left:
              break;
          }
        }
        return nextView;
      case CoreEvent_ScreenSharePublished(:final streamId):
        if (allowSideEffects) {
          ref
              .read(streamPublisherProvider.notifier)
              .handlePublished(streamId: streamId);
        }
        return current;
      case CoreEvent_ScreenShareStopped():
        if (allowSideEffects) {
          unawaited(ref.read(streamPublisherProvider.notifier).handleStopped());
        }
        return current;
      case CoreEvent_StreamViewerJoinRequested(
        :final streamId,
        :final viewerClid,
      ):
        if (allowSideEffects) {
          unawaited(
            ref
                .read(streamPublisherProvider.notifier)
                .handleViewerJoinRequested(
                  streamId: streamId,
                  viewerClid: viewerClid,
                ),
          );
        }
        return current;
      case CoreEvent_PublisherSignalReceived(
        :final streamId,
        :final viewerClid,
        :final signal,
      ):
        if (allowSideEffects) {
          unawaited(
            ref
                .read(streamPublisherProvider.notifier)
                .handlePublisherSignal(
                  streamId: streamId,
                  viewerClid: viewerClid,
                  signal: signal,
                ),
          );
        }
        return current;
      case CoreEvent_StreamViewerLeft(:final streamId, :final viewerClid):
        if (allowSideEffects) {
          unawaited(
            ref
                .read(streamPublisherProvider.notifier)
                .handleViewerLeft(streamId: streamId, viewerClid: viewerClid),
          );
        }
        return current;
      case CoreEvent_Log(:final level, :final message):
        // 协议日志不进界面，避免刷屏；调试模式输出以便排查。
        if (allowSideEffects && kDebugMode) {
          debugPrint('[Backend/$level] $message');
        }
        return current;
      case CoreEvent_Denied(:final message):
        if (allowSideEffects) {
          _notify(
            describeBackendNotice(message, ref.read(appLocalizationsProvider)),
          );
        }
        return current.copyWith(failureSeq: current.failureSeq + 1);
      case CoreEvent_Failed(:final message):
        if (allowSideEffects) {
          _notify(
            describeBackendNotice(message, ref.read(appLocalizationsProvider)),
          );
        }
        if (current.connected) {
          return current;
        }
        return current.copyWith(
          identityUpgradeTarget: null,
          failureSeq: current.failureSeq + 1,
        );
    }
  }
}
