import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/app_localizations.dart';
import '../app_shutdown.dart';
import '../channel_display.dart';
import '../logging/logger.dart';
import '../models.dart';
import '../power_mode.dart';
import '../preferences.dart';
import '../providers.dart';
import 'desktop_window.dart';

/// 当前目标平台是否支持桌面系统托盘 / 菜单栏常驻（Windows / macOS / Linux）。
bool isDesktopTrayPlatform() =>
    !kIsWeb &&
    switch (defaultTargetPlatform) {
      TargetPlatform.macOS ||
      TargetPlatform.windows ||
      TargetPlatform.linux => true,
      TargetPlatform.android ||
      TargetPlatform.iOS ||
      TargetPlatform.fuchsia => false,
    };

/// 桌面系统托盘单色状态图标档位（会话活动时优先级：`away > deafened > muted > online`）。
enum DesktopTrayIconState {
  disconnected('disconnected'),
  online('online'),
  muted('muted'),
  deafened('deafened'),
  away('away');

  const DesktopTrayIconState(this.wireId);

  final String wireId;
}

/// 按当前会话与语音状态确定托盘单色图标档位。
DesktopTrayIconState resolveDesktopTrayIconState(SessionView view) {
  if (!view.connected && !view.reconnecting) {
    return DesktopTrayIconState.disconnected;
  }
  if (view.away) {
    return DesktopTrayIconState.away;
  }
  if (view.deafened) {
    return DesktopTrayIconState.deafened;
  }
  if (view.muted) {
    return DesktopTrayIconState.muted;
  }
  return DesktopTrayIconState.online;
}

/// 桌面系统托盘可触发的交互动作。
enum DesktopTrayAction {
  primaryClick('primaryClick'),
  showWindow('showWindow'),
  toggleMic('toggleMic'),
  toggleSpeaker('toggleSpeaker'),
  toggleAway('toggleAway'),
  disconnect('disconnect'),
  quit('quit');

  const DesktopTrayAction(this.wireId);

  final String wireId;

  static DesktopTrayAction? fromWire(Object? raw) {
    for (final value in values) {
      if (value.wireId == raw) {
        return value;
      }
    }
    return null;
  }
}

/// 单个托盘菜单项快照（由 Dart 统一生成，原生层只负责渲染与转发动作）。
@immutable
class DesktopTrayMenuItem {
  const DesktopTrayMenuItem({
    required this.id,
    required this.label,
    this.enabled = true,
    this.separator = false,
  });

  const DesktopTrayMenuItem.separator()
    : id = '',
      label = '',
      enabled = false,
      separator = true;

  final String id;
  final String label;
  final bool enabled;
  final bool separator;

  Map<String, Object?> toArguments() => <String, Object?>{
    'id': id,
    'label': label,
    'enabled': enabled,
    'separator': separator,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is DesktopTrayMenuItem &&
          other.id == id &&
          other.label == label &&
          other.enabled == enabled &&
          other.separator == separator;

  @override
  int get hashCode => Object.hash(id, label, enabled, separator);
}

/// 同步至桌面原生托盘的菜单、图标状态与标题文本快照。
@immutable
class DesktopTrayMenuState {
  const DesktopTrayMenuState({
    required this.title,
    required this.iconState,
    required this.items,
  });

  final String title;
  final DesktopTrayIconState iconState;
  final List<DesktopTrayMenuItem> items;

