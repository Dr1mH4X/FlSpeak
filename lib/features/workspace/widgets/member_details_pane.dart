import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:material_ui/material_ui.dart'
    hide
        ButtonStyle,
        FilledButton,
        IconButton,
        OutlinedButton,
        Switch,
        TextButton;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/channel_display.dart';
import '../../../core/models.dart';
import '../../../core/notices.dart';
import '../../../core/providers.dart';
import '../../../l10n/app_localizations.dart';
import '../../../theme/app_theme.dart';
import '../../../widgets/ai_aura.dart';
import '../../../widgets/channel_icon.dart';
import '../../../widgets/monogram.dart';
import '../../../widgets/avatar_dialog.dart';
import '../../../widgets/prism.dart' hide Divider;
import 'member_avatar.dart';

/// 工作区详情面板中的极简用户资料视图。
class MemberDetailsPane extends ConsumerWidget {
  const MemberDetailsPane({
    required this.client,
    this.isOffline = false,
    super.key,
  });

  final ClientView client;
  final bool isOffline;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final scheme = context.scheme;
    final texts = context.texts;
    final compact = context.isCompact;
    final padding = EdgeInsets.all(compact ? 16.0 : 24.0);

    final live = ref.watch(
      sessionViewProvider.select((view) {
        if (isOffline || !view.connected) return null;
        for (final peer in view.clients) {
          if (peer.id == client.id && peer.uid == client.uid) {
            return peer;
          }
        }
        return null;
      }),
    );
    final member = live ?? client;
    final channel = ref.watch(
      sessionViewProvider.select((view) => view.channelById(member.channelId)),
    );
    final isSelf = ref.watch(
      sessionViewProvider.select(
        (view) =>
            !isOffline &&
            view.connected &&
            view.selfClientId == member.id &&
            member.uid.isNotEmpty,
      ),
    );
    final (:locallyMuted, :volumeOffsetPercent) = ref.watch(
      sessionViewProvider.select(
        (view) => (
          locallyMuted:
              member.id != view.selfClientId && view.isLocallyMuted(member.uid),
          volumeOffsetPercent: member.id == view.selfClientId
              ? 0
              : view.memberVolumeOffsetFor(member.uid),
        ),
      ),
    );
    final isSpeaking = ref.watch(
      sessionViewProvider.select(
        (view) => !isOffline && view.isClientSpeakingVisible(member),
      ),
    );
    final isAi = isTsClawClient(member);
    final avatar = SessionMemberAvatar(
      uid: member.uid,
      nickname: member.nickname,
      size: AvatarSize.large,
      speaking: isSpeaking,
      aiAura: isAi,
    );

