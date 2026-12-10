import 'dart:ui' show AppExitResponse;

import 'package:fake_async/fake_async.dart';
import 'package:flspeak/app.dart';
import 'package:flspeak/core/hotkeys.dart';
import 'package:flspeak/core/models.dart';
import 'package:flspeak/core/platform/desktop_tray.dart';
import 'package:flspeak/core/platform/desktop_window.dart';
import 'package:flspeak/core/power_mode.dart';
import 'package:flspeak/core/preferences.dart';
import 'package:flspeak/core/providers.dart';
import 'package:flspeak/features/settings/settings_page.dart';
import 'package:flspeak/features/settings/widgets/settings_section.dart';
import 'package:flspeak/l10n/app_localizations.dart';
import 'package:flspeak/localization.dart';
import 'package:flspeak/widgets/prism.dart';
import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart'
    hide
        ButtonStyle,
        FilledButton,
        IconButton,
        OutlinedButton,
        Switch,
        TextButton;

class _RecordingPreferencesStore extends PreferencesStore {
  _RecordingPreferencesStore([SessionPreferences? preferences])
    : super.inMemory(preferences: preferences);

  int flushCalls = 0;

  @override
  Future<void> flush() {
    flushCalls++;
    return super.flush();
  }
}

class _FakeDesktopTrayGateway implements DesktopTrayGateway {
  _FakeDesktopTrayGateway({
    this.isSupported = true,
    this.initialAvailable = true,
  });

  @override
  final bool isSupported;

  bool initialAvailable;

  void Function(DesktopTrayAction action)? _onAction;
  void Function(bool available)? _onAvailabilityChanged;
  void Function(bool hidden)? _onTrayHiddenChanged;

  final List<({bool closeToTray, DesktopTrayMenuState menu})> initializeCalls =
      <({bool closeToTray, DesktopTrayMenuState menu})>[];
  final List<bool> closeToTrayUpdates = <bool>[];
  final List<DesktopTrayMenuState> menuUpdates = <DesktopTrayMenuState>[];
  int showWindowCalls = 0;
  int quitCalls = 0;
  int canUnloadEngineCalls = 0;
  int unloadEngineCalls = 0;
  bool canUnloadEngineResult = true;
  bool unloadEngineResult = true;

  @override
  void setHandler({
    void Function(DesktopTrayAction action)? onAction,
    void Function(bool available)? onAvailabilityChanged,
    void Function(bool hidden)? onTrayHiddenChanged,
  }) {
    _onAction = onAction;
    _onAvailabilityChanged = onAvailabilityChanged;
    _onTrayHiddenChanged = onTrayHiddenChanged;
  }

  @override
  Future<bool> initialize({
    required bool closeToTray,
    required DesktopTrayMenuState menu,
  }) async {
    initializeCalls.add((closeToTray: closeToTray, menu: menu));
    return initialAvailable;
  }

  @override
  Future<void> setCloseToTray(bool enabled) async {
    closeToTrayUpdates.add(enabled);
  }

  @override
  Future<void> updateMenu(DesktopTrayMenuState menu) async {
    menuUpdates.add(menu);
  }

  @override
  Future<bool> isAvailable() async => initialAvailable;

  @override
  Future<bool> canUnloadEngine() async {
    canUnloadEngineCalls += 1;
    return canUnloadEngineResult;
  }

  @override
  Future<bool> unloadEngine() async {
    unloadEngineCalls += 1;
    return unloadEngineResult;
  }

  @override
  Future<void> showWindow() async {
    showWindowCalls++;
  }

  @override
  Future<void> quit() async {
    quitCalls++;
  }

  void emitAction(DesktopTrayAction action) => _onAction?.call(action);
  void emitAvailability(bool available) =>
      _onAvailabilityChanged?.call(available);
  void emitTrayHidden(bool hidden) => _onTrayHiddenChanged?.call(hidden);
}

class _StubSessionController extends SessionController {
  _StubSessionController(this._initial);

  final SessionView _initial;
  final List<bool> muteCalls = <bool>[];
  final List<bool> deafenCalls = <bool>[];
  final List<bool> awayCalls = <bool>[];
  final List<bool> pttActiveCalls = <bool>[];
  int disconnectCalls = 0;

  @override
  SessionView build() => _initial;

  void setView(SessionView next) {
    state = next;
  }

