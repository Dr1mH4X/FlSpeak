import 'dart:async';

import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/gestures.dart'
    show
        PointerDeviceKind,
        kBackMouseButton,
        kForwardMouseButton,
        kPrimaryMouseButton;
import 'package:material_ui/material_ui.dart'
    hide InputDecorationTheme, TextField;
import 'package:flutter_test/flutter_test.dart';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flspeak_ffi/flspeak_ffi.dart';

import 'package:flspeak/app.dart';
import 'package:flspeak/core/logging/json_lines_file_observer.dart';
import 'package:flspeak/core/logging/logger.dart';
import 'package:flspeak/core/hotkey_runtime.dart';
import 'package:flspeak/core/hotkeys.dart';
import 'package:flspeak/features/settings/settings_page.dart';
import 'package:flspeak/features/settings/widgets/settings_section.dart';
import 'package:flspeak/features/settings/widgets/image_host_settings_view.dart';
import 'package:flspeak/theme/app_theme.dart';
import 'package:flspeak/core/models.dart';
import 'package:flspeak/core/notices.dart';
import 'package:flspeak/core/providers.dart';
import 'package:flspeak/core/preferences.dart';
import 'package:flspeak/l10n/app_localizations.dart';
import 'package:flspeak/core/stream_publisher.dart';
import 'package:flspeak/core/update_check.dart';
import 'package:flspeak/router.dart';
import 'package:flspeak/widgets/app_navigation_sidebar.dart';
import 'package:flspeak/widgets/prism.dart'
    show
        BannerHost,
        InputDecorationTheme,
        LiquidGlassQuality,
        LiquidGlassScope,
        ScaffoldBar,
        Surface,
        TextField;
import 'package:flspeak/widgets/update_dot.dart';
import 'package:talker/talker.dart';

class _PttSession extends SessionController {
  _PttSession({this.initialPttMode = true, this.initialConnected = true});

  final bool initialPttMode;
  final bool initialConnected;
  final presses = <bool>[];
  int disconnectCalls = 0;
  int stopScreenShareCalls = 0;

  @override
  SessionView build() => SessionView(
    state: initialConnected
        ? const CoreSessionState.connected(clientId: 1, channelId: 5)
        : const CoreSessionState.disconnected(),
    pttMode: initialPttMode,
  );

  void setSessionState(CoreSessionState next) {
    state = state.copyWith(state: next);
  }

  @override
  Future<bool> disconnect() async {
    disconnectCalls++;
    state = state.copyWith(state: const CoreSessionState.disconnected());
    return true;
  }

  @override
  Future<void> stopScreenShare() async {
    stopScreenShareCalls++;
  }

  @override
  Future<void> setPttMode(bool enabled) async {
    state = state.copyWith(pttMode: enabled);
  }

  void setConnected(bool connected) {
    state = state.copyWith(
      state: connected
          ? const CoreSessionState.connected(clientId: 1, channelId: 5)
          : const CoreSessionState.disconnected(),
    );
  }

  @override
  Future<void> setMuted(bool muted) async {
    state = state.copyWith(muted: muted);
  }

  @override
  Future<void> setPttActive(bool active) async {
    presses.add(active);
  }
}

class _PttCore extends Fake implements CoreSession {
  @override
  Future<AudioDevicesView> listAudioDevices() async =>
      const AudioDevicesView(inputs: [], outputs: []);
}

