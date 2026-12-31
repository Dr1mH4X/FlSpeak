import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flspeak_ffi/flspeak_ffi.dart' as ffi;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:talker/talker.dart' show LogLevel;

import 'hotkeys.dart';
import 'logging/logger.dart';
import 'server_icon.dart';

/// 外观偏好的三档。存进 JSON 的是稳定字符串，改枚举名不会毁掉已有文件。
enum AppThemePreference {
  system('system'),
  light('light'),
  dark('dark');

  const AppThemePreference(this.id);

  final String id;

  static AppThemePreference fromId(Object? value) {
    for (final mode in values) {
      if (mode.id == value) {
        return mode;
      }
    }
    return AppThemePreference.system;
  }
}

/// 主题种子色默认值与预设色板，首项为应用品牌色。
const int defaultPrimaryColor = 0xFFC44D78;

const List<int> defaultPrimaryColors = [
  defaultPrimaryColor,
  0xFF007AFF,
  0xFFCB30E0,
  0xFFFF2D55,
  0xFFFF383C,
  0xFFFF8D28,
  0xFFFFCC00,
  0xFF34C759,
  0xFF8E8E93,
];

const double minTextScale = 0.8;
const double maxTextScale = 1.4;

/// 主题色彩生成风格。
enum AppColorStyle {
  vivid('vivid'),
  tinted('tinted'),
  soft('soft'),
  monochrome('monochrome');

  const AppColorStyle(this.id);

  final String id;

  static AppColorStyle fromId(Object? value) {
    for (final style in values) {
      if (style.id == value) {
        return style;
      }
    }
    return AppColorStyle.vivid;
  }
}

/// 液态玻璃质感档位。默认关闭以减轻低性能设备的离屏捕获与着色器负担。
enum LiquidGlassMode {
  none('none'),
  standard('standard'),
  ultra('ultra');

  const LiquidGlassMode(this.id);

  final String id;

  static LiquidGlassMode fromId(Object? value) {
    for (final mode in values) {
      if (mode.id == value) {
        return mode;
      }
    }
    return LiquidGlassMode.none;
  }
}

/// 用户卡电平条跟随的音频源。JSON 存稳定字符串，改枚举名不毁旧文件。
enum VoiceMeterSource {
  microphone('microphone'),
  received('received');

  const VoiceMeterSource(this.id);

  final String id;

  static VoiceMeterSource fromId(Object? value) {
    for (final source in values) {
      if (source.id == value) {
        return source;
      }
    }
    return VoiceMeterSource.microphone;
  }
}

/// 屏幕共享默认分辨率与码率档位。
enum ScreenShareResolutionPreset {
  p720('720p', width: 1280, height: 720, bitrateKbps: 5000),
  p1080('1080p', width: 1920, height: 1080, bitrateKbps: 8000);

  const ScreenShareResolutionPreset(
    this.id, {
    required this.width,
    required this.height,
    required this.bitrateKbps,
  });

  final String id;
  final int width;
  final int height;
  final int bitrateKbps;

  int get maxBitrateBps => bitrateKbps * 1000;

  static ScreenShareResolutionPreset fromId(Object? value) {
    for (final preset in values) {
      if (preset.id == value) {
        return preset;
      }
    }
    return ScreenShareResolutionPreset.p720;
  }
}

/// 屏幕共享默认帧率档位。
enum ScreenShareFrameRatePreset {
  fps30(30),
  fps60(60);

  const ScreenShareFrameRatePreset(this.fps);

  final int fps;

  static ScreenShareFrameRatePreset fromFps(Object? value) {
    if (value is num) {
      final intVal = value.toInt();
      for (final preset in values) {
        if (preset.fps == intVal) {
          return preset;
        }
      }
    } else if (value is String) {
      final parsed = int.tryParse(value);
      if (parsed != null) {
        return fromFps(parsed);
      }
    }
    return ScreenShareFrameRatePreset.fps30;
  }
}

/// 屏幕共享视频编码器与硬件加速偏好。
enum ScreenShareCodecPreference {
  /// VP8 优先（TS6 官方桌面端兼容性最佳）。
  vp8('vp8'),

  /// H.264 优先（优先调用显卡硬件编码与解码加速）。
  h264('h264');

  const ScreenShareCodecPreference(this.id);

  final String id;

  static ScreenShareCodecPreference fromId(Object? value) {
    for (final codec in values) {
      if (codec.id == value) {
        return codec;
      }
    }
    return ScreenShareCodecPreference.h264;
  }
}

/// 屏幕共享在带宽受限时的降级策略。
enum ScreenShareDegradationPreference {
  maintainResolution('maintainResolution'),
  maintainFramerate('maintainFramerate');

  const ScreenShareDegradationPreference(this.id);

  final String id;

  static ScreenShareDegradationPreference fromId(Object? value) {
    for (final pref in values) {
      if (pref.id == value) {
        return pref;
      }
    }
    return ScreenShareDegradationPreference.maintainFramerate;
  }
}

/// 应用日志等级，前后端文件日志共用同一阈值。
enum AppLogLevel {
  debug('debug'),
  info('info'),
  warning('warning'),
  error('error');

  const AppLogLevel(this.id);

  final String id;

  /// Debug 模式默认 `debug`，Release 模式默认 `info`。
  static const AppLogLevel defaultForBuild = kDebugMode
      ? AppLogLevel.debug
      : AppLogLevel.info;

  LogLevel get talkerLevel => switch (this) {
    AppLogLevel.debug => LogLevel.debug,
    AppLogLevel.info => LogLevel.info,
    AppLogLevel.warning => LogLevel.warning,
    AppLogLevel.error => LogLevel.error,
  };

  static AppLogLevel fromId(Object? value) {
    for (final level in values) {
      if (level.id == value) {
        return level;
      }
    }
    return defaultForBuild;
  }
}

