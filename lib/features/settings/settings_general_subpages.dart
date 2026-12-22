part of 'settings_page.dart';

mixin _SettingsGeneralSubpagesMixin on _SettingsPageStateBase {
  Future<void> _authorizeHotkey() async {
    switch (defaultTargetPlatform) {
      case TargetPlatform.macOS:
        const hotkey = GlobalHotkey();
        final granted = await hotkey.requestPermission();
        if (granted) {
          if (mounted) {
            ref
                .read(hotkeyStatusesProvider.notifier)
                .requestRetry(manual: true);
          }
          return;
        }
        await hotkey.openPermissionSettings();
      case TargetPlatform.linux:
        ref.read(hotkeyStatusesProvider.notifier).requestRetry(manual: true);
      case TargetPlatform.windows:
      case TargetPlatform.android:
      case TargetPlatform.iOS:
      case TargetPlatform.fuchsia:
        return;
    }
  }

  String _hotkeyActionTitle(AppLocalizations l10n, HotkeyAction action) =>
      switch (action) {
        HotkeyAction.toggleMic => l10n.settingsHotkeyToggleMic,
        HotkeyAction.toggleSpeaker => l10n.settingsHotkeyToggleSpeaker,
        HotkeyAction.pushToTalk => l10n.settingsHotkeyPushToTalk,
        HotkeyAction.toggleAway => l10n.settingsHotkeyToggleAway,
        HotkeyAction.toggleVoiceMode => l10n.settingsHotkeyToggleVoiceMode,
        HotkeyAction.disconnect => l10n.settingsHotkeyDisconnect,
        HotkeyAction.toggleScreenShare => l10n.settingsHotkeyToggleScreenShare,
      };

  IconData _hotkeyActionIcon(HotkeyAction action) => switch (action) {
    HotkeyAction.toggleMic => Icons.mic_rounded,
    HotkeyAction.toggleSpeaker => Icons.volume_up_rounded,
    HotkeyAction.pushToTalk => Icons.record_voice_over_rounded,
    HotkeyAction.toggleAway => Icons.nights_stay_outlined,
    HotkeyAction.toggleVoiceMode => Icons.campaign_outlined,
    HotkeyAction.disconnect => Icons.link_off_rounded,
    HotkeyAction.toggleScreenShare => Icons.screen_share_outlined,
  };

  String _hotkeySubtitle(
    AppLocalizations l10n,
    HotkeyBinding? binding,
    HotkeyActionStatus? status,
  ) {
    if (binding == null) return l10n.settingsPttHotkeyNone;
    final label = binding.formatLabel();
    return switch (status?.state) {
      HotkeyRegistrationState.permissionDenied =>
        switch (defaultTargetPlatform) {
          TargetPlatform.macOS =>
            '$label · ${l10n.settingsPttHotkeyPermissionRequired}',
          TargetPlatform.linux =>
            '$label · ${l10n.settingsPttHotkeyPortalPermissionRequired}',
          TargetPlatform.windows =>
            '$label · ${l10n.settingsPttHotkeyInAppOnly}',
          TargetPlatform.android ||
          TargetPlatform.iOS ||
          TargetPlatform.fuchsia => label,
        },
      HotkeyRegistrationState.unsupportedPlatform ||
      HotkeyRegistrationState.unsupportedKey ||
      HotkeyRegistrationState.conflict ||
      HotkeyRegistrationState.failed =>
        '$label · ${l10n.settingsPttHotkeyInAppOnly}',
      HotkeyRegistrationState.inactive ||
      HotkeyRegistrationState.registered ||
      null => label,
    };
  }

  Widget _hotkeyTile(
    AppLocalizations l10n, {
    required HotkeyAction action,
    required HotkeyBinding? binding,
    required HotkeyActionStatus? status,
    String? title,
  }) {
    final tileKey = ValueKey('settings-hotkey-${action.name}');
    return SettingsTile(
      key: tileKey,
      icon: _hotkeyActionIcon(action),
      title: title ?? _hotkeyActionTitle(l10n, action),
      subtitle: _hotkeySubtitle(l10n, binding, status),
      trailing: binding != null && status?.needsPermission == true
          ? TonalButton(
              key: ValueKey('settings-hotkey-${action.name}-authorize'),
              size: TonalButtonSize.compact,
              label: l10n.settingsPttHotkeyGrantPermission,
              onPressed: () => unawaited(_authorizeHotkey()),
            )
          : null,
      onTap: () => unawaited(pickHotkey(context, ref, action)),
    );
  }

  Widget _buildHotkeysSubpageContent(AppLocalizations l10n) => Consumer(
    builder: (context, ref, _) {
      final hotkeys = ref.watch(preferencesProvider.select((p) => p.hotkeys));
      final hotkeyStatuses = ref.watch(hotkeyStatusesProvider);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          generateSection(
            title: l10n.settingsHotkeysSection,
            items: [
              for (final action in HotkeyAction.values)
                _hotkeyTile(
                  l10n,
                  action: action,
                  binding: hotkeys[action],
                  status: hotkeyStatuses[action],
                ),
            ],
          ),
        ],
      );
    },
  );

  Widget _buildScreenShareSubpageContent(AppLocalizations l10n) => Consumer(
    builder: (context, ref, _) {
      final (:resolution, :frameRate, :codec, :degradation) = ref.watch(
        preferencesProvider.select(
          (p) => (
            resolution: p.screenShareResolution,
            frameRate: p.screenShareFrameRate,
            codec: p.screenShareCodec,
            degradation: p.screenShareDegradation,
          ),
        ),
      );
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          generateSection(
            title: l10n.settingsScreenShareCapture,
            items: [
              SettingsOptionsTile<ScreenShareResolutionPreset>(
                key: const ValueKey('settings-screen-share-resolution'),
                icon: Icons.hd_rounded,
                title: l10n.settingsScreenShareResolution,
                options: ScreenShareResolutionPreset.values,
                value: resolution,
                textBuilder: (preset) =>
                    _screenShareResolutionLabel(l10n, preset),
                onChanged: (preset) {
                  if (!mounted) return;
                  ref
                      .read(preferencesProvider.notifier)
                      .setScreenShareResolution(preset);
                },
              ),
              SettingsOptionsTile<ScreenShareFrameRatePreset>(
                key: const ValueKey('settings-screen-share-frame-rate'),
                icon: Icons.speed_rounded,
                title: l10n.settingsScreenShareFrameRate,
                options: ScreenShareFrameRatePreset.values,
                value: frameRate,
                textBuilder: (preset) =>
                    _screenShareFrameRateLabel(l10n, preset),
                onChanged: (preset) {
                  if (!mounted) return;
                  ref
                      .read(preferencesProvider.notifier)
                      .setScreenShareFrameRate(preset);
                },
              ),
            ],
          ),
          generateSection(
            title: l10n.settingsScreenShareEncoding,
            items: [
              SettingsOptionsTile<ScreenShareCodecPreference>(
                key: const ValueKey('settings-screen-share-codec'),
                icon: Icons.memory_rounded,
                title: l10n.settingsScreenShareCodec,
                options: ScreenShareCodecPreference.values,
                value: codec,
                textBuilder: (value) => _screenShareCodecLabel(l10n, value),
                onChanged: (value) {
                  if (!mounted) return;
                  ref
                      .read(preferencesProvider.notifier)
                      .setScreenShareCodec(value);
                },
              ),
              SettingsOptionsTile<ScreenShareDegradationPreference>(
                key: const ValueKey('settings-screen-share-degradation'),
                icon: Icons.network_check_rounded,
                title: l10n.settingsScreenShareDegradation,
                options: ScreenShareDegradationPreference.values,
                value: degradation,
                textBuilder: (value) =>
                    _screenShareDegradationLabel(l10n, value),
                onChanged: (value) {
                  if (!mounted) return;
                  ref
                      .read(preferencesProvider.notifier)
                      .setScreenShareDegradation(value);
                },
              ),
            ],
          ),
        ],
      );
    },
  );
}

