// Adapted from FlClash (be84736, GPL-3.0): lib/manager/theme_manager.dart. See assets/THIRD_PARTY_NOTICES.txt.

import 'dart:async';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart' hide AlertDialog;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flspeak_ffi/flspeak_ffi.dart'
    show ConnectPasswordKindView, ServerProfileView, UpdateStateView;

import 'core/app_shutdown.dart';
import 'core/headless_tray.dart';
import 'core/hotkey_runtime.dart';
import 'core/hotkeys.dart';
import 'core/identity/identity.dart';
import 'core/logging/logger.dart';
import 'core/notices.dart';
import 'core/platform/android_app_lifecycle.dart';
import 'core/platform/android_dns_sync.dart';
import 'core/platform/desktop_tray.dart';
import 'core/platform/desktop_window.dart';
import 'core/platform/global_hotkey.dart';
import 'core/power_mode.dart';
import 'core/preferences.dart';
import 'core/providers.dart';
import 'core/session_bootstrap.dart';
import 'core/stream_publisher.dart';
import 'core/update_check.dart';
import 'features/connect/widgets/connect_auth_dialog.dart';
import 'features/settings/settings_page.dart';
import 'features/workspace/widgets/screen_share_picker_dialog.dart';
import 'features/workspace/widgets/stream_viewer_pip_overlay.dart';
import 'l10n/app_localizations.dart';
import 'localization.dart';
import 'router.dart';
import 'theme/app_theme.dart';
import 'widgets/prism.dart';
import 'widgets/update_dialog.dart';
import 'widgets/window_header.dart';

class TsClientApp extends ConsumerStatefulWidget {
  const TsClientApp({super.key});

  @override
  ConsumerState<TsClientApp> createState() => _TsClientAppState();
}

