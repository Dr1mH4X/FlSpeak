import 'dart:async';

import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:material_ui/material_ui.dart'
    hide
        ButtonStyle,
        FilledButton,
        IconButton,
        OutlinedButton,
        PopupMenuItem,
        Switch,
        TextButton;
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flspeak/core/notices.dart';
import 'package:flspeak/core/platform/android_audio_permission.dart';
import 'package:flspeak/core/preferences.dart';
import 'package:flspeak/core/providers.dart';
import 'package:flspeak/core/update_check.dart';
import 'package:flspeak/features/settings/settings_page.dart';
import 'package:flspeak/features/settings/widgets/mic_test_meter.dart';
import 'package:flspeak/features/settings/widgets/settings_section.dart';
import 'package:flspeak/l10n/app_localizations.dart';
import 'package:flspeak/localization.dart';
import 'package:flspeak/theme/app_theme.dart';
import 'package:flspeak/widgets/prism.dart';
import 'package:flspeak/widgets/signal_ribbon.dart';

typedef _MicTestCall = ({bool enabled, String? awayMessage});

/// 模拟 Rust 会话：收到测试麦克风命令后回推 Voice 事件。
class _MicTestCore extends Fake implements CoreSession {
  _MicTestCore(this.controller);

  final StreamController<CoreEvent> controller;
  final micTestCalls = <_MicTestCall>[];
  final permissionCalls = <bool>[];
  bool testing = false;

  @override
  Stream<CoreEvent> events() => controller.stream;

  @override
  Future<List<ServerProfileView>> listServers() async => const [];

  @override
  Future<List<ServerIconView>> listServerIcons() async => const [];

  @override
  Future<IdentityListView> listIdentities() async =>
      const IdentityListView(activeIdentityId: '', identities: []);

  @override
  Future<AudioDevicesView> listAudioDevices() async =>
      const AudioDevicesView(inputs: [], outputs: []);

  @override
  Future<void> setMicrophonePermission({required bool granted}) async {
    permissionCalls.add(granted);
  }

  @override
  Future<void> setPowerMode({required CorePowerMode mode}) async {}

  @override
  Future<void> setMicTest({required bool enabled, String? awayMessage}) async {
    micTestCalls.add((enabled: enabled, awayMessage: awayMessage));
    testing = enabled;
    controller.add(
      CoreEvent.voice(
        state: CoreVoiceState(
          muted: false,
          deafened: false,
          away: false,
          pttMode: false,
          pttActive: false,
          inputReady: enabled,
          outputReady: enabled,
          testingMic: enabled,
        ),
      ),
    );
  }
}

class _PermissionGateway implements MicrophonePermissionGateway {
  _PermissionGateway(this.status);

  MicrophonePermissionStatus status;
  int openSettingsCalls = 0;

  @override
  bool get enforcesRuntimePermission => true;

  @override
  Future<MicrophonePermissionStatus> request() async => status;

  @override
  Future<bool> openSettings() async {
    openSettingsCalls++;
    return true;
  }
}

class _Update extends UpdateController {
  @override
  UpdateStateView build() => const UpdateStateView(available: false);
}

ProviderContainer _container(
  _MicTestCore core, {
  MicrophonePermissionGateway? permission,
}) => ProviderContainer(
  overrides: [
    coreSessionProvider.overrideWithValue(core),
    updateProvider.overrideWith(_Update.new),
    appVersionProvider.overrideWithValue('0.1.0'),
    storePathProvider.overrideWithValue('/tmp/flspeak-test/preferences.json'),
    preferencesStoreProvider.overrideWithValue(
      PreferencesStore.inMemory(
        preferences: const SessionPreferences(nickname: 'Test', locale: 'zh'),
      ),
    ),
    if (permission != null)
      microphonePermissionProvider.overrideWithValue(permission),
  ],
);

Widget _app(ProviderContainer container, Widget home) =>
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildAppTheme(Brightness.light),
        locale: const Locale('zh'),
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) =>
            PrismRootScope(brightness: Brightness.light, child: child!),
        home: home,
      ),
    );

const _voicePage = SettingsPage(
  initialCategory: SettingsCategory.voice,
  asDetail: true,
);

final _zh = lookupAppLocalizations(const Locale('zh'));
final _en = lookupAppLocalizations(const Locale('en'));

Finder get _micTestTile =>
    find.byKey(const ValueKey('settings-voice-mic-test'));

Finder get _micTestButton =>
    find.byKey(const ValueKey('settings-voice-mic-test-toggle'));

String _micTestButtonLabel(WidgetTester tester) =>
    tester.widget<TonalButton>(_micTestButton).label;

