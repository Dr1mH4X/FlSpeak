part of 'workspace_page.dart';

class _ChannelHeader extends StatelessWidget {
  const _ChannelHeader({
    required this.channel,
    required this.tab,
    required this.detailsTarget,
    required this.detailsGlyph,
    required this.onTabSelected,
    this.chatSearchOpen = false,
    this.onToggleChatSearch,
  });

  final ChannelView? channel;
  final WorkspaceMainTab tab;
  final DetailsTarget? detailsTarget;
  final Glyph detailsGlyph;
  final ValueChanged<WorkspaceMainTab> onTabSelected;
  final bool chatSearchOpen;
  final VoidCallback? onToggleChatSearch;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final hasChannel = channel != null;

    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: dividerColorOf(context))),
      ),
      child: SafeArea(
        bottom: false,
        left: false,
        child: SizedBox(
          height: Sizes.header,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                Expanded(
                  flex: 5,
                  child: WindowDragRegion(
                    child: Semantics(
                      header: true,
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: _WorkspaceHeaderTitle(
                          channel: channel,
                          tab: tab,
                          detailsTarget: detailsTarget,
                        ),
                      ),
                    ),
                  ),
                ),
                if (hasChannel) ...[
                  if (tab == WorkspaceMainTab.chat &&
                      onToggleChatSearch != null) ...[
                    const SizedBox(width: 8),
                    IconButton(
                      onPressed: onToggleChatSearch,
                      isSelected: chatSearchOpen,
                      icon: Icon(
                        Icons.search_rounded,
                        size: IconSizes.toolbar,
                        semanticLabel: l10n.chatSearchMessages,
                      ),
                    ),
                  ],
                  const SizedBox(width: 12),
                  SizedBox(
                    width: 184,
                    child: GlyphSegmentedControl<WorkspaceMainTab>(
                      segments: [
                        GlyphSegment(
                          value: WorkspaceMainTab.chat,
                          glyph: AppGlyphs.chat,
                          label: l10n.chatTabMessages,
                        ),
                        GlyphSegment(
                          value: WorkspaceMainTab.media,
                          glyph: AppGlyphs.photos,
                          label: l10n.chatTabMedia,
                        ),
                        GlyphSegment(
                          value: WorkspaceMainTab.files,
                          glyph: AppGlyphs.folder,
                          label: l10n.chatTabFiles,
                        ),
                        GlyphSegment(
                          value: WorkspaceMainTab.details,
                          glyph: detailsGlyph,
                          label: l10n.chatTabDetails,
                        ),
                      ],
                      value: tab,
                      onChanged: onTabSelected,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 工作区顶栏标题：消息/媒体视图跟随当前聊天范围（服务器、频道、私聊），
/// 详情视图跟随目标成员或频道，文件视图固定归属当前频道。
class _WorkspaceHeaderTitle extends ConsumerStatefulWidget {
  const _WorkspaceHeaderTitle({
    required this.channel,
    required this.tab,
    this.detailsTarget,
    this.compact = false,
  });

  final ChannelView? channel;
  final WorkspaceMainTab tab;
  final DetailsTarget? detailsTarget;
  final bool compact;

  @override
  ConsumerState<_WorkspaceHeaderTitle> createState() =>
      _WorkspaceHeaderTitleState();
}

class _WorkspaceHeaderTitleState extends ConsumerState<_WorkspaceHeaderTitle> {
  String? _lastDirectUid;
  String? _lastDirectName;
  bool _lastDirectIsAi = false;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = context.scheme;
    final followsChatScope =
        widget.compact ||
        widget.tab == WorkspaceMainTab.chat ||
        widget.tab == WorkspaceMainTab.media;

    final (
      :chatScope,
      :directRecipientUid,
      :directRecipientName,
      :directRecipientIsAi,
      :fallbackDirectName,
    ) = followsChatScope
        ? ref.watch(
            sessionViewProvider.select((view) {
              if (view.chatScope != ChatScope.direct) {
                return (
                  chatScope: view.chatScope,
                  directRecipientUid: null,
                  directRecipientName: null,
                  directRecipientIsAi: false,
                  fallbackDirectName: null,
                );
              }
              final recipient = view.directRecipient;
              if (recipient != null) {
                return (
                  chatScope: view.chatScope,
                  directRecipientUid: view.directRecipientUid,
                  directRecipientName: recipient.nickname,
                  directRecipientIsAi: isTsClawClient(recipient),
                  fallbackDirectName: null,
                );
              }
              final uid = view.directRecipientUid;
              String? fromHistory;
              if (uid != null && uid.isNotEmpty) {
                for (var i = view.messages.length - 1; i >= 0; i--) {
                  final msg = view.messages[i];
                  if (msg.scope == ChatScope.direct &&
                      !msg.fromSelf &&
                      msg.fromUid == uid &&
                      msg.from.trim().isNotEmpty) {
                    fromHistory = msg.from;
                    break;
                  }
                }
              }
              return (
                chatScope: view.chatScope,
                directRecipientUid: uid,
                directRecipientName: null,
                directRecipientIsAi: false,
                fallbackDirectName: fromHistory,
              );
            }),
          )
        : (
            chatScope: ChatScope.channel,
            directRecipientUid: null,
            directRecipientName: null,
            directRecipientIsAi: false,
            fallbackDirectName: null,
          );

    if (followsChatScope && chatScope == ChatScope.direct) {
      if (directRecipientUid != _lastDirectUid) {
        _lastDirectUid = directRecipientUid;
        _lastDirectName = directRecipientName ?? fallbackDirectName;
        _lastDirectIsAi = directRecipientIsAi;
      } else if (directRecipientName != null) {
        _lastDirectName = directRecipientName;
        _lastDirectIsAi = directRecipientIsAi;
      } else if (_lastDirectName == null && fallbackDirectName != null) {
        _lastDirectName = fallbackDirectName;
      }
    }

    final channel = widget.channel;
    final detailsTarget = widget.detailsTarget;
    final String title;
    Widget? leading;

    if (!widget.compact &&
        widget.tab == WorkspaceMainTab.details &&
        detailsTarget is MemberDetailsTarget) {
      title = detailsTarget.client.nickname;
      leading = isTsClawClient(detailsTarget.client)
          ? const AiClientBadge(size: IconSizes.medium)
          : GlyphIcon(
              AppGlyphs.person,
              size: IconSizes.medium,
              color: scheme.onSurfaceVariant,
            );
    } else if (channel == null) {
      title = l10n.appName;
    } else if (followsChatScope) {
      switch (chatScope) {
        case ChatScope.server:
          title = l10n.chatServerTitle;
          leading = Icon(
            Icons.public_rounded,
            size: IconSizes.medium,
            color: scheme.onSurfaceVariant,
          );
        case ChatScope.channel:
          title = channelDisplayName(channel);
        case ChatScope.direct:
          title = _lastDirectName ?? l10n.chatScopeDirect;
          leading = _lastDirectIsAi
              ? const AiClientBadge(size: IconSizes.medium)
              : GlyphIcon(
                  AppGlyphs.person,
                  size: IconSizes.medium,
                  color: scheme.onSurfaceVariant,
                );
      }
    } else {
      title = channelDisplayName(channel);
    }

    final text = Text(
      title,
      key: const ValueKey('workspace-header-title'),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: widget.compact
          ? null
          : context.texts.titleMedium?.copyWith(
              fontSize: 16,
              fontWeight: FontWeight.w600,
            ),
    );

    if (leading == null) {
      return text;
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        ExcludeSemantics(child: leading),
        const SizedBox(width: 8),
        Flexible(child: text),
      ],
    );
  }
}

class WorkspaceIdentityBanner extends StatelessWidget {
  const WorkspaceIdentityBanner({
    required this.target,
    required this.onCancel,
    super.key,
  });

  final int target;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = context.scheme;
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
      decoration: ShapeDecoration(
        color: scheme.secondaryContainer,
        // 与页面级横幅同一档圆角。
        shape: RoundedSuperellipseBorder(borderRadius: Radii.xxlAll),
      ),
      child: Row(
        children: [
          Icon(
            Icons.workspace_premium_rounded,
            size: IconSizes.medium,
            color: scheme.onSecondaryContainer,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              l10n.identityUpgrading(target),
              style: context.texts.bodySmall?.copyWith(
                color: scheme.onSecondaryContainer,
              ),
            ),
          ),
          TextButton(onPressed: onCancel, child: Text(l10n.identityCancel)),
        ],
      ),
    );
  }
}

