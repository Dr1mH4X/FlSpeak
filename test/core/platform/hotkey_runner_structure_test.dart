import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Windows 与 Linux runner 无法在当前 macOS 环境编译或运行，
/// 这里锁定多动作快捷键通道的源码结构，防止平台实现漂移。
void main() {
  group('desktop hotkey runners', () {
    test('macOS runner syncs bindings with on-demand mouse event mask, tracks pressed keys by Int code, and removes single-key handlers', () {
      final source = File('macos/Runner/MainFlutterWindow.swift')
          .readAsStringSync();
      for (final pattern in <RegExp>[
        RegExp(r'case "syncBindings"'),
        RegExp(r'case "unregisterAll"'),
        RegExp(r'pressedByKeyCode:\s*\[Int:\s*String\]'),
        RegExp(r'eventMask:\s*CGEventMask'),
        RegExp(r'requiredEventMask'),
        RegExp(r'otherMouseDown'),
        RegExp(r'otherMouseUp'),
        RegExp(r'mouseEventButtonNumber'),
        RegExp(r'0x10000'),
        RegExp(r'flagForFlagsChangedKey'),
        RegExp(r'raw\["code"\]'),
        RegExp(r'raw\["modifiers"\]'),
        RegExp(r'invokeMethod\("onKeyDown", arguments: \["id":'),
        RegExp(r'invokeMethod\("onKeyUp", arguments: \["id":'),
      ]) {
        expect(
          pattern.hasMatch(source),
          isTrue,
          reason: 'macOS runner must match $pattern',
        );
      }
      expect(
        RegExp(r'case "register":|case "unregister":').hasMatch(source),
        isFalse,
        reason: 'macOS runner must not retain single-key register handlers',
      );
    });

    test('Windows runner syncs bindings, installs WH_MOUSE_LL on demand with fast-path guard, reads live modifiers via GetAsyncKeyState, and removes single-key handlers', () {
      final windowSource = File('windows/runner/flutter_window.cpp')
          .readAsStringSync();
      final hookSource = File('windows/runner/keyboard_hook.cpp')
          .readAsStringSync();
      for (final pattern in <RegExp>[
        RegExp(r'call\.method_name\(\) == "syncBindings"'),
        RegExp(r'call\.method_name\(\) == "unregisterAll"'),
        RegExp(r'name == "code"'),
        RegExp(r'name == "modifiers"'),
        RegExp(r'EncodableValue\("id"\)'),
        RegExp(r'"onKeyDown"'),
        RegExp(r'"onKeyUp"'),
      ]) {
        expect(
          pattern.hasMatch(windowSource),
          isTrue,
          reason: 'Windows runner must match $pattern',
        );
      }
      expect(
        RegExp(
          r'call\.method_name\(\) == "register"|call\.method_name\(\) == "unregister"',
        ).hasMatch(windowSource),
        isFalse,
        reason: 'Windows runner must not retain single-key register handlers',
      );
      for (final pattern in <RegExp>[
        RegExp(r'GetAsyncKeyState'),
        RegExp(r'WH_KEYBOARD_LL'),
        RegExp(r'WH_MOUSE_LL'),
        RegExp(r'LowLevelMouseProc'),
        RegExp(r'WM_XBUTTONDOWN'),
        RegExp(r'WM_XBUTTONUP'),
        RegExp(r'HIWORD\(info->mouseData\)'),
        RegExp(r'VK_XBUTTON1'),
        RegExp(r'VK_XBUTTON2'),
        RegExp(r'if\s*\(need_keyboard\)'),
        RegExp(r'if\s*\(need_mouse\)'),
      ]) {
        expect(
          pattern.hasMatch(hookSource),
          isTrue,
          reason: 'Windows hook must match $pattern',
        );
      }
    });

    test('Linux runner syncs bindings with on-demand X11 mouse masks, queries XkbGetState, downgrades Wayland side buttons to unsupportedPlatform, and cleans timers/tables', () {
      final source = File('linux/runner/my_application.cc').readAsStringSync();
      for (final pattern in <RegExp>[
        RegExp(r'strcmp\(name, "syncBindings"\)'),
        RegExp(r'strcmp\(name, "unregisterAll"\)'),
        RegExp(r'fl_value_lookup_string\(item, "code"\)'),
        RegExp(r'fl_value_lookup_string\(item, "modifiers"\)'),
        RegExp(r'fl_value_set_string_take\(args, "id"'),
        RegExp(r'XkbGetState'),
        RegExp(r'XI_RawButtonPress'),
        RegExp(r'XI_RawButtonRelease'),
        RegExp(r'XIClearMask\(mask_bytes,\s*XI_RawButtonPress\)'),
        RegExp(r'XIClearMask\(mask_bytes,\s*XI_RawButtonRelease\)'),
        RegExp(r'kMouseCodeNamespace\s*=\s*0x10000u'),
        RegExp(r'kX11MouseButton4\s*=\s*8u'),
        RegExp(r'kX11MouseButton5\s*=\s*9u'),
        RegExp(r'g_strdup\("unsupportedPlatform"\)'),
        RegExp(r'g_source_remove'),
        RegExp(r'g_hash_table_unref'),
        RegExp(r'make_hotkey_result\(FALSE, reason, has_code, code\)'),
        RegExp(r'"onKeyDown"'),
        RegExp(r'"onKeyUp"'),
      ]) {
        expect(
          pattern.hasMatch(source),
          isTrue,
          reason: 'Linux runner must match $pattern',
        );
      }
      expect(
        RegExp(r'strcmp\(name, "register"\)|strcmp\(name, "unregister"\)')
            .hasMatch(source),
        isFalse,
        reason: 'Linux runner must not retain single-key register handlers',
      );
    });
  });
}
