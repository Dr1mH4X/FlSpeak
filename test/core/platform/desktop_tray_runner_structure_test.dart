import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Locks native desktop system tray, close interception, explicit quit,
/// fullscreen safety, single-instance wakeup, and zero-external-dep invariants
/// across Windows, macOS, and Linux runners.
void main() {
  group('desktop system tray native runners', () {
    test('Windows runner implements monochrome state HICON, dark popup menu, retry/power-resume recovery, synchronous restore before AddTab, WM_CLOSE interception, and third-party attribution', () {
      final cmake = File('windows/runner/CMakeLists.txt').readAsStringSync();
      final trayHeader = File('windows/runner/tray_manager.h')
          .readAsStringSync();
      final traySource = File('windows/runner/tray_manager.cpp')
          .readAsStringSync();
      final windowHeader = File('windows/runner/flutter_window.h')
          .readAsStringSync();
      final windowSource = File('windows/runner/flutter_window.cpp')
          .readAsStringSync();
      final controllerSource = File('windows/runner/window_controller.cpp')
          .readAsStringSync();
      final thirdPartyDoc = File('docs/THIRD-PARTY.md').readAsStringSync();

      expect(cmake.contains('"tray_manager.cpp"'), isTrue);
      expect(cmake.contains('"shell32.lib"'), isTrue);

      // Source attribution header and THIRD-PARTY.md entry.
      const attribution =
          'Adapted from FlClash plugins/tray (be84736, MIT): windows/tray_plugin.cpp. See docs/THIRD-PARTY.md.';
      expect(trayHeader.contains(attribution), isTrue);
      expect(traySource.contains(attribution), isTrue);
      expect(thirdPartyDoc.contains('plugins/tray'), isTrue);
      expect(thirdPartyDoc.contains('windows/runner/tray_manager.cpp'), isTrue);

      for (final pattern in <RegExp>[
        RegExp(r'enum class TrayIconState'),
        RegExp(r'class TrayManager'),
        RegExp(r'UpdateIconState\('),
        RegExp(r'SetMenuDarkMode\('),
        RegExp(r'IsTaskbarCreatedMessage\('),
        RegExp(r'HandleWindowMessage\('),
      ]) {
        expect(pattern.hasMatch(trayHeader), isTrue);
      }

      expect(
        traySource.contains('IDI_APP_ICON'),
        isFalse,
        reason: 'Windows tray must render monochrome state HICONs instead of colorful IDI_APP_ICON',
      );

      for (final pattern in <RegExp>[
        RegExp(r'kFirstBuildWithPreferredAppModeOrdinal\s*=\s*18362'),
        RegExp(r'RtlGetVersion'),
        RegExp(r'LoadLibraryExW\(L"uxtheme\.dll"'),
        RegExp(r'MAKEINTRESOURCEA\(135\)'),
        RegExp(r'MAKEINTRESOURCEA\(136\)'),
        RegExp(r'ImmersiveColorSet'),
        RegExp(r'SystemUsesLightTheme'),
        RegExp(r'GetSystemMetricsForDpi\(SM_CXSMICON'),
        RegExp(r'CreateDIBSection\('),
        RegExp(r'CreateIconIndirect\('),
        RegExp(r'WM_DPICHANGED'),
        RegExp(r'UpdateIconState\('),
        RegExp(r'kRestoreTimerId'),
        RegExp(r'kRestoreIntervalMilliseconds\s*=\s*2000'),
        RegExp(r'WM_POWERBROADCAST'),
        RegExp(r'PBT_APMRESUMEAUTOMATIC'),
        RegExp(r'PBT_APMRESUMESUSPEND'),
        RegExp(r'ApplyIcon\(false\)\s*\|\|\s*ApplyIcon\(true\)'),
        RegExp(r'Shell_NotifyIconW\(add \? NIM_ADD : NIM_MODIFY'),
        RegExp(r'Shell_NotifyIconW\(NIM_DELETE'),
        RegExp(r'RegisterWindowMessageW\(L"TaskbarCreated"\)'),
        RegExp(r'CreatePopupMenu\(\)'),
        RegExp(r'TrackPopupMenuEx\('),
        RegExp(r'SetForegroundWindow\(hwnd_\)'),
        RegExp(r'on_action_\("primaryClick"\)'),
      ]) {
        expect(
          pattern.hasMatch(traySource),
          isTrue,
          reason: 'Windows tray_manager.cpp must match $pattern',
        );
      }

      expect(
        RegExp(r'flspeak::TrayManager tray_manager_;').hasMatch(windowHeader),
        isTrue,
      );
      expect(
        RegExp(r'WindowController::ExitFullScreenForHide\(\)')
            .hasMatch(controllerSource),
        isTrue,
      );
      expect(
        RegExp(
          r'WindowController::RestoreAndShow\(\)[\s\S]*?::ShowWindow\(hwnd_,\s*IsMinimized\(\)\s*\?\s*SW_RESTORE\s*:\s*SW_SHOW\)',
        ).hasMatch(controllerSource),
        isTrue,
        reason: 'Windows RestoreAndShow must synchronously use SW_RESTORE when minimized',
      );

      for (final pattern in <RegExp>[
        RegExp(r'"flspeak/tray"'),
        RegExp(r'"iconState"'),
        RegExp(r'tray_manager_\.UpdateIconState\('),
        RegExp(r'tray_manager_\.SetMenuDarkMode\(is_dark\)'),
        RegExp(r'WM_QUERYENDSESSION'),
        RegExp(r'WM_ENDSESSION'),
        RegExp(r'ShouldHideOnClose\(\)'),
        RegExp(r'ExitFullScreenForHide\(\)'),
        RegExp(r'SetSkipTaskbar\(true\)'),
        RegExp(r'SetSkipTaskbar\(false\)'),
        RegExp(r'IsTaskbarCreatedMessage\(message\)'),
        RegExp(r'window::GetActivateMessage\(\)'),
        RegExp(r'ShowFromTray\(\)'),
        RegExp(r'onTrayHiddenChanged'),
        RegExp(r'onAvailabilityChanged'),
      ]) {
        expect(
          pattern.hasMatch(windowSource),
          isTrue,
          reason: 'Windows flutter_window.cpp must match $pattern',
        );
      }

      // ShowFromTray must make window visible via RestoreAndShow before SetSkipTaskbar(false).
      final showFromTrayMatch = RegExp(
        r'void FlutterWindow::ShowFromTray\(\)\s*\{([\s\S]*?)\n\}',
      ).firstMatch(windowSource);
      expect(showFromTrayMatch, isNotNull);
      final showBody = showFromTrayMatch!.group(1)!;
      final restoreIdx = showBody.indexOf(
        'window_controller_.RestoreAndShow()',
      );
      final addTabIdx = showBody.indexOf(
        'window_controller_.SetSkipTaskbar(false)',
      );
      expect(restoreIdx, greaterThanOrEqualTo(0));
      expect(addTabIdx, greaterThan(restoreIdx));

      // HandleTrayCall("initialize") must call Initialize before ApplyTrayMenuPayload so Destroy() never wipes initial menu_items_.
      final initBranchMatch = RegExp(
        r'if \(method == "initialize"\)\s*\{([\s\S]*?)result->Success',
      ).firstMatch(windowSource);
      expect(initBranchMatch, isNotNull);
      final initBody = initBranchMatch!.group(1)!;
      final trayInitIdx = initBody.indexOf('tray_manager_.Initialize(');
      final applyPayloadIdx = initBody.indexOf('ApplyTrayMenuPayload(*map)');
      expect(trayInitIdx, greaterThanOrEqualTo(0));
      expect(applyPayloadIdx, greaterThan(trayInitIdx));

      // WM_CLOSE interception must run before HandleTopLevelWindowProc so Flutter does not exit.
      final wmCloseIdx = windowSource.indexOf('if (message == WM_CLOSE)');
      final flutterProcIdx = windowSource.indexOf('HandleTopLevelWindowProc(');
      expect(wmCloseIdx, greaterThan(0));
      expect(flutterProcIdx, greaterThan(wmCloseIdx));

      // WindowController::Initialize must not call GetTaskbarList() eagerly:
      // STA CoCreateInstance pumps Win32 messages during OnCreate and causes
      // early Dart channel calls to hit MissingPluginException.
      final ctrlInitMatch = RegExp(
        r'void WindowController::Initialize\([^\)]*\)\s*\{([\s\S]*?)\n\}',
      ).firstMatch(controllerSource);
      expect(ctrlInitMatch, isNotNull);
      expect(
        ctrlInitMatch!.group(1)!.contains('GetTaskbarList('),
        isFalse,
        reason: 'WindowController::Initialize must lazily defer GetTaskbarList() until SetSkipTaskbar()',
      );

      // Native channels must be registered before SetChildContent brings the
      // Flutter view up and before SetTitleBarStyle in OnCreate.
      final onCreateMatch = RegExp(
        r'bool FlutterWindow::OnCreate\(\)\s*\{([\s\S]*?)\n\}',
      ).firstMatch(windowSource);
      expect(onCreateMatch, isNotNull);
      final onCreateBody = onCreateMatch!.group(1)!;
      final setChildContentIdx = onCreateBody.indexOf('SetChildContent(');
      expect(setChildContentIdx, greaterThan(0));
      final setTitleBarIdx = onCreateBody.indexOf(
        'window_style_.SetTitleBarStyle(',
      );
      expect(setTitleBarIdx, greaterThan(setChildContentIdx));
      final lastHandlerIdx = onCreateBody.lastIndexOf('SetMethodCallHandler(');
      expect(lastHandlerIdx, greaterThanOrEqualTo(0));
      expect(
        lastHandlerIdx,
        lessThan(setChildContentIdx),
        reason: 'every channel handler must be installed before SetChildContent in OnCreate',
      );
      for (final channelName in const <String>[
        '"flspeak/global_hotkey"',
        '"flspeak/window"',
        '"flspeak/tray"',
      ]) {
        final channelIdx = onCreateBody.indexOf(channelName);
        expect(channelIdx, greaterThan(0));
        expect(
          channelIdx,
          lessThan(setChildContentIdx),
          reason:
              '$channelName must be registered before SetChildContent in OnCreate',
        );
      }

      expect(windowSource.contains('"hideToTray"'), isFalse);
    });

    test('macOS runner implements monochrome template NSStatusItem tray, windowShouldClose/Cmd+W interception, fullscreen-safe shouldKeepRunningInTray guard, Dock reopen, and explicit Cmd+Q termination', () {
      final delegate = File('macos/Runner/AppDelegate.swift')
          .readAsStringSync();
      final window = File('macos/Runner/MainFlutterWindow.swift')
          .readAsStringSync();

      for (final pattern in <RegExp>[
        RegExp(r'applicationShouldTerminateAfterLastWindowClosed'),
        RegExp(r'shouldKeepRunningInTray'),
        RegExp(r'applicationShouldHandleReopen'),
        RegExp(r'showFromTray\(\)'),
        RegExp(r'applicationShouldTerminate\('),
        RegExp(r'prepareForExplicitQuit\('),
        RegExp(r'applicationWillTerminate\('),
        RegExp(r'teardownTray\(\)'),
      ]) {
        expect(
          pattern.hasMatch(delegate),
          isTrue,
          reason: 'macOS AppDelegate.swift must match $pattern',
        );
      }

      expect(
        window.contains('applicationIconImage'),
        isFalse,
        reason: 'macOS status bar must render monochrome template icons instead of colorful applicationIconImage',
      );

      for (final pattern in <RegExp>[
        RegExp(r'class MainFlutterWindow:\s*NSWindow,\s*NSWindowDelegate'),
        RegExp(r'enum TrayIconState'),
        RegExp(r'NSSize\(width:\s*18,\s*height:\s*18\)'),
        RegExp(r'image\.isTemplate\s*=\s*true'),
        RegExp(r'trayIconImage\(for:'),
        RegExp(r'"iconState"'),
        RegExp(r'NSStatusBar\.system\.statusItem'),
        RegExp(r'menu\.autoenablesItems\s*=\s*false'),
        RegExp(r'performKeyEquivalent\(with event: NSEvent\)'),
        RegExp(r'func windowShouldClose\('),
        RegExp(r'pendingHideAfterExitFullScreen'),
        RegExp(
          r'NSWindow\.didExitFullScreenNotification[\s\S]*?if shouldKeepRunningInTray\s*\{[\s\S]*?orderOut\(nil\)',
        ),
        RegExp(r'makeKeyAndOrderFront\(nil\)'),
        RegExp(r'"flspeak/tray"'),
        RegExp(r'"onTrayHiddenChanged"'),
      ]) {
        expect(
          pattern.hasMatch(window),
          isTrue,
          reason: 'macOS MainFlutterWindow.swift must match $pattern',
        );
      }

      expect(window.contains('"hideToTray"'), isFalse);
    });

    test('Linux runner implements zero-extra-dep GIO DBus monochrome SNI+DBusMenu tray, authoritative multi-host Watcher queries, delete-event interception, and unique single-instance wakeup', () {
      final rootCmake = File('linux/CMakeLists.txt').readAsStringSync();
      final runnerCmake = File('linux/runner/CMakeLists.txt')
          .readAsStringSync();
      final ciWorkflow = File('.github/workflows/ci.yml').readAsStringSync();
      final releaseWorkflow = File('.github/workflows/release.yml')
          .readAsStringSync();
      final trayHeader = File('linux/runner/tray_manager.h').readAsStringSync();
      final traySource = File('linux/runner/tray_manager.cc')
          .readAsStringSync();
      final appSource = File('linux/runner/my_application.cc')
          .readAsStringSync();

      // Zero external AppIndicator build dependency.
      for (final text in <String>[
        rootCmake,
        runnerCmake,
        ciWorkflow,
        releaseWorkflow,
        trayHeader,
        traySource,
        appSource,
      ]) {
        expect(
          RegExp(r'appindicator', caseSensitive: false).hasMatch(text),
          isFalse,
          reason: 'Linux tray must not depend on AppIndicator libraries',
        );
      }

      expect(runnerCmake.contains('"tray_manager.cc"'), isTrue);
      expect(trayHeader.contains('enum class LinuxTrayIconState'), isTrue);
      expect(trayHeader.contains('UpdateIconState('), isTrue);

      for (final pattern in <RegExp>[
        RegExp(r'org\.kde\.StatusNotifierItem'),
        RegExp(r'org\.kde\.StatusNotifierWatcher'),
        RegExp(r'IsStatusNotifierHostRegistered'),
        RegExp(r'StatusNotifierHostRegistered'),
        RegExp(r'StatusNotifierHostUnregistered'),
        RegExp(r'RegisterStatusNotifierItem'),
        RegExp(r'com\.canonical\.dbusmenu'),
        RegExp(r'GetLayout'),
        RegExp(r'GetGroupProperties'),
        RegExp(r'EventGroup'),
        RegExp(r'LayoutUpdated'),
        RegExp(r'IconPixmap'),
        RegExp(r'"NewIcon"'),
        RegExp(r'UpdateIconState\('),
        RegExp(r'LoadWindowIcon\('),
        RegExp(
          r'g_strcmp0\(property_name,\s*"IconName"\)\s*==\s*0\)\s*\{\s*return\s*g_variant_new_string\(""\)',
        ),
        RegExp(r'g_bus_watch_name_on_connection'),
        RegExp(r'host_query_seq_'),
        RegExp(
          r'g_variant_get\(parameters,\s*"\(&s@a\{sv\}@as\)",\s*&iface,\s*&changed,\s*&invalidated\)',
        ),
      ]) {
        expect(
          pattern.hasMatch(traySource),
          isTrue,
          reason: 'Linux tray_manager.cc must match $pattern',
        );
      }

      // OnWatcherSignal must query authoritative IsStatusNotifierHostRegistered instead of hardcoding false.
      final signalMatch = RegExp(
        r'void LinuxTrayManager::OnWatcherSignal\([\s\S]*?\n\}',
      ).firstMatch(traySource);
      expect(signalMatch, isNotNull);
      final signalBody = signalMatch!.group(0)!;
      expect(signalBody.contains('self->QueryHostRegistered()'), isTrue);
      expect(signalBody.contains('host_registered_ = false'), isFalse);

      for (final pattern in <RegExp>[
        RegExp(r'"flspeak/tray"'),
        RegExp(r'"iconState"'),
        RegExp(r'UpdateIconState\('),
        RegExp(r'"delete-event"'),
        RegExp(r'should_hide_linux_window_on_close'),
        RegExp(r'gtk_window_unfullscreen'),
        RegExp(r'gtk_widget_hide'),
        RegExp(r'gtk_window_deiconify'),
        RegExp(r'gtk_window_present'),
        RegExp(r'g_application_quit'),
        RegExp(r'onTrayHiddenChanged'),
        RegExp(r'onAvailabilityChanged'),
        RegExp(r'G_APPLICATION_DEFAULT_FLAGS'),
        RegExp(r'if \(self->main_window != nullptr\)'),
      ]) {
        expect(
          pattern.hasMatch(appSource),
          isTrue,
          reason: 'Linux my_application.cc must match $pattern',
        );
      }

      expect(appSource.contains('"hideToTray"'), isFalse);

      // Single-instance default must not hardcode G_APPLICATION_NON_UNIQUE unconditionally.
      expect(
        RegExp(
          r'"application-id",\s*APPLICATION_ID,\s*"flags",\s*G_APPLICATION_NON_UNIQUE',
        ).hasMatch(appSource),
        isFalse,
        reason: 'Linux my_application_new must default to unique single-instance flags',
      );
    });
  });
}