  @override
  Future<bool> setMuted(bool muted) async {
    muteCalls.add(muted);
    state = state.copyWith(muted: muted);
    return true;
  }

  @override
  Future<bool> setDeafened(bool deafened) async {
    deafenCalls.add(deafened);
    state = state.copyWith(deafened: deafened);
    return true;
  }

  @override
  Future<void> setAway(bool away) async {
    awayCalls.add(away);
    state = state.copyWith(away: away);
  }

  @override
  Future<bool> setPttActive(bool active) async {
    pttActiveCalls.add(active);
    return true;
  }

  @override
  Future<bool> disconnect() async {
    disconnectCalls++;
    state = state.copyWith(
      state: const CoreSessionState.disconnected(),
      activeServerId: null,
    );
    return true;
  }
}

SessionView _connectedSessionView({
  bool muted = false,
  bool deafened = false,
  bool away = false,
  bool reconnecting = false,
  bool pttMode = false,
}) {
  const server = ServerProfileView(
    id: 'srv-1',
    label: 'Squad Voice',
    host: 'ts.example.com',
    port: 9987,
  );
  const channel = ChannelView(
    id: 10,
    parentId: 0,
    order: 0,
    name: 'Lobby',
    description: '',
    iconId: 0,
  );
  return SessionView(
    state: reconnecting
        ? const CoreSessionState.reconnecting(attempt: 1, delayMs: 1000)
        : const CoreSessionState.connected(clientId: 1, channelId: 10),
    servers: const <ServerProfileView>[server],
    activeServerId: server.id,
    channels: const <ChannelView>[channel],
    muted: muted,
    deafened: deafened,
    away: away,
    pttMode: pttMode,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    WindowChrome.resetStateForTest();
    debugDefaultTargetPlatformOverride = null;
  });

  group('resolveDesktopTrayIconState', () {
    test('returns disconnected when neither connected nor reconnecting', () {
      expect(
        resolveDesktopTrayIconState(
          const SessionView(muted: true, deafened: true, away: true),
        ),
        DesktopTrayIconState.disconnected,
      );
      expect(
        resolveDesktopTrayIconState(
          const SessionView(
            state: CoreSessionState.connecting(),
            muted: true,
            away: true,
          ),
        ),
        DesktopTrayIconState.disconnected,
      );
    });

    test('applies deterministic priority away > deafened > muted > online when active', () {
      for (final reconnecting in const <bool>[false, true]) {
        expect(
          resolveDesktopTrayIconState(
            _connectedSessionView(reconnecting: reconnecting),
          ),
          DesktopTrayIconState.online,
        );
        expect(
          resolveDesktopTrayIconState(
            _connectedSessionView(muted: true, reconnecting: reconnecting),
          ),
          DesktopTrayIconState.muted,
        );
        expect(
          resolveDesktopTrayIconState(
            _connectedSessionView(
              muted: true,
              deafened: true,
              reconnecting: reconnecting,
            ),
          ),
          DesktopTrayIconState.deafened,
        );
        expect(
          resolveDesktopTrayIconState(
            _connectedSessionView(deafened: true, reconnecting: reconnecting),
          ),
          DesktopTrayIconState.deafened,
        );
        expect(
          resolveDesktopTrayIconState(
            _connectedSessionView(
              muted: true,
              deafened: true,
              away: true,
              reconnecting: reconnecting,
            ),
          ),
          DesktopTrayIconState.away,
        );
        expect(
          resolveDesktopTrayIconState(
            _connectedSessionView(away: true, reconnecting: reconnecting),
          ),
          DesktopTrayIconState.away,
        );
      }
    });
  });

  group('buildDesktopTrayMenuState', () {
    test('converges disconnected menu to showWindow and quit with disconnected icon', () {
      final zh = lookupAppLocalizations(const Locale('zh'));
      final menu = buildDesktopTrayMenuState(
        view: const SessionView(),
        l10n: zh,
      );

      expect(menu.title, 'FlSpeak');
      expect(menu.iconState, DesktopTrayIconState.disconnected);
      expect(menu.toArguments()['iconState'], 'disconnected');
      expect(menu.items.length, 3);
      expect(menu.items[0].id, 'showWindow');
      expect(menu.items[0].label, '显示 FlSpeak');
      expect(menu.items[1].separator, isTrue);
      expect(menu.items[2].id, 'quit');
      expect(menu.items[2].label, '退出');
    });

    test('renders direct-action mic, speaker, and away controls without ambiguous toggle copy in zh and en', () {
      final zh = lookupAppLocalizations(const Locale('zh'));
      final en = lookupAppLocalizations(const Locale('en'));

      final activeZh = buildDesktopTrayMenuState(
        view: _connectedSessionView(muted: false, deafened: false, away: false),
        l10n: zh,
      );
      expect(activeZh.title, 'FlSpeak · Squad Voice');
      expect(activeZh.iconState, DesktopTrayIconState.online);
      expect(
        activeZh.items
            .where((i) => !i.separator)
            .map((i) => (i.id, i.label, i.enabled))
            .toList(),
        equals([
          ('showWindow', '显示 FlSpeak', true),
          ('status', 'Squad Voice · Lobby', false),
          ('toggleMic', '关闭麦克风', true),
          ('toggleSpeaker', '关闭扬声器', true),
          ('toggleAway', '标记离开', true),
          ('disconnect', '断开连接', true),
          ('quit', '退出', true),
        ]),
      );

      final mutedAwayZh = buildDesktopTrayMenuState(
        view: _connectedSessionView(muted: true, deafened: true, away: true),
        l10n: zh,
      );
      expect(mutedAwayZh.iconState, DesktopTrayIconState.away);
      expect(
        mutedAwayZh.items
            .where((i) => !i.separator)
            .map((i) => (i.id, i.label, i.enabled))
            .toList(),
        equals([
          ('showWindow', '显示 FlSpeak', true),
          ('status', 'Squad Voice · Lobby', false),
          ('toggleMic', '开启麦克风', true),
          ('toggleSpeaker', '开启扬声器', true),
          ('toggleAway', '取消离开', true),
          ('disconnect', '断开连接', true),
          ('quit', '退出', true),
        ]),
      );

      final activeEn = buildDesktopTrayMenuState(
        view: _connectedSessionView(muted: false, deafened: false, away: false),
        l10n: en,
      );
      expect(
        activeEn.items
            .where((i) => !i.separator)
            .map((i) => (i.id, i.label, i.enabled))
            .toList(),
        equals([
          ('showWindow', 'Show FlSpeak', true),
          ('status', 'Squad Voice · Lobby', false),
          ('toggleMic', 'Mute Mic', true),
          ('toggleSpeaker', 'Mute Speaker', true),
          ('toggleAway', 'Set Away', true),
          ('disconnect', 'Disconnect', true),
          ('quit', 'Quit', true),
        ]),
      );

      final mutedAwayEn = buildDesktopTrayMenuState(
        view: _connectedSessionView(muted: true, deafened: true, away: true),
        l10n: en,
      );
      expect(mutedAwayEn.iconState, DesktopTrayIconState.away);
      expect(
        mutedAwayEn.items
            .where((i) => !i.separator)
            .map((i) => (i.id, i.label, i.enabled))
            .toList(),
        equals([
          ('showWindow', 'Show FlSpeak', true),
          ('status', 'Squad Voice · Lobby', false),
          ('toggleMic', 'Unmute Mic', true),
          ('toggleSpeaker', 'Unmute Speaker', true),
          ('toggleAway', 'Unset Away', true),
          ('disconnect', 'Disconnect', true),
          ('quit', 'Quit', true),
        ]),
      );

      // 禁止出现含糊切换词与词表禁用词。
      final allLabels = <String>[
        for (final state in [activeZh, mutedAwayZh, activeEn, mutedAwayEn])
          for (final item in state.items) item.label,
      ];
      for (final forbidden in const <String>[
        'Toggle',
        '开关',
        '静音麦克风',
        '闭音',
        '聋',
        '挂机',
        'AFK',
      ]) {
        for (final label in allLabels) {
          expect(
            label,
            isNot(contains(forbidden)),
            reason: 'Tray label "$label" must not contain "$forbidden"',
          );
        }
      }
      for (final label in allLabels) {
        expect(
          label,
          isNot(matches(RegExp(r'(?<!关)闭麦'))),
          reason: 'Tray label "$label" must not use glossary-avoided term',
        );
      }

      // Reconnecting disables mic/speaker/away actions while keeping disconnect enabled.
      final reconnectingZh = buildDesktopTrayMenuState(
        view: _connectedSessionView(reconnecting: true, muted: true),
        l10n: zh,
      );
      final micItem = reconnectingZh.items.firstWhere(
        (i) => i.id == 'toggleMic',
      );
      final speakerItem = reconnectingZh.items.firstWhere(
        (i) => i.id == 'toggleSpeaker',
      );
      final awayItem = reconnectingZh.items.firstWhere(
        (i) => i.id == 'toggleAway',
      );
      final disconnectItem = reconnectingZh.items.firstWhere(
        (i) => i.id == 'disconnect',
      );
      final statusItem = reconnectingZh.items.firstWhere(
        (i) => i.id == 'status',
      );
      expect(reconnectingZh.iconState, DesktopTrayIconState.muted);
      expect(statusItem.label, contains('正在重连'));
      expect(micItem.enabled, isFalse);
      expect(speakerItem.enabled, isFalse);
      expect(awayItem.enabled, isFalse);
      expect(disconnectItem.enabled, isTrue);
    });
  });

  group('DesktopTrayController', () {
    test('syncs closeToTray preference, session changes, and live locale hot-switch to native', () async {
      final gateway = _FakeDesktopTrayGateway(initialAvailable: true);
      final sessionController = _StubSessionController(const SessionView());
      final store = PreferencesStore.inMemory(
        preferences: const SessionPreferences(
          nickname: 'Tester',
          locale: 'zh',
          closeToTray: true,
        ),
      );
      final container = ProviderContainer(
        overrides: [
          desktopTrayGatewayProvider.overrideWithValue(gateway),
          preferencesStoreProvider.overrideWithValue(store),
          sessionViewProvider.overrideWith(() => sessionController),
          initialAppLifecycleStateProvider.overrideWithValue(
            AppLifecycleState.resumed,
          ),
        ],
      );
      addTearDown(container.dispose);

      final trayState = container.read(desktopTrayProvider);
      expect(trayState.closeToTray, isTrue);
      await Future<void>.delayed(Duration.zero);

      expect(gateway.initializeCalls, hasLength(1));
      expect(gateway.initializeCalls.first.closeToTray, isTrue);
      expect(
        gateway.initializeCalls.first.menu.items.first.label,
        '显示 FlSpeak',
      );
      expect(container.read(desktopTrayProvider).available, isTrue);

      // Session connects -> menu updates reactively.
      sessionController.setView(_connectedSessionView());
      expect(gateway.menuUpdates, isNotEmpty);
      expect(
        gateway.menuUpdates.last.items.any((i) => i.id == 'toggleMic'),
        isTrue,
      );

      // Live locale switch -> menu updates immediately to English.
      container.read(preferencesProvider.notifier).setLocale('en');
      expect(gateway.menuUpdates.last.items.first.label, 'Show FlSpeak');
      expect(
        gateway.menuUpdates.last.items.firstWhere((i) => i.id == 'quit').label,
        'Quit',
      );

      // Preference toggle syncs closeToTray to native.
      container.read(preferencesProvider.notifier).setCloseToTray(false);
      expect(gateway.closeToTrayUpdates, equals([false]));
      expect(container.read(desktopTrayProvider).shouldInterceptClose, isFalse);
    });

    test('dispatches tray actions for restore, mute, deafen, away, disconnect, and idempotent explicit quit', () async {
      final gateway = _FakeDesktopTrayGateway(initialAvailable: true);
      final sessionController = _StubSessionController(
        _connectedSessionView(muted: false, deafened: false, away: false),
      );
      final events = <String>[];
      final container = ProviderContainer(
        overrides: [
          desktopTrayGatewayProvider.overrideWithValue(gateway),
          sessionViewProvider.overrideWith(() => sessionController),
          desktopTrayQuitCleanupProvider.overrideWithValue(() async {
            events.add('cleanup');
          }),
          initialAppLifecycleStateProvider.overrideWithValue(
            AppLifecycleState.resumed,
          ),
        ],
      );
      addTearDown(container.dispose);

      container.read(desktopTrayProvider);
      await Future<void>.delayed(Duration.zero);

      gateway.emitAction(DesktopTrayAction.primaryClick);
      expect(gateway.showWindowCalls, 1);

      gateway.emitAction(DesktopTrayAction.toggleMic);
      expect(sessionController.muteCalls, equals([true]));

      gateway.emitAction(DesktopTrayAction.toggleSpeaker);
      expect(sessionController.deafenCalls, equals([true]));

      gateway.emitAction(DesktopTrayAction.toggleAway);
      gateway.emitAction(DesktopTrayAction.toggleAway);
      expect(sessionController.awayCalls, equals([true, false]));

      gateway.emitAction(DesktopTrayAction.disconnect);
      expect(sessionController.disconnectCalls, 1);

      // Actions that require an active connection are ignored once disconnected.
      gateway.emitAction(DesktopTrayAction.toggleMic);
      gateway.emitAction(DesktopTrayAction.toggleSpeaker);
      gateway.emitAction(DesktopTrayAction.toggleAway);
      expect(sessionController.muteCalls, equals([true]));
      expect(sessionController.deafenCalls, equals([true]));
      expect(sessionController.awayCalls, equals([true, false]));

      // Trigger quit twice -> cleanup and native quit run once in strict order.
      gateway.emitAction(DesktopTrayAction.quit);
      gateway.emitAction(DesktopTrayAction.quit);
      await Future<void>.delayed(Duration.zero);

      expect(events, equals(['cleanup']));
      expect(gateway.quitCalls, 1);
      expect(container.read(desktopTrayProvider).quitting, isTrue);
      expect(container.read(desktopTrayProvider).shouldInterceptClose, isFalse);
    });

    test('skips redundant tray updates for high-frequency telemetry and speaking changes while syncing icon states', () async {
      final gateway = _FakeDesktopTrayGateway(initialAvailable: true);
      final sessionController = _StubSessionController(_connectedSessionView());
      final container = ProviderContainer(
        overrides: [
          desktopTrayGatewayProvider.overrideWithValue(gateway),
          sessionViewProvider.overrideWith(() => sessionController),
          initialAppLifecycleStateProvider.overrideWithValue(
            AppLifecycleState.resumed,
          ),
        ],
      );
      addTearDown(container.dispose);

      container.read(desktopTrayProvider);
      await Future<void>.delayed(Duration.zero);
      expect(
        gateway.initializeCalls.single.menu.iconState,
        DesktopTrayIconState.online,
      );
      final baselineUpdates = gateway.menuUpdates.length;

      // High-frequency telemetry and speaking updates must not emit tray channel calls.
      sessionController.setView(
        sessionController.state.copyWith(
          speaking: const <int>{2, 3},
          selfSpeaking: true,
          network: const NetworkTelemetry(
            roundTripMs: 28.5,
            jitterMs: 3.1,
            recentFailurePercent: 0.0,
            probesSent: 42,
            probesFailed: 0,
            connectedSeconds: 120,
            sampledAt: 1700000000000,
          ),
        ),
      );
      expect(gateway.menuUpdates.length, baselineUpdates);

      // Voice and away transitions push exactly one menu/icon snapshot per effective change.
      await sessionController.setMuted(true);
      expect(gateway.menuUpdates.length, baselineUpdates + 1);
      expect(gateway.menuUpdates.last.iconState, DesktopTrayIconState.muted);

      await sessionController.setDeafened(true);
      expect(gateway.menuUpdates.length, baselineUpdates + 2);
      expect(gateway.menuUpdates.last.iconState, DesktopTrayIconState.deafened);

      await sessionController.setAway(true);
      expect(gateway.menuUpdates.length, baselineUpdates + 3);
      expect(gateway.menuUpdates.last.iconState, DesktopTrayIconState.away);

      // Re-emitting an identical effective slice is deduped.
      sessionController.setView(
        sessionController.state.copyWith(selfSpeaking: false),
      );
      expect(gateway.menuUpdates.length, baselineUpdates + 3);
    });

    test('enforces no-zombie-process invariant when tray host is unavailable, mobile, or disappears while hidden', () async {
      final unavailableGateway = _FakeDesktopTrayGateway(
        initialAvailable: false,
      );
      final container = ProviderContainer(
        overrides: [
          desktopTrayGatewayProvider.overrideWithValue(unavailableGateway),
          sessionViewProvider.overrideWith(
            () => _StubSessionController(const SessionView()),
          ),
          initialAppLifecycleStateProvider.overrideWithValue(
            AppLifecycleState.resumed,
          ),
        ],
      );
      addTearDown(container.dispose);

      container.read(desktopTrayProvider);
      await Future<void>.delayed(Duration.zero);

      expect(container.read(desktopTrayProvider).available, isFalse);
      expect(container.read(desktopTrayProvider).shouldInterceptClose, isFalse);

      // Native retry succeeds later -> availability flips to true dynamically.
      unavailableGateway.emitAvailability(true);
      expect(container.read(desktopTrayProvider).available, isTrue);
      expect(container.read(desktopTrayProvider).shouldInterceptClose, isTrue);

      // Unsupported (mobile) gateway stays idle without initializing native tray.
      final mobileGateway = _FakeDesktopTrayGateway(isSupported: false);
      final mobileContainer = ProviderContainer(
        overrides: [
          desktopTrayGatewayProvider.overrideWithValue(mobileGateway),
          sessionViewProvider.overrideWith(
            () => _StubSessionController(const SessionView()),
          ),
        ],
      );
      addTearDown(mobileContainer.dispose);
      expect(mobileContainer.read(desktopTrayProvider).available, isFalse);
      expect(mobileGateway.initializeCalls, isEmpty);

      // Dynamic loss of tray host while hidden must immediately rescue window.
      final dynamicGateway = _FakeDesktopTrayGateway(initialAvailable: true);
      final dynamicContainer = ProviderContainer(
        overrides: [
          desktopTrayGatewayProvider.overrideWithValue(dynamicGateway),
          sessionViewProvider.overrideWith(
            () => _StubSessionController(const SessionView()),
          ),
          initialAppLifecycleStateProvider.overrideWithValue(
            AppLifecycleState.resumed,
          ),
        ],
      );
      addTearDown(dynamicContainer.dispose);

      dynamicContainer.read(appPowerModeProvider);
      dynamicContainer.read(desktopTrayProvider);
      await Future<void>.delayed(Duration.zero);

      dynamicGateway.emitTrayHidden(true);
      expect(dynamicContainer.read(desktopTrayProvider).trayHidden, isTrue);
      expect(
        dynamicContainer.read(appPowerModeProvider),
        AppPowerMode.shallowSleep,
      );

      dynamicGateway.emitAvailability(false);
      expect(dynamicGateway.showWindowCalls, 1);
      expect(dynamicContainer.read(desktopTrayProvider).trayHidden, isFalse);
      expect(
        dynamicContainer.read(appPowerModeProvider),
        AppPowerMode.foreground,
      );
    });

    test('closes low-power loop across native hide-to-tray events, 10s deep sleep, and restore via WindowChrome or tray', () {
      fakeAsync((async) {
        final gateway = _FakeDesktopTrayGateway(initialAvailable: true);
        final container = ProviderContainer(
          overrides: [
            desktopTrayGatewayProvider.overrideWithValue(gateway),
            sessionViewProvider.overrideWith(
              () => _StubSessionController(const SessionView()),
            ),
            initialAppLifecycleStateProvider.overrideWithValue(
              AppLifecycleState.resumed,
            ),
            deepSleepDelayProvider.overrideWithValue(
              const Duration(seconds: 10),
            ),
          ],
        );
        addTearDown(container.dispose);

        expect(container.read(appPowerModeProvider), AppPowerMode.foreground);
        container.read(desktopTrayProvider);
        async.flushMicrotasks();

        // Native close interception emits tray hidden + window hide -> immediate shallowSleep.
        gateway.emitTrayHidden(true);
        WindowChrome.isVisible.value = false;
        expect(container.read(desktopTrayProvider).trayHidden, isTrue);
        expect(container.read(appPowerModeProvider), AppPowerMode.shallowSleep);

        async.elapse(const Duration(seconds: 9));
        expect(container.read(appPowerModeProvider), AppPowerMode.shallowSleep);

        // At 10s -> deepSleep.
        async.elapse(const Duration(seconds: 1));
        expect(container.read(appPowerModeProvider), AppPowerMode.deepSleep);

        // Single-instance / Dock restore makes WindowChrome visible -> immediate foreground + trayHidden cleared.
        WindowChrome.isVisible.value = true;
        expect(container.read(desktopTrayProvider).trayHidden, isFalse);
        expect(container.read(appPowerModeProvider), AppPowerMode.foreground);

        // Hide again and restore via tray primaryClick action.
        gateway.emitTrayHidden(true);
        expect(container.read(appPowerModeProvider), AppPowerMode.shallowSleep);
        gateway.emitAction(DesktopTrayAction.primaryClick);
        expect(gateway.showWindowCalls, 1);
        expect(container.read(desktopTrayProvider).trayHidden, isFalse);
        expect(container.read(appPowerModeProvider), AppPowerMode.foreground);
      });
    });
  });

  group('DesktopTrayChannel wire protocol', () {
    const channel = MethodChannel('flspeak/tray');

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test(
      'forwards outbound method calls and decodes inbound callbacks',
      () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.linux;
        final calls = <MethodCall>[];
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              calls.add(call);
              if (call.method == 'initialize' ||
                  call.method == 'isAvailable' ||
                  call.method == 'canUnloadEngine' ||
                  call.method == 'unloadEngine') {
                return true;
              }
              return null;
            });

        const tray = DesktopTrayChannel();
        final receivedActions = <DesktopTrayAction>[];
        final receivedAvail = <bool>[];
        final receivedHidden = <bool>[];
        tray.setHandler(
          onAction: receivedActions.add,
          onAvailabilityChanged: receivedAvail.add,
          onTrayHiddenChanged: receivedHidden.add,
        );

        final menu = buildDesktopTrayMenuState(
          view: _connectedSessionView(away: true),
          l10n: lookupAppLocalizations(const Locale('en')),
        );
        expect(await tray.initialize(closeToTray: true, menu: menu), isTrue);
        await tray.setCloseToTray(false);
        await tray.updateMenu(menu);
        expect(await tray.isAvailable(), isTrue);
        expect(await tray.canUnloadEngine(), isTrue);
        expect(await tray.unloadEngine(), isTrue);
        await tray.showWindow();
        await tray.quit();

        expect(
          calls.map((c) => c.method).toList(),
          equals([
            'initialize',
            'setCloseToTray',
            'updateMenu',
            'isAvailable',
            'canUnloadEngine',
            'unloadEngine',
            'showWindow',
            'quit',
          ]),
        );
        expect((calls[0].arguments as Map)['iconState'], 'away');
        expect((calls[2].arguments as Map)['iconState'], 'away');

        Future<void> sendInbound(String method, Object? arguments) async {
          final data = const StandardMethodCodec().encodeMethodCall(
            MethodCall(method, arguments),
          );
          await TestDefaultBinaryMessengerBinding
              .instance
              .defaultBinaryMessenger
              .handlePlatformMessage(channel.name, data, (_) {});
        }

        await sendInbound('onAction', {'id': 'toggleMic'});
        await sendInbound('onAction', {'id': 'toggleAway'});
        await sendInbound('onAvailabilityChanged', {'available': false});
        await sendInbound('onTrayHiddenChanged', {'hidden': true});

        expect(
          receivedActions,
          equals([DesktopTrayAction.toggleMic, DesktopTrayAction.toggleAway]),
        );
        expect(receivedAvail, equals([false]));
        expect(receivedHidden, equals([true]));

        tray.setHandler();
      },
    );
  });

  group('TsClientApp unified exit cleanup', () {
    testWidgets(
      'didRequestAppExit releases active PTT and unregisters global hotkeys identically to tray quit',
      (tester) async {
        const hotkeyChannel = MethodChannel('flspeak/global_hotkey');
        final hotkeyMethods = <String>[];
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          hotkeyChannel,
          (call) async {
            hotkeyMethods.add(call.method);
            if (call.method == 'syncBindings') {
              final bindings = (call.arguments as List<dynamic>)
                  .cast<Map<dynamic, dynamic>>();
              return <String, Object?>{
                for (final item in bindings)
                  item['id'] as String: <String, Object?>{
                    'ok': true,
                    'reason': 'registered',
                    'code': null,
                  },
              };
            }
            return true;
          },
        );
        addTearDown(() {
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            hotkeyChannel,
            null,
          );
        });

        final sessionController = _StubSessionController(
          _connectedSessionView(pttMode: true),
        );
        final trayGateway = _FakeDesktopTrayGateway(initialAvailable: true);
        final store = _RecordingPreferencesStore(
          SessionPreferences(
            nickname: 'Tester',
            locale: 'zh',
            hotkeys: {
              HotkeyAction.pushToTalk: HotkeyBinding(
                keyId: LogicalKeyboardKey.keyV.keyId,
              ),
            },
          ),
        );
        final container = ProviderContainer(
          overrides: [
            desktopTrayGatewayProvider.overrideWithValue(trayGateway),
            sessionViewProvider.overrideWith(() => sessionController),
            storePathProvider.overrideWithValue(
              '/tmp/flspeak-tray-exit-test/preferences.json',
            ),
            startupUpdateCheckEnabledProvider.overrideWithValue(false),
            preferencesStoreProvider.overrideWithValue(store),
          ],
        );
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const TsClientApp(),
          ),
        );
        await tester.pump();

        // Engage PTT through native hotkey channel.
        final keyDownBytes = const StandardMethodCodec().encodeMethodCall(
          const MethodCall('onKeyDown', {'id': 'pushToTalk'}),
        );
        await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          hotkeyChannel.name,
          keyDownBytes,
          (_) {},
        );
        expect(sessionController.pttActiveCalls, equals([true]));

        hotkeyMethods.clear();
        final response = await tester.binding.handleRequestAppExit();

        expect(response, AppExitResponse.exit);
        expect(sessionController.pttActiveCalls, equals([true, false]));
        expect(hotkeyMethods, contains('unregisterAll'));
        expect(store.flushCalls, 1);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );

    test(
      'tray quit flushes queued preference writes before shutting down',
      () async {
        final store = _RecordingPreferencesStore();
        final container = ProviderContainer(
          overrides: [preferencesStoreProvider.overrideWithValue(store)],
        );
        addTearDown(container.dispose);

        await container.read(desktopTrayQuitCleanupProvider)();

        expect(store.flushCalls, 1);
      },
    );
  });

  group('Settings General close-to-tray preference UI', () {
    Future<ProviderContainer> mountGeneralSettings(
      WidgetTester tester, {
      required TargetPlatform platform,
      bool initialCloseToTray = true,
    }) async {
      final store = PreferencesStore.inMemory(
        preferences: SessionPreferences(
          nickname: 'Tester',
          locale: 'zh',
          closeToTray: initialCloseToTray,
        ),
      );
      final container = ProviderContainer(
        overrides: [
          preferencesStoreProvider.overrideWithValue(store),
          sessionViewProvider.overrideWith(
            () => _StubSessionController(const SessionView()),
          ),
          startupUpdateCheckEnabledProvider.overrideWithValue(false),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            locale: const Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: PrismRootScope(
              brightness: Brightness.light,
              platform: platform,
              child: const ViewScope(
                size: Size(900, 700),
                isMobile: false,
                child: SettingsPage(
                  initialCategory: SettingsCategory.general,
                  asDetail: true,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return container;
    }

    testWidgets(
      'shows close-to-tray switch on desktop without tooltips or explanatory subtitle and toggles preference',
      (tester) async {
        final container = await mountGeneralSettings(
          tester,
          platform: TargetPlatform.windows,
          initialCloseToTray: true,
        );

        final tileFinder = find.widgetWithText(SettingsTile, '关闭至托盘');
        final autoUpdateFinder = find.widgetWithText(SettingsTile, '自动检查更新');
        expect(tileFinder, findsOneWidget);
        expect(autoUpdateFinder, findsOneWidget);
        expect(
          tester.getTopLeft(tileFinder).dy,
          lessThan(tester.getTopLeft(autoUpdateFinder).dy),
        );
        final tile = tester.widget<SettingsTile>(tileFinder);
        expect(tile.subtitle, isNull);
        expect(find.byType(Tooltip), findsNothing);
        expect(container.read(preferencesProvider).closeToTray, isTrue);

        await tester.tap(tileFinder);
        await tester.pumpAndSettle();
        expect(container.read(preferencesProvider).closeToTray, isFalse);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.windows),
    );

    testWidgets('hides close-to-tray setting on mobile platforms', (
      tester,
    ) async {
      await mountGeneralSettings(
        tester,
        platform: TargetPlatform.android,
        initialCloseToTray: true,
      );

      expect(find.widgetWithText(SettingsTile, '关闭至托盘'), findsNothing);
      expect(find.widgetWithText(SettingsTile, '自动检查更新'), findsOneWidget);
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));
  });
}