/// 昵称、最近连接时间与界面偏好。
///
/// 这是界面元数据，不是身份私钥：私钥始终只由 Rust 读写。等后端把身份模型
/// 扩成多身份后，这里会一起迁到 Rust 的身份记录里。
@immutable
class SessionPreferences {
  const SessionPreferences({
    required this.nickname,
    this.lastConnected = const <String, DateTime>{},
    this.locale,
    this.theme = AppThemePreference.system,
    this.pureBlack = false,
    this.primaryColor = defaultPrimaryColor,
    this.primaryColors = defaultPrimaryColors,
    this.colorStyle = AppColorStyle.vivid,
    this.floatingNavigationBar = true,
    this.liquidGlass = LiquidGlassMode.none,
    this.fontFamily,
    this.textScaleEnabled = false,
    this.textScale = 1.0,
    Map<HotkeyAction, HotkeyBinding> hotkeys =
        const <HotkeyAction, HotkeyBinding>{},
    int? pttHotkey,
    this.channelPanelWidth,
    this.streamViewerHeight,
    this.voiceMeterSource = VoiceMeterSource.microphone,
    this.serverIcons = const {},
    Map<String, Set<int>> collapsedChannels = const <String, Set<int>>{},
    this.screenShareResolution = ScreenShareResolutionPreset.p720,
    this.screenShareFrameRate = ScreenShareFrameRatePreset.fps30,
    this.screenShareCodec = ScreenShareCodecPreference.h264,
    this.screenShareDegradation =
        ScreenShareDegradationPreference.maintainFramerate,
    this.noiseSuppression = true,
    this.autoCheckUpdate = true,
    this.closeToTray = true,
    this.showServerQueryClients = false,
    this.logLevel = AppLogLevel.defaultForBuild,
  }) : _rawHotkeys = hotkeys,
       _rawPttHotkey = pttHotkey,
       _rawCollapsedChannels = collapsedChannels;

  /// 没有设置过昵称时的默认值。
  static const fallbackNickname = 'FlSpeakUser';

  /// 将原始昵称归一化为展示/提交值（空白时回退默认昵称）。
  static String normalizeNickname(String raw) {
    final trimmed = raw.trim();
    return trimmed.isEmpty ? fallbackNickname : trimmed;
  }

  /// 旧版默认值；已持久化的文件里可能出现，读取时按未设置处理。
  static const _legacyFallbackNickname = 'ts-client';

  /// 判断给定昵称是否属于用户显式设置的名字（排除占位昵称与旧版默认值）。
  static bool isExplicitNickname(String raw) {
    final trimmed = raw.trim();
    return trimmed.isNotEmpty &&
        trimmed != fallbackNickname &&
        trimmed != _legacyFallbackNickname;
  }

  final String nickname;

  /// 用户是否显式设置过昵称；占位昵称与旧版默认值都视为未设置。
  bool get hasExplicitNickname => isExplicitNickname(nickname);

  /// 服务器 id → 最近一次成功连接的时间，仅用于排序与「上次连接」。
  final Map<String, DateTime> lastConnected;

  /// `null` 表示跟随系统；否则是 `zh` / `en` 这样的语言码。
  final String? locale;

  final AppThemePreference theme;
  final bool pureBlack;
  final int primaryColor;
  final List<int> primaryColors;
  final AppColorStyle colorStyle;
  final bool floatingNavigationBar;
  final LiquidGlassMode liquidGlass;
  final String? fontFamily;
  final bool textScaleEnabled;
  final double textScale;

  final Map<HotkeyAction, HotkeyBinding> _rawHotkeys;
  final int? _rawPttHotkey;

  /// 各动作快捷键绑定（键码与修饰键位掩码）；已按动作规则规范化且不可变。
  Map<HotkeyAction, HotkeyBinding> get hotkeys =>
      Map<HotkeyAction, HotkeyBinding>.unmodifiable(
        _normalizeHotkeyMap(_rawHotkeys, _rawPttHotkey),
      );

  /// 读取指定动作当前生效的快捷键绑定。
  HotkeyBinding? hotkeyFor(HotkeyAction action) {
    final direct = _rawHotkeys[action];
    if (direct != null && direct.keyId > 0) {
      return direct.normalized(allowsModifiers: action.allowsModifiers);
    }
    if (action == HotkeyAction.pushToTalk &&
        _rawPttHotkey != null &&
        _rawPttHotkey > 0) {
      return HotkeyBinding(keyId: _rawPttHotkey);
    }
    return null;
  }

  /// 按住说话快捷键：键盘 `LogicalKeyboardKey.keyId` 或鼠标侧键合成 `keyId`，
  /// `null` 表示未设置。`keyId` 跨平台稳定，注册到系统时再按平台换算成原生码。
  int? get pttHotkey {
    final binding = hotkeyFor(HotkeyAction.pushToTalk);
    if (binding == null || binding.hasModifiers || binding.keyId <= 0) {
      return null;
    }
    return binding.keyId;
  }

  /// 返回更新或清除指定动作快捷键后的新偏好快照。
  SessionPreferences withHotkey(HotkeyAction action, HotkeyBinding? binding) {
    final next = Map<HotkeyAction, HotkeyBinding>.from(hotkeys);
    if (binding == null || binding.keyId <= 0) {
      next.remove(action);
    } else {
      next[action] = binding.normalized(
        allowsModifiers: action.allowsModifiers,
      );
    }
    final pttBinding = next[HotkeyAction.pushToTalk];
    final syncedPtt =
        pttBinding != null && !pttBinding.hasModifiers && pttBinding.keyId > 0
        ? pttBinding.keyId
        : null;
    return copyWith(
      hotkeys: Map<HotkeyAction, HotkeyBinding>.unmodifiable(next),
      pttHotkey: syncedPtt,
    );
  }

  /// 频道栏宽度（逻辑像素）；`null` 表示用默认宽度。
  final double? channelPanelWidth;

  /// 屏幕共享展示区域高度（逻辑像素）；`null` 表示用默认自适应高度。
  final double? streamViewerHeight;

  final VoiceMeterSource voiceMeterSource;
  final Map<String, ServerIconChoice> serverIcons;
  final Map<String, Set<int>> _rawCollapsedChannels;

  /// 各服务器频道树已折叠的父频道 ID 集合（不可变视图）。
  Map<String, Set<int>> get collapsedChannels =>
      Map<String, Set<int>>.unmodifiable(
        _normalizeCollapsedChannels(_rawCollapsedChannels),
      );

