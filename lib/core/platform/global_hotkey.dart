import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../hotkeys.dart';
import '../logging/logger.dart';

export '../hotkeys.dart'
    show
        HotkeyMouseButtons,
        isDesktopHotkeyPlatform,
        isGlobalHotkeyPlatformSupported,
        nativeHotkeyCode,
        nativeHotkeyCodeForKeyId,
        isSupportedHotkey,
        isSupportedHotkeyKeyId,
        hotkeyKeyDisplayName;

/// 快捷键录制面板打开状态；为 `true` 时全局与应用内热键触发均暂停。
final hotkeyRecordingProvider = NotifierProvider<HotkeyRecording, bool>(
  HotkeyRecording.new,
);

class HotkeyRecording extends Notifier<bool> {
  @override
  bool build() => false;

  void setRecording(bool recording) {
    if (ref.mounted) state = recording;
  }
}

/// 原生全局热键注册结果原因。
enum GlobalHotkeyReason {
  registered,
  unsupportedPlatform,
  unsupportedKey,
  conflict,
  permissionDenied,
  failed,
}

/// `flspeak/global_hotkey` 注册调用的结构化结果。
@immutable
class GlobalHotkeyResult {
  const GlobalHotkeyResult({required this.ok, required this.reason, this.code});

  factory GlobalHotkeyResult.fromChannel(Object? raw) {
    if (raw is bool) {
      return GlobalHotkeyResult(
        ok: raw,
        reason: raw ? GlobalHotkeyReason.registered : GlobalHotkeyReason.failed,
      );
    }
    if (raw is Map) {
      final rawOk = raw['ok'];
      final rawReason = raw['reason'];
      final rawCode = raw['code'];
      if (rawOk is bool) {
        final reason = _parseReason(rawReason, ok: rawOk);
        final code = rawCode is int ? rawCode : null;
        return GlobalHotkeyResult(ok: rawOk, reason: reason, code: code);
      }
    }
    return const GlobalHotkeyResult(
      ok: false,
      reason: GlobalHotkeyReason.failed,
    );
  }

  final bool ok;
  final GlobalHotkeyReason reason;
  final int? code;

  bool get shouldRetry => switch (reason) {
    GlobalHotkeyReason.conflict ||
    GlobalHotkeyReason.permissionDenied ||
    GlobalHotkeyReason.failed => true,
    GlobalHotkeyReason.registered ||
    GlobalHotkeyReason.unsupportedPlatform ||
    GlobalHotkeyReason.unsupportedKey => false,
  };

  static GlobalHotkeyReason _parseReason(Object? raw, {required bool ok}) {
    if (raw is String) {
      for (final value in GlobalHotkeyReason.values) {
        if (value.name == raw) return value;
      }
    }
    return ok ? GlobalHotkeyReason.registered : GlobalHotkeyReason.failed;
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is GlobalHotkeyResult &&
          other.ok == ok &&
          other.reason == reason &&
          other.code == code;

  @override
  int get hashCode => Object.hash(ok, reason, code);

  @override
  String toString() =>
      'GlobalHotkeyResult(ok: $ok, reason: ${reason.name}, code: $code)';
}

/// `flspeak/global_hotkey` 通道的 Dart 侧封装（仅桌面三端启用）。
///
/// 原生实现只存在于桌面 runner（macOS Listen-Only `CGEventTap`、Windows 低级
/// 键盘/鼠标侧键钩子 `WH_KEYBOARD_LL` / `WH_MOUSE_LL`、Linux X11 XInput2 /
/// Wayland Portal）；Android 等非桌面端直接短路不发起通道调用。按键事件由原生推到
/// [setHandler] 注册的回调。
class GlobalHotkey {
  const GlobalHotkey();

  static const MethodChannel _channel = MethodChannel('flspeak/global_hotkey');

  /// 设置原生事件的接收端；不传参即清除。
  ///
  /// 回调按动作标识分发，原生只负责观察按键并上报 id，动作语义归 Dart 侧。
  void setHandler({
    void Function(HotkeyAction action)? onKeyDown,
    void Function(HotkeyAction action)? onKeyUp,
  }) {
    if (onKeyDown == null && onKeyUp == null) {
      _channel.setMethodCallHandler(null);
      return;
    }
    _channel.setMethodCallHandler((call) async {
      final action = _actionFromArguments(call.arguments);
      if (action == null) {
        logWarn(
          'Ignored global hotkey callback with unknown action id',
          target: 'hotkey',
          fields: <String, dynamic>{
            'method': call.method,
            'action_id': _rawActionId(call.arguments),
          },
        );
        return null;
      }
      switch (call.method) {
        case 'onKeyDown':
          onKeyDown?.call(action);
        case 'onKeyUp':
          onKeyUp?.call(action);
      }
      return null;
    });
  }

