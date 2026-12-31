part of 'settings_page.dart';

mixin _SettingsVoiceSubpageMixin
    on _SettingsPageStateBase, _SettingsGeneralSubpagesMixin {
  Future<void> _pickAudioDevice({required bool output}) async {
    final l10n = AppLocalizations.of(context);
    final choice = await showAppModal<AudioDeviceChoice>(
      context,
      title: output ? l10n.settingsOutputDevice : l10n.settingsInputDevice,
      builder: (context) => _AudioDevicePicker(output: output),
    );
    if (!mounted || choice == null) {
      return;
    }
    final controller = ref.read(audioDevicesProvider.notifier);
    await _applyAudioChange(
      () => output
          ? controller.selectOutput(choice.device)
          : controller.selectInput(choice.device),
    );
  }

  Future<void> _applyAudioChange(Future<void> Function() change) async {
    try {
      await change();
    } on CoreError catch (error) {
      if (!mounted) {
        return;
      }
      ref
          .read(noticeCenterProvider.notifier)
          .show(describeCoreError(error, AppLocalizations.of(context)));
    }
  }

  Widget _buildVoiceSubpageContent(
    AppLocalizations l10n, {
    required bool showHotkeys,
  }) => SectionColumn(
    children: [
      Consumer(
        builder: (context, ref, _) {
          final (:pttMode, :testingMic) = ref.watch(
            sessionViewProvider.select(
              (v) => (pttMode: v.pttMode, testingMic: v.testingMic),
            ),
          );
          final noiseSuppression = ref.watch(
            preferencesProvider.select((p) => p.noiseSuppression),
          );
          final activeAction = pttMode
              ? HotkeyAction.pushToTalk
              : HotkeyAction.toggleMic;
          return generateSection(
            title: l10n.settingsVoiceMicrophone,
            items: [
              SettingsTile(
                key: const ValueKey('settings-voice-ptt-mode'),
                icon: Icons.record_voice_over_rounded,
                title: l10n.settingsPttMode,
                trailing: Switch(
                  semanticLabel: l10n.settingsPttMode,
                  value: pttMode,
                  onChanged: (enabled) => unawaited(
                    ref.read(sessionViewProvider.notifier).setPttMode(enabled),
                  ),
                ),
                onTap: () => unawaited(
                  ref.read(sessionViewProvider.notifier).setPttMode(!pttMode),
                ),
              ),
              if (showHotkeys)
                Consumer(
                  builder: (context, ref, _) {
                    final binding = ref.watch(
                      preferencesProvider.select(
                        (p) => p.hotkeyFor(activeAction),
                      ),
                    );
                    final status = ref.watch(
                      hotkeyStatusesProvider.select(
                        (statuses) => statuses[activeAction],
                      ),
                    );
                    return _hotkeyTile(
                      l10n,
                      action: activeAction,
                      binding: binding,
                      status: status,
                      title: activeAction == HotkeyAction.pushToTalk
                          ? l10n.settingsPttHotkey
                          : l10n.settingsMicHotkey,
                    );
                  },
                ),
              SettingsTile(
                key: const ValueKey('settings-voice-noise-suppression'),
                icon: Icons.settings_voice_rounded,
                title: l10n.settingsNoiseSuppression,
                trailing: Switch(
                  semanticLabel: l10n.settingsNoiseSuppression,
                  value: noiseSuppression,
                  onChanged: ref
                      .read(preferencesProvider.notifier)
                      .setNoiseSuppression,
                ),
                onTap: () => ref
                    .read(preferencesProvider.notifier)
                    .setNoiseSuppression(!noiseSuppression),
              ),
              const _MicGainTile(),
              SettingsTile(
                key: const ValueKey('settings-voice-mic-test'),
                icon: Icons.hearing_rounded,
                title: l10n.settingsMicTest,
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (testingMic) ...[
                      const SizedBox(
                        width: 88,
                        height: 28,
                        child: MicTestMeter(),
                      ),
                      const SizedBox(width: 8),
                    ],
                    TonalButton(
                      key: const ValueKey('settings-voice-mic-test-toggle'),
                      size: TonalButtonSize.compact,
                      label: testingMic
                          ? l10n.settingsMicTestStop
                          : l10n.settingsMicTestStart,
                      onPressed: () => unawaited(
                        ref
                            .read(sessionViewProvider.notifier)
                            .setMicTest(!testingMic),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
      Consumer(
        builder: (context, ref, _) {
          final devicesView = ref.watch(audioDevicesProvider).asData?.value;
          return generateSection(
            title: l10n.settingsVoiceDevices,
            items: [
              SettingsTile(
                key: const ValueKey('settings-voice-input-device'),
                icon: Icons.mic_rounded,
                title: l10n.settingsInputDevice,
                subtitle:
                    devicesView?.currentInputName ?? l10n.settingsDeviceDefault,
                onTap: () => unawaited(_pickAudioDevice(output: false)),
              ),
              SettingsTile(
                key: const ValueKey('settings-voice-output-device'),
                icon: Icons.volume_up_rounded,
                title: l10n.settingsOutputDevice,
                subtitle:
                    devicesView?.currentOutputName ??
                    l10n.settingsDeviceDefault,
                onTap: () => unawaited(_pickAudioDevice(output: true)),
              ),
            ],
          );
        },
      ),
      Consumer(
        builder: (context, ref, _) {
          final voiceMeterSource = ref.watch(
            preferencesProvider.select((p) => p.voiceMeterSource),
          );
          return generateSection(
            title: l10n.settingsVoiceDisplay,
            items: [
              SettingsOptionsTile<VoiceMeterSource>(
                key: const ValueKey('settings-voice-meter'),
                icon: Icons.graphic_eq_rounded,
                title: l10n.settingsVoiceMeter,
                options: VoiceMeterSource.values,
                value: voiceMeterSource,
                textBuilder: (source) => _voiceMeterLabel(l10n, source),
                onChanged: (source) {
                  if (!mounted) return;
                  ref
                      .read(preferencesProvider.notifier)
                      .setVoiceMeterSource(source);
                },
              ),
            ],
          );
        },
      ),
    ],
  );
}

class _AudioDevicePicker extends ConsumerStatefulWidget {
  const _AudioDevicePicker({required this.output});

  final bool output;

  @override
  ConsumerState<_AudioDevicePicker> createState() => _AudioDevicePickerState();
}

class _AudioDevicePickerState extends ConsumerState<_AudioDevicePicker> {
  @override
  void initState() {
    super.initState();
    if (!ref.read(audioDevicesProvider).isLoading) {
      unawaited(ref.read(audioDevicesProvider.notifier).refresh());
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final devices = ref.watch(audioDevicesProvider);
    return devices.when(
      loading: () => Padding(
        padding: const EdgeInsets.symmetric(vertical: 20),
        child: Row(
          children: [
            const SizedBox(
              width: 16,
              height: 16,
              child: ActivityIndicator(size: 16),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                l10n.settingsAudioLoading,
                style: context.texts.bodyMedium?.copyWith(
                  color: context.scheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      ),
      error: (error, stackTrace) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Row(
          children: [
            Icon(
              Icons.error_outline_rounded,
              size: IconSizes.medium,
              color: context.scheme.error,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                l10n.settingsAudioUnavailable,
                style: context.texts.bodyMedium?.copyWith(
                  color: context.scheme.onSurfaceVariant,
                ),
              ),
            ),
            const SizedBox(width: 8),
            TextButton(
              onPressed: () => ref.invalidate(audioDevicesProvider),
              child: Text(l10n.commonRetry),
            ),
          ],
        ),
      ),
      data: (available) {
        final list = widget.output ? available.outputs : available.inputs;
        final selectedId = widget.output
            ? available.currentOutputId
            : available.currentInputId;
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SettingsOptionRow(
              label: l10n.settingsDeviceDefault,
              selected: selectedId == null,
              onTap: () =>
                  Navigator.of(context).pop(const AudioDeviceChoice(null)),
            ),
            for (final device in list)
              SettingsOptionRow(
                label: device.name,
                selected: device.id == selectedId,
                onTap: () =>
                    Navigator.of(context).pop(AudioDeviceChoice(device)),
              ),
          ],
        );
      },
    );
  }
}

String _voiceMeterLabel(AppLocalizations l10n, VoiceMeterSource source) =>
    switch (source) {
      VoiceMeterSource.microphone => l10n.settingsVoiceMeterMic,
      VoiceMeterSource.received => l10n.settingsVoiceMeterReceived,
    };

String formatMicGainDb(int gainDb) {
  final clamped = gainDb.clamp(-20, 20);
  return clamped > 0 ? '+$clamped dB' : '$clamped dB';
}

class _MicGainTile extends ConsumerStatefulWidget {
  const _MicGainTile();

  @override
  ConsumerState<_MicGainTile> createState() => _MicGainTileState();
}

class _MicGainTileState extends ConsumerState<_MicGainTile> {
  static const int _minGainDb = -20;
  static const int _maxGainDb = 20;
  static const int _divisions = _maxGainDb - _minGainDb;

  int? _draggingGainDb;
  SessionController? _controller;
  StreamSubscription<({bool input, bool output})>? _resetSub;

  @override
  void initState() {
    super.initState();
    _controller = ref.read(sessionViewProvider.notifier);
    _resetSub = ref.read(audioDeviceResetBusProvider).stream.listen((event) {
      if (event.input && _draggingGainDb != null && mounted) {
        setState(() => _draggingGainDb = null);
      }
    });
  }

  @override
  void dispose() {
    _resetSub?.cancel();
    if (_draggingGainDb case final pending?) {
      final controller = _controller;
      if (controller != null) {
        unawaited(controller.setMicGain(pending, persist: true));
      }
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = Theme.of(context).colorScheme;
    final committedGainDb = ref.watch(
      sessionViewProvider.select((view) => view.micGainDb),
    );
    final effectiveGainDb = (_draggingGainDb ?? committedGainDb).clamp(
      _minGainDb,
      _maxGainDb,
    );
    final formatted = formatMicGainDb(effectiveGainDb);

    return DecorationListItem(
      key: const ValueKey('settings-voice-mic-gain'),
      leading: Icon(
        Icons.tune_rounded,
        size: IconSizes.standard,
        color: scheme.onSurfaceVariant,
      ),
      contentPadding: const EdgeInsets.fromLTRB(16, 6, 16, 4),
      title: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  l10n.settingsMicGain,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyle.subheadline
                      .of(context)
                      .copyWith(color: scheme.onSurface),
                ),
              ),
              if (effectiveGainDb != 0) ...[
                TonalButtonTheme(
                  size: TonalButtonSize.section,
                  child: ElasticPress(
                    child: IconButton(
                      key: const ValueKey('settings-voice-mic-gain-reset'),
                      onPressed: () {
                        setState(() => _draggingGainDb = null);
                        unawaited(
                          ref
                              .read(sessionViewProvider.notifier)
                              .setMicGain(0, persist: true),
                        );
                      },
                      icon: Semantics(
                        label: l10n.settingsMicGainReset,
                        child: const GlyphIcon(AppGlyphs.reset),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 4),
              ],
              Text(
                formatted,
                key: const ValueKey('settings-voice-mic-gain-value'),
                style: AppTextStyle.subheadline
                    .of(context, emphasized: effectiveGainDb != 0)
                    .copyWith(
                      color: scheme.onSurfaceVariant,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
              ),
            ],
          ),
          MergeSemantics(
            child: Semantics(
              label: l10n.settingsMicGain,
              child: Slider(
                key: const ValueKey('settings-voice-mic-gain-slider'),
                min: _minGainDb.toDouble(),
                max: _maxGainDb.toDouble(),
                divisions: _divisions,
                value: effectiveGainDb.toDouble(),
                label: formatted,
                onChanged: (value) {
                  final next = value.round().clamp(_minGainDb, _maxGainDb);
                  setState(() => _draggingGainDb = next);
                  unawaited(
                    ref
                        .read(sessionViewProvider.notifier)
                        .setMicGain(next, persist: false),
                  );
                },
                onChangeEnd: (value) {
                  final next = value.round().clamp(_minGainDb, _maxGainDb);
                  setState(() => _draggingGainDb = null);
                  unawaited(
                    ref
                        .read(sessionViewProvider.notifier)
                        .setMicGain(next, persist: true),
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }
}