  /// 读取指定服务器的已折叠父频道 ID 集合。
  Set<int> collapsedChannelsFor(String? serverId) {
    if (serverId == null || serverId.trim().isEmpty) {
      return const <int>{};
    }
    final ids = _rawCollapsedChannels[serverId.trim()];
    if (ids == null || ids.isEmpty) {
      return const <int>{};
    }
    final filtered = ids.where((id) => id > 0).toSet();
    return filtered.isEmpty ? const <int>{} : Set<int>.unmodifiable(filtered);
  }

  static Map<String, Set<int>> _normalizeCollapsedChannels(
    Map<String, Set<int>> raw,
  ) {
    final result = <String, Set<int>>{};
    for (final entry in raw.entries) {
      final key = entry.key.trim();
      if (key.isEmpty) {
        continue;
      }
      final ids = entry.value.where((id) => id > 0).toSet();
      if (ids.isNotEmpty) {
        result[key] = Set<int>.unmodifiable(ids);
      }
    }
    return result;
  }

  final ScreenShareResolutionPreset screenShareResolution;
  final ScreenShareFrameRatePreset screenShareFrameRate;
  final ScreenShareCodecPreference screenShareCodec;
  final ScreenShareDegradationPreference screenShareDegradation;
  final bool noiseSuppression;
  final bool autoCheckUpdate;
  final bool closeToTray;
  final bool showServerQueryClients;
  final AppLogLevel logLevel;

  SessionPreferences copyWith({
    String? nickname,
    Map<String, DateTime>? lastConnected,
    Object? locale = _unset,
    AppThemePreference? theme,
    bool? pureBlack,
    int? primaryColor,
    List<int>? primaryColors,
    AppColorStyle? colorStyle,
    bool? floatingNavigationBar,
    LiquidGlassMode? liquidGlass,
    Object? fontFamily = _unset,
    bool? textScaleEnabled,
    double? textScale,
    Object? hotkeys = _unset,
    Object? pttHotkey = _unset,
    Object? channelPanelWidth = _unset,
    Object? streamViewerHeight = _unset,
    VoiceMeterSource? voiceMeterSource,
    Map<String, ServerIconChoice>? serverIcons,
    Map<String, Set<int>>? collapsedChannels,
    ScreenShareResolutionPreset? screenShareResolution,
    ScreenShareFrameRatePreset? screenShareFrameRate,
    ScreenShareCodecPreference? screenShareCodec,
    ScreenShareDegradationPreference? screenShareDegradation,
    bool? noiseSuppression,
    bool? autoCheckUpdate,
    bool? closeToTray,
    bool? showServerQueryClients,
    AppLogLevel? logLevel,
  }) {
    final (resolvedHotkeys, resolvedPttHotkey) = _resolveHotkeys(
      _rawHotkeys,
      _rawPttHotkey,
      hotkeys,
      pttHotkey,
    );
    return SessionPreferences(
      nickname: nickname ?? this.nickname,
      lastConnected: lastConnected ?? this.lastConnected,
      locale: identical(locale, _unset) ? this.locale : locale as String?,
      theme: theme ?? this.theme,
      pureBlack: pureBlack ?? this.pureBlack,
      primaryColor: primaryColor ?? this.primaryColor,
      primaryColors: primaryColors ?? this.primaryColors,
      colorStyle: colorStyle ?? this.colorStyle,
      floatingNavigationBar:
          floatingNavigationBar ?? this.floatingNavigationBar,
      liquidGlass: liquidGlass ?? this.liquidGlass,
      fontFamily: identical(fontFamily, _unset)
          ? this.fontFamily
          : fontFamily as String?,
      textScaleEnabled: textScaleEnabled ?? this.textScaleEnabled,
      textScale: textScale ?? this.textScale,
      hotkeys: resolvedHotkeys,
      pttHotkey: resolvedPttHotkey,
      channelPanelWidth: identical(channelPanelWidth, _unset)
          ? this.channelPanelWidth
          : channelPanelWidth as double?,
      streamViewerHeight: identical(streamViewerHeight, _unset)
          ? this.streamViewerHeight
          : streamViewerHeight as double?,
      voiceMeterSource: voiceMeterSource ?? this.voiceMeterSource,
      serverIcons: serverIcons ?? this.serverIcons,
      collapsedChannels: collapsedChannels ?? _rawCollapsedChannels,
      screenShareResolution:
          screenShareResolution ?? this.screenShareResolution,
      screenShareFrameRate: screenShareFrameRate ?? this.screenShareFrameRate,
      screenShareCodec: screenShareCodec ?? this.screenShareCodec,
      screenShareDegradation:
          screenShareDegradation ?? this.screenShareDegradation,
      noiseSuppression: noiseSuppression ?? this.noiseSuppression,
      autoCheckUpdate: autoCheckUpdate ?? this.autoCheckUpdate,
      closeToTray: closeToTray ?? this.closeToTray,
      showServerQueryClients:
          showServerQueryClients ?? this.showServerQueryClients,
      logLevel: logLevel ?? this.logLevel,
    );
  }

  static Map<HotkeyAction, HotkeyBinding> _normalizeHotkeyMap(
    Map<HotkeyAction, HotkeyBinding> raw,
    int? legacyPttHotkey,
  ) {
    final normalized = <HotkeyAction, HotkeyBinding>{
      for (final entry in raw.entries)
        if (entry.value.keyId > 0)
          entry.key: entry.value.normalized(
            allowsModifiers: entry.key.allowsModifiers,
          ),
    };
    if (!normalized.containsKey(HotkeyAction.pushToTalk) &&
        legacyPttHotkey != null &&
        legacyPttHotkey > 0) {
      normalized[HotkeyAction.pushToTalk] = HotkeyBinding(
        keyId: legacyPttHotkey,
      );
    }
    return normalized;
  }