class _TsClientAppState extends ConsumerState<TsClientApp>
    with WidgetsBindingObserver {
  static const _hotkey = GlobalHotkey();

  /// 按住水位：原生全局事件与应用内兜底会对同一次按键各报一次，靠它去重。
  bool _pttDown = false;

  /// 应用内按键激活按住说话时记录的键码：松开该键或失焦时无条件释放，
  /// 不受松开瞬间修饰键状态或异步全局注册完成的影响，也不误响应其他组合键松开。
  int? _inAppPttKeyId;

  /// 原生热键批量同步是否仍在途：在途期间原生层已注销旧监听，应用内兜底继续生效。
  bool _syncInFlight = false;

  /// 按指针 ID 记录桌面应用内上一次鼠标按钮掩码，以位差识别多键并按时的侧键按下与松开。
  final Map<int, int> _pointerButtons = <int, int>{};

  /// 热键子系统开关：仅 Windows / macOS / Linux 桌面三端启用；Android 完全关闭。
  bool _hotkeysEnabled = false;

  /// 全局「按住说话」监听已生效。生效期间切走窗口也要继续说话，所以生命周期
  /// 收尾只在应用内兜底时执行——那种模式失焦后收不到 keyup，不收尾会一直
  /// 卡在发送状态。
  bool _nativePttRegistered = false;
  int _registrationRevision = 0;
  Map<HotkeyAction, HotkeyBinding>? _lastBindings;
  SessionController? _pttOwner;
  HotkeyStatusesController? _hotkeyStatusesController;
  HeldPhysicalHotkeyController? _heldPhysicalHotkeyController;
  bool _isHeadlessUnload = false;
  String? _lastNotifiedHotkeyFailure;
  String? _notifiedUpdateVersion;
  bool _handlingConnectPassword = false;
  bool _togglingScreenShareHotkey = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _heldPhysicalHotkeyController = ref.read(
      heldPhysicalHotkeyProvider.notifier,
    );
    ref.listenManual<bool>(
      headlessTrayUnloadProvider.select((state) => state.unloading),
      (previous, unloading) {
        _isHeadlessUnload = unloading;
      },
      fireImmediately: true,
    );
    ref.listenManual<AppPowerMode>(appPowerModeProvider, (previous, next) {
      if (next == AppPowerMode.deepSleep &&
          previous != AppPowerMode.deepSleep) {
        final imageCache = PaintingBinding.instance.imageCache;
        imageCache.clear();
        imageCache.clearLiveImages();
      } else if (previous == AppPowerMode.deepSleep &&
          next != AppPowerMode.deepSleep) {
        unawaited(AndroidDnsSync.refresh());
      }
    });
    _hotkeysEnabled = isDesktopHotkeyPlatform();
    ref.listenManual<bool>(
      desktopTrayProvider.select((state) => state.quitting),
      (previous, quitting) {
        if (quitting) {
          unawaited(_cleanupHotkeysForExit());
        }
      },
    );
    if (_hotkeysEnabled) {
      HardwareKeyboard.instance.addHandler(_handleInAppKey);
      GestureBinding.instance.pointerRouter.addGlobalRoute(_handleInAppPointer);
      _hotkeyStatusesController = ref.read(hotkeyStatusesProvider.notifier);
      _hotkeyStatusesController!.attachRetryHandler(_retryRegistrationIfNeeded);
      _hotkey.setHandler(
        onKeyDown: _handleNativeKeyDown,
        onKeyUp: _handleNativeKeyUp,
      );
      ref.listenManual<SessionPreferences>(preferencesProvider, (
        previous,
        next,
      ) {
        final bindings = next.hotkeys;
        if (_lastBindings != null && mapEquals(_lastBindings, bindings)) {
          return;
        }
        _lastBindings = bindings;
        unawaited(_syncBindings(bindings));
      }, fireImmediately: true);
      ref.listenManual<bool>(hotkeyRecordingProvider, (previous, recording) {
        if (recording) {
          _setPtt(false);
        }
      });
      ref.listenManual<(bool, bool)>(
        sessionViewProvider.select((v) => (v.connected, v.pttMode)),
        (previous, next) {
          if (!next.$1 || !next.$2) {
            _setPtt(false);
          }
          if (previous != null && !previous.$2 && next.$2) {
            _requestPermissionAfterModeSwitch();
          }
        },
      );
    }
    ref.listenManual<
      ({String serverId, ConnectPasswordKindView kind, int seq})?
    >(sessionViewProvider.select((view) => view.pendingConnectPassword), (
      previous,
      next,
    ) {
      if (next == null || previous?.seq == next.seq) {
        return;
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        unawaited(_handleReconnectPasswordPrompt(next));
      });
    });
    final reattached = ref.read(sessionBootstrapProvider)?.reattached == true;
    if (!reattached &&
        ref.read(startupUpdateCheckEnabledProvider) &&
        ref.read(preferencesProvider).autoCheckUpdate) {
      unawaited(_checkUpdatesOnStartup());
    }
  }

  Future<void> _handleReconnectPasswordPrompt(
    ({String serverId, ConnectPasswordKindView kind, int seq}) request,
  ) async {
    if (_handlingConnectPassword || !mounted) {
      return;
    }
    _handlingConnectPassword = true;
    try {
      ref.read(sessionViewProvider.notifier).clearPendingConnectPassword();
      final navContext = ref.read(rootNavigatorKeyProvider).currentContext;
      if (navContext == null || !navContext.mounted) {
        return;
      }
      final view = ref.read(sessionViewProvider);
      ServerProfileView? profile;
      for (final candidate in view.servers) {
        if (candidate.id == request.serverId) {
          profile = candidate;
          break;
        }
      }
      if (profile == null) {
        return;
      }
      final ok = await connectWithAuthPrompts(
        context: navContext,
        ref: ref,
        profile: profile,
        nickname: resolveNicknameForServer(ref, profile),
        initialPromptKind: request.kind,
      );
      if (ok && mounted) {
        ref
            .read(preferencesProvider.notifier)
            .markConnected(profile.id, DateTime.now());
      }
    } finally {
      _handlingConnectPassword = false;
    }
  }

  Future<void> _checkUpdatesOnStartup() async {
    final state = await ref.read(updateProvider.notifier).refresh();
    if (!mounted ||
        state == null ||
        !state.available ||
        !ref.read(preferencesProvider).autoCheckUpdate) {
      return;
    }
    final version = state.latestVersion;
    if (version == null || version == _notifiedUpdateVersion) {
      return;
    }
    _notifiedUpdateVersion = version;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(_presentStartupUpdateDialog(state));
    });
  }

  Future<void> _presentStartupUpdateDialog(UpdateStateView state) async {
    final version = state.latestVersion;
    if (version == null || !ref.read(preferencesProvider).autoCheckUpdate) {
      return;
    }
    final navContext = ref.read(rootNavigatorKeyProvider).currentContext;
    if (navContext == null || !navContext.mounted) {
      return;
    }
    final result = await showUpdateAvailableDialog(
      navContext,
      version: version,
      releaseNotes: state.releaseNotes,
      showDoNotRemind: true,
    );
    if (!mounted) return;
    if (result == true) {
      final releaseUrl = state.releaseUrl;
      if (releaseUrl != null) {
        unawaited(ref.read(externalUrlOpenerProvider)(releaseUrl));
      }
    } else if (result == false) {
      ref.read(preferencesProvider.notifier).setAutoCheckUpdate(false);
    }
  }

  @override
  void dispose() {
    _registrationRevision++;
    _syncInFlight = false;
    if (_hotkeysEnabled) {
      _hotkeyStatusesController?.detachRetryHandler(_retryRegistrationIfNeeded);
      _hotkeyStatusesController = null;
      if (!_isHeadlessUnload) {
        _setPtt(false);
        unawaited(_hotkey.unregisterAll());
      }
      HardwareKeyboard.instance.removeHandler(_handleInAppKey);
      GestureBinding.instance.pointerRouter.removeGlobalRoute(
        _handleInAppPointer,
      );
      _pointerButtons.clear();
      _hotkey.setHandler();
    }
    _heldPhysicalHotkeyController = null;
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> _cleanupHotkeysForExit() async {
    if (!_hotkeysEnabled) {
      return;
    }
    _pointerButtons.clear();
    _setPtt(false);
    await _hotkey.unregisterAll();
  }

  @override
  Future<AppExitResponse> didRequestAppExit() async {
    await _cleanupHotkeysForExit();
    await shutdownAppPipelines(ref.read(preferencesStoreProvider));
    return AppExitResponse.exit;
  }

  @override
  void didChangeLocales(List<Locale>? locales) {
    ref.invalidate(appLocalizationsProvider);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.detached) {
      final isHeadlessUnload =
          _isHeadlessUnload ||
          (mounted && ref.read(headlessTrayUnloadProvider).unloading);
      if (!isHeadlessUnload && _hotkeysEnabled) {
        _pointerButtons.clear();
        _setPtt(false);
      }
      unawaited(
        shutdownAppPipelines(
          ref.read(preferencesStoreProvider),
          shutdownBackend: !isHeadlessUnload,
        ),
      );
      return;
    }
    if (state == AppLifecycleState.resumed) {
      unawaited(AndroidDnsSync.refresh());
      if (_hotkeysEnabled) {
        _retryRegistrationIfNeeded();
      }
      return;
    }
    if (!_hotkeysEnabled) {
      return;
    }
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused) {
      _pointerButtons.clear();
      if (_nativePttRegistered && _inAppPttKeyId == null) {
        return;
      }
      _setPtt(false);
    }
  }

  /// 应用内键鼠共用触发入口：按当前修饰键匹配绑定，对已全局生效的绑定去重。
  void _triggerInAppBinding(int keyId) {
    final bindings = ref.read(preferencesProvider).hotkeys;
    if (bindings.isEmpty) {
      return;
    }
    final statuses = ref.read(hotkeyStatusesProvider);
    final modifiers = HotkeyModifiers.fromHardwareKeyboard();
    for (final entry in bindings.entries) {
      if (!entry.value.matches(keyId, modifiers)) {
        continue;
      }
      final status = statuses[entry.key];
      if (!_syncInFlight &&
          status != null &&
          status.isRegistered &&
          status.binding == entry.value) {
        // 原生全局监听已负责该动作，避免同一次按键触发两次。
        continue;
      }
      if (entry.key == HotkeyAction.pushToTalk) {
        _setPtt(true, inAppKeyId: keyId);
      } else {
        _dispatchAction(entry.key, pressed: true);
      }
      break;
    }
  }

  /// 应用内键盘兜底（仅桌面端）：原生全局监听不可用（Wayland 无 Portal / 注册失败）时，
  /// 应用在前台仍能用快捷键触发对应动作。
  bool _handleInAppKey(KeyEvent event) {
    if (!_hotkeysEnabled || event is KeyRepeatEvent) {
      return false;
    }
    if (ref.read(hotkeyRecordingProvider)) {
      return false;
    }
    final keyId = event.logicalKey.keyId;
    if (event is KeyUpEvent) {
      if (_inAppPttKeyId != null && _inAppPttKeyId == keyId) {
        _inAppPttKeyId = null;
        _setPtt(false);
      }
      return false;
    }

    if (event is! KeyDownEvent) {
      return false;
    }
    _triggerInAppBinding(keyId);
    // 不拦截：快捷键同时也该能正常输入，与 Windows 端钩子的只观察语义一致。
    return false;
  }

  /// 应用内鼠标侧键兜底（仅桌面端）：按指针 ID 记录按钮掩码并通过位差识别
  /// 多鼠标键并按时的 Mouse 4 / Mouse 5 按下与松开；Android 端不挂载此路由。
  void _handleInAppPointer(PointerEvent event) {
    if (!_hotkeysEnabled) {
      return;
    }
    if (event is PointerCancelEvent) {
      final prev = _pointerButtons.remove(event.pointer) ?? 0;
      final activeKeyId = _inAppPttKeyId;
      if (activeKeyId != null &&
          HotkeyMouseButtons.isSupportedKeyId(activeKeyId) &&
          (HotkeyMouseButtons.keyIdsForButtonMask(prev).contains(activeKeyId) ||
              (prev == 0 && _pointerButtons.isEmpty))) {
        _inAppPttKeyId = null;
        _setPtt(false);
      }
      return;
    }
    if (event is! PointerDownEvent &&
        event is! PointerMoveEvent &&
        event is! PointerUpEvent) {
      return;
    }
    final prev = _pointerButtons[event.pointer] ?? 0;
    final current = event is PointerUpEvent ? 0 : event.buttons;
    if (event is PointerUpEvent) {
      _pointerButtons.remove(event.pointer);
    } else {
      _pointerButtons[event.pointer] = current;
    }
    final released = prev & ~current;
    if (released != 0) {
      for (final keyId in HotkeyMouseButtons.keyIdsForButtonMask(released)) {
        if (_inAppPttKeyId != null && _inAppPttKeyId == keyId) {
          _inAppPttKeyId = null;
          _setPtt(false);
        }
      }
    }
    final pressed = current & ~prev;
    if (pressed == 0 || ref.read(hotkeyRecordingProvider)) {
      return;
    }
    for (final keyId in HotkeyMouseButtons.keyIdsForButtonMask(pressed)) {
      _triggerInAppBinding(keyId);
    }
  }

  void _handleNativeKeyDown(HotkeyAction action) {
    if (!_hotkeysEnabled || ref.read(hotkeyRecordingProvider)) {
      return;
    }
    _dispatchAction(action, pressed: true);
  }

  void _handleNativeKeyUp(HotkeyAction action) {
    if (!_hotkeysEnabled || ref.read(hotkeyRecordingProvider)) {
      return;
    }
    if (action == HotkeyAction.pushToTalk) {
      _setPtt(false);
    }
  }

  void _dispatchAction(HotkeyAction action, {required bool pressed}) {
    if (action == HotkeyAction.pushToTalk) {
      if (pressed) {
        _setPtt(true);
      } else {
        _setPtt(false);
      }
      return;
    }
    if (!pressed) {
      return;
    }
    final view = ref.read(sessionViewProvider);
    final controller = ref.read(sessionViewProvider.notifier);
    if (action == HotkeyAction.disconnect) {
      if (view.connected || view.connecting || view.reconnecting) {
        unawaited(_handleDisconnectHotkey());
      }
      return;
    }
    if (!view.connected) {
      return;
    }
    switch (action) {
      case HotkeyAction.toggleMic:
        unawaited(controller.setMuted(!view.muted));
      case HotkeyAction.toggleSpeaker:
        unawaited(controller.setDeafened(!view.deafened));
      case HotkeyAction.toggleAway:
        unawaited(controller.setAway(!view.away));
      case HotkeyAction.toggleVoiceMode:
        unawaited(controller.setPttMode(!view.pttMode));
      case HotkeyAction.toggleScreenShare:
        if (view.selfChannelId != null) {
          unawaited(_handleToggleScreenShareHotkey());
        }
      case HotkeyAction.disconnect:
      case HotkeyAction.pushToTalk:
        break;
    }
  }

  Future<void> _handleDisconnectHotkey() async {
    await ref.read(sessionViewProvider.notifier).disconnect();
    if (!mounted) {
      return;
    }
    final navContext = ref.read(rootNavigatorKeyProvider).currentContext;
    if (navContext == null || !navContext.mounted) {
      return;
    }
    final router = ref.read(routerProvider);
    final location = router.routeInformationProvider.value.uri.path;
    final isWide = MediaQuery.sizeOf(navContext).width >= Breakpoints.compact;
    if (isWide && location == AppRoutes.workspace) {
      router.go(AppRoutes.connect);
    }
  }

  Future<void> _handleToggleScreenShareHotkey() async {
    if (_togglingScreenShareHotkey) {
      return;
    }
    _togglingScreenShareHotkey = true;
    try {
      if (ref.read(streamPublisherProvider).isActive) {
        await ref.read(sessionViewProvider.notifier).stopScreenShare();
        return;
      }
      final view = ref.read(sessionViewProvider);
      if (!view.connected || view.selfChannelId == null) {
        return;
      }
      if (!view.screenShareSupported) {
        ref
            .read(noticeCenterProvider.notifier)
            .showCode(NoticeCode.screenShareUnsupported, tone: NoticeTone.info);
        return;
      }
      if (!WindowChrome.isVisible.value || WindowChrome.isMinimized.value) {
        await WindowChrome.focus();
      }
      if (!mounted) {
        return;
      }
      final navContext = ref.read(rootNavigatorKeyProvider).currentContext;
      if (navContext == null || !navContext.mounted) {
        return;
      }
      await toggleScreenShare(navContext, ref);
    } finally {
      _togglingScreenShareHotkey = false;
    }
  }

  void _setPtt(bool active, {int? inAppKeyId}) {
    if (!active) {
      _pttDown = false;
      _inAppPttKeyId = null;
      _heldPhysicalHotkeyController?.setHeld(false);
      final owner = _pttOwner;
      _pttOwner = null;
      if (owner != null) unawaited(owner.setPttActive(false));
      return;
    }
    if (_pttDown) {
      return;
    }
    if (ref.read(hotkeyRecordingProvider)) return;
    final view = ref.read(sessionViewProvider);
    // 未连接或没开按住说话时不发命令，避免弹出无关的错误提示条。
    if (!view.connected || !view.pttMode) {
      return;
    }
    _pttDown = true;
    if (inAppKeyId != null) {
      _inAppPttKeyId = inAppKeyId;
    }
    _heldPhysicalHotkeyController?.setHeld(true);
    final owner = ref.read(sessionViewProvider.notifier);
    _pttOwner = owner;
    unawaited(owner.setPttActive(true));
  }

  void _retryRegistrationIfNeeded({bool manual = false}) {
    if (!mounted || !_hotkeysEnabled) return;
    final statuses = ref.read(hotkeyStatusesProvider);
    if (statuses.isEmpty) return;
    final allow = statuses.values.any(
      (status) => manual
          ? status.shouldManualRetry
          : status.shouldAutoRetry(defaultTargetPlatform),
    );
    if (!allow) return;
    if (manual) {
      _lastNotifiedHotkeyFailure = null;
    }
    unawaited(_syncBindings(ref.read(preferencesProvider).hotkeys));
  }

  Future<void> _requestPermissionAfterModeSwitch() async {
    if (!_hotkeysEnabled || defaultTargetPlatform != TargetPlatform.macOS) {
      return;
    }
    final status = ref.read(hotkeyStatusesProvider)[HotkeyAction.pushToTalk];
    if (status?.needsPermission != true) return;
    if (await _hotkey.requestPermission()) {
      if (mounted) {
        _retryRegistrationIfNeeded(manual: true);
      }
    }
  }

  Future<void> _syncBindings(Map<HotkeyAction, HotkeyBinding> bindings) async {
    if (!_hotkeysEnabled) {
      return;
    }
    _setPtt(false);
    _nativePttRegistered = false;
    final revision = ++_registrationRevision;
    _syncInFlight = true;
    try {
      if (bindings.isEmpty) {
        await _hotkey.unregisterAll();
        if (!mounted || revision != _registrationRevision) return;
        _hotkeyStatusesController?.setStatuses(
          const <HotkeyAction, HotkeyActionStatus>{},
        );
        _lastNotifiedHotkeyFailure = null;
        return;
      }

      final supportedPlatform = isGlobalHotkeyPlatformSupported();
      final next = <HotkeyAction, HotkeyActionStatus>{};
      for (final entry in bindings.entries) {
        if (!supportedPlatform) {
          next[entry.key] = HotkeyActionStatus(
            state: HotkeyRegistrationState.unsupportedPlatform,
            binding: entry.value,
          );
          continue;
        }
        final code = nativeHotkeyCodeForKeyId(entry.value.keyId);
        if (code == null) {
          next[entry.key] = HotkeyActionStatus(
            state: HotkeyRegistrationState.unsupportedKey,
            binding: entry.value,
          );
        }
      }

      final nativeBindings = buildNativeHotkeyBindings(bindings);
      final results = await _hotkey.syncBindings(nativeBindings);
      if (!mounted || revision != _registrationRevision) return;

      for (final binding in nativeBindings) {
        final result =
            results[binding.action] ??
            const GlobalHotkeyResult(
              ok: false,
              reason: GlobalHotkeyReason.failed,
            );
        next[binding.action] = HotkeyActionStatus.fromResult(
          result,
          binding: bindings[binding.action],
          nativeCode: binding.code,
        );
      }

      _nativePttRegistered =
          next[HotkeyAction.pushToTalk]?.isRegistered ?? false;
      _hotkeyStatusesController?.setStatuses(next);
      _logRegistrationFailures(next);
      _notifyRegistrationFailures(next);
    } finally {
      if (revision == _registrationRevision) {
        _syncInFlight = false;
      }
    }
  }

  void _logRegistrationFailures(
    Map<HotkeyAction, HotkeyActionStatus> statuses,
  ) {
    for (final entry in statuses.entries) {
      final status = entry.value;
      final fields = <String, dynamic>{
        'action': entry.key.wireId,
        'binding': status.binding?.toString(),
        'nativeCode': status.nativeCode,
        'platform': defaultTargetPlatform.name,
        'reason': status.state.name,
        'code': status.errorCode,
      };
      if (status.shouldManualRetry) {
        logWarn(
          'global hotkey registration failed; the action falls back to the in-app key',
          target: 'hotkey',
          fields: fields,
        );
      } else if (status.state == HotkeyRegistrationState.unsupportedPlatform ||
          status.state == HotkeyRegistrationState.unsupportedKey) {
        logInfo(
          'global hotkey unsupported on current platform or key; using the in-app key',
          target: 'hotkey',
          fields: fields,
        );
      }
    }
  }

  void _notifyRegistrationFailures(
    Map<HotkeyAction, HotkeyActionStatus> statuses,
  ) {
    final failing = <HotkeyAction, HotkeyActionStatus>{
      for (final entry in statuses.entries)
        if (entry.value.shouldManualRetry) entry.key: entry.value,
    };
    if (failing.isEmpty) {
      _lastNotifiedHotkeyFailure = null;
      return;
    }
    final signature =
        (failing.entries.toList()
              ..sort((a, b) => a.key.index.compareTo(b.key.index)))
            .map(
              (e) =>
                  '${e.key.wireId}:${e.value.state.name}:${e.value.errorCode}',
            )
            .join(',');
    if (_lastNotifiedHotkeyFailure == signature) {
      return;
    }
    _lastNotifiedHotkeyFailure = signature;
    final l10n = ref.read(appLocalizationsProvider);
    final hasPermissionFailure = failing.values.any(
      (status) => status.needsPermission,
    );
    final message = hasPermissionFailure
        ? switch (defaultTargetPlatform) {
            TargetPlatform.macOS => l10n.noticePttHotkeyPermissionDenied,
            TargetPlatform.linux => l10n.noticePttHotkeyPortalPermissionDenied,
            TargetPlatform.windows ||
            TargetPlatform.android ||
            TargetPlatform.iOS ||
            TargetPlatform.fuchsia => l10n.noticeHotkeyInAppOnly,
          }
        : l10n.noticeHotkeyInAppOnly;
    ref
        .read(noticeCenterProvider.notifier)
        .show(message, tone: NoticeTone.info);
  }

  @override
  Widget build(BuildContext context) {
    final router = ref.watch(routerProvider);
    final (
      :locale,
      :themeMode,
      :liquidGlass,
      :pureBlack,
      :primaryColor,
      :colorStyle,
      :fontFamily,
      :textScaleEnabled,
      :textScale,
    ) = ref.watch(
      preferencesProvider.select(
        (prefs) => (
          locale: prefs.locale,
          themeMode: prefs.theme,
          liquidGlass: prefs.liquidGlass,
          pureBlack: prefs.pureBlack,
          primaryColor: prefs.primaryColor,
          colorStyle: prefs.colorStyle,
          fontFamily: prefs.fontFamily,
          textScaleEnabled: prefs.textScaleEnabled,
          textScale: prefs.textScale,
        ),
      ),
    );
    final glassQuality = switch (liquidGlass) {
      LiquidGlassMode.none => null,
      LiquidGlassMode.standard => LiquidGlassQuality.standard,
      LiquidGlassMode.ultra => LiquidGlassQuality.ultra,
    };

    return MaterialApp.router(
      debugShowCheckedModeBanner: false,
      onGenerateTitle: (context) => AppLocalizations.of(context).appTitle,
      localizationsDelegates: appLocalizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: locale == null ? null : Locale(locale),
      themeMode: switch (themeMode) {
        AppThemePreference.system => ThemeMode.system,
        AppThemePreference.light => ThemeMode.light,
        AppThemePreference.dark => ThemeMode.dark,
      },
      theme: buildAppTheme(
        Brightness.light,
        primaryColor: primaryColor,
        colorStyle: colorStyle,
        pureBlack: pureBlack,
        fontFamily: fontFamily,
      ),
      darkTheme: buildAppTheme(
        Brightness.dark,
        primaryColor: primaryColor,
        colorStyle: colorStyle,
        pureBlack: pureBlack,
        fontFamily: fontFamily,
      ),
      themeAnimationDuration: Duration.zero,
      builder: (context, child) {
        final theme = Theme.of(context);
        final windowFrame = _WindowFrame(
          child: child ?? const SizedBox.shrink(),
        );
        return _AppMediaQuery(
          child: PrismRootScope(
            brightness: theme.brightness,
            platform: theme.platform,
            primaryColor: primaryColor,
            colorStyle: colorStyle,
            pureBlack: pureBlack,
            fontFamily: fontFamily,
            textScale: textScaleEnabled ? textScale : null,
            liquidGlass: glassQuality,
            child: AnnotatedRegion<SystemUiOverlayStyle>(
              value: appSystemUiOverlayStyle(theme),
              sized: false,
              child: _WindowBackgroundSync(
                child: _StartupLoggingNotice(
                  child: _AppTickerMode(
                    child: isAndroidPlatform()
                        ? Stack(
                            fit: StackFit.expand,
                            children: [
                              windowFrame,
                              const StreamViewerPipOverlay(),
                            ],
                          )
                        : windowFrame,
                  ),
                ),
              ),
            ),
          ),
        );
      },
      routerConfig: router,
    );
  }
}

