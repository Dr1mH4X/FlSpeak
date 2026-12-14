import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Locks native headless tray engine unload, dynamic C-ABI pinning with zero link
/// dependency on flspeak_ffi, OS idle-page memory reclamation, null-safety guards,
/// and headless global hotkey retention across macOS, Windows, and Linux runners.
void main() {
  const abiSymbols = <String>[
    'flspeak_headless_set_tray_callback',
    'flspeak_headless_set_active',
    'flspeak_headless_get_tray_snapshot_json',
    'flspeak_headless_free_string',
    'flspeak_headless_dispatch_hotkey',
    'flspeak_headless_dispatch_tray_action',
    'flspeak_headless_shutdown',
  ];

  group('headless tray runner structure', () {
    test('macOS runner pins flspeak_ffi with RTLD_NODELETE, has zero link dependency, reclaims memory, calls shutDownEngine, and retains CGEventTap hotkeys', () {
      final bridge = File('macos/Runner/HeadlessBridge.swift')
          .readAsStringSync();
      final window = File('macos/Runner/MainFlutterWindow.swift')
          .readAsStringSync();
      final delegate = File('macos/Runner/AppDelegate.swift')
          .readAsStringSync();
      final pbxproj = File('macos/Runner.xcodeproj/project.pbxproj')
          .readAsStringSync();

      expect(pbxproj.contains('HeadlessBridge.swift'), isTrue);
      expect(
        pbxproj.contains('flspeak_ffi'),
        isFalse,
        reason: 'macOS Xcode project must not link flspeak_ffi at build time',
      );

      for (final symbol in abiSymbols) {
        expect(
          bridge.contains(symbol),
          isTrue,
          reason: 'macOS HeadlessBridge.swift must resolve $symbol',
        );
      }
      for (final pattern in <RegExp>[
        RegExp(r'RTLD_NODELETE'),
        RegExp(r'dladdr\('),
        RegExp(r'dlopen\('),
        RegExp(r'dlsym\('),
        RegExp(r'_dyld_image_count\('),
        RegExp(r'malloc_zone_pressure_relief\('),
      ]) {
        expect(
          pattern.hasMatch(bridge),
          isTrue,
          reason: 'macOS HeadlessBridge.swift must match $pattern',
        );
      }

      for (final pattern in <RegExp>[
        RegExp(r'case "canUnloadEngine":'),
        RegExp(r'case "unloadEngine":'),
        RegExp(r'isEligibleForEngineUnload\('),
        RegExp(r'pressedByKeyCode\.isEmpty'),
        RegExp(r'headlessBridge\.ensureBound\(\)'),
        RegExp(r'engine\.shutDownEngine\(\)'),
        RegExp(r'attachFlutterEngine\(preserveFrame:\s*true\)'),
        RegExp(r'headlessBridge\.setActive\(true\)'),
        RegExp(r'headlessBridge\.reclaimMemory\(\)'),
        RegExp(r'WeakTrayCallbackBox'),
        RegExp(r'trayCallbackLock'),
        RegExp(r'trayCallbackTargets'),
        RegExp(r'registerHeadlessTrayCallback\(\)'),
        RegExp(r'unregisterHeadlessTrayCallback\(\)'),
        RegExp(
          r'if isEngineUnloaded\s*\{[\s\S]*?headlessBridge\.dispatchHotkey\(',
        ),
        RegExp(
          r'if isEngineUnloaded\s*\{[\s\S]*?headlessBridge\.dispatchTrayAction\(',
        ),
      ]) {
        expect(
          pattern.hasMatch(window),
          isTrue,
          reason: 'macOS MainFlutterWindow.swift must match $pattern',
        );
      }
      final trayCallbackSection = RegExp(
        r'private func registerHeadlessTrayCallback\(\)[\s\S]*?private func unregisterHeadlessTrayCallback\(\)',
      ).firstMatch(window);
      expect(
        trayCallbackSection,
        isNotNull,
        reason:
            'macOS MainFlutterWindow must define registerHeadlessTrayCallback',
      );
      expect(
        trayCallbackSection!
            .group(0)!
            .contains('Unmanaged<MainFlutterWindow>.fromOpaque('),
        isFalse,
        reason: 'macOS headless tray callback must validate window liveness via weak token table instead of raw unretained pointer cast',
      );

      for (final pattern in <RegExp>[
        RegExp(r'if window\.isEngineUnloaded'),
        RegExp(r'shutdownHeadlessForTermination\(\)'),
        RegExp(r'window\.showFromTray\(\)'),
      ]) {
        expect(
          pattern.hasMatch(delegate),
          isTrue,
          reason: 'macOS AppDelegate.swift must match $pattern',
        );
      }
    });

    test('Windows runner pins flspeak_ffi.dll with GET_MODULE_HANDLE_EX_FLAG_PIN, has zero CMake link dependency, reclaims memory, guards WM_FONTCHANGE/child handles, and retains WH_KEYBOARD_LL hotkeys', () {
      final bridgeHeader = File('windows/runner/headless_bridge.h')
          .readAsStringSync();
      final bridgeSource = File('windows/runner/headless_bridge.cpp')
          .readAsStringSync();
      final windowHeader = File('windows/runner/flutter_window.h')
          .readAsStringSync();
      final windowSource = File('windows/runner/flutter_window.cpp')
          .readAsStringSync();
      final win32Header = File('windows/runner/win32_window.h')
          .readAsStringSync();
      final win32Source = File('windows/runner/win32_window.cpp')
          .readAsStringSync();
      final ctrlHeader = File('windows/runner/window_controller.h')
          .readAsStringSync();
      final ctrlSource = File('windows/runner/window_controller.cpp')
          .readAsStringSync();
      final hookHeader = File('windows/runner/keyboard_hook.h')
          .readAsStringSync();
      final hookSource = File('windows/runner/keyboard_hook.cpp')
          .readAsStringSync();
      final cmake = File('windows/runner/CMakeLists.txt').readAsStringSync();

      expect(cmake.contains('"headless_bridge.cpp"'), isTrue);
      expect(
        cmake.contains('flspeak_ffi'),
        isFalse,
        reason:
            'Windows CMakeLists.txt must not link flspeak_ffi at build time',
      );

      expect(bridgeHeader.contains('class HeadlessBridge'), isTrue);
      for (final symbol in abiSymbols) {
        expect(
          bridgeSource.contains(symbol),
          isTrue,
          reason: 'Windows headless_bridge.cpp must resolve $symbol',
        );
      }
      for (final pattern in <RegExp>[
        RegExp(r'GET_MODULE_HANDLE_EX_FLAG_PIN'),
        RegExp(r'GetModuleHandleExW\('),
        RegExp(r'L"flspeak_ffi\.dll"'),
        RegExp(r'GetProcAddress\('),
        RegExp(r'_heapmin\(\)'),
        RegExp(r'SetProcessWorkingSetSizeEx\('),
      ]) {
        expect(
          pattern.hasMatch(bridgeSource),
          isTrue,
          reason: 'Windows headless_bridge.cpp must match $pattern',
        );
      }

      expect(windowHeader.contains('CanUnloadEngineNow()'), isTrue);
      expect(windowHeader.contains('RebuildFlutterEngine()'), isTrue);
      for (final pattern in <RegExp>[
        RegExp(r'method == "canUnloadEngine"'),
        RegExp(r'method == "unloadEngine"'),
        RegExp(r'keyboard_hook_\.HasPressedKeys\(\)'),
        RegExp(r'headless_bridge_\.EnsureBound\(\)'),
        RegExp(r'ClearMethodChannels\(\)'),
        RegExp(r'window_controller_\.SetView\(nullptr\)'),
        RegExp(r'ClearChildContent\(\)'),
        RegExp(r'flutter_controller_\.reset\(\)'),
        RegExp(r'headless_bridge_\.SetActive\(true\)'),
        RegExp(r'headless_bridge_\.ReclaimMemory\(\)'),
        RegExp(
          r'if \(engine_unloaded_\)\s*\{\s*headless_bridge_\.DispatchHotkey\(',
        ),
        RegExp(
          r'case WM_FONTCHANGE:\s*if\s*\(flutter_controller_\s*&&\s*flutter_controller_->engine\(\)\)\s*\{\s*flutter_controller_->engine\(\)->ReloadSystemFonts\(\);',
        ),
      ]) {
        expect(
          pattern.hasMatch(windowSource),
          isTrue,
          reason: 'Windows flutter_window.cpp must match $pattern',
        );
      }

      expect(win32Header.contains('void ClearChildContent();'), isTrue);
      expect(
        RegExp(
          r'case WM_SIZE:[\s\S]*?if \(child_content_ != nullptr && ::IsWindow\(child_content_\)\)',
        ).hasMatch(win32Source),
        isTrue,
      );
      expect(
        RegExp(
          r'case WM_ACTIVATE:\s*if \(child_content_ != nullptr && ::IsWindow\(child_content_\)\)',
        ).hasMatch(win32Source),
        isTrue,
      );

      expect(ctrlHeader.contains('void SetView(HWND view);'), isTrue);
      expect(
        RegExp(r'if \(view_ == nullptr\)[\s\S]*?return std::nullopt;')
            .hasMatch(ctrlSource),
        isTrue,
      );

      expect(hookHeader.contains('bool HasPressedKeys() const;'), isTrue);
      expect(hookSource.contains('return !g_pressed_by_vk.empty();'), isTrue);
    });

    test('Linux runner pins libflspeak_ffi.so with RTLD_NODELETE, has zero CMake link dependency, reclaims memory with malloc_trim, holds GApplication, and retains X11/Portal hotkeys', () {
      final bridgeHeader = File('linux/runner/headless_bridge.h')
          .readAsStringSync();
      final bridgeSource = File('linux/runner/headless_bridge.cc')
          .readAsStringSync();
      final appSource = File('linux/runner/my_application.cc')
          .readAsStringSync();
      final cmake = File('linux/runner/CMakeLists.txt').readAsStringSync();

      expect(cmake.contains('"headless_bridge.cc"'), isTrue);
      expect(cmake.contains('CMAKE_DL_LIBS'), isTrue);
      expect(
        cmake.contains('flspeak_ffi'),
        isFalse,
        reason: 'Linux CMakeLists.txt must not link flspeak_ffi at build time',
      );

      expect(bridgeHeader.contains('class HeadlessBridge'), isTrue);
      for (final symbol in abiSymbols) {
        expect(
          bridgeSource.contains(symbol),
          isTrue,
          reason: 'Linux headless_bridge.cc must resolve $symbol',
        );
      }
      for (final pattern in <RegExp>[
        RegExp(r'RTLD_NODELETE'),
        RegExp(r'dlsym\('),
        RegExp(r'dladdr\('),
        RegExp(r'dl_iterate_phdr\('),
        RegExp(r'dlopen\('),
        RegExp(r'malloc_trim\(0\)'),
      ]) {
        expect(
          pattern.hasMatch(bridgeSource),
          isTrue,
          reason: 'Linux headless_bridge.cc must match $pattern',
        );
      }

      for (final pattern in <RegExp>[
        RegExp(r'strcmp\(name, "canUnloadEngine"\) == 0'),
        RegExp(r'strcmp\(name, "unloadEngine"\) == 0'),
        RegExp(r'!has_pressed_hotkeys\(self\)'),
        RegExp(r'self->headless_bridge->EnsureBound\(\)'),
        RegExp(r'g_application_hold\(G_APPLICATION\(self\)\)'),
        RegExp(r'g_application_release\(G_APPLICATION\(self\)\)'),
        RegExp(r'clear_linux_flutter_channels\(self\)'),
        RegExp(
          r'gtk_container_remove\(GTK_CONTAINER\(self->main_window\), GTK_WIDGET\(view\)\)',
        ),
        RegExp(r'self->headless_bridge->SetActive\(true\)'),
        RegExp(r'self->headless_bridge->ReclaimMemory\(\)'),
        RegExp(r'attach_flutter_view\(self\)'),
        RegExp(
          r'if \(self->engine_unloaded && self->headless_bridge != nullptr\)\s*\{\s*self->headless_bridge->DispatchHotkey\(',
        ),
        RegExp(
          r'\(self->hotkey_channel == nullptr && !self->engine_unloaded\)',
        ),
      ]) {
        expect(
          pattern.hasMatch(appSource),
          isTrue,
          reason: 'Linux my_application.cc must match $pattern',
        );
      }
    });
  });
}