  static (Map<HotkeyAction, HotkeyBinding>, int?) _resolveHotkeys(
    Map<HotkeyAction, HotkeyBinding> currentHotkeys,
    int? currentPttHotkey,
    Object? hotkeysArg,
    Object? pttHotkeyArg,
  ) {
    if (!identical(hotkeysArg, _unset)) {
      final rawMap = hotkeysArg as Map<HotkeyAction, HotkeyBinding>;
      final normalized = <HotkeyAction, HotkeyBinding>{
        for (final entry in rawMap.entries)
          if (entry.value.keyId > 0)
            entry.key: entry.value.normalized(
              allowsModifiers: entry.key.allowsModifiers,
            ),
      };
      if (!identical(pttHotkeyArg, _unset) &&
          !normalized.containsKey(HotkeyAction.pushToTalk) &&
          pttHotkeyArg is int &&
          pttHotkeyArg > 0) {
        normalized[HotkeyAction.pushToTalk] = HotkeyBinding(
          keyId: pttHotkeyArg,
        );
      }
      final pttBinding = normalized[HotkeyAction.pushToTalk];
      final syncedPtt =
          pttBinding != null && !pttBinding.hasModifiers && pttBinding.keyId > 0
          ? pttBinding.keyId
          : null;
      return (
        Map<HotkeyAction, HotkeyBinding>.unmodifiable(normalized),
        syncedPtt,
      );
    }
    if (!identical(pttHotkeyArg, _unset)) {
      final next = _normalizeHotkeyMap(currentHotkeys, currentPttHotkey);
      final nextPtt = pttHotkeyArg as int?;
      if (nextPtt == null || nextPtt <= 0) {
        next.remove(HotkeyAction.pushToTalk);
        return (Map<HotkeyAction, HotkeyBinding>.unmodifiable(next), null);
      }
      next[HotkeyAction.pushToTalk] = HotkeyBinding(keyId: nextPtt);
      return (Map<HotkeyAction, HotkeyBinding>.unmodifiable(next), nextPtt);
    }
    return (currentHotkeys, currentPttHotkey);
  }

  Map<String, Object?> toJson() => {
    'schemaVersion': 5,
    'nickname': nickname,
    'lastConnected': {
      for (final entry in lastConnected.entries)
        entry.key: entry.value.millisecondsSinceEpoch,
    },
    'locale': locale,
    'theme': theme.id,
    'pureBlack': pureBlack,
    'primaryColor': primaryColor,
    'primaryColors': primaryColors,
    'colorStyle': colorStyle.id,
    'floatingNavigationBar': floatingNavigationBar,
    'liquidGlass': liquidGlass.id,
    'fontFamily': fontFamily,
    'textScaleEnabled': textScaleEnabled,
    'textScale': textScale,
    'hotkeys': <String, Object?>{
      for (final entry in hotkeys.entries)
        entry.key.wireId: entry.value.toJson(),
    },
    'pttHotkey': pttHotkey,
    'channelPanelWidth': channelPanelWidth,
    'streamViewerHeight': streamViewerHeight,
    'voiceMeterSource': voiceMeterSource.id,
    'serverIcons': serverIcons.map((id, icon) => MapEntry(id, icon.id)),
    'collapsedChannels': <String, Object?>{
      for (final entry in collapsedChannels.entries)
        if (entry.value.isNotEmpty) entry.key: (entry.value.toList()..sort()),
    },
    'screenShareResolution': screenShareResolution.id,
    'screenShareFrameRate': screenShareFrameRate.fps,
    'screenShareCodec': screenShareCodec.id,
    'screenShareDegradation': screenShareDegradation.id,
    'noiseSuppression': noiseSuppression,
    'autoCheckUpdate': autoCheckUpdate,
    'closeToTray': closeToTray,
    'showServerQueryClients': showServerQueryClients,
    'logLevel': logLevel.id,
  };

  static int? _parseOpaqueColor(Object? raw) {
    if (raw is int) {
      return 0xFF000000 | (raw & 0x00FFFFFF);
    }
    return null;
  }

  static List<int> _parsePrimaryColors(Object? raw) {
    if (raw is! List) {
      return defaultPrimaryColors;
    }
    final seen = <int>{};
    final result = <int>[];
    for (final entry in raw) {
      final parsed = _parseOpaqueColor(entry);
      if (parsed != null && seen.add(parsed)) {
        result.add(parsed);
      }
    }
    return result.isEmpty ? defaultPrimaryColors : List.unmodifiable(result);
  }

