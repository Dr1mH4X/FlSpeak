import 'package:flspeak/core/platform/android_app_lifecycle.dart';

/// Shared test double for [AndroidAppLifecycleGateway].
class FakeAndroidAppLifecycle implements AndroidAppLifecycleGateway {
  FakeAndroidAppLifecycle({this.onSetImmersiveSystemUi});

  int moveToBackgroundCalls = 0;
  int exitAppCalls = 0;
  final List<bool> keepScreenOnCalls = <bool>[];
  final List<bool> immersiveSystemUiCalls = <bool>[];
  final Future<void> Function(bool enabled)? onSetImmersiveSystemUi;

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
