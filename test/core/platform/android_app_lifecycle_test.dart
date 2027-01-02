import 'dart:async';

import 'package:flspeak/core/logging/json_lines_file_observer.dart';
import 'package:flspeak/core/logging/logger.dart';
import 'package:flspeak/core/platform/android_app_lifecycle.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const lifecycleChannel = MethodChannel('flspeak/app_lifecycle');
  const lifecycle = AndroidAppLifecycle();

  tearDown(() {
    AndroidAppLifecycle.resetForTest();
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

  test(
    'forwards setKeepScreenOn on Android and skips outside Android',
    () async {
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
    },
  );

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

  test('forwards setPictureInPictureConfig on Android, omits invalid sizes, skips outside Android, and logs warnings', () async {
    talker.cleanHistory();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    var failNext = false;
    messenger.setMockMethodCallHandler(lifecycleChannel, (call) async {
      if (failNext) {
        failNext = false;
        throw PlatformException(code: 'pip_denied', message: 'denied');
      }
      calls.add(call);
      return null;
    });

    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    await lifecycle.setPictureInPictureConfig(
      enabled: true,
      width: 1920,
      height: 1080,
    );
    await lifecycle.setPictureInPictureConfig(
      enabled: true,
      width: 1920,
      height: 0,
    );
    await lifecycle.setPictureInPictureConfig(enabled: false);

    expect(calls, hasLength(3));
    expect(calls[0].method, 'setPictureInPictureConfig');
    expect(calls[0].arguments, <String, Object?>{
      'enabled': true,
      'width': 1920,
      'height': 1080,
    });
    expect(calls[1].arguments, <String, Object?>{'enabled': true});
    expect(calls[2].arguments, <String, Object?>{'enabled': false});

    failNext = true;
    await lifecycle.setPictureInPictureConfig(enabled: true);
    final warnLogs = talker.history
        .whereType<StructuredTalkerLog>()
        .where((entry) => entry.title == 'app')
        .toList();
    expect(warnLogs, isNotEmpty);
    expect(
      warnLogs.last.message,
      contains('failed to update Android picture-in-picture config'),
    );

    calls.clear();
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    await lifecycle.setPictureInPictureConfig(
      enabled: true,
      width: 1280,
      height: 720,
    );
    expect(calls, isEmpty);
  });

  test('attachPictureInPictureHandler syncs mode changes on Android without overwriting newer events and skips outside Android', () async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final queryCompleter = Completer<bool?>();
    var queryCalls = 0;
    messenger.setMockMethodCallHandler(lifecycleChannel, (call) async {
      if (call.method == 'isInPictureInPictureMode') {
        queryCalls++;
        return queryCompleter.future;
      }
      return null;
    });

    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    lifecycle.attachPictureInPictureHandler();
    expect(queryCalls, 0);

    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    lifecycle.attachPictureInPictureHandler();
    lifecycle.attachPictureInPictureHandler();
    expect(queryCalls, 1);

    Future<void> emitPipChanged(bool active) async {
      final data = const StandardMethodCodec().encodeMethodCall(
        MethodCall('onPictureInPictureModeChanged', active),
      );
      await messenger.handlePlatformMessage(
        'flspeak/app_lifecycle',
        data,
        (_) {},
      );
    }

    await emitPipChanged(true);
    expect(lifecycle.pictureInPictureMode.value, isTrue);

    // Late initial query response must not overwrite the newer pushed event.
    queryCompleter.complete(false);
    await Future<void>.delayed(Duration.zero);
    expect(lifecycle.pictureInPictureMode.value, isTrue);

    await emitPipChanged(false);
    expect(lifecycle.pictureInPictureMode.value, isFalse);
  });
}