  static SessionPreferences fromJson(Map<String, Object?> json) {
    final ui = json['ui'] is Map
        ? (json['ui'] as Map).cast<String, Object?>()
        : json;
    final rawLastConnected = ui['lastConnected'];
    final lastConnected = <String, DateTime>{};
    if (rawLastConnected is Map) {
      for (final entry in rawLastConnected.entries) {
        final key = entry.key;
        final value = entry.value;
        if (key is String && value is int) {
          lastConnected[key] = DateTime.fromMillisecondsSinceEpoch(value);
        }
      }
    }
    final rawIcons = ui['serverIcons'];
    final serverIcons = <String, ServerIconChoice>{};
    if (rawIcons is Map) {
      for (final entry in rawIcons.entries) {
        if (entry.key is String && entry.value is String) {
          serverIcons[entry.key as String] = ServerIconChoice.fromId(
            entry.value,
          );
        }
      }
    }
    final rawCollapsed = ui['collapsedChannels'];
    final collapsedChannels = <String, Set<int>>{};
    if (rawCollapsed is Map) {
      for (final entry in rawCollapsed.entries) {
        final rawKey = entry.key;
        final rawValue = entry.value;
        if (rawKey is! String || rawValue is! List) {
          continue;
        }
        final key = rawKey.trim();
        if (key.isEmpty) {
          continue;
        }
        final ids = <int>{
          for (final item in rawValue)
            if (item is int && item > 0) item,
        };
        if (ids.isNotEmpty) {
          collapsedChannels[key] = Set<int>.unmodifiable(ids);
        }
      }
    }
    final rawNickname = ui['nickname'];
    final nickname = rawNickname is String ? rawNickname.trim() : '';
    final rawLocale = ui['locale'];
    final rawFontFamily = ui['fontFamily'];
    final trimmedFontFamily = rawFontFamily is String
        ? rawFontFamily.trim()
        : '';
    final rawTextScale = ui['textScale'];
    final rawPttHotkey = ui['pttHotkey'];
    final int? legacyPttHotkey = rawPttHotkey is int && rawPttHotkey > 0
        ? rawPttHotkey
        : null;
    final parsedHotkeys = <HotkeyAction, HotkeyBinding>{};
    final rawHotkeys = ui['hotkeys'];
    if (rawHotkeys is Map) {
      for (final entry in rawHotkeys.entries) {
        final action = HotkeyAction.fromWireId(entry.key);
        if (action == null) {
          continue;
        }
        final binding = HotkeyBinding.tryFromJson(entry.value);
        if (binding == null) {
          logWarn(
            'ignored invalid hotkey binding in preferences',
            target: 'preferences',
            fields: <String, dynamic>{'action_id': action.wireId},
          );
          continue;
        }
        parsedHotkeys[action] = binding.normalized(
          allowsModifiers: action.allowsModifiers,
        );
      }
    }
    if (!parsedHotkeys.containsKey(HotkeyAction.pushToTalk) &&
        legacyPttHotkey != null) {
      parsedHotkeys[HotkeyAction.pushToTalk] = HotkeyBinding(
        keyId: legacyPttHotkey,
      );
    }
    final pttBinding = parsedHotkeys[HotkeyAction.pushToTalk];
    if (rawPttHotkey != null && legacyPttHotkey == null) {
      logWarn(
        'ignored invalid legacy pttHotkey during migration',
        target: 'preferences',
        fields: <String, dynamic>{
          'value_type': rawPttHotkey.runtimeType.toString(),
        },
      );
    }
    final rawPanelWidth = ui['channelPanelWidth'];
    final rawStreamViewerHeight = ui['streamViewerHeight'];
    if (rawTextScale is num &&
        (!rawTextScale.isFinite ||
            rawTextScale < minTextScale ||
            rawTextScale > maxTextScale)) {
      logWarn(
        'textScale out of range; using a clamped or default value',
        target: 'preferences',
        fields: <String, dynamic>{
          'field': 'textScale',
          'finite': rawTextScale.isFinite,
          if (rawTextScale.isFinite) 'value': rawTextScale.toDouble(),
          'min': minTextScale,
          'max': maxTextScale,
        },
      );
    }
    for (final (field, raw) in <(String, Object?)>[
      ('channelPanelWidth', rawPanelWidth),
      ('streamViewerHeight', rawStreamViewerHeight),
    ]) {
      if (raw is num && !raw.isFinite) {
        logWarn(
          'non-finite numeric preference ignored',
          target: 'preferences',
          fields: <String, dynamic>{'field': field},
        );
      }
    }
    final audio = json['audio'] is Map
        ? (json['audio'] as Map).cast<String, Object?>()
        : null;
    final rawNoiseSuppression =
        audio != null && audio.containsKey('noiseSuppression')
        ? audio['noiseSuppression']
        : ui.containsKey('noiseSuppression')
        ? ui['noiseSuppression']
        : json['noiseSuppression'];
    final rawAutoCheckUpdate = ui['autoCheckUpdate'];
    final rawCloseToTray = ui['closeToTray'];
    final rawShowServerQueryClients = ui['showServerQueryClients'];
    return SessionPreferences(
      nickname: nickname.isEmpty || nickname == _legacyFallbackNickname
          ? fallbackNickname
          : nickname,
      lastConnected: lastConnected,
      locale: rawLocale is String && rawLocale.isNotEmpty ? rawLocale : null,
      theme: AppThemePreference.fromId(ui['theme']),
      pureBlack: ui['pureBlack'] is bool ? ui['pureBlack'] as bool : false,
      primaryColor:
          _parseOpaqueColor(ui['primaryColor']) ?? defaultPrimaryColor,
      primaryColors: _parsePrimaryColors(ui['primaryColors']),
      colorStyle: AppColorStyle.fromId(ui['colorStyle']),
      floatingNavigationBar: ui['floatingNavigationBar'] is bool
          ? ui['floatingNavigationBar'] as bool
          : true,
      liquidGlass: LiquidGlassMode.fromId(ui['liquidGlass']),
      fontFamily: trimmedFontFamily.isNotEmpty ? trimmedFontFamily : null,
      textScaleEnabled: ui['textScaleEnabled'] is bool
          ? ui['textScaleEnabled'] as bool
          : false,
      textScale: rawTextScale is num && rawTextScale.isFinite
          ? rawTextScale.toDouble().clamp(minTextScale, maxTextScale).toDouble()
          : 1.0,
      hotkeys: Map<HotkeyAction, HotkeyBinding>.unmodifiable(parsedHotkeys),
      pttHotkey: pttBinding != null && !pttBinding.hasModifiers
          ? pttBinding.keyId
          : null,
      // 文件可能被手改或跨版本：不是有限数就当未设置，尺寸交给渲染时的夹取。
      channelPanelWidth: rawPanelWidth is num && rawPanelWidth.isFinite
          ? rawPanelWidth.toDouble()
          : null,
      streamViewerHeight:
          rawStreamViewerHeight is num && rawStreamViewerHeight.isFinite
          ? rawStreamViewerHeight.toDouble()
          : null,
      voiceMeterSource: VoiceMeterSource.fromId(ui['voiceMeterSource']),
      serverIcons: Map.unmodifiable(serverIcons),
      collapsedChannels: Map.unmodifiable(collapsedChannels),
      screenShareResolution: ScreenShareResolutionPreset.fromId(
        ui['screenShareResolution'],
      ),
      screenShareFrameRate: ScreenShareFrameRatePreset.fromFps(
        ui['screenShareFrameRate'],
      ),
      screenShareCodec: ScreenShareCodecPreference.fromId(
        ui['screenShareCodec'],
      ),
      screenShareDegradation: ScreenShareDegradationPreference.fromId(
        ui['screenShareDegradation'],
      ),
      noiseSuppression: rawNoiseSuppression is bool
          ? rawNoiseSuppression
          : true,
      autoCheckUpdate: rawAutoCheckUpdate is bool ? rawAutoCheckUpdate : true,
      closeToTray: rawCloseToTray is bool ? rawCloseToTray : true,
      showServerQueryClients: rawShowServerQueryClients is bool
          ? rawShowServerQueryClients
          : false,
      logLevel: AppLogLevel.fromId(ui['logLevel']),
    );
  }
}

