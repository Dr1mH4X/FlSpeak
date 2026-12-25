part of 'settings_page.dart';

Future<String?> _pickSoundCueFile() async {
  const group = XTypeGroup(
    label: 'Audio',
    extensions: <String>['ogg', 'opus', 'wav', 'mp3', 'flac'],
  );
  final file = await openFile(acceptedTypeGroups: const <XTypeGroup>[group]);
  return file?.path;
}

final soundCueFilePickerProvider = Provider<Future<String?> Function()>(
  (ref) => _pickSoundCueFile,
);

mixin _SettingsSoundCuesSubpageMixin on _SettingsPageStateBase {
  Widget _buildSoundCuesSubpageContent(AppLocalizations l10n) => Consumer(
    builder: (context, ref, _) {
      final soundCues = ref.watch(
        sessionViewProvider.select((view) => view.soundCues),
      );
      final customCueIds = <String>{
        for (final entry in soundCues.customFiles) entry.cueId,
      };
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          generateSection(
            title: l10n.settingsSoundCues,
            items: [
              SettingsTile(
                key: const ValueKey('settings-sound-cues-enabled'),
                icon: Icons.notifications_active_outlined,
                title: l10n.settingsSoundCuesEnabled,
                trailing: Switch(
                  semanticLabel: l10n.settingsSoundCuesEnabled,
                  value: soundCues.enabled,
                  onChanged: (enabled) =>
                      _updateSoundCuesEnabled(ref, soundCues, enabled: enabled),
                ),
                onTap: () => _updateSoundCuesEnabled(
                  ref,
                  soundCues,
                  enabled: !soundCues.enabled,
                ),
              ),
              const _SoundCueVolumeTile(),
            ],
          ),
          generateSection(
            title: l10n.settingsSoundCuesEvents,
            items: [
              for (final group in SoundCueGroup.values)
                _buildSoundCueGroupTile(
                  l10n,
                  ref,
                  soundCues: soundCues,
                  group: group,
                  hasCustom: cuesForGroup(group)
                      .any((cue) => customCueIds.contains(cue.id)),
                ),
            ],
          ),
        ],
      );
    },
  );

  void _updateSoundCuesEnabled(
    WidgetRef ref,
    CoreSoundCuesSettings current, {
    required bool enabled,
  }) {
    unawaited(
      ref
          .read(sessionViewProvider.notifier)
          .setSoundCuesConfig(
            CoreSoundCuesSettings(
              enabled: enabled,
              volumePercent: current.volumePercent,
              events: current.events,
              customFiles: current.customFiles,
            ),
            persist: true,
          ),
    );
  }

  Widget _buildSoundCueGroupTile(
    AppLocalizations l10n,
    WidgetRef ref, {
    required CoreSoundCuesSettings soundCues,
    required SoundCueGroup group,
    required bool hasCustom,
  }) {
    final enabled = _isGroupEnabled(soundCues.events, group);
    return SettingsTile(
      key: ValueKey('settings-sound-cue-group-${group.name}'),
      icon: _soundCueGroupIcon(group),
      title: _soundCueGroupLabel(l10n, group),
      subtitle: hasCustom ? l10n.settingsSoundCueCustom : null,
      trailing: Switch(
        semanticLabel: _soundCueGroupLabel(l10n, group),
        value: enabled,
        onChanged: (next) => _toggleSoundCueGroup(ref, soundCues, group, next),
      ),
      onTap: () => unawaited(
        showAppModal<void>(
          context,
          title: _soundCueGroupLabel(l10n, group),
          builder: (_) => _SoundCueGroupModal(group: group),
        ),
      ),
    );
  }

  void _toggleSoundCueGroup(
    WidgetRef ref,
    CoreSoundCuesSettings current,
    SoundCueGroup group,
    bool enabled,
  ) {
    final nextEvents = _withGroupEnabled(current.events, group, enabled);
    unawaited(
      ref
          .read(sessionViewProvider.notifier)
          .setSoundCuesConfig(
            CoreSoundCuesSettings(
              enabled: current.enabled,
              volumePercent: current.volumePercent,
              events: nextEvents,
              customFiles: current.customFiles,
            ),
            persist: true,
          ),
    );
  }
}

bool _isGroupEnabled(CoreSoundCueEventToggles toggles, SoundCueGroup group) =>
    switch (group) {
      SoundCueGroup.connection => toggles.connection,
      SoundCueGroup.channel => toggles.channel,
      SoundCueGroup.poke => toggles.poke,
      SoundCueGroup.directMessage => toggles.directMessage,
      SoundCueGroup.microphone => toggles.microphone,
      SoundCueGroup.speaker => toggles.speaker,
      SoundCueGroup.screenShare => toggles.screenShare,
    };

