import 'package:flutter/foundation.dart';
import 'package:flspeak/core/platform/android_app_lifecycle.dart';

/// Shared test double for [AndroidAppLifecycleGateway].
class FakeAndroidAppLifecycle implements AndroidAppLifecycleGateway {
  FakeAndroidAppLifecycle({this.onSetImmersiveSystemUi});

  final ValueNotifier<bool> _pictureInPictureMode = ValueNotifier<bool>(false);
  int moveToBackgroundCalls = 0;
  int exitAppCalls = 0;
  int attachPictureInPictureHandlerCalls = 0;
  final List<bool> keepScreenOnCalls = <bool>[];
  final List<bool> immersiveSystemUiCalls = <bool>[];
  final List<({bool enabled, int? width, int? height})> pipConfigCalls =
      <({bool enabled, int? width, int? height})>[];
  final Future<void> Function(bool enabled)? onSetImmersiveSystemUi;

  @override
  ValueListenable<bool> get pictureInPictureMode => _pictureInPictureMode;

  void setPictureInPictureModeForTest(bool active) {
    _pictureInPictureMode.value = active;
  }

  @override
  void attachPictureInPictureHandler() {
    attachPictureInPictureHandlerCalls++;
  }

  @override
  Future<void> setPictureInPictureConfig({
    required bool enabled,
    int? width,
    int? height,
  }) async {
    pipConfigCalls.add((enabled: enabled, width: width, height: height));
  }

  @override
  Future<bool> moveToBackground() async {
    moveToBackgroundCalls++;
    return true;
  }

  @override
  Future<void> exitApp() async {
    exitAppCalls++;
  }

  @override
  Future<void> setKeepScreenOn(bool enabled) async {
    keepScreenOnCalls.add(enabled);
  }

  @override
  Future<void> setImmersiveSystemUi(bool enabled) async {
    immersiveSystemUiCalls.add(enabled);
    final handler = onSetImmersiveSystemUi;
    if (handler != null) {
      await handler(enabled);
    }
  }
}