const Object _unset = Object();

typedef PreferencesFfiSaver = Future<String> Function({
  required String uiJson,
  bool? noiseSuppression,
});

/// 读写 `<store>/preferences.json`。文件缺失或损坏时退回默认值，绝不阻塞启动。
class PreferencesStore {
  PreferencesStore._(
    this.path,
    this._preferences, {
    PreferencesFfiSaver? ffiSaver,
  }) : _saveOverFfi = ffiSaver,
       _persistedNoiseSuppression = _preferences.noiseSuppression;

  PreferencesStore.inMemory({
    SessionPreferences? preferences,
    PreferencesFfiSaver? ffiSaver,
  }) : path = null,
       _saveOverFfi = ffiSaver,
       _preferences =
           preferences ??
           const SessionPreferences(
             nickname: SessionPreferences.fallbackNickname,
           ),
       _persistedNoiseSuppression =
           (preferences ??
                   const SessionPreferences(
                     nickname: SessionPreferences.fallbackNickname,
                   ))
               .noiseSuppression;

  /// 和 `identity.json` 等状态文件放在同一目录。若传入的本身就是 `preferences.json` 则直接使用。
  static String pathFor(String storePath) {
    if (p.basename(storePath) == 'preferences.json') {
      return storePath;
    }
    return p.join(p.dirname(storePath), 'preferences.json');
  }

  final String? path;
  final PreferencesFfiSaver? _saveOverFfi;
  SessionPreferences _preferences;
  bool _persistedNoiseSuppression;
  int _saveSeq = 0;
  Future<void> _writeCompleted = Future.value();

  SessionPreferences get current => _preferences;

  /// 等待已入队的写入落盘。调用前先停掉会触发写入的 UI，之后的新写入不再覆盖这次等待。
  Future<void> flush() => _writeCompleted;

  static Future<PreferencesStore> load(
    String path, {
    String? cacheDir,
    bool initializeSettings = true,
  }) async {
    if (ffi.isRustLibInitialized) {
      try {
        if (initializeSettings) {
          ffi.initSettings(storePath: path, cacheDir: cacheDir);
        }
        final jsonStr = ffi.getSettingsJson();
        final decoded = jsonDecode(jsonStr);
        if (decoded is Map) {
          return PreferencesStore._(
            path,
            SessionPreferences.fromJson(decoded.cast<String, Object?>()),
          );
        }
      } on Object catch (error) {
        logWarn(
          'failed to read settings over FFI; falling back to disk',
          target: 'preferences',
          error: error,
        );
      }
    }
    try {
      final file = File(path);
      if (await file.exists()) {
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is Map) {
          return PreferencesStore._(
            path,
            SessionPreferences.fromJson(decoded.cast<String, Object?>()),
          );
        }
        logWarn(
          'preferences file has an unexpected shape; using defaults',
          target: 'preferences',
          fields: <String, dynamic>{
            'root_type': decoded.runtimeType.toString(),
          },
        );
      }
    } on Object catch (error) {
      // 不记录 error 文本：FormatException 会带出文件内容片段。
      logWarn(
        'preferences file is unreadable or corrupted; using defaults',
        target: 'preferences',
        fields: <String, dynamic>{'error_type': error.runtimeType.toString()},
      );
    }
    return PreferencesStore._(
      path,
      const SessionPreferences(nickname: SessionPreferences.fallbackNickname),
    );
  }

  Future<SessionPreferences> save(SessionPreferences preferences) async {
    final seq = ++_saveSeq;
    _preferences = preferences;
    final target = path;
    final customFfiSaver = _saveOverFfi;
    if (target == null && customFfiSaver == null) {
      // 内存模式（测试）：对齐 Rust 核心行为，由抽象层统一收敛回退与 trim
      final trimmed = preferences.nickname.trim();
      final normalizedNickname = trimmed.isEmpty
          ? SessionPreferences.fallbackNickname
          : trimmed;
      final normalized = preferences.copyWith(nickname: normalizedNickname);
      _persistedNoiseSuppression = normalized.noiseSuppression;
      if (seq == _saveSeq) {
        _preferences = normalized;
      }
      return normalized;
    }

    final previous = _writeCompleted;
    final completed = Completer<void>();
    _writeCompleted = completed.future;
    try {
      await previous;
      final saver =
          customFfiSaver ??
          (ffi.isRustLibInitialized ? ffi.savePreferencesJson : null);
      if (saver != null) {
        try {
          final noiseChanged =
              _persistedNoiseSuppression != preferences.noiseSuppression;
          final jsonStr = await saver(
            uiJson: jsonEncode(preferences.toJson()),
            noiseSuppression: noiseChanged
                ? preferences.noiseSuppression
                : null,
          );
          final decoded = jsonDecode(jsonStr);
          if (decoded is Map) {
            final normalized = SessionPreferences.fromJson(
              decoded.cast<String, Object?>(),
            );
            _persistedNoiseSuppression = normalized.noiseSuppression;
            if (seq == _saveSeq) {
              _preferences = normalized;
            }
            return normalized;
          }
        } on Object catch (e) {
          if (target == null) {
            rethrow;
          }
          logWarn(
            'failed to save settings over FFI; falling back to direct disk write',
            target: 'preferences',
            error: e,
          );
        }
      }

      final file = File(target!);
      await file.parent.create(recursive: true);

      Map<String, Object?> existing = {};
      if (await file.exists()) {
        try {
          final decoded = jsonDecode(await file.readAsString());
          if (decoded is Map) {
            existing = decoded.cast<String, Object?>();
          }
        } on Object catch (error) {
          logWarn(
            'existing preferences file is unreadable; it will be overwritten',
            target: 'preferences',
            fields: <String, dynamic>{
              'error_type': error.runtimeType.toString(),
            },
          );
        }
      }

      final trimmed = preferences.nickname.trim();
      final normalizedNickname = trimmed.isEmpty
          ? SessionPreferences.fallbackNickname
          : trimmed;
      final normalizedPreferences = preferences.copyWith(
        nickname: normalizedNickname,
      );

      final serialized = normalizedPreferences.toJson();
      final payload = Map<String, Object?>.from(existing);
      if (payload['ui'] is Map) {
        final uiFields = Map<String, Object?>.from(serialized)
          ..remove('schemaVersion');
        final uiPayload = Map<String, Object?>.from(
          (payload['ui'] as Map).cast<String, Object?>(),
        )..addAll(uiFields);
        payload['ui'] = uiPayload;
        if (serialized.containsKey('schemaVersion')) {
          payload['schemaVersion'] = serialized['schemaVersion'];
        }
      } else {
        payload.addAll(serialized);
      }
      final audioPayload = payload['audio'] is Map
          ? Map<String, Object?>.from(
              (payload['audio'] as Map).cast<String, Object?>(),
            )
          : <String, Object?>{};
      audioPayload['noiseSuppression'] = normalizedPreferences.noiseSuppression;
      payload['audio'] = audioPayload;

      final temporary = File('$target.tmp');
      await temporary.writeAsString(jsonEncode(payload), flush: true);
      await temporary.rename(target);
      _persistedNoiseSuppression = normalizedPreferences.noiseSuppression;
      if (seq == _saveSeq) {
        _preferences = normalizedPreferences;
      }
      return normalizedPreferences;
    } finally {
      completed.complete();
    }
  }
}