CoreSoundCueEventToggles _withGroupEnabled(
  CoreSoundCueEventToggles toggles,
  SoundCueGroup group,
  bool enabled,
) => CoreSoundCueEventToggles(
  connection: group == SoundCueGroup.connection ? enabled : toggles.connection,
  channel: group == SoundCueGroup.channel ? enabled : toggles.channel,
  poke: group == SoundCueGroup.poke ? enabled : toggles.poke,
  directMessage: group == SoundCueGroup.directMessage
      ? enabled
      : toggles.directMessage,
  microphone: group == SoundCueGroup.microphone ? enabled : toggles.microphone,
  speaker: group == SoundCueGroup.speaker ? enabled : toggles.speaker,
  screenShare: group == SoundCueGroup.screenShare
      ? enabled
      : toggles.screenShare,
);

IconData _soundCueGroupIcon(SoundCueGroup group) => switch (group) {
  SoundCueGroup.connection => Icons.link_rounded,
  SoundCueGroup.channel => Icons.meeting_room_outlined,
  SoundCueGroup.poke => Icons.touch_app_outlined,
  SoundCueGroup.directMessage => Icons.chat_bubble_outline_rounded,
  SoundCueGroup.microphone => Icons.mic_none_rounded,
  SoundCueGroup.speaker => Icons.volume_up_outlined,
  SoundCueGroup.screenShare => Icons.screen_share_outlined,
};

String _soundCueGroupLabel(AppLocalizations l10n, SoundCueGroup group) =>
    switch (group) {
      SoundCueGroup.connection => l10n.settingsSoundCueGroupConnection,
      SoundCueGroup.channel => l10n.settingsSoundCueGroupChannel,
      SoundCueGroup.poke => l10n.settingsSoundCueGroupPoke,
      SoundCueGroup.directMessage => l10n.settingsSoundCueGroupDirectMessage,
      SoundCueGroup.microphone => l10n.settingsSoundCueGroupMicrophone,
      SoundCueGroup.speaker => l10n.settingsSoundCueGroupSpeaker,
      SoundCueGroup.screenShare => l10n.settingsSoundCueGroupScreenShare,
    };

String _soundCueLabel(AppLocalizations l10n, SoundCueKind cue) => switch (cue) {
  SoundCueKind.connect => l10n.settingsSoundCueConnect,
  SoundCueKind.disconnect => l10n.settingsSoundCueDisconnect,
  SoundCueKind.channelJoin => l10n.settingsSoundCueChannelJoin,
  SoundCueKind.channelLeave => l10n.settingsSoundCueChannelLeave,
  SoundCueKind.poke => l10n.settingsSoundCuePoke,
  SoundCueKind.dmReceive => l10n.settingsSoundCueDmReceive,
  SoundCueKind.micUnmute => l10n.settingsSoundCueMicUnmute,
  SoundCueKind.micMute => l10n.settingsSoundCueMicMute,
  SoundCueKind.speakerUnmute => l10n.settingsSoundCueSpeakerUnmute,
  SoundCueKind.speakerMute => l10n.settingsSoundCueSpeakerMute,
  SoundCueKind.streamStart => l10n.settingsSoundCueStreamStart,
  SoundCueKind.streamJoin => l10n.settingsSoundCueStreamJoin,
  SoundCueKind.streamStop => l10n.settingsSoundCueStreamStop,
};

class _SoundCueVolumeTile extends ConsumerStatefulWidget {
  const _SoundCueVolumeTile();

  @override
  ConsumerState<_SoundCueVolumeTile> createState() =>
      _SoundCueVolumeTileState();
}

class _SoundCueVolumeTileState extends ConsumerState<_SoundCueVolumeTile> {
  static const int _minVolume = 0;
  static const int _maxVolume = 100;

  int? _draggingVolume;
  SessionController? _controller;
  CoreSoundCuesSettings? _lastSettings;

  @override
  void initState() {
    super.initState();
    _controller = ref.read(sessionViewProvider.notifier);
  }

