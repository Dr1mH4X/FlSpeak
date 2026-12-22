import 'dart:async';

import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart'
    show AppLifecycleState, SizedBox, ValueKey;
import 'package:flutter_test/flutter_test.dart';

import 'package:flspeak/core/notices.dart';
import 'package:flspeak/core/platform/global_hotkey.dart';
import 'package:flspeak/core/providers.dart';
import 'package:flspeak/widgets/prism.dart' show BannerHost;

import 'hotkey_e2e_harness.dart';

void main() {
  group('Multi-hotkey desktop global channel sync and callbacks', () {
    testWidgets(
      'syncs all seven bound actions with native keycodes and modifier masks via syncBindings',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);

        final mockChannel = MockGlobalHotkeyChannel()..install();
        final controller = E2eSessionController(initialPttMode: true);
        await mountE2eApp(
          tester,
          controller: controller,
          seedJson: <String, Object?>{
            'hotkeys': <String, Object?>{
              HotkeyWireIds.toggleMic: bindingJson(
                LogicalKeyboardKey.keyM,
                modifiers: HotkeyModifierMasks.ctrl,
              ),
              HotkeyWireIds.toggleSpeaker: bindingJson(
                LogicalKeyboardKey.keyD,
                modifiers: HotkeyModifierMasks.ctrl | HotkeyModifierMasks.shift,
              ),
              HotkeyWireIds.pushToTalk: bindingJson(LogicalKeyboardKey.space),
              HotkeyWireIds.toggleAway: bindingJson(
                LogicalKeyboardKey.keyL,
                modifiers: HotkeyModifierMasks.alt,
              ),
              HotkeyWireIds.toggleVoiceMode: bindingJson(
                LogicalKeyboardKey.f8,
                modifiers: HotkeyModifierMasks.meta,
              ),
              HotkeyWireIds.disconnect: bindingJson(
                LogicalKeyboardKey.numpadSubtract,
                modifiers: HotkeyModifierMasks.ctrl,
              ),
              HotkeyWireIds.toggleScreenShare: bindingJson(
                LogicalKeyboardKey.f15,
              ),
            },
          },
        );

        expect(
          mockChannel.syncBindingsCalls,
          isNotEmpty,
          reason:
              'App startup must sync all configured hotkeys via syncBindings',
        );
        final synced = mockChannel.latestSyncedBindingsById()!;
        expect(synced.keys, containsAll(HotkeyWireIds.all));
        expect(
          synced[HotkeyWireIds.toggleMic]?['modifiers'],
          HotkeyModifierMasks.ctrl,
        );
        expect(
          synced[HotkeyWireIds.toggleSpeaker]?['modifiers'],
          HotkeyModifierMasks.ctrl | HotkeyModifierMasks.shift,
        );
        expect(synced[HotkeyWireIds.pushToTalk]?['modifiers'], 0);
        expect(
          synced[HotkeyWireIds.toggleAway]?['modifiers'],
          HotkeyModifierMasks.alt,
        );
        expect(
          synced[HotkeyWireIds.toggleVoiceMode]?['modifiers'],
          HotkeyModifierMasks.meta,
        );
        expect(
          synced[HotkeyWireIds.disconnect]?['modifiers'],
          HotkeyModifierMasks.ctrl,
        );
        expect(synced[HotkeyWireIds.disconnect]?['code'], 0x4E);
        expect(synced[HotkeyWireIds.toggleScreenShare]?['modifiers'], 0);
        expect(synced[HotkeyWireIds.toggleScreenShare]?['code'], 0x71);
      },
    );

    testWidgets(
      'dispatches native onKeyDown by id to matching action without affecting other actions',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);

        final mockChannel = MockGlobalHotkeyChannel()..install();
        final controller = E2eSessionController(initialPttMode: true);
        final (container, _) = await mountE2eApp(
          tester,
          controller: controller,
          seedJson: <String, Object?>{
            'hotkeys': <String, Object?>{
              HotkeyWireIds.toggleMic: bindingJson(
                LogicalKeyboardKey.keyM,
                modifiers: HotkeyModifierMasks.ctrl,
              ),
              HotkeyWireIds.toggleSpeaker: bindingJson(
                LogicalKeyboardKey.keyD,
                modifiers: HotkeyModifierMasks.ctrl,
              ),
              HotkeyWireIds.toggleAway: bindingJson(
                LogicalKeyboardKey.keyL,
                modifiers: HotkeyModifierMasks.alt,
              ),
            },
          },
        );

        await mockChannel.sendNativeKeyDown(
          tester,
          HotkeyWireIds.toggleSpeaker,
        );
        await tester.pump();

        final view = container.read(sessionViewProvider);
        expect(view.deafened, isTrue);
        expect(view.muted, isFalse);
        expect(view.away, isFalse);
        expect(controller.pttPresses, isEmpty);
      },
    );

    testWidgets('dispatches native onKeyUp by id to release pushToTalk', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      final mockChannel = MockGlobalHotkeyChannel()..install();
      final controller = E2eSessionController(initialPttMode: true);
      await mountE2eApp(
        tester,
        controller: controller,
        seedJson: <String, Object?>{
          'hotkeys': <String, Object?>{
            HotkeyWireIds.pushToTalk: bindingJson(LogicalKeyboardKey.keyV),
          },
        },
      );

      await mockChannel.sendNativeKeyDown(tester, HotkeyWireIds.pushToTalk);
      await tester.pump();
      expect(controller.pttPresses, <bool>[true]);

      await mockChannel.sendNativeKeyUp(tester, HotkeyWireIds.pushToTalk);
      await tester.pump();
      expect(controller.pttPresses, <bool>[true, false]);
    });

    testWidgets('re-syncs bindings when user updates or clears a hotkey', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      final mockChannel = MockGlobalHotkeyChannel()..install();
      final controller = E2eSessionController();
      final (container, _) = await mountE2eApp(
        tester,
        controller: controller,
        seedJson: <String, Object?>{
          'hotkeys': <String, Object?>{
            HotkeyWireIds.toggleMic: bindingJson(LogicalKeyboardKey.keyM),
          },
        },
      );
      final initialSyncCount = mockChannel.syncBindingsCalls.length;
      expect(initialSyncCount, greaterThanOrEqualTo(1));

      await openSettingsFromApp(tester, container);
      await navigateToGeneralSettings(tester);
      await navigateToHotkeysSettings(tester);

      await bindHotkeyViaModal(
        tester,
        findHotkeyTileOnHotkeysPage(tester, HotkeyWireIds.toggleAway),
        modifiers: <LogicalKeyboardKey>[LogicalKeyboardKey.controlLeft],
        key: LogicalKeyboardKey.keyL,
      );

      expect(
        mockChannel.syncBindingsCalls.length,
        greaterThan(initialSyncCount),
      );
      final latest = mockChannel.latestSyncedBindingsById()!;
      expect(latest.containsKey(HotkeyWireIds.toggleMic), isTrue);
      expect(latest.containsKey(HotkeyWireIds.toggleAway), isTrue);
      expect(
        latest[HotkeyWireIds.toggleAway]?['modifiers'],
        HotkeyModifierMasks.ctrl,
      );
    });

    testWidgets(
      'calls unregisterAll when app disposes or all hotkeys are cleared',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);

        final mockChannel = MockGlobalHotkeyChannel()..install();
        final controller = E2eSessionController();
        final (container, _) = await mountE2eApp(
          tester,
          controller: controller,
          seedJson: <String, Object?>{
            'hotkeys': <String, Object?>{
              HotkeyWireIds.toggleMic: bindingJson(LogicalKeyboardKey.keyM),
            },
          },
        );

        await openSettingsFromApp(tester, container);
        await navigateToGeneralSettings(tester);
        await navigateToHotkeysSettings(tester);
        await clearHotkeyViaModal(
          tester,
          findHotkeyTileOnHotkeysPage(tester, HotkeyWireIds.toggleMic),
        );
        final unregistersAfterClear = mockChannel.unregisterAllCount;
        expect(unregistersAfterClear, greaterThanOrEqualTo(1));

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        expect(
          mockChannel.unregisterAllCount,
          greaterThan(unregistersAfterClear),
        );
      },
    );
  });

  group(
    'Global channel boundaries, stale revisions, and native code mapping',
    () {
      testWidgets(
        'empty bindings map unregisters native hooks without passing invalid entries',
        (tester) async {
          debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
          addTearDown(() => debugDefaultTargetPlatformOverride = null);

          final mockChannel = MockGlobalHotkeyChannel()..install();
          final controller = E2eSessionController();
          await mountE2eApp(tester, controller: controller);

          expect(mockChannel.unregisterAllCount, greaterThanOrEqualTo(1));
          for (final call in mockChannel.syncBindingsCalls) {
            expect(call, isEmpty);
          }
        },
      );

      testWidgets(
        'syncBindings tolerates partial or missing id entries in native channel response',
        (tester) async {
          debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
          addTearDown(() => debugDefaultTargetPlatformOverride = null);

          final mockChannel = MockGlobalHotkeyChannel();
          mockChannel.customSyncHandler = (bindings) async => <String, Object?>{
            // Only return status for toggleMic; omit toggleAway intentionally.
            HotkeyWireIds.toggleMic: <String, Object?>{
              'ok': true,
              'reason': 'registered',
              'code': null,
            },
          };
          mockChannel.install();

          final controller = E2eSessionController();
          final (container, _) = await mountE2eApp(
            tester,
            controller: controller,
            seedJson: <String, Object?>{
              'hotkeys': <String, Object?>{
                HotkeyWireIds.toggleMic: bindingJson(
                  LogicalKeyboardKey.keyM,
                  modifiers: HotkeyModifierMasks.ctrl,
                ),
                HotkeyWireIds.toggleAway: bindingJson(
                  LogicalKeyboardKey.keyL,
                  modifiers: HotkeyModifierMasks.ctrl,
                ),
              },
            },
          );

          expect(tester.takeException(), isNull);
          // Omitted action falls back to in-app keyboard cleanly.
          await sendKeyChord(
            tester,
            modifiers: <LogicalKeyboardKey>[LogicalKeyboardKey.controlLeft],
            key: LogicalKeyboardKey.keyL,
          );
          expect(container.read(sessionViewProvider).away, isTrue);
          expect(mockChannel.syncBindingsCalls, isNotEmpty);
        },
      );

      testWidgets(
        'stale late syncBindings response from previous revision cannot overwrite newer status',
        (tester) async {
          debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
          addTearDown(() => debugDefaultTargetPlatformOverride = null);

          final firstSync = Completer<Object?>();
          final secondSync = Completer<Object?>();
          var syncIndex = 0;

          final mockChannel = MockGlobalHotkeyChannel();
          mockChannel.customSyncHandler = (_) =>
              ++syncIndex == 1 ? firstSync.future : secondSync.future;
          mockChannel.install();

          final controller = E2eSessionController();
          final (container, _) = await mountE2eApp(
            tester,
            controller: controller,
            seedJson: <String, Object?>{
              'hotkeys': <String, Object?>{
                HotkeyWireIds.toggleMic: bindingJson(LogicalKeyboardKey.keyM),
              },
            },
          );

          // Trigger a second sync via UI binding before first sync completes.
          await openSettingsFromApp(tester, container);
          await navigateToGeneralSettings(tester);
          await navigateToHotkeysSettings(tester);
          await bindHotkeyViaModal(
            tester,
            findHotkeyTileOnHotkeysPage(tester, HotkeyWireIds.toggleMic),
            key: LogicalKeyboardKey.keyN,
          );

          expect(mockChannel.syncBindingsCalls.length, greaterThanOrEqualTo(2));

          // Second sync fails; first stale sync later claims ok: true.
          secondSync.complete(<String, Object?>{
            HotkeyWireIds.toggleMic: <String, Object?>{
              'ok': false,
              'reason': 'failed',
              'code': 99,
            },
          });
          await tester.pump();

          firstSync.complete(<String, Object?>{
            HotkeyWireIds.toggleMic: <String, Object?>{
              'ok': true,
              'reason': 'registered',
              'code': null,
            },
          });
          await tester.pumpAndSettle();

          // Must remain in-app fallback (failed), so in-app keyN toggles mic once.
          await sendKeyChord(tester, key: LogicalKeyboardKey.keyN);
          expect(container.read(sessionViewProvider).muted, isTrue);
        },
      );

      testWidgets(
        'inbound native onKeyDown with unknown or null id is safely ignored',
        (tester) async {
          debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
          addTearDown(() => debugDefaultTargetPlatformOverride = null);

          final mockChannel = MockGlobalHotkeyChannel()..install();
          final controller = E2eSessionController(initialPttMode: true);
          final (container, _) = await mountE2eApp(
            tester,
            controller: controller,
            seedJson: <String, Object?>{
              'hotkeys': <String, Object?>{
                HotkeyWireIds.toggleMic: bindingJson(LogicalKeyboardKey.keyM),
              },
            },
          );

          await mockChannel.sendNativeKeyDown(tester, 'nonExistentAction');
          await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
            MockGlobalHotkeyChannel.channel.name,
            const StandardMethodCodec().encodeMethodCall(
              const MethodCall('onKeyDown', null),
            ),
            (_) {},
          );
          await tester.pump();

          expect(tester.takeException(), isNull);
          expect(container.read(sessionViewProvider).muted, isFalse);
          expect(controller.actionLog, isEmpty);
        },
      );

      testWidgets(
        'syncBindings maps host-OS native codes accurately and keycode table covers macOS, Windows, and Linux',
        (tester) async {
          useTestPlatform(TargetPlatform.macOS);
          const hostOs = 'macos';
          final mockChannel = MockGlobalHotkeyChannel()..install();
          final controller = E2eSessionController();
          await mountE2eApp(
            tester,
            controller: controller,
            seedJson: <String, Object?>{
              'hotkeys': <String, Object?>{
                HotkeyWireIds.toggleMic: bindingJson(
                  LogicalKeyboardKey.keyM,
                  modifiers: HotkeyModifierMasks.ctrl,
                ),
                HotkeyWireIds.pushToTalk: bindingJson(LogicalKeyboardKey.space),
                HotkeyWireIds.toggleVoiceMode: bindingJson(
                  LogicalKeyboardKey.f8,
                ),
                HotkeyWireIds.toggleAway: bindingJson(LogicalKeyboardKey.slash),
              },
            },
          );

          final synced = mockChannel.latestSyncedBindingsById()!;
          expect(
            synced[HotkeyWireIds.toggleMic]?['code'],
            nativeHotkeyCode(LogicalKeyboardKey.keyM, operatingSystem: hostOs),
            reason: 'Runtime toggleMic keycode must match host OS ($hostOs)',
          );
          expect(
            synced[HotkeyWireIds.pushToTalk]?['code'],
            nativeHotkeyCode(LogicalKeyboardKey.space, operatingSystem: hostOs),
            reason: 'Runtime pushToTalk keycode must match host OS ($hostOs)',
          );
          expect(
            synced[HotkeyWireIds.toggleVoiceMode]?['code'],
            nativeHotkeyCode(LogicalKeyboardKey.f8, operatingSystem: hostOs),
            reason:
                'Runtime toggleVoiceMode keycode must match host OS ($hostOs)',
          );
          expect(
            synced[HotkeyWireIds.toggleAway]?['code'],
            nativeHotkeyCode(LogicalKeyboardKey.slash, operatingSystem: hostOs),
            reason: 'Runtime toggleAway keycode must match host OS ($hostOs)',
          );

          // Cross-OS native code lookup table sanity check.
          expect(
            nativeHotkeyCode(LogicalKeyboardKey.keyM, operatingSystem: 'macos'),
            0x2E,
          );
          expect(
            nativeHotkeyCode(
              LogicalKeyboardKey.keyM,
              operatingSystem: 'windows',
            ),
            0x4D,
          );
          expect(
            nativeHotkeyCode(LogicalKeyboardKey.keyM, operatingSystem: 'linux'),
            58,
          );
        },
      );
    },
  );

  group('Global/in-app fallback, deduplication, and recording suppression', () {
    testWidgets(
      'globally registered action ignores simultaneous in-app HardwareKeyboard press to prevent double-toggle',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);

        final mockChannel = MockGlobalHotkeyChannel()..install();
        final controller = E2eSessionController(initialMuted: false);
        final (container, _) = await mountE2eApp(
          tester,
          controller: controller,
          seedJson: <String, Object?>{
            'hotkeys': <String, Object?>{
              HotkeyWireIds.toggleMic: bindingJson(
                LogicalKeyboardKey.keyM,
                modifiers: HotkeyModifierMasks.ctrl,
              ),
              HotkeyWireIds.pushToTalk: bindingJson(LogicalKeyboardKey.keyV),
            },
          },
        );

        // Native event fires AND focused window also receives HardwareKeyboard event.
        await mockChannel.sendNativeKeyDown(tester, HotkeyWireIds.toggleMic);
        await sendKeyChord(
          tester,
          modifiers: <LogicalKeyboardKey>[LogicalKeyboardKey.controlLeft],
          key: LogicalKeyboardKey.keyM,
        );

        expect(
          container.read(sessionViewProvider).muted,
          isTrue,
          reason: 'Must toggle only once, not double-toggle back to false',
        );
        expect(controller.setMutedCalls, 1);

        // Same deduplication for push-to-talk hold.
        await mockChannel.sendNativeKeyDown(tester, HotkeyWireIds.pushToTalk);
        await sendPlatformKeyDown(tester, LogicalKeyboardKey.keyV);
        await tester.pump();
        expect(controller.pttPresses, <bool>[true]);

        await mockChannel.sendNativeKeyUp(tester, HotkeyWireIds.pushToTalk);
        await sendPlatformKeyUp(tester, LogicalKeyboardKey.keyV);
        await tester.pump();
        expect(controller.pttPresses, <bool>[true, false]);
      },
    );

    testWidgets(
      'falls back to in-app HardwareKeyboard when global channel returns unsupportedPlatform',
      (tester) async {
        useTestPlatform(TargetPlatform.macOS);
        final mockChannel = MockGlobalHotkeyChannel(
          syncResultBuilder: (id, code, modifiers) => <String, Object?>{
            'ok': false,
            'reason': 'unsupportedPlatform',
            'code': null,
          },
        )..install();

        final controller = E2eSessionController();
        final (container, _) = await mountE2eApp(
          tester,
          controller: controller,
          seedJson: <String, Object?>{
            'hotkeys': <String, Object?>{
              HotkeyWireIds.toggleMic: bindingJson(
                LogicalKeyboardKey.keyM,
                modifiers: HotkeyModifierMasks.ctrl,
              ),
            },
          },
        );

        await sendKeyChord(
          tester,
          modifiers: <LogicalKeyboardKey>[LogicalKeyboardKey.controlLeft],
          key: LogicalKeyboardKey.keyM,
        );
        expect(container.read(sessionViewProvider).muted, isTrue);
        expect(mockChannel.calls, isNotEmpty);
      },
    );

    testWidgets(
      'falls back to in-app HardwareKeyboard when global channel returns conflict or failed',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);

        MockGlobalHotkeyChannel(
          syncResultBuilder: (id, code, modifiers) => <String, Object?>{
            'ok': false,
            'reason': id == HotkeyWireIds.toggleMic ? 'conflict' : 'failed',
            'code': 1409,
          },
        ).install();

        final controller = E2eSessionController();
        final (container, _) = await mountE2eApp(
          tester,
          controller: controller,
          seedJson: <String, Object?>{
            'hotkeys': <String, Object?>{
              HotkeyWireIds.toggleMic: bindingJson(
                LogicalKeyboardKey.keyM,
                modifiers: HotkeyModifierMasks.ctrl,
              ),
              HotkeyWireIds.toggleSpeaker: bindingJson(
                LogicalKeyboardKey.keyD,
                modifiers: HotkeyModifierMasks.alt,
              ),
            },
          },
        );

        await sendKeyChord(
          tester,
          modifiers: <LogicalKeyboardKey>[LogicalKeyboardKey.controlLeft],
          key: LogicalKeyboardKey.keyM,
        );
        await sendKeyChord(
          tester,
          modifiers: <LogicalKeyboardKey>[LogicalKeyboardKey.altLeft],
          key: LogicalKeyboardKey.keyD,
        );

        final view = container.read(sessionViewProvider);
        expect(view.muted, isTrue);
        expect(view.deafened, isTrue);
      },
    );

    testWidgets(
      'falls back to in-app HardwareKeyboard when global channel returns permissionDenied',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);

        MockGlobalHotkeyChannel(
          syncResultBuilder: (id, code, modifiers) => <String, Object?>{
            'ok': false,
            'reason': 'permissionDenied',
            'code': 5,
          },
        ).install();

        final controller = E2eSessionController(initialPttMode: true);
        final (container, _) = await mountE2eApp(
          tester,
          controller: controller,
          seedJson: <String, Object?>{
            'hotkeys': <String, Object?>{
              HotkeyWireIds.toggleAway: bindingJson(
                LogicalKeyboardKey.keyL,
                modifiers: HotkeyModifierMasks.shift,
              ),
              HotkeyWireIds.pushToTalk: bindingJson(LogicalKeyboardKey.keyV),
            },
          },
        );

        await sendKeyChord(
          tester,
          modifiers: <LogicalKeyboardKey>[LogicalKeyboardKey.shiftLeft],
          key: LogicalKeyboardKey.keyL,
        );
        expect(container.read(sessionViewProvider).away, isTrue);

        await sendPlatformKeyDown(tester, LogicalKeyboardKey.keyV);
        await tester.pump();
        expect(controller.pttPresses, <bool>[true]);
        await sendPlatformKeyUp(tester, LogicalKeyboardKey.keyV);
        await tester.pump();
        expect(controller.pttPresses, <bool>[true, false]);
      },
    );

    testWidgets(
      'suppresses both global and in-app triggers while hotkey recorder modal is open',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);

        final mockChannel = MockGlobalHotkeyChannel(
          syncResultBuilder: (id, code, modifiers) =>
              id == HotkeyWireIds.pushToTalk
              ? <String, Object?>{
                  'ok': true,
                  'reason': 'registered',
                  'code': null,
                }
              : <String, Object?>{
                  'ok': false,
                  'reason': 'unsupportedPlatform',
                  'code': null,
                },
        )..install();
        final controller = E2eSessionController(initialPttMode: true);
        final (container, path) = await mountE2eApp(
          tester,
          controller: controller,
          seedJson: <String, Object?>{
            'hotkeys': <String, Object?>{
              HotkeyWireIds.pushToTalk: bindingJson(LogicalKeyboardKey.keyV),
              HotkeyWireIds.toggleMic: bindingJson(
                LogicalKeyboardKey.keyM,
                modifiers: HotkeyModifierMasks.ctrl,
              ),
            },
          },
        );

        await openSettingsFromApp(tester, container);
        await navigateToGeneralSettings(tester);
        await navigateToHotkeysSettings(tester);

        // Hold push-to-talk before opening recorder.
        await mockChannel.sendNativeKeyDown(tester, HotkeyWireIds.pushToTalk);
        await tester.pump();
        expect(controller.pttPresses, <bool>[true]);

        // Opening recorder modal must release held push-to-talk and suppress actions.
        final awayTile = findHotkeyTileOnHotkeysPage(
          tester,
          HotkeyWireIds.toggleAway,
        );
        await tester.ensureVisible(awayTile);
        await tester.tap(awayTile);
        await tester.pumpAndSettle();
        expect(controller.pttPresses, <bool>[true, false]);

        // Both global push-to-talk and in-app fallback toggleMic must be suppressed.
        await mockChannel.sendNativeKeyDown(tester, HotkeyWireIds.pushToTalk);
        await tester.pump();
        expect(controller.pttPresses, <bool>[true, false]);

        await mockChannel.sendNativeKeyDown(tester, HotkeyWireIds.toggleMic);
        await sendKeyChord(
          tester,
          modifiers: <LogicalKeyboardKey>[LogicalKeyboardKey.controlLeft],
          key: LogicalKeyboardKey.keyM,
        );
        expect(container.read(sessionViewProvider).muted, isFalse);
        expect(controller.setMutedCalls, 0);

        await sendPlatformKeyEvent(tester, LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('hotkey-recorder')), findsNothing);

        final disk = await readPreferencesJson(path);
        final hotkeys = disk['hotkeys'] as Map<String, Object?>?;
        expect(hotkeys?.containsKey(HotkeyWireIds.toggleAway), isFalse);

        // After closing the recorder modal, in-app toggleMic resumes normally.
        await sendKeyChord(
          tester,
          modifiers: <LogicalKeyboardKey>[LogicalKeyboardKey.controlLeft],
          key: LogicalKeyboardKey.keyM,
        );
        expect(container.read(sessionViewProvider).muted, isTrue);
        expect(controller.setMutedCalls, 1);
      },
    );

    testWidgets(
      'emits deduplicated NoticeCenter warning on global registration failure',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);

        MockGlobalHotkeyChannel(
          syncResultBuilder: (id, code, modifiers) => <String, Object?>{
            'ok': false,
            'reason': 'conflict',
            'code': -9878,
          },
        ).install();

        final controller = E2eSessionController();
        final (container, _) = await mountE2eApp(
          tester,
          controller: controller,
          seedJson: <String, Object?>{
            'hotkeys': <String, Object?>{
              HotkeyWireIds.toggleMic: bindingJson(LogicalKeyboardKey.keyM),
              HotkeyWireIds.toggleSpeaker: bindingJson(LogicalKeyboardKey.keyD),
            },
          },
        );

        expect(find.byType(BannerHost), findsOneWidget);
        final initialNotices = container.read(noticeCenterProvider);
        expect(
          initialNotices,
          isNotEmpty,
          reason: 'Global registration failure must emit a NoticeCenter notification',
        );
        expect(
          initialNotices.any(
            (n) => n.message == e2eL10nZh.noticeHotkeyInAppOnly,
          ),
          isTrue,
          reason: 'Notice message must describe hotkey status',
        );

        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
        final afterResume = container.read(noticeCenterProvider);
        expect(
          afterResume.map((n) => n.id).toList(),
          equals(initialNotices.map((n) => n.id).toList()),
          reason: 'Resuming with unchanged failure must not re-emit or bump notice IDs',
        );
      },
    );
  });

  group(
    'Platform retry policies, mixed mode, lifecycle, and modifier matching',
    () {
      testWidgets(
        'Linux permissionDenied does not auto-retry on app resume or opening settings',
        (tester) async {
          debugDefaultTargetPlatformOverride = TargetPlatform.linux;
          addTearDown(() => debugDefaultTargetPlatformOverride = null);

          final mockChannel = MockGlobalHotkeyChannel(
            syncResultBuilder: (id, code, modifiers) => <String, Object?>{
              'ok': false,
              'reason': 'permissionDenied',
              'code': 1,
            },
          )..install();

          final controller = E2eSessionController();
          final (container, _) = await mountE2eApp(
            tester,
            controller: controller,
            seedJson: <String, Object?>{
              'hotkeys': <String, Object?>{
                HotkeyWireIds.toggleMic: bindingJson(LogicalKeyboardKey.keyM),
              },
            },
          );
          final initialSyncs = mockChannel.syncBindingsCalls.length;
          expect(initialSyncs, 1);

          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          await tester.pumpAndSettle();
          expect(mockChannel.syncBindingsCalls.length, initialSyncs);

          await openSettingsFromApp(tester, container);
          await navigateToGeneralSettings(tester);
          await navigateToHotkeysSettings(tester);
          expect(mockChannel.syncBindingsCalls.length, initialSyncs);

          // Manual tap on the authorize action triggers explicit retry.
          final authBtn = findHotkeyAuthorizeButton(HotkeyWireIds.toggleMic);
          expect(authBtn, findsOneWidget);
          await tester.tap(authBtn);
          await tester.pumpAndSettle();
          expect(
            mockChannel.syncBindingsCalls.length,
            greaterThan(initialSyncs),
          );
        },
      );

      testWidgets(
        'macOS permissionDenied auto-retries on app resume and registers globally when granted',
        (tester) async {
          debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
          addTearDown(() => debugDefaultTargetPlatformOverride = null);

          var granted = false;
          final mockChannel = MockGlobalHotkeyChannel(
            syncResultBuilder: (id, code, modifiers) => granted
                ? <String, Object?>{
                    'ok': true,
                    'reason': 'registered',
                    'code': null,
                  }
                : <String, Object?>{
                    'ok': false,
                    'reason': 'permissionDenied',
                    'code': 5,
                  },
          )..install();

          final controller = E2eSessionController();
          final (container, _) = await mountE2eApp(
            tester,
            controller: controller,
            seedJson: <String, Object?>{
              'hotkeys': <String, Object?>{
                HotkeyWireIds.toggleMic: bindingJson(LogicalKeyboardKey.keyM),
              },
            },
          );
          final initialSyncs = mockChannel.syncBindingsCalls.length;

          granted = true;
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          await tester.pumpAndSettle();
          expect(
            mockChannel.syncBindingsCalls.length,
            greaterThan(initialSyncs),
          );

          // Now globally registered: native onKeyDown triggers once, in-app is ignored.
          await mockChannel.sendNativeKeyDown(tester, HotkeyWireIds.toggleMic);
          await sendKeyChord(tester, key: LogicalKeyboardKey.keyM);
          expect(container.read(sessionViewProvider).muted, isTrue);
          expect(controller.setMutedCalls, 1);
        },
      );

      testWidgets(
        'mixed registration registers global subset and falls back in-app only for failed actions',
        (tester) async {
          debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
          addTearDown(() => debugDefaultTargetPlatformOverride = null);

          final mockChannel = MockGlobalHotkeyChannel(
            syncResultBuilder: (id, code, modifiers) =>
                id == HotkeyWireIds.toggleMic
                ? <String, Object?>{
                    'ok': true,
                    'reason': 'registered',
                    'code': null,
                  }
                : <String, Object?>{
                    'ok': false,
                    'reason': 'conflict',
                    'code': -9878,
                  },
          )..install();

          final controller = E2eSessionController();
          final (container, _) = await mountE2eApp(
            tester,
            controller: controller,
            seedJson: <String, Object?>{
              'hotkeys': <String, Object?>{
                HotkeyWireIds.toggleMic: bindingJson(
                  LogicalKeyboardKey.keyM,
                  modifiers: HotkeyModifierMasks.ctrl,
                ),
                HotkeyWireIds.toggleSpeaker: bindingJson(
                  LogicalKeyboardKey.keyD,
                  modifiers: HotkeyModifierMasks.ctrl,
                ),
              },
            },
          );

          // Global action: in-app key press does NOT fire it; native callback does.
          await sendKeyChord(
            tester,
            modifiers: <LogicalKeyboardKey>[LogicalKeyboardKey.controlLeft],
            key: LogicalKeyboardKey.keyM,
          );
          expect(container.read(sessionViewProvider).muted, isFalse);

          await mockChannel.sendNativeKeyDown(tester, HotkeyWireIds.toggleMic);
          await tester.pump();
          expect(container.read(sessionViewProvider).muted, isTrue);

          // Fallback action: in-app key press DOES fire it.
          await sendKeyChord(
            tester,
            modifiers: <LogicalKeyboardKey>[LogicalKeyboardKey.controlLeft],
            key: LogicalKeyboardKey.keyD,
          );
          expect(container.read(sessionViewProvider).deafened, isTrue);
        },
      );

      testWidgets(
        'in-app fallback releases held pushToTalk on AppLifecycleState inactive and paused',
        (tester) async {
          debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
          addTearDown(() => debugDefaultTargetPlatformOverride = null);

          MockGlobalHotkeyChannel(
            syncResultBuilder: (id, code, modifiers) => <String, Object?>{
              'ok': false,
              'reason': 'failed',
              'code': 1,
            },
          ).install();

          final controller = E2eSessionController(initialPttMode: true);
          await mountE2eApp(
            tester,
            controller: controller,
            seedJson: <String, Object?>{
              'hotkeys': <String, Object?>{
                HotkeyWireIds.pushToTalk: bindingJson(LogicalKeyboardKey.keyV),
              },
            },
          );

          await sendPlatformKeyDown(tester, LogicalKeyboardKey.keyV);
          await tester.pump();
          expect(controller.pttPresses, <bool>[true]);

          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.inactive,
          );
          await tester.pump();
          expect(controller.pttPresses, <bool>[true, false]);
          await sendPlatformKeyUp(tester, LogicalKeyboardKey.keyV);

          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          await tester.pump();
          await sendPlatformKeyDown(tester, LogicalKeyboardKey.keyV);
          await tester.pump();
          expect(controller.pttPresses, <bool>[true, false, true]);

          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.paused,
          );
          expect(controller.pttPresses, <bool>[true, false, true, false]);
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          await tester.pump();
          await sendPlatformKeyUp(tester, LogicalKeyboardKey.keyV);
        },
      );

      testWidgets(
        'native globally registered pushToTalk stays active on inactive but releases on detached',
        (tester) async {
          debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
          addTearDown(() => debugDefaultTargetPlatformOverride = null);

          final mockChannel = MockGlobalHotkeyChannel()..install();
          final controller = E2eSessionController(initialPttMode: true);
          await mountE2eApp(
            tester,
            controller: controller,
            seedJson: <String, Object?>{
              'hotkeys': <String, Object?>{
                HotkeyWireIds.pushToTalk: bindingJson(LogicalKeyboardKey.keyV),
              },
            },
          );

          await mockChannel.sendNativeKeyDown(tester, HotkeyWireIds.pushToTalk);
          await tester.pump();
          expect(controller.pttPresses, <bool>[true]);

          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.inactive,
          );
          await tester.pump();
          expect(controller.pttPresses, <bool>[true]);

          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.detached,
          );
          expect(controller.pttPresses, <bool>[true, false]);
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          await tester.pump();
        },
      );

      testWidgets(
        'in-app HardwareKeyboard matches exact modifier masks and ignores mismatched modifiers',
        (tester) async {
          useTestPlatform(TargetPlatform.macOS);
          MockGlobalHotkeyChannel(
            syncResultBuilder: (id, code, modifiers) => <String, Object?>{
              'ok': false,
              'reason': 'unsupportedPlatform',
              'code': null,
            },
          ).install();

          final controller = E2eSessionController();
          final (container, _) = await mountE2eApp(
            tester,
            controller: controller,
            seedJson: <String, Object?>{
              'hotkeys': <String, Object?>{
                HotkeyWireIds.toggleMic: bindingJson(
                  LogicalKeyboardKey.keyM,
                  modifiers:
                      HotkeyModifierMasks.ctrl | HotkeyModifierMasks.shift,
                ),
              },
            },
          );

          // Plain M without Ctrl+Shift must NOT trigger.
          await sendKeyChord(tester, key: LogicalKeyboardKey.keyM);
          expect(container.read(sessionViewProvider).muted, isFalse);

          // Ctrl+M without Shift must NOT trigger.
          await sendKeyChord(
            tester,
            modifiers: <LogicalKeyboardKey>[LogicalKeyboardKey.controlLeft],
            key: LogicalKeyboardKey.keyM,
          );
          expect(container.read(sessionViewProvider).muted, isFalse);

          // Exact Ctrl+Shift+M MUST trigger.
          await sendKeyChord(
            tester,
            modifiers: <LogicalKeyboardKey>[
              LogicalKeyboardKey.controlLeft,
              LogicalKeyboardKey.shiftLeft,
            ],
            key: LogicalKeyboardKey.keyM,
          );
          expect(container.read(sessionViewProvider).muted, isTrue);
        },
      );
    },
  );

  group('Five-action runtime execution', () {
    testWidgets(
      'toggleMic shortcut toggles muted state from unmuted to muted and back',
      (tester) async {
        useTestPlatform(TargetPlatform.macOS);
        MockGlobalHotkeyChannel(
          syncResultBuilder: (id, code, modifiers) => <String, Object?>{
            'ok': false,
            'reason': 'unsupportedPlatform',
            'code': null,
          },
        ).install();

        final controller = E2eSessionController(initialMuted: false);
        final (container, _) = await mountE2eApp(
          tester,
          controller: controller,
          seedJson: <String, Object?>{
            'hotkeys': <String, Object?>{
              HotkeyWireIds.toggleMic: bindingJson(
                LogicalKeyboardKey.keyM,
                modifiers: HotkeyModifierMasks.ctrl,
              ),
            },
          },
        );

        await sendKeyChord(
          tester,
          modifiers: <LogicalKeyboardKey>[LogicalKeyboardKey.controlLeft],
          key: LogicalKeyboardKey.keyM,
        );
        expect(container.read(sessionViewProvider).muted, isTrue);

        await sendKeyChord(
          tester,
          modifiers: <LogicalKeyboardKey>[LogicalKeyboardKey.controlLeft],
          key: LogicalKeyboardKey.keyM,
        );
        expect(container.read(sessionViewProvider).muted, isFalse);
      },
    );

    testWidgets(
      'toggleSpeaker shortcut toggles deafened state from undeafened to deafened and back',
      (tester) async {
        useTestPlatform(TargetPlatform.macOS);
        MockGlobalHotkeyChannel(
          syncResultBuilder: (id, code, modifiers) => <String, Object?>{
            'ok': false,
            'reason': 'unsupportedPlatform',
            'code': null,
          },
        ).install();

        final controller = E2eSessionController(initialDeafened: false);
        final (container, _) = await mountE2eApp(
          tester,
          controller: controller,
          seedJson: <String, Object?>{
            'hotkeys': <String, Object?>{
              HotkeyWireIds.toggleSpeaker: bindingJson(
                LogicalKeyboardKey.keyD,
                modifiers: HotkeyModifierMasks.ctrl,
              ),
            },
          },
        );

        await sendKeyChord(
          tester,
          modifiers: <LogicalKeyboardKey>[LogicalKeyboardKey.controlLeft],
          key: LogicalKeyboardKey.keyD,
        );
        expect(container.read(sessionViewProvider).deafened, isTrue);

        await sendKeyChord(
          tester,
          modifiers: <LogicalKeyboardKey>[LogicalKeyboardKey.controlLeft],
          key: LogicalKeyboardKey.keyD,
        );
        expect(container.read(sessionViewProvider).deafened, isFalse);
      },
    );

    testWidgets(
      'pushToTalk shortcut activates on key down and deactivates on key up when connected in pttMode',
      (tester) async {
        useTestPlatform(TargetPlatform.macOS);
        MockGlobalHotkeyChannel(
          syncResultBuilder: (id, code, modifiers) => <String, Object?>{
            'ok': false,
            'reason': 'unsupportedPlatform',
            'code': null,
          },
        ).install();

        final controller = E2eSessionController(
          initialConnected: true,
          initialPttMode: true,
        );
        final (container, _) = await mountE2eApp(
          tester,
          controller: controller,
          seedJson: <String, Object?>{
            'hotkeys': <String, Object?>{
              HotkeyWireIds.pushToTalk: bindingJson(LogicalKeyboardKey.space),
            },
          },
        );

        await sendPlatformKeyDown(tester, LogicalKeyboardKey.space);
        await tester.pump();
        expect(controller.pttPresses, <bool>[true]);
        expect(container.read(sessionViewProvider).selfSpeaking, isTrue);

        await sendPlatformKeyUp(tester, LogicalKeyboardKey.space);
        await tester.pump();
        expect(controller.pttPresses, <bool>[true, false]);
        expect(container.read(sessionViewProvider).selfSpeaking, isFalse);
      },
    );

    testWidgets('toggleAway shortcut toggles away state on and off', (
      tester,
    ) async {
      useTestPlatform(TargetPlatform.macOS);
      MockGlobalHotkeyChannel(
        syncResultBuilder: (id, code, modifiers) => <String, Object?>{
          'ok': false,
          'reason': 'unsupportedPlatform',
          'code': null,
        },
      ).install();

      final controller = E2eSessionController(initialAway: false);
      final (container, _) = await mountE2eApp(
        tester,
        controller: controller,
        seedJson: <String, Object?>{
          'hotkeys': <String, Object?>{
            HotkeyWireIds.toggleAway: bindingJson(
              LogicalKeyboardKey.keyL,
              modifiers: HotkeyModifierMasks.alt,
            ),
          },
        },
      );

      await sendKeyChord(
        tester,
        modifiers: <LogicalKeyboardKey>[LogicalKeyboardKey.altLeft],
        key: LogicalKeyboardKey.keyL,
      );
      expect(container.read(sessionViewProvider).away, isTrue);

      await sendKeyChord(
        tester,
        modifiers: <LogicalKeyboardKey>[LogicalKeyboardKey.altLeft],
        key: LogicalKeyboardKey.keyL,
      );
      expect(container.read(sessionViewProvider).away, isFalse);
    });

    testWidgets(
      'toggleVoiceMode shortcut toggles session pttMode between free-speak and push-to-talk',
      (tester) async {
        useTestPlatform(TargetPlatform.macOS);
        MockGlobalHotkeyChannel(
          syncResultBuilder: (id, code, modifiers) => <String, Object?>{
            'ok': false,
            'reason': 'unsupportedPlatform',
            'code': null,
          },
        ).install();

        final controller = E2eSessionController(initialPttMode: false);
        final (container, _) = await mountE2eApp(
          tester,
          controller: controller,
          seedJson: <String, Object?>{
            'hotkeys': <String, Object?>{
              HotkeyWireIds.toggleVoiceMode: bindingJson(LogicalKeyboardKey.f8),
            },
          },
        );

        await sendKeyChord(tester, key: LogicalKeyboardKey.f8);
        expect(container.read(sessionViewProvider).pttMode, isTrue);

        await sendKeyChord(tester, key: LogicalKeyboardKey.f8);
        expect(container.read(sessionViewProvider).pttMode, isFalse);
      },
    );
  });

  group(
    'Action execution guards, mode transitions, and repeat suppression',
    () {
      testWidgets(
        'pushToTalk shortcut does not activate when disconnected or in free-speak mode',
        (tester) async {
          debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
          addTearDown(() => debugDefaultTargetPlatformOverride = null);

          final mockChannel = MockGlobalHotkeyChannel()..install();
          final controller = E2eSessionController(
            initialConnected: false,
            initialPttMode: true,
          );
          await mountE2eApp(
            tester,
            controller: controller,
            seedJson: <String, Object?>{
              'hotkeys': <String, Object?>{
                HotkeyWireIds.pushToTalk: bindingJson(LogicalKeyboardKey.keyV),
              },
            },
          );

          await mockChannel.sendNativeKeyDown(tester, HotkeyWireIds.pushToTalk);
          await tester.pump();
          expect(controller.pttPresses, isEmpty);
          expect(controller.rawPttActiveCalls, isEmpty);
          expect(controller.setPttActiveCalls, 0);

          controller.setConnected(true);
          await controller.setPttMode(false);
          await tester.pump();
          await sendKeyChord(tester, key: LogicalKeyboardKey.keyV);
          expect(controller.pttPresses, isEmpty);
          expect(controller.rawPttActiveCalls, isEmpty);
          expect(controller.setPttActiveCalls, 0);
        },
      );

      testWidgets(
        'switching from pttMode to free-speak via toggleVoiceMode while push-to-talk is held releases push-to-talk',
        (tester) async {
          debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
          addTearDown(() => debugDefaultTargetPlatformOverride = null);

          final mockChannel = MockGlobalHotkeyChannel()..install();
          final controller = E2eSessionController(initialPttMode: true);
          final (container, _) = await mountE2eApp(
            tester,
            controller: controller,
            seedJson: <String, Object?>{
              'hotkeys': <String, Object?>{
                HotkeyWireIds.pushToTalk: bindingJson(LogicalKeyboardKey.keyV),
                HotkeyWireIds.toggleVoiceMode: bindingJson(
                  LogicalKeyboardKey.f8,
                ),
              },
            },
          );

          await mockChannel.sendNativeKeyDown(tester, HotkeyWireIds.pushToTalk);
          await tester.pump();
          expect(controller.pttPresses, <bool>[true]);

          await mockChannel.sendNativeKeyDown(
            tester,
            HotkeyWireIds.toggleVoiceMode,
          );
          await tester.pump();
          expect(container.read(sessionViewProvider).pttMode, isFalse);
          expect(controller.pttPresses, <bool>[true, false]);
        },
      );

      testWidgets(
        'key repeat KeyRepeatEvent for toggle actions or pushToTalk does not re-trigger action',
        (tester) async {
          useTestPlatform(TargetPlatform.macOS);
          MockGlobalHotkeyChannel(
            syncResultBuilder: (id, code, modifiers) => <String, Object?>{
              'ok': false,
              'reason': 'unsupportedPlatform',
              'code': null,
            },
          ).install();

          final controller = E2eSessionController(initialPttMode: true);
          final (container, _) = await mountE2eApp(
            tester,
            controller: controller,
            seedJson: <String, Object?>{
              'hotkeys': <String, Object?>{
                HotkeyWireIds.toggleMic: bindingJson(LogicalKeyboardKey.keyM),
                HotkeyWireIds.pushToTalk: bindingJson(LogicalKeyboardKey.keyV),
              },
            },
          );

          await sendPlatformKeyDown(tester, LogicalKeyboardKey.keyM);
          await sendPlatformKeyRepeat(tester, LogicalKeyboardKey.keyM);
          await sendPlatformKeyRepeat(tester, LogicalKeyboardKey.keyM);
          await sendPlatformKeyUp(tester, LogicalKeyboardKey.keyM);
          await tester.pump();

          expect(container.read(sessionViewProvider).muted, isTrue);
          expect(controller.setMutedCalls, 1);

          await sendPlatformKeyDown(tester, LogicalKeyboardKey.keyV);
          await sendPlatformKeyRepeat(tester, LogicalKeyboardKey.keyV);
          await sendPlatformKeyUp(tester, LogicalKeyboardKey.keyV);
          await tester.pump();
          expect(controller.pttPresses, <bool>[true, false]);
        },
      );

      testWidgets(
        'toggleMic, toggleSpeaker, toggleAway, and toggleVoiceMode remain responsive across mode transitions',
        (tester) async {
          debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
          addTearDown(() => debugDefaultTargetPlatformOverride = null);

          final mockChannel = MockGlobalHotkeyChannel()..install();
          final controller = E2eSessionController(initialPttMode: false);
          final (container, _) = await mountE2eApp(
            tester,
            controller: controller,
            seedJson: <String, Object?>{
              'hotkeys': <String, Object?>{
                HotkeyWireIds.toggleMic: bindingJson(LogicalKeyboardKey.keyM),
                HotkeyWireIds.toggleSpeaker: bindingJson(
                  LogicalKeyboardKey.keyD,
                ),
                HotkeyWireIds.toggleAway: bindingJson(LogicalKeyboardKey.keyL),
                HotkeyWireIds.toggleVoiceMode: bindingJson(
                  LogicalKeyboardKey.f8,
                ),
              },
            },
          );

          await mockChannel.sendNativeKeyDown(
            tester,
            HotkeyWireIds.toggleVoiceMode,
          );
          await mockChannel.sendNativeKeyDown(tester, HotkeyWireIds.toggleMic);
          await mockChannel.sendNativeKeyDown(
            tester,
            HotkeyWireIds.toggleSpeaker,
          );
          await mockChannel.sendNativeKeyDown(tester, HotkeyWireIds.toggleAway);
          await tester.pump();

          final view = container.read(sessionViewProvider);
          expect(view.pttMode, isTrue);
          expect(view.muted, isTrue);
          expect(view.deafened, isTrue);
          expect(view.away, isTrue);
        },
      );

      testWidgets(
        'disconnecting while pushToTalk is held immediately releases push-to-talk transmission',
        (tester) async {
          debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
          addTearDown(() => debugDefaultTargetPlatformOverride = null);

          final mockChannel = MockGlobalHotkeyChannel()..install();
          final controller = E2eSessionController(
            initialConnected: true,
            initialPttMode: true,
          );
          await mountE2eApp(
            tester,
            controller: controller,
            seedJson: <String, Object?>{
              'hotkeys': <String, Object?>{
                HotkeyWireIds.pushToTalk: bindingJson(LogicalKeyboardKey.keyV),
              },
            },
          );

          await mockChannel.sendNativeKeyDown(tester, HotkeyWireIds.pushToTalk);
          await tester.pump();
          expect(controller.pttPresses, <bool>[true]);

          controller.setConnected(false);
          await tester.pump();
          expect(controller.pttPresses, <bool>[true, false]);
        },
      );
    },
  );

  group('Cross-feature integration tests', () {
    testWidgets(
      'persisted modifier chords from disk JSON sync with exact bitmasks to native channel on startup',
      (tester) async {
        useTestPlatform(TargetPlatform.macOS);
        final mockChannel = MockGlobalHotkeyChannel()..install();
        final controller = E2eSessionController();
        await mountE2eApp(
          tester,
          controller: controller,
          seedJson: <String, Object?>{
            'hotkeys': <String, Object?>{
              HotkeyWireIds.toggleMic: bindingJson(
                LogicalKeyboardKey.keyM,
                modifiers: HotkeyModifierMasks.ctrl | HotkeyModifierMasks.alt,
              ),
              HotkeyWireIds.toggleVoiceMode: bindingJson(
                LogicalKeyboardKey.f10,
                modifiers: HotkeyModifierMasks.shift,
              ),
            },
          },
        );

        final synced = mockChannel.latestSyncedBindingsById()!;
        expect(
          synced[HotkeyWireIds.toggleMic]?['modifiers'],
          HotkeyModifierMasks.ctrl | HotkeyModifierMasks.alt,
        );
        expect(
          synced[HotkeyWireIds.toggleMic]?['code'],
          nativeHotkeyCode(LogicalKeyboardKey.keyM, operatingSystem: 'macos'),
        );
        expect(
          synced[HotkeyWireIds.toggleVoiceMode]?['modifiers'],
          HotkeyModifierMasks.shift,
        );
      },
    );

    testWidgets(
      'binding Ctrl+Shift+M in Level 3 Hotkeys persists to disk and survives full app restart',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);

        MockGlobalHotkeyChannel().install();
        final controller1 = E2eSessionController();
        final (container1, path) = await mountE2eApp(
          tester,
          controller: controller1,
        );

        await openSettingsFromApp(tester, container1);
        await navigateToGeneralSettings(tester);
        await navigateToHotkeysSettings(tester);
        await bindHotkeyViaModal(
          tester,
          findHotkeyTileOnHotkeysPage(tester, HotkeyWireIds.toggleMic),
          modifiers: <LogicalKeyboardKey>[
            LogicalKeyboardKey.controlLeft,
            LogicalKeyboardKey.shiftLeft,
          ],
          key: LogicalKeyboardKey.keyM,
        );

        final savedJson = await readPreferencesJson(path);
        final savedHotkeys = savedJson['hotkeys'] as Map<String, Object?>?;
        expect(
          (savedHotkeys?[HotkeyWireIds.toggleMic] as Map?)?['modifiers'],
          HotkeyModifierMasks.ctrl | HotkeyModifierMasks.shift,
        );
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();

        // Simulate second launch from the persisted disk JSON.
        final controller2 = E2eSessionController();
        final (container2, _) = await mountE2eApp(
          tester,
          controller: controller2,
          seedJson: savedJson,
        );
        await openSettingsFromApp(tester, container2);
        await navigateToGeneralSettings(tester);
        await navigateToHotkeysSettings(tester);
        final tile = readTile(
          tester,
          findHotkeyTileOnHotkeysPage(tester, HotkeyWireIds.toggleMic),
        );
        final subtitle = tile.subtitle ?? '';
        final lower = subtitle.toLowerCase();
        expect(subtitle, contains('M'));
        expect(
          lower.contains('ctrl') || subtitle.contains('⌃'),
          isTrue,
          reason: 'Restarted tile subtitle must display Ctrl modifier',
        );
        expect(
          lower.contains('shift') || subtitle.contains('⇧'),
          isTrue,
          reason: 'Restarted tile subtitle must display Shift modifier',
        );
      },
    );

    testWidgets(
      'rapid sequential native onKeyDown triggers for toggleMic, toggleSpeaker, and toggleAway update SessionView accurately',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);

        final mockChannel = MockGlobalHotkeyChannel()..install();
        final controller = E2eSessionController();
        final (container, _) = await mountE2eApp(
          tester,
          controller: controller,
          seedJson: <String, Object?>{
            'hotkeys': <String, Object?>{
              HotkeyWireIds.toggleMic: bindingJson(LogicalKeyboardKey.keyM),
              HotkeyWireIds.toggleSpeaker: bindingJson(LogicalKeyboardKey.keyD),
              HotkeyWireIds.toggleAway: bindingJson(LogicalKeyboardKey.keyL),
            },
          },
        );

        await mockChannel.sendNativeKeyDown(tester, HotkeyWireIds.toggleMic);
        await mockChannel.sendNativeKeyDown(
          tester,
          HotkeyWireIds.toggleSpeaker,
        );
        await mockChannel.sendNativeKeyDown(tester, HotkeyWireIds.toggleAway);
        await mockChannel.sendNativeKeyDown(tester, HotkeyWireIds.toggleMic);
        await tester.pump();

        final view = container.read(sessionViewProvider);
        expect(view.muted, isFalse);
        expect(view.deafened, isTrue);
        expect(view.away, isTrue);
      },
    );

    testWidgets(
      'switching Voice mode via toggleVoiceMode updates Voice settings linked row immediately',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);

        final mockChannel = MockGlobalHotkeyChannel()..install();
        final controller = E2eSessionController(initialPttMode: true);
        final (container, _) = await mountE2eApp(
          tester,
          controller: controller,
          seedJson: <String, Object?>{
            'hotkeys': <String, Object?>{
              HotkeyWireIds.pushToTalk: bindingJson(LogicalKeyboardKey.keyV),
              HotkeyWireIds.toggleMic: bindingJson(
                LogicalKeyboardKey.keyM,
                modifiers: HotkeyModifierMasks.ctrl,
              ),
              HotkeyWireIds.toggleVoiceMode: bindingJson(LogicalKeyboardKey.f8),
            },
          },
        );

        await openSettingsFromApp(tester, container);
        await navigateToGeneralSettings(tester);
        await navigateToVoiceSettings(tester);
        expect(
          find.byKey(const ValueKey('settings-hotkey-pushToTalk')),
          findsOneWidget,
        );

        await mockChannel.sendNativeKeyDown(
          tester,
          HotkeyWireIds.toggleVoiceMode,
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('settings-hotkey-toggleMic')),
          findsOneWidget,
        );
        expect(
          readTile(
            tester,
            find.byKey(const ValueKey('settings-hotkey-toggleMic')),
          ).subtitle,
          contains('M'),
        );
      },
    );

    testWidgets(
      'recording hotkey via Level 3 Hotkeys suppresses held push-to-talk and restores runtime trigger on modal close',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);

        final mockChannel = MockGlobalHotkeyChannel()..install();
        final controller = E2eSessionController(initialPttMode: true);
        final (container, _) = await mountE2eApp(
          tester,
          controller: controller,
          seedJson: <String, Object?>{
            'hotkeys': <String, Object?>{
              HotkeyWireIds.pushToTalk: bindingJson(LogicalKeyboardKey.keyV),
            },
          },
        );

        await openSettingsFromApp(tester, container);
        await navigateToGeneralSettings(tester);
        await navigateToHotkeysSettings(tester);

        await mockChannel.sendNativeKeyDown(tester, HotkeyWireIds.pushToTalk);
        await tester.pump();
        expect(controller.pttPresses, <bool>[true]);

        await bindHotkeyViaModal(
          tester,
          findHotkeyTileOnHotkeysPage(tester, HotkeyWireIds.toggleMic),
          key: LogicalKeyboardKey.keyM,
        );
        expect(controller.pttPresses, <bool>[true, false]);

        await mockChannel.sendNativeKeyDown(tester, HotkeyWireIds.toggleMic);
        await tester.pump();
        expect(container.read(sessionViewProvider).muted, isTrue);
      },
    );

    testWidgets(
      'legacy pttHotkey migration populates pushToTalk on Level 3 Voice while toggleMic remains independent',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);

        MockGlobalHotkeyChannel().install();
        final controller = E2eSessionController(initialPttMode: true);
        final (container, _) = await mountE2eApp(
          tester,
          controller: controller,
          seedJson: <String, Object?>{
            'pttHotkey': LogicalKeyboardKey.keyV.keyId,
          },
        );

        await openSettingsFromApp(tester, container);
        await navigateToGeneralSettings(tester);
        await navigateToVoiceSettings(tester);
        expect(
          readTile(
            tester,
            find.byKey(const ValueKey('settings-hotkey-pushToTalk')),
          ).subtitle,
          contains('V'),
        );

        await tester.tap(find.byKey(const ValueKey('settings-voice-ptt-mode')));
        await tester.pumpAndSettle();
        expect(
          readTile(
            tester,
            find.byKey(const ValueKey('settings-hotkey-toggleMic')),
          ).subtitle,
          contains(e2eL10nZh.settingsPttHotkeyNone),
        );
      },
    );

    testWidgets(
      'mixed global and in-app fallback dispatches modifier combo globally and single key in-app without conflict',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);

        final mockChannel = MockGlobalHotkeyChannel(
          syncResultBuilder: (id, code, modifiers) => modifiers != 0
              ? <String, Object?>{
                  'ok': true,
                  'reason': 'registered',
                  'code': null,
                }
              : <String, Object?>{
                  'ok': false,
                  'reason': 'conflict',
                  'code': 1409,
                },
        )..install();

        final controller = E2eSessionController(initialPttMode: true);
        final (container, _) = await mountE2eApp(
          tester,
          controller: controller,
          seedJson: <String, Object?>{
            'hotkeys': <String, Object?>{
              HotkeyWireIds.toggleMic: bindingJson(
                LogicalKeyboardKey.keyM,
                modifiers: HotkeyModifierMasks.ctrl,
              ),
              HotkeyWireIds.pushToTalk: bindingJson(LogicalKeyboardKey.space),
            },
          },
        );

        await mockChannel.sendNativeKeyDown(tester, HotkeyWireIds.toggleMic);
        await sendPlatformKeyDown(tester, LogicalKeyboardKey.space);
        await tester.pump();
        expect(container.read(sessionViewProvider).muted, isTrue);
        expect(controller.pttPresses, <bool>[true]);

        await sendPlatformKeyUp(tester, LogicalKeyboardKey.space);
        await tester.pump();
        expect(controller.pttPresses, <bool>[true, false]);
      },
    );

    testWidgets(
      'macOS permission recovery from Level 3 Hotkeys authorize button upgrades in-app fallback to global',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);

        var granted = false;
        final mockChannel = MockGlobalHotkeyChannel(
          syncResultBuilder: (id, code, modifiers) => granted
              ? <String, Object?>{
                  'ok': true,
                  'reason': 'registered',
                  'code': null,
                }
              : <String, Object?>{
                  'ok': false,
                  'reason': 'permissionDenied',
                  'code': 5,
                },
        )..install();

        final controller = E2eSessionController();
        final (container, _) = await mountE2eApp(
          tester,
          controller: controller,
          seedJson: <String, Object?>{
            'hotkeys': <String, Object?>{
              HotkeyWireIds.toggleMic: bindingJson(LogicalKeyboardKey.keyM),
            },
          },
        );

        // Initially falls back to in-app.
        await sendKeyChord(tester, key: LogicalKeyboardKey.keyM);
        expect(container.read(sessionViewProvider).muted, isTrue);

        await openSettingsFromApp(tester, container);
        await navigateToGeneralSettings(tester);
        await navigateToHotkeysSettings(tester);
        granted = true;
        mockChannel.requestPermissionResult = true;
        await tester.tap(findHotkeyAuthorizeButton(HotkeyWireIds.toggleMic));
        await tester.pumpAndSettle();

        // After authorization, in-app press is ignored because global owns it.
        await sendKeyChord(tester, key: LogicalKeyboardKey.keyM);
        expect(container.read(sessionViewProvider).muted, isTrue);
        expect(controller.setMutedCalls, 1);

        await mockChannel.sendNativeKeyDown(tester, HotkeyWireIds.toggleMic);
        await tester.pump();
        expect(container.read(sessionViewProvider).muted, isFalse);
      },
    );

    testWidgets(
      'clearing an active hotkey in settings unregisters native binding and stops in-app trigger',
      (tester) async {
        useTestPlatform(TargetPlatform.macOS);
        MockGlobalHotkeyChannel(
          syncResultBuilder: (id, code, modifiers) => <String, Object?>{
            'ok': false,
            'reason': 'unsupportedPlatform',
            'code': null,
          },
        ).install();

        final controller = E2eSessionController();
        final (container, path) = await mountE2eApp(
          tester,
          controller: controller,
          seedJson: <String, Object?>{
            'hotkeys': <String, Object?>{
              HotkeyWireIds.toggleAway: bindingJson(LogicalKeyboardKey.keyL),
            },
          },
        );

        await openSettingsFromApp(tester, container);
        await navigateToGeneralSettings(tester);
        await navigateToHotkeysSettings(tester);
        await clearHotkeyViaModal(
          tester,
          findHotkeyTileOnHotkeysPage(tester, HotkeyWireIds.toggleAway),
        );

        await sendKeyChord(tester, key: LogicalKeyboardKey.keyL);
        expect(container.read(sessionViewProvider).away, isFalse);
        final disk = await readPreferencesJson(path);
        expect(
          (disk['hotkeys'] as Map).containsKey(HotkeyWireIds.toggleAway),
          isFalse,
        );
      },
    );
  });

  group('End-to-end user scenarios', () {
    testWidgets(
      'Scenario 1: desktop user opens Settings -> General -> Hotkeys, binds all five actions, hits and resolves conflict, clears and rebinds, and persists across restart',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);

        MockGlobalHotkeyChannel().install();
        final controller = E2eSessionController();
        final (container, path) = await mountE2eApp(
          tester,
          controller: controller,
        );

        await openSettingsFromApp(tester, container);
        await navigateToGeneralSettings(tester);
        await navigateToHotkeysSettings(tester);

        await bindHotkeyViaModal(
          tester,
          findHotkeyTileOnHotkeysPage(tester, HotkeyWireIds.toggleMic),
          modifiers: <LogicalKeyboardKey>[LogicalKeyboardKey.controlLeft],
          key: LogicalKeyboardKey.keyM,
        );
        await bindHotkeyViaModal(
          tester,
          findHotkeyTileOnHotkeysPage(tester, HotkeyWireIds.toggleSpeaker),
          modifiers: <LogicalKeyboardKey>[
            LogicalKeyboardKey.controlLeft,
            LogicalKeyboardKey.shiftLeft,
          ],
          key: LogicalKeyboardKey.keyD,
        );
        await bindHotkeyViaModal(
          tester,
          findHotkeyTileOnHotkeysPage(tester, HotkeyWireIds.pushToTalk),
          key: LogicalKeyboardKey.space,
        );
        await bindHotkeyViaModal(
          tester,
          findHotkeyTileOnHotkeysPage(tester, HotkeyWireIds.toggleAway),
          modifiers: <LogicalKeyboardKey>[LogicalKeyboardKey.altLeft],
          key: LogicalKeyboardKey.keyL,
        );

        // Attempt conflicting Ctrl+M on toggleVoiceMode -> must reject, then bind Meta+V.
        final modeTile = findHotkeyTileOnHotkeysPage(
          tester,
          HotkeyWireIds.toggleVoiceMode,
        );
        await tester.ensureVisible(modeTile);
        await tester.tap(modeTile);
        await tester.pumpAndSettle();
        final baselineTexts = snapshotRecorderModalTexts(tester);
        await sendKeyChord(
          tester,
          modifiers: <LogicalKeyboardKey>[LogicalKeyboardKey.controlLeft],
          key: LogicalKeyboardKey.keyM,
        );
        expect(find.byKey(const ValueKey('hotkey-recorder')), findsOneWidget);
        expectRecorderErrorFeedback(
          tester,
          baselineTexts: baselineTexts,
          reason: 'Scenario 1 conflicting Ctrl+M must render error feedback in modal',
        );
        await sendKeyChord(
          tester,
          modifiers: <LogicalKeyboardKey>[LogicalKeyboardKey.metaLeft],
          key: LogicalKeyboardKey.keyV,
        );
        expect(find.byKey(const ValueKey('hotkey-recorder')), findsNothing);

        // Clear toggleAway and rebind to F9.
        final awayTile = findHotkeyTileOnHotkeysPage(
          tester,
          HotkeyWireIds.toggleAway,
        );
        await clearHotkeyViaModal(tester, awayTile);
        await bindHotkeyViaModal(tester, awayTile, key: LogicalKeyboardKey.f9);

        final persisted = await readPreferencesJson(path);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();

        // Simulate restart with persisted JSON.
        final restartedController = E2eSessionController();
        final (restartedContainer, _) = await mountE2eApp(
          tester,
          controller: restartedController,
          seedJson: persisted,
        );
        await openSettingsFromApp(tester, restartedContainer);
        await navigateToGeneralSettings(tester);
        await navigateToHotkeysSettings(tester);
        expect(
          readTile(
            tester,
            findHotkeyTileOnHotkeysPage(tester, HotkeyWireIds.toggleAway),
          ).subtitle,
          contains('F9'),
        );
      },
    );

    testWidgets(
      'Scenario 2: desktop user with full global permission triggers all five actions via native channel without double-toggling',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);

        final mockChannel = MockGlobalHotkeyChannel()..install();
        final controller = E2eSessionController(initialPttMode: true);
        final (container, _) = await mountE2eApp(
          tester,
          controller: controller,
          seedJson: <String, Object?>{
            'hotkeys': <String, Object?>{
              HotkeyWireIds.toggleMic: bindingJson(
                LogicalKeyboardKey.keyM,
                modifiers: HotkeyModifierMasks.ctrl,
              ),
              HotkeyWireIds.toggleSpeaker: bindingJson(
                LogicalKeyboardKey.keyD,
                modifiers: HotkeyModifierMasks.ctrl,
              ),
              HotkeyWireIds.pushToTalk: bindingJson(LogicalKeyboardKey.keyV),
              HotkeyWireIds.toggleAway: bindingJson(
                LogicalKeyboardKey.keyL,
                modifiers: HotkeyModifierMasks.alt,
              ),
              HotkeyWireIds.toggleVoiceMode: bindingJson(LogicalKeyboardKey.f8),
            },
          },
        );

        await mockChannel.sendNativeKeyDown(tester, HotkeyWireIds.toggleMic);
        await sendKeyChord(
          tester,
          modifiers: <LogicalKeyboardKey>[LogicalKeyboardKey.controlLeft],
          key: LogicalKeyboardKey.keyM,
        );
        await mockChannel.sendNativeKeyDown(
          tester,
          HotkeyWireIds.toggleSpeaker,
        );
        await mockChannel.sendNativeKeyDown(tester, HotkeyWireIds.toggleAway);
        await mockChannel.sendNativeKeyDown(tester, HotkeyWireIds.pushToTalk);
        await tester.pump();
        expect(controller.pttPresses, <bool>[true]);

        await mockChannel.sendNativeKeyUp(tester, HotkeyWireIds.pushToTalk);
        await mockChannel.sendNativeKeyDown(
          tester,
          HotkeyWireIds.toggleVoiceMode,
        );
        await tester.pump();

        final view = container.read(sessionViewProvider);
        expect(view.muted, isTrue);
        expect(view.deafened, isTrue);
        expect(view.away, isTrue);
        expect(view.pttMode, isFalse);
        expect(controller.pttPresses, <bool>[true, false]);
      },
    );

    testWidgets(
      'Scenario 3: desktop user on Wayland or denied permission falls back to in-app keyboard with Linux no-auto-retry and manual authorize flow',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.linux;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);

        var granted = false;
        final mockChannel = MockGlobalHotkeyChannel(
          syncResultBuilder: (id, code, modifiers) => granted
              ? <String, Object?>{
                  'ok': true,
                  'reason': 'registered',
                  'code': null,
                }
              : <String, Object?>{
                  'ok': false,
                  'reason': 'permissionDenied',
                  'code': 1,
                },
        )..install();

        final controller = E2eSessionController(initialPttMode: true);
        final (container, _) = await mountE2eApp(
          tester,
          controller: controller,
          seedJson: <String, Object?>{
            'hotkeys': <String, Object?>{
              HotkeyWireIds.toggleMic: bindingJson(
                LogicalKeyboardKey.keyM,
                modifiers: HotkeyModifierMasks.ctrl,
              ),
              HotkeyWireIds.pushToTalk: bindingJson(LogicalKeyboardKey.keyV),
            },
          },
        );
        final initialSyncs = mockChannel.syncBindingsCalls.length;

        // In-app fallback works immediately while denied.
        await sendKeyChord(
          tester,
          modifiers: <LogicalKeyboardKey>[LogicalKeyboardKey.controlLeft],
          key: LogicalKeyboardKey.keyM,
        );
        expect(container.read(sessionViewProvider).muted, isTrue);

        // Resuming or opening Settings must NOT auto-retry on Linux.
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
        await openSettingsFromApp(tester, container);
        await navigateToGeneralSettings(tester);
        await navigateToHotkeysSettings(tester);
        expect(mockChannel.syncBindingsCalls.length, initialSyncs);

        // User grants via manual button tap.
        granted = true;
        await tester.tap(findHotkeyAuthorizeButton(HotkeyWireIds.toggleMic));
        await tester.pumpAndSettle();
        expect(mockChannel.syncBindingsCalls.length, greaterThan(initialSyncs));
        expect(
          findHotkeyAuthorizeButton(HotkeyWireIds.toggleMic),
          findsNothing,
        );
      },
    );

    testWidgets(
      'Scenario 4: user toggles push-to-talk and Free-speak via shortcut and Voice page switch, verifying linked row updates and held push-to-talk release',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);

        final mockChannel = MockGlobalHotkeyChannel()..install();
        final controller = E2eSessionController(initialPttMode: true);
        final (container, _) = await mountE2eApp(
          tester,
          controller: controller,
          seedJson: <String, Object?>{
            'hotkeys': <String, Object?>{
              HotkeyWireIds.pushToTalk: bindingJson(LogicalKeyboardKey.keyV),
              HotkeyWireIds.toggleMic: bindingJson(
                LogicalKeyboardKey.keyM,
                modifiers: HotkeyModifierMasks.ctrl,
              ),
              HotkeyWireIds.toggleVoiceMode: bindingJson(LogicalKeyboardKey.f8),
            },
          },
        );

        await openSettingsFromApp(tester, container);
        await navigateToGeneralSettings(tester);
        await navigateToVoiceSettings(tester);
        expect(
          readTile(
            tester,
            find.byKey(const ValueKey('settings-hotkey-pushToTalk')),
          ).subtitle,
          contains('V'),
        );

        // Hold push-to-talk then switch mode via shortcut -> push-to-talk releases and Voice row switches.
        await mockChannel.sendNativeKeyDown(tester, HotkeyWireIds.pushToTalk);
        await mockChannel.sendNativeKeyDown(
          tester,
          HotkeyWireIds.toggleVoiceMode,
        );
        await tester.pumpAndSettle();
        expect(controller.pttPresses, <bool>[true, false]);
        expect(
          readTile(
            tester,
            find.byKey(const ValueKey('settings-hotkey-toggleMic')),
          ).subtitle,
          contains('M'),
        );

        // Switch back via Voice page switch.
        await tester.tap(find.byKey(const ValueKey('settings-voice-ptt-mode')));
        await tester.pumpAndSettle();
        expect(container.read(sessionViewProvider).pttMode, isTrue);
        expect(
          find.byKey(const ValueKey('settings-hotkey-pushToTalk')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'Scenario 5: partial global failure with one conflicted action and four registered actions operates seamlessly in mixed mode',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);

        final mockChannel = MockGlobalHotkeyChannel(
          syncResultBuilder: (id, code, modifiers) =>
              id == HotkeyWireIds.toggleAway
              ? <String, Object?>{
                  'ok': false,
                  'reason': 'conflict',
                  'code': 1409,
                }
              : <String, Object?>{
                  'ok': true,
                  'reason': 'registered',
                  'code': null,
                },
        )..install();

        final controller = E2eSessionController(initialPttMode: true);
        final (container, _) = await mountE2eApp(
          tester,
          controller: controller,
          seedJson: <String, Object?>{
            'hotkeys': <String, Object?>{
              HotkeyWireIds.toggleMic: bindingJson(
                LogicalKeyboardKey.keyM,
                modifiers: HotkeyModifierMasks.ctrl,
              ),
              HotkeyWireIds.toggleSpeaker: bindingJson(
                LogicalKeyboardKey.keyD,
                modifiers: HotkeyModifierMasks.ctrl,
              ),
              HotkeyWireIds.pushToTalk: bindingJson(LogicalKeyboardKey.keyV),
              HotkeyWireIds.toggleAway: bindingJson(
                LogicalKeyboardKey.keyL,
                modifiers: HotkeyModifierMasks.alt,
              ),
              HotkeyWireIds.toggleVoiceMode: bindingJson(LogicalKeyboardKey.f8),
            },
          },
        );

        // Global actions work via native channel.
        await mockChannel.sendNativeKeyDown(tester, HotkeyWireIds.toggleMic);
        await mockChannel.sendNativeKeyDown(
          tester,
          HotkeyWireIds.toggleSpeaker,
        );
        // Conflicted action works via in-app keyboard.
        await sendKeyChord(
          tester,
          modifiers: <LogicalKeyboardKey>[LogicalKeyboardKey.altLeft],
          key: LogicalKeyboardKey.keyL,
        );

        final view = container.read(sessionViewProvider);
        expect(view.muted, isTrue);
        expect(view.deafened, isTrue);
        expect(view.away, isTrue);

        // Level 3 Hotkeys shows in-app-only only on the conflicted row.
        await openSettingsFromApp(tester, container);
        await navigateToGeneralSettings(tester);
        await navigateToHotkeysSettings(tester);
        expect(
          readTile(
            tester,
            findHotkeyTileOnHotkeysPage(tester, HotkeyWireIds.toggleAway),
          ).subtitle,
          contains(e2eL10nZh.settingsPttHotkeyInAppOnly),
        );
        expect(
          readTile(
            tester,
            findHotkeyTileOnHotkeysPage(tester, HotkeyWireIds.toggleMic),
          ).subtitle,
          isNot(contains(e2eL10nZh.settingsPttHotkeyInAppOnly)),
        );
      },
    );

    testWidgets(
      'Scenario 6: legacy user upgrading with existing pttHotkey retains push-to-talk in Voice and Hotkeys pages and adds toggle shortcuts',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);

        final mockChannel = MockGlobalHotkeyChannel()..install();
        final controller = E2eSessionController(initialPttMode: true);
        final (container, path) = await mountE2eApp(
          tester,
          controller: controller,
          seedJson: <String, Object?>{
            'pttHotkey': LogicalKeyboardKey.keyV.keyId,
          },
        );

        await openSettingsFromApp(tester, container);
        await navigateToGeneralSettings(tester);
        await navigateToVoiceSettings(tester);
        expect(
          readTile(
            tester,
            find.byKey(const ValueKey('settings-hotkey-pushToTalk')),
          ).subtitle,
          contains('V'),
        );

        await sendPlatformKeyEvent(tester, LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        await navigateToHotkeysSettings(tester);
        expect(
          readTile(
            tester,
            findHotkeyTileOnHotkeysPage(tester, HotkeyWireIds.pushToTalk),
          ).subtitle,
          contains('V'),
        );

        await bindHotkeyViaModal(
          tester,
          findHotkeyTileOnHotkeysPage(tester, HotkeyWireIds.toggleMic),
          modifiers: <LogicalKeyboardKey>[LogicalKeyboardKey.controlLeft],
          key: LogicalKeyboardKey.keyM,
        );

        final disk = await readPreferencesJson(path);
        final hotkeys = disk['hotkeys'] as Map<String, Object?>;
        expect(
          hotkeys[HotkeyWireIds.pushToTalk],
          equals(bindingJson(LogicalKeyboardKey.keyV)),
        );
        expect(
          hotkeys[HotkeyWireIds.toggleMic],
          equals(
            bindingJson(
              LogicalKeyboardKey.keyM,
              modifiers: HotkeyModifierMasks.ctrl,
            ),
          ),
        );
        expect(
          mockChannel.latestSyncedBindingsById()?.keys,
          containsAll(<String>[
            HotkeyWireIds.pushToTalk,
            HotkeyWireIds.toggleMic,
          ]),
        );
      },
    );

    testWidgets(
      'Android disables global channel sync, in-app keyboard dispatch, and hotkey notices',
      (tester) async {
        useTestPlatform(TargetPlatform.android);
        final mockChannel = MockGlobalHotkeyChannel()..install();
        final controller = E2eSessionController(initialPttMode: true);
        final (container, _) = await mountE2eApp(
          tester,
          controller: controller,
          seedJson: <String, Object?>{
            'hotkeys': <String, Object?>{
              HotkeyWireIds.pushToTalk: bindingJson(LogicalKeyboardKey.keyV),
              HotkeyWireIds.toggleMic: bindingJson(LogicalKeyboardKey.keyM),
            },
          },
        );

        await sendKeyChord(tester, key: LogicalKeyboardKey.keyM);
        await sendPlatformKeyDown(tester, LogicalKeyboardKey.keyV);
        await tester.pump();
        await sendPlatformKeyUp(tester, LogicalKeyboardKey.keyV);
        await tester.pump();

        expect(mockChannel.calls, isEmpty);
        expect(controller.actionLog, isEmpty);
        expect(container.read(noticeCenterProvider), isEmpty);
      },
    );

    testWidgets(
      'Windows permissionDenied emits generic fallback notice without Portal wording and falls back to in-app triggers',
      (tester) async {
        useTestPlatform(TargetPlatform.windows);
        MockGlobalHotkeyChannel(
          syncResultBuilder: (id, code, modifiers) => <String, Object?>{
            'ok': false,
            'reason': 'permissionDenied',
            'code': 5,
          },
        ).install();

        final controller = E2eSessionController(initialPttMode: false);
        final (container, _) = await mountE2eApp(
          tester,
          controller: controller,
          seedJson: <String, Object?>{
            'hotkeys': <String, Object?>{
              HotkeyWireIds.toggleMic: bindingJson(LogicalKeyboardKey.keyM),
            },
          },
        );

        final notices = container.read(noticeCenterProvider);
        expect(notices, hasLength(1));
        expect(notices.single.message, e2eL10nZh.noticeHotkeyInAppOnly);
        expect(
          notices.single.message,
          isNot(contains(e2eL10nZh.settingsReset)),
        );

        await sendKeyChord(tester, key: LogicalKeyboardKey.keyM);
        expect(container.read(sessionViewProvider).muted, isTrue);
      },
    );

    testWidgets(
      'in-app push-to-talk releases when a modifier is held on key up and ignores Ctrl+Key release when push-to-talk is inactive',
      (tester) async {
        useTestPlatform(TargetPlatform.macOS);
        MockGlobalHotkeyChannel(
          syncResultBuilder: (id, code, modifiers) => <String, Object?>{
            'ok': false,
            'reason': 'unsupportedPlatform',
            'code': null,
          },
        ).install();

        final controller = E2eSessionController(initialPttMode: true);
        final (container, _) = await mountE2eApp(
          tester,
          controller: controller,
          seedJson: <String, Object?>{
            'hotkeys': <String, Object?>{
              HotkeyWireIds.pushToTalk: bindingJson(LogicalKeyboardKey.keyV),
              HotkeyWireIds.toggleMic: bindingJson(
                LogicalKeyboardKey.keyV,
                modifiers: HotkeyModifierMasks.ctrl,
              ),
            },
          },
        );

        await sendPlatformKeyDown(tester, LogicalKeyboardKey.keyV);
        await tester.pump();
        expect(controller.pttPresses, <bool>[true]);

        await sendPlatformKeyDown(tester, LogicalKeyboardKey.shiftLeft);
        await sendPlatformKeyUp(tester, LogicalKeyboardKey.keyV);
        await tester.pump();
        expect(controller.pttPresses, <bool>[true, false]);
        await sendPlatformKeyUp(tester, LogicalKeyboardKey.shiftLeft);
        await tester.pump();

        // Triggering Ctrl+V while push-to-talk is inactive must toggle mic without releasing push-to-talk again.
        await sendKeyChord(
          tester,
          modifiers: <LogicalKeyboardKey>[LogicalKeyboardKey.controlLeft],
          key: LogicalKeyboardKey.keyV,
        );
        expect(container.read(sessionViewProvider).muted, isTrue);
        expect(controller.pttPresses, <bool>[true, false]);
      },
    );
  });
}