void main() {
  testWidgets(
    'mic test row sits under noise suppression, starts and stops the loopback test with live offline levels',
    (tester) async {
      final events = StreamController<CoreEvent>.broadcast();
      addTearDown(events.close);
      final core = _MicTestCore(events);
      final container = _container(core);
      addTearDown(container.dispose);

      await tester.pumpWidget(_app(container, _voicePage));
      await tester.pumpAndSettle();

      await tester.ensureVisible(_micTestTile);
      final noiseTile = find.byKey(
        const ValueKey('settings-voice-noise-suppression'),
      );
      expect(_micTestTile, findsOneWidget);
      expect(
        tester.getTopLeft(_micTestTile).dy,
        greaterThan(tester.getTopLeft(noiseTile).dy),
      );
      expect(tester.widget<SettingsTile>(_micTestTile).subtitle, isNull);
      expect(_micTestButtonLabel(tester), _zh.settingsMicTestStart);
      expect(find.byType(MicTestMeter), findsNothing);

      await tester.tap(_micTestButton);
      await tester.pumpAndSettle();
      expect(core.micTestCalls, [
        (enabled: true, awayMessage: _zh.micTestAwayMessage),
      ]);
      expect(container.read(sessionViewProvider).testingMic, isTrue);
      expect(_micTestButtonLabel(tester), _zh.settingsMicTestStop);
      expect(find.byType(MicTestMeter), findsOneWidget);

      // 未连接服务器时电平同样推到拾音电平条。
      events.add(const CoreEvent.levels(mic: 0.8, received: 0));
      await tester.pump();
      await tester.pump();
      final ribbon = tester.widget<SignalRibbon>(
        find.descendant(
          of: find.byType(MicTestMeter),
          matching: find.byType(SignalRibbon),
        ),
      );
      expect(ribbon.values.last, closeTo(0.8, 1e-9));

      // 没有任何超时自动关闭。
      await tester.pump(const Duration(minutes: 5));
      expect(core.micTestCalls, hasLength(1));
      expect(_micTestButtonLabel(tester), _zh.settingsMicTestStop);

      await tester.tap(_micTestButton);
      await tester.pumpAndSettle();
      expect(core.micTestCalls.last, (
        enabled: false,
        awayMessage: _zh.micTestAwayMessage,
      ));
      expect(_micTestButtonLabel(tester), _zh.settingsMicTestStart);
      expect(find.byType(MicTestMeter), findsNothing);
      expect(find.byType(Tooltip), findsNothing);
    },
  );

  testWidgets(
    'toggling noise suppression during the mic test keeps the test running',
    (tester) async {
      final events = StreamController<CoreEvent>.broadcast();
      addTearDown(events.close);
      final core = _MicTestCore(events);
      final container = _container(core);
      addTearDown(container.dispose);

      await tester.pumpWidget(_app(container, _voicePage));
      await tester.pumpAndSettle();
      await tester.ensureVisible(_micTestTile);
      await tester.tap(_micTestButton);
      await tester.pumpAndSettle();

      final noiseTile = find.byKey(
        const ValueKey('settings-voice-noise-suppression'),
      );
      expect(container.read(preferencesProvider).noiseSuppression, isTrue);
      await tester.tap(noiseTile);
      await tester.pumpAndSettle();
      expect(container.read(preferencesProvider).noiseSuppression, isFalse);
      await tester.tap(noiseTile);
      await tester.pumpAndSettle();
      expect(container.read(preferencesProvider).noiseSuppression, isTrue);

      expect(core.micTestCalls, [
        (enabled: true, awayMessage: _zh.micTestAwayMessage),
      ]);
      expect(container.read(sessionViewProvider).testingMic, isTrue);
      expect(_micTestButtonLabel(tester), _zh.settingsMicTestStop);
    },
  );

  testWidgets(
    'Android microphone permission denial blocks the mic test like unmuting',
    (tester) async {
      final events = StreamController<CoreEvent>.broadcast();
      addTearDown(events.close);
      final core = _MicTestCore(events);
      final permission = _PermissionGateway(MicrophonePermissionStatus.denied);
      final container = _container(core, permission: permission);
      addTearDown(container.dispose);
      final l10n = lookupAppLocalizations(const Locale('zh'));

      await tester.pumpWidget(_app(container, _voicePage));
      await tester.pumpAndSettle();
      await tester.ensureVisible(_micTestTile);

      await tester.tap(_micTestButton);
      await tester.pumpAndSettle();
      expect(core.micTestCalls, isEmpty);
      expect(permission.openSettingsCalls, 0);
      expect(
        container.read(noticeCenterProvider).map((notice) => notice.message),
        contains(l10n.voiceMicPermissionDenied),
      );

      permission.status = MicrophonePermissionStatus.permanentlyDenied;
      await tester.tap(_micTestButton);
      await tester.pumpAndSettle();
      expect(core.micTestCalls, isEmpty);
      expect(permission.openSettingsCalls, 1);

      permission.status = MicrophonePermissionStatus.granted;
      await tester.tap(_micTestButton);
      await tester.pumpAndSettle();
      expect(core.permissionCalls, [true]);
      expect(core.micTestCalls, [
        (enabled: true, awayMessage: _zh.micTestAwayMessage),
      ]);
    },
  );

  testWidgets('leaving the voice settings page stops the running mic test', (
    tester,
  ) async {
    final events = StreamController<CoreEvent>.broadcast();
    addTearDown(events.close);
    final core = _MicTestCore(events);
    final container = _container(core);
    addTearDown(container.dispose);

    await tester.pumpWidget(
      _app(
        container,
        Builder(
          builder: (context) => Center(
            child: GestureDetector(
              onTap: () => Navigator.of(context)
                  .push(MaterialPageRoute<void>(builder: (_) => _voicePage)),
              child: const Text('open voice'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open voice'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(_micTestTile);
    await tester.tap(_micTestButton);
    await tester.pumpAndSettle();
    expect(core.testing, isTrue);

    // 应用切到后台不会停止测试。
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(core.micTestCalls, hasLength(1));

    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    navigator.pop();
    await tester.pumpAndSettle();
    expect(find.text('open voice'), findsOneWidget);
    expect(core.micTestCalls.last, (
      enabled: false,
      awayMessage: _zh.micTestAwayMessage,
    ));
    expect(core.testing, isFalse);
    expect(container.read(sessionViewProvider).testingMic, isFalse);
  });

  testWidgets('leaving the voice settings page without a test sends nothing', (
    tester,
  ) async {
    final events = StreamController<CoreEvent>.broadcast();
    addTearDown(events.close);
    final core = _MicTestCore(events);
    final container = _container(core);
    addTearDown(container.dispose);

    await tester.pumpWidget(_app(container, _voicePage));
    await tester.pumpAndSettle();
    await tester.pumpWidget(_app(container, const SizedBox.shrink()));
    await tester.pumpAndSettle();
    expect(core.micTestCalls, isEmpty);
  });

  testWidgets('switching the app language mid-test resends the away message', (
    tester,
  ) async {
    final events = StreamController<CoreEvent>.broadcast();
    addTearDown(events.close);
    final core = _MicTestCore(events);
    final container = _container(core);
    addTearDown(container.dispose);

    await tester.pumpWidget(_app(container, _voicePage));
    await tester.pumpAndSettle();
    await tester.ensureVisible(_micTestTile);
    await tester.tap(_micTestButton);
    await tester.pumpAndSettle();

    container.read(preferencesProvider.notifier).setLocale('en');
    await tester.pumpAndSettle();
    expect(core.micTestCalls.last, (
      enabled: true,
      awayMessage: _en.micTestAwayMessage,
    ));
  });

  testWidgets(
    '50Hz mic test level ticks repaint SignalRibbon without rebuilding widgets or ancestor boundaries',
    (tester) async {
      final events = StreamController<CoreEvent>.broadcast();
      addTearDown(events.close);
      final core = _MicTestCore(events);
      final container = _container(core);
      addTearDown(container.dispose);
      const outerBoundaryKey = ValueKey('mic-test-outer-boundary');

      await tester.pumpWidget(
        _app(
          container,
          const RepaintBoundary(key: outerBoundaryKey, child: _voicePage),
        ),
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(_micTestTile);
      await tester.tap(_micTestButton);
      await tester.pumpAndSettle();
      expect(find.byType(MicTestMeter), findsOneWidget);

      final outerBoundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(outerBoundaryKey),
      );
      outerBoundary.debugResetMetrics();

      var rebuilds = 0;
      final prevRebuild = debugOnRebuildDirtyWidget;
      debugOnRebuildDirtyWidget = (_, _) => rebuilds++;
      try {
        for (var i = 1; i <= 5; i++) {
          events.add(CoreEvent.levels(mic: i * 0.15, received: 0));
          await tester.pump();
        }
      } finally {
        debugOnRebuildDirtyWidget = prevRebuild;
      }

      expect(rebuilds, 0);
      expect(
        outerBoundary.debugSymmetricPaintCount +
            outerBoundary.debugAsymmetricPaintCount,
        0,
      );
      final ribbon = tester.widget<SignalRibbon>(
        find.descendant(
          of: find.byType(MicTestMeter),
          matching: find.byType(SignalRibbon),
        ),
      );
      expect(ribbon.values.last, closeTo(0.75, 1e-9));
    },
  );
}
