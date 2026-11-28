import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flspeak/core/hotkey_runtime.dart';
import 'package:flspeak/core/hotkeys.dart';
import 'package:flspeak/core/platform/global_hotkey.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('HotkeyActionStatus', () {
    test('maps every native reason to a registration state', () {
      final cases = <(GlobalHotkeyReason, HotkeyRegistrationState)>[
        (GlobalHotkeyReason.registered, HotkeyRegistrationState.registered),
        (
          GlobalHotkeyReason.unsupportedPlatform,
          HotkeyRegistrationState.unsupportedPlatform,
        ),
        (
          GlobalHotkeyReason.unsupportedKey,
          HotkeyRegistrationState.unsupportedKey,
        ),
        (GlobalHotkeyReason.conflict, HotkeyRegistrationState.conflict),
        (
          GlobalHotkeyReason.permissionDenied,
          HotkeyRegistrationState.permissionDenied,
        ),
        (GlobalHotkeyReason.failed, HotkeyRegistrationState.failed),
      ];
      for (final (reason, expected) in cases) {
        final status = HotkeyActionStatus.fromResult(
          GlobalHotkeyResult(
            ok: reason == GlobalHotkeyReason.registered,
            reason: reason,
            code: 7,
          ),
          binding: const HotkeyBinding(keyId: 0x61),
          nativeCode: 0x00,
        );
        expect(status.state, expected);
        expect(status.nativeCode, 0x00);
        expect(status.errorCode, 7);
      }
    });

    test('permission prompt and in-app fallback rules differ across all four platforms', () {
      expect(
        hotkeyPlatformSupportsPermissionPrompt(TargetPlatform.macOS),
        isTrue,
      );
      expect(
        hotkeyPlatformSupportsPermissionPrompt(TargetPlatform.linux),
        isTrue,
      );
      expect(
        hotkeyPlatformSupportsPermissionPrompt(TargetPlatform.windows),
        isFalse,
      );
      expect(
        hotkeyPlatformSupportsPermissionPrompt(TargetPlatform.android),
        isFalse,
      );

      const permission = HotkeyActionStatus(
        state: HotkeyRegistrationState.permissionDenied,
      );
      expect(permission.needsPermissionFor(TargetPlatform.macOS), isTrue);
      expect(permission.needsPermissionFor(TargetPlatform.linux), isTrue);
      expect(permission.needsPermissionFor(TargetPlatform.windows), isFalse);
      expect(permission.needsPermissionFor(TargetPlatform.android), isFalse);

      expect(permission.isInAppOnlyFor(TargetPlatform.macOS), isFalse);
      expect(permission.isInAppOnlyFor(TargetPlatform.linux), isFalse);
      expect(permission.isInAppOnlyFor(TargetPlatform.windows), isTrue);
      expect(permission.isInAppOnlyFor(TargetPlatform.android), isFalse);

      const desktopInApp = <HotkeyRegistrationState>[
        HotkeyRegistrationState.unsupportedPlatform,
        HotkeyRegistrationState.unsupportedKey,
        HotkeyRegistrationState.conflict,
        HotkeyRegistrationState.failed,
      ];
      for (final state in HotkeyRegistrationState.values) {
        final status = HotkeyActionStatus(state: state);
        expect(
          status.isInAppOnlyFor(TargetPlatform.macOS),
          desktopInApp.contains(state),
          reason: 'macOS isInAppOnlyFor ${state.name}',
        );
        expect(
          status.isInAppOnlyFor(TargetPlatform.linux),
          desktopInApp.contains(state),
          reason: 'linux isInAppOnlyFor ${state.name}',
        );
        expect(
          status.isInAppOnlyFor(TargetPlatform.android),
          isFalse,
          reason: 'android disables hotkeys for ${state.name}',
        );
      }

      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      expect(permission.needsPermission, isFalse);
      expect(permission.isInAppOnly, isTrue);
    });

    test('retry policy distinguishes automatic and manual cases across all four platforms', () {
      const autoStates = <HotkeyRegistrationState>[
        HotkeyRegistrationState.conflict,
        HotkeyRegistrationState.failed,
        HotkeyRegistrationState.permissionDenied,
      ];
      for (final state in HotkeyRegistrationState.values) {
        final status = HotkeyActionStatus(state: state);
        expect(
          status.shouldAutoRetry(TargetPlatform.macOS),
          autoStates.contains(state),
          reason: 'macOS shouldAutoRetry for ${state.name}',
        );
        expect(
          status.shouldAutoRetry(TargetPlatform.windows),
          autoStates.contains(state),
          reason: 'windows shouldAutoRetry for ${state.name}',
        );
        expect(
          status.shouldAutoRetry(TargetPlatform.android),
          isFalse,
          reason: 'android shouldAutoRetry for ${state.name}',
        );
      }

      const permission = HotkeyActionStatus(
        state: HotkeyRegistrationState.permissionDenied,
      );
      expect(permission.shouldAutoRetry(TargetPlatform.macOS), isTrue);
      expect(permission.shouldAutoRetry(TargetPlatform.windows), isTrue);
      expect(permission.shouldAutoRetry(TargetPlatform.linux), isFalse);
      expect(permission.shouldAutoRetry(TargetPlatform.android), isFalse);
      expect(permission.shouldManualRetry, isTrue);
      expect(
        const HotkeyActionStatus(
          state: HotkeyRegistrationState.unsupportedPlatform,
        ).shouldManualRetry,
        isFalse,
      );
    });
  });

  group('hotkeyStatusesProvider', () {
    test('stores per-action statuses and forwards retry requests', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final controller = container.read(hotkeyStatusesProvider.notifier);
      final retries = <bool>[];
      void onRetry({bool manual = false}) => retries.add(manual);
      controller.attachRetryHandler(onRetry);

      final statuses = <HotkeyAction, HotkeyActionStatus>{
        HotkeyAction.toggleMic: const HotkeyActionStatus(
          state: HotkeyRegistrationState.registered,
        ),
        HotkeyAction.pushToTalk: const HotkeyActionStatus(
          state: HotkeyRegistrationState.conflict,
          errorCode: -9878,
        ),
      };
      controller.setStatuses(statuses);
      expect(container.read(hotkeyStatusesProvider), statuses);

      controller.requestRetry();
      controller.requestRetry(manual: true);
      expect(retries, <bool>[false, true]);

      controller.detachRetryHandler(onRetry);
      controller.requestRetry();
      expect(retries, <bool>[false, true]);
    });
  });
}
