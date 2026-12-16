import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Windows 与 Linux runner 无法在当前 macOS 环境编译或运行，
/// 这里锁定桌面三端 `flspeak/window` 可见性与最小化信号的源码结构，防止平台实现漂移。
void main() {
  group('desktop window visibility runners', () {
    test('Windows runner tracks pre-first-frame guard, emits minimize/restore/hide/show, and answers isMinimized/isVisible', () {
      final header = File('windows/runner/window_controller.h')
          .readAsStringSync();
      final controller = File('windows/runner/window_controller.cpp')
          .readAsStringSync();
      final window = File('windows/runner/flutter_window.cpp')
          .readAsStringSync();

      expect(
        RegExp(r'bool has_shown_once_\s*=\s*false').hasMatch(header),
        isTrue,
      );

      for (final pattern in <RegExp>[
        RegExp(r'message == WM_SHOWWINDOW'),
        RegExp(r'has_shown_once_ = true'),
        RegExp(r'emit_event_\("minimize"\)'),
        RegExp(r'emit_event_\("restore"\)'),
        RegExp(r'emit_event_\("hide"\)'),
        RegExp(r'emit_event_\("show"\)'),
      ]) {
        expect(
          pattern.hasMatch(controller),
          isTrue,
          reason: 'Windows WindowController must match $pattern',
        );
      }

      // WM_SIZE 里的最小化与最小化恢复不受 !is_fullscreen_ 拦截，仅最大化分支受其约束。
      final wmSizeMatch = RegExp(
        r'message == WM_SIZE\)([\s\S]*?)else if \(message == WM_PAINT\)',
      ).firstMatch(controller);
      expect(
        wmSizeMatch,
        isNotNull,
        reason: 'Windows WindowController must handle WM_SIZE',
      );
      final wmSizeBody = wmSizeMatch!.group(1)!;
      expect(
        RegExp(r'if \(!is_fullscreen_\)\s*\{\s*if \(wparam == SIZE_MAXIMIZED\)')
            .hasMatch(wmSizeBody),
        isFalse,
        reason: 'SIZE_MINIMIZED and minimize restore must not be wrapped inside !is_fullscreen_',
      );
      expect(
        RegExp(
          r'if \(wparam == SIZE_MINIMIZED\)[\s\S]*?emit_event_\("minimize"\)',
        ).hasMatch(wmSizeBody),
        isTrue,
        reason: 'WM_SIZE must handle SIZE_MINIMIZED unconditionally',
      );
      expect(
        RegExp(
          r'if \(last_state_ == WindowState::kMinimized\)\s*\{\s*emit_event_\("restore"\)',
        ).hasMatch(wmSizeBody),
        isTrue,
        reason: 'WM_SIZE must restore from kMinimized unconditionally',
      );

      for (final pattern in <RegExp>[
        RegExp(r'method == "isMinimized"'),
        RegExp(r'method == "isVisible"'),
        RegExp(r'window_controller_\.IsMinimized\(\)'),
        RegExp(r'window_controller_\.IsVisible\(\)'),
      ]) {
        expect(
          pattern.hasMatch(window),
          isTrue,
          reason: 'Windows FlutterWindow must match $pattern',
        );
      }
    });

    test('macOS runner tracks miniaturize/hide/orderOut with pre-first-frame guard and answers isMinimized/isVisible', () {
      final source = File('macos/Runner/MainFlutterWindow.swift')
          .readAsStringSync();
      for (final pattern in <RegExp>[
        RegExp(r'hasShownOnce\s*=\s*false'),
        RegExp(r'NSWindow\.didMiniaturizeNotification'),
        RegExp(r'NSWindow\.didDeminiaturizeNotification'),
        RegExp(r'NSWindow\.didChangeOcclusionStateNotification'),
        RegExp(r'NSApplication\.didHideNotification'),
        RegExp(r'NSApplication\.didUnhideNotification'),
        RegExp(r'override func order\('),
        RegExp(r'override func orderOut\('),
        RegExp(r'emitWindowEvent\(minimized \? "minimize" : "restore"\)'),
        RegExp(r'emitWindowEvent\(visible \? "show" : "hide"\)'),
        RegExp(r'case "isMinimized":'),
        RegExp(r'case "isVisible":'),
        RegExp(r'case "setFullScreen":'),
        RegExp(r'self\.toggleFullScreen\(nil\)'),
      ]) {
        expect(
          pattern.hasMatch(source),
          isTrue,
          reason: 'macOS MainFlutterWindow must match $pattern',
        );
      }
    });

    test('Linux runner derives window visibility from a single compute_linux_window_visible source of truth across callbacks and queries', () {
      final source = File('linux/runner/my_application.cc').readAsStringSync();
      for (final pattern in <RegExp>[
        RegExp(r'"flspeak/window"'),
        RegExp(r'gboolean window_shown_once;'),
        RegExp(r'gboolean window_withdrawn;'),
        RegExp(r'compute_linux_window_visible\(MyApplication\* self\)'),
        RegExp(r'gtk_widget_get_visible\(widget\)'),
        RegExp(r'gtk_widget_get_mapped\(widget\)'),
        RegExp(r'gdk_window_get_state\(gdk_window\)'),
        RegExp(r'GDK_WINDOW_STATE_WITHDRAWN'),
        RegExp(r'GDK_WINDOW_STATE_ICONIFIED'),
        RegExp(r'"window-state-event"'),
        RegExp(r'g_signal_connect\(window, "map", G_CALLBACK\(window_map_cb\)'),
        RegExp(
          r'g_signal_connect\(window, "unmap", G_CALLBACK\(window_visibility_cb\)',
        ),
        RegExp(
          r'emit_window_event\(self, minimized \? "minimize" : "restore"\)',
        ),
        RegExp(r'emit_window_event\(self, visible \? "show" : "hide"\)'),
        RegExp(
          r'respond_window_bool\(call, compute_linux_window_visible\(self\)\)',
        ),
        RegExp(r'strcmp\(name, "isMinimized"\)'),
        RegExp(r'strcmp\(name, "isVisible"\)'),
        RegExp(r'strcmp\(name, "isMaximized"\)'),
        RegExp(r'strcmp\(name, "isFullScreen"\)'),
        RegExp(r'strcmp\(name, "setFullScreen"\) == 0'),
        RegExp(r'gtk_window_fullscreen\(self->main_window\)'),
        RegExp(r'gtk_window_unfullscreen\(self->main_window\)'),
        RegExp(r'strcmp\(name, "isAlwaysOnTop"\)'),
      ]) {
        expect(
          pattern.hasMatch(source),
          isTrue,
          reason: 'Linux my_application.cc must match $pattern',
        );
      }
      expect(
        RegExp(r'sync_linux_window_visibility\(self,\s*[^)]+,\s*[^)]+\)')
            .hasMatch(source),
        isFalse,
        reason: 'Linux callbacks must not pass hardcoded visibility booleans to sync_linux_window_visibility',
      );
    });
  });
}
