import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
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

import 'package:flspeak/core/models.dart';
import 'package:flspeak/core/preferences.dart';
import 'package:flspeak/core/providers.dart';
import 'package:flspeak/features/settings/settings_page.dart';
import 'package:flspeak/l10n/app_localizations.dart';
import 'package:flspeak/localization.dart';
import 'package:flspeak/theme/app_theme.dart';
import 'package:flspeak/widgets/prism.dart';

typedef _SoundCuesConfigCall = ({CoreSoundCuesSettings config, bool persist});

class _SoundCuesCore extends Fake implements CoreSession {
  @override
  Future<AudioDevicesView> listAudioDevices() async =>
      const AudioDevicesView(inputs: [], outputs: []);
}

class _Controller extends SessionController {
  final configCalls = <_SoundCuesConfigCall>[];
  final previews = <String>[];
  final imports = <({String cueId, String sourcePath})>[];
  final clears = <String>[];

  @override
  SessionView build() => const SessionView(
    state: CoreSessionState.connected(clientId: 1, channelId: 1),
    soundCues: defaultSoundCuesSettings,
  );

  @override
  Future<void> setSoundCuesConfig(
    CoreSoundCuesSettings config, {
    required bool persist,
  }) async {
    configCalls.add((config: config, persist: persist));
    state = state.copyWith(
      soundCues: CoreSoundCuesSettings(
        enabled: config.enabled,
        volumePercent: config.volumePercent,
        events: config.events,
        customFiles: state.soundCues.customFiles,
      ),
    );
  }

  @override
  Future<void> previewSoundCue(String cueId) async {
    previews.add(cueId);
  }

  @override
  Future<bool> setCustomSoundCue(String cueId, String sourcePath) async {
    imports.add((cueId: cueId, sourcePath: sourcePath));
    final next = [
      for (final entry in state.soundCues.customFiles)
        if (entry.cueId != cueId) entry,
      CoreSoundCueCustomFile(cueId: cueId, filename: '$cueId.wav'),
    ];
    state = state.copyWith(
      soundCues: CoreSoundCuesSettings(
        enabled: state.soundCues.enabled,
        volumePercent: state.soundCues.volumePercent,
        events: state.soundCues.events,
        customFiles: next,
      ),
    );
    return true;
  }

  @override
  Future<bool> clearCustomSoundCue(String cueId) async {
    clears.add(cueId);
    final next = [
      for (final entry in state.soundCues.customFiles)
        if (entry.cueId != cueId) entry,
    ];
    state = state.copyWith(
      soundCues: CoreSoundCuesSettings(
        enabled: state.soundCues.enabled,
        volumePercent: state.soundCues.volumePercent,
        events: state.soundCues.events,
        customFiles: next,
      ),
    );
    return true;
  }
}

void main() {
  testWidgets(
    'Level 3 Sound Cues exposes master switch, volume slider, 7 group toggles, and group modal preview/replace/reset',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      late _Controller controller;
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(_SoundCuesCore()),
          sessionViewProvider.overrideWith(() => controller = _Controller()),
          preferencesStoreProvider.overrideWithValue(
            PreferencesStore.inMemory(
              preferences: const SessionPreferences(
                nickname: 'Alpha',
                locale: 'zh',
              ),
            ),
          ),
          startupUpdateCheckEnabledProvider.overrideWithValue(false),
          soundCueFilePickerProvider.overrideWithValue(
            () async => '/tmp/custom-poke.wav',
          ),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildAppTheme(Brightness.light),
            locale: const Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) =>
                PrismRootScope(brightness: Brightness.light, child: child!),
            home: const SettingsPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final zh = lookupAppLocalizations(const Locale('zh'));
      // Overview -> General (zero ListHeader) -> Sound Cues (has ListHeader).
      await tester.tap(find.byKey(const ValueKey('settings-general')));
      await tester.pumpAndSettle();
      expect(find.byType(ListHeader), findsNothing);
      expect(
        find.byKey(const ValueKey('settings-general-sound-cues')),
        findsOneWidget,
      );

      await tester.tap(
        find.byKey(const ValueKey('settings-general-sound-cues')),
      );
      await tester.pumpAndSettle();
      expect(find.byType(ListHeader), findsNWidgets(2));
      expect(find.byType(Tooltip), findsNothing);

      // Verify all 7 event groups.
      for (final group in SoundCueGroup.values) {
        expect(
          find.byKey(ValueKey('settings-sound-cue-group-${group.name}')),
          findsOneWidget,
        );
      }

      // Master switch toggles and persists.
      await tester.tap(
        find.byKey(const ValueKey('settings-sound-cues-enabled')),
      );
      await tester.pumpAndSettle();
      expect(controller.configCalls.last.config.enabled, isFalse);
      expect(controller.configCalls.last.persist, isTrue);

      // Volume slider drags without persisting and commits on end.
      final slider = tester.widget<Slider>(
        find.byKey(const ValueKey('settings-sound-cues-volume-slider')),
      );
      slider.onChanged!(42);
      await tester.pump();
      expect(find.text('42%'), findsOneWidget);
      expect(controller.configCalls.last.persist, isFalse);
      expect(controller.configCalls.last.config.volumePercent, 42);

      slider.onChangeEnd!(42);
      await tester.pump();
      expect(controller.configCalls.last.persist, isTrue);
      expect(controller.configCalls.last.config.volumePercent, 42);

      // Group modal supports preview, replace, and reset.
      await tester.tap(
        find.byKey(const ValueKey('settings-sound-cue-group-poke')),
      );
      await tester.pumpAndSettle();
      expect(find.text(zh.settingsSoundCuePoke), findsOneWidget);
      expect(find.text(zh.settingsSoundCueDefault), findsOneWidget);
      expect(find.byKey(const ValueKey('sound-cue-poke-reset')), findsNothing);
      expect(find.byType(Tooltip), findsNothing);

      await tester.tap(find.byKey(const ValueKey('sound-cue-poke-preview')));
      await tester.pump();
      expect(controller.previews, ['poke']);

      await tester.tap(find.byKey(const ValueKey('sound-cue-poke-replace')));
      await tester.pumpAndSettle();
      expect(controller.imports, [
        (cueId: 'poke', sourcePath: '/tmp/custom-poke.wav'),
      ]);
      expect(find.text('poke.wav'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('sound-cue-poke-reset')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey('sound-cue-poke-reset')));
      await tester.pumpAndSettle();
      expect(controller.clears, ['poke']);
      expect(find.text(zh.settingsSoundCueDefault), findsOneWidget);

      // Dismiss modal and inspect the Screen Share group (3 cues: start, join, stop).
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      final screenShareTile = find.byKey(
        const ValueKey('settings-sound-cue-group-screenShare'),
      );
      await tester.ensureVisible(screenShareTile);
      await tester.tap(screenShareTile);
      await tester.pumpAndSettle();
      expect(find.text(zh.settingsSoundCueStreamStart), findsOneWidget);
      expect(find.text(zh.settingsSoundCueStreamJoin), findsOneWidget);
      expect(find.text(zh.settingsSoundCueStreamStop), findsOneWidget);
      expect(
        find.byKey(const ValueKey('sound-cue-stream_start-preview')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('sound-cue-stream_join-preview')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('sound-cue-stream_stop-preview')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey('sound-cue-stream_start-preview')),
      );
      await tester.pump();
      expect(controller.previews, ['poke', 'stream_start']);
    },
  );
}