  Map<String, Object?> toArguments() => <String, Object?>{
    'tooltip': title,
    'iconState': iconState.wireId,
    'items': <Map<String, Object?>>[
      for (final item in items) item.toArguments(),
    ],
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is DesktopTrayMenuState &&
          other.title == title &&
          other.iconState == iconState &&
          listEquals(other.items, items);

  @override
  int get hashCode => Object.hash(title, iconState, Object.hashAll(items));
}

/// 按当前会话状态与生效语言构造托盘单色图标状态与直达动作菜单。
DesktopTrayMenuState buildDesktopTrayMenuState({
  required SessionView view,
  required AppLocalizations l10n,
}) {
  final iconState = resolveDesktopTrayIconState(view);
  final hasActiveSession = view.connected || view.reconnecting;
  if (!hasActiveSession) {
    return DesktopTrayMenuState(
      title: l10n.appName,
      iconState: iconState,
      items: <DesktopTrayMenuItem>[
        DesktopTrayMenuItem(
          id: DesktopTrayAction.showWindow.wireId,
          label: l10n.trayShowWindow,
        ),
        const DesktopTrayMenuItem.separator(),
        DesktopTrayMenuItem(
          id: DesktopTrayAction.quit.wireId,
          label: l10n.trayQuit,
        ),
      ],
    );
  }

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

  final String statusLabel;
  if (view.reconnecting) {
    statusLabel = l10n.sessionNotificationStatusCombined(
      serverName,
      l10n.sessionNotificationStatusReconnecting,
    );
  } else if (channelName != null && channelName.isNotEmpty) {
    statusLabel = l10n.sessionNotificationTitle(serverName, channelName);
  } else {
    statusLabel = serverName;
  }

  return DesktopTrayMenuState(
    title: l10n.sessionNotificationTitle(l10n.appName, serverName),
    iconState: iconState,
    items: <DesktopTrayMenuItem>[
      DesktopTrayMenuItem(
        id: DesktopTrayAction.showWindow.wireId,
        label: l10n.trayShowWindow,
      ),
      const DesktopTrayMenuItem.separator(),
      DesktopTrayMenuItem(id: 'status', label: statusLabel, enabled: false),
      DesktopTrayMenuItem(
        id: DesktopTrayAction.toggleMic.wireId,
        label: view.muted ? l10n.trayUnmuteMic : l10n.trayMuteMic,
        enabled: view.connected,
      ),
      DesktopTrayMenuItem(
        id: DesktopTrayAction.toggleSpeaker.wireId,
        label: view.deafened ? l10n.trayUnmuteSpeaker : l10n.trayMuteSpeaker,
        enabled: view.connected,
      ),
      DesktopTrayMenuItem(
        id: DesktopTrayAction.toggleAway.wireId,
        label: view.away ? l10n.trayUnsetAway : l10n.traySetAway,
        enabled: view.connected,
      ),
      DesktopTrayMenuItem(
        id: DesktopTrayAction.disconnect.wireId,
        label: l10n.sessionNotificationDisconnect,
      ),
      const DesktopTrayMenuItem.separator(),
      DesktopTrayMenuItem(
        id: DesktopTrayAction.quit.wireId,
        label: l10n.trayQuit,
      ),
    ],
  );
}

/// 桌面系统托盘原生通道抽象，便于单测注入确定性替身。
abstract interface class DesktopTrayGateway {
  bool get isSupported;

  void setHandler({
    void Function(DesktopTrayAction action)? onAction,
    void Function(bool available)? onAvailabilityChanged,
    void Function(bool hidden)? onTrayHiddenChanged,
  });

  Future<bool> initialize({
    required bool closeToTray,
    required DesktopTrayMenuState menu,
  });

  Future<void> setCloseToTray(bool enabled);

  Future<void> updateMenu(DesktopTrayMenuState menu);

  Future<bool> isAvailable();

  Future<bool> canUnloadEngine();

  Future<bool> unloadEngine();

  Future<void> showWindow();

  Future<void> quit();
}

/// `flspeak/tray` 原生方法通道实现（Windows / macOS / Linux 桌面 runner 承接）。
class DesktopTrayChannel implements DesktopTrayGateway {
  const DesktopTrayChannel({MethodChannel? channel})
    : _channel = channel ?? _defaultChannel;

  static const MethodChannel _defaultChannel = MethodChannel('flspeak/tray');

  final MethodChannel _channel;

  @override
  bool get isSupported => isDesktopTrayPlatform();

