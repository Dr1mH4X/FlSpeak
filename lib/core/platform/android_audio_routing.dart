import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../logging/logger.dart';

/// 传给 Android 原生音频路由控制器的会话与设备选择快照。
@immutable
class AndroidAudioRoutingState {
  const AndroidAudioRoutingState({
    required this.sessionActive,
    this.outputDeviceId,
    this.inputDeviceId,
    required this.micActive,
  });

  final bool sessionActive;
  final String? outputDeviceId;
  final String? inputDeviceId;
  final bool micActive;

  Map<String, Object?> toArguments() => <String, Object?>{
    'sessionActive': sessionActive,
    'outputDeviceId': outputDeviceId,
    'inputDeviceId': inputDeviceId,
    'micActive': micActive,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AndroidAudioRoutingState &&
          other.sessionActive == sessionActive &&
          other.outputDeviceId == outputDeviceId &&
          other.inputDeviceId == inputDeviceId &&
          other.micActive == micActive;

  @override
  int get hashCode =>
      Object.hash(sessionActive, outputDeviceId, inputDeviceId, micActive);

  @override
  String toString() =>
      'AndroidAudioRoutingState('
      'sessionActive: $sessionActive, '
      'outputDeviceId: $outputDeviceId, '
      'inputDeviceId: $inputDeviceId, '
      'micActive: $micActive)';
}

abstract interface class AndroidAudioRoutingPlatform {
  Future<void> syncAudioRoute(AndroidAudioRoutingState state);

  Future<void> resetAudioRoute();
}

/// 通过原生 `MainActivity` 通道同步 Android `AudioManager.mode`、通信设备与音量流绑定。
class MethodChannelAndroidAudioRoutingPlatform
    implements AndroidAudioRoutingPlatform {
  const MethodChannelAndroidAudioRoutingPlatform({MethodChannel? channel})
    : _channel = channel ?? defaultChannel;

  static const MethodChannel defaultChannel = MethodChannel(
    'flspeak/audio_routing',
  );

  final MethodChannel _channel;

  @override
  Future<void> syncAudioRoute(AndroidAudioRoutingState state) async {
    try {
      await _channel.invokeMethod<void>('syncAudioRoute', state.toArguments());
    } on MissingPluginException {
      return;
    } on PlatformException catch (error) {
      logWarn(
        'failed to sync Android audio route',
        target: 'app',
        error: error,
      );
    }
  }

  @override
  Future<void> resetAudioRoute() async {
    try {
      await _channel.invokeMethod<void>('resetAudioRoute');
    } on MissingPluginException {
      return;
    } on PlatformException catch (error) {
      logWarn(
        'failed to reset Android audio route',
        target: 'app',
        error: error,
      );
    }
  }
}

/// 负责在 Android 语音会话与设备切换时去重同步系统音频路由；非 Android 平台为空操作。
class AndroidAudioRoutingController {
  AndroidAudioRoutingController({
    AndroidAudioRoutingPlatform? platform,
    this.isAndroidOverride,
  }) : _platform = platform ?? const MethodChannelAndroidAudioRoutingPlatform();

  final AndroidAudioRoutingPlatform _platform;
  final bool? isAndroidOverride;
  AndroidAudioRoutingState? _lastSyncedState;

  bool get isSupported =>
      isAndroidOverride ??
      (!kIsWeb &&
          (Platform.isAndroid ||
              debugDefaultTargetPlatformOverride == TargetPlatform.android));

  Future<void> syncRoute({
    required bool sessionActive,
    String? outputDeviceId,
    String? inputDeviceId,
    required bool micActive,
  }) async {
    if (!isSupported) {
      return;
    }
    final next = AndroidAudioRoutingState(
      sessionActive: sessionActive,
      outputDeviceId: outputDeviceId,
      inputDeviceId: inputDeviceId,
      micActive: micActive,
    );
    if (next == _lastSyncedState) {
      return;
    }
    _lastSyncedState = next;
    await _platform.syncAudioRoute(next);
  }

  Future<void> resetRoute() async {
    if (!isSupported) {
      return;
    }
    _lastSyncedState = null;
    await _platform.resetAudioRoute();
  }
}

final androidAudioRoutingProvider = Provider<AndroidAudioRoutingController>(
  (ref) => AndroidAudioRoutingController(),
);
