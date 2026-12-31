import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart' show PaintingBinding;
import 'package:flutter_webrtc/flutter_webrtc.dart' show SourceType;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flspeak_ffi/flspeak_ffi.dart';

import '../l10n/app_localizations.dart';
import 'audio_selection.dart';
import 'channel_display.dart';
import 'headless_tray.dart';
import 'identity/avatars.dart' show clearMemberAvatarCache;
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

part 'providers/session_android_bridge.dart';
part 'providers/session_connection_chat.dart';
part 'providers/session_voice_streams.dart';
part 'providers/session_media_transfers.dart';
part 'providers/session_events.dart';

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

/// 可重建媒体缓存根目录；测试未显式覆盖时回退至 `storePath` 同级 `cache/` 目录。
final cacheDirProvider = Provider<String>(
  (ref) => p.join(p.dirname(ref.watch(storePathProvider)), 'cache'),
);

/// 日志初始化失败的原因；null 表示文件日志可用。启动后提示一次。
final loggingFailureProvider = Provider<Object?>((ref) => null);

/// 启动阶段是否允许触发自动检查更新；测试可覆盖此标志验证启动更新流程。
final startupUpdateCheckEnabledProvider = Provider<bool>(
  (ref) => isRustLibInitialized,
);

const _displayVersionOverride = String.fromEnvironment('APP_DISPLAY_VERSION');

/// 解析当前构建的展示版本号：构建期通过 `--dart-define=APP_DISPLAY_VERSION=...`
/// 注入覆盖值（如 nightly），未注入时回退到 `baseVersion`（默认 Rust 侧 `CARGO_PKG_VERSION`）。
String resolveDisplayVersion({String? overrideVersion, String? baseVersion}) {
  final override = (overrideVersion ?? _displayVersionOverride).trim();
  if (override.isNotEmpty) return override;
  return baseVersion ?? appVersion();
}

/// 当前构建的展示版本号。未注入 `APP_DISPLAY_VERSION` 时以 Rust 侧 `CARGO_PKG_VERSION` 为准。
final appVersionProvider = Provider<String>((ref) => resolveDisplayVersion());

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

String _serverGroupsSignature(List<int> groups) {
  if (groups.isEmpty) return '';
  if (groups.length == 1) return '${groups[0]}';
  final sorted = List<int>.of(groups)..sort();
  return sorted.join(',');
}

final memberGroupsProvider = FutureProvider.autoDispose
    .family<List<MemberGroupView>, MemberGroupTarget>((ref, target) async {
      final targetState = ref.watch(
        sessionViewProvider.select((v) {
          ClientView? member;
          for (final client in v.clients) {
            if (client.id == target.clientId && client.uid == target.uid) {
              member = client;
              break;
            }
          }
          return (
            connected: v.connected,
            connectionEpoch: v.connectionEpoch,
            selfChannelId: v.selfChannelId,
            accessRevision: v.accessRevision,
            targetPresent: member != null,
            targetChannelId: member?.channelId,
            targetChannelGroupId: member?.channelGroupId,
            targetInheritedChannelId: member?.channelGroupInheritedChannelId,
            targetServerGroups: member == null
                ? null
                : _serverGroupsSignature(member.serverGroups),
          );
        }),
      );
      if (!targetState.connected) {
        throw const CoreError.connection(message: 'disconnected');
      }
      if (!targetState.targetPresent) {
        throw const CoreError.memberUnavailable();
      }
      return ref
          .read(coreSessionProvider)
          .memberGroups(uid: target.uid, clientId: target.clientId);
    }, retry: (retryCount, error) => null);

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

typedef _TransferReply = ({bool ok, bool cancelled});

Set<String> _clearPeerUnread(Set<String> peers, String? uid) {
  if (uid == null || !peers.contains(uid)) return peers;
  return {...peers}..remove(uid);
}

({Set<ChatScope> scopes, Set<String> peers, Map<int, int> channelCounts})
_unreadFor(SessionView view, ChatMessage message, {int? viewingChannelId}) =>
    SessionController.computeUnreadFor(
      view,
      message,
      viewingChannelId: viewingChannelId,
    );

abstract class _SessionControllerBase extends Notifier<SessionView> {
  final _transferReplies = <int, Completer<_TransferReply>>{};
  final _activeDownloadCounts = <(int, int), int>{};
  final _inFlightDownloadKeys = <(int, int, String)>{};
  final _levels = StreamController<VoiceLevels>.broadcast();
  final _avatarUpdates = StreamController<String>.broadcast(sync: true);
  VoiceLevels _latestLevels = VoiceLevels.silent;
  int _pendingActions = 0;
  int _serversRevision = 0;
  int _identitiesRevision = 0;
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
  final _pendingMemberAudio =
      <String, ({int volumeOffsetPercent, bool muted, bool persist})>{};
  final _syncingMemberAudio = <String>{};
  ({CoreSoundCuesSettings config, bool persist})? _pendingSoundCues;
  bool _syncingSoundCues = false;

