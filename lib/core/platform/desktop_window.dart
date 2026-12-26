// Adapted from FlClash (7fd417f/be84736, MIT & GPL-3.0): plugins/window, lib/common/window.dart & lib/common/layout.dart. See assets/THIRD_PARTY_NOTICES.txt.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../logging/logger.dart';

/// macOS 红绿灯按钮在窗口左上角占用的区域，实测横向 9 到 69。
const macOSTrafficLightsArea = Size(78, 32);

/// Windows 11 draws its caption buttons 46 wide over a 32 tall title bar.
const captionButtonWidth = 46.0;

/// The pin is not a caption button: it keeps the round Material button in a
/// square slot the height of the bar, with a regular icon size.
const pinIconSize = 16.0;

Size getCaptionButtonSize(double headerHeight) =>
    Size(captionButtonWidth, headerHeight);

/// 窗口自绘标题条的高度。macOS 取 28，Windows 取 32。
double getWindowHeaderHeight({required bool isMacOS}) => isMacOS ? 28 : 32;

/// 是否展示顶栏：
/// - Windows 始终展示 32px 顶栏，提供拖拽与窗口控制按钮。
/// - macOS 宽于 compact 断点时，页面内容直接顶到窗口上沿，不画标题条；窄屏画 28px 标题条。
bool showsWindowHeader({
  required bool isMacOS,
  bool isWindows = false,
  required bool isMobileView,
}) {
  if (isWindows) {
    return true;
  }
  return isMacOS && isMobileView;
}

/// 窗口按钮区域与页面内容的重叠。窄屏由标题条承担，全屏没有红绿灯。
Size windowControlsOverPage({
  required bool isMacOS,
  required bool isMobileView,
  required bool isFullScreen,
}) {
  if (!isMacOS || isMobileView || isFullScreen) {
    return Size.zero;
  }
  return macOSTrafficLightsArea;
}

/// `flspeak/window` 通道的 Dart 侧封装。
///
/// 统一承接 Windows / macOS / Linux 桌面原生窗口的可见性、最小化、全屏、
/// 窗口控制与主题底色同步；没有原生实现的平台静默忽略。
class WindowChrome {
  const WindowChrome();

  static const MethodChannel _channel = MethodChannel('flspeak/window');

  /// 原生窗口是否处于全屏。窗口按钮让位与标题条留白都随它收起。
  static final ValueNotifier<bool> fullScreen = ValueNotifier<bool>(false);

  /// 原生窗口是否处于最大化状态。
  static final ValueNotifier<bool> isMaximized = ValueNotifier<bool>(false);

  /// 原生窗口是否置顶。
  static final ValueNotifier<bool> isPinned = ValueNotifier<bool>(false);

  /// 原生窗口是否处于最小化状态。
  static final ValueNotifier<bool> isMinimized = ValueNotifier<bool>(false);

  /// 原生窗口是否处于可见状态（`SW_HIDE` / `orderOut:` / GTK 撤回或隐藏时为 `false`）。
  static final ValueNotifier<bool> isVisible = ValueNotifier<bool>(true);

  static bool _attached = false;
  static int _minimizedSeq = 0;
  static int _visibleSeq = 0;

  @visibleForTesting
  static void resetStateForTest() {
    fullScreen.value = false;
    isMaximized.value = false;
    isPinned.value = false;
    isMinimized.value = false;
    isVisible.value = true;
    _minimizedSeq = 0;
    _visibleSeq = 0;
  }

  static void _setMinimizedFromEvent(bool value) {
    _minimizedSeq++;
    isMinimized.value = value;
  }

  static void _setVisibleFromEvent(bool value) {
    _visibleSeq++;
    isVisible.value = value;
  }

