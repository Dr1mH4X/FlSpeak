import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flspeak/core/hotkeys.dart';

void main() {
  test(
    'every supported Linux keyboard keycode has a Portal trigger entry in my_application.cc',
    () {
      final linuxSource = File(
        'linux/runner/my_application.cc',
      ).readAsStringSync();
      final fnStart = linuxSource.indexOf('keycode_to_portal_trigger(');
      expect(fnStart, greaterThanOrEqualTo(0));
      final fnEnd = linuxSource.indexOf('portal_trigger_with_modifiers(', fnStart);
      expect(fnEnd, greaterThan(fnStart));
      final switchBody = linuxSource.substring(fnStart, fnEnd);

      final portalCases = <int>{
        for (final match in RegExp(r'case\s+(\d+):').allMatches(switchBody))
          int.parse(match.group(1)!),
      };

      final missing = <int>[];
      for (final keyId in supportedHotkeyKeyIds()) {
        if (HotkeyMouseButtons.isSupportedKeyId(keyId)) {
          continue;
        }
        final linuxCode = nativeHotkeyCodeForKeyId(
          keyId,
          operatingSystem: 'linux',
        );
        if (linuxCode != null &&
            linuxCode < HotkeyMouseButtons.nativeCodeOffset &&
            !portalCases.contains(linuxCode)) {
          missing.add(linuxCode);
        }
      }
      expect(
        missing,
        isEmpty,
        reason: 'Missing Linux Portal trigger mappings for X11 keycodes: $missing',
      );
    },
  );

  test(
    'Windows keyboard hook defines extended numpad Enter code matching HotkeyNativeCodes',
    () {
      final hookSource = File(
        'windows/runner/keyboard_hook.cpp',
      ).readAsStringSync();
      expect(hookSource, contains('0x10000 | VK_RETURN'));
      expect(hookSource, contains('LLKHF_EXTENDED'));
      expect(
        nativeHotkeyCode(
          LogicalKeyboardKey.numpadEnter,
          operatingSystem: 'windows',
        ),
        equals(HotkeyNativeCodes.windowsNumpadEnter),
      );
    },
  );
}
