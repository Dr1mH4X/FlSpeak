import 'dart:async';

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
import '../../../core/web_panel.dart';
import '../../../l10n/app_localizations.dart';
import '../../../theme/app_theme.dart';
import '../../../widgets/ai_aura.dart';
import '../../../widgets/channel_icon.dart';
import '../../../widgets/monogram.dart';
import '../../../widgets/avatar_dialog.dart';
import '../../../widgets/prism.dart' hide Divider;
import 'member_avatar.dart';
import 'web_panel_dialog.dart';

/// 工作区详情面板中的极简用户资料视图。
class MemberDetailsPane extends ConsumerStatefulWidget {
  const MemberDetailsPane({
    required this.client,
    this.isOffline = false,
    super.key,
  });

  final ClientView client;
  final bool isOffline;

  @override
  ConsumerState<MemberDetailsPane> createState() => _MemberDetailsPaneState();
}

class _MemberDetailsPaneState extends ConsumerState<MemberDetailsPane> {
  String? _requestedPanelPeerKey;

  void _maybeRequestWebPanel(
    ClientView member, {
    required bool connected,
    required bool isSelf,
  }) {
    if (widget.isOffline ||
        !connected ||
        isSelf ||
        member.uid.isEmpty ||
        member.webPanel != null ||
        !member.capabilities.contains(kWebPanelCapability)) {
      return;
    }
    final key = '${member.id}:${member.uid}';
    if (_requestedPanelPeerKey == key) return;
    _requestedPanelPeerKey = key;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(
        ref
            .read(sessionViewProvider.notifier)
            .fetchWebPanel(member.id, member.uid),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = context.scheme;
    final texts = context.texts;
    final compact = context.isCompact;
    final padding = EdgeInsets.all(compact ? 16.0 : 24.0);

    final connected = ref.watch(
      sessionViewProvider.select((view) => view.connected),
    );
    final live = ref.watch(
      sessionViewProvider.select((view) {
        if (widget.isOffline || !view.connected) return null;
        for (final peer in view.clients) {
          if (peer.id == widget.client.id && peer.uid == widget.client.uid) {
            return peer;
          }
        }
        return null;
      }),
    );
    final member = live ?? widget.client;
    final channel = ref.watch(
      sessionViewProvider.select((view) => view.channelById(member.channelId)),
    );
    final isSelf = ref.watch(
      sessionViewProvider.select(
        (view) =>
            !widget.isOffline &&
            view.connected &&
            view.selfClientId == member.id &&
            member.uid.isNotEmpty,
      ),
    );
    _maybeRequestWebPanel(member, connected: connected, isSelf: isSelf);
    final (:locallyMuted, :volumeOffsetPercent) = ref.watch(
      sessionViewProvider.select(
        (view) => (
          locallyMuted: view.isClientLocallyMutedVisible(member),
          volumeOffsetPercent:
              member.isServerQuery || member.id == view.selfClientId
              ? 0
              : view.memberVolumeOffsetFor(member.uid),
        ),
      ),
    );
    final isSpeaking = ref.watch(
      sessionViewProvider.select(
        (view) => !widget.isOffline && view.isClientSpeakingVisible(member),
      ),
    );
    final canLoadGroups =
        !widget.isOffline && connected && live != null && member.uid.isNotEmpty;
    final groups = canLoadGroups
        ? ref
                  .watch(
                    memberGroupsProvider((
                      clientId: member.id,
                      uid: member.uid,
                    )),
                  )
                  .asData
                  ?.value ??
              const <MemberGroupView>[]
        : const <MemberGroupView>[];
    final ownedServerGroups = [
      for (final group in groups)
        if (group.kind == GroupKind.server && group.member) group,
    ];
    MemberGroupView? ownedChannelGroup;
    for (final group in groups) {
      if (group.kind == GroupKind.channel && group.member) {
        ownedChannelGroup = group;
        if (!group.inherited) break;
      }
    }
    final ownedGroups = <MemberGroupView>[
      ...ownedServerGroups,
      ?ownedChannelGroup,
    ];
    final isAi = isTsClawClient(member);
    final showWebPanel =
        !widget.isOffline &&
        !isSelf &&
        connected &&
        clientSupportsWebPanel(member);
    final panelLabel =
        member.webPanel?.title != null && member.webPanel!.title!.isNotEmpty
        ? member.webPanel!.title!
        : l10n.webPanelOpenAction;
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
                                  if (widget.isOffline) ...[
                                    const SizedBox(width: 10),
                                    TonalChip(
                                      label: l10n.memberUnavailable,
                                      color: scheme.errorContainer,
                                      foregroundColor: scheme.onErrorContainer,
                                    ),
                                  ],
                                ],
                              ),
                              if ((!member.isServerQuery &&
                                      ((!isSelf && locallyMuted) ||
                                          member.isPrioritySpeaker == true ||
                                          member.hasInputHardware == false ||
                                          member.inputMuted == true ||
                                          member.hasOutputHardware == false ||
                                          member.outputMuted == true ||
                                          member.outputOnlyMuted == true)) ||
                                  member.away == true) ...[
                                const SizedBox(height: 8),
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 6,
                                  children: [
                                    if (!member.isServerQuery &&
                                        !isSelf &&
                                        locallyMuted)
                                      TonalChip(
                                        label: l10n.memberLocallyMuted,
                                        color: scheme.errorContainer,
                                        foregroundColor:
                                            scheme.onErrorContainer,
                                      ),
                                    if (!member.isServerQuery &&
                                        member.isPrioritySpeaker == true)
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
                                    if (!member.isServerQuery &&
                                        member.hasInputHardware == false)
                                      TonalChip(
                                        label: l10n.memberNoMicHardware,
                                        color: scheme.surfaceContainerHighest,
                                        foregroundColor:
                                            scheme.onSurfaceVariant,
                                      )
                                    else if (!member.isServerQuery &&
                                        member.inputMuted == true)
                                      TonalChip(
                                        label: l10n.memberMicMuted,
                                        color: scheme.errorContainer,
                                        foregroundColor:
                                            scheme.onErrorContainer,
                                      ),
                                    if (!member.isServerQuery &&
                                        member.hasOutputHardware == false)
                                      TonalChip(
                                        label: l10n.memberNoSpeakerHardware,
                                        color: scheme.surfaceContainerHighest,
                                        foregroundColor:
                                            scheme.onSurfaceVariant,
                                      )
                                    else if (!member.isServerQuery &&
                                        member.outputOnlyMuted == true)
                                      TonalChip(
                                        label: l10n.memberOutputOnlyMuted,
                                        color: scheme.errorContainer,
                                        foregroundColor:
                                            scheme.onErrorContainer,
                                      )
                                    else if (!member.isServerQuery &&
                                        member.outputMuted == true)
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
                      horizontal: 16,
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
                            key: const ValueKey('member-details-uid'),
                            label: l10n.memberUid,
                            semanticValue: member.uid,
                            semanticHint: l10n.commonCopy,
                            onTap: () async {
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
                            content: Text(
                              member.uid,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: texts.bodyMedium?.copyWith(
                                fontFamily: 'RobotoMono',
                                letterSpacing: 0.2,
                              ),
                            ),
                          ),
                        if (!isSelf &&
                            !member.isServerQuery &&
                            member.uid.isNotEmpty)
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
                        if (member.isServerQuery ||
                            member.clientType != ClientType.standard ||
                            (member.appName != null &&
                                member.appName!.isNotEmpty))
                          _AttributeRow(
                            key: const ValueKey(
                              'member-details-client-software',
                            ),
                            label: l10n.memberClientSoftware,
                            content: SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (member.isServerQuery)
                                    Icon(
                                      Icons.terminal_rounded,
                                      size: IconSizes.small,
                                      color: scheme.onSurfaceVariant,
                                    )
                                  else if (isAi)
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
                                      if (member.isServerQuery &&
                                          (member.appName == null ||
                                              member.appName!.isEmpty))
                                        l10n.clientTypeServerQuery
                                      else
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
                                        child: TonalChip(
                                          label: cap,
                                          color: context.raisedSurfaceColor,
                                          foregroundColor:
                                              scheme.onSurfaceVariant,
                                        ),
                                      ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        if (showWebPanel)
                          _AttributeRow(
                            key: const ValueKey('member-details-web-panel'),
                            label: l10n.memberWebPanel,
                            semanticValue: panelLabel,
                            semanticHint: l10n.webPanelOpenAction,
                            onTap: () => unawaited(
                              openMemberWebPanel(context, ref, member),
                            ),
                            content: Row(
                              children: [
                                GlyphIcon(
                                  AppGlyphs.globe,
                                  size: IconSizes.small,
                                  color: scheme.primary,
                                ),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    panelLabel,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: texts.bodyMedium?.copyWith(
                                      color: scheme.primary,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        if (ownedGroups.isNotEmpty)
                          _AttributeRow(
                            key: const ValueKey('member-details-groups'),
                            label: l10n.memberGroups,
                            alignLabelToTop: true,
                            content: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Wrap(
                                  spacing: 6,
                                  runSpacing: 6,
                                  children: [
                                    for (final group in ownedGroups)
                                      _MemberGroupCapsule(
                                        key: ValueKey(
                                          group.kind == GroupKind.server
                                              ? 'member-details-server-group-${group.id}'
                                              : 'member-details-channel-group-${group.id}',
                                        ),
                                        kind: group.kind,
                                        iconId: group.iconId,
                                        label: group.name,
                                      ),
                                  ],
                                ),
                                if (ownedChannelGroup != null &&
                                    ownedChannelGroup.inherited)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 4),
                                    child: _InheritedChannelText(
                                      key: ValueKey(
                                        'member-details-channel-group-inherited-${ownedChannelGroup.id}',
                                      ),
                                      channelId:
                                          ownedChannelGroup.inheritedChannelId,
                                    ),
                                  ),
                              ],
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

class _MemberGroupCapsule extends StatelessWidget {
  const _MemberGroupCapsule({
    required this.kind,
    required this.iconId,
    required this.label,
    super.key,
  });

  final GroupKind kind;
  final int iconId;
  final String label;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: context.raisedSurfaceColor,
        shape: AppShape.full,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            ExcludeSemantics(
              child: _GroupCapsuleIcon(kind: kind, iconId: iconId),
            ),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTextStyle.caption1
                    .of(context, emphasized: true)
                    .copyWith(color: scheme.onSurface),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _GroupCapsuleIcon extends ConsumerWidget {
  const _GroupCapsuleIcon({required this.kind, required this.iconId});

  static const int _maxBuiltInIconId = 600;

  final GroupKind kind;
  final int iconId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final fallback = GlyphIcon(
      kind == GroupKind.server ? AppGlyphs.server : AppGlyphs.volumeUp,
      size: IconSizes.state,
      color: context.scheme.onSurfaceVariant,
    );
    if (iconId <= _maxBuiltInIconId) {
      return fallback;
    }
    final bytes = ref.watch(channelIconProvider(iconId)).asData?.value;
    if (bytes == null || bytes.isEmpty) {
      return fallback;
    }
    return ClipRSuperellipse(
      borderRadius: BorderRadius.circular(3),
      child: Image.memory(
        bytes,
        width: IconSizes.state,
        height: IconSizes.state,
        cacheWidth: 32,
        cacheHeight: 32,
        fit: BoxFit.contain,
        filterQuality: FilterQuality.medium,
        excludeFromSemantics: true,
        frameBuilder: (context, child, frame, synchronous) =>
            frame == null && !synchronous ? fallback : child,
        errorBuilder: (_, _, _) => fallback,
      ),
    );
  }
}

class _InheritedChannelText extends ConsumerWidget {
  const _InheritedChannelText({required this.channelId, super.key});

  final int? channelId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final scheme = context.scheme;
    final id = channelId;
    final channelName = id == null || id <= 0
        ? null
        : ref.watch(
            sessionViewProvider.select((view) {
              final channel = view.channelById(id);
              return channel == null ? null : channelDisplayName(channel);
            }),
          );
    return Text(
      channelName != null
          ? l10n.groupInheritedFrom(channelName)
          : l10n.groupInherited,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: AppTextStyle.footnote
          .of(context)
          .copyWith(color: scheme.onSurfaceVariant),
    );
  }
}

class _AttributeRow extends StatelessWidget {
  const _AttributeRow({
    required this.label,
    required this.content,
    this.onTap,
    this.semanticValue,
    this.semanticHint,
    this.alignLabelToTop = false,
    super.key,
  });

  final String label;
  final Widget content;
  final VoidCallback? onTap;
  final String? semanticValue;
  final String? semanticHint;
  final bool alignLabelToTop;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    final texts = context.texts;

    final labelWidget = SizedBox(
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
    );

    final row = Padding(
      padding: const EdgeInsets.all(8),
      child: Row(
        crossAxisAlignment: alignLabelToTop
            ? CrossAxisAlignment.start
            : CrossAxisAlignment.center,
        children: [
          if (alignLabelToTop)
            Padding(padding: const EdgeInsets.only(top: 3), child: labelWidget)
          else
            labelWidget,
          const SizedBox(width: 12),
          Expanded(child: content),
        ],
      ),
    );

    final callback = onTap;
    if (callback == null) return row;

    return AnimatedInkWell(
      customBorder: AppShape.md,
      onTap: callback,
      child: Semantics(
        label: label,
        value: semanticValue,
        hint: semanticHint,
        excludeSemantics: true,
        child: row,
      ),
    );
  }
}