  /// 最近一次已提示的语音错误；Voice 事件重复带同一句时不再刷新提示。
  String? _lastVoiceNotice;

  /// 最近一次已见或已折叠的聊天消息单调序号，用于无头重接后的未读判定与去重。
  int _lastSeenMessageSeq = 0;

  /// 自动重连建连密码弹窗事件的递增序号。
  int _connectPasswordSeq = 1;

  /// 视图初始化/水合完成之后才新建的文件传输 ID；其结束不得提前扣减 `hydratedActiveTransferCount`。
  final Set<int> _postHydrationTransferIds = <int>{};

  /// 当前前端是否停留在频道聊天视图（`null` 表示尚未挂载工作区聊天视图，`-1` 表示处于非聊天页签）。
  int? _viewingChannelId;
  bool _viewingChatActive = false;

  /// 仅在真实 `build()` 执行后持有会话句柄；测试子类重写 `build()` 时为空。
  CoreSession? _session;
  StreamSubscription<CoreEvent>? _eventSubscription;
  bool _eventsDetachedForUnload = false;

  int get lastSeenMessageSeq => _lastSeenMessageSeq;
  Stream<VoiceLevels> get levels => _levels.stream;
  Stream<String> get avatarUpdates => _avatarUpdates.stream;

  void _notifyScreenShareUnsupported() {
    ref
        .read(noticeCenterProvider.notifier)
        .showCode(NoticeCode.screenShareUnsupported, tone: NoticeTone.info);
  }

  void _notifyCoreError(CoreError error) {
    if (!ref.mounted) return;
    if (error is CoreError_ScreenShareUnsupported) {
      _notifyScreenShareUnsupported();
      return;
    }
    _notify(describeCoreError(error, ref.read(appLocalizationsProvider)));
  }