Future<ProviderContainer> _mountPtt(
  WidgetTester tester,
  _PttSession controller, {
  Map<HotkeyAction, HotkeyBinding> hotkeys =
      const <HotkeyAction, HotkeyBinding>{},
}) async {
  final container = ProviderContainer(
    overrides: [
      coreSessionProvider.overrideWithValue(_PttCore()),
      storePathProvider.overrideWithValue('/tmp/flspeak-test/preferences.json'),
      sessionViewProvider.overrideWith(() => controller),
      preferencesStoreProvider.overrideWithValue(
        PreferencesStore.inMemory(
          preferences: SessionPreferences(
            nickname: 'Test',
            locale: 'zh',
            hotkeys: hotkeys,
          ),
        ),
      ),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(container: container, child: const TsClientApp()),
  );
  await tester.pumpAndSettle();
  return container;
}

void main() {
  const hotkey = MethodChannel('flspeak/global_hotkey');

  Map<String, Object?> syncRegistered(List<dynamic> bindings) =>
      <String, Object?>{
        for (final item in bindings.cast<Map<dynamic, dynamic>>())
          item['id'] as String: <String, Object?>{
            'ok': true,
            'reason': 'registered',
            'code': null,
          },
      };

  Future<void> sendNative(
    WidgetTester tester,
    String method,
    Object? arguments,
  ) => tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    hotkey.name,
    const StandardMethodCodec().encodeMethodCall(MethodCall(method, arguments)),
    (_) {},
  );

  testWidgets(
    'startup syncs bound actions to native and dispatches callbacks by action id',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      final syncCalls = <List<Object?>>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(hotkey, (
        call,
      ) async {
        if (call.method == 'syncBindings') {
          final bindings = call.arguments! as List<Object?>;
          syncCalls.add(bindings);
          return syncRegistered(bindings);
        }
        return true;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          hotkey,
          null,
        ),
      );

      final controller = _PttSession();
      final container = await _mountPtt(
        tester,
        controller,
        hotkeys: <HotkeyAction, HotkeyBinding>{
          HotkeyAction.toggleMic: HotkeyBinding(
            keyId: LogicalKeyboardKey.keyM.keyId,
            modifiers: HotkeyModifiers.ctrl,
          ),
          HotkeyAction.pushToTalk: HotkeyBinding(
            keyId: LogicalKeyboardKey.keyV.keyId,
          ),
        },
      );

      expect(syncCalls, hasLength(1));
      final synced = <String, Map<Object?, Object?>>{
        for (final item in syncCalls.single.cast<Map<Object?, Object?>>())
          item['id']! as String: item,
      };
      expect(synced.keys, containsAll(<String>['toggleMic', 'pushToTalk']));
      expect(synced['toggleMic']!['modifiers'], HotkeyModifiers.ctrl);
      expect(
        synced['toggleMic']!['code'],
        nativeHotkeyCode(LogicalKeyboardKey.keyM),
      );

      await sendNative(tester, 'onKeyDown', <String, Object?>{
        'id': 'toggleMic',
      });
      await tester.pump();
      expect(container.read(sessionViewProvider).muted, isTrue);

      await sendNative(tester, 'onKeyDown', <String, Object?>{
        'id': 'pushToTalk',
      });
      await tester.pump();
      expect(controller.presses, <bool>[true]);
      await sendNative(tester, 'onKeyUp', <String, Object?>{
        'id': 'pushToTalk',
      });
      await tester.pump();
      expect(controller.presses, <bool>[true, false]);

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'in-app fallback releases held push-to-talk when recording opens and suppresses triggers until close',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(hotkey, (
        call,
      ) async {
        if (call.method == 'syncBindings') {
          final bindings = call.arguments! as List<Object?>;
          return <String, Object?>{
            for (final item in bindings.cast<Map<Object?, Object?>>())
              item['id']! as String: <String, Object?>{
                'ok': false,
                'reason': 'unsupportedPlatform',
                'code': null,
              },
          };
        }
        return true;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          hotkey,
          null,
        ),
      );

      final controller = _PttSession();
      final container = await _mountPtt(
        tester,
        controller,
        hotkeys: <HotkeyAction, HotkeyBinding>{
          HotkeyAction.pushToTalk: HotkeyBinding(
            keyId: LogicalKeyboardKey.keyA.keyId,
          ),
        },
      );

      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyA, platform: 'macos');
      await tester.pump();
      expect(controller.presses, <bool>[true]);

      final zh = lookupAppLocalizations(const Locale('zh'));
      container.read(routerProvider).go(AppRoutes.settings);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('settings-general')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('settings-general-voice')));
      await tester.pumpAndSettle();

      final shortcut = find.byKey(const ValueKey('settings-hotkey-pushToTalk'));
      await tester.ensureVisible(shortcut);
      await tester.tap(shortcut);
      await tester.pumpAndSettle();
      expect(controller.presses, <bool>[true, false]);

      // Recording suppresses the old in-app binding and captures B instead.
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyA, platform: 'macos');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyB, platform: 'macos');
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyB, platform: 'macos');
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('hotkey-recorder')), findsNothing);
      expect(find.text(zh.settingsPttHotkeyRecordTitle), findsNothing);
      expect(
        container
            .read(preferencesProvider)
            .hotkeyFor(HotkeyAction.pushToTalk)
            ?.keyId,
        LogicalKeyboardKey.keyB.keyId,
      );

      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyB, platform: 'macos');
      await tester.pump();
      expect(controller.presses, <bool>[true, false, true]);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyB, platform: 'macos');
      await tester.pump();
      expect(controller.presses, <bool>[true, false, true, false]);

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('binding changes re-sync native and clearing all unregisters', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);

    final syncCalls = <List<Object?>>[];
    var unregisterAllCalls = 0;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(hotkey, (
      call,
    ) async {
      switch (call.method) {
        case 'syncBindings':
          final bindings = call.arguments! as List<Object?>;
          syncCalls.add(bindings);
          return syncRegistered(bindings);
        case 'unregisterAll':
          unregisterAllCalls++;
          return true;
        default:
          return true;
      }
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        hotkey,
        null,
      ),
    );

    final controller = _PttSession();
    final container = await _mountPtt(
      tester,
      controller,
      hotkeys: <HotkeyAction, HotkeyBinding>{
        HotkeyAction.toggleMic: HotkeyBinding(
          keyId: LogicalKeyboardKey.keyM.keyId,
        ),
      },
    );
    expect(syncCalls, hasLength(1));

    container
        .read(preferencesProvider.notifier)
        .setHotkey(
          HotkeyAction.toggleAway,
          HotkeyBinding(keyId: LogicalKeyboardKey.keyL.keyId),
        );
    await tester.pump();
    expect(syncCalls.length, 2);
    expect(
      syncCalls.last.cast<Map<Object?, Object?>>().map((item) => item['id']),
      containsAll(<String>['toggleMic', 'toggleAway']),
    );

    container
        .read(preferencesProvider.notifier)
        .setHotkey(HotkeyAction.toggleMic, null);
    await tester.pump();
    container
        .read(preferencesProvider.notifier)
        .setHotkey(HotkeyAction.toggleAway, null);
    await tester.pump();
    final afterClear = unregisterAllCalls;

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(unregisterAllCalls, greaterThan(afterClear));
  });

  testWidgets(
    'Linux permissionDenied waits for manual authorize before retrying registration',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      var syncCalls = 0;
      var response = <String, Object?>{
        'ok': false,
        'reason': 'permissionDenied',
        'code': 1,
      };
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(hotkey, (
        call,
      ) async {
        if (call.method == 'syncBindings') {
          syncCalls++;
          final bindings = call.arguments! as List<Object?>;
          return <String, Object?>{
            for (final item in bindings.cast<Map<Object?, Object?>>())
              item['id']! as String: response,
          };
        }
        return true;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          hotkey,
          null,
        ),
      );

      final controller = _PttSession();
      final container = await _mountPtt(
        tester,
        controller,
        hotkeys: <HotkeyAction, HotkeyBinding>{
          HotkeyAction.pushToTalk: HotkeyBinding(
            keyId: LogicalKeyboardKey.keyA.keyId,
          ),
        },
      );
      expect(syncCalls, 1);
      expect(
        container.read(hotkeyStatusesProvider)[HotkeyAction.pushToTalk]?.state,
        HotkeyRegistrationState.permissionDenied,
      );

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(syncCalls, 1);

      final zh = lookupAppLocalizations(const Locale('zh'));
      container.read(routerProvider).go(AppRoutes.settings);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('settings-general')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('settings-general-voice')));
      await tester.pumpAndSettle();
      expect(syncCalls, 1);
      final shortcutTile = tester.widget<SettingsTile>(
        find.byKey(const ValueKey('settings-hotkey-pushToTalk')),
      );
      expect(shortcutTile.subtitle, contains('A'));
      expect(
        shortcutTile.subtitle,
        contains(zh.settingsPttHotkeyPortalPermissionRequired),
      );

      response = <String, Object?>{
        'ok': true,
        'reason': 'registered',
        'code': null,
      };
      final authorize = find.byKey(
        const ValueKey('settings-hotkey-pushToTalk-authorize'),
      );
      await tester.tap(authorize);
      await tester.pumpAndSettle();
      expect(syncCalls, 2);
      expect(authorize, findsNothing);
      expect(
        container.read(hotkeyStatusesProvider)[HotkeyAction.pushToTalk]?.state,
        HotkeyRegistrationState.registered,
      );

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'logs registration failures once per sync and deduplicates notices',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final previousTalker = talker;
      final testTalker = Talker(
        logger: TalkerLogger(formatter: const PlainLoggerFormatter()),
        settings: TalkerSettings(useConsoleLogs: false),
      );
      talker = testTalker;
      addTearDown(() => talker = previousTalker);

      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(hotkey, (
        call,
      ) async {
        if (call.method == 'syncBindings') {
          final bindings = call.arguments! as List<Object?>;
          return <String, Object?>{
            for (final item in bindings.cast<Map<Object?, Object?>>())
              item['id']! as String: <String, Object?>{
                'ok': false,
                'reason': 'conflict',
                'code': -9878,
              },
          };
        }
        return true;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          hotkey,
          null,
        ),
      );

      final controller = _PttSession();
      final container = await _mountPtt(
        tester,
        controller,
        hotkeys: <HotkeyAction, HotkeyBinding>{
          HotkeyAction.toggleMic: HotkeyBinding(
            keyId: LogicalKeyboardKey.keyM.keyId,
          ),
        },
      );

      final logs = testTalker.history
          .whereType<StructuredTalkerLog>()
          .where((log) => log.title == 'hotkey')
          .toList();
      expect(logs, hasLength(1));
      expect(logs.single.logLevel, LogLevel.warning);
      expect(logs.single.fields?['action'], 'toggleMic');
      expect(
        logs.single.fields?['nativeCode'],
        nativeHotkeyCode(LogicalKeyboardKey.keyM),
      );
      expect(logs.single.fields?['code'], -9878);
      expect(
        find.text(
          lookupAppLocalizations(const Locale('zh')).noticeHotkeyInAppOnly,
        ),
        findsOneWidget,
      );

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(container.read(noticeCenterProvider), hasLength(1));

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'globally registered push-to-talk survives inactive and releases on disconnect and detached',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(hotkey, (
        call,
      ) async {
        if (call.method == 'syncBindings') {
          final bindings = call.arguments! as List<Object?>;
          return syncRegistered(bindings);
        }
        return true;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          hotkey,
          null,
        ),
      );

      final controller = _PttSession();
      await _mountPtt(
        tester,
        controller,
        hotkeys: <HotkeyAction, HotkeyBinding>{
          HotkeyAction.pushToTalk: HotkeyBinding(
            keyId: LogicalKeyboardKey.keyA.keyId,
          ),
        },
      );

      await sendNative(tester, 'onKeyDown', <String, Object?>{
        'id': 'pushToTalk',
      });
      await tester.pump();
      expect(controller.presses, <bool>[true]);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      expect(controller.presses, <bool>[true]);

      controller.setConnected(false);
      await tester.pump();
      expect(controller.presses, <bool>[true, false]);

      controller.setConnected(true);
      await tester.pump();
      await sendNative(tester, 'onKeyDown', <String, Object?>{
        'id': 'pushToTalk',
      });
      await tester.pump();
      expect(controller.presses, <bool>[true, false, true]);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.detached);
      await tester.pump();
      expect(controller.presses, <bool>[true, false, true, false]);

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'Android disables hotkey channel sync, in-app key triggers, and notices',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      final channelMethods = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(hotkey, (
        call,
      ) async {
        channelMethods.add(call.method);
        return null;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          hotkey,
          null,
        ),
      );

      final controller = _PttSession();
      final container = await _mountPtt(
        tester,
        controller,
        hotkeys: <HotkeyAction, HotkeyBinding>{
          HotkeyAction.pushToTalk: HotkeyBinding(
            keyId: LogicalKeyboardKey.keyV.keyId,
          ),
          HotkeyAction.toggleMic: HotkeyBinding(
            keyId: LogicalKeyboardKey.keyM.keyId,
          ),
        },
      );

      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyM);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyM);
      await tester.pump();

      container
          .read(preferencesProvider.notifier)
          .setHotkey(
            HotkeyAction.toggleAway,
            HotkeyBinding(keyId: LogicalKeyboardKey.keyL.keyId),
          );
      await tester.pump();

      expect(channelMethods, isEmpty);
      expect(controller.presses, isEmpty);
      expect(container.read(sessionViewProvider).muted, isFalse);
      expect(container.read(noticeCenterProvider), isEmpty);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(channelMethods, isEmpty);
    },
  );

  testWidgets(
    'Windows permissionDenied shows generic fallback notice without Portal wording',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(hotkey, (
        call,
      ) async {
        if (call.method == 'syncBindings') {
          final bindings = call.arguments! as List<Object?>;
          return <String, Object?>{
            for (final item in bindings.cast<Map<Object?, Object?>>())
              item['id']! as String: <String, Object?>{
                'ok': false,
                'reason': 'permissionDenied',
                'code': 5,
              },
          };
        }
        return true;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          hotkey,
          null,
        ),
      );

      final controller = _PttSession();
      final container = await _mountPtt(
        tester,
        controller,
        hotkeys: <HotkeyAction, HotkeyBinding>{
          HotkeyAction.toggleMic: HotkeyBinding(
            keyId: LogicalKeyboardKey.keyM.keyId,
          ),
        },
      );

      final zh = lookupAppLocalizations(const Locale('zh'));
      expect(find.text(zh.noticeHotkeyInAppOnly), findsOneWidget);
      expect(find.text(zh.noticePttHotkeyPortalPermissionDenied), findsNothing);
      expect(
        container
            .read(hotkeyStatusesProvider)[HotkeyAction.toggleMic]
            ?.needsPermission,
        isFalse,
      );

      await tester.sendKeyDownEvent(
        LogicalKeyboardKey.keyM,
        platform: 'windows',
      );
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyM, platform: 'windows');
      await tester.pump();
      expect(container.read(sessionViewProvider).muted, isTrue);

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'desktop in-app push-to-talk releases while holding a modifier and ignores Ctrl+Key release when push-to-talk is inactive',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(hotkey, (
        call,
      ) async {
        if (call.method == 'syncBindings') {
          final bindings = call.arguments! as List<Object?>;
          return <String, Object?>{
            for (final item in bindings.cast<Map<Object?, Object?>>())
              item['id']! as String: <String, Object?>{
                'ok': false,
                'reason': 'unsupportedPlatform',
                'code': null,
              },
          };
        }
        return true;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          hotkey,
          null,
        ),
      );

      final controller = _PttSession();
      final container = await _mountPtt(
        tester,
        controller,
        hotkeys: <HotkeyAction, HotkeyBinding>{
          HotkeyAction.pushToTalk: HotkeyBinding(
            keyId: LogicalKeyboardKey.keyV.keyId,
          ),
          HotkeyAction.toggleMic: HotkeyBinding(
            keyId: LogicalKeyboardKey.keyV.keyId,
            modifiers: HotkeyModifiers.ctrl,
          ),
        },
      );

      // Hold V to activate in-app push-to-talk, press Shift, then release V while Shift is still down.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyV, platform: 'macos');
      await tester.pump();
      expect(controller.presses, <bool>[true]);

      await tester.sendKeyDownEvent(
        LogicalKeyboardKey.shiftLeft,
        platform: 'macos',
      );
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyV, platform: 'macos');
      await tester.pump();
      expect(controller.presses, <bool>[true, false]);
      await tester.sendKeyUpEvent(
        LogicalKeyboardKey.shiftLeft,
        platform: 'macos',
      );

      // Trigger Ctrl+V while push-to-talk is inactive: must toggle mic without emitting spurious push-to-talk release.
      await tester.sendKeyDownEvent(
        LogicalKeyboardKey.controlLeft,
        platform: 'macos',
      );
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyV, platform: 'macos');
      await tester.sendKeyRepeatEvent(
        LogicalKeyboardKey.keyV,
        platform: 'macos',
      );
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyV, platform: 'macos');
      await tester.sendKeyUpEvent(
        LogicalKeyboardKey.controlLeft,
        platform: 'macos',
      );
      await tester.pump();

      expect(container.read(sessionViewProvider).muted, isTrue);
      expect(controller.presses, <bool>[true, false]);

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'in-app push-to-talk activated during pending syncBindings still releases on key up and focus loss after sync registers',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      final pendingSyncs = <Completer<Map<String, Object?>>>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(hotkey, (
        call,
      ) async {
        if (call.method == 'syncBindings') {
          final completer = Completer<Map<String, Object?>>();
          pendingSyncs.add(completer);
          return completer.future;
        }
        return true;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          hotkey,
          null,
        ),
      );

      final controller = _PttSession();
      final container = await _mountPtt(
        tester,
        controller,
        hotkeys: <HotkeyAction, HotkeyBinding>{
          HotkeyAction.pushToTalk: HotkeyBinding(
            keyId: LogicalKeyboardKey.keyV.keyId,
          ),
        },
      );
      expect(pendingSyncs, hasLength(1));

      // Press V in-app while initial syncBindings is still pending.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyV, platform: 'macos');
      await tester.pump();
      expect(controller.presses, <bool>[true]);

      // Sync finishes as globally registered while V is still held from in-app.
      pendingSyncs.single.complete(<String, Object?>{
        'pushToTalk': <String, Object?>{
          'ok': true,
          'reason': 'registered',
          'code': null,
        },
      });
      await tester.pump();
      expect(
        container
            .read(hotkeyStatusesProvider)[HotkeyAction.pushToTalk]
            ?.isRegistered,
        isTrue,
      );

      // Releasing V must still unconditionally release in-app push-to-talk.
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyV, platform: 'macos');
      await tester.pump();
      expect(controller.presses, <bool>[true, false]);

      // Start a second pending sync by rebinding to keyB, press keyB in-app,
      // finish sync as registered, then lose window focus: must still release.
      container
          .read(preferencesProvider.notifier)
          .setHotkey(
            HotkeyAction.pushToTalk,
            HotkeyBinding(keyId: LogicalKeyboardKey.keyB.keyId),
          );
      await tester.pump();
      expect(pendingSyncs, hasLength(2));

      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyB, platform: 'macos');
      await tester.pump();
      expect(controller.presses, <bool>[true, false, true]);

      pendingSyncs.last.complete(<String, Object?>{
        'pushToTalk': <String, Object?>{
          'ok': true,
          'reason': 'registered',
          'code': null,
        },
      });
      await tester.pump();

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      expect(controller.presses, <bool>[true, false, true, false]);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyB, platform: 'macos');

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'in-app fallback remains active for a rebound hotkey while async syncBindings is in flight',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      Completer<Map<String, Object?>>? pendingRebind;
      var syncCount = 0;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(hotkey, (
        call,
      ) async {
        if (call.method == 'syncBindings') {
          syncCount++;
          final bindings = call.arguments! as List<Object?>;
          if (syncCount == 1) {
            return syncRegistered(bindings);
          }
          pendingRebind = Completer<Map<String, Object?>>();
          return pendingRebind!.future;
        }
        return true;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          hotkey,
          null,
        ),
      );

      final controller = _PttSession();
      final container = await _mountPtt(
        tester,
        controller,
        hotkeys: <HotkeyAction, HotkeyBinding>{
          HotkeyAction.toggleMic: HotkeyBinding(
            keyId: LogicalKeyboardKey.keyM.keyId,
          ),
        },
      );
      expect(
        container
            .read(hotkeyStatusesProvider)[HotkeyAction.toggleMic]
            ?.isRegistered,
        isTrue,
      );

      // Rebind toggleMic to keyK while Portal sync stays pending.
      container
          .read(preferencesProvider.notifier)
          .setHotkey(
            HotkeyAction.toggleMic,
            HotkeyBinding(keyId: LogicalKeyboardKey.keyK.keyId),
          );
      await tester.pump();
      expect(pendingRebind, isNotNull);

      // Stale registered status must not block in-app fallback for keyK.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyK, platform: 'linux');
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyK, platform: 'linux');
      await tester.pump();
      expect(container.read(sessionViewProvider).muted, isTrue);

      pendingRebind!.complete(<String, Object?>{
        'toggleMic': <String, Object?>{
          'ok': true,
          'reason': 'registered',
          'code': null,
        },
      });
      await tester.pump();

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final brightness in Brightness.values) {
    test('theme text and status contrast: $brightness', () {
      final theme = buildAppTheme(brightness);
      final scheme = theme.colorScheme;
      final status = theme.extension<StatusColors>()!;
      for (final pair in [
        (scheme.onSurface, scheme.surface),
        (scheme.onSurfaceVariant, scheme.surfaceContainerLow),
        (scheme.onPrimary, scheme.primary),
        (scheme.onPrimaryContainer, scheme.primaryContainer),
        (status.live, scheme.surfaceContainer),
      ]) {
        final first = pair.$1.computeLuminance();
        final second = pair.$2.computeLuminance();
        final ratio = first > second
            ? (first + 0.05) / (second + 0.05)
            : (second + 0.05) / (first + 0.05);
        expect(ratio, greaterThanOrEqualTo(4.5));
      }
    });
  }

  test('dark theme uses light system bar icons', () {
    final style = appSystemUiOverlayStyle(buildAppTheme(Brightness.dark));

    expect(style.statusBarIconBrightness, Brightness.light);
    expect(style.systemNavigationBarIconBrightness, Brightness.light);
  });

  test('light theme uses dark system bar icons', () {
    final style = appSystemUiOverlayStyle(buildAppTheme(Brightness.light));

    expect(style.statusBarIconBrightness, Brightness.dark);
    expect(style.systemNavigationBarIconBrightness, Brightness.dark);
  });

  testWidgets('logging initialization failure shows a startup notice', (
    tester,
  ) async {
    final container = ProviderContainer(
      overrides: [
        coreSessionProvider.overrideWithValue(_PttCore()),
        storePathProvider.overrideWithValue(
          '/tmp/flspeak-test/preferences.json',
        ),
        sessionViewProvider.overrideWith(_PttSession.new),
        preferencesStoreProvider.overrideWithValue(
          PreferencesStore.inMemory(
            preferences: const SessionPreferences(
              nickname: 'Test',
              locale: 'zh',
            ),
          ),
        ),
        loggingFailureProvider.overrideWithValue(StateError('no log dir')),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const TsClientApp(),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.text(lookupAppLocalizations(const Locale('zh')).loggingUnavailable),
      findsOneWidget,
    );
  });

  testWidgets(
    'checks updates on startup when enabled, shows dialog once, opens release url, and does not recheck on about page',
    (tester) async {
      var checkCalls = 0;
      final opened = <String>[];
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(_PttCore()),
          appVersionProvider.overrideWithValue('0.1.0'),
          storePathProvider.overrideWithValue(
            '/tmp/flspeak-test/preferences.json',
          ),
          sessionViewProvider.overrideWith(_PttSession.new),
          startupUpdateCheckEnabledProvider.overrideWithValue(true),
          externalUrlOpenerProvider.overrideWithValue((url) async {
            opened.add(url);
            return true;
          }),
          updateCheckClientProvider.overrideWithValue(({
            bool force = false,
          }) async {
            checkCalls++;
            return const UpdateStateView(
              available: true,
              latestVersion: '0.2.0',
              releaseUrl:
                  'https://github.com/Dr1mH4X/FlSpeak/releases/tag/v0.2.0',
              releaseNotes: '# 0.2.0 (2026-11-20): Release\n\n## 新增\n- 弹窗更新提示',
            );
          }),
          preferencesStoreProvider.overrideWithValue(
            PreferencesStore.inMemory(
              preferences: const SessionPreferences(
                nickname: 'Test',
                locale: 'zh',
                autoCheckUpdate: true,
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const TsClientApp(),
        ),
      );
      await tester.pumpAndSettle();

      final zh = lookupAppLocalizations(const Locale('zh'));
      expect(checkCalls, 1);
      expect(find.text(zh.updateDiscoverNewVersion), findsOneWidget);
      expect(find.textContaining('v0.2.0'), findsOneWidget);
      expect(find.textContaining('弹窗更新提示'), findsOneWidget);
      expect(find.text(zh.updateNoLongerRemind), findsOneWidget);
      expect(find.text(zh.updateGoDownload), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('update-dialog-download')));
      await tester.pumpAndSettle();

      expect(opened, [
        'https://github.com/Dr1mH4X/FlSpeak/releases/tag/v0.2.0',
      ]);
      expect(find.text(zh.updateDiscoverNewVersion), findsNothing);
      expect(container.read(preferencesProvider).autoCheckUpdate, isTrue);

      container.read(routerProvider).go(AppRoutes.settings);
      await tester.pumpAndSettle();

      final aboutCategory = find.byKey(const ValueKey('settings-about'));
      await tester.ensureVisible(aboutCategory);
      await tester.tap(aboutCategory);
      await tester.pumpAndSettle();

      expect(checkCalls, 1);
      expect(find.byType(UpdateDot), findsOneWidget);
    },
  );

  testWidgets(
    'disables autoCheckUpdate when clicking do not remind on startup update dialog',
    (tester) async {
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(_PttCore()),
          appVersionProvider.overrideWithValue('0.1.0'),
          storePathProvider.overrideWithValue(
            '/tmp/flspeak-test/preferences.json',
          ),
          sessionViewProvider.overrideWith(_PttSession.new),
          startupUpdateCheckEnabledProvider.overrideWithValue(true),
          updateCheckClientProvider.overrideWithValue(({
            bool force = false,
          }) async {
            return const UpdateStateView(
              available: true,
              latestVersion: '0.2.0',
              releaseUrl:
                  'https://github.com/Dr1mH4X/FlSpeak/releases/tag/v0.2.0',
            );
          }),
          preferencesStoreProvider.overrideWithValue(
            PreferencesStore.inMemory(
              preferences: const SessionPreferences(
                nickname: 'Test',
                locale: 'zh',
                autoCheckUpdate: true,
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const TsClientApp(),
        ),
      );
      await tester.pumpAndSettle();

      final zh = lookupAppLocalizations(const Locale('zh'));
      expect(find.text(zh.updateDiscoverNewVersion), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('update-dialog-no-remind')));
      await tester.pumpAndSettle();

      expect(find.text(zh.updateDiscoverNewVersion), findsNothing);
      expect(container.read(preferencesProvider).autoCheckUpdate, isFalse);
    },
  );

  testWidgets('skips startup update check when autoCheckUpdate is disabled', (
    tester,
  ) async {
    var checkCalls = 0;
    final container = ProviderContainer(
      overrides: [
        coreSessionProvider.overrideWithValue(_PttCore()),
        storePathProvider.overrideWithValue(
          '/tmp/flspeak-test/preferences.json',
        ),
        sessionViewProvider.overrideWith(_PttSession.new),
        startupUpdateCheckEnabledProvider.overrideWithValue(true),
        updateCheckClientProvider.overrideWithValue(({
          bool force = false,
        }) async {
          checkCalls++;
          return const UpdateStateView(available: true, latestVersion: '0.2.0');
        }),
        preferencesStoreProvider.overrideWithValue(
          PreferencesStore.inMemory(
            preferences: const SessionPreferences(
              nickname: 'Test',
              locale: 'zh',
              autoCheckUpdate: false,
            ),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const TsClientApp(),
      ),
    );
    await tester.pumpAndSettle();

    expect(checkCalls, 0);
    expect(
      find.text(
        lookupAppLocalizations(const Locale('zh')).updateDiscoverNewVersion,
      ),
      findsNothing,
    );
  });

  testWidgets(
    'pushing a settings detail keeps the theme and restores the sidebar on back',
    (tester) async {
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(_PttCore()),
          appVersionProvider.overrideWithValue('0.1.0'),
          storePathProvider.overrideWithValue(
            '/tmp/flspeak-test/preferences.json',
          ),
          sessionViewProvider.overrideWith(_PttSession.new),
          preferencesStoreProvider.overrideWithValue(
            PreferencesStore.inMemory(
              preferences: const SessionPreferences(
                nickname: 'Test',
                locale: 'zh',
                theme: AppThemePreference.light,
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const TsClientApp(),
        ),
      );
      await tester.pumpAndSettle();

      final app = tester.widget<MaterialApp>(find.byType(MaterialApp));
      expect(app.themeAnimationDuration, Duration.zero);

      container.read(routerProvider).go(AppRoutes.settings);
      await tester.pumpAndSettle();

      Surface sidebarSurface() => tester.widget<Surface>(
        find
            .descendant(
              of: find.byType(AppNavigationSidebar),
              matching: find.byType(Surface),
            )
            .first,
      );

      final baselineSidebarColor = sidebarSurface().color;
      final baselineTheme = Theme.of(
        tester.element(find.byType(AppNavigationSidebar)),
      );

      final zh = lookupAppLocalizations(const Locale('zh'));
      final generalCategory = find.byKey(const ValueKey('settings-general'));
      await tester.ensureVisible(generalCategory);
      await tester.tap(generalCategory);
      await tester.pumpAndSettle();

      // 二级页是覆盖侧栏的整页路由。
      expect(find.byType(AppNavigationSidebar), findsNothing);
      expect(
        identical(
          Theme.of(tester.element(find.byType(SettingsPage))),
          baselineTheme,
        ),
        isTrue,
      );
      expect(
        find.descendant(
          of: find.byType(ScaffoldBar),
          matching: find.text(zh.settingsGeneral),
        ),
        findsOneWidget,
      );

      final backButton = find.bySemanticsLabel(
        MaterialLocalizations.of(tester.element(find.byType(SettingsPage)))
            .backButtonTooltip,
      );
      expect(backButton, findsOneWidget);
      await tester.tap(backButton);
      await tester.pumpAndSettle();

      expect(sidebarSurface().color, baselineSidebarColor);
      expect(find.byKey(const ValueKey('settings-general')), findsOneWidget);
    },
  );

  testWidgets(
    'NoticeCenter maps tones into BannerHost without double-adding window header height',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(_PttCore()),
          storePathProvider.overrideWithValue(
            '/tmp/flspeak-test/preferences.json',
          ),
          sessionViewProvider.overrideWith(_PttSession.new),
          preferencesStoreProvider.overrideWithValue(
            PreferencesStore.inMemory(
              preferences: const SessionPreferences(
                nickname: 'Test',
                locale: 'zh',
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const TsClientApp(),
        ),
      );
      await tester.pumpAndSettle();

      final host = tester.widget<BannerHost>(find.byType(BannerHost));
      expect(host.stacked, isTrue);
      expect(host.topInset, 32 + Sizes.header + 8);

      container.read(noticeCenterProvider.notifier)
        ..show('notice-fixture-info', tone: NoticeTone.info)
        ..show('notice-fixture-error', tone: NoticeTone.error);
      await tester.pumpAndSettle();

      expect(find.text('notice-fixture-info'), findsOneWidget);
      expect(find.text('notice-fixture-error'), findsOneWidget);

      // BannerHost 位于标题栏之上，topInset 计入 Windows 32px 标题栏，横幅从 32 + 56 = 88 下方展开。
      final topBannerY = tester
          .getTopLeft(find.text('notice-fixture-error'))
          .dy;
      expect(topBannerY, greaterThanOrEqualTo(32 + Sizes.header + 8));
      expect(topBannerY, lessThan(32 + 32 + Sizes.header + 8));
    },
  );

  testWidgets(
    'tapping a NoticeCenter banner with openImageUploadSettings opens ImageHostSettingsView and pops cleanly',
    (tester) async {
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(_PttCore()),
          storePathProvider.overrideWithValue(
            '/tmp/flspeak-test/preferences.json',
          ),
          sessionViewProvider.overrideWith(_PttSession.new),
          preferencesStoreProvider.overrideWithValue(
            PreferencesStore.inMemory(
              preferences: const SessionPreferences(
                nickname: 'Test',
                locale: 'zh',
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const TsClientApp(),
        ),
      );
      await tester.pumpAndSettle();

      final bannerMessage = lookupAppLocalizations(const Locale('zh'))
          .cloudImageCdkRequired;
      container
          .read(noticeCenterProvider.notifier)
          .show(
            bannerMessage,
            tone: NoticeTone.info,
            action: NoticeAction.openImageUploadSettings,
          );
      await tester.pumpAndSettle();

      final bannerText = find.text(bannerMessage);
      expect(bannerText, findsOneWidget);
      await tester.tap(bannerText);
      await tester.pumpAndSettle();

      expect(find.byType(ImageHostSettingsView), findsOneWidget);

      final backBtn = find.bySemanticsLabel(
        MaterialLocalizations.of(tester.element(find.byType(SettingsPage).last))
            .backButtonTooltip,
      );
      await tester.tap(backBtn);
      await tester.pumpAndSettle();
      expect(find.byType(ImageHostSettingsView), findsNothing);
    },
  );

  testWidgets(
    'TsClientApp defaults LiquidGlassScope off and switches quality from preferences',
    (tester) async {
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(_PttCore()),
          storePathProvider.overrideWithValue(
            '/tmp/flspeak-test/preferences.json',
          ),
          sessionViewProvider.overrideWith(_PttSession.new),
          preferencesStoreProvider.overrideWithValue(
            PreferencesStore.inMemory(
              preferences: const SessionPreferences(
                nickname: 'Test',
                locale: 'zh',
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const TsClientApp(),
        ),
      );
      await tester.pumpAndSettle();

      BuildContext scopeContext() =>
          tester.element(find.byType(Navigator).last);

      expect(LiquidGlassScope.of(scopeContext()), isFalse);

      container
          .read(preferencesProvider.notifier)
          .setLiquidGlass(LiquidGlassMode.standard);
      await tester.pump();
      expect(LiquidGlassScope.of(scopeContext()), isTrue);
      expect(
        LiquidGlassScope.qualityOf(scopeContext()),
        LiquidGlassQuality.standard,
      );

      container
          .read(preferencesProvider.notifier)
          .setLiquidGlass(LiquidGlassMode.ultra);
      await tester.pump();
      expect(LiquidGlassScope.of(scopeContext()), isTrue);
      expect(
        LiquidGlassScope.qualityOf(scopeContext()),
        LiquidGlassQuality.ultra,
      );

      container
          .read(preferencesProvider.notifier)
          .setLiquidGlass(LiquidGlassMode.none);
      await tester.pump();
      expect(LiquidGlassScope.of(scopeContext()), isFalse);
    },
  );

  testWidgets(
    'TsClientApp injects prism InputDecorationTheme and renders search TextField under LiquidGlassScope',
    (tester) async {
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(_PttCore()),
          storePathProvider.overrideWithValue(
            '/tmp/flspeak-test/preferences.json',
          ),
          sessionViewProvider.overrideWith(_PttSession.new),
          preferencesStoreProvider.overrideWithValue(
            PreferencesStore.inMemory(
              preferences: const SessionPreferences(
                nickname: 'Test',
                locale: 'zh',
                liquidGlass: LiquidGlassMode.standard,
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const TsClientApp(),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('connect-search-button')));
      await tester.pumpAndSettle();

      final fieldFinder = find.byType(TextField);
      expect(fieldFinder, findsOneWidget);
      final fieldContext = tester.element(fieldFinder);
      expect(LiquidGlassScope.of(fieldContext), isTrue);
      expect(InputDecorationTheme.of(fieldContext).filled, isTrue);

      await tester.enterText(fieldFinder, 'local');
      await tester.pump();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'TsClientApp clamps anomalous top padding and enforces transparent system bars',
    (tester) async {
      tester.view.physicalSize = const Size(600, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final darkStyle = appSystemUiOverlayStyle(buildAppTheme(Brightness.dark));
      expect(darkStyle.statusBarColor, Colors.transparent);
      expect(darkStyle.systemNavigationBarColor, Colors.transparent);
      expect(darkStyle.systemNavigationBarContrastEnforced, isTrue);

      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(_PttCore()),
          storePathProvider.overrideWithValue(
            '/tmp/flspeak-test/preferences.json',
          ),
          sessionViewProvider.overrideWith(_PttSession.new),
          preferencesStoreProvider.overrideWithValue(
            PreferencesStore.inMemory(
              preferences: const SessionPreferences(
                nickname: 'Test',
                locale: 'zh',
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      tester.view.padding = const FakeViewPadding(top: 300, bottom: 24);
      addTearDown(tester.view.resetPadding);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const TsClientApp(),
        ),
      );
      await tester.pumpAndSettle();

      final region = tester.widget<AnnotatedRegion<SystemUiOverlayStyle>>(
        find
            .byWidgetPredicate(
              (widget) =>
                  widget is AnnotatedRegion<SystemUiOverlayStyle> &&
                  !widget.sized,
            )
            .first,
      );
      expect(region.sized, isFalse);

      // BuildContext inside PrismRootScope should see clamped top padding (20.0).
      final scopeContext = tester.element(find.byType(BannerHost));
      expect(MediaQuery.paddingOf(scopeContext).top, 20.0);

      // Normal status bar height (44.0 <= 800 * 0.3) is preserved untouched.
      tester.view.padding = const FakeViewPadding(top: 44, bottom: 24);
      await tester.pumpAndSettle();
      expect(MediaQuery.paddingOf(scopeContext).top, 44.0);
    },
  );

  testWidgets(
    'crossing the compact breakpoint on macOS keeps the banner host state',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(_PttCore()),
          storePathProvider.overrideWithValue(
            '/tmp/flspeak-test/preferences.json',
          ),
          sessionViewProvider.overrideWith(_PttSession.new),
          preferencesStoreProvider.overrideWithValue(
            PreferencesStore.inMemory(
              preferences: const SessionPreferences(
                nickname: 'Test',
                locale: 'zh',
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const TsClientApp(),
        ),
      );
      await tester.pumpAndSettle();

      container.read(noticeCenterProvider.notifier).show('notice-timeout');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('notice-timeout'), findsOneWidget);
      expect(container.read(noticeCenterProvider.notifier).forwardedId, 0);

      // 等错误横幅自动收起并完成退场动画。
      await tester.pump(const Duration(seconds: 7));
      await tester.pumpAndSettle();
      expect(find.text('notice-timeout'), findsNothing);

      // 跨过 compact 断点：macOS 标题栏出现，BannerHost 与桥接状态必须保留。
      tester.view.physicalSize = const Size(600, 800);
      await tester.pumpAndSettle();
      expect(find.text('notice-timeout'), findsNothing);
    },
  );

  testWidgets(
    'desktop in-app mouse side-button fallback tracks multi-button PointerMove masks and unconditionally releases on release, PointerCancel, and focus loss',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      final syncedPayloads = <List<Map<Object?, Object?>>>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('flspeak/global_hotkey'),
            (call) async {
              if (call.method == 'syncBindings') {
                final items = (call.arguments as List<dynamic>)
                    .cast<Map<Object?, Object?>>();
                syncedPayloads.add(items);
                // Simulate Wayland Portal returning unsupportedPlatform for side buttons.
                return <String, Object?>{
                  for (final item in items)
                    item['id'] as String: const <String, Object?>{
                      'ok': false,
                      'reason': 'unsupportedPlatform',
                      'code': null,
                    },
                };
              }
              return null;
            },
          );
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
              const MethodChannel('flspeak/global_hotkey'),
              null,
            );
      });

      final controller = _PttSession(initialPttMode: true);
      final container = await _mountPtt(
        tester,
        controller,
        hotkeys: const <HotkeyAction, HotkeyBinding>{
          HotkeyAction.pushToTalk: HotkeyBinding(
            keyId: HotkeyMouseButtons.mouse4KeyId,
          ),
          HotkeyAction.toggleMic: HotkeyBinding(
            keyId: HotkeyMouseButtons.mouse5KeyId,
            modifiers: HotkeyModifiers.ctrl,
          ),
        },
      );

      // Native sync must include Linux mouse side-button codes 0x10008 and 0x10009.
      expect(syncedPayloads, isNotEmpty);
      final syncedById = <String, Map<Object?, Object?>>{
        for (final item in syncedPayloads.last) item['id'] as String: item,
      };
      expect(syncedById['pushToTalk']?['code'], 0x10008);
      expect(syncedById['toggleMic']?['code'], 0x10009);
      expect(
        container.read(hotkeyStatusesProvider)[HotkeyAction.pushToTalk]?.state,
        HotkeyRegistrationState.unsupportedPlatform,
      );

      // Multi-button chord: press primary button, then press Mouse 4 while holding primary,
      // then release Mouse 4 while holding primary, then release primary.
      const pos = Offset(100, 100);
      await tester.sendEventToBinding(
        const PointerDownEvent(
          pointer: 1,
          kind: PointerDeviceKind.mouse,
          position: pos,
          buttons: kPrimaryMouseButton,
        ),
      );
      await tester.pump();
      expect(controller.presses, isEmpty);

      await tester.sendEventToBinding(
        const PointerMoveEvent(
          pointer: 1,
          kind: PointerDeviceKind.mouse,
          position: pos,
          buttons: kPrimaryMouseButton | kBackMouseButton,
        ),
      );
      await tester.pump();
      expect(controller.presses, <bool>[true]);

      // Hold Ctrl before releasing Mouse 4; push-to-talk must still release unconditionally.
      await tester.sendKeyDownEvent(
        LogicalKeyboardKey.controlLeft,
        platform: 'linux',
      );
      await tester.sendEventToBinding(
        const PointerMoveEvent(
          pointer: 1,
          kind: PointerDeviceKind.mouse,
          position: pos,
          buttons: kPrimaryMouseButton,
        ),
      );
      await tester.pump();
      expect(controller.presses, <bool>[true, false]);

      // While Ctrl is held, clicking Mouse 5 triggers toggleMic.
      await tester.sendEventToBinding(
        const PointerMoveEvent(
          pointer: 1,
          kind: PointerDeviceKind.mouse,
          position: pos,
          buttons: kPrimaryMouseButton | kForwardMouseButton,
        ),
      );
      await tester.pump();
      expect(container.read(sessionViewProvider).muted, isTrue);

      await tester.sendEventToBinding(
        const PointerUpEvent(
          pointer: 1,
          kind: PointerDeviceKind.mouse,
          position: pos,
        ),
      );
      await tester.sendKeyUpEvent(
        LogicalKeyboardKey.controlLeft,
        platform: 'linux',
      );
      await tester.pump();

      // PointerCancel must unconditionally release an active Mouse 4 push-to-talk.
      await tester.sendEventToBinding(
        const PointerDownEvent(
          pointer: 2,
          kind: PointerDeviceKind.mouse,
          position: pos,
          buttons: kBackMouseButton,
        ),
      );
      await tester.pump();
      expect(controller.presses, <bool>[true, false, true]);

      await tester.sendEventToBinding(
        const PointerCancelEvent(
          pointer: 2,
          kind: PointerDeviceKind.mouse,
          position: pos,
        ),
      );
      await tester.pump();
      expect(controller.presses, <bool>[true, false, true, false]);

      // Focus loss must unconditionally release an active Mouse 4 push-to-talk and clear pointer mask.
      await tester.sendEventToBinding(
        const PointerDownEvent(
          pointer: 3,
          kind: PointerDeviceKind.mouse,
          position: pos,
          buttons: kBackMouseButton,
        ),
      );
      await tester.pump();
      expect(controller.presses, <bool>[true, false, true, false, true]);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      expect(controller.presses, <bool>[true, false, true, false, true, false]);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
    },
  );

  testWidgets(
    'desktop in-app pointer fallback deduplicates globally registered Mouse 4 bindings',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('flspeak/global_hotkey'),
            (call) async {
              if (call.method == 'syncBindings') {
                final items = (call.arguments as List<dynamic>)
                    .cast<Map<Object?, Object?>>();
                return <String, Object?>{
                  for (final item in items)
                    item['id'] as String: const <String, Object?>{
                      'ok': true,
                      'reason': 'registered',
                      'code': null,
                    },
                };
              }
              return null;
            },
          );
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
              const MethodChannel('flspeak/global_hotkey'),
              null,
            );
      });

      final controller = _PttSession(initialPttMode: true);
      final container = await _mountPtt(
        tester,
        controller,
        hotkeys: const <HotkeyAction, HotkeyBinding>{
          HotkeyAction.pushToTalk: HotkeyBinding(
            keyId: HotkeyMouseButtons.mouse4KeyId,
          ),
          HotkeyAction.toggleMic: HotkeyBinding(
            keyId: HotkeyMouseButtons.mouse5KeyId,
          ),
        },
      );

      // In-app pointer events must not trigger actions already globally registered.
      const pos = Offset(100, 100);
      await tester.sendEventToBinding(
        const PointerDownEvent(
          pointer: 1,
          kind: PointerDeviceKind.mouse,
          position: pos,
          buttons: kBackMouseButton,
        ),
      );
      await tester.sendEventToBinding(
        const PointerUpEvent(
          pointer: 1,
          kind: PointerDeviceKind.mouse,
          position: pos,
        ),
      );
      await tester.sendEventToBinding(
        const PointerDownEvent(
          pointer: 2,
          kind: PointerDeviceKind.mouse,
          position: pos,
          buttons: kForwardMouseButton,
        ),
      );
      await tester.sendEventToBinding(
        const PointerUpEvent(
          pointer: 2,
          kind: PointerDeviceKind.mouse,
          position: pos,
        ),
      );
      await tester.pump();
      expect(controller.presses, isEmpty);
      expect(container.read(sessionViewProvider).muted, isFalse);
    },
  );

  testWidgets(
    'Android does not mount global pointer route or trigger mouse side-button hotkeys',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      var channelCalls = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('flspeak/global_hotkey'),
            (call) async {
              channelCalls++;
              return null;
            },
          );
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
              const MethodChannel('flspeak/global_hotkey'),
              null,
            );
      });

      final controller = _PttSession(initialPttMode: true);
      final container = await _mountPtt(
        tester,
        controller,
        hotkeys: const <HotkeyAction, HotkeyBinding>{
          HotkeyAction.pushToTalk: HotkeyBinding(
            keyId: HotkeyMouseButtons.mouse4KeyId,
          ),
          HotkeyAction.toggleMic: HotkeyBinding(
            keyId: HotkeyMouseButtons.mouse5KeyId,
          ),
        },
      );

      const pos = Offset(100, 100);
      await tester.sendEventToBinding(
        const PointerDownEvent(
          pointer: 1,
          kind: PointerDeviceKind.mouse,
          position: pos,
          buttons: kBackMouseButton,
        ),
      );
      await tester.sendEventToBinding(
        const PointerUpEvent(
          pointer: 1,
          kind: PointerDeviceKind.mouse,
          position: pos,
        ),
      );
      await tester.sendEventToBinding(
        const PointerDownEvent(
          pointer: 2,
          kind: PointerDeviceKind.mouse,
          position: pos,
          buttons: kForwardMouseButton,
        ),
      );
      await tester.sendEventToBinding(
        const PointerUpEvent(
          pointer: 2,
          kind: PointerDeviceKind.mouse,
          position: pos,
        ),
      );
      await tester.pump();

      expect(channelCalls, 0);
      expect(controller.presses, isEmpty);
      expect(container.read(sessionViewProvider).muted, isFalse);
    },
  );

  testWidgets(
    'NoticeBannerBridge translates NoticeCode values in both zh and en locales',
    (tester) async {
      Future<void> verifyLocale(String locale) async {
        final l10n = lookupAppLocalizations(Locale(locale));
        final expected = [
          l10n.noticeScreenShareAudioEchoWarning,
          l10n.noticeScreenShareWindowAudioUnavailable,
          l10n.noticeScreenShareAudioEnded,
        ];
        final container = ProviderContainer(
          overrides: [
            coreSessionProvider.overrideWithValue(_PttCore()),
            storePathProvider.overrideWithValue(
              '/tmp/flspeak-test/preferences.json',
            ),
            sessionViewProvider.overrideWith(_PttSession.new),
            preferencesStoreProvider.overrideWithValue(
              PreferencesStore.inMemory(
                preferences: SessionPreferences(
                  nickname: 'Test',
                  locale: locale,
                ),
              ),
            ),
          ],
        );
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const TsClientApp(),
          ),
        );
        await tester.pumpAndSettle();

        container.read(noticeCenterProvider.notifier)
          ..showCode(NoticeCode.screenShareAudioEchoWarning)
          ..showCode(NoticeCode.screenShareWindowAudioUnavailable)
          ..showCode(NoticeCode.screenShareAudioEnded);
        await tester.pumpAndSettle();

        for (final message in expected) {
          expect(find.text(message), findsOneWidget);
        }
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      }

      await verifyLocale('zh');
      await verifyLocale('en');
    },
  );

  testWidgets(
    'disconnect and toggleScreenShare hotkeys dispatch with expected session guards',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(hotkey, (
        call,
      ) async {
        if (call.method == 'syncBindings') {
          final bindings = call.arguments! as List<Object?>;
          return <String, Object?>{
            for (final item in bindings.cast<Map<Object?, Object?>>())
              item['id']! as String: <String, Object?>{
                'ok': false,
                'reason': 'unsupportedPlatform',
                'code': null,
              },
          };
        }
        return true;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          hotkey,
          null,
        ),
      );

      final controller = _PttSession();
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(_PttCore()),
          storePathProvider.overrideWithValue(
            '/tmp/flspeak-test/preferences.json',
          ),
          sessionViewProvider.overrideWith(() => controller),
          streamPublisherProvider.overrideWith(_ActiveStreamPublisher.new),
          preferencesStoreProvider.overrideWithValue(
            PreferencesStore.inMemory(
              preferences: SessionPreferences(
                nickname: 'Test',
                locale: 'zh',
                hotkeys: <HotkeyAction, HotkeyBinding>{
                  HotkeyAction.disconnect: HotkeyBinding(
                    keyId: LogicalKeyboardKey.numpadSubtract.keyId,
                  ),
                  HotkeyAction.toggleScreenShare: HotkeyBinding(
                    keyId: LogicalKeyboardKey.f15.keyId,
                  ),
                },
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const TsClientApp(),
        ),
      );
      await tester.pumpAndSettle();

      // toggleScreenShare stops an active share when connected in a channel.
      await tester.sendKeyDownEvent(
        LogicalKeyboardKey.f15,
        platform: 'windows',
      );
      await tester.sendKeyUpEvent(LogicalKeyboardKey.f15, platform: 'windows');
      await tester.pump();
      expect(controller.stopScreenShareCalls, equals(1));

      // toggleScreenShare is ignored when not in a channel (channelId == 0).
      controller.setSessionState(
        const CoreSessionState.connected(clientId: 1, channelId: 0),
      );
      await tester.sendKeyDownEvent(
        LogicalKeyboardKey.f15,
        platform: 'windows',
      );
      await tester.sendKeyUpEvent(LogicalKeyboardKey.f15, platform: 'windows');
      await tester.pump();
      expect(controller.stopScreenShareCalls, equals(1));

      // disconnect works even while reconnecting/connecting.
      controller.setSessionState(
        const CoreSessionState.reconnecting(attempt: 1, delayMs: 1000),
      );
      await tester.sendKeyDownEvent(
        LogicalKeyboardKey.numpadSubtract,
        platform: 'windows',
      );
      await tester.sendKeyUpEvent(
        LogicalKeyboardKey.numpadSubtract,
        platform: 'windows',
      );
      await tester.pumpAndSettle();
      expect(controller.disconnectCalls, equals(1));

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}

class _ActiveStreamPublisher extends StreamPublisherController {
  @override
  StreamPublisherState build() => const StreamPublisherState(isSharing: true);
}