/// 核心偏好与档案文件：`<应用支持目录>/preferences.json`。
///
/// 身份私钥由 Rust 侧写在同一目录的 `identity.json`，不经过 Dart。
Future<String> resolveStorePath() async {
  final directory = await getApplicationSupportDirectory();
  if (!await Directory(directory.path).exists()) {
    await Directory(directory.path).create(recursive: true);
  }
  return p.join(directory.path, 'preferences.json');
}

/// 可重建媒体缓存目录：优先使用系统标准缓存目录，不可用时退回数据目录下的 `cache`。
Future<String> resolveCacheDir(String storePath) async {
  try {
    final directory = await getApplicationCacheDirectory();
    if (!await Directory(directory.path).exists()) {
      await Directory(directory.path).create(recursive: true);
    }
    return directory.path;
  } on MissingPlatformDirectoryException {
    return _ensureFallbackCacheDir(storePath);
  } on UnsupportedError {
    return _ensureFallbackCacheDir(storePath);
  }
}

Future<String> _ensureFallbackCacheDir(String storePath) async {
  final fallback = p.join(p.dirname(storePath), 'cache');
  if (!await Directory(fallback).exists()) {
    await Directory(fallback).create(recursive: true);
  }
  return fallback;
}

/// 读写昵称与最近连接时间。`main()` 里覆盖成文件实现；测试里默认是内存实现。
final preferencesStoreProvider = Provider<PreferencesStore>(
  (ref) => PreferencesStore.inMemory(),
);

final preferencesProvider =
    NotifierProvider<PreferencesController, SessionPreferences>(
      PreferencesController.new,
    );

class PreferencesController extends Notifier<SessionPreferences> {
  int _persistGeneration = 0;

  @override
  SessionPreferences build() {
    _persistGeneration = 0;
    return ref.watch(preferencesStoreProvider).current;
  }

  void setNickname(String value) {
    if (value == state.nickname) {
      return;
    }
    _update(state.copyWith(nickname: value));
  }

  /// 仅在内存中同步 Rust 侧镜像写入的激活身份昵称，不触发二次写盘。
  void syncMirroredNickname(String nickname) {
    final normalized = SessionPreferences.normalizeNickname(nickname);
    // 递增代次使在途异步保存返回旧昵称时不再回滚当前内存中的镜像昵称。
    _persistGeneration++;
    if (normalized == state.nickname) {
      return;
    }
    state = state.copyWith(nickname: normalized);
  }

  /// `null` 表示跟随系统。
  void setLocale(String? code) {
    if (code == state.locale) {
      return;
    }
    _update(state.copyWith(locale: code));
  }

  void setTheme(AppThemePreference theme) {
    if (theme == state.theme) {
      return;
    }
    _update(state.copyWith(theme: theme));
  }

  void setLiquidGlass(LiquidGlassMode mode) {
    if (mode == state.liquidGlass) {
      return;
    }
    _update(state.copyWith(liquidGlass: mode));
  }

  void setPureBlack(bool enabled) {
    if (enabled == state.pureBlack) {
      return;
    }
    _update(state.copyWith(pureBlack: enabled));
  }

  void setPrimaryColor(int color) {
    final normalized = 0xFF000000 | (color & 0x00FFFFFF);
    if (normalized == state.primaryColor) {
      return;
    }
    _update(state.copyWith(primaryColor: normalized));
  }

  void updateThemePalette({
    int? primaryColor,
    List<int>? primaryColors,
    AppColorStyle? colorStyle,
  }) {
    _update(
      state.copyWith(
        primaryColor: primaryColor == null
            ? null
            : (0xFF000000 | (primaryColor & 0x00FFFFFF)),
        primaryColors: primaryColors == null
            ? null
            : List.unmodifiable(primaryColors),
        colorStyle: colorStyle,
      ),
    );
  }

  void setColorStyle(AppColorStyle style) {
    if (style == state.colorStyle) {
      return;
    }
    _update(state.copyWith(colorStyle: style));
  }

  void setFloatingNavigationBar(bool floating) {
    if (floating == state.floatingNavigationBar) {
      return;
    }
    _update(state.copyWith(floatingNavigationBar: floating));
  }

  void setFontFamily(String? family) {
    final trimmed = family?.trim();
    final normalized = (trimmed == null || trimmed.isEmpty) ? null : trimmed;
    if (normalized == state.fontFamily) {
      return;
    }
    _update(state.copyWith(fontFamily: normalized));
  }

  void setTextScale({bool? enabled, double? scale}) {
    final nextEnabled = enabled ?? state.textScaleEnabled;
    final nextScale = (scale ?? state.textScale)
        .clamp(minTextScale, maxTextScale)
        .toDouble();
    if (nextEnabled == state.textScaleEnabled && nextScale == state.textScale) {
      return;
    }
    _update(
      state.copyWith(textScaleEnabled: nextEnabled, textScale: nextScale),
    );
  }