/// 状态栏与系统导航栏的图标亮度跟随主题。页面在底层穿过透明系统导航栏，
/// 三键导航由系统绘制半透明遮罩，手势条保持通透。
SystemUiOverlayStyle appSystemUiOverlayStyle(ThemeData theme) {
  final dark = theme.brightness == Brightness.dark;
  final iconBrightness = dark ? Brightness.light : Brightness.dark;
  return SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    statusBarIconBrightness: iconBrightness,
    statusBarBrightness: dark ? Brightness.dark : Brightness.light,
    systemNavigationBarColor: Colors.transparent,
    systemNavigationBarIconBrightness: iconBrightness,
    systemNavigationBarDividerColor: Colors.transparent,
    systemNavigationBarContrastEnforced: true,
  );
}

/// 防止部分 Android 机型或引擎启动/旋转瞬间上报异常巨大的顶部系统边距。
class _AppMediaQuery extends StatelessWidget {
  const _AppMediaQuery({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final data = MediaQuery.of(context);
    final padding = data.padding;
    return MediaQuery(
      data: data.copyWith(
        padding: padding.copyWith(
          top: padding.top > data.size.height * 0.3 ? 20.0 : padding.top,
        ),
      ),
      child: child,
    );
  }
}

/// 把当前主题的 surface 色同步给原生窗口：macOS 的标题栏与圆角边缘跟随主题切换，
/// 其余平台没有原生实现，调用被静默忽略。
class _WindowBackgroundSync extends StatefulWidget {
  const _WindowBackgroundSync({required this.child});