  @override
  void setHandler({
    void Function(DesktopTrayAction action)? onAction,
    void Function(bool available)? onAvailabilityChanged,
    void Function(bool hidden)? onTrayHiddenChanged,
  }) {
    if (!isSupported) {
      return;
    }
    if (onAction == null &&
        onAvailabilityChanged == null &&
        onTrayHiddenChanged == null) {
      _channel.setMethodCallHandler(null);
      return;
    }
    _channel.setMethodCallHandler((call) async {
      final args = call.arguments;
      switch (call.method) {
        case 'onAction':
          final rawId = args is Map ? args['id'] : args;
          final action = DesktopTrayAction.fromWire(rawId);
          if (action != null) {
            onAction?.call(action);
          }
          return null;
        case 'onAvailabilityChanged':
          final rawAvailable = args is Map ? args['available'] : args;
          if (rawAvailable is bool) {
            onAvailabilityChanged?.call(rawAvailable);
          }
          return null;
        case 'onTrayHiddenChanged':
          final rawHidden = args is Map ? args['hidden'] : args;
          if (rawHidden is bool) {
            onTrayHiddenChanged?.call(rawHidden);
          }
          return null;
      }
      return null;
    });
  }

  @override
  Future<bool> initialize({
    required bool closeToTray,
    required DesktopTrayMenuState menu,
  }) async {
    if (!isSupported) {
      return false;
    }
    try {
      return await _channel.invokeMethod<bool>('initialize', <String, Object?>{
            'closeToTray': closeToTray,
            ...menu.toArguments(),
          }) ??
          false;
    } on MissingPluginException {
      logWarn(
        'desktop system tray channel missing on native runner',
        target: 'app',
      );
      return false;
    } on PlatformException catch (error) {
      logWarn(
        'failed to initialize desktop system tray',
        target: 'app',
        error: error,
      );
      return false;
    }
  }

  @override
  Future<void> setCloseToTray(bool enabled) async {
    if (!isSupported) {
      return;
    }
    try {
      await _channel.invokeMethod<void>('setCloseToTray', enabled);
    } on MissingPluginException {
      return;
    } on PlatformException catch (error) {
      logWarn(
        'failed to update desktop close-to-tray preference',
        target: 'app',
        error: error,
      );
    }
  }

  @override
  Future<void> updateMenu(DesktopTrayMenuState menu) async {
    if (!isSupported) {
      return;
    }
    try {
      await _channel.invokeMethod<void>('updateMenu', menu.toArguments());
    } on MissingPluginException {
      return;
    } on PlatformException catch (error) {
      logWarn(
        'failed to update desktop system tray menu',
        target: 'app',
        error: error,
      );
    }
  }

