import 'dart:async';

import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'logging/logger.dart';
import 'platform/desktop_window.dart';

/// 窗口持续不可见满该时长后，从浅休眠转入深休眠。
const Duration defaultDeepSleepDelay = Duration(seconds: 10);

/// 客户端运行功耗档位：前台活跃、即时浅休眠、延迟深休眠。
enum AppPowerMode {
  foreground,
  shallowSleep,
  deepSleep;

  CorePowerMode toCorePowerMode() => switch (this) {
    AppPowerMode.foreground => CorePowerMode.foreground,
    AppPowerMode.shallowSleep => CorePowerMode.shallowSleep,
    AppPowerMode.deepSleep => CorePowerMode.deepSleep,
  };
}

/// 平台生命周期是否表示表面仍可见。
///
/// 桌面端失焦但窗口仍可见（如双屏或并排窗口）会上报 `inactive`，保持可见以免误休眠。
bool isAppLifecycleVisible(AppLifecycleState? state) => switch (state) {
  AppLifecycleState.hidden ||
  AppLifecycleState.paused ||
  AppLifecycleState.detached => false,
  AppLifecycleState.resumed || AppLifecycleState.inactive || null => true,
};

WidgetsBinding? _currentWidgetsBinding() {
  // 纯 Dart 单测环境未初始化 Flutter binding，debug 下先核对 BindingBase 避免误触实例。
  if (kDebugMode && BindingBase.debugBindingType() == null) {
    return null;
  }
  return WidgetsBinding.instance;
}

/// 驱动功耗状态机的表面可见性输入集合。
///
/// 将平台生命周期、原生窗口最小化/隐藏状态、系统托盘隐藏状态与画中画状态解耦汇总，
/// 让窗口最小化与托盘隐藏共享同一套休眠策略。
@immutable
class SurfaceVisibilityInput {
  const SurfaceVisibilityInput({
    this.lifecycleState,
    this.windowMinimized = false,
    this.windowVisible = true,
    this.trayHidden = false,
    this.inPictureInPictureMode = false,
  });

  final AppLifecycleState? lifecycleState;
  final bool windowMinimized;
  final bool windowVisible;
  final bool trayHidden;
  final bool inPictureInPictureMode;

  /// 当前是否存在用户可见的渲染表面。
  bool get isSurfaceVisible =>
      lifecycleState != AppLifecycleState.detached &&
      (inPictureInPictureMode ||
          (!windowMinimized &&
              windowVisible &&
              !trayHidden &&
              isAppLifecycleVisible(lifecycleState)));

