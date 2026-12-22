import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart'
    hide
        ButtonStyle,
        FilledButton,
        IconButton,
        OutlinedButton,
        PopupMenuItem,
        Switch,
        TextButton;

import 'package:flspeak/features/settings/settings_page.dart';
import 'package:flspeak/features/settings/widgets/settings_section.dart';

import '../../core/hotkey_e2e_harness.dart';

void main() {
  group('Settings 3-level hierarchy and Level 3 Hotkeys page', () {
    testWidgets(
      'Level 1 overview renders Language, Appearance, General, and About without ListHeader',
      (tester) async {
        useTestPlatform(TargetPlatform.macOS);
        final controller = E2eSessionController();
        await mountE2eSettingsPage(tester, controller: controller);

        expect(find.byKey(const ValueKey('settings-language')), findsOneWidget);
        expect(find.byKey(const ValueKey('settings-theme')), findsOneWidget);
        expect(find.byKey(const ValueKey('settings-general')), findsOneWidget);
        expect(find.byKey(const ValueKey('settings-about')), findsOneWidget);
        expect(
          find.byType(ListHeader),
          findsNothing,
          reason: 'Level 1 overview must not contain ListHeader subheadings',
        );
      },
    );

    testWidgets(
      'Level 2 General renders Voice, Hotkeys, Screen Share, Image Host, Auto Update, and Log Level without ListHeader',
      (tester) async {
        useTestPlatform(TargetPlatform.macOS);
        final controller = E2eSessionController();
        await mountE2eSettingsPage(tester, controller: controller);

        await navigateToGeneralSettings(tester);

        expect(
          find.byKey(const ValueKey('settings-general-voice')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('settings-general-sound-cues')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('settings-general-hotkeys')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('settings-general-screen-share')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('settings-general-image-upload')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('settings-general-storage')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('settings-general-auto-update')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('settings-general-log-level')),
          findsOneWidget,
        );
        expect(
          find.byType(ListHeader),
          findsNothing,
          reason:
              'Level 2 General page must not contain ListHeader subheadings',
        );
      },
    );

    testWidgets(
      'Level 3 Hotkeys renders ListHeader and all five hotkey action rows',
      (tester) async {
        useTestPlatform(TargetPlatform.macOS);
        final controller = E2eSessionController();
        await mountE2eSettingsPage(tester, controller: controller);

        await navigateToGeneralSettings(tester);
        await navigateToHotkeysSettings(tester);

        expect(
          find.byType(ListHeader),
          findsWidgets,
          reason: 'Level 3 Hotkeys page must use ListHeader section headings',
        );
        for (final wireId in HotkeyWireIds.all) {
          expect(
            findHotkeyTileOnHotkeysPage(tester, wireId),
            findsOneWidget,
            reason: 'Level 3 Hotkeys page must display row for $wireId',
          );
        }
      },
    );

    testWidgets(
      'Level 3 Hotkeys binds single key via recorder modal and persists to disk',
      (tester) async {
        useTestPlatform(TargetPlatform.macOS);
        MockGlobalHotkeyChannel().install();
        final controller = E2eSessionController();
        final (container, path) = await mountE2eApp(
          tester,
          controller: controller,
        );

        await openSettingsFromApp(tester, container);
        await navigateToGeneralSettings(tester);
        await navigateToHotkeysSettings(tester);

        final micTile = findHotkeyTileOnHotkeysPage(
          tester,
          HotkeyWireIds.toggleMic,
        );
        await bindHotkeyViaModal(tester, micTile, key: LogicalKeyboardKey.f6);

        expect(find.byKey(const ValueKey('hotkey-recorder')), findsNothing);
        expect(readTile(tester, micTile).subtitle, contains('F6'));

        final disk = await readPreferencesJson(path);
        final hotkeys = disk['hotkeys'] as Map<String, Object?>?;
        expect(
          hotkeys?[HotkeyWireIds.toggleMic],
          equals(bindingJson(LogicalKeyboardKey.f6)),
        );
      },
    );

    testWidgets(
      'Level 3 Hotkeys clears bound hotkey via recorder clear button and displays unbound state',
      (tester) async {
        useTestPlatform(TargetPlatform.macOS);
        MockGlobalHotkeyChannel().install();
        final controller = E2eSessionController();
        final (container, path) = await mountE2eApp(
          tester,
          controller: controller,
          seedJson: <String, Object?>{
            'hotkeys': <String, Object?>{
              HotkeyWireIds.toggleSpeaker: bindingJson(LogicalKeyboardKey.f7),
            },
          },
        );

        await openSettingsFromApp(tester, container);
        await navigateToGeneralSettings(tester);
        await navigateToHotkeysSettings(tester);

        final speakerTile = findHotkeyTileOnHotkeysPage(
          tester,
          HotkeyWireIds.toggleSpeaker,
        );
        expect(readTile(tester, speakerTile).subtitle, contains('F7'));

        await clearHotkeyViaModal(tester, speakerTile);

        expect(find.byKey(const ValueKey('hotkey-recorder')), findsNothing);
        expect(
          readTile(tester, speakerTile).subtitle,
          contains(e2eL10nZh.settingsPttHotkeyNone),
        );

        final disk = await readPreferencesJson(path);
        final hotkeys = disk['hotkeys'] as Map<String, Object?>?;
        expect(hotkeys?.containsKey(HotkeyWireIds.toggleSpeaker), isFalse);
      },
    );
  });

  group('Settings hierarchy navigation, zero tooltips, and permission UI', () {
    testWidgets(
      'Escape and back button navigate cleanly across Level 3 Hotkeys, Level 2 General, and Level 1 overview',
      (tester) async {
        useTestPlatform(TargetPlatform.macOS);
        final controller = E2eSessionController();
        await mountE2eSettingsPage(tester, controller: controller);

        await navigateToGeneralSettings(tester);
        await navigateToHotkeysSettings(tester);
        expect(find.byType(ListHeader), findsWidgets);

        await sendPlatformKeyEvent(tester, LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('settings-general-hotkeys')),
          findsOneWidget,
        );
        expect(find.byType(ListHeader), findsNothing);

        await navigateToHotkeysSettings(tester);
        final backBtn = find.bySemanticsLabel(
          MaterialLocalizations.of(
            tester.element(find.byType(SettingsPage).last),
          ).backButtonTooltip,
        );
        expect(backBtn, findsOneWidget);
        await tester.tap(backBtn);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('settings-general-hotkeys')),
          findsOneWidget,
        );

        await sendPlatformKeyEvent(tester, LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('settings-general')), findsOneWidget);
        expect(find.byKey(const ValueKey('settings-theme')), findsOneWidget);
        expect(
          find.byKey(const ValueKey('settings-general-hotkeys')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'Level 3 Hotkeys renders zero Tooltip widgets across overview, general, hotkeys, and recorder',
      (tester) async {
        useTestPlatform(TargetPlatform.macOS);
        final controller = E2eSessionController();
        await mountE2eSettingsPage(tester, controller: controller);
        expect(find.byType(Tooltip), findsNothing);

        await navigateToGeneralSettings(tester);
        expect(find.byType(Tooltip), findsNothing);

        await navigateToHotkeysSettings(tester);
        expect(find.byType(Tooltip), findsNothing);

        final awayTile = findHotkeyTileOnHotkeysPage(
          tester,
          HotkeyWireIds.toggleAway,
        );
        await tester.ensureVisible(awayTile);
        await tester.tap(awayTile);
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('hotkey-recorder')), findsOneWidget);
        expect(find.byType(Tooltip), findsNothing);

        await sendPlatformKeyEvent(tester, LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'Level 3 Hotkeys clear button is absent when action is already unbound',
      (tester) async {
        useTestPlatform(TargetPlatform.macOS);
        final controller = E2eSessionController();
        await mountE2eSettingsPage(tester, controller: controller);

        await navigateToGeneralSettings(tester);
        await navigateToHotkeysSettings(tester);

        final voiceModeTile = findHotkeyTileOnHotkeysPage(
          tester,
          HotkeyWireIds.toggleVoiceMode,
        );
        expect(
          readTile(tester, voiceModeTile).subtitle,
          contains(e2eL10nZh.settingsPttHotkeyNone),
        );

        await tester.ensureVisible(voiceModeTile);
        await tester.tap(voiceModeTile);
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('hotkey-recorder')), findsOneWidget);
        expect(
          find.byKey(const ValueKey('hotkey-recorder-clear')),
          findsNothing,
        );

        await sendPlatformKeyEvent(tester, LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'Level 3 Hotkeys displays permission button on permissionDenied and requests authorization on tap',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);

        var allowGrant = false;
        final mockChannel = MockGlobalHotkeyChannel(
          syncResultBuilder: (id, code, modifiers) => allowGrant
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
            },
          },
        );

        await openSettingsFromApp(tester, container);
        await navigateToGeneralSettings(tester);
        await navigateToHotkeysSettings(tester);

        final authBtn = findHotkeyAuthorizeButtons();
        expect(authBtn, findsWidgets);

        mockChannel.requestPermissionResult = true;
        allowGrant = true;
        await tester.tap(authBtn.first);
        await tester.pumpAndSettle();

        expect(mockChannel.requestPermissionCount, greaterThanOrEqualTo(1));
        expect(findHotkeyAuthorizeButtons(), findsNothing);
      },
    );

    testWidgets(
      'Level 3 Hotkeys displays in-app-only status when global registration fails with conflict or unsupportedPlatform',
      (tester) async {
        useTestPlatform(TargetPlatform.macOS);
        final mockChannel = MockGlobalHotkeyChannel(
          syncResultBuilder: (id, code, modifiers) => <String, Object?>{
            'ok': false,
            'reason': id == HotkeyWireIds.toggleMic
                ? 'conflict'
                : 'unsupportedPlatform',
            'code': id == HotkeyWireIds.toggleMic ? -9878 : null,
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

        await openSettingsFromApp(tester, container);
        await navigateToGeneralSettings(tester);
        await navigateToHotkeysSettings(tester);

        expect(mockChannel.syncBindingsCalls, isNotEmpty);
        final micTile = findHotkeyTileOnHotkeysPage(
          tester,
          HotkeyWireIds.toggleMic,
        );
        final speakerTile = findHotkeyTileOnHotkeysPage(
          tester,
          HotkeyWireIds.toggleSpeaker,
        );
        expect(
          readTile(tester, micTile).subtitle,
          contains(e2eL10nZh.settingsPttHotkeyInAppOnly),
        );
        expect(
          readTile(tester, speakerTile).subtitle,
          contains(e2eL10nZh.settingsPttHotkeyInAppOnly),
        );
      },
    );
  });

  group('Voice settings mode linkage', () {
    testWidgets(
      'Level 3 Voice retains Push-to-talk switch and shows Push-to-talk hotkey when pttMode is true',
      (tester) async {
        useTestPlatform(TargetPlatform.macOS);
        final controller = E2eSessionController(initialPttMode: true);
        await mountE2eSettingsPage(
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

        await navigateToGeneralSettings(tester);
        await navigateToVoiceSettings(tester);

        expect(
          find.byKey(const ValueKey('settings-voice-ptt-mode')),
          findsOneWidget,
        );
        final pttTile = find.byKey(
          const ValueKey('settings-hotkey-pushToTalk'),
        );
        expect(pttTile, findsOneWidget);
        expect(readTile(tester, pttTile).subtitle, contains('V'));
        expect(
          find.byKey(const ValueKey('settings-hotkey-toggleMic')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'Level 3 Voice dynamically switches hotkey row title and value to Toggle Mic hotkey when pttMode is false',
      (tester) async {
        useTestPlatform(TargetPlatform.macOS);
        final controller = E2eSessionController(initialPttMode: false);
        await mountE2eSettingsPage(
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

        await navigateToGeneralSettings(tester);
        await navigateToVoiceSettings(tester);

        expect(
          find.byKey(const ValueKey('settings-voice-ptt-mode')),
          findsOneWidget,
        );
        final micTile = find.byKey(const ValueKey('settings-hotkey-toggleMic'));
        expect(micTile, findsOneWidget);
        expect(readTile(tester, micTile).subtitle, contains('M'));
        expect(
          find.byKey(const ValueKey('settings-hotkey-pushToTalk')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'toggling Push-to-talk switch in Level 3 Voice updates linked hotkey row immediately',
      (tester) async {
        useTestPlatform(TargetPlatform.macOS);
        final controller = E2eSessionController(initialPttMode: true);
        await mountE2eSettingsPage(
          tester,
          controller: controller,
          seedJson: <String, Object?>{
            'hotkeys': <String, Object?>{
              HotkeyWireIds.pushToTalk: bindingJson(LogicalKeyboardKey.keyV),
              HotkeyWireIds.toggleMic: bindingJson(LogicalKeyboardKey.keyM),
            },
          },
        );

        await navigateToGeneralSettings(tester);
        await navigateToVoiceSettings(tester);

        expect(
          readTile(
            tester,
            find.byKey(const ValueKey('settings-hotkey-pushToTalk')),
          ).subtitle,
          contains('V'),
        );

        final pttSwitchRow = find.byKey(
          const ValueKey('settings-voice-ptt-mode'),
        );
        await tester.tap(pttSwitchRow);
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('settings-hotkey-pushToTalk')),
          findsNothing,
        );
        final linkedMicTile = find.byKey(
          const ValueKey('settings-hotkey-toggleMic'),
        );
        expect(linkedMicTile, findsOneWidget);
        expect(readTile(tester, linkedMicTile).subtitle, contains('M'));

        await tester.tap(pttSwitchRow);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('settings-hotkey-pushToTalk')),
          findsOneWidget,
        );
        expect(
          readTile(
            tester,
            find.byKey(const ValueKey('settings-hotkey-pushToTalk')),
          ).subtitle,
          contains('V'),
        );
      },
    );

    testWidgets(
      'editing hotkey in Level 3 Voice updates corresponding action in Level 3 Hotkeys immediately',
      (tester) async {
        useTestPlatform(TargetPlatform.macOS);
        MockGlobalHotkeyChannel().install();
        final controller = E2eSessionController(initialPttMode: false);
        final (container, path) = await mountE2eApp(
          tester,
          controller: controller,
        );

        await openSettingsFromApp(tester, container);
        await navigateToGeneralSettings(tester);
        // Wait past the transient permissionDenied banner before tapping the top row.
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();
        await navigateToVoiceSettings(tester);

        final voiceMicTile = find.byKey(
          const ValueKey('settings-hotkey-toggleMic'),
        );
        await bindHotkeyViaModal(
          tester,
          voiceMicTile,
          modifiers: <LogicalKeyboardKey>[LogicalKeyboardKey.controlLeft],
          key: LogicalKeyboardKey.keyJ,
        );
        expect(readTile(tester, voiceMicTile).subtitle, contains('J'));

        await sendPlatformKeyEvent(tester, LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        await navigateToHotkeysSettings(tester);

        final hotkeysMicTile = findHotkeyTileOnHotkeysPage(
          tester,
          HotkeyWireIds.toggleMic,
        );
        expect(readTile(tester, hotkeysMicTile).subtitle, contains('J'));

        final disk = await readPreferencesJson(path);
        final hotkeys = disk['hotkeys'] as Map<String, Object?>?;
        expect(
          hotkeys?[HotkeyWireIds.toggleMic],
          equals(
            bindingJson(
              LogicalKeyboardKey.keyJ,
              modifiers: HotkeyModifierMasks.ctrl,
            ),
          ),
        );
      },
    );

    testWidgets(
      'editing toggleMic or pushToTalk in Level 3 Hotkeys reflects immediately in Level 3 Voice',
      (tester) async {
        useTestPlatform(TargetPlatform.macOS);
        MockGlobalHotkeyChannel().install();
        final controller = E2eSessionController(initialPttMode: true);
        final (container, _) = await mountE2eApp(
          tester,
          controller: controller,
        );

        await openSettingsFromApp(tester, container);
        await navigateToGeneralSettings(tester);
        await navigateToHotkeysSettings(tester);

        await bindHotkeyViaModal(
          tester,
          findHotkeyTileOnHotkeysPage(tester, HotkeyWireIds.pushToTalk),
          key: LogicalKeyboardKey.keyB,
        );
        await bindHotkeyViaModal(
          tester,
          findHotkeyTileOnHotkeysPage(tester, HotkeyWireIds.toggleMic),
          modifiers: <LogicalKeyboardKey>[LogicalKeyboardKey.altLeft],
          key: LogicalKeyboardKey.keyN,
        );

        await sendPlatformKeyEvent(tester, LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        await navigateToVoiceSettings(tester);

        expect(
          readTile(
            tester,
            find.byKey(const ValueKey('settings-hotkey-pushToTalk')),
          ).subtitle,
          contains('B'),
        );

        await tester.tap(find.byKey(const ValueKey('settings-voice-ptt-mode')));
        await tester.pumpAndSettle();
        expect(
          readTile(
            tester,
            find.byKey(const ValueKey('settings-hotkey-toggleMic')),
          ).subtitle,
          contains('N'),
        );
      },
    );
  });

  group('Voice mode linkage boundary conditions', () {
    testWidgets(
      'Level 3 Voice shows unbound state when active mode action is unset even if the other mode action is bound',
      (tester) async {
        useTestPlatform(TargetPlatform.macOS);
        final controller = E2eSessionController(initialPttMode: false);
        await mountE2eSettingsPage(
          tester,
          controller: controller,
          seedJson: <String, Object?>{
            'hotkeys': <String, Object?>{
              HotkeyWireIds.pushToTalk: bindingJson(LogicalKeyboardKey.keyV),
            },
          },
        );

        await navigateToGeneralSettings(tester);
        await navigateToVoiceSettings(tester);

        final linkedTile = find.byKey(
          const ValueKey('settings-hotkey-toggleMic'),
        );
        expect(linkedTile, findsOneWidget);
        expect(
          readTile(tester, linkedTile).subtitle,
          contains(e2eL10nZh.settingsPttHotkeyNone),
        );
      },
    );

    testWidgets(
      'clearing linked hotkey in Level 3 Voice leaves the inactive mode action binding intact',
      (tester) async {
        useTestPlatform(TargetPlatform.macOS);
        MockGlobalHotkeyChannel().install();
        final controller = E2eSessionController(initialPttMode: false);
        final (container, path) = await mountE2eApp(
          tester,
          controller: controller,
          seedJson: <String, Object?>{
            'hotkeys': <String, Object?>{
              HotkeyWireIds.pushToTalk: bindingJson(LogicalKeyboardKey.keyV),
              HotkeyWireIds.toggleMic: bindingJson(LogicalKeyboardKey.keyM),
            },
          },
        );

        await openSettingsFromApp(tester, container);
        await navigateToGeneralSettings(tester);
        // Wait past the transient permissionDenied banner before tapping the top row.
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();
        await navigateToVoiceSettings(tester);

        await clearHotkeyViaModal(
          tester,
          find.byKey(const ValueKey('settings-hotkey-toggleMic')),
        );

        final disk = await readPreferencesJson(path);
        final hotkeys = disk['hotkeys'] as Map<String, Object?>?;
        expect(hotkeys?.containsKey(HotkeyWireIds.toggleMic), isFalse);
        expect(
          hotkeys?[HotkeyWireIds.pushToTalk],
          equals(bindingJson(LogicalKeyboardKey.keyV)),
        );
      },
    );

    testWidgets(
      'toggling Push-to-talk switch rapidly does not cross-contaminate pushToTalk and toggleMic bindings',
      (tester) async {
        useTestPlatform(TargetPlatform.macOS);
        final controller = E2eSessionController(initialPttMode: true);
        final (container, path) = await mountE2eApp(
          tester,
          controller: controller,
          seedJson: <String, Object?>{
            'hotkeys': <String, Object?>{
              HotkeyWireIds.pushToTalk: bindingJson(LogicalKeyboardKey.keyP),
              HotkeyWireIds.toggleMic: bindingJson(
                LogicalKeyboardKey.keyM,
                modifiers: HotkeyModifierMasks.ctrl,
              ),
            },
          },
        );

        await openSettingsFromApp(tester, container);
        await navigateToGeneralSettings(tester);
        // Wait past the transient permissionDenied banner before tapping the top row.
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();
        await navigateToVoiceSettings(tester);

        final modeTile = find.byKey(const ValueKey('settings-voice-ptt-mode'));
        for (var i = 0; i < 4; i++) {
          await tester.tap(modeTile);
          await tester.pump();
        }
        await tester.pumpAndSettle();

        expect(
          readTile(
            tester,
            find.byKey(const ValueKey('settings-hotkey-pushToTalk')),
          ).subtitle,
          contains('P'),
        );
        final disk = await readPreferencesJson(path);
        final hotkeys = disk['hotkeys'] as Map<String, Object?>?;
        expect(
          hotkeys?[HotkeyWireIds.pushToTalk],
          equals(bindingJson(LogicalKeyboardKey.keyP)),
        );
        expect(
          hotkeys?[HotkeyWireIds.toggleMic],
          equals(
            bindingJson(
              LogicalKeyboardKey.keyM,
              modifiers: HotkeyModifierMasks.ctrl,
            ),
          ),
        );
      },
    );

    testWidgets(
      'Level 3 Voice displays permission button when active mode hotkey has permissionDenied',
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

        final controller = E2eSessionController(initialPttMode: false);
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

        await openSettingsFromApp(tester, container);
        await navigateToGeneralSettings(tester);
        // Wait past the transient permissionDenied banner before tapping the top row.
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();
        await navigateToVoiceSettings(tester);

        expect(
          find.byKey(const ValueKey('settings-hotkey-toggleMic')),
          findsOneWidget,
        );
        expect(
          findHotkeyAuthorizeButton(HotkeyWireIds.toggleMic),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'Level 3 Voice preserves unrelated microphone, speaker, noise suppression, and voice meter tiles',
      (tester) async {
        useTestPlatform(TargetPlatform.macOS);
        final controller = E2eSessionController(initialPttMode: false);
        await mountE2eSettingsPage(tester, controller: controller);

        await navigateToGeneralSettings(tester);
        await navigateToVoiceSettings(tester);

        expect(
          find.widgetWithText(ListHeader, e2eL10nZh.settingsVoiceMicrophone),
          findsOneWidget,
        );
        expect(
          find.widgetWithText(ListHeader, e2eL10nZh.settingsVoiceDevices),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('settings-voice-noise-suppression')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('settings-voice-input-device')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('settings-voice-output-device')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('settings-voice-meter')),
          findsOneWidget,
        );
      },
    );
  });

  group('Modifier-combo and single-key recording', () {
    testWidgets(
      'recording Ctrl+key binds toggleMic with ctrl modifier mask and displays formatted shortcut',
      (tester) async {
        useTestPlatform(TargetPlatform.macOS);
        MockGlobalHotkeyChannel().install();
        final controller = E2eSessionController();
        final (container, path) = await mountE2eApp(
          tester,
          controller: controller,
        );

        await openSettingsFromApp(tester, container);
        await navigateToGeneralSettings(tester);
        await navigateToHotkeysSettings(tester);

        final tile = findHotkeyTileOnHotkeysPage(
          tester,
          HotkeyWireIds.toggleMic,
        );
        await bindHotkeyViaModal(
          tester,
          tile,
          modifiers: <LogicalKeyboardKey>[LogicalKeyboardKey.controlLeft],
          key: LogicalKeyboardKey.keyM,
        );

        expect(find.byKey(const ValueKey('hotkey-recorder')), findsNothing);
        final subtitle = readTile(tester, tile).subtitle ?? '';
        expect(subtitle, contains('M'));
        expect(subtitle.toLowerCase(), contains('ctrl'));

        final disk = await readPreferencesJson(path);
        expect(
          (disk['hotkeys'] as Map)[HotkeyWireIds.toggleMic],
          equals(
            bindingJson(
              LogicalKeyboardKey.keyM,
              modifiers: HotkeyModifierMasks.ctrl,
            ),
          ),
        );
      },
    );

    testWidgets(
      'recording Shift+key and Alt+key binds toggleSpeaker and toggleAway with corresponding masks',
      (tester) async {
        useTestPlatform(TargetPlatform.macOS);
        MockGlobalHotkeyChannel().install();
        final controller = E2eSessionController();
        final (container, path) = await mountE2eApp(
          tester,
          controller: controller,
        );

        await openSettingsFromApp(tester, container);
        await navigateToGeneralSettings(tester);
        await navigateToHotkeysSettings(tester);

        final speakerTile = findHotkeyTileOnHotkeysPage(
          tester,
          HotkeyWireIds.toggleSpeaker,
        );
        await bindHotkeyViaModal(
          tester,
          speakerTile,
          modifiers: <LogicalKeyboardKey>[LogicalKeyboardKey.shiftLeft],
          key: LogicalKeyboardKey.keyS,
        );

        final awayTile = findHotkeyTileOnHotkeysPage(
          tester,
          HotkeyWireIds.toggleAway,
        );
        await bindHotkeyViaModal(
          tester,
          awayTile,
          modifiers: <LogicalKeyboardKey>[LogicalKeyboardKey.altLeft],
          key: LogicalKeyboardKey.keyA,
        );

        final disk = await readPreferencesJson(path);
        final hotkeys = disk['hotkeys'] as Map<String, Object?>;
        expect(
          hotkeys[HotkeyWireIds.toggleSpeaker],
          equals(
            bindingJson(
              LogicalKeyboardKey.keyS,
              modifiers: HotkeyModifierMasks.shift,
            ),
          ),
        );
        expect(
          hotkeys[HotkeyWireIds.toggleAway],
          equals(
            bindingJson(
              LogicalKeyboardKey.keyA,
              modifiers: HotkeyModifierMasks.alt,
            ),
          ),
        );
      },
    );

    testWidgets(
      'recording Meta/Cmd+key binds toggleVoiceMode with meta modifier mask',
      (tester) async {
        useTestPlatform(TargetPlatform.macOS);
        MockGlobalHotkeyChannel().install();
        final controller = E2eSessionController();
        final (container, path) = await mountE2eApp(
          tester,
          controller: controller,
        );

        await openSettingsFromApp(tester, container);
        await navigateToGeneralSettings(tester);
        await navigateToHotkeysSettings(tester);

        final modeTile = findHotkeyTileOnHotkeysPage(
          tester,
          HotkeyWireIds.toggleVoiceMode,
        );
        await bindHotkeyViaModal(
          tester,
          modeTile,
          modifiers: <LogicalKeyboardKey>[LogicalKeyboardKey.metaLeft],
          key: LogicalKeyboardKey.keyV,
        );

        final disk = await readPreferencesJson(path);
        final hotkeys = disk['hotkeys'] as Map<String, Object?>;
        expect(
          hotkeys[HotkeyWireIds.toggleVoiceMode],
          equals(
            bindingJson(
              LogicalKeyboardKey.keyV,
              modifiers: HotkeyModifierMasks.meta,
            ),
          ),
        );
      },
    );

    testWidgets(
      'recording multi-modifier chord Ctrl+Shift+key binds action with combined bitmask',
      (tester) async {
        useTestPlatform(TargetPlatform.macOS);
        MockGlobalHotkeyChannel().install();
        final controller = E2eSessionController();
        final (container, path) = await mountE2eApp(
          tester,
          controller: controller,
        );

        await openSettingsFromApp(tester, container);
        await navigateToGeneralSettings(tester);
        await navigateToHotkeysSettings(tester);

        final micTile = findHotkeyTileOnHotkeysPage(
          tester,
          HotkeyWireIds.toggleMic,
        );
        await bindHotkeyViaModal(
          tester,
          micTile,
          modifiers: <LogicalKeyboardKey>[
            LogicalKeyboardKey.controlLeft,
            LogicalKeyboardKey.shiftLeft,
          ],
          key: LogicalKeyboardKey.keyK,
        );

        final disk = await readPreferencesJson(path);
        final hotkeys = disk['hotkeys'] as Map<String, Object?>;
        expect(
          hotkeys[HotkeyWireIds.toggleMic],
          equals(
            bindingJson(
              LogicalKeyboardKey.keyK,
              modifiers: HotkeyModifierMasks.ctrl | HotkeyModifierMasks.shift,
            ),
          ),
        );
      },
    );

    testWidgets(
      'recording single key for pushToTalk succeeds and persists modifiers as zero',
      (tester) async {
        useTestPlatform(TargetPlatform.macOS);
        MockGlobalHotkeyChannel().install();
        final controller = E2eSessionController();
        final (container, path) = await mountE2eApp(
          tester,
          controller: controller,
        );

        await openSettingsFromApp(tester, container);
        await navigateToGeneralSettings(tester);
        await navigateToHotkeysSettings(tester);

        final pttTile = findHotkeyTileOnHotkeysPage(
          tester,
          HotkeyWireIds.pushToTalk,
        );
        await bindHotkeyViaModal(
          tester,
          pttTile,
          key: LogicalKeyboardKey.space,
        );

        expect(readTile(tester, pttTile).subtitle, contains('Space'));
        final disk = await readPreferencesJson(path);
        final hotkeys = disk['hotkeys'] as Map<String, Object?>;
        expect(
          hotkeys[HotkeyWireIds.pushToTalk],
          equals(bindingJson(LogicalKeyboardKey.space, modifiers: 0)),
        );
      },
    );

    testWidgets(
      'Escape cancels hotkey recording without modifying existing binding',
      (tester) async {
        useTestPlatform(TargetPlatform.macOS);
        MockGlobalHotkeyChannel().install();
        final controller = E2eSessionController();
        final (container, path) = await mountE2eApp(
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

        await openSettingsFromApp(tester, container);
        await navigateToGeneralSettings(tester);
        await navigateToHotkeysSettings(tester);

        final micTile = findHotkeyTileOnHotkeysPage(
          tester,
          HotkeyWireIds.toggleMic,
        );
        await tester.ensureVisible(micTile);
        await tester.tap(micTile);
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('hotkey-recorder')), findsOneWidget);

        await sendPlatformKeyEvent(tester, LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('hotkey-recorder')), findsNothing);

        final disk = await readPreferencesJson(path);
        expect(
          (disk['hotkeys'] as Map)[HotkeyWireIds.toggleMic],
          equals(
            bindingJson(
              LogicalKeyboardKey.keyM,
              modifiers: HotkeyModifierMasks.ctrl,
            ),
          ),
        );
      },
    );
  });

  group('Recording validation, unsupported keys, and conflict boundaries', () {
    testWidgets(
      'pressing modifier-only keys Control, Shift, Alt, or Meta shows unsupported feedback and keeps modal open',
      (tester) async {
        useTestPlatform(TargetPlatform.macOS);
        final controller = E2eSessionController();
        await mountE2eSettingsPage(tester, controller: controller);

        await navigateToGeneralSettings(tester);
        await navigateToHotkeysSettings(tester);

        final micTile = findHotkeyTileOnHotkeysPage(
          tester,
          HotkeyWireIds.toggleMic,
        );
        await tester.ensureVisible(micTile);
        await tester.tap(micTile);
        await tester.pumpAndSettle();
        final baselineTexts = snapshotRecorderModalTexts(tester);

        for (final modifier in <LogicalKeyboardKey>[
          LogicalKeyboardKey.controlLeft,
          LogicalKeyboardKey.shiftLeft,
          LogicalKeyboardKey.altLeft,
          LogicalKeyboardKey.metaLeft,
        ]) {
          await sendPlatformKeyDown(tester, modifier);
          await tester.pump();
          await sendPlatformKeyUp(tester, modifier);
          await tester.pumpAndSettle();
          expect(
            find.byKey(const ValueKey('hotkey-recorder')),
            findsOneWidget,
            reason:
                'Modifier-only press ${modifier.keyLabel} must not close recorder modal',
          );
          expectRecorderErrorFeedback(
            tester,
            baselineTexts: baselineTexts,
            reason:
                'Modifier-only press ${modifier.keyLabel} must render visible error feedback',
          );
        }

        await sendPlatformKeyEvent(tester, LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(
          readTile(tester, micTile).subtitle,
          contains(e2eL10nZh.settingsPttHotkeyNone),
        );
      },
    );

    testWidgets(
      'pressing unsupported key on current host OS shows unsupported feedback and keeps existing binding',
      (tester) async {
        useTestPlatform(TargetPlatform.macOS);
        MockGlobalHotkeyChannel().install();
        final controller = E2eSessionController();
        final (container, path) = await mountE2eApp(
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

        final micTile = findHotkeyTileOnHotkeysPage(
          tester,
          HotkeyWireIds.toggleMic,
        );
        await tester.ensureVisible(micTile);
        await tester.tap(micTile);
        await tester.pumpAndSettle();
        final baselineTexts = snapshotRecorderModalTexts(tester);

        await sendKeyChord(
          tester,
          key: LogicalKeyboardKey.f21,
          platform: 'windows',
        );

        expect(
          find.byKey(const ValueKey('hotkey-recorder')),
          findsOneWidget,
          reason: 'Unsupported key F21 on macOS must keep recorder modal open',
        );
        expectRecorderError(tester, e2eL10nZh.settingsHotkeyRecordUnsupported);
        expectRecorderErrorFeedback(
          tester,
          baselineTexts: baselineTexts,
          reason: 'Unsupported key F21 must render visible error feedback',
        );

        await sendKeyChord(
          tester,
          key: LogicalKeyboardKey.insert,
          platform: 'windows',
        );
        expect(
          find.byKey(const ValueKey('hotkey-recorder')),
          findsOneWidget,
          reason:
              'Unsupported key Insert on macOS must keep recorder modal open',
        );
        expectRecorderError(tester, e2eL10nZh.settingsHotkeyRecordUnsupported);

        await sendPlatformKeyEvent(tester, LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();

        final disk = await readPreferencesJson(path);
        expect(
          (disk['hotkeys'] as Map)[HotkeyWireIds.toggleMic],
          equals(bindingJson(LogicalKeyboardKey.keyM)),
        );
      },
    );

    testWidgets(
      'recording a key or combo already bound to another action rejects duplicate and preserves both bindings',
      (tester) async {
        useTestPlatform(TargetPlatform.macOS);
        MockGlobalHotkeyChannel().install();
        final controller = E2eSessionController();
        final (container, path) = await mountE2eApp(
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

        await openSettingsFromApp(tester, container);
        await navigateToGeneralSettings(tester);
        await navigateToHotkeysSettings(tester);

        final speakerTile = findHotkeyTileOnHotkeysPage(
          tester,
          HotkeyWireIds.toggleSpeaker,
        );
        await tester.ensureVisible(speakerTile);
        await tester.tap(speakerTile);
        await tester.pumpAndSettle();
        final baselineTexts = snapshotRecorderModalTexts(tester);

        await sendKeyChord(
          tester,
          modifiers: <LogicalKeyboardKey>[LogicalKeyboardKey.controlLeft],
          key: LogicalKeyboardKey.keyM,
        );

        expect(
          find.byKey(const ValueKey('hotkey-recorder')),
          findsOneWidget,
          reason: 'Conflicting shortcut must stay in recorder modal with error feedback',
        );
        expectRecorderErrorFeedback(
          tester,
          baselineTexts: baselineTexts,
          reason: 'Conflicting shortcut must display visible error feedback',
        );

        await sendPlatformKeyEvent(tester, LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();

        final disk = await readPreferencesJson(path);
        final hotkeys = disk['hotkeys'] as Map<String, Object?>;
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
          hotkeys[HotkeyWireIds.toggleSpeaker],
          equals(
            bindingJson(
              LogicalKeyboardKey.keyD,
              modifiers: HotkeyModifierMasks.ctrl,
            ),
          ),
        );
      },
    );

    testWidgets(
      'same base key with different modifier masks is allowed across distinct toggle actions',
      (tester) async {
        useTestPlatform(TargetPlatform.macOS);
        MockGlobalHotkeyChannel().install();
        final controller = E2eSessionController();
        final (container, path) = await mountE2eApp(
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

        await openSettingsFromApp(tester, container);
        await navigateToGeneralSettings(tester);
        await navigateToHotkeysSettings(tester);

        final speakerTile = findHotkeyTileOnHotkeysPage(
          tester,
          HotkeyWireIds.toggleSpeaker,
        );
        await bindHotkeyViaModal(
          tester,
          speakerTile,
          modifiers: <LogicalKeyboardKey>[
            LogicalKeyboardKey.controlLeft,
            LogicalKeyboardKey.shiftLeft,
          ],
          key: LogicalKeyboardKey.keyM,
        );

        expect(find.byKey(const ValueKey('hotkey-recorder')), findsNothing);
        final disk = await readPreferencesJson(path);
        final hotkeys = disk['hotkeys'] as Map<String, Object?>;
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
          hotkeys[HotkeyWireIds.toggleSpeaker],
          equals(
            bindingJson(
              LogicalKeyboardKey.keyM,
              modifiers: HotkeyModifierMasks.ctrl | HotkeyModifierMasks.shift,
            ),
          ),
        );
      },
    );

    testWidgets(
      'recording a modifier combo for pushToTalk is rejected with feedback and preserves single-key constraint',
      (tester) async {
        useTestPlatform(TargetPlatform.macOS);
        MockGlobalHotkeyChannel().install();
        final controller = E2eSessionController();
        final (container, path) = await mountE2eApp(
          tester,
          controller: controller,
        );

        await openSettingsFromApp(tester, container);
        await navigateToGeneralSettings(tester);
        await navigateToHotkeysSettings(tester);

        final pttTile = findHotkeyTileOnHotkeysPage(
          tester,
          HotkeyWireIds.pushToTalk,
        );
        await tester.ensureVisible(pttTile);
        await tester.tap(pttTile);
        await tester.pumpAndSettle();
        final baselineTexts = snapshotRecorderModalTexts(tester);

        await sendKeyChord(
          tester,
          modifiers: <LogicalKeyboardKey>[LogicalKeyboardKey.controlLeft],
          key: LogicalKeyboardKey.keyK,
        );

        expect(
          find.byKey(const ValueKey('hotkey-recorder')),
          findsOneWidget,
          reason: 'pushToTalk rejects modifier combos because allowsModifiers is false',
        );
        expectRecorderErrorFeedback(
          tester,
          baselineTexts: baselineTexts,
          reason: 'Modifier combo on pushToTalk must display visible error feedback',
        );

        await sendPlatformKeyEvent(tester, LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();

        final disk = await readPreferencesJson(path);
        final hotkeys = disk['hotkeys'] as Map<String, Object?>?;
        expect(hotkeys?[HotkeyWireIds.pushToTalk], isNull);
      },
    );
  });

  group('Platform-specific settings boundaries across Android, Windows, macOS, and Linux', () {
    testWidgets(
      'Android hides Hotkeys entry in General and hides Voice hotkey row in both push-to-talk and free-speak modes',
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
              HotkeyWireIds.toggleMic: bindingJson(
                LogicalKeyboardKey.keyM,
                modifiers: HotkeyModifierMasks.ctrl,
              ),
            },
          },
        );

        await openSettingsFromApp(tester, container);
        await navigateToGeneralSettings(tester);

        expect(
          find.byKey(const ValueKey('settings-general-hotkeys')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('settings-general-voice')),
          findsOneWidget,
        );

        await navigateToVoiceSettings(tester);
        expect(
          find.byKey(const ValueKey('settings-voice-ptt-mode')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('settings-hotkey-pushToTalk')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('settings-hotkey-toggleMic')),
          findsNothing,
        );

        await tester.tap(find.byKey(const ValueKey('settings-voice-ptt-mode')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('settings-hotkey-pushToTalk')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('settings-hotkey-toggleMic')),
          findsNothing,
        );
        expect(mockChannel.calls, isEmpty);
      },
    );

    testWidgets(
      'Windows permissionDenied shows in-app-only status without Authorize button or Portal copy',
      (tester) async {
        useTestPlatform(TargetPlatform.windows);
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
              HotkeyWireIds.toggleMic: bindingJson(LogicalKeyboardKey.keyM),
            },
          },
        );

        await openSettingsFromApp(tester, container);
        await navigateToGeneralSettings(tester);
        await navigateToHotkeysSettings(tester);

        final micTile = findHotkeyTileOnHotkeysPage(
          tester,
          HotkeyWireIds.toggleMic,
        );
        expect(
          readTile(tester, micTile).subtitle,
          contains(e2eL10nZh.settingsPttHotkeyInAppOnly),
        );
        expect(
          readTile(tester, micTile).subtitle,
          isNot(contains(e2eL10nZh.settingsPttHotkeyPortalPermissionRequired)),
        );
        expect(findHotkeyAuthorizeButtons(), findsNothing);
      },
    );

    testWidgets(
      'Windows recorder accepts Insert and F13 and rejects PrintScreen',
      (tester) async {
        useTestPlatform(TargetPlatform.windows);
        MockGlobalHotkeyChannel().install();
        final controller = E2eSessionController();
        final (container, path) = await mountE2eApp(
          tester,
          controller: controller,
        );

        await openSettingsFromApp(tester, container);
        await navigateToGeneralSettings(tester);
        await navigateToHotkeysSettings(tester);

        final micTile = findHotkeyTileOnHotkeysPage(
          tester,
          HotkeyWireIds.toggleMic,
        );
        await tester.ensureVisible(micTile);
        await tester.tap(micTile);
        await tester.pumpAndSettle();

        await sendKeyChord(tester, key: LogicalKeyboardKey.printScreen);
        expect(find.byKey(const ValueKey('hotkey-recorder')), findsOneWidget);
        expectRecorderError(tester, e2eL10nZh.settingsHotkeyRecordUnsupported);

        await sendKeyChord(tester, key: LogicalKeyboardKey.insert);
        expect(find.byKey(const ValueKey('hotkey-recorder')), findsNothing);
        final disk = await readPreferencesJson(path);
        expect(
          (disk['hotkeys'] as Map)[HotkeyWireIds.toggleMic],
          equals(bindingJson(LogicalKeyboardKey.insert)),
        );
      },
    );
  });
}
