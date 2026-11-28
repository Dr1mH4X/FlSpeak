import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'hotkeys.dart';
import 'platform/global_hotkey.dart';

/// 单个快捷键动作当前的全局注册状态。
enum HotkeyRegistrationState {
  /// 动作未绑定。
  inactive,

  /// 原生全局监听已生效。
  registered,

  /// 当前平台没有全局热键实现。
  unsupportedPlatform,

  /// 当前平台的键码表不支持该键。
  unsupportedKey,

  /// 系统或其他程序占用了该组合。
  conflict,

  /// 缺少系统授权（macOS 输入监控 / Linux Portal）。
  permissionDenied,

  /// 注册调用失败。
  failed,
}

/// 仅 macOS（输入监控）与 Linux（XDG GlobalShortcuts Portal）存在系统级热键授权入口；
/// Windows 无授权弹窗/设置引导页，Android 不提供热键功能。
bool hotkeyPlatformSupportsPermissionPrompt(TargetPlatform platform) =>
    switch (platform) {
      TargetPlatform.macOS || TargetPlatform.linux => true,
      TargetPlatform.windows ||
      TargetPlatform.android ||
      TargetPlatform.iOS ||
      TargetPlatform.fuchsia => false,
    };

/// 动作绑定的注册结果与失败上下文。
@immutable
class HotkeyActionStatus {
  const HotkeyActionStatus({
    required this.state,
    this.binding,
    this.nativeCode,
    this.errorCode,
  });

  const HotkeyActionStatus.inactive({this.binding})
    : state = HotkeyRegistrationState.inactive,
      nativeCode = null,
      errorCode = null;

  factory HotkeyActionStatus.fromResult(
    GlobalHotkeyResult result, {
    HotkeyBinding? binding,
    int? nativeCode,
  }) => HotkeyActionStatus(
    state: switch (result.reason) {
      GlobalHotkeyReason.registered => HotkeyRegistrationState.registered,
      GlobalHotkeyReason.unsupportedPlatform =>
        HotkeyRegistrationState.unsupportedPlatform,
      GlobalHotkeyReason.unsupportedKey =>
        HotkeyRegistrationState.unsupportedKey,
      GlobalHotkeyReason.conflict => HotkeyRegistrationState.conflict,
      GlobalHotkeyReason.permissionDenied =>
        HotkeyRegistrationState.permissionDenied,
      GlobalHotkeyReason.failed => HotkeyRegistrationState.failed,
    },
    binding: binding,
    nativeCode: nativeCode,
    errorCode: result.code,
  );

  final HotkeyRegistrationState state;
  final HotkeyBinding? binding;
  final int? nativeCode;
  final int? errorCode;

  bool get isRegistered => state == HotkeyRegistrationState.registered;

  bool needsPermissionFor(TargetPlatform platform) =>
      state == HotkeyRegistrationState.permissionDenied &&
      hotkeyPlatformSupportsPermissionPrompt(platform);

  bool get needsPermission => needsPermissionFor(defaultTargetPlatform);

  bool isInAppOnlyFor(TargetPlatform platform) {
    if (!isDesktopHotkeyPlatform(platform)) {
      return false;
    }
    return switch (state) {
      HotkeyRegistrationState.unsupportedPlatform ||
      HotkeyRegistrationState.unsupportedKey ||
      HotkeyRegistrationState.conflict ||
      HotkeyRegistrationState.failed => true,
      HotkeyRegistrationState.permissionDenied =>
        !hotkeyPlatformSupportsPermissionPrompt(platform),
      HotkeyRegistrationState.inactive ||
      HotkeyRegistrationState.registered => false,
    };
  }

  bool get isInAppOnly => isInAppOnlyFor(defaultTargetPlatform);

  /// 前台恢复或打开设置页时的无弹窗自动重试判定。
  /// Linux 的 Portal 授权会弹系统确认框，只允许用户手动触发；Android 关闭热键子系统。
  bool shouldAutoRetry(TargetPlatform platform) {
    if (!isDesktopHotkeyPlatform(platform)) {
      return false;
    }
    return switch (state) {
      HotkeyRegistrationState.conflict ||
      HotkeyRegistrationState.failed => true,
      HotkeyRegistrationState.permissionDenied => switch (platform) {
        TargetPlatform.macOS || TargetPlatform.windows => true,
        TargetPlatform.linux => false,
        TargetPlatform.android ||
        TargetPlatform.iOS ||
        TargetPlatform.fuchsia => false,
      },
      HotkeyRegistrationState.inactive ||
      HotkeyRegistrationState.registered ||
      HotkeyRegistrationState.unsupportedPlatform ||
      HotkeyRegistrationState.unsupportedKey => false,
    };
  }

  bool get shouldManualRetry => switch (state) {
    HotkeyRegistrationState.conflict ||
    HotkeyRegistrationState.permissionDenied ||
    HotkeyRegistrationState.failed => true,
    HotkeyRegistrationState.inactive ||
    HotkeyRegistrationState.registered ||
    HotkeyRegistrationState.unsupportedPlatform ||
    HotkeyRegistrationState.unsupportedKey => false,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is HotkeyActionStatus &&
          other.state == state &&
          other.binding == binding &&
          other.nativeCode == nativeCode &&
          other.errorCode == errorCode;

  @override
  int get hashCode => Object.hash(state, binding, nativeCode, errorCode);

  @override
  String toString() =>
      'HotkeyActionStatus(state: ${state.name}, binding: $binding, '
      'nativeCode: $nativeCode, errorCode: $errorCode)';
}

/// 五个动作的注册状态表。
final hotkeyStatusesProvider =
    NotifierProvider<
      HotkeyStatusesController,
      Map<HotkeyAction, HotkeyActionStatus>
    >(HotkeyStatusesController.new);

class HotkeyStatusesController
    extends Notifier<Map<HotkeyAction, HotkeyActionStatus>> {
  void Function({bool manual})? _onRetryRequested;

  @override
  Map<HotkeyAction, HotkeyActionStatus> build() {
    ref.onDispose(() => _onRetryRequested = null);
    return const <HotkeyAction, HotkeyActionStatus>{};
  }

  void setStatuses(Map<HotkeyAction, HotkeyActionStatus> next) {
    if (ref.mounted) {
      state = Map<HotkeyAction, HotkeyActionStatus>.unmodifiable(next);
    }
  }

  void attachRetryHandler(void Function({bool manual}) handler) {
    _onRetryRequested = handler;
  }

  void detachRetryHandler(void Function({bool manual}) handler) {
    if (identical(_onRetryRequested, handler)) {
      _onRetryRequested = null;
    }
  }

  void requestRetry({bool manual = false}) {
    _onRetryRequested?.call(manual: manual);
  }
}