  @override
  void dispose() {
    if (_draggingVolume case final pending?) {
      final controller = _controller;
      final current = _lastSettings;
      if (controller != null && current != null) {
        unawaited(
          controller.setSoundCuesConfig(
            CoreSoundCuesSettings(
              enabled: current.enabled,
              volumePercent: pending,
              events: current.events,
              customFiles: current.customFiles,
            ),
            persist: true,
          ),
        );
      }
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = Theme.of(context).colorScheme;
    final soundCues = ref.watch(
      sessionViewProvider.select((view) => view.soundCues),
    );
    _lastSettings = soundCues;
    final effectiveVolume = (_draggingVolume ?? soundCues.volumePercent).clamp(
      _minVolume,
      _maxVolume,
    );
    final formatted = '$effectiveVolume%';

    return DecorationListItem(
      key: const ValueKey('settings-sound-cues-volume'),
      leading: Icon(
        Icons.volume_up_rounded,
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
                  l10n.settingsSoundCuesVolume,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyle.subheadline
                      .of(context)
                      .copyWith(color: scheme.onSurface),
                ),
              ),
              Text(
                formatted,
                key: const ValueKey('settings-sound-cues-volume-value'),
                style: AppTextStyle.subheadline
                    .of(context, emphasized: effectiveVolume != 100)
                    .copyWith(
                      color: scheme.onSurfaceVariant,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
              ),
            ],
          ),
          MergeSemantics(
            child: Semantics(
              label: l10n.settingsSoundCuesVolume,
              child: Slider(
                key: const ValueKey('settings-sound-cues-volume-slider'),
                min: _minVolume.toDouble(),
                max: _maxVolume.toDouble(),
                divisions: _maxVolume,
                value: effectiveVolume.toDouble(),
                label: formatted,
                onChanged: (value) {
                  final next = value.round().clamp(_minVolume, _maxVolume);
                  final current = ref.read(sessionViewProvider).soundCues;
                  setState(() => _draggingVolume = next);
                  unawaited(
                    ref
                        .read(sessionViewProvider.notifier)
                        .setSoundCuesConfig(
                          CoreSoundCuesSettings(
                            enabled: current.enabled,
                            volumePercent: next,
                            events: current.events,
                            customFiles: current.customFiles,
                          ),
                          persist: false,
                        ),
                  );
                },
                onChangeEnd: (value) {
                  final next = value.round().clamp(_minVolume, _maxVolume);
                  final current = ref.read(sessionViewProvider).soundCues;
                  setState(() => _draggingVolume = null);
                  unawaited(
                    ref
                        .read(sessionViewProvider.notifier)
                        .setSoundCuesConfig(
                          CoreSoundCuesSettings(
                            enabled: current.enabled,
                            volumePercent: next,
                            events: current.events,
                            customFiles: current.customFiles,
                          ),
                          persist: true,
                        ),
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

class _SoundCueGroupModal extends ConsumerWidget {
  const _SoundCueGroupModal({required this.group});

  final SoundCueGroup group;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final scheme = Theme.of(context).colorScheme;
    final soundCues = ref.watch(
      sessionViewProvider.select((view) => view.soundCues),
    );
    final customByCueId = <String, String>{
      for (final entry in soundCues.customFiles) entry.cueId: entry.filename,
    };
    final cues = cuesForGroup(group);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final cue in cues) ...[
          Padding(
            key: ValueKey('sound-cue-${cue.id}'),
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        _soundCueLabel(l10n, cue),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTextStyle.subheadline
                            .of(context)
                            .copyWith(color: scheme.onSurface),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        customByCueId[cue.id] ?? l10n.settingsSoundCueDefault,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTextStyle.footnote
                            .of(context)
                            .copyWith(color: scheme.onSurfaceVariant),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                IconButton(
                  key: ValueKey('sound-cue-${cue.id}-preview'),
                  onPressed: () => unawaited(
                    ref
                        .read(sessionViewProvider.notifier)
                        .previewSoundCue(cue.id),
                  ),
                  icon: Semantics(
                    label: l10n.settingsSoundCuePreview,
                    child: const Icon(Icons.play_arrow_rounded),
                  ),
                ),
                const SizedBox(width: 4),
                TonalButton(
                  key: ValueKey('sound-cue-${cue.id}-replace'),
                  size: TonalButtonSize.compact,
                  label: l10n.settingsSoundCueReplace,
                  onPressed: () => unawaited(() async {
                    final picker = ref.read(soundCueFilePickerProvider);
                    final path = await picker();
                    if (!context.mounted || path == null || path.isEmpty) {
                      return;
                    }
                    await ref
                        .read(sessionViewProvider.notifier)
                        .setCustomSoundCue(cue.id, path);
                  }()),
                ),
                if (customByCueId.containsKey(cue.id)) ...[
                  const SizedBox(width: 4),
                  IconButton(
                    key: ValueKey('sound-cue-${cue.id}-reset'),
                    onPressed: () => unawaited(
                      ref
                          .read(sessionViewProvider.notifier)
                          .clearCustomSoundCue(cue.id),
                    ),
                    icon: Semantics(
                      label: l10n.settingsSoundCueReset,
                      child: const GlyphIcon(AppGlyphs.reset),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ],
    );
  }
}