String _localeLabel(AppLocalizations l10n, String? locale) => switch (locale) {
  null => l10n.settingsLanguageSystem,
  'en' => 'English',
  'zh' => '中文',
  _ => locale,
};

String _screenShareResolutionLabel(
  AppLocalizations l10n,
  ScreenShareResolutionPreset preset,
) => switch (preset) {
  ScreenShareResolutionPreset.p720 => l10n.settingsScreenShareResolution720p,
  ScreenShareResolutionPreset.p1080 => l10n.settingsScreenShareResolution1080p,
};

String _screenShareFrameRateLabel(
  AppLocalizations l10n,
  ScreenShareFrameRatePreset preset,
) => switch (preset) {
  ScreenShareFrameRatePreset.fps30 => l10n.settingsScreenShareFrameRate30,
  ScreenShareFrameRatePreset.fps60 => l10n.settingsScreenShareFrameRate60,
};

String _screenShareCodecLabel(
  AppLocalizations l10n,
  ScreenShareCodecPreference codec,
) => switch (codec) {
  ScreenShareCodecPreference.vp8 => l10n.settingsScreenShareCodecVp8,
  ScreenShareCodecPreference.h264 => l10n.settingsScreenShareCodecH264,
};

String _screenShareDegradationLabel(
  AppLocalizations l10n,
  ScreenShareDegradationPreference degradation,
) => switch (degradation) {
  ScreenShareDegradationPreference.maintainResolution =>
    l10n.settingsScreenShareDegradationResolution,
  ScreenShareDegradationPreference.maintainFramerate =>
    l10n.settingsScreenShareDegradationFramerate,
};
