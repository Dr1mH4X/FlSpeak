import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart'
    show kBackMouseButton, kForwardMouseButton;
import 'package:flutter/services.dart';

/// 受支持的桌面鼠标侧键合成键码与辅助换算。
///
/// 仅收录 Mouse 4（`kBackMouseButton`）与 Mouse 5（`kForwardMouseButton`），
/// 不收录左键、右键与中键。合成 `keyId` 位于正 32 位保留区，与
/// `LogicalKeyboardKey` 平面隔离，可在 Dart 与 Rust `i64` 持久化中无损往返。
abstract final class HotkeyMouseButtons {
  static const int mouse4KeyId = 0x7F000004;
  static const int mouse5KeyId = 0x7F000005;

  /// macOS / Linux 原生侧键码命名空间起始位，与键盘物理键码隔离。
  static const int nativeCodeOffset = 0x10000;

  static bool isSupportedKeyId(int keyId) =>
      keyId == mouse4KeyId || keyId == mouse5KeyId;

  /// 将指针按钮变化位掩码中的首枚受支持侧键转为合成键码；忽略左/右/中键。
  static int? keyIdForButtonMask(int buttonMask) {
    if ((buttonMask & kBackMouseButton) != 0) {
      return mouse4KeyId;
    }
    if ((buttonMask & kForwardMouseButton) != 0) {
      return mouse5KeyId;
    }
    return null;
  }

  /// 从指针按钮变化位掩码中按固定顺序提取所有受支持侧键合成键码。
  static List<int> keyIdsForButtonMask(int buttonMask) {
    final ids = <int>[];
    if ((buttonMask & kBackMouseButton) != 0) {
      ids.add(mouse4KeyId);
    }
    if ((buttonMask & kForwardMouseButton) != 0) {
      ids.add(mouse5KeyId);
    }
    return ids;
  }

  /// 返回侧键展示名；非受支持侧键返回 `null`。
  static String? displayName(int keyId) => switch (keyId) {
    mouse4KeyId => 'Mouse 4',
    mouse5KeyId => 'Mouse 5',
    _ => null,
  };
}

/// 特定平台的扩展原生键码常量（与键盘常规虚拟键码隔离）。
abstract final class HotkeyNativeCodes {
  /// Windows 低级钩子中带 `LLKHF_EXTENDED` 的小键盘回车键合成码。
  static const int windowsNumpadEnter = 0x10000 | 0x0D;
}

/// 可配置快捷键的客户端动作枚举。
enum HotkeyAction {
  toggleMic('toggleMic', allowsModifiers: true),
  toggleSpeaker('toggleSpeaker', allowsModifiers: true),
  pushToTalk('pushToTalk', allowsModifiers: false),
  toggleAway('toggleAway', allowsModifiers: true),
  toggleVoiceMode('toggleVoiceMode', allowsModifiers: true),
  disconnect('disconnect', allowsModifiers: true),
  toggleScreenShare('toggleScreenShare', allowsModifiers: true);

  const HotkeyAction(this.wireId, {required this.allowsModifiers});

  /// 持久化与跨语言通道使用的稳定字符串标识。
  final String wireId;

  /// 该动作是否允许携带修饰键。
  final bool allowsModifiers;

  static HotkeyAction? fromWireId(Object? value) {
    if (value is! String) {
      return null;
    }
    for (final action in values) {
      if (action.wireId == value) {
        return action;
      }
    }
    return null;
  }
}

/// 跨平台修饰键位掩码与逻辑键换算工具。
abstract final class HotkeyModifiers {
  static const int none = 0;
  static const int ctrl = 1 << 0;
  static const int shift = 1 << 1;
  static const int alt = 1 << 2;
  static const int meta = 1 << 3;
  static const int allMask = ctrl | shift | alt | meta;