/// 语音设备状态 chip，任何页签下都可见。瞬时语音错误走右上角提示。
class WorkspaceVoiceAlerts extends ConsumerWidget {
  const WorkspaceVoiceAlerts({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (:connected, :voiceInputReady, :voiceOutputReady) = ref.watch(
      sessionViewProvider.select(
        (view) => (
          connected: view.connected,
          voiceInputReady: view.voiceInputReady,
          voiceOutputReady: view.voiceOutputReady,
        ),
      ),
    );
    if (!connected || (voiceInputReady && voiceOutputReady)) {
      return const SizedBox.shrink();
    }
    final l10n = AppLocalizations.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (!voiceInputReady)
                _DeviceChip(
                  icon: Icons.mic_off_rounded,
                  label: l10n.voiceMicUnavailable,
                ),
              if (!voiceOutputReady)
                _DeviceChip(
                  icon: Icons.volume_off_rounded,
                  label: l10n.voiceSpeakerUnavailable,
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// 设备不可用的状态 chip。
class _DeviceChip extends StatelessWidget {
  const _DeviceChip({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: ShapeDecoration(
        // container 语义对：透明度叠底在暗色下发浊，正文对比不稳。
        color: scheme.errorContainer,
        shape: RoundedSuperellipseBorder(borderRadius: Radii.pillAll),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: IconSizes.state, color: scheme.onErrorContainer),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              label,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(color: scheme.onErrorContainer),
            ),
          ),
        ],
      ),
    );
  }
}

class _CompactScreenShareButton extends ConsumerWidget {
  const _CompactScreenShareButton();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final scheme = context.scheme;
    final sharingScreen = ref.watch(
      streamPublisherProvider.select((state) => state.isActive),
    );
    return IconButton(
      key: const ValueKey('compact-screen-share-toggle'),
      onPressed: () => unawaited(toggleScreenShare(context, ref)),
      isSelected: sharingScreen,
      style: sharingScreen
          ? ButtonStyle.from(
              backgroundColor: scheme.errorContainer,
              foregroundColor: scheme.onErrorContainer,
            )
          : null,
      icon: Icon(
        sharingScreen
            ? Icons.stop_screen_share_rounded
            : Icons.screen_share_rounded,
        size: IconSizes.toolbar,
        semanticLabel: sharingScreen
            ? l10n.streamStopShare
            : l10n.streamStartShare,
      ),
    );
  }
}

class _CompactMoreMenuButton extends StatelessWidget {
  const _CompactMoreMenuButton({required this.items});

  final List<PopupMenuItem> items;

  @override
  Widget build(BuildContext context) {
    return PopupAnchor(
      targetBuilder: (open) => IconButton(
        onPressed: open,
        icon: Semantics(
          label: UiLocalizations.of(context).more,
          child: const BarItemGlyph(child: GlyphIcon(Glyphs.more)),
        ),
      ),
      popupBuilder: (_) => PopupMenu(items: items),
    );
  }
}
