import 'package:flutter/gestures.dart'
    show
        kBackMouseButton,
        kForwardMouseButton,
        kMiddleMouseButton,
        kPrimaryMouseButton,
        kSecondaryMouseButton;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flspeak/core/hotkeys.dart';

void main() {
  group('HotkeyAction', () {
    test('wireId and allowsModifiers match specification for all actions', () {
      expect(HotkeyAction.values, const <HotkeyAction>[
        HotkeyAction.toggleMic,
        HotkeyAction.toggleSpeaker,
        HotkeyAction.pushToTalk,
        HotkeyAction.toggleAway,
        HotkeyAction.toggleVoiceMode,
        HotkeyAction.disconnect,
        HotkeyAction.toggleScreenShare,
      ]);
      expect(HotkeyAction.toggleMic.wireId, 'toggleMic');
      expect(HotkeyAction.toggleSpeaker.wireId, 'toggleSpeaker');
      expect(HotkeyAction.pushToTalk.wireId, 'pushToTalk');
      expect(HotkeyAction.toggleAway.wireId, 'toggleAway');
      expect(HotkeyAction.toggleVoiceMode.wireId, 'toggleVoiceMode');
      expect(HotkeyAction.disconnect.wireId, 'disconnect');
      expect(HotkeyAction.toggleScreenShare.wireId, 'toggleScreenShare');

      expect(HotkeyAction.toggleMic.allowsModifiers, isTrue);
      expect(HotkeyAction.toggleSpeaker.allowsModifiers, isTrue);
      expect(HotkeyAction.pushToTalk.allowsModifiers, isFalse);
      expect(HotkeyAction.toggleAway.allowsModifiers, isTrue);
      expect(HotkeyAction.toggleVoiceMode.allowsModifiers, isTrue);
      expect(HotkeyAction.disconnect.allowsModifiers, isTrue);
      expect(HotkeyAction.toggleScreenShare.allowsModifiers, isTrue);
    });

    test('fromWireId parses known ids and rejects invalid values', () {
      for (final action in HotkeyAction.values) {
        expect(HotkeyAction.fromWireId(action.wireId), action);
      }
      expect(HotkeyAction.fromWireId('unknown'), isNull);
      expect(HotkeyAction.fromWireId(''), isNull);
      expect(HotkeyAction.fromWireId(null), isNull);
      expect(HotkeyAction.fromWireId(42), isNull);
    });
  });

  group('HotkeyModifiers', () {
    test('bitmask constants and sanitize behave deterministically', () {
      expect(HotkeyModifiers.none, 0);
      expect(HotkeyModifiers.ctrl, 1);
      expect(HotkeyModifiers.shift, 2);
      expect(HotkeyModifiers.alt, 4);
      expect(HotkeyModifiers.meta, 8);
      expect(HotkeyModifiers.allMask, 15);

      expect(HotkeyModifiers.sanitize(0), 0);
      expect(HotkeyModifiers.sanitize(0xFF), HotkeyModifiers.allMask);
      expect(
        HotkeyModifiers.sanitize(HotkeyModifiers.ctrl | (1 << 7)),
        HotkeyModifiers.ctrl,
      );
    });

    test('isModifierKey and maskForModifierKey cover all modifier keys', () {
      final expectedMasks = <LogicalKeyboardKey, int>{
        LogicalKeyboardKey.control: HotkeyModifiers.ctrl,
        LogicalKeyboardKey.controlLeft: HotkeyModifiers.ctrl,
        LogicalKeyboardKey.controlRight: HotkeyModifiers.ctrl,
        LogicalKeyboardKey.shift: HotkeyModifiers.shift,
        LogicalKeyboardKey.shiftLeft: HotkeyModifiers.shift,
        LogicalKeyboardKey.shiftRight: HotkeyModifiers.shift,
        LogicalKeyboardKey.alt: HotkeyModifiers.alt,
        LogicalKeyboardKey.altLeft: HotkeyModifiers.alt,
        LogicalKeyboardKey.altRight: HotkeyModifiers.alt,
        LogicalKeyboardKey.meta: HotkeyModifiers.meta,
        LogicalKeyboardKey.metaLeft: HotkeyModifiers.meta,
        LogicalKeyboardKey.metaRight: HotkeyModifiers.meta,
      };
      for (final entry in expectedMasks.entries) {
        expect(HotkeyModifiers.isModifierKey(entry.key), isTrue);
        expect(HotkeyModifiers.maskForModifierKey(entry.key), entry.value);
      }

      expect(HotkeyModifiers.isModifierKey(LogicalKeyboardKey.fn), isTrue);
      expect(
        HotkeyModifiers.maskForModifierKey(LogicalKeyboardKey.fn),
        HotkeyModifiers.none,
      );

      expect(HotkeyModifiers.isModifierKey(LogicalKeyboardKey.keyA), isFalse);
      expect(HotkeyModifiers.isModifierKey(LogicalKeyboardKey.space), isFalse);
      expect(HotkeyModifiers.isModifierKey(LogicalKeyboardKey.f1), isFalse);
      expect(
        HotkeyModifiers.maskForModifierKey(LogicalKeyboardKey.keyA),
        HotkeyModifiers.none,
      );
    });

    test('fromLogicalKeys combines multiple modifier keys', () {
      final combined = HotkeyModifiers.fromLogicalKeys(
        const <LogicalKeyboardKey>[
          LogicalKeyboardKey.controlLeft,
          LogicalKeyboardKey.shiftRight,
          LogicalKeyboardKey.keyM,
        ],
      );
      expect(combined, HotkeyModifiers.ctrl | HotkeyModifiers.shift);
    });

    testWidgets('fromHardwareKeyboard reads pressed modifier state', (
      tester,
    ) async {
      expect(HotkeyModifiers.fromHardwareKeyboard(), HotkeyModifiers.none);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      expect(
        HotkeyModifiers.fromHardwareKeyboard(),
        HotkeyModifiers.ctrl | HotkeyModifiers.shift,
      );

      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      expect(HotkeyModifiers.fromHardwareKeyboard(), HotkeyModifiers.none);
    });

    test('labels and format respect platform naming', () {
      expect(HotkeyModifiers.labels(HotkeyModifiers.none), isEmpty);
      expect(HotkeyModifiers.format(HotkeyModifiers.none), '');

      const mask =
          HotkeyModifiers.ctrl |
          HotkeyModifiers.alt |
          HotkeyModifiers.shift |
          HotkeyModifiers.meta;
      expect(
        HotkeyModifiers.labels(mask, platform: TargetPlatform.macOS),
        const <String>['Ctrl', 'Alt', 'Shift', 'Cmd'],
      );
      expect(
        HotkeyModifiers.format(mask, platform: TargetPlatform.macOS),
        'Ctrl + Alt + Shift + Cmd',
      );
      expect(
        HotkeyModifiers.labels(mask, platform: TargetPlatform.windows),
        const <String>['Ctrl', 'Alt', 'Shift', 'Meta'],
      );
      expect(
        HotkeyModifiers.format(mask, platform: TargetPlatform.linux),
        'Ctrl + Alt + Shift + Meta',
      );
    });
  });

  group('HotkeyBinding', () {
    test('supports value equality, hashCode, normalization, and matching', () {
      final a = HotkeyBinding(
        keyId: LogicalKeyboardKey.keyM.keyId,
        modifiers: HotkeyModifiers.ctrl | HotkeyModifiers.shift,
      );
      final b = HotkeyBinding(
        keyId: LogicalKeyboardKey.keyM.keyId,
        modifiers: HotkeyModifiers.ctrl | HotkeyModifiers.shift | (1 << 9),
      );
      final c = HotkeyBinding(
        keyId: LogicalKeyboardKey.keyM.keyId,
        modifiers: HotkeyModifiers.alt,
      );

      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(a, isNot(c));
      expect(a.hasModifiers, isTrue);
      expect(
        HotkeyBinding(keyId: LogicalKeyboardKey.keyM.keyId).hasModifiers,
        isFalse,
      );

      expect(
        a.normalized(allowsModifiers: false),
        HotkeyBinding(keyId: LogicalKeyboardKey.keyM.keyId),
      );
      expect(
        b.normalized(allowsModifiers: true).modifiers,
        HotkeyModifiers.ctrl | HotkeyModifiers.shift,
      );

      expect(
        a.matches(
          LogicalKeyboardKey.keyM.keyId,
          HotkeyModifiers.ctrl | HotkeyModifiers.shift,
        ),
        isTrue,
      );
      expect(
        a.matches(LogicalKeyboardKey.keyM.keyId, HotkeyModifiers.ctrl),
        isFalse,
      );
      expect(
        HotkeyBinding(keyId: LogicalKeyboardKey.space.keyId)
            .matches(LogicalKeyboardKey.space.keyId),
        isTrue,
      );
    });

    test('serializes and deserializes with validation', () {
      final binding = HotkeyBinding(
        keyId: LogicalKeyboardKey.f1.keyId,
        modifiers: HotkeyModifiers.ctrl | HotkeyModifiers.meta,
      );
      final json = binding.toJson();
      expect(json, <String, Object?>{
        'keyId': LogicalKeyboardKey.f1.keyId,
        'modifiers': HotkeyModifiers.ctrl | HotkeyModifiers.meta,
      });
      expect(HotkeyBinding.fromJson(json), binding);

      expect(
        HotkeyBinding.fromJson(const <String, dynamic>{'keyId': 65}),
        const HotkeyBinding(keyId: 65),
      );
      expect(
        HotkeyBinding.fromJson(const <String, dynamic>{
          'keyId': 65,
          'modifiers': null,
        }),
        const HotkeyBinding(keyId: 65),
      );

      for (final bad in const <Map<String, dynamic>>[
        <String, dynamic>{},
        <String, dynamic>{'keyId': null},
        <String, dynamic>{'keyId': 0},
        <String, dynamic>{'keyId': -5},
        <String, dynamic>{'keyId': '65'},
        <String, dynamic>{'keyId': 65, 'modifiers': -1},
        <String, dynamic>{'keyId': 65, 'modifiers': 'ctrl'},
      ]) {
        expect(
          () => HotkeyBinding.fromJson(bad),
          throwsA(isA<FormatException>()),
        );
        expect(HotkeyBinding.tryFromJson(bad), isNull);
      }

      expect(HotkeyBinding.tryFromJson('not-a-map'), isNull);
      expect(HotkeyBinding.tryFromJson(const <Object?>[65]), isNull);
      expect(
        HotkeyBinding.tryFromJson(const <Object?, Object?>{
          'keyId': 65,
          'modifiers': 2,
        }),
        const HotkeyBinding(keyId: 65, modifiers: 2),
      );
    });

    test('formatLabel and hotkeyKeyDisplayName render readable labels', () {
      expect(hotkeyKeyDisplayName(LogicalKeyboardKey.space), 'Space');
      expect(hotkeyKeyDisplayName(LogicalKeyboardKey.capsLock), 'Caps Lock');
      expect(hotkeyKeyDisplayName(LogicalKeyboardKey.escape), 'Esc');
      expect(hotkeyKeyDisplayName(LogicalKeyboardKey.keyA), 'A');

      expect(
        HotkeyBinding(
          keyId: LogicalKeyboardKey.keyA.keyId,
          modifiers: HotkeyModifiers.ctrl | HotkeyModifiers.shift,
        ).formatLabel(platform: TargetPlatform.linux),
        'Ctrl + Shift + A',
      );
      expect(
        HotkeyBinding(
          keyId: LogicalKeyboardKey.keyM.keyId,
          modifiers: HotkeyModifiers.meta,
        ).formatLabel(platform: TargetPlatform.macOS),
        'Cmd + M',
      );
      expect(
        HotkeyBinding(keyId: LogicalKeyboardKey.space.keyId)
            .formatLabel(platform: TargetPlatform.windows),
        'Space',
      );
      expect(
        const HotkeyBinding(keyId: 0x12345678)
            .formatLabel(platform: TargetPlatform.windows),
        'Key 0x12345678',
      );
    });
  });

  group('validateHotkeyRecording', () {
    HotkeyRecordingResult validate(
      HotkeyAction action,
      LogicalKeyboardKey key, {
      int modifiers = HotkeyModifiers.none,
      Map<HotkeyAction, HotkeyBinding> bindings =
          const <HotkeyAction, HotkeyBinding>{},
      String operatingSystem = 'macos',
    }) => validateHotkeyRecording(
      action: action,
      key: key,
      modifiers: modifiers,
      bindings: bindings,
      operatingSystem: operatingSystem,
    );

    test('accepts a single key and normalizes unknown modifier bits', () {
      final single = validate(HotkeyAction.toggleMic, LogicalKeyboardKey.keyM);
      expect(single.isSuccess, isTrue);
      expect(
        single.binding,
        HotkeyBinding(keyId: LogicalKeyboardKey.keyM.keyId),
      );

      final combo = validate(
        HotkeyAction.toggleSpeaker,
        LogicalKeyboardKey.keyD,
        modifiers: HotkeyModifiers.ctrl | (1 << 6),
      );
      expect(combo.binding?.modifiers, HotkeyModifiers.ctrl);
    });

    test('rejects modifier-only presses', () {
      for (final key in const <LogicalKeyboardKey>[
        LogicalKeyboardKey.controlLeft,
        LogicalKeyboardKey.shiftLeft,
        LogicalKeyboardKey.altLeft,
        LogicalKeyboardKey.metaLeft,
        LogicalKeyboardKey.fn,
      ]) {
        expect(
          validate(HotkeyAction.toggleMic, key).error,
          HotkeyRecordingError.modifierOnly,
        );
      }
    });

    test('rejects keys the platform keycode table does not cover', () {
      expect(
        validate(
          HotkeyAction.toggleMic,
          LogicalKeyboardKey.printScreen,
          operatingSystem: 'macos',
        ).error,
        HotkeyRecordingError.unsupportedKey,
      );
      expect(
        validate(
          HotkeyAction.toggleMic,
          LogicalKeyboardKey.printScreen,
          operatingSystem: 'windows',
        ).error,
        HotkeyRecordingError.unsupportedKey,
      );
      expect(
        validate(
          HotkeyAction.toggleMic,
          LogicalKeyboardKey.f21,
          operatingSystem: 'macos',
        ).error,
        HotkeyRecordingError.unsupportedKey,
      );
      expect(
        validate(
          HotkeyAction.toggleMic,
          LogicalKeyboardKey.insert,
          operatingSystem: 'macos',
        ).error,
        HotkeyRecordingError.unsupportedKey,
      );
      expect(
        validate(
          HotkeyAction.toggleMic,
          LogicalKeyboardKey.f13,
          operatingSystem: 'android',
        ).error,
        HotkeyRecordingError.unsupportedKey,
        reason: 'Android disables the hotkey subsystem',
      );
      expect(
        validate(
          HotkeyAction.toggleMic,
          LogicalKeyboardKey.keyM,
          operatingSystem: 'android',
        ).error,
        HotkeyRecordingError.unsupportedKey,
      );
      expect(isDesktopHotkeyPlatform(TargetPlatform.windows), isTrue);
      expect(isDesktopHotkeyPlatform(TargetPlatform.macOS), isTrue);
      expect(isDesktopHotkeyPlatform(TargetPlatform.linux), isTrue);
      expect(isDesktopHotkeyPlatform(TargetPlatform.android), isFalse);
      expect(isDesktopHotkeyPlatform(TargetPlatform.iOS), isFalse);
      expect(
        nativeHotkeyCode(LogicalKeyboardKey.keyA, operatingSystem: 'android'),
        isNull,
      );
      expect(
        isSupportedHotkey(LogicalKeyboardKey.keyA, operatingSystem: 'macos'),
        isTrue,
      );
      expect(
        isSupportedHotkey(LogicalKeyboardKey.insert, operatingSystem: 'macos'),
        isFalse,
      );
      expect(
        isSupportedHotkey(
          LogicalKeyboardKey.insert,
          operatingSystem: 'windows',
        ),
        isTrue,
      );
    });

    test('supports numpad keys and F13-F24 per desktop platform with friendly labels', () {
      final numpadKeys = <LogicalKeyboardKey, (int, int, int, String)>{
        LogicalKeyboardKey.numpad0: (0x52, 0x60, 90, 'Numpad 0'),
        LogicalKeyboardKey.numpad1: (0x53, 0x61, 87, 'Numpad 1'),
        LogicalKeyboardKey.numpad2: (0x54, 0x62, 88, 'Numpad 2'),
        LogicalKeyboardKey.numpad3: (0x55, 0x63, 89, 'Numpad 3'),
        LogicalKeyboardKey.numpad4: (0x56, 0x64, 83, 'Numpad 4'),
        LogicalKeyboardKey.numpad5: (0x57, 0x65, 84, 'Numpad 5'),
        LogicalKeyboardKey.numpad6: (0x58, 0x66, 85, 'Numpad 6'),
        LogicalKeyboardKey.numpad7: (0x59, 0x67, 79, 'Numpad 7'),
        LogicalKeyboardKey.numpad8: (0x5B, 0x68, 80, 'Numpad 8'),
        LogicalKeyboardKey.numpad9: (0x5C, 0x69, 81, 'Numpad 9'),
        LogicalKeyboardKey.numpadDecimal: (0x41, 0x6E, 91, 'Numpad .'),
        LogicalKeyboardKey.numpadDivide: (0x4B, 0x6F, 106, 'Numpad /'),
        LogicalKeyboardKey.numpadMultiply: (0x43, 0x6A, 63, 'Numpad *'),
        LogicalKeyboardKey.numpadSubtract: (0x4E, 0x6D, 82, 'Numpad -'),
        LogicalKeyboardKey.numpadAdd: (0x45, 0x6B, 86, 'Numpad +'),
        LogicalKeyboardKey.numpadEnter: (
          0x4C,
          HotkeyNativeCodes.windowsNumpadEnter,
          104,
          'Numpad Enter',
        ),
        LogicalKeyboardKey.numpadEqual: (0x51, 0x92, 125, 'Numpad ='),
      };
      for (final entry in numpadKeys.entries) {
        final (mac, win, linux, label) = entry.value;
        expect(
          nativeHotkeyCode(entry.key, operatingSystem: 'macos'),
          equals(mac),
        );
        expect(
          nativeHotkeyCode(entry.key, operatingSystem: 'windows'),
          equals(win),
        );
        expect(
          nativeHotkeyCode(entry.key, operatingSystem: 'linux'),
          equals(linux),
        );
        expect(HotkeyBinding(keyId: entry.key.keyId).formatLabel(), equals(label));
      }

      final f13To20 = <LogicalKeyboardKey, (int, int, int)>{
        LogicalKeyboardKey.f13: (0x69, 0x7C, 191),
        LogicalKeyboardKey.f14: (0x6B, 0x7D, 192),
        LogicalKeyboardKey.f15: (0x71, 0x7E, 193),
        LogicalKeyboardKey.f16: (0x6A, 0x7F, 194),
        LogicalKeyboardKey.f17: (0x40, 0x80, 195),
        LogicalKeyboardKey.f18: (0x4F, 0x81, 196),
        LogicalKeyboardKey.f19: (0x50, 0x82, 197),
        LogicalKeyboardKey.f20: (0x5A, 0x83, 198),
      };
      for (final entry in f13To20.entries) {
        final (mac, win, linux) = entry.value;
        expect(nativeHotkeyCode(entry.key, operatingSystem: 'macos'), mac);
        expect(nativeHotkeyCode(entry.key, operatingSystem: 'windows'), win);
        expect(nativeHotkeyCode(entry.key, operatingSystem: 'linux'), linux);
      }

      final f21To24 = <LogicalKeyboardKey, (int, int)>{
        LogicalKeyboardKey.f21: (0x84, 199),
        LogicalKeyboardKey.f22: (0x85, 200),
        LogicalKeyboardKey.f23: (0x86, 201),
        LogicalKeyboardKey.f24: (0x87, 202),
      };
      for (final entry in f21To24.entries) {
        final (win, linux) = entry.value;
        expect(nativeHotkeyCode(entry.key, operatingSystem: 'macos'), isNull);
        expect(nativeHotkeyCode(entry.key, operatingSystem: 'windows'), win);
        expect(nativeHotkeyCode(entry.key, operatingSystem: 'linux'), linux);
      }
    });

    test('pushToTalk rejects modifier combos but accepts the bare key', () {
      expect(
        validate(
          HotkeyAction.pushToTalk,
          LogicalKeyboardKey.keyV,
          modifiers: HotkeyModifiers.ctrl,
        ).error,
        HotkeyRecordingError.modifiersNotAllowed,
      );
      expect(
        validate(HotkeyAction.pushToTalk, LogicalKeyboardKey.keyV).binding,
        HotkeyBinding(keyId: LogicalKeyboardKey.keyV.keyId),
      );
    });

    test('detects conflicts by keycode plus modifier mask', () {
      final bindings = <HotkeyAction, HotkeyBinding>{
        HotkeyAction.toggleMic: HotkeyBinding(
          keyId: LogicalKeyboardKey.keyM.keyId,
          modifiers: HotkeyModifiers.ctrl,
        ),
      };
      expect(
        validate(
          HotkeyAction.toggleAway,
          LogicalKeyboardKey.keyM,
          modifiers: HotkeyModifiers.ctrl,
          bindings: bindings,
        ).error,
        HotkeyRecordingError.conflict,
      );
      expect(
        validate(
          HotkeyAction.toggleAway,
          LogicalKeyboardKey.keyM,
          modifiers: HotkeyModifiers.ctrl | HotkeyModifiers.shift,
          bindings: bindings,
        ).isSuccess,
        isTrue,
      );
      expect(
        validate(
          HotkeyAction.toggleMic,
          LogicalKeyboardKey.keyM,
          modifiers: HotkeyModifiers.ctrl,
          bindings: bindings,
        ).isSuccess,
        isTrue,
        reason: 'Rebinding the same action must not conflict with itself',
      );
    });
  });

  group('buildNativeHotkeyBindings', () {
    test('maps actions to native codes and drops unsupported entries', () {
      final bindings = <HotkeyAction, HotkeyBinding>{
        HotkeyAction.toggleMic: HotkeyBinding(
          keyId: LogicalKeyboardKey.keyM.keyId,
          modifiers: HotkeyModifiers.ctrl,
        ),
        HotkeyAction.pushToTalk: HotkeyBinding(
          keyId: LogicalKeyboardKey.space.keyId,
        ),
        HotkeyAction.toggleAway: HotkeyBinding(
          keyId: LogicalKeyboardKey.f21.keyId,
        ),
        HotkeyAction.toggleSpeaker: const HotkeyBinding(keyId: 0x12345678),
      };
      final macos = buildNativeHotkeyBindings(
        bindings,
        operatingSystem: 'macos',
      );
      expect(macos, const <HotkeySyncBinding>[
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
      ]);

      final linux = buildNativeHotkeyBindings(<HotkeyAction, HotkeyBinding>{
        HotkeyAction.toggleMic: HotkeyBinding(
          keyId: LogicalKeyboardKey.keyM.keyId,
        ),
      }, operatingSystem: 'linux');
      expect(linux.single.code, 58);

      final windows = buildNativeHotkeyBindings(<HotkeyAction, HotkeyBinding>{
        HotkeyAction.toggleMic: HotkeyBinding(
          keyId: LogicalKeyboardKey.keyM.keyId,
        ),
      }, operatingSystem: 'windows');
      expect(windows.single.code, 0x4D);
    });

    test(
      'native channel payload carries action id, code, and sanitized mask',
      () {
        final payload = const HotkeySyncBinding(
          action: HotkeyAction.toggleSpeaker,
          code: 0x44,
          modifiers: HotkeyModifiers.shift | (1 << 9),
        ).toChannel();
        expect(payload, <String, Object?>{
          'id': 'toggleSpeaker',
          'code': 0x44,
          'modifiers': HotkeyModifiers.shift,
        });
      },
    );
  });

  group('Mouse side buttons (Mouse 4 / Mouse 5)', () {
    test('synthetic keyIds are positive 32-bit, disjoint from LogicalKeyboardKey, and round-trip JSON', () {
      expect(HotkeyMouseButtons.mouse4KeyId, 0x7F000004);
      expect(HotkeyMouseButtons.mouse5KeyId, 0x7F000005);
      expect(
        LogicalKeyboardKey.findKeyByKeyId(HotkeyMouseButtons.mouse4KeyId),
        isNull,
      );
      expect(
        LogicalKeyboardKey.findKeyByKeyId(HotkeyMouseButtons.mouse5KeyId),
        isNull,
      );
      expect(
        HotkeyMouseButtons.isSupportedKeyId(HotkeyMouseButtons.mouse4KeyId),
        isTrue,
      );
      expect(
        HotkeyMouseButtons.isSupportedKeyId(HotkeyMouseButtons.mouse5KeyId),
        isTrue,
      );
      expect(
        HotkeyMouseButtons.isSupportedKeyId(LogicalKeyboardKey.keyA.keyId),
        isFalse,
      );

      expect(
        HotkeyMouseButtons.keyIdForButtonMask(kBackMouseButton),
        HotkeyMouseButtons.mouse4KeyId,
      );
      expect(
        HotkeyMouseButtons.keyIdForButtonMask(kForwardMouseButton),
        HotkeyMouseButtons.mouse5KeyId,
      );
      expect(
        HotkeyMouseButtons.keyIdForButtonMask(kPrimaryMouseButton),
        isNull,
      );
      expect(
        HotkeyMouseButtons.keyIdForButtonMask(kSecondaryMouseButton),
        isNull,
      );
      expect(HotkeyMouseButtons.keyIdForButtonMask(kMiddleMouseButton), isNull);
      expect(
        HotkeyMouseButtons.keyIdsForButtonMask(
          kPrimaryMouseButton | kBackMouseButton | kForwardMouseButton,
        ),
        const <int>[
          HotkeyMouseButtons.mouse4KeyId,
          HotkeyMouseButtons.mouse5KeyId,
        ],
      );

      const mouse4 = HotkeyBinding(keyId: HotkeyMouseButtons.mouse4KeyId);
      const ctrlMouse5 = HotkeyBinding(
        keyId: HotkeyMouseButtons.mouse5KeyId,
        modifiers: HotkeyModifiers.ctrl,
      );
      expect(HotkeyBinding.fromJson(mouse4.toJson()), mouse4);
      expect(HotkeyBinding.tryFromJson(ctrlMouse5.toJson()), ctrlMouse5);
    });

    test('formatLabel renders Mouse 4 and Mouse 5 with optional modifiers', () {
      expect(
        const HotkeyBinding(keyId: HotkeyMouseButtons.mouse4KeyId)
            .formatLabel(platform: TargetPlatform.windows),
        'Mouse 4',
      );
      expect(
        const HotkeyBinding(keyId: HotkeyMouseButtons.mouse5KeyId)
            .formatLabel(platform: TargetPlatform.linux),
        'Mouse 5',
      );
      expect(
        const HotkeyBinding(
          keyId: HotkeyMouseButtons.mouse4KeyId,
          modifiers: HotkeyModifiers.ctrl,
        ).formatLabel(platform: TargetPlatform.windows),
        'Ctrl + Mouse 4',
      );
      expect(
        const HotkeyBinding(
          keyId: HotkeyMouseButtons.mouse5KeyId,
          modifiers: HotkeyModifiers.meta | HotkeyModifiers.shift,
        ).formatLabel(platform: TargetPlatform.macOS),
        'Shift + Cmd + Mouse 5',
      );
    });

    test('nativeHotkeyCodeForKeyId isolates codes across Windows, macOS, Linux, and disables Android', () {
      expect(
        nativeHotkeyCodeForKeyId(
          HotkeyMouseButtons.mouse4KeyId,
          operatingSystem: 'windows',
        ),
        0x05,
      );
      expect(
        nativeHotkeyCodeForKeyId(
          HotkeyMouseButtons.mouse5KeyId,
          operatingSystem: 'windows',
        ),
        0x06,
      );
      expect(
        nativeHotkeyCodeForKeyId(
          HotkeyMouseButtons.mouse4KeyId,
          operatingSystem: 'macos',
        ),
        0x10003,
      );
      expect(
        nativeHotkeyCodeForKeyId(
          HotkeyMouseButtons.mouse5KeyId,
          operatingSystem: 'macos',
        ),
        0x10004,
      );
      expect(
        nativeHotkeyCodeForKeyId(
          HotkeyMouseButtons.mouse4KeyId,
          operatingSystem: 'linux',
        ),
        0x10008,
      );
      expect(
        nativeHotkeyCodeForKeyId(
          HotkeyMouseButtons.mouse5KeyId,
          operatingSystem: 'linux',
        ),
        0x10009,
      );
      for (final nonDesktop in const <String>['android', 'ios', 'fuchsia']) {
        expect(
          nativeHotkeyCodeForKeyId(
            HotkeyMouseButtons.mouse4KeyId,
            operatingSystem: nonDesktop,
          ),
          isNull,
        );
        expect(
          nativeHotkeyCodeForKeyId(
            HotkeyMouseButtons.mouse5KeyId,
            operatingSystem: nonDesktop,
          ),
          isNull,
        );
      }
      expect(isDesktopHotkeyPlatform(TargetPlatform.android), isFalse);
    });

    test('validateHotkeyKeyIdRecording enforces modifier, conflict, and platform rules for side buttons', () {
      final pushToTalkMouse4 = validateHotkeyKeyIdRecording(
        action: HotkeyAction.pushToTalk,
        keyId: HotkeyMouseButtons.mouse4KeyId,
        modifiers: HotkeyModifiers.none,
        bindings: const <HotkeyAction, HotkeyBinding>{},
        operatingSystem: 'macos',
      );
      expect(pushToTalkMouse4.isSuccess, isTrue);
      expect(
        pushToTalkMouse4.binding,
        const HotkeyBinding(keyId: HotkeyMouseButtons.mouse4KeyId),
      );

      final pushToTalkWithMod = validateHotkeyKeyIdRecording(
        action: HotkeyAction.pushToTalk,
        keyId: HotkeyMouseButtons.mouse4KeyId,
        modifiers: HotkeyModifiers.ctrl,
        bindings: const <HotkeyAction, HotkeyBinding>{},
        operatingSystem: 'windows',
      );
      expect(pushToTalkWithMod.error, HotkeyRecordingError.modifiersNotAllowed);

      final ctrlMouse4 = validateHotkeyKeyIdRecording(
        action: HotkeyAction.toggleMic,
        keyId: HotkeyMouseButtons.mouse4KeyId,
        modifiers: HotkeyModifiers.ctrl,
        bindings: const <HotkeyAction, HotkeyBinding>{
          HotkeyAction.pushToTalk: HotkeyBinding(
            keyId: HotkeyMouseButtons.mouse4KeyId,
          ),
        },
        operatingSystem: 'linux',
      );
      expect(ctrlMouse4.isSuccess, isTrue);
      expect(
        ctrlMouse4.binding,
        const HotkeyBinding(
          keyId: HotkeyMouseButtons.mouse4KeyId,
          modifiers: HotkeyModifiers.ctrl,
        ),
      );

      final conflict = validateHotkeyKeyIdRecording(
        action: HotkeyAction.toggleSpeaker,
        keyId: HotkeyMouseButtons.mouse4KeyId,
        modifiers: HotkeyModifiers.ctrl,
        bindings: const <HotkeyAction, HotkeyBinding>{
          HotkeyAction.toggleMic: HotkeyBinding(
            keyId: HotkeyMouseButtons.mouse4KeyId,
            modifiers: HotkeyModifiers.ctrl,
          ),
        },
        operatingSystem: 'windows',
      );
      expect(conflict.error, HotkeyRecordingError.conflict);

      final androidRejected = validateHotkeyKeyIdRecording(
        action: HotkeyAction.toggleMic,
        keyId: HotkeyMouseButtons.mouse4KeyId,
        modifiers: HotkeyModifiers.none,
        bindings: const <HotkeyAction, HotkeyBinding>{},
        operatingSystem: 'android',
      );
      expect(androidRejected.error, HotkeyRecordingError.unsupportedKey);
    });

    test('buildNativeHotkeyBindings retains synthetic Mouse 4/5 bindings alongside keyboard keys', () {
      final bindings = <HotkeyAction, HotkeyBinding>{
        HotkeyAction.pushToTalk: const HotkeyBinding(
          keyId: HotkeyMouseButtons.mouse4KeyId,
        ),
        HotkeyAction.toggleMic: const HotkeyBinding(
          keyId: HotkeyMouseButtons.mouse5KeyId,
          modifiers: HotkeyModifiers.ctrl,
        ),
        HotkeyAction.toggleAway: HotkeyBinding(
          keyId: LogicalKeyboardKey.keyL.keyId,
          modifiers: HotkeyModifiers.alt,
        ),
      };

      expect(
        buildNativeHotkeyBindings(bindings, operatingSystem: 'windows'),
        const <HotkeySyncBinding>[
          HotkeySyncBinding(
            action: HotkeyAction.pushToTalk,
            code: 0x05,
            modifiers: HotkeyModifiers.none,
          ),
          HotkeySyncBinding(
            action: HotkeyAction.toggleMic,
            code: 0x06,
            modifiers: HotkeyModifiers.ctrl,
          ),
          HotkeySyncBinding(
            action: HotkeyAction.toggleAway,
            code: 0x4C,
            modifiers: HotkeyModifiers.alt,
          ),
        ],
      );

      expect(
        buildNativeHotkeyBindings(bindings, operatingSystem: 'macos'),
        const <HotkeySyncBinding>[
          HotkeySyncBinding(
            action: HotkeyAction.pushToTalk,
            code: 0x10003,
            modifiers: HotkeyModifiers.none,
          ),
          HotkeySyncBinding(
            action: HotkeyAction.toggleMic,
            code: 0x10004,
            modifiers: HotkeyModifiers.ctrl,
          ),
          HotkeySyncBinding(
            action: HotkeyAction.toggleAway,
            code: 0x25,
            modifiers: HotkeyModifiers.alt,
          ),
        ],
      );

      expect(
        buildNativeHotkeyBindings(bindings, operatingSystem: 'linux'),
        const <HotkeySyncBinding>[
          HotkeySyncBinding(
            action: HotkeyAction.pushToTalk,
            code: 0x10008,
            modifiers: HotkeyModifiers.none,
          ),
          HotkeySyncBinding(
            action: HotkeyAction.toggleMic,
            code: 0x10009,
            modifiers: HotkeyModifiers.ctrl,
          ),
          HotkeySyncBinding(
            action: HotkeyAction.toggleAway,
            code: 46,
            modifiers: HotkeyModifiers.alt,
          ),
        ],
      );

      expect(
        buildNativeHotkeyBindings(bindings, operatingSystem: 'android'),
        isEmpty,
      );
    });
  });
}