  static Object? _rawActionId(Object? arguments) =>
      arguments is Map ? arguments['id'] : null;

  static HotkeyAction? _actionFromArguments(Object? arguments) {
    if (arguments is! Map) {
      return null;
    }
    return HotkeyAction.fromWireId(arguments['id']);
  }

  /// 批量同步已配置动作到原生层，返回逐动作注册结果。
  ///
  /// 非桌面端直接返回空映射，不发起原生调用；桌面端传入空列表时注销全部监听，
  /// 原生实现缺失时按 `unsupportedPlatform` 返回，由调用方退回应用内按键。
  Future<Map<HotkeyAction, GlobalHotkeyResult>> syncBindings(
    List<HotkeySyncBinding> bindings,
  ) async {
    if (!isDesktopHotkeyPlatform()) {
      return const <HotkeyAction, GlobalHotkeyResult>{};
    }
    if (bindings.isEmpty) {
      await unregisterAll();
      return const <HotkeyAction, GlobalHotkeyResult>{};
    }
    final Object? raw;
    try {
      raw = await _channel.invokeMethod<Object?>(
        'syncBindings',
        <Map<String, Object?>>[
          for (final binding in bindings) binding.toChannel(),
        ],
      );
    } on MissingPluginException {
      return <HotkeyAction, GlobalHotkeyResult>{
        for (final binding in bindings)
          binding.action: const GlobalHotkeyResult(
            ok: false,
            reason: GlobalHotkeyReason.unsupportedPlatform,
          ),
      };
    } on PlatformException catch (e) {
      logWarn(
        'Global hotkey sync failed',
        target: 'hotkey',
        fields: <String, dynamic>{
          'operation': 'syncBindings',
          'code': e.code,
          'message': e.message,
          'actions': [for (final b in bindings) b.action.wireId].join(','),
        },
        error: e,
      );
      return <HotkeyAction, GlobalHotkeyResult>{
        for (final binding in bindings)
          binding.action: const GlobalHotkeyResult(
            ok: false,
            reason: GlobalHotkeyReason.failed,
          ),
      };
    }
    if (raw is! Map) {
      return <HotkeyAction, GlobalHotkeyResult>{
        for (final binding in bindings)
          binding.action: const GlobalHotkeyResult(
            ok: false,
            reason: GlobalHotkeyReason.unsupportedPlatform,
          ),
      };
    }
    return <HotkeyAction, GlobalHotkeyResult>{
      for (final binding in bindings)
        binding.action: GlobalHotkeyResult.fromChannel(
          raw[binding.action.wireId],
        ),
    };
  }

  /// 注销全部原生监听；非桌面端或未注册时静默返回。
  Future<void> unregisterAll() async {
    if (!isDesktopHotkeyPlatform()) {
      return;
    }
    try {
      await _channel.invokeMethod<void>('unregisterAll');
    } on PlatformException catch (e) {
      // 平台不支持或未注册。
      logWarn(
        'Global hotkey unregister failed',
        target: 'hotkey',
        fields: <String, dynamic>{
          'operation': 'unregisterAll',
          'code': e.code,
          'message': e.message,
        },
        error: e,
      );
    } on MissingPluginException {
      // 同上。
    }
  }

  /// 按需向系统申请全局按键监听权限（仅 macOS Input Monitoring 实现）。
  Future<bool> requestPermission() async {
    if (defaultTargetPlatform != TargetPlatform.macOS) {
      return false;
    }
    try {
      return await _channel.invokeMethod<bool>('requestPermission') ?? false;
    } on PlatformException catch (e) {
      logWarn(
        'Global hotkey permission request failed',
        target: 'hotkey',
        fields: <String, dynamic>{
          'operation': 'requestPermission',
          'code': e.code,
          'message': e.message,
        },
        error: e,
      );
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// 打开系统设置中对应的全局按键监听权限页（仅 macOS 输入监控实现）。
  Future<bool> openPermissionSettings() async {
    if (defaultTargetPlatform != TargetPlatform.macOS) {
      return false;
    }
    try {
      return await _channel.invokeMethod<bool>('openPermissionSettings') ??
          false;
    } on PlatformException catch (e) {
      logWarn(
        'Opening global hotkey permission settings failed',
        target: 'hotkey',
        fields: <String, dynamic>{
          'operation': 'openPermissionSettings',
          'code': e.code,
          'message': e.message,
        },
        error: e,
      );
      return false;
    } on MissingPluginException {
      return false;
    }
  }
}