  void _notify(
    String message, {
    NoticeTone tone = NoticeTone.error,
    NoticeAction? action,
  }) {
    ref
        .read(noticeCenterProvider.notifier)
        .show(message, tone: tone, action: action);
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
      if (error is CoreError_ConnectCancelled ||
          error is CoreError_ConnectRejected ||
          error is CoreError_IdentityUpgradeStarted) {
        return false;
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

  void _closeEventStreams() {
    _levels.close();
    _avatarUpdates.close();
  }

  Future<void> setMuted(bool muted);
  Future<bool> disconnect();
  Future<bool> sendMessage(String text);
  Future<void> stopScreenShare();
  Future<bool> setAndroidMediaProjectionActive(bool active);
  void _handleAndroidAudioDevicesReset({
    required bool input,
    required bool output,
  });
  Map<(int, int), List<int>> _withoutChannelTransfer(
    Map<(int, int), List<int>> current,
    int transferId,
  );
  void _syncMirroredNicknameFrom(IdentityListView list);
}

/// 挂起事件流订阅的结果：正常取消、被外部中止信号打断，或超过取消超时阈值。
enum EventSuspendOutcome { completed, aborted, timedOut }

class SessionController extends _SessionControllerBase
    with
        _SessionAndroidBridgeMixin,
        _SessionConnectionChatMixin,
        _SessionVoiceStreamsMixin,
        _SessionMediaTransfersMixin,
        _SessionEventsMixin {
  /// 新消息落在当前查看范围之外时，记录来源给输入框范围按钮与频道树未读徽标。
  static ({
    Set<ChatScope> scopes,
    Set<String> peers,
    Map<int, int> channelCounts,
  })
  computeUnreadFor(
    SessionView view,
    ChatMessage message, {
    int? viewingChannelId,
  }) {
    if (message.fromSelf) {
      return (
        scopes: view.unreadScopes,
        peers: view.unreadPeers,
        channelCounts: view.unreadChannelCounts,
      );
    }
    switch (message.scope) {
      case ChatScope.channel:
        final channelId = message.targetId;
        final isViewingChannelChat =
            view.chatScope == ChatScope.channel &&
            (viewingChannelId == null ||
                (viewingChannelId > 0 && viewingChannelId == channelId));
        if (isViewingChannelChat) {
          return (
            scopes: view.unreadScopes,
            peers: view.unreadPeers,
            channelCounts: view.unreadChannelCounts,
          );
        }
        final nextChannelCounts = channelId > 0
            ? Map<int, int>.unmodifiable({
                ...view.unreadChannelCounts,
                channelId: (view.unreadChannelCounts[channelId] ?? 0) + 1,
              })
            : view.unreadChannelCounts;
        return (
          scopes: {...view.unreadScopes, ChatScope.channel},
          peers: view.unreadPeers,
          channelCounts: nextChannelCounts,
        );
      case ChatScope.server:
        if (view.chatScope == ChatScope.server) {
          return (
            scopes: view.unreadScopes,
            peers: view.unreadPeers,
            channelCounts: view.unreadChannelCounts,
          );
        }
        return (
          scopes: {...view.unreadScopes, ChatScope.server},
          peers: view.unreadPeers,
          channelCounts: view.unreadChannelCounts,
        );
      case ChatScope.direct:
        final peer = message.peerUid;
        if (peer.isEmpty ||
            (view.chatScope == ChatScope.direct &&
                peer == view.directRecipientUid)) {
          return (
            scopes: view.unreadScopes,
            peers: view.unreadPeers,
            channelCounts: view.unreadChannelCounts,
          );
        }
        return (
          scopes: view.unreadScopes,
          peers: {...view.unreadPeers, peer},
          channelCounts: view.unreadChannelCounts,
        );
    }
  }

  @override
  SessionView build() {
    _latestLevels = VoiceLevels.silent;
    _pendingActions = 0;
    _serversRevision = 0;
    _identitiesRevision = 0;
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
    _pendingMemberAudio.clear();
    _syncingMemberAudio.clear();
    _pendingSoundCues = null;
    _syncingSoundCues = false;
    _postHydrationTransferIds.clear();
    _activeDownloadCounts.clear();
    _inFlightDownloadKeys.clear();
    _viewingChannelId = null;
    _viewingChatActive = false;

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
    ref.onDispose(_closeEventStreams);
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
      final devicesChangedSub = androidAudioRouting.devicesChanged.listen(
        (_) => _handleAndroidAudioDevicesChanged(),
      );
      ref.onDispose(devicesChangedSub.cancel);
      listenSelf((previous, next) {
        if (previous != null &&
            previous.connected == next.connected &&
            previous.reconnecting == next.reconnecting &&
            previous.testingMic == next.testingMic &&
            previous.muted == next.muted &&
            previous.deafened == next.deafened) {
          return;
        }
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
      if (initialView.activeIdentity != null) {
        unawaited(_syncMirroredNicknameAfterBuild());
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

    // 初始档案与身份在 spawn 时就广播过一次，广播通道不补发给订阅者；订阅后主动拉一遍，
    // 否则打开应用时已保存的服务器与身份列表要等下一次增删才会出现。
    unawaited(_loadServers(session));
    unawaited(_loadIdentities(session));
    unawaited(_loadServerIcons(session));
    return const SessionView();
  }

  static const Duration _eventCancelTimeout = Duration(seconds: 2);

  /// 卸载桌面 UI 引擎前先通知 Rust 退出转发循环并关闭底层端口，再取消订阅，
  /// 避免 `async*` 挂起在 `await for` 时死锁；支持外部中止信号立即唤醒，超时则返回明确状态
  /// 并兜底吞掉竞争失利后的晚到取消错误，避免成为未捕获 Zone 异常。
  Future<EventSuspendOutcome> suspendEventsForEngineUnload({
    Future<void>? abortSignal,
  }) async {
    if (!ref.mounted) {
      return EventSuspendOutcome.aborted;
    }
    final session = _session ?? ref.read<CoreSession>(coreSessionProvider);
    session.detachView();
    final subscription = _eventSubscription;
    _eventSubscription = null;
    _eventsDetachedForUnload = true;
    if (subscription == null) {
      return EventSuspendOutcome.completed;
    }
    final completer = Completer<EventSuspendOutcome>();
    final cancelFuture = subscription.cancel();
    unawaited(
      cancelFuture.then<void>(
        (_) {
          if (!completer.isCompleted) {
            completer.complete(EventSuspendOutcome.completed);
          }
        },
        onError: (Object error, StackTrace stackTrace) {
          if (!completer.isCompleted) {
            completer.completeError(error, stackTrace);
          }
        },
      ),
    );
    if (abortSignal != null) {
      unawaited(
        abortSignal.then<void>(
          (_) {
            if (!completer.isCompleted) {
              completer.complete(EventSuspendOutcome.aborted);
            }
          },
          onError: (Object _, StackTrace _) {
            if (!completer.isCompleted) {
              completer.complete(EventSuspendOutcome.aborted);
            }
          },
        ),
      );
    }
    final timer = Timer(_eventCancelTimeout, () {
      if (!completer.isCompleted) {
        completer.complete(EventSuspendOutcome.timedOut);
      }
    });
    try {
      return await completer.future;
    } finally {
      timer.cancel();
    }
  }

  /// 原生端拒绝卸载或卸载前取消时恢复事件流订阅，并尽量通过一次 hydrate 补齐期间变更。
  Future<void> resumeEventsAfterEngineUnloadRejected() async {
    if (!ref.mounted || !_eventsDetachedForUnload) {
      return;
    }
    final session = _session;
    if (session == null) {
      _eventsDetachedForUnload = false;
      return;
    }
    final buffered = <CoreEvent>[];
    var hydrating = true;
    final previous = _eventSubscription;
    final currentSubscription = session.events().listen((event) {
      if (hydrating) {
        buffered.add(event);
      } else {
        _onEvent(event);
      }
    });
    _eventSubscription = currentSubscription;
    _eventsDetachedForUnload = false;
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
      _syncMirroredNicknameFromView(next);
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
}