  @override
  Future<bool> isAvailable() async {
    if (!isSupported) {
      return false;
    }
    try {
      return await _channel.invokeMethod<bool>('isAvailable') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<bool> canUnloadEngine() async {
    if (!isSupported) {
      return false;
    }
    try {
      return await _channel.invokeMethod<bool>('canUnloadEngine') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<bool> unloadEngine() async {
    if (!isSupported) {
      return false;
    }
    try {
      return await _channel.invokeMethod<bool>('unloadEngine') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<void> showWindow() async {
    if (!isSupported) {
      return;
    }
    try {
      await _channel.invokeMethod<void>('showWindow');
    } on MissingPluginException {
      return;
    } on PlatformException catch (error) {
      logWarn(
        'failed to show main window from system tray',
        target: 'app',
        error: error,
      );
    }
  }

  @override
  Future<void> quit() async {
    if (!isSupported) {
      return;
    }
    try {
      await _channel.invokeMethod<void>('quit');
    } on MissingPluginException {
      return;
    } on PlatformException catch (error) {
      logWarn(
        'failed to trigger explicit quit through system tray channel',
        target: 'app',
        error: error,
      );
    }
  }
}

/// 桌面托盘运行态快照。
@immutable
class DesktopTrayState {
  const DesktopTrayState({
    this.available = false,
    this.trayHidden = false,
    this.closeToTray = true,
    this.quitting = false,
  });

  final bool available;
  final bool trayHidden;
  final bool closeToTray;
  final bool quitting;

  /// 关闭主窗口时是否应拦截并隐藏至托盘；无可达托盘宿主或正在显式退出时绝不拦截。
  bool get shouldInterceptClose => closeToTray && available && !quitting;

  DesktopTrayState copyWith({
    bool? available,
    bool? trayHidden,
    bool? closeToTray,
    bool? quitting,
  }) {
    return DesktopTrayState(
      available: available ?? this.available,
      trayHidden: trayHidden ?? this.trayHidden,
      closeToTray: closeToTray ?? this.closeToTray,
      quitting: quitting ?? this.quitting,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is DesktopTrayState &&
          other.available == available &&
          other.trayHidden == trayHidden &&
          other.closeToTray == closeToTray &&
          other.quitting == quitting;

  @override
  int get hashCode => Object.hash(available, trayHidden, closeToTray, quitting);
}

final desktopTrayGatewayProvider = Provider<DesktopTrayGateway>(
  (ref) => const DesktopTrayChannel(),
);

/// 显式退出前执行的收尾回调，默认落盘偏好并关闭前后端日志管道；单测可覆盖。
final desktopTrayQuitCleanupProvider = Provider<Future<void> Function()>(
  (ref) =>
      () => shutdownAppPipelines(ref.read(preferencesStoreProvider)),
);

final desktopTrayProvider =
    NotifierProvider<DesktopTrayController, DesktopTrayState>(
      DesktopTrayController.new,
    );

/// 桌面系统托盘控制器：响应式同步偏好、会话状态与多语言菜单，并闭环联动低占用休眠状态机。
class DesktopTrayController extends Notifier<DesktopTrayState> {
  late DesktopTrayGateway _gateway;
  DesktopTrayMenuState? _lastSyncedMenu;
  bool _initialized = false;
  int _availabilitySeq = 0;

  @override
  DesktopTrayState build() {
    _gateway = ref.watch(desktopTrayGatewayProvider);
    _lastSyncedMenu = null;
    _initialized = false;
    _availabilitySeq = 0;

    final closeToTray = ref.read(preferencesProvider).closeToTray;
    final initialState = DesktopTrayState(closeToTray: closeToTray);

    if (!_gateway.isSupported) {
      return initialState;
    }

    _gateway.setHandler(
      onAction: _handleAction,
      onAvailabilityChanged: _handleAvailabilityChanged,
      onTrayHiddenChanged: _handleTrayHiddenChanged,
    );
    WindowChrome.isVisible.addListener(_handleWindowVisibleChanged);

    // 先订阅 appLocalizationsProvider，确保 preferencesProvider 变更时先将其标脏，
    // 随后的 locale 监听同步读取即可直接获得新语言词条。
    ref.listen<AppLocalizations>(appLocalizationsProvider, (previous, next) {
      _syncMenuIfChanged();
    });

    ref.listen<bool>(preferencesProvider.select((prefs) => prefs.closeToTray), (
      previous,
      next,
    ) {
      if (!ref.mounted) return;
      state = state.copyWith(closeToTray: next);
      if (_initialized) {
        unawaited(_gateway.setCloseToTray(next));
      }
    });

    ref.listen<String?>(preferencesProvider.select((prefs) => prefs.locale), (
      previous,
      next,
    ) {
      _syncMenuIfChanged();
    });

    ref.listen<
      (
        bool,
        bool,
        String?,
        String,
        String,
        int,
        int?,
        String?,
        bool,
        bool,
        bool,
      )
    >(
      sessionViewProvider.select((view) {
        final server = view.activeServer;
        final channelId = view.selfChannelId;
        final channel = channelId == null ? null : view.channelById(channelId);
        final channelName = channel == null
            ? null
            : channelDisplayName(channel);
        return (
          view.connected,
          view.reconnecting,
          view.activeServerId,
          server?.label ?? '',
          server?.host ?? '',
          server?.port ?? 0,
          channelId,
          channelName,
          view.muted,
          view.deafened,
          view.away,
        );
      }),
      (previous, next) {
        _syncMenuIfChanged();
      },
    );

    ref.onDispose(() {
      WindowChrome.isVisible.removeListener(_handleWindowVisibleChanged);
      _gateway.setHandler();
    });

    final initialMenu = _currentMenu();
    _lastSyncedMenu = initialMenu;
    unawaited(_initialize(closeToTray: closeToTray, menu: initialMenu));
    return initialState;
  }

  DesktopTrayMenuState _currentMenu() => buildDesktopTrayMenuState(
    view: ref.read(sessionViewProvider),
    l10n: ref.read(appLocalizationsProvider),
  );

  Future<void> _initialize({
    required bool closeToTray,
    required DesktopTrayMenuState menu,
  }) async {
    final availabilitySeq = _availabilitySeq;
    final available = await _gateway.initialize(
      closeToTray: closeToTray,
      menu: menu,
    );
    if (!ref.mounted) return;
    _initialized = true;
    if (_availabilitySeq == availabilitySeq && state.available != available) {
      state = state.copyWith(available: available);
    }
    if (state.closeToTray != closeToTray) {
      unawaited(_gateway.setCloseToTray(state.closeToTray));
    }
    final latestMenu = _currentMenu();
    if (latestMenu != menu) {
      _lastSyncedMenu = latestMenu;
      unawaited(_gateway.updateMenu(latestMenu));
    }
  }

  void _syncMenuIfChanged() {
    if (!ref.mounted || !_gateway.isSupported) return;
    final nextMenu = _currentMenu();
    if (nextMenu == _lastSyncedMenu) {
      return;
    }
    _lastSyncedMenu = nextMenu;
    if (_initialized) {
      unawaited(_gateway.updateMenu(nextMenu));
    }
  }

  void _handleWindowVisibleChanged() {
    if (!ref.mounted) return;
    if (WindowChrome.isVisible.value && state.trayHidden) {
      state = state.copyWith(trayHidden: false);
      ref.read(appPowerModeProvider.notifier).setTrayHidden(false);
    }
  }

  void _handleAvailabilityChanged(bool available) {
    if (!ref.mounted) return;
    _availabilitySeq++;
    final wasTrayHidden = state.trayHidden;
    state = state.copyWith(available: available);
    // 防后台僵尸进程：托盘宿主在窗口隐藏期间消失时立即唤回主窗口。
    if (!available && wasTrayHidden && !state.quitting) {
      unawaited(restoreWindow());
    }
  }

  void _handleTrayHiddenChanged(bool hidden) {
    if (!ref.mounted) return;
    if (state.trayHidden != hidden) {
      state = state.copyWith(trayHidden: hidden);
    }
    ref.read(appPowerModeProvider.notifier).setTrayHidden(hidden);
  }

  void _handleAction(DesktopTrayAction action) {
    if (!ref.mounted) return;
    switch (action) {
      case DesktopTrayAction.primaryClick:
      case DesktopTrayAction.showWindow:
        unawaited(restoreWindow());
      case DesktopTrayAction.toggleMic:
        final view = ref.read(sessionViewProvider);
        if (view.connected) {
          unawaited(
            ref.read(sessionViewProvider.notifier).setMuted(!view.muted),
          );
        }
      case DesktopTrayAction.toggleSpeaker:
        final view = ref.read(sessionViewProvider);
        if (view.connected) {
          unawaited(
            ref.read(sessionViewProvider.notifier).setDeafened(!view.deafened),
          );
        }
      case DesktopTrayAction.toggleAway:
        final view = ref.read(sessionViewProvider);
        if (view.connected) {
          unawaited(ref.read(sessionViewProvider.notifier).setAway(!view.away));
        }
      case DesktopTrayAction.disconnect:
        final view = ref.read(sessionViewProvider);
        if (view.connected || view.reconnecting) {
          unawaited(ref.read(sessionViewProvider.notifier).disconnect());
        }
      case DesktopTrayAction.quit:
        unawaited(quitApp());
    }
  }

  /// 从托盘恢复显示并聚焦主窗口，同步解除休眠隐藏标志。
  Future<void> restoreWindow() async {
    if (!ref.mounted || !_gateway.isSupported) return;
    if (state.trayHidden) {
      state = state.copyWith(trayHidden: false);
    }
    ref.read(appPowerModeProvider.notifier).setTrayHidden(false);
    await _gateway.showWindow();
  }

  /// 显式退出入口：先刷新并关闭日志管道，再通知原生层绕过关闭拦截退出进程。
  Future<void> quitApp() async {
    if (!ref.mounted || !_gateway.isSupported || state.quitting) return;
    state = state.copyWith(quitting: true);
    await ref.read(desktopTrayQuitCleanupProvider)();
    if (!ref.mounted) return;
    await _gateway.quit();
  }
}