  SurfaceVisibilityInput copyWith({
    AppLifecycleState? lifecycleState,
    bool clearLifecycleState = false,
    bool? windowMinimized,
    bool? windowVisible,
    bool? trayHidden,
    bool? inPictureInPictureMode,
  }) {
    return SurfaceVisibilityInput(
      lifecycleState: clearLifecycleState
          ? null
          : (lifecycleState ?? this.lifecycleState),
      windowMinimized: windowMinimized ?? this.windowMinimized,
      windowVisible: windowVisible ?? this.windowVisible,
      trayHidden: trayHidden ?? this.trayHidden,
      inPictureInPictureMode:
          inPictureInPictureMode ?? this.inPictureInPictureMode,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SurfaceVisibilityInput &&
          lifecycleState == other.lifecycleState &&
          windowMinimized == other.windowMinimized &&
          windowVisible == other.windowVisible &&
          trayHidden == other.trayHidden &&
          inPictureInPictureMode == other.inPictureInPictureMode;

  @override
  int get hashCode => Object.hash(
    lifecycleState,
    windowMinimized,
    windowVisible,
    trayHidden,
    inPictureInPictureMode,
  );
}

/// 同步读取宿主初始生命周期状态的入口；无 Flutter binding 的纯 Dart 单测返回 `null`，测试可覆盖。
final initialAppLifecycleStateProvider = Provider<AppLifecycleState?>(
  (ref) => _currentWidgetsBinding()?.lifecycleState,
);

/// 深休眠防抖延时；测试可覆盖为自定义时长。
final deepSleepDelayProvider = Provider<Duration>(
  (ref) => defaultDeepSleepDelay,
);

/// 全局功耗档位状态机。
final appPowerModeProvider =
    NotifierProvider<AppPowerModeController, AppPowerMode>(
      AppPowerModeController.new,
    );

/// 表面是否处于前台活跃态；进入浅休眠瞬间立即翻为 `false`。
final isAppForegroundProvider = Provider<bool>(
  (ref) => ref.watch(appPowerModeProvider) == AppPowerMode.foreground,
);

/// 是否已进入延迟深休眠态；用于裁剪重型工作区子树与清理图像缓存。
final isAppDeepSleepProvider = Provider<bool>(
  (ref) => ref.watch(appPowerModeProvider) == AppPowerMode.deepSleep,
);

class AppPowerModeController extends Notifier<AppPowerMode> {
  SurfaceVisibilityInput _input = const SurfaceVisibilityInput();
  Timer? _deepSleepTimer;
  _PowerModeLifecycleObserver? _lifecycleObserver;

  SurfaceVisibilityInput get visibilityInput => _input;

  @override
  AppPowerMode build() {
    _cancelDeepSleepTimer();
    _lifecycleObserver = null;

    final binding = _currentWidgetsBinding();
    _input = SurfaceVisibilityInput(
      lifecycleState: ref.read(initialAppLifecycleStateProvider),
      windowMinimized: WindowChrome.isMinimized.value,
      windowVisible: WindowChrome.isVisible.value,
    );

    if (binding != null) {
      final observer = _PowerModeLifecycleObserver(this);
      _lifecycleObserver = observer;
      binding.addObserver(observer);
    }
    WindowChrome.isMinimized.addListener(_handleWindowChromeChanged);
    WindowChrome.isVisible.addListener(_handleWindowChromeChanged);
    ref.onDispose(() {
      _cancelDeepSleepTimer();
      WindowChrome.isMinimized.removeListener(_handleWindowChromeChanged);
      WindowChrome.isVisible.removeListener(_handleWindowChromeChanged);
      final observer = _lifecycleObserver;
      _lifecycleObserver = null;
      if (observer != null) {
        binding?.removeObserver(observer);
      }
    });

    if (_input.isSurfaceVisible) {
      return AppPowerMode.foreground;
    }
    if (_input.lifecycleState == AppLifecycleState.detached) {
      _logTransition(to: AppPowerMode.shallowSleep);
      return AppPowerMode.shallowSleep;
    }
    final delay = ref.read(deepSleepDelayProvider);
    if (delay <= Duration.zero) {
      _logTransition(to: AppPowerMode.deepSleep);
      return AppPowerMode.deepSleep;
    }
    _deepSleepTimer = Timer(delay, _enterDeepSleep);
    _logTransition(to: AppPowerMode.shallowSleep);
    return AppPowerMode.shallowSleep;
  }

  /// 更新平台应用生命周期状态。
  void updateLifecycleState(AppLifecycleState? lifecycleState) {
    if (!ref.mounted) return;
    _applyInput(
      _input.copyWith(
        lifecycleState: lifecycleState,
        clearLifecycleState: lifecycleState == null,
      ),
    );
  }

  /// 更新桌面原生窗口最小化/可见状态。
  void updateWindowState({bool? minimized, bool? visible}) {
    if (!ref.mounted) return;
    _applyInput(
      _input.copyWith(windowMinimized: minimized, windowVisible: visible),
    );
  }

  /// 更新系统托盘隐藏状态，使托盘隐藏与窗口最小化共用同一套休眠状态机。
  void setTrayHidden(bool hidden) {
    if (!ref.mounted) return;
    _applyInput(_input.copyWith(trayHidden: hidden));
  }

  /// 更新系统画中画（PiP）状态；PiP 小窗可见期间保持前台活跃态以免断开视频渲染。
  void setPictureInPictureMode(bool enabled) {
    if (!ref.mounted) return;
    _applyInput(_input.copyWith(inPictureInPictureMode: enabled));
  }

  void _handleWindowChromeChanged() {
    updateWindowState(
      minimized: WindowChrome.isMinimized.value,
      visible: WindowChrome.isVisible.value,
    );
  }

  void _applyInput(SurfaceVisibilityInput next) {
    if (next == _input) {
      return;
    }
    _input = next;

    if (_input.isSurfaceVisible) {
      _cancelDeepSleepTimer();
      _transitionTo(AppPowerMode.foreground);
      return;
    }

    // 视图正在销毁时只止停视觉刷新，不安排深休眠定时器。
    if (_input.lifecycleState == AppLifecycleState.detached) {
      _cancelDeepSleepTimer();
      if (state == AppPowerMode.foreground) {
        _transitionTo(AppPowerMode.shallowSleep);
      }
      return;
    }

    if (state == AppPowerMode.deepSleep) {
      return;
    }
    if (state == AppPowerMode.foreground) {
      _transitionTo(AppPowerMode.shallowSleep);
    }
    _armDeepSleepTimerIfNeeded();
  }

  void _armDeepSleepTimerIfNeeded() {
    if (_deepSleepTimer?.isActive == true) {
      return;
    }
    final delay = ref.read(deepSleepDelayProvider);
    if (delay <= Duration.zero) {
      _enterDeepSleep();
      return;
    }
    _deepSleepTimer = Timer(delay, _enterDeepSleep);
  }

  void _enterDeepSleep() {
    _deepSleepTimer = null;
    if (!ref.mounted) return;
    if (_input.isSurfaceVisible ||
        _input.lifecycleState == AppLifecycleState.detached) {
      return;
    }
    _transitionTo(AppPowerMode.deepSleep);
  }

  void _transitionTo(AppPowerMode next) {
    final previous = state;
    if (previous == next) {
      return;
    }
    state = next;
    _logTransition(from: previous, to: next);
  }

  void _logTransition({AppPowerMode? from, required AppPowerMode to}) {
    final lifecycle = _input.lifecycleState?.name ?? 'null';
    final transition = from == null ? to.name : '${from.name} -> ${to.name}';
    logInfo(
      'power mode $transition '
      '(minimized=${_input.windowMinimized}, '
      'visible=${_input.windowVisible}, '
      'trayHidden=${_input.trayHidden}, '
      'lifecycle=$lifecycle, '
      'pip=${_input.inPictureInPictureMode})',
      target: 'power',
      fields: <String, dynamic>{
        if (from != null) 'from': from.name,
        'to': to.name,
        'minimized': _input.windowMinimized,
        'visible': _input.windowVisible,
        'trayHidden': _input.trayHidden,
        'lifecycle': lifecycle,
        'pip': _input.inPictureInPictureMode,
      },
    );
  }

  void _cancelDeepSleepTimer() {
    _deepSleepTimer?.cancel();
    _deepSleepTimer = null;
  }
}

class _PowerModeLifecycleObserver with WidgetsBindingObserver {
  _PowerModeLifecycleObserver(this._controller);

  final AppPowerModeController _controller;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _controller.updateLifecycleState(state);
  }
}