  static final Set<LogicalKeyboardKey> _modifierKeys = <LogicalKeyboardKey>{
    LogicalKeyboardKey.shift,
    LogicalKeyboardKey.shiftLeft,
    LogicalKeyboardKey.shiftRight,
    LogicalKeyboardKey.control,
    LogicalKeyboardKey.controlLeft,
    LogicalKeyboardKey.controlRight,
    LogicalKeyboardKey.alt,
    LogicalKeyboardKey.altLeft,
    LogicalKeyboardKey.altRight,
    LogicalKeyboardKey.meta,
    LogicalKeyboardKey.metaLeft,
    LogicalKeyboardKey.metaRight,
    LogicalKeyboardKey.fn,
  };

  /// 仅保留已定义的修饰键位，过滤未知高位。
  static int sanitize(int raw) => raw & allMask;

  /// 判断逻辑键是否为修饰键（含左右区分、通用键与 `fn`）。
  static bool isModifierKey(LogicalKeyboardKey key) =>
      _modifierKeys.contains(key);

  /// 将单个修饰键映射为对应掩码位；非修饰键或 `fn` 返回 `none`。
  static int maskForModifierKey(LogicalKeyboardKey key) {
    if (key == LogicalKeyboardKey.control ||
        key == LogicalKeyboardKey.controlLeft ||
        key == LogicalKeyboardKey.controlRight) {
      return ctrl;
    }
    if (key == LogicalKeyboardKey.shift ||
        key == LogicalKeyboardKey.shiftLeft ||
        key == LogicalKeyboardKey.shiftRight) {
      return shift;
    }
    if (key == LogicalKeyboardKey.alt ||
        key == LogicalKeyboardKey.altLeft ||
        key == LogicalKeyboardKey.altRight) {
      return alt;
    }
    if (key == LogicalKeyboardKey.meta ||
        key == LogicalKeyboardKey.metaLeft ||
        key == LogicalKeyboardKey.metaRight) {
      return meta;
    }
    return none;
  }

  /// 聚合一组当前按下的逻辑键对应的修饰键掩码。
  static int fromLogicalKeys(Iterable<LogicalKeyboardKey> keys) {
    var mask = none;
    for (final key in keys) {
      mask |= maskForModifierKey(key);
    }
    return mask;
  }

  /// 从 `HardwareKeyboard` 读取当前按下的修饰键掩码。
  static int fromHardwareKeyboard([HardwareKeyboard? keyboard]) {
    final hw = keyboard ?? HardwareKeyboard.instance;
    var mask = none;
    if (hw.isControlPressed) {
      mask |= ctrl;
    }
    if (hw.isShiftPressed) {
      mask |= shift;
    }
    if (hw.isAltPressed) {
      mask |= alt;
    }
    if (hw.isMetaPressed) {
      mask |= meta;
    }
    return mask;
  }

  /// 返回按固定顺序排列的修饰键展示名称列表。
  static List<String> labels(int modifiers, {TargetPlatform? platform}) {
    final sanitized = sanitize(modifiers);
    if (sanitized == none) {
      return const <String>[];
    }
    final resolvedPlatform = platform ?? defaultTargetPlatform;
    final parts = <String>[];
    if ((sanitized & ctrl) != 0) {
      parts.add('Ctrl');
    }
    if ((sanitized & alt) != 0) {
      parts.add('Alt');
    }
    if ((sanitized & shift) != 0) {
      parts.add('Shift');
    }
    if ((sanitized & meta) != 0) {
      parts.add(resolvedPlatform == TargetPlatform.macOS ? 'Cmd' : 'Meta');
    }
    return List<String>.unmodifiable(parts);
  }

  /// 将修饰键掩码格式化为 `Ctrl + Shift` 形式的字符串。
  static String format(int modifiers, {TargetPlatform? platform}) =>
      labels(modifiers, platform: platform).join(' + ');
}

/// 单个快捷键绑定：键盘 `LogicalKeyboardKey.keyId` 或鼠标侧键合成 `keyId` 与修饰键位掩码。
@immutable
class HotkeyBinding {
  const HotkeyBinding({
    required this.keyId,
    this.modifiers = HotkeyModifiers.none,
  });

