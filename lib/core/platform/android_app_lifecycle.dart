import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../logging/logger.dart';

/// Returns whether the app is currently running on Android (respecting test
/// platform overrides and excluding web).
bool isAndroidPlatform() =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

abstract interface class AndroidAppLifecycleGateway {
  ValueListenable<bool> get pictureInPictureMode;

  void attachPictureInPictureHandler();

  Future<void> setPictureInPictureConfig({
    required bool enabled,
    int? width,
    int? height,
  });

  Future<bool> moveToBackground();

  Future<void> exitApp();

  Future<void> setKeepScreenOn(bool enabled);

  Future<void> setImmersiveSystemUi(bool enabled);
}

/// 通过原生 `MainActivity` MethodChannel 与 Flutter 系统通道处理 Android 退后台、退出、防熄屏、画中画与沉浸式系统栏。
class AndroidAppLifecycle implements AndroidAppLifecycleGateway {
  const AndroidAppLifecycle({MethodChannel? channel})
    : _channel = channel ?? _defaultChannel;

  static const MethodChannel _defaultChannel = MethodChannel(
    'flspeak/app_lifecycle',
  );

  static final ValueNotifier<bool> _pictureInPictureMode = ValueNotifier<bool>(
    false,
  );
  static final Map<String, MethodChannel> _attachedPipChannels =
      <String, MethodChannel>{};
  static int _pipStateSeq = 0;

  @visibleForTesting
  static void resetForTest() {
    for (final channel in _attachedPipChannels.values) {
      channel.setMethodCallHandler(null);
    }
    _attachedPipChannels.clear();
    _pipStateSeq = 0;
    _pictureInPictureMode.value = false;
  }

  final MethodChannel _channel;

  @override
  ValueListenable<bool> get pictureInPictureMode => _pictureInPictureMode;

  @override
  void attachPictureInPictureHandler() {
    if (!isAndroidPlatform()) {
      return;
    }
    if (_attachedPipChannels.containsKey(_channel.name)) {
      return;
    }
    _attachedPipChannels[_channel.name] = _channel;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onPictureInPictureModeChanged') {
        _pipStateSeq++;
        _pictureInPictureMode.value = call.arguments == true;
      }
    });
    unawaited(_syncPictureInPictureMode());
  }

  Future<void> _syncPictureInPictureMode() async {
    final seq = _pipStateSeq;
    try {
      final active = await _channel.invokeMethod<bool>(
        'isInPictureInPictureMode',
      );
      if (active != null && _pipStateSeq == seq) {
        _pictureInPictureMode.value = active;
      }
    } on MissingPluginException {
      return;
    } on PlatformException catch (error) {
      logWarn(
        'failed to query Android picture-in-picture mode',
        target: 'app',
        error: error,
      );
    }
  }

  @override
  Future<void> setPictureInPictureConfig({
    required bool enabled,
    int? width,
    int? height,
  }) async {
    if (!isAndroidPlatform()) {
      return;
    }
    final hasDimensions =
        width != null && height != null && width > 0 && height > 0;
    try {
      await _channel.invokeMethod<void>(
        'setPictureInPictureConfig',
        <String, Object?>{
          'enabled': enabled,
          if (hasDimensions) 'width': width,
          if (hasDimensions) 'height': height,
        },
      );
    } on MissingPluginException {
      return;
    } on PlatformException catch (error) {
      logWarn(
        'failed to update Android picture-in-picture config',
        target: 'app',
        error: error,
      );
    }
  }

  @override
  Future<bool> moveToBackground() async {
    if (!isAndroidPlatform()) {
      return false;
    }
    try {
      return await _channel.invokeMethod<bool>('moveToBackground') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException catch (error) {
      logWarn(
        'failed to move Android app to background',
        target: 'app',
        error: error,
      );
      return false;
    }
  }

  @override
  Future<void> exitApp() => SystemNavigator.pop();

  @override
  Future<void> setKeepScreenOn(bool enabled) async {
    if (!isAndroidPlatform()) {
      return;
    }
    try {
      await _channel.invokeMethod<void>('setKeepScreenOn', <String, Object>{
        'enabled': enabled,
      });
    } on MissingPluginException {
      return;
    } on PlatformException catch (error) {
      logWarn(
        'failed to update Android keep-screen-on flag',
        target: 'app',
        error: error,
      );
    }
  }

  @override
  Future<void> setImmersiveSystemUi(bool enabled) async {
    if (!isAndroidPlatform()) {
      return;
    }
    final mode = enabled
        ? SystemUiMode.immersiveSticky
        : SystemUiMode.edgeToEdge;
    try {
      await SystemChrome.setEnabledSystemUIMode(mode);
    } on MissingPluginException {
      return;
    } on PlatformException catch (error) {
      logWarn(
        'failed to update Android system UI mode',
        target: 'app',
        fields: <String, dynamic>{'mode': mode.name},
        error: error,
      );
      rethrow;
    }
  }
}
