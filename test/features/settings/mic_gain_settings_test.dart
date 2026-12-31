import 'dart:async';

import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart'
    hide
        ButtonStyle,
        FilledButton,
        IconButton,
        OutlinedButton,
        PopupMenuItem,
        Slider,
        Switch,
        TextButton;

import 'package:flspeak/core/audio_selection.dart';
import 'package:flspeak/core/preferences.dart';
import 'package:flspeak/core/providers.dart';
import 'package:flspeak/core/update_check.dart';
import 'package:flspeak/features/settings/settings_page.dart';
import 'package:flspeak/l10n/app_localizations.dart';
import 'package:flspeak/localization.dart';
import 'package:flspeak/theme/app_theme.dart';
import 'package:flspeak/widgets/prism.dart';

typedef _MicGainCall = ({int gainDb, bool persist});

class _MicGainCore extends Fake implements CoreSession {
  _MicGainCore(this.controller);

  final StreamController<CoreEvent> controller;
  final gainCalls = <_MicGainCall>[];
  final Map<String, int> deviceGains = <String, int>{
    'mic-builtin': 0,
    'mic-usb': -8,
  };
  String? currentInputId;

  String get _activeKey => currentInputId ?? 'mic-builtin';

  int get currentGainDb => deviceGains[_activeKey] ?? 0;

  void emitVoice({int? gainDb}) {
    controller.add(
      CoreEvent.voice(
        state: CoreVoiceState(
          muted: false,
          deafened: false,
          away: false,
          pttMode: false,
          pttActive: false,
          inputReady: true,
          outputReady: true,
          micGainDb: gainDb ?? currentGainDb,
        ),
      ),
    );
  }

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
  Future<AudioDevicesView> listAudioDevices() async {
    emitVoice();
    return AudioDevicesView(
      inputs: const [
        AudioDeviceView(
          id: 'mic-builtin',
          name: 'Built-in Mic',
          isDefault: true,
        ),
        AudioDeviceView(id: 'mic-usb', name: 'USB Mic', isDefault: false),
      ],
      outputs: const [],
      currentInputId: currentInputId,
    );
  }

  @override
  Future<void> setAudioDevices({String? input, String? output}) async {
    currentInputId = input;
    emitVoice();
  }

  @override
  Future<void> setMicGain({required int gainDb, required bool persist}) async {
    gainCalls.add((gainDb: gainDb, persist: persist));
    deviceGains[_activeKey] = gainDb;
    emitVoice(gainDb: gainDb);
  }

  @override
  Future<void> setPowerMode({required CorePowerMode mode}) async {}
}

class _Update extends UpdateController {
  @override
  UpdateStateView build() => const UpdateStateView(available: false);
}

