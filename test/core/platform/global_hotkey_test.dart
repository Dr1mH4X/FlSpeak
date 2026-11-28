import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flspeak/core/hotkeys.dart';
import 'package:flspeak/core/platform/global_hotkey.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('flspeak/global_hotkey');
  const hotkey = GlobalHotkey();

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  group('GlobalHotkeyResult.fromChannel', () {
    test('parses every GlobalHotkeyReason and native code', () {
      final cases = <(GlobalHotkeyReason, bool, int?)>[
        (GlobalHotkeyReason.registered, true, null),
        (GlobalHotkeyReason.unsupportedPlatform, false, null),
        (GlobalHotkeyReason.unsupportedKey, false, null),
        (GlobalHotkeyReason.conflict, false, -9878),
        (GlobalHotkeyReason.permissionDenied, false, 5),
        (GlobalHotkeyReason.failed, false, 10),
      ];

      for (final (reason, ok, code) in cases) {
        final result = GlobalHotkeyResult.fromChannel(<String, Object?>{
          'ok': ok,
          'reason': reason.name,
          'code': code,
        });
        expect(result, GlobalHotkeyResult(ok: ok, reason: reason, code: code));
      }
    });

    test('supports bool responses and malformed fallbacks', () {
      expect(
        GlobalHotkeyResult.fromChannel(true),
        const GlobalHotkeyResult(
          ok: true,
          reason: GlobalHotkeyReason.registered,
        ),
      );
      expect(
        GlobalHotkeyResult.fromChannel(false),
        const GlobalHotkeyResult(ok: false, reason: GlobalHotkeyReason.failed),
      );
      expect(
        GlobalHotkeyResult.fromChannel(<String, Object?>{
          'ok': false,
          'reason': 'unexpected',
          'code': 42,
        }),
        const GlobalHotkeyResult(
          ok: false,
          reason: GlobalHotkeyReason.failed,
          code: 42,
        ),
      );
      expect(
        GlobalHotkeyResult.fromChannel('bad'),
        const GlobalHotkeyResult(ok: false, reason: GlobalHotkeyReason.failed),
      );
    });
  });

  group('hotkeyRecordingProvider', () {
    test('defaults to false and toggles recording state', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      expect(container.read(hotkeyRecordingProvider), isFalse);
      container.read(hotkeyRecordingProvider.notifier).setRecording(true);
      expect(container.read(hotkeyRecordingProvider), isTrue);
      container.read(hotkeyRecordingProvider.notifier).setRecording(false);
      expect(container.read(hotkeyRecordingProvider), isFalse);
    });
  });

  group('GlobalHotkey multi-action channel', () {
    const bindings = <HotkeySyncBinding>[
      HotkeySyncBinding(
        action: HotkeyAction.toggleMic,
        code: 0x2E,
        modifiers: HotkeyModifiers.ctrl,
      ),
      HotkeySyncBinding(
        action: HotkeyAction.pushToTalk,
        code: 0x31,
        modifiers: HotkeyModifiers.none,
      ),
    ];

    test(
      'syncBindings sends id, code, and mask then parses per-action status',
      () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        Object? captured;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              if (call.method != 'syncBindings') {
                return null;
              }
              captured = call.arguments;
              return <String, Object?>{
                'toggleMic': <String, Object?>{
                  'ok': true,
                  'reason': 'registered',
                  'code': null,
                },
                'pushToTalk': <String, Object?>{
                  'ok': false,
                  'reason': 'conflict',
                  'code': 1409,
                },
              };
            });

        final results = await hotkey.syncBindings(bindings);
        expect(captured, <Map<String, Object?>>[
          <String, Object?>{
            'id': 'toggleMic',
            'code': 0x2E,
            'modifiers': HotkeyModifiers.ctrl,
          },
          <String, Object?>{'id': 'pushToTalk', 'code': 0x31, 'modifiers': 0},
        ]);
        expect(
          results[HotkeyAction.toggleMic],
          const GlobalHotkeyResult(
            ok: true,
            reason: GlobalHotkeyReason.registered,
          ),
        );
        expect(
          results[HotkeyAction.pushToTalk],
          const GlobalHotkeyResult(
            ok: false,
            reason: GlobalHotkeyReason.conflict,
            code: 1409,
          ),
        );
      },
    );

    test('omitted or malformed native statuses fall back to in-app', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      var response = <String, Object?>{
        'toggleMic': <String, Object?>{'ok': true, 'reason': 'registered'},
      };
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (_) async => response);

      final omitted = await hotkey.syncBindings(bindings);
      expect(
        omitted[HotkeyAction.pushToTalk]?.reason,
        GlobalHotkeyReason.failed,
      );

      response = <String, Object?>{'toggleMic': true, 'pushToTalk': 'bad'};
      final malformed = await hotkey.syncBindings(bindings);
      expect(malformed[HotkeyAction.toggleMic]?.ok, isTrue);
      expect(malformed[HotkeyAction.pushToTalk]?.ok, isFalse);
    });

    test(
      'empty bindings unregister all and missing plugin reports unsupported',
      () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        final methods = <String>[];
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              methods.add(call.method);
              return null;
            });
        expect(await hotkey.syncBindings(const []), isEmpty);
        expect(methods, <String>['unregisterAll']);

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
        final unsupported = await hotkey.syncBindings(bindings);
        for (final result in unsupported.values) {
          expect(result.reason, GlobalHotkeyReason.unsupportedPlatform);
        }
      },
    );

    test('unregisterAll invokes the native method and tolerates failure on desktop', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      var calls = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'unregisterAll') {
              calls++;
            }
            return null;
          });
      await hotkey.unregisterAll();
      expect(calls, 1);

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            channel,
            (_) async => throw PlatformException(code: 'ERR'),
          );
      await hotkey.unregisterAll();
    });

    test(
      'Android short-circuits channel calls without invoking native methods',
      () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        final methods = <String>[];
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              methods.add(call.method);
              return null;
            });

        expect(await hotkey.syncBindings(bindings), isEmpty);
        await hotkey.unregisterAll();
        expect(await hotkey.requestPermission(), isFalse);
        expect(await hotkey.openPermissionSettings(), isFalse);
        expect(methods, isEmpty);
      },
    );

    test('requestPermission and openPermissionSettings only call native channel on macOS', () async {
      var requestResult = true;
      var openSettingsResult = true;
      final methods = <String>[];

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            methods.add(call.method);
            return switch (call.method) {
              'requestPermission' => requestResult,
              'openPermissionSettings' => openSettingsResult,
              _ => null,
            };
          });

      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      expect(await hotkey.requestPermission(), isFalse);
      expect(await hotkey.openPermissionSettings(), isFalse);
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      expect(await hotkey.requestPermission(), isFalse);
      expect(await hotkey.openPermissionSettings(), isFalse);
      expect(methods, isEmpty);

      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      expect(await hotkey.requestPermission(), isTrue);
      expect(await hotkey.openPermissionSettings(), isTrue);
      expect(methods, ['requestPermission', 'openPermissionSettings']);

      requestResult = false;
      openSettingsResult = false;
      expect(await hotkey.requestPermission(), isFalse);
      expect(await hotkey.openPermissionSettings(), isFalse);

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
      expect(await hotkey.requestPermission(), isFalse);
      expect(await hotkey.openPermissionSettings(), isFalse);

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            channel,
            (_) async => throw PlatformException(code: 'ERR'),
          );
      expect(await hotkey.requestPermission(), isFalse);
      expect(await hotkey.openPermissionSettings(), isFalse);
    });

    testWidgets(
      'setHandler dispatches known action ids and ignores unknown ones',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        final events = <String>[];
        hotkey.setHandler(
          onKeyDown: (action) => events.add('down:${action.wireId}'),
          onKeyUp: (action) => events.add('up:${action.wireId}'),
        );
        addTearDown(hotkey.setHandler);

        Future<void> send(String method, Object? arguments) =>
            tester.binding.defaultBinaryMessenger.handlePlatformMessage(
              channel.name,
              const StandardMethodCodec().encodeMethodCall(
                MethodCall(method, arguments),
              ),
              (_) {},
            );

        await send('onKeyDown', <String, Object?>{'id': 'toggleAway'});
        await send('onKeyUp', <String, Object?>{'id': 'pushToTalk'});
        await send('onKeyDown', <String, Object?>{'id': 'unknown'});
        await send('onKeyDown', null);
        await tester.pump();

        expect(events, <String>['down:toggleAway', 'up:pushToTalk']);
      },
    );
  });
}
