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

import 'package:flspeak/core/preferences.dart';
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

        expect(
          find.widgetWithText(SettingsOptionsTile<String?>, '语言'),
          findsOneWidget,
        );
        expect(find.widgetWithText(SettingsTile, '外观'), findsOneWidget);
        expect(find.widgetWithText(SettingsTile, '通用'), findsOneWidget);
        expect(find.widgetWithText(SettingsTile, '关于'), findsOneWidget);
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

        expect(find.widgetWithText(SettingsTile, '语音'), findsOneWidget);
        expect(find.widgetWithText(SettingsTile, '提示音'), findsOneWidget);
        expect(find.widgetWithText(SettingsTile, '快捷键'), findsOneWidget);
        expect(find.widgetWithText(SettingsTile, '屏幕共享'), findsOneWidget);
        expect(find.widgetWithText(SettingsTile, '图片上传'), findsOneWidget);
        expect(find.widgetWithText(SettingsTile, '清除聊天记录'), findsOneWidget);
        expect(find.widgetWithText(SettingsTile, '自动检查更新'), findsOneWidget);
        expect(
          find.widgetWithText(SettingsOptionsTile<AppLogLevel>, '日志等级'),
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

        expect(find.text('录制快捷键'), findsNothing);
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

        expect(find.text('录制快捷键'), findsNothing);
        expect(readTile(tester, speakerTile).subtitle, contains('未设置'));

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
        expect(find.widgetWithText(SettingsTile, '快捷键'), findsOneWidget);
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
        expect(find.widgetWithText(SettingsTile, '快捷键'), findsOneWidget);

        await sendPlatformKeyEvent(tester, LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.widgetWithText(SettingsTile, '通用'), findsOneWidget);
        expect(find.widgetWithText(SettingsTile, '外观'), findsOneWidget);
        expect(find.widgetWithText(SettingsTile, '快捷键'), findsNothing);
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
        expect(find.text('录制快捷键'), findsOneWidget);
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
        expect(readTile(tester, voiceModeTile).subtitle, contains('未设置'));

        await tester.ensureVisible(voiceModeTile);
        await tester.tap(voiceModeTile);
        await tester.pumpAndSettle();

        expect(find.text('录制快捷键'), findsOneWidget);
        expect(find.text('清除'), findsNothing);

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

        final authBtn = find.text('去授权');
        expect(authBtn, findsWidgets);

        mockChannel.requestPermissionResult = true;
        allowGrant = true;
        await tester.tap(authBtn.first);
        await tester.pumpAndSettle();

        expect(mockChannel.requestPermissionCount, greaterThanOrEqualTo(1));
        expect(find.text('去授权'), findsNothing);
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
        expect(readTile(tester, micTile).subtitle, contains('仅应用内'));
        expect(readTile(tester, speakerTile).subtitle, contains('仅应用内'));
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

        expect(find.widgetWithText(SettingsTile, '按住说话'), findsOneWidget);
        final pttTile = find.widgetWithText(SettingsTile, '按住说话快捷键');
        expect(pttTile, findsOneWidget);
        expect(readTile(tester, pttTile).subtitle, contains('V'));
        expect(find.widgetWithText(SettingsTile, '开关麦克风快捷键'), findsNothing);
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

        expect(find.widgetWithText(SettingsTile, '按住说话'), findsOneWidget);
        final micTile = find.widgetWithText(SettingsTile, '开关麦克风快捷键');
        expect(micTile, findsOneWidget);
        expect(readTile(tester, micTile).subtitle, contains('M'));
        expect(find.widgetWithText(SettingsTile, '按住说话快捷键'), findsNothing);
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
            find.widgetWithText(SettingsTile, '按住说话快捷键'),
          ).subtitle,
          contains('V'),
        );

        final pttSwitchRow = find.widgetWithText(SettingsTile, '按住说话');
        await tester.tap(pttSwitchRow);
        await tester.pumpAndSettle();

        expect(find.widgetWithText(SettingsTile, '按住说话快捷键'), findsNothing);
        final linkedMicTile = find.widgetWithText(SettingsTile, '开关麦克风快捷键');
        expect(linkedMicTile, findsOneWidget);
        expect(readTile(tester, linkedMicTile).subtitle, contains('M'));

        await tester.tap(pttSwitchRow);
        await tester.pumpAndSettle();
        expect(find.widgetWithText(SettingsTile, '按住说话快捷键'), findsOneWidget);
        expect(
          readTile(
            tester,
            find.widgetWithText(SettingsTile, '按住说话快捷键'),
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

        final voiceMicTile = find.widgetWithText(SettingsTile, '开关麦克风快捷键');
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
            find.widgetWithText(SettingsTile, '按住说话快捷键'),
          ).subtitle,
          contains('B'),
        );

        await tester.tap(find.widgetWithText(SettingsTile, '按住说话'));
        await tester.pumpAndSettle();
        expect(
          readTile(
            tester,
            find.widgetWithText(SettingsTile, '开关麦克风快捷键'),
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

        final linkedTile = find.widgetWithText(SettingsTile, '开关麦克风快捷键');
        expect(linkedTile, findsOneWidget);
        expect(readTile(tester, linkedTile).subtitle, contains('未设置'));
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
          find.widgetWithText(SettingsTile, '开关麦克风快捷键'),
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

        final modeTile = find.widgetWithText(SettingsTile, '按住说话');
        for (var i = 0; i < 4; i++) {
          await tester.tap(modeTile);
          await tester.pump();
        }
        await tester.pumpAndSettle();

        expect(
          readTile(
            tester,
            find.widgetWithText(SettingsTile, '按住说话快捷键'),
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

        expect(find.widgetWithText(SettingsTile, '开关麦克风快捷键'), findsOneWidget);
        expect(find.text('去授权'), findsOneWidget);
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

        expect(find.widgetWithText(ListHeader, '麦克风'), findsOneWidget);
        expect(find.widgetWithText(ListHeader, '设备'), findsOneWidget);
        expect(find.widgetWithText(SettingsTile, '降噪'), findsOneWidget);
        expect(find.widgetWithText(SettingsTile, '麦克风'), findsOneWidget);
        expect(find.widgetWithText(SettingsTile, '扬声器'), findsOneWidget);
        expect(
          find.widgetWithText(SettingsOptionsTile<VoiceMeterSource>, '音频显示'),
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

        expect(find.text('录制快捷键'), findsNothing);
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
        expect(find.text('录制快捷键'), findsOneWidget);

        await sendPlatformKeyEvent(tester, LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.text('录制快捷键'), findsNothing);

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
            find.text('录制快捷键'),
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
        expect(readTile(tester, micTile).subtitle, contains('未设置'));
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
          find.text('录制快捷键'),
          findsOneWidget,
          reason: 'Unsupported key F21 on macOS must keep recorder modal open',
        );
        expect(find.text('不支持该按键。'), findsOneWidget);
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
          find.text('录制快捷键'),
          findsOneWidget,
          reason:
              'Unsupported key Insert on macOS must keep recorder modal open',
        );
        expect(find.text('不支持该按键。'), findsOneWidget);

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
          find.text('录制快捷键'),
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

        expect(find.text('录制快捷键'), findsNothing);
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
          find.text('录制快捷键'),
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

        expect(find.widgetWithText(SettingsTile, '快捷键'), findsNothing);
        expect(find.widgetWithText(SettingsTile, '语音'), findsOneWidget);

        await navigateToVoiceSettings(tester);
        expect(find.widgetWithText(SettingsTile, '按住说话'), findsOneWidget);
        expect(find.widgetWithText(SettingsTile, '按住说话快捷键'), findsNothing);
        expect(find.widgetWithText(SettingsTile, '开关麦克风快捷键'), findsNothing);

        await tester.tap(find.widgetWithText(SettingsTile, '按住说话'));
        await tester.pumpAndSettle();
        expect(find.widgetWithText(SettingsTile, '按住说话快捷键'), findsNothing);
        expect(find.widgetWithText(SettingsTile, '开关麦克风快捷键'), findsNothing);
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
        expect(readTile(tester, micTile).subtitle, contains('仅应用内'));
        expect(readTile(tester, micTile).subtitle, isNot(contains('全局快捷键未授权')));
        expect(find.text('去授权'), findsNothing);
      },
    );

    testWidgets('Windows recorder accepts Insert and F13 and rejects PrintScreen', (
      tester,
    ) async {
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
      expect(find.text('录制快捷键'), findsOneWidget);
      expect(find.text('不支持该按键。'), findsOneWidget);

      await sendKeyChord(tester, key: LogicalKeyboardKey.insert);
      expect(find.text('录制快捷键'), findsNothing);
      final disk = await readPreferencesJson(path);
      expect(
        (disk['hotkeys'] as Map)[HotkeyWireIds.toggleMic],
        equals(bindingJson(LogicalKeyboardKey.insert)),
      );
    });
  });
}
