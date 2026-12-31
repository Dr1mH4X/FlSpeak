import 'package:flspeak/core/platform/android_app_lifecycle.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const lifecycleChannel = MethodChannel('flspeak/app_lifecycle');
  const lifecycle = AndroidAppLifecycle();

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(lifecycleChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });

  test('moves app to background on Android and invokes SystemNavigator.pop on exit', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

    final lifecycleCalls = <String>[];
    final platformCalls = <String>[];
    messenger.setMockMethodCallHandler(lifecycleChannel, (call) async {
      lifecycleCalls.add(call.method);
      return call.method == 'moveToBackground';
    });
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      platformCalls.add(call.method);
      return null;
    });

    expect(await lifecycle.moveToBackground(), isTrue);
    await lifecycle.exitApp();

    expect(lifecycleCalls, ['moveToBackground']);
    expect(platformCalls, ['SystemNavigator.pop']);
  });

  test('skips moveToBackground channel outside Android', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    var called = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(lifecycleChannel, (call) async {
          called = true;
          return true;
        });

    expect(await lifecycle.moveToBackground(), isFalse);
    expect(called, isFalse);
  });

  test('forwards setKeepScreenOn on Android and skips outside Android', () async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(lifecycleChannel, (call) async {
      calls.add(call);
      return null;
    });

    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    await lifecycle.setKeepScreenOn(true);
    await lifecycle.setKeepScreenOn(false);

    expect(calls, hasLength(2));
    expect(calls[0].method, 'setKeepScreenOn');
    expect(calls[0].arguments, <String, Object>{'enabled': true});
    expect(calls[1].method, 'setKeepScreenOn');
    expect(calls[1].arguments, <String, Object>{'enabled': false});

    calls.clear();
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    await lifecycle.setKeepScreenOn(true);
    await lifecycle.setKeepScreenOn(false);
    expect(calls, isEmpty);
  });

  test('forwards setImmersiveSystemUi on Android, skips outside Android, and rethrows PlatformException', () async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final modes = <String>[];
    var failNext = false;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'SystemChrome.setEnabledSystemUIMode') {
        if (failNext) {
          failNext = false;
          throw PlatformException(code: 'unavailable', message: 'boom');
        }
        modes.add(call.arguments as String);
      }
      return null;
    });

    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    await lifecycle.setImmersiveSystemUi(true);
    await lifecycle.setImmersiveSystemUi(false);
    expect(modes, ['SystemUiMode.immersiveSticky', 'SystemUiMode.edgeToEdge']);

    failNext = true;
    await expectLater(
      lifecycle.setImmersiveSystemUi(true),
      throwsA(isA<PlatformException>()),
    );

    modes.clear();
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    await lifecycle.setImmersiveSystemUi(true);
    await lifecycle.setImmersiveSystemUi(false);
    expect(modes, isEmpty);
  });
}