    return SizedBox.expand(
      child: SingleChildScrollView(
        padding: padding,
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 896),
            child: SurfaceCard(
              shape: AppShape.md,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Hero Header
                  Padding(
                    padding: const EdgeInsets.all(24),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        if (isSelf)
                          AnimatedInkWell(
                            key: const ValueKey('member-details-avatar'),
                            customBorder: AppShape.circle,
                            onTap: () => showAvatarDialog(
                              context,
                              uid: member.uid,
                              nickname: member.nickname,
                            ),
                            child: Semantics(
                              label: l10n.avatarManage,
                              child: avatar,
                            ),
                          )
                        else
                          avatar,
                        const SizedBox(width: 20),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Row(
                                children: [
                                  Flexible(
                                    child: Text(
                                      member.nickname,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: texts.headlineSmall?.copyWith(
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                  if (isOffline) ...[
                                    const SizedBox(width: 10),
                                    TonalChip(
                                      label: l10n.memberUnavailable,
                                      color: scheme.errorContainer,
                                      foregroundColor: scheme.onErrorContainer,
                                    ),
                                  ],
                                ],
                              ),
                              if ((!isSelf && locallyMuted) ||
                                  member.isPrioritySpeaker == true ||
                                  member.hasInputHardware == false ||
                                  member.inputMuted == true ||
                                  member.hasOutputHardware == false ||
                                  member.outputMuted == true ||
                                  member.outputOnlyMuted == true ||
                                  member.away == true) ...[
                                const SizedBox(height: 8),
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 6,
                                  children: [
                                    if (!isSelf && locallyMuted)
                                      TonalChip(
                                        label: l10n.memberLocallyMuted,
                                        color: scheme.errorContainer,
                                        foregroundColor:
                                            scheme.onErrorContainer,
                                      ),
                                    if (member.isPrioritySpeaker == true)
                                      TonalChip(
                                        label: l10n.memberStatusPrioritySpeaker,
                                        color: scheme.primaryContainer,
                                        foregroundColor:
                                            scheme.onPrimaryContainer,
                                      ),
                                    if (member.away == true)
                                      TonalChip(
                                        key: const ValueKey(
                                          'member-details-away-chip',
                                        ),
                                        label: switch (member.awayMessage) {
                                          null || '' => l10n.memberAway,
                                          final msg => l10n.memberAwayWith(msg),
                                        },
                                        color: scheme.tertiaryContainer,
                                        foregroundColor:
                                            scheme.onTertiaryContainer,
                                      ),
                                    if (member.hasInputHardware == false)
                                      TonalChip(
                                        label: l10n.memberNoMicHardware,
                                        color: scheme.surfaceContainerHighest,
                                        foregroundColor:
                                            scheme.onSurfaceVariant,
                                      )
                                    else if (member.inputMuted == true)
                                      TonalChip(
                                        label: l10n.memberMicMuted,
                                        color: scheme.errorContainer,
                                        foregroundColor:
                                            scheme.onErrorContainer,
                                      ),
                                    if (member.hasOutputHardware == false)
                                      TonalChip(
                                        label: l10n.memberNoSpeakerHardware,
                                        color: scheme.surfaceContainerHighest,
                                        foregroundColor:
                                            scheme.onSurfaceVariant,
                                      )
                                    else if (member.outputOnlyMuted == true)
                                      TonalChip(
                                        label: l10n.memberOutputOnlyMuted,
                                        color: scheme.errorContainer,
                                        foregroundColor:
                                            scheme.onErrorContainer,
                                      )
                                    else if (member.outputMuted == true)
                                      TonalChip(
                                        label: l10n.memberSpeakerMuted,
                                        color: scheme.errorContainer,
                                        foregroundColor:
                                            scheme.onErrorContainer,
                                      ),
                                  ],
                                ),
                              ],
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),

                  // 分割线
                  Divider(
                    height: 1,
                    thickness: 1,
                    color: dividerColorOf(context),
                  ),

                  // 单行精炼属性列表
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 24,
                      vertical: 12,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (channel != null)
                          _AttributeRow(
                            label: l10n.memberChannel,
                            content: Row(
                              children: [
                                ChannelIcon(
                                  iconId: channel.iconId,
                                  color: scheme.primary,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    channelDisplayName(channel),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: texts.bodyMedium,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        if (member.uid.isNotEmpty)
                          _AttributeRow(
                            label: l10n.memberUid,
                            content: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    member.uid,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: texts.bodyMedium?.copyWith(
                                      fontFamily: 'RobotoMono',
                                      letterSpacing: 0.2,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 4),
                                IconButton(
                                  iconSize: IconSizes.small,
                                  style: ButtonStyle.from(
                                    padding: const EdgeInsets.all(4),
                                    minimumSize: const Size.square(32),
                                  ),
                                  icon: Icon(
                                    Icons.copy_rounded,
                                    semanticLabel: l10n.commonCopy,
                                  ),
                                  onPressed: () async {
                                    await Clipboard.setData(
                                      ClipboardData(text: member.uid),
                                    );
                                    if (!context.mounted) return;
                                    ref
                                        .read(noticeCenterProvider.notifier)
                                        .show(
                                          l10n.commonCopied,
                                          tone: NoticeTone.info,
                                        );
                                  },
                                ),
                              ],
                            ),
                          ),
                        if (!isSelf && member.uid.isNotEmpty)
                          _AttributeRow(
                            label: l10n.memberLocalVolume,
                            content: Text(
                              formatSignedPercent(volumeOffsetPercent),
                              style: texts.bodyMedium?.copyWith(
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ),
                        if (member.clientType != ClientType.standard ||
                            (member.appName != null &&
                                member.appName!.isNotEmpty))
                          _AttributeRow(
                            label: l10n.memberClientSoftware,
                            content: SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (isAi)
                                    const AiClientBadge(size: IconSizes.small)
                                  else
                                    Icon(
                                      member.clientType == ClientType.bot
                                          ? Icons.smart_toy_rounded
                                          : Icons.electric_bolt_rounded,
                                      size: IconSizes.small,
                                      color: member.clientType == ClientType.bot
                                          ? scheme.tertiary
                                          : scheme.primary,
                                    ),
                                  const SizedBox(width: 6),
                                  Text(
                                    [
                                      member.appName ?? l10n.clientTypeBot,
                                      if (member.appVersion != null &&
                                          member.appVersion!.isNotEmpty)
                                        'v${member.appVersion}',
                                    ].join(' '),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: texts.bodyMedium,
                                  ),
                                  if ((member.clientType == ClientType.bot ||
                                          isAi) &&
                                      member.capabilities.isNotEmpty) ...[
                                    const SizedBox(width: 8),
                                    for (final cap in member.capabilities)
                                      Padding(
                                        padding: const EdgeInsets.only(
                                          right: 4,
                                        ),
                                        child: MetaChip(label: cap),
                                      ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _AttributeRow extends StatelessWidget {
  const _AttributeRow({required this.label, required this.content});

  final String label;
  final Widget content;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    final texts = context.texts;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          SizedBox(
            width: 96,
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: texts.labelMedium?.copyWith(
                color: scheme.onSurfaceVariant,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(child: content),
        ],
      ),
    );
  }
}
