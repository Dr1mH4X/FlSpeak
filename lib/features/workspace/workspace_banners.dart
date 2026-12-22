part of 'workspace_page.dart';

class _ChannelHeader extends StatelessWidget {
  const _ChannelHeader({
    required this.channel,
    required this.tab,
    required this.detailsGlyph,
    required this.onTabSelected,
    this.chatSearchOpen = false,
    this.onToggleChatSearch,
  });

  final ChannelView? channel;
  final WorkspaceMainTab tab;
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
                        child: Text(
                          channel != null
                              ? channelDisplayName(channel!)
                              : l10n.appName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: context.texts.titleMedium?.copyWith(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                          ),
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