  /// 挂上全屏及窗口事件并读一次初始状态。重复调用只挂一次。
  static void attach() {
    if (_attached) {
      return;
    }
    _attached = true;
    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'onFullScreenChanged':
          fullScreen.value = call.arguments == true;
          if (fullScreen.value) {
            _setMinimizedFromEvent(false);
          }
          break;
        case 'onEvent':
          final name = call.arguments is Map
              ? (call.arguments as Map)['name']?.toString()
              : call.arguments?.toString();
          switch (name) {
            case 'minimize':
              _setMinimizedFromEvent(true);
              break;
            case 'restore':
              _setMinimizedFromEvent(false);
              break;
            case 'hide':
              _setVisibleFromEvent(false);
              break;
            case 'show':
              _setVisibleFromEvent(true);
              break;
            case 'maximize':
              isMaximized.value = true;
              _setMinimizedFromEvent(false);
              break;
            case 'unmaximize':
              isMaximized.value = false;
              _setMinimizedFromEvent(false);
              break;
            case 'enter-full-screen':
              fullScreen.value = true;
              _setMinimizedFromEvent(false);
              break;
            case 'leave-full-screen':
              fullScreen.value = false;
              break;
            case 'activate':
              _setVisibleFromEvent(true);
              _setMinimizedFromEvent(false);
              unawaited(focus());
              break;
          }
          break;
      }
    });
    unawaited(_syncState());
  }

  static void _logRejected(String operation, PlatformException error) {
    logWarn(
      'native window operation rejected',
      target: 'app',
      fields: <String, dynamic>{
        'operation': operation,
        'code': error.code,
        'message': error.message,
      },
      error: error,
    );
  }

  static Future<bool> _queryBool(
    String method, {
    required bool fallback,
  }) async {
    try {
      return await _channel.invokeMethod<bool>(method) ?? fallback;
    } on PlatformException catch (e) {
      _logRejected(method, e);
      return fallback;
    } on MissingPluginException {
      return fallback;
    }
  }

  static Future<void> _syncState() async {
    final minimizedSeq = _minimizedSeq;
    final visibleSeq = _visibleSeq;
    fullScreen.value = await _queryBool('isFullScreen', fallback: false);
    isMaximized.value = await _queryBool('isMaximized', fallback: false);
    isPinned.value = await _queryBool('isAlwaysOnTop', fallback: false);
    final minimized = await _queryBool('isMinimized', fallback: false);
    if (_minimizedSeq == minimizedSeq) {
      isMinimized.value = minimized;
    }
    final visible = await _queryBool('isVisible', fallback: true);
    if (_visibleSeq == visibleSeq) {
      isVisible.value = visible;
    }
  }

  /// 从指针按下处开始拖动窗口。窗口顶部条与轨道顶部留白共用。
  static Future<void> startDragging() async {
    try {
      await _channel.invokeMethod<void>('startDragging');
    } on PlatformException {
      // 指针事件已经结束，原生侧拒绝这次拖动。
    } on MissingPluginException {
      // 没有原生实现。
    }
  }

  /// 双击标题条缩放窗口；全屏时先退出全屏。
  static Future<void> toggleZoom() async {
    try {
      await _channel.invokeMethod<void>('toggleZoom');
    } on PlatformException catch (e) {
      _logRejected('toggleZoom', e);
      // 原生侧拒绝时保持当前窗口尺寸。
    } on MissingPluginException {
      // 没有原生实现。
    }
  }

  /// 最小化窗口。
  static Future<void> minimize() async {
    try {
      await _channel.invokeMethod<void>('minimize');
    } on PlatformException catch (e) {
      _logRejected('minimize', e);
      // 原生侧拒绝。
    } on MissingPluginException {
      // 没有原生实现。
    }
  }

  /// 最大化窗口。
  static Future<void> maximize() async {
    try {
      await _channel.invokeMethod<void>('maximize');
      isMaximized.value = true;
    } on PlatformException catch (e) {
      _logRejected('maximize', e);
      // 原生侧拒绝。
    } on MissingPluginException {
      // 没有原生实现。
    }
  }

  /// 取消最大化（还原窗口）。
  static Future<void> unmaximize() async {
    try {
      await _channel.invokeMethod<void>('unmaximize');
      isMaximized.value = false;
    } on PlatformException catch (e) {
      _logRejected('unmaximize', e);
      // 原生侧拒绝。
    } on MissingPluginException {
      // 没有原生实现。
    }
  }

  /// 切换最大化与还原状态。
  static Future<void> toggleMaximize() async {
    if (fullScreen.value) {
      await setFullScreen(false);
    } else if (isMaximized.value) {
      await unmaximize();
    } else {
      await maximize();
    }
  }

  /// 关闭窗口。
  static Future<void> close() async {
    try {
      await _channel.invokeMethod<void>('close');
    } on PlatformException catch (e) {
      _logRejected('close', e);
      // 原生侧拒绝。
    } on MissingPluginException {
      // 没有原生实现。
    }
  }

  /// 激活并聚焦窗口。
  static Future<void> focus() async {
    try {
      await _channel.invokeMethod<void>('focus');
    } on PlatformException catch (e) {
      _logRejected('focus', e);
      // 原生侧拒绝。
    } on MissingPluginException {
      // 没有原生实现。
    }
  }

  /// 设置全屏状态。
  static Future<void> setFullScreen(bool value) async {
    try {
      await _channel.invokeMethod<void>('setFullScreen', value);
      fullScreen.value = value;
    } on PlatformException catch (e) {
      _logRejected('setFullScreen', e);
      // 原生侧拒绝。
    } on MissingPluginException {
      // 没有原生实现。
    }
  }

  /// 查询窗口是否置顶。
  static Future<bool> isAlwaysOnTop() async {
    try {
      return await _channel.invokeMethod<bool>('isAlwaysOnTop') ?? false;
    } on PlatformException catch (e) {
      _logRejected('isAlwaysOnTop', e);
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// 设置窗口置顶状态。
  static Future<void> setAlwaysOnTop(bool value) async {
    try {
      await _channel.invokeMethod<void>('setAlwaysOnTop', value);
      isPinned.value = value;
    } on PlatformException catch (e) {
      _logRejected('setAlwaysOnTop', e);
      // 原生侧拒绝。
    } on MissingPluginException {
      // 没有原生实现。
    }
  }

  /// 切换置顶状态。
  static Future<void> togglePin() async {
    final current = await isAlwaysOnTop();
    await setAlwaysOnTop(!current);
  }

  /// 用主题的 surface 色刷新窗口底色。
  Future<void> setBackground(int argb) async {
    try {
      await _channel.invokeMethod<void>('setBackgroundColor', argb);
    } on PlatformException catch (e) {
      _logRejected('setBackgroundColor', e);
      // 原生侧拒绝（参数异常）时保持系统底色即可。
    } on MissingPluginException {
      // 没有原生实现。
    }
  }
}