  factory HotkeyBinding.fromJson(Map<String, dynamic> json) {
    final rawKeyId = json['keyId'];
    if (rawKeyId is! int || rawKeyId <= 0) {
      throw const FormatException(
        'HotkeyBinding requires a positive integer keyId',
      );
    }
    final rawModifiers = json['modifiers'];
    final int parsedModifiers;
    if (rawModifiers == null) {
      parsedModifiers = HotkeyModifiers.none;
    } else if (rawModifiers is int && rawModifiers >= 0) {
      parsedModifiers = HotkeyModifiers.sanitize(rawModifiers);
    } else {
      throw const FormatException(
        'HotkeyBinding modifiers must be a non-negative integer',
      );
    }
    return HotkeyBinding(keyId: rawKeyId, modifiers: parsedModifiers);
  }

  /// 宽容解析未知输入；字段无效时返回 `null` 而非抛异常。
  static HotkeyBinding? tryFromJson(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final rawKeyId = raw['keyId'];
    if (rawKeyId is! int || rawKeyId <= 0) {
      return null;
    }
    final rawModifiers = raw['modifiers'];
    final int parsedModifiers;
    if (rawModifiers == null) {
      parsedModifiers = HotkeyModifiers.none;
    } else if (rawModifiers is int && rawModifiers >= 0) {
      parsedModifiers = HotkeyModifiers.sanitize(rawModifiers);
    } else {
      return null;
    }
    return HotkeyBinding(keyId: rawKeyId, modifiers: parsedModifiers);
  }

  final int keyId;
  final int modifiers;

  bool get hasModifiers =>
      HotkeyModifiers.sanitize(modifiers) != HotkeyModifiers.none;

  /// 按动作策略规范化：允许修饰键时仅清理未知位，不允许时清零修饰键。
  HotkeyBinding normalized({required bool allowsModifiers}) => HotkeyBinding(
    keyId: keyId,
    modifiers: allowsModifiers
        ? HotkeyModifiers.sanitize(modifiers)
        : HotkeyModifiers.none,
  );

  /// 判断给定键码与修饰键掩码是否命中当前绑定。
  bool matches(int otherKeyId, [int otherModifiers = HotkeyModifiers.none]) =>
      keyId == otherKeyId &&
      HotkeyModifiers.sanitize(modifiers) ==
          HotkeyModifiers.sanitize(otherModifiers);

  /// 格式化为适合界面展示的快捷键文本。
  String formatLabel({TargetPlatform? platform}) {
    final mouseName = HotkeyMouseButtons.displayName(keyId);
    final String keyName;
    if (mouseName != null) {
      keyName = mouseName;
    } else {
      final key = LogicalKeyboardKey.findKeyByKeyId(keyId);
      keyName = key == null
          ? 'Key 0x${keyId.toRadixString(16)}'
          : hotkeyKeyDisplayName(key);
    }
    final modifierLabels = HotkeyModifiers.labels(
      modifiers,
      platform: platform,
    );
    if (modifierLabels.isEmpty) {
      return keyName;
    }
    return '${modifierLabels.join(' + ')} + $keyName';
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'keyId': keyId,
    'modifiers': HotkeyModifiers.sanitize(modifiers),
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is HotkeyBinding &&
          other.keyId == keyId &&
          HotkeyModifiers.sanitize(other.modifiers) ==
              HotkeyModifiers.sanitize(modifiers);

  @override
  int get hashCode => Object.hash(keyId, HotkeyModifiers.sanitize(modifiers));

  @override
  String toString() =>
      'HotkeyBinding(keyId: $keyId, modifiers: ${HotkeyModifiers.sanitize(modifiers)})';
}

/// 展示用键名。为 `keyLabel` 不直观的特殊键提供简明名称。
String hotkeyKeyDisplayName(LogicalKeyboardKey key) => switch (key) {
  LogicalKeyboardKey.space => 'Space',
  LogicalKeyboardKey.capsLock => 'Caps Lock',
  LogicalKeyboardKey.escape => 'Esc',
  LogicalKeyboardKey.numpad0 => 'Numpad 0',
  LogicalKeyboardKey.numpad1 => 'Numpad 1',
  LogicalKeyboardKey.numpad2 => 'Numpad 2',
  LogicalKeyboardKey.numpad3 => 'Numpad 3',
  LogicalKeyboardKey.numpad4 => 'Numpad 4',
  LogicalKeyboardKey.numpad5 => 'Numpad 5',
  LogicalKeyboardKey.numpad6 => 'Numpad 6',
  LogicalKeyboardKey.numpad7 => 'Numpad 7',
  LogicalKeyboardKey.numpad8 => 'Numpad 8',
  LogicalKeyboardKey.numpad9 => 'Numpad 9',
  LogicalKeyboardKey.numpadDecimal => 'Numpad .',
  LogicalKeyboardKey.numpadDivide => 'Numpad /',
  LogicalKeyboardKey.numpadMultiply => 'Numpad *',
  LogicalKeyboardKey.numpadSubtract => 'Numpad -',
  LogicalKeyboardKey.numpadAdd => 'Numpad +',
  LogicalKeyboardKey.numpadEnter => 'Numpad Enter',
  LogicalKeyboardKey.numpadEqual => 'Numpad =',
  _ => key.keyLabel.isEmpty ? 'Unknown' : key.keyLabel,
};

/// 录制快捷键时的校验失败原因。
enum HotkeyRecordingError {
  /// 只按下了修饰键，缺少可绑定的主键。
  modifierOnly,

