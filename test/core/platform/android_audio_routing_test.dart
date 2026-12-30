import 'package:flspeak/core/platform/android_audio_routing.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeAndroidAudioRoutingPlatform implements AndroidAudioRoutingPlatform {
  final syncedStates = <AndroidAudioRoutingState>[];
  int resetCalls = 0;

  @override
  Future<void> syncAudioRoute(AndroidAudioRoutingState state) async {
    syncedStates.add(state);
  }

  @override
  Future<void> resetAudioRoute() async {
    resetCalls++;
  }

  @override
  Stream<void> get devicesChanged => const Stream<void>.empty();

  @override
  void dispose() {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('flspeak/audio_routing');

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('is a complete no-op outside Android', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          return true;
        });

    final defaultController = AndroidAudioRoutingController();
    expect(defaultController.isSupported, isFalse);
    await defaultController.syncRoute(
      sessionActive: true,
      outputDeviceId: 'aaudio:1',
      inputDeviceId: 'aaudio:7',
      micActive: true,
    );
    await defaultController.resetRoute();
    expect(calls, isEmpty);

    final fakePlatform = _FakeAndroidAudioRoutingPlatform();
    final overrideController = AndroidAudioRoutingController(
      platform: fakePlatform,
      isAndroidOverride: false,
    );
    expect(overrideController.isSupported, isFalse);
    await overrideController.syncRoute(
      sessionActive: true,
      outputDeviceId: 'aaudio:1',
      inputDeviceId: 'aaudio:7',
      micActive: true,
    );
    await overrideController.resetRoute();
    expect(fakePlatform.syncedStates, isEmpty);
    expect(fakePlatform.resetCalls, 0);
  });

  test('syncs Android payloads over MethodChannel, deduplicates consecutive states, propagates changes, and resets cleanly', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          return true;
        });

    final controller = AndroidAudioRoutingController();
    expect(controller.isSupported, isTrue);

    // Speakerphone default active -> synced once, duplicate skipped.
    await controller.syncRoute(
      sessionActive: true,
      outputDeviceId: 'aaudio:2',
      inputDeviceId: null,
      micActive: true,
    );
    await controller.syncRoute(
      sessionActive: true,
      outputDeviceId: 'aaudio:2',
      inputDeviceId: null,
      micActive: true,
    );
    expect(calls, hasLength(1));
    expect(calls.last.method, 'syncAudioRoute');
    expect(calls.last.arguments, <String, Object?>{
      'sessionActive': true,
      'outputDeviceId': 'aaudio:2',
      'inputDeviceId': null,
      'micActive': true,
    });

    // Switch Speakerphone -> Earpiece -> Speakerphone.
    await controller.syncRoute(
      sessionActive: true,
      outputDeviceId: 'aaudio:1',
      inputDeviceId: null,
      micActive: true,
    );
    expect(calls, hasLength(2));
    expect(calls.last.arguments, <String, Object?>{
      'sessionActive': true,
      'outputDeviceId': 'aaudio:1',
      'inputDeviceId': null,
      'micActive': true,
    });

    await controller.syncRoute(
      sessionActive: true,
      outputDeviceId: 'aaudio:2',
      inputDeviceId: null,
      micActive: true,
    );
    expect(calls, hasLength(3));
    expect(calls.last.arguments, <String, Object?>{
      'sessionActive': true,
      'outputDeviceId': 'aaudio:2',
      'inputDeviceId': null,
      'micActive': true,
    });

    // Switch to Bluetooth SCO mic unmuted -> muted -> unmuted.
    await controller.syncRoute(
      sessionActive: true,
      outputDeviceId: 'aaudio:8',
      inputDeviceId: 'aaudio:9',
      micActive: true,
    );
    await controller.syncRoute(
      sessionActive: true,
      outputDeviceId: 'aaudio:8',
      inputDeviceId: 'aaudio:9',
      micActive: false,
    );
    await controller.syncRoute(
      sessionActive: true,
      outputDeviceId: 'aaudio:8',
      inputDeviceId: 'aaudio:9',
      micActive: false,
    );
    expect(calls, hasLength(5));
    expect(calls[3].arguments, <String, Object?>{
      'sessionActive': true,
      'outputDeviceId': 'aaudio:8',
      'inputDeviceId': 'aaudio:9',
      'micActive': true,
    });
    expect(calls[4].arguments, <String, Object?>{
      'sessionActive': true,
      'outputDeviceId': 'aaudio:8',
      'inputDeviceId': 'aaudio:9',
      'micActive': false,
    });

    // Reset clears deduplication cache so a subsequent reconnect with the same state syncs again.
    await controller.resetRoute();
    expect(calls, hasLength(6));
    expect(calls.last.method, 'resetAudioRoute');

    await controller.syncRoute(
      sessionActive: true,
      outputDeviceId: 'aaudio:8',
      inputDeviceId: 'aaudio:9',
      micActive: false,
    );
    expect(calls, hasLength(7));
    expect(calls.last.method, 'syncAudioRoute');
  });

  test(
    'handles MissingPluginException and PlatformException gracefully',
    () async {
      final controller = AndroidAudioRoutingController(isAndroidOverride: true);

      // No mock handler registered -> MissingPluginException must not throw.
      await expectLater(
        controller.syncRoute(
          sessionActive: true,
          outputDeviceId: 'aaudio:1',
          inputDeviceId: null,
          micActive: true,
        ),
        completes,
      );
      await expectLater(controller.resetRoute(), completes);

      // PlatformException from native side must also complete gracefully.
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            throw PlatformException(
              code: 'audio_route_error',
              message: 'routing failed',
            );
          });

      await expectLater(
        controller.syncRoute(
          sessionActive: true,
          outputDeviceId: 'aaudio:2',
          inputDeviceId: 'aaudio:5',
          micActive: false,
        ),
        completes,
      );
      await expectLater(controller.resetRoute(), completes);
    },
  );

  test('AndroidAudioRoutingState compares fields by value', () {
    const a = AndroidAudioRoutingState(
      sessionActive: true,
      outputDeviceId: 'aaudio:1',
      inputDeviceId: 'aaudio:7',
      micActive: true,
    );
    const b = AndroidAudioRoutingState(
      sessionActive: true,
      outputDeviceId: 'aaudio:1',
      inputDeviceId: 'aaudio:7',
      micActive: true,
    );
    const c = AndroidAudioRoutingState(
      sessionActive: true,
      outputDeviceId: 'aaudio:1',
      inputDeviceId: 'aaudio:7',
      micActive: false,
    );

    expect(a, b);
    expect(a.hashCode, b.hashCode);
    expect(a, isNot(c));
    expect(a.toArguments(), <String, Object?>{
      'sessionActive': true,
      'outputDeviceId': 'aaudio:1',
      'inputDeviceId': 'aaudio:7',
      'micActive': true,
    });
  });

  test(
    'forwards onAudioDevicesChanged MethodChannel callbacks only on Android',
    () async {
      final iosController = AndroidAudioRoutingController(
        isAndroidOverride: false,
      );
      var nonAndroidEvents = 0;
      final nonAndroidSub = iosController.devicesChanged.listen(
        (_) => nonAndroidEvents++,
      );

      final controller = AndroidAudioRoutingController(isAndroidOverride: true);
      var androidEvents = 0;
      final androidSub = controller.devicesChanged.listen(
        (_) => androidEvents++,
      );

      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      await messenger.handlePlatformMessage(
        channel.name,
        channel.codec.encodeMethodCall(
          const MethodCall('onAudioDevicesChanged'),
        ),
        (_) {},
      );
      await pumpEventQueue();

      expect(androidEvents, 1);
      expect(nonAndroidEvents, 0);

      await androidSub.cancel();
      await nonAndroidSub.cancel();
      controller.dispose();
      iosController.dispose();
    },
  );
}
