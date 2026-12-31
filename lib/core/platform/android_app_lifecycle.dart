import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../logging/logger.dart';

/// Returns whether the app is currently running on Android (respecting test
/// platform overrides and excluding web).
bool isAndroidPlatform() =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

abstract interface class AndroidAppLifecycleGateway {
  Future<bool> moveToBackground();

  Future<void> exitApp();

  Future<void> setKeepScreenOn(bool enabled);

  Future<void> setImmersiveSystemUi(bool enabled);
}

/// 通过原生 `MainActivity` MethodChannel 与 Flutter 系统通道处理 Android 退后台、退出、防熄屏与沉浸式系统栏。
class AndroidAppLifecycle implements AndroidAppLifecycleGateway {
  const AndroidAppLifecycle({MethodChannel? channel})
    : _channel = channel ?? _defaultChannel;

  static const MethodChannel _defaultChannel = MethodChannel(
    'flspeak/app_lifecycle',
  );

  final MethodChannel _channel;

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
