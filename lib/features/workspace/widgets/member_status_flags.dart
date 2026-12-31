import 'package:material_ui/material_ui.dart';
import 'package:flspeak_ffi/flspeak_ffi.dart';

import '../../../l10n/app_localizations.dart';
import '../../../theme/app_theme.dart';

/// 收集成员当前状态标志的本地化语义标签，供读屏与单选行复用。
List<String> describeMemberStatusFlags(
  AppLocalizations l10n, {
  required ClientView client,
  required bool sharingScreen,
  bool locallyMuted = false,
}) {
  if (client.isServerQuery) {
    if (client.away ?? false) {
      return <String>[
        switch (client.awayMessage) {
          null || '' => l10n.memberAway,
          final message => l10n.memberAwayWith(message),
        },
      ];
    }
    return const <String>[];
  }
  final labels = <String>[];
  if (locallyMuted) {
    labels.add(l10n.memberLocallyMuted);
  }
  if (client.isPrioritySpeaker ?? false) {
    labels.add(l10n.memberStatusPrioritySpeaker);
  }
  if (client.hasInputHardware == false) {
    labels.add(l10n.memberNoMicHardware);
  } else if (client.inputMuted ?? false) {
    labels.add(l10n.memberMicMuted);
  }
  if (client.hasOutputHardware == false) {
    labels.add(l10n.memberNoSpeakerHardware);
  } else if (client.outputOnlyMuted ?? false) {
    labels.add(l10n.memberOutputOnlyMuted);
  } else if (client.outputMuted ?? false) {
    labels.add(l10n.memberSpeakerMuted);
  }
  if (client.away ?? false) {
    labels.add(switch (client.awayMessage) {
      null || '' => l10n.memberAway,
      final message => l10n.memberAwayWith(message),
    });
  }
  if (sharingScreen) {
    labels.add(l10n.streamSharing);
  }
  return labels;
}

/// 成员行右侧的状态图标，固定按「本地静音 → 优先发言人 → 麦 → 扬声器 → 离开 → 屏幕共享」自左向右对齐。
class MemberStatusFlags extends StatelessWidget {
  const MemberStatusFlags({
    required this.client,
    required this.sharingScreen,
    this.locallyMuted = false,
    this.foregroundColor,
    this.streamKey,
    super.key,
  });

  final ClientView client;
  final bool sharingScreen;
  final bool locallyMuted;
  final Color? foregroundColor;
  final Key? streamKey;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = context.scheme;
    final awayLabel = switch (client.awayMessage) {
      null || '' => l10n.memberAway,
      final message => l10n.memberAwayWith(message),
    };
    if (client.isServerQuery) {
      if (!(client.away ?? false)) {
        return const SizedBox.shrink();
      }
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _StatusFlagIcon(
            label: awayLabel,
            icon: Icons.schedule_rounded,
            color: foregroundColor ?? scheme.primary,
          ),
        ],
      );
    }
    final noInputHardware = client.hasInputHardware == false;
    final noOutputHardware = client.hasOutputHardware == false;
    final outputMuted = client.outputMuted ?? false;
    final outputOnlyMuted = client.outputOnlyMuted ?? false;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (locallyMuted)
          _StatusFlagIcon(
            label: l10n.memberLocallyMuted,
            icon: Icons.voice_over_off_rounded,
            color: foregroundColor ?? scheme.error,
          ),
        // 服务器回显的设备与硬件状态：无硬件优先于静音，未带标志（null）时不显示。
        if (client.isPrioritySpeaker ?? false)
          _StatusFlagIcon(
            label: l10n.memberStatusPrioritySpeaker,
            icon: Icons.campaign_rounded,
            color: foregroundColor ?? scheme.primary,
          ),
        if (noInputHardware)
          _StatusFlagIcon(
            label: l10n.memberNoMicHardware,
            icon: Icons.mic_external_off_rounded,
            color: foregroundColor ?? scheme.onSurfaceVariant,
          )
        else if (client.inputMuted ?? false)
          _StatusFlagIcon(
            label: l10n.memberMicMuted,
            icon: Icons.mic_off_rounded,
            color: foregroundColor ?? scheme.error,
          ),
        if (noOutputHardware)
          _StatusFlagIcon(
            label: l10n.memberNoSpeakerHardware,
            icon: Icons.volume_off_outlined,
            color: foregroundColor ?? scheme.onSurfaceVariant,
          )
        else if (outputOnlyMuted)
          _StatusFlagIcon(
            label: l10n.memberOutputOnlyMuted,
            icon: Icons.headset_off_rounded,
            color: foregroundColor ?? scheme.error,
          )
        else if (outputMuted)
          _StatusFlagIcon(
            label: l10n.memberSpeakerMuted,
            icon: Icons.volume_off_rounded,
            color: foregroundColor ?? scheme.error,
          ),
        if (client.away ?? false)
          _StatusFlagIcon(
            label: awayLabel,
            icon: Icons.schedule_rounded,
            color: foregroundColor ?? scheme.primary,
          ),
        if (sharingScreen)
          _StatusFlagIcon(
            key: streamKey,
            label: l10n.streamSharing,
            icon: Icons.screen_share_rounded,
            color: foregroundColor ?? scheme.primary,
          ),
      ],
    );
  }
}

class _StatusFlagIcon extends StatelessWidget {
  const _StatusFlagIcon({
    required this.label,
    required this.icon,
    required this.color,
    super.key,
  });

  final String label;
  final IconData icon;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(left: 6),
      child: Icon(
        icon,
        size: IconSizes.state,
        color: color,
        semanticLabel: label,
      ),
    );
  }
}