ProviderContainer _container(_MicGainCore core) => ProviderContainer(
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

void main() {
  testWidgets(
    'mic gain slider sits between noise suppression and mic test, streams drag updates, persists on release, resets, and tracks device switches',
    (tester) async {
      final events = StreamController<CoreEvent>.broadcast();
      addTearDown(events.close);
      final core = _MicGainCore(events);
      final container = _container(core);
      addTearDown(container.dispose);

      await tester.pumpWidget(_app(container, _voicePage));
      await tester.pumpAndSettle();

      final zh = lookupAppLocalizations(const Locale('zh'));
      final noiseTile = find.byKey(
        const ValueKey('settings-voice-noise-suppression'),
      );
      final gainTile = find.byKey(const ValueKey('settings-voice-mic-gain'));
      final gainTitle = find.descendant(
        of: gainTile,
        matching: find.text(zh.settingsMicGain),
      );
      final micTestTile = find.byKey(const ValueKey('settings-voice-mic-test'));

      expect(gainTitle, findsOneWidget);
      expect(find.text('0 dB'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('settings-voice-mic-gain-reset')),
        findsNothing,
      );
      expect(
        tester.getTopLeft(gainTitle).dy,
        greaterThan(tester.getTopLeft(noiseTile).dy),
      );
      expect(
        tester.getTopLeft(micTestTile).dy,
        greaterThan(tester.getTopLeft(gainTitle).dy),
      );

      // 拖动滑块过程下发 persist=false，松手结束下发 persist=true。
      final sliderFinder = find.byType(Slider);
      expect(sliderFinder, findsOneWidget);
      final gesture = await tester.startGesture(tester.getCenter(sliderFinder));
      await gesture.moveBy(const Offset(120, 0));
      await tester.pump();
      expect(
        core.gainCalls.any((call) => !call.persist && call.gainDb > 0),
        isTrue,
      );

      await gesture.up();
      await tester.pumpAndSettle();
      expect(core.gainCalls.last.persist, isTrue);
      final boostedDb = core.gainCalls.last.gainDb;
      expect(boostedDb, greaterThan(0));
      expect(find.text('+$boostedDb dB'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('settings-voice-mic-gain-reset')),
        findsOneWidget,
      );

      // 无障碍语义步进（onDecrease / 键盘同源 _adjust）同样按 1 dB 步进并立即持久化。
      final semanticsHandle = tester.ensureSemantics();
      try {
        final sliderNode = tester.getSemantics(sliderFinder);
        expect(sliderNode.label, contains(zh.settingsMicGain));
        tester.semantics.performAction(
          find.semantics.byAction(SemanticsAction.decrease),
          SemanticsAction.decrease,
        );
        await tester.pumpAndSettle();
        expect(core.gainCalls.last, (gainDb: boostedDb - 1, persist: true));
      } finally {
        semanticsHandle.dispose();
      }

      // 切换到另一台已记忆负增益（-8 dB）的输入设备时，界面滑块自动同步。
      await container
          .read(audioDevicesProvider.notifier)
          .selectInput(
            const AudioDeviceView(
              id: 'mic-usb',
              name: 'USB Mic',
              isDefault: false,
            ),
          );
      await tester.pumpAndSettle();
      expect(find.text('-8 dB'), findsOneWidget);

      // 点击一键归零将当前生效设备恢复为 0 dB 并隐藏重置按钮。
      await tester.tap(
        find.byKey(const ValueKey('settings-voice-mic-gain-reset')),
      );
      await tester.pumpAndSettle();
      expect(core.gainCalls.last, (gainDb: 0, persist: true));
      expect(find.text('0 dB'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('settings-voice-mic-gain-reset')),
        findsNothing,
      );

      // 设备拔出触发回退系统默认时，自动切回内置麦此前保存的增益。
      core.currentInputId = null;
      events.add(const CoreEvent.audioDevicesReset(input: true, output: false));
      core.emitVoice(gainDb: boostedDb - 1);
      await tester.pumpAndSettle();
      expect(find.text('+${boostedDb - 1} dB'), findsOneWidget);
      expect(find.byType(Tooltip), findsNothing);
    },
  );

  testWidgets(
    'mic gain tile renders without overflow in dark mode on narrow screens and coalesces rapid drag updates without dropping persist',
    (tester) async {
      tester.view.physicalSize = const Size(560, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final events = StreamController<CoreEvent>.broadcast();
      addTearDown(events.close);
      final gate = Completer<void>();
      final core = _GatedMicGainCore(events, gate);
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          updateProvider.overrideWith(_Update.new),
          appVersionProvider.overrideWithValue('0.1.0'),
          storePathProvider.overrideWithValue(
            '/tmp/flspeak-test/preferences.json',
          ),
          preferencesStoreProvider.overrideWithValue(
            PreferencesStore.inMemory(
              preferences: const SessionPreferences(
                nickname: 'Test',
                locale: 'en',
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildAppTheme(Brightness.dark),
            locale: const Locale('en'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) =>
                PrismRootScope(brightness: Brightness.dark, child: child!),
            home: _voicePage,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.text(lookupAppLocalizations(const Locale('en')).settingsMicGain),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);

      // 首笔调用在途期间连续触发多次拖动与最终松手持久化，不得丢失 persist=true。
      final notifier = container.read(sessionViewProvider.notifier);
      final first = notifier.setMicGain(3, persist: false);
      unawaited(notifier.setMicGain(7, persist: false));
      unawaited(notifier.setMicGain(11, persist: true));
      unawaited(notifier.setMicGain(12, persist: false));
      gate.complete();
      await first;
      await tester.pumpAndSettle();

      expect(core.gainCalls.first, (gainDb: 3, persist: false));
      expect(core.gainCalls.last, (gainDb: 12, persist: true));
      expect(find.text('+12 dB'), findsOneWidget);
    },
  );
}

class _GatedMicGainCore extends _MicGainCore {
  _GatedMicGainCore(super.controller, this.firstCallGate);

  final Completer<void> firstCallGate;
  bool _gatedOnce = false;

  @override
  Future<void> setMicGain({required int gainDb, required bool persist}) async {
    if (!_gatedOnce) {
      _gatedOnce = true;
      await firstCallGate.future;
    }
    return super.setMicGain(gainDb: gainDb, persist: persist);
  }
}