  /// 当前平台无法把该键注册为全局热键。
  unsupportedKey,

  /// 动作只接受单键，但录制时带着修饰键。
  modifiersNotAllowed,

  /// 该「键码 + 修饰键掩码」已被其他动作占用。
  conflict,
}

/// 录制校验结果：成功时带规范化后的绑定，失败时带原因。
@immutable
class HotkeyRecordingResult {
  const HotkeyRecordingResult._({this.binding, this.error});

  const HotkeyRecordingResult.success(HotkeyBinding binding)
    : this._(binding: binding);

  const HotkeyRecordingResult.failure(HotkeyRecordingError error)
    : this._(error: error);

  final HotkeyBinding? binding;
  final HotkeyRecordingError? error;

  bool get isSuccess => binding != null;
}

/// 按键码（键盘 `LogicalKeyboardKey.keyId` 或鼠标侧键合成 `keyId`）校验一次录制
/// 并返回可持久化的绑定。
///
/// 冲突以「键码 + 修饰键掩码」判定；动作策略（是否允许修饰键）与桌面平台
/// 键码支持分别独立检查，因此调用方无需重复这些规则。
HotkeyRecordingResult validateHotkeyKeyIdRecording({
  required HotkeyAction action,
  required int keyId,
  required int modifiers,
  required Map<HotkeyAction, HotkeyBinding> bindings,
  String? operatingSystem,
}) {
  final logicalKey = HotkeyMouseButtons.isSupportedKeyId(keyId)
      ? null
      : LogicalKeyboardKey.findKeyByKeyId(keyId);
  if (logicalKey != null && HotkeyModifiers.isModifierKey(logicalKey)) {
    return const HotkeyRecordingResult.failure(
      HotkeyRecordingError.modifierOnly,
    );
  }
  final sanitized = HotkeyModifiers.sanitize(modifiers);
  if (!action.allowsModifiers && sanitized != HotkeyModifiers.none) {
    return const HotkeyRecordingResult.failure(
      HotkeyRecordingError.modifiersNotAllowed,
    );
  }
  // 仅桌面三端（Windows / macOS / Linux）提供快捷键；非桌面平台或当前平台未收录的键码均拒绝保存。
  if (keyId <= 0 ||
      !isGlobalHotkeyPlatformSupported(operatingSystem) ||
      nativeHotkeyCodeForKeyId(keyId, operatingSystem: operatingSystem) ==
          null) {
    return const HotkeyRecordingResult.failure(
      HotkeyRecordingError.unsupportedKey,
    );
  }
  final binding = HotkeyBinding(
    keyId: keyId,
    modifiers: sanitized,
  ).normalized(allowsModifiers: action.allowsModifiers);
  for (final entry in bindings.entries) {
    if (entry.key == action) {
      continue;
    }
    if (entry.value.matches(binding.keyId, binding.modifiers)) {
      return const HotkeyRecordingResult.failure(HotkeyRecordingError.conflict);
    }
  }
  return HotkeyRecordingResult.success(binding);
}

/// 校验一次键盘录制并返回可持久化的绑定。
HotkeyRecordingResult validateHotkeyRecording({
  required HotkeyAction action,
  required LogicalKeyboardKey key,
  required int modifiers,
  required Map<HotkeyAction, HotkeyBinding> bindings,
  String? operatingSystem,
}) {
  if (HotkeyModifiers.isModifierKey(key)) {
    return const HotkeyRecordingResult.failure(
      HotkeyRecordingError.modifierOnly,
    );
  }
  return validateHotkeyKeyIdRecording(
    action: action,
    keyId: key.keyId,
    modifiers: modifiers,
    bindings: bindings,
    operatingSystem: operatingSystem,
  );
}

/// 把动作与绑定整理成原生层可消费的列表；未绑定或当前平台无键码的动作跳过。
List<HotkeySyncBinding> buildNativeHotkeyBindings(
  Map<HotkeyAction, HotkeyBinding> bindings, {
  String? operatingSystem,
}) {
  final result = <HotkeySyncBinding>[];
  for (final entry in bindings.entries) {
    final binding = entry.value;
    if (binding.keyId <= 0) {
      continue;
    }
    final code = nativeHotkeyCodeForKeyId(
      binding.keyId,
      operatingSystem: operatingSystem,
    );
    if (code == null) {
      continue;
    }
    result.add(
      HotkeySyncBinding(
        action: entry.key,
        code: code,
        modifiers: HotkeyModifiers.sanitize(binding.modifiers),
      ),
    );
  }
  return List<HotkeySyncBinding>.unmodifiable(result);
}

/// 同步给原生层的单条绑定：动作标识、原生键码与修饰键掩码。
@immutable
class HotkeySyncBinding {
  const HotkeySyncBinding({
    required this.action,
    required this.code,
    required this.modifiers,
  });