  final Widget child;

  @override
  State<_WindowBackgroundSync> createState() => _WindowBackgroundSyncState();
}

class _WindowBackgroundSyncState extends State<_WindowBackgroundSync> {
  static const _chrome = WindowChrome();

  Color? _reported;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  void _sync() {
    final color = context.pageColor;
    if (color == _reported) {
      return;
    }
    _reported = color;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(_chrome.setBackground(color.toARGB32()));
    });
  }

  @override
  Widget build(BuildContext context) {
    _sync();
    return widget.child;
  }
}

/// 日志初始化失败只提示一次；页面与日志写入继续以无文件模式运行。
class _StartupLoggingNotice extends ConsumerStatefulWidget {
  const _StartupLoggingNotice({required this.child});

  final Widget child;

  @override
  ConsumerState<_StartupLoggingNotice> createState() =>
      _StartupLoggingNoticeState();
}

class _StartupLoggingNoticeState extends ConsumerState<_StartupLoggingNotice> {
  @override
  void initState() {
    super.initState();
    if (ref.read(loggingFailureProvider) == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref
          .read(noticeCenterProvider.notifier)
          .show(AppLocalizations.of(context).loggingUnavailable);
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// 应用根部的自头像快照写入点；返回同一个 child，不重建页面子树。
class _IdentityAvatarSync extends ConsumerWidget {
  const _IdentityAvatarSync({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(selfAvatarBytesProvider);
    ref.listen<Uint8List?>(selfAvatarBytesProvider, (_, bytes) {
      if (bytes != null) {
        final view = ref.read(sessionViewProvider);
        final targetId = view.connectedIdentityId ?? view.activeIdentityId;
        if (targetId != null && targetId.isNotEmpty) {
          ref.invalidate(identityAvatarSnapshotProvider(targetId));
        }
        final activeId = ref.read(activeIdentityProvider).id;
        if (targetId == null || targetId == activeId) {
          unawaited(
            ref
                .read(identityAvatarPreviewProvider.notifier)
                .refresh(identityId: targetId),
          );
        }
      }
    });
    return child;
  }
}

/// 非前台休眠时统一关闭整棵应用树的动画驱动，恢复可见时即时恢复。
class _AppTickerMode extends ConsumerWidget {
  const _AppTickerMode({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final enabled = ref.watch(isAppForegroundProvider);
    return TickerMode(enabled: enabled, child: child);
  }
}

/// 窗口框架：macOS 窄屏画 28px 标题条，宽屏让页面铺到窗口上沿。
/// 红绿灯的让位通过 [ViewScope] 传给侧栏与通栏页面。
class _WindowFrame extends StatelessWidget {
  const _WindowFrame({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final isMacOS = !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS;
    final isWindows =
        !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;
    final size = MediaQuery.sizeOf(context);
    final isMobileView = size.width < Breakpoints.compact;
    // 标题栏只存在于 macOS 窄屏与 Windows；它随断点出现/消失时不能重建
    // BannerHost，否则桥接状态会重放 NoticeCenter 里已经过期的提示。
    final headerHeight =
        showsWindowHeader(
          isMacOS: isMacOS,
          isWindows: isWindows,
          isMobileView: isMobileView,
        )
        ? getWindowHeaderHeight(isMacOS: isMacOS)
        : 0.0;
    return ValueListenableBuilder<bool>(
      valueListenable: WindowChrome.fullScreen,
      builder: (context, fullScreen, _) => ViewScope(
        size: size,
        isMobile: isMobileView,
        windowControls: windowControlsOverPage(
          isMacOS: isMacOS,
          isMobileView: isMobileView,
          isFullScreen: fullScreen,
        ),
        child: BannerHost(
          stacked: !isMobileView,
          // BannerHost 覆盖整个窗口；topInset 同时避让窗口标题栏与页面顶栏。
          topInset: headerHeight + Sizes.header + 8,
          child: _NoticeBannerBridge(
            child: WindowHeaderContainer(
              isMacOS: isMacOS,
              isWindows: isWindows,
              isMobileView: isMobileView,
              child: _IdentityAvatarSync(child: child),
            ),
          ),
        ),
      ),
    );
  }
}

/// 将 [NoticeCenter] 门面收到的提示映射为 `prism_ui` [BannerLevel] 并交给 [BannerHost]。
class _NoticeBannerBridge extends ConsumerStatefulWidget {
  const _NoticeBannerBridge({required this.child});

  final Widget child;

  @override
  ConsumerState<_NoticeBannerBridge> createState() =>
      _NoticeBannerBridgeState();
}

class _NoticeBannerBridgeState extends ConsumerState<_NoticeBannerBridge> {
  var _lastForwardedId = -1;
  bool _openingImageUploadSettings = false;

  void _openImageUploadSettings() {
    if (_openingImageUploadSettings) return;
    final navContext = ref.read(rootNavigatorKeyProvider).currentContext;
    if (navContext == null || !navContext.mounted) return;
    _openingImageUploadSettings = true;
    unawaited(
      showExtend<void>(
        navContext,
        props: const ExtendProps(forceFull: true),
        builder: (_) => const SettingsPage(
          initialCategory: SettingsCategory.imageUpload,
          asDetail: true,
        ),
      ).whenComplete(() {
        _openingImageUploadSettings = false;
      }),
    );
  }

  @override
  void initState() {
    super.initState();
    final notices = ref.read(noticeCenterProvider);
    _lastForwardedId = ref.read(noticeCenterProvider.notifier).forwardedId;
    if (notices.any((notice) => notice.id > _lastForwardedId)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _forwardNew(ref.read(noticeCenterProvider));
      });
    }
  }

  static String _resolveMessage(AppLocalizations l10n, AppNotice notice) {
    final code = notice.code;
    if (code == null) {
      return notice.message;
    }
    return switch (code) {
      NoticeCode.screenShareAudioEchoWarning =>
        l10n.noticeScreenShareAudioEchoWarning,
      NoticeCode.screenShareWindowAudioUnavailable =>
        l10n.noticeScreenShareWindowAudioUnavailable,
      NoticeCode.screenShareAudioEnded => l10n.noticeScreenShareAudioEnded,
      NoticeCode.screenShareUnsupported => l10n.noticeScreenShareUnsupported,
    };
  }

  void _forwardNew(List<AppNotice> notices) {
    final host = BannerHost.maybeOf(context);
    if (host == null) {
      return;
    }
    final l10n = AppLocalizations.of(context);
    final pending =
        notices.where((notice) => notice.id > _lastForwardedId).toList()
          ..sort((a, b) => a.id.compareTo(b.id));
    for (final notice in pending) {
      _lastForwardedId = notice.id;
      final message = _resolveMessage(l10n, notice);
      if (message.isEmpty) {
        continue;
      }
      final VoidCallback? onTap = switch (notice.action) {
        NoticeAction.openImageUploadSettings => _openImageUploadSettings,
        null => null,
      };
      host.show(
        message,
        level: switch (notice.tone) {
          NoticeTone.error => BannerLevel.error,
          NoticeTone.warning => BannerLevel.warning,
          NoticeTone.info => BannerLevel.info,
        },
        onTap: onTap,
      );
    }
    ref.read(noticeCenterProvider.notifier).markForwarded(_lastForwardedId);
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<List<AppNotice>>(noticeCenterProvider, (previous, next) {
      _forwardNew(next);
    });
    return widget.child;
  }
}
