import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Windows 与 Linux runner 无法在当前 macOS 环境编译或运行，
/// 这里锁定多动作快捷键通道的源码结构，防止平台实现漂移。
void main() {
  group('desktop hotkey runners', () {
    test('macOS runner syncs bindings, tracks pressed keys by keyCode, and removes single-key handlers', () {
      final source = File('macos/Runner/MainFlutterWindow.swift')
          .readAsStringSync();
      for (final pattern in <RegExp>[
        RegExp(r'case "syncBindings"'),
        RegExp(r'case "unregisterAll"'),
        RegExp(r'pressedByKeyCode'),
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

    test('Windows runner syncs bindings, reads live modifiers via GetAsyncKeyState, and removes single-key handlers', () {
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
      expect(
        RegExp(r'GetAsyncKeyState').hasMatch(hookSource),
        isTrue,
        reason: 'Windows keyboard hook must query live modifiers via GetAsyncKeyState',
      );
    });

    test('Linux runner syncs bindings, queries XkbGetState, propagates Portal failures, and cleans timers/tables', () {
      final source = File('linux/runner/my_application.cc').readAsStringSync();
      for (final pattern in <RegExp>[
        RegExp(r'strcmp\(name, "syncBindings"\)'),
        RegExp(r'strcmp\(name, "unregisterAll"\)'),
        RegExp(r'fl_value_lookup_string\(item, "code"\)'),
        RegExp(r'fl_value_lookup_string\(item, "modifiers"\)'),
        RegExp(r'fl_value_set_string_take\(args, "id"'),
        RegExp(r'XkbGetState'),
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