  final HotkeyAction action;
  final int code;
  final int modifiers;

  Map<String, Object?> toChannel() => <String, Object?>{
    'id': action.wireId,
    'code': code,
    'modifiers': HotkeyModifiers.sanitize(modifiers),
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is HotkeySyncBinding &&
          other.action == action &&
          other.code == code &&
          other.modifiers == modifiers;

  @override
  int get hashCode => Object.hash(action, code, modifiers);
}

/// 快捷键动作的跨平台原生键码换算。
///
/// 每个动作持久化键盘 `LogicalKeyboardKey.keyId` 或鼠标侧键合成 `keyId`
/// （跨平台稳定），注册到系统时按平台取原生码：macOS 键盘为 `CGKeyCode`、侧键为
/// `0x10003` / `0x10004`，Windows 键盘为虚拟键码、侧键为 `VK_XBUTTON1` /
/// `VK_XBUTTON2`，Linux 键盘为 X11 键码（evdev + 8）、侧键为 `0x10008` / `0x10009`。
/// 裸修饰键无法跨平台统一注册全局热键，所以修饰键不能单独成为绑定。
///
/// 同一个物理键在三种键盘布局下键码未必一致（如非 ANSI 布局的标点），这里
/// 按美式布局登记；这是全局热键的常规取舍，TeamSpeak 也如此。

String _operatingSystemForPlatform(TargetPlatform platform) =>
    switch (platform) {
      TargetPlatform.macOS => 'macos',
      TargetPlatform.windows => 'windows',
      TargetPlatform.linux => 'linux',
      TargetPlatform.android => 'android',
      TargetPlatform.iOS => 'ios',
      TargetPlatform.fuchsia => 'fuchsia',
    };

/// 当前平台是否属于支持快捷键（全局与应用内）的桌面三端（Windows / macOS / Linux）。
/// Android 等非桌面端完全关闭热键子系统。
bool isDesktopHotkeyPlatform([TargetPlatform? platform]) =>
    switch (platform ?? defaultTargetPlatform) {
      TargetPlatform.macOS ||
      TargetPlatform.windows ||
      TargetPlatform.linux => true,
      TargetPlatform.android ||
      TargetPlatform.iOS ||
      TargetPlatform.fuchsia => false,
    };

/// 当前平台是否具备桌面全局热键能力。
bool isGlobalHotkeyPlatformSupported([String? operatingSystem]) {
  final os =
      operatingSystem ?? _operatingSystemForPlatform(defaultTargetPlatform);
  return os == 'macos' || os == 'windows' || os == 'linux';
}

/// 当前平台下该键码（键盘 `LogicalKeyboardKey.keyId` 或鼠标侧键合成 `keyId`）的原生码；
/// 平台不支持或键码不在支持列表里返回 `null`。
int? nativeHotkeyCodeForKeyId(int keyId, {String? operatingSystem}) {
  final codes = _mouseCodes[keyId] ?? _codes[keyId];
  if (codes == null) {
    return null;
  }
  final os =
      operatingSystem ?? _operatingSystemForPlatform(defaultTargetPlatform);
  return switch (os) {
    'macos' => codes.$1,
    'windows' => codes.$2,
    'linux' => codes.$3,
    _ => null,
  };
}

/// 当前平台下该逻辑键的原生键码；平台不支持或键不在支持列表里返回 `null`。
int? nativeHotkeyCode(LogicalKeyboardKey key, {String? operatingSystem}) =>
    nativeHotkeyCodeForKeyId(key.keyId, operatingSystem: operatingSystem);

/// 该键码（键盘或鼠标侧键）能否在当前平台注册为热键。
bool isSupportedHotkeyKeyId(int keyId, {String? operatingSystem}) =>
    nativeHotkeyCodeForKeyId(keyId, operatingSystem: operatingSystem) != null;

/// 返回键码映射表收录的全部键盘与鼠标侧键 `keyId`。
Iterable<int> supportedHotkeyKeyIds() => [..._mouseCodes.keys, ..._codes.keys];

/// 该逻辑键能否在当前平台注册为全局热键。
bool isSupportedHotkey(LogicalKeyboardKey key, {String? operatingSystem}) =>
    nativeHotkeyCode(key, operatingSystem: operatingSystem) != null;

/// (macOS code, Windows VK, Linux code) 三元组；某平台没有该键时为 null。
///
/// 鼠标侧键原生码在 macOS（`0x10003` / `0x10004`，对应 `mouseEventButtonNumber` 3/4）
/// 与 Linux（`0x10008` / `0x10009`，对应 X11 button 8/9）使用高位命名空间与键盘物理码
/// 隔离；Windows 直接使用 `VK_XBUTTON1`（`0x05`）与 `VK_XBUTTON2`（`0x06`）。
typedef _PlatformCodes = (int?, int, int);

const Map<int, _PlatformCodes> _mouseCodes = <int, _PlatformCodes>{
  HotkeyMouseButtons.mouse4KeyId: (
    HotkeyMouseButtons.nativeCodeOffset | 3,
    0x05,
    HotkeyMouseButtons.nativeCodeOffset | 8,
  ),
  HotkeyMouseButtons.mouse5KeyId: (
    HotkeyMouseButtons.nativeCodeOffset | 4,
    0x06,
    HotkeyMouseButtons.nativeCodeOffset | 9,
  ),
};

final Map<int, _PlatformCodes> _codes = _buildCodes();

Map<int, _PlatformCodes> _buildCodes() {
  final table = <LogicalKeyboardKey, _PlatformCodes>{
    // 字母。
    LogicalKeyboardKey.keyA: (0x00, 0x41, 38),
    LogicalKeyboardKey.keyB: (0x0B, 0x42, 56),
    LogicalKeyboardKey.keyC: (0x08, 0x43, 54),
    LogicalKeyboardKey.keyD: (0x02, 0x44, 40),
    LogicalKeyboardKey.keyE: (0x0E, 0x45, 26),
    LogicalKeyboardKey.keyF: (0x03, 0x46, 41),
    LogicalKeyboardKey.keyG: (0x05, 0x47, 42),
    LogicalKeyboardKey.keyH: (0x04, 0x48, 43),
    LogicalKeyboardKey.keyI: (0x22, 0x49, 31),
    LogicalKeyboardKey.keyJ: (0x26, 0x4A, 44),
    LogicalKeyboardKey.keyK: (0x28, 0x4B, 45),
    LogicalKeyboardKey.keyL: (0x25, 0x4C, 46),
    LogicalKeyboardKey.keyM: (0x2E, 0x4D, 58),
    LogicalKeyboardKey.keyN: (0x2D, 0x4E, 57),
    LogicalKeyboardKey.keyO: (0x1F, 0x4F, 32),
    LogicalKeyboardKey.keyP: (0x23, 0x50, 33),
    LogicalKeyboardKey.keyQ: (0x0C, 0x51, 24),
    LogicalKeyboardKey.keyR: (0x0F, 0x52, 27),
    LogicalKeyboardKey.keyS: (0x01, 0x53, 39),
    LogicalKeyboardKey.keyT: (0x11, 0x54, 28),
    LogicalKeyboardKey.keyU: (0x20, 0x55, 30),
    LogicalKeyboardKey.keyV: (0x09, 0x56, 55),
    LogicalKeyboardKey.keyW: (0x0D, 0x57, 25),
    LogicalKeyboardKey.keyX: (0x07, 0x58, 53),
    LogicalKeyboardKey.keyY: (0x10, 0x59, 29),
    LogicalKeyboardKey.keyZ: (0x06, 0x5A, 52),
    // 数字。
    LogicalKeyboardKey.digit0: (0x1D, 0x30, 19),
    LogicalKeyboardKey.digit1: (0x12, 0x31, 10),
    LogicalKeyboardKey.digit2: (0x13, 0x32, 11),
    LogicalKeyboardKey.digit3: (0x14, 0x33, 12),
    LogicalKeyboardKey.digit4: (0x15, 0x34, 13),
    LogicalKeyboardKey.digit5: (0x17, 0x35, 14),
    LogicalKeyboardKey.digit6: (0x16, 0x36, 15),
    LogicalKeyboardKey.digit7: (0x1A, 0x37, 16),
    LogicalKeyboardKey.digit8: (0x1C, 0x38, 17),
    LogicalKeyboardKey.digit9: (0x19, 0x39, 18),
    // 功能键。
    LogicalKeyboardKey.f1: (0x7A, 0x70, 67),
    LogicalKeyboardKey.f2: (0x78, 0x71, 68),
    LogicalKeyboardKey.f3: (0x63, 0x72, 69),
    LogicalKeyboardKey.f4: (0x76, 0x73, 70),
    LogicalKeyboardKey.f5: (0x60, 0x74, 71),
    LogicalKeyboardKey.f6: (0x61, 0x75, 72),
    LogicalKeyboardKey.f7: (0x62, 0x76, 73),
    LogicalKeyboardKey.f8: (0x64, 0x77, 74),
    LogicalKeyboardKey.f9: (0x65, 0x78, 75),
    LogicalKeyboardKey.f10: (0x6D, 0x79, 76),
    LogicalKeyboardKey.f11: (0x67, 0x7A, 95),
    LogicalKeyboardKey.f12: (0x6F, 0x7B, 96),
    LogicalKeyboardKey.f13: (0x69, 0x7C, 191),
    LogicalKeyboardKey.f14: (0x6B, 0x7D, 192),
    LogicalKeyboardKey.f15: (0x71, 0x7E, 193),
    LogicalKeyboardKey.f16: (0x6A, 0x7F, 194),
    LogicalKeyboardKey.f17: (0x40, 0x80, 195),
    LogicalKeyboardKey.f18: (0x4F, 0x81, 196),
    LogicalKeyboardKey.f19: (0x50, 0x82, 197),
    LogicalKeyboardKey.f20: (0x5A, 0x83, 198),
    // Carbon Events.h 的 kVK_F* 只定义到 F20；F21-F24 仅在 Windows/Linux 映射。
    LogicalKeyboardKey.f21: (null, 0x84, 199),
    LogicalKeyboardKey.f22: (null, 0x85, 200),
    LogicalKeyboardKey.f23: (null, 0x86, 201),
    LogicalKeyboardKey.f24: (null, 0x87, 202),
    // 小键盘。
    LogicalKeyboardKey.numpad0: (0x52, 0x60, 90),
    LogicalKeyboardKey.numpad1: (0x53, 0x61, 87),
    LogicalKeyboardKey.numpad2: (0x54, 0x62, 88),
    LogicalKeyboardKey.numpad3: (0x55, 0x63, 89),
    LogicalKeyboardKey.numpad4: (0x56, 0x64, 83),
    LogicalKeyboardKey.numpad5: (0x57, 0x65, 84),
    LogicalKeyboardKey.numpad6: (0x58, 0x66, 85),
    LogicalKeyboardKey.numpad7: (0x59, 0x67, 79),
    LogicalKeyboardKey.numpad8: (0x5B, 0x68, 80),
    LogicalKeyboardKey.numpad9: (0x5C, 0x69, 81),
    LogicalKeyboardKey.numpadDecimal: (0x41, 0x6E, 91),
    LogicalKeyboardKey.numpadDivide: (0x4B, 0x6F, 106),
    LogicalKeyboardKey.numpadMultiply: (0x43, 0x6A, 63),
    LogicalKeyboardKey.numpadSubtract: (0x4E, 0x6D, 82),
    LogicalKeyboardKey.numpadAdd: (0x45, 0x6B, 86),
    LogicalKeyboardKey.numpadEnter: (
      0x4C,
      HotkeyNativeCodes.windowsNumpadEnter,
      104,
    ),
    LogicalKeyboardKey.numpadEqual: (0x51, 0x92, 125),
    // 导航与杂项。macOS 没有 Insert 键（旧键盘的 Help 不是同一个概念）。
    LogicalKeyboardKey.space: (0x31, 0x20, 65),
    LogicalKeyboardKey.capsLock: (0x39, 0x14, 66),
    LogicalKeyboardKey.insert: (null, 0x2D, 118),
    LogicalKeyboardKey.delete: (0x75, 0x2E, 127),
    LogicalKeyboardKey.home: (0x73, 0x24, 110),
    LogicalKeyboardKey.end: (0x77, 0x23, 115),
    LogicalKeyboardKey.pageUp: (0x74, 0x21, 112),
    LogicalKeyboardKey.pageDown: (0x79, 0x22, 117),
    // 标点（美式布局）。
    LogicalKeyboardKey.backquote: (0x32, 0xC0, 49),
    LogicalKeyboardKey.minus: (0x1B, 0xBD, 20),
    LogicalKeyboardKey.equal: (0x18, 0xBB, 21),
    LogicalKeyboardKey.bracketLeft: (0x21, 0xDB, 34),
    LogicalKeyboardKey.bracketRight: (0x1E, 0xDD, 35),
    LogicalKeyboardKey.backslash: (0x2A, 0xDC, 51),
    LogicalKeyboardKey.semicolon: (0x29, 0xBA, 47),
    LogicalKeyboardKey.quote: (0x27, 0xDE, 48),
    LogicalKeyboardKey.comma: (0x2B, 0xBC, 59),
    LogicalKeyboardKey.period: (0x2F, 0xBE, 60),
    LogicalKeyboardKey.slash: (0x2C, 0xBF, 61),
  };
  return {for (final entry in table.entries) entry.key.keyId: entry.value};
}