  /// `null` 或非正键码表示清除指定动作快捷键。
  void setHotkey(HotkeyAction action, HotkeyBinding? binding) {
    final normalized = binding != null && binding.keyId > 0
        ? binding.normalized(allowsModifiers: action.allowsModifiers)
        : null;
    if (normalized == state.hotkeyFor(action)) {
      return;
    }
    _update(state.withHotkey(action, normalized));
  }

  /// `null` 或非正键码表示清除按住说话快捷键。
  void setPttHotkey(int? keyId) {
    setHotkey(
      HotkeyAction.pushToTalk,
      keyId == null || keyId <= 0 ? null : HotkeyBinding(keyId: keyId),
    );
  }

  /// `null` 表示回到默认宽度。
  void setChannelPanelWidth(double? width) {
    if (width == state.channelPanelWidth) {
      return;
    }
    _update(state.copyWith(channelPanelWidth: width));
  }

  /// `null` 表示回到默认自适应高度。
  void setStreamViewerHeight(double? height) {
    if (height == state.streamViewerHeight) {
      return;
    }
    _update(state.copyWith(streamViewerHeight: height));
  }

  void setVoiceMeterSource(VoiceMeterSource source) {
    if (source == state.voiceMeterSource) {
      return;
    }
    _update(state.copyWith(voiceMeterSource: source));
  }

  void setScreenShareResolution(ScreenShareResolutionPreset preset) {
    if (preset == state.screenShareResolution) {
      return;
    }
    _update(state.copyWith(screenShareResolution: preset));
  }

  void setScreenShareFrameRate(ScreenShareFrameRatePreset preset) {
    if (preset == state.screenShareFrameRate) {
      return;
    }
    _update(state.copyWith(screenShareFrameRate: preset));
  }

  void setScreenShareCodec(ScreenShareCodecPreference codec) {
    if (codec == state.screenShareCodec) {
      return;
    }
    _update(state.copyWith(screenShareCodec: codec));
  }

  void setScreenShareDegradation(ScreenShareDegradationPreference degradation) {
    if (degradation == state.screenShareDegradation) {
      return;
    }
    _update(state.copyWith(screenShareDegradation: degradation));
  }

  void setAutoCheckUpdate(bool enabled) {
    if (enabled == state.autoCheckUpdate) {
      return;
    }
    _update(state.copyWith(autoCheckUpdate: enabled));
  }

  void setCloseToTray(bool enabled) {
    if (enabled == state.closeToTray) {
      return;
    }
    _update(state.copyWith(closeToTray: enabled));
  }

  void setShowServerQueryClients(bool enabled) {
    if (enabled == state.showServerQueryClients) {
      return;
    }
    _update(state.copyWith(showServerQueryClients: enabled));
  }

  void setNoiseSuppression(bool enabled) {
    if (enabled == state.noiseSuppression) {
      return;
    }
    _update(state.copyWith(noiseSuppression: enabled));
  }

  void setLogLevel(AppLogLevel level) {
    if (level == state.logLevel) {
      return;
    }
    _update(state.copyWith(logLevel: level));
    unawaited(syncLogLevel(level.talkerLevel, rustLevelId: level.id));
  }

  void setServerIcon(String serverId, ServerIconChoice icon) {
    _update(
      state.copyWith(
        serverIcons: Map.unmodifiable({...state.serverIcons, serverId: icon}),
      ),
    );
  }

  void setChannelCollapsed(String serverId, int channelId, bool collapsed) {
    final key = serverId.trim();
    if (key.isEmpty || channelId <= 0) {
      return;
    }
    final currentMap = state.collapsedChannels;
    final currentSet = currentMap[key] ?? const <int>{};
    if (collapsed == currentSet.contains(channelId)) {
      return;
    }
    final nextSet = Set<int>.of(currentSet);
    if (collapsed) {
      nextSet.add(channelId);
    } else {
      nextSet.remove(channelId);
    }
    final nextMap = Map<String, Set<int>>.of(currentMap);
    if (nextSet.isEmpty) {
      nextMap.remove(key);
    } else {
      nextMap[key] = Set<int>.unmodifiable(nextSet);
    }
    _update(state.copyWith(collapsedChannels: Map.unmodifiable(nextMap)));
  }

  void toggleCollapsedChannel(String serverId, int channelId) {
    final collapsed = state.collapsedChannelsFor(serverId).contains(channelId);
    setChannelCollapsed(serverId, channelId, !collapsed);
  }

  void moveServerPreferences(String oldId, String newId) {
    final icons = {...state.serverIcons};
    final icon = icons.remove(oldId);
    if (icon != null) icons[newId] = icon;
    final connected = {...state.lastConnected};
    final at = connected.remove(oldId);
    if (at != null) connected[newId] = at;
    final collapsed = {...state.collapsedChannels};
    final collapsedSet = collapsed.remove(oldId);
    if (collapsedSet != null && collapsedSet.isNotEmpty) {
      collapsed[newId] = collapsedSet;
    }
    _update(
      state.copyWith(
        serverIcons: icons,
        lastConnected: connected,
        collapsedChannels: Map.unmodifiable(collapsed),
      ),
    );
  }

  void markConnected(String serverId, DateTime at) {
    _update(
      state.copyWith(lastConnected: {...state.lastConnected, serverId: at}),
    );
  }

  void _update(SessionPreferences next) {
    state = next;
    final generation = ++_persistGeneration;
    unawaited(_persist(next, generation));
  }

  Future<void> _persist(SessionPreferences next, int generation) async {
    try {
      final normalized = await ref.read(preferencesStoreProvider).save(next);
      if (!ref.mounted || generation != _persistGeneration) {
        return;
      }
      if (state.nickname != normalized.nickname) {
        state = state.copyWith(nickname: normalized.nickname);
      }
    } on Object catch (error) {
      logError(
        'failed to save preferences',
        target: 'preferences',
        error: error,
      );
    }
  }
}
