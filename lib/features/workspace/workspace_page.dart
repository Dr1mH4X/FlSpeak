import 'dart:async';

import 'package:material_ui/material_ui.dart'
    hide
        ButtonStyle,
        Checkbox,
        Chip,
        Divider,
        FilledButton,
        IconButton,
        LinearProgressIndicator,
        OutlinedButton,
        PopupMenuItem,
        Switch,
        TextButton;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flspeak_ffi/flspeak_ffi.dart';

import '../../core/channel_display.dart';
import '../../core/models.dart';
import '../../core/notices.dart';
import '../../core/power_mode.dart';
import '../../core/providers.dart';
import '../../core/stream_publisher.dart';
import '../../core/stream_viewer.dart';
import '../../l10n/app_localizations.dart';
import '../../theme/app_motion.dart';
import '../../theme/app_theme.dart';
import '../../widgets/ai_aura.dart';
import '../../widgets/common.dart';
import '../../widgets/glyph_segmented_control.dart';
import '../../widgets/monogram.dart';
import '../../widgets/prism.dart';
import '../../widgets/remote_image.dart';
import '../../widgets/scaffold/scaffold.dart' as app_scaffold;
import '../../widgets/window_header.dart';
import 'widgets/chat_pane.dart';
import 'widgets/channel_files_pane.dart';
import 'widgets/channel_details_pane.dart';
import 'widgets/client_actions.dart';
import 'widgets/member_details_pane.dart';
import 'widgets/media_grid.dart';
import 'widgets/media_viewer.dart';
import 'widgets/members_pane.dart';
import 'widgets/member_avatar.dart';
import 'widgets/member_status_flags.dart';
import 'widgets/screen_share_picker_dialog.dart';
import 'widgets/stream_viewer_pane.dart';
import 'workspace_shell.dart';
import 'workspace_state.dart';

part 'workspace_channel_body.dart';
part 'workspace_banners.dart';

/// 以 `prism_ui` 底部抽屉（窄屏）或侧栏（宽屏）承载工作区详情、文件与媒体面板。
Future<void> showWorkspaceDetailSheet(
  BuildContext context, {
  required String title,
  required Glyph glyph,
  required Widget child,
}) {
  return showSheet<void>(
    context: context,
    builder: (sheetContext) => Material(
      type: MaterialType.transparency,
      child: app_scaffold.Scaffold(
        titleWidget: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            GlyphIcon(glyph, size: IconSizes.medium),
            const SizedBox(width: 8),
            Flexible(
              child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
          ],
        ),
        body: SafeArea(top: false, child: AppBarClearance(child: child)),
      ),
    ),
  );
}

Future<void> showChannelDetailsSheet(
  BuildContext context,
  ChannelView channel,
) {
  return showWorkspaceDetailSheet(
    context,
    title: AppLocalizations.of(context).channelDetails,
    glyph: AppGlyphs.info,
    child: ChannelDetailsPane(channel: channel),
  );
}

Future<void> showChannelFilesSheet(BuildContext context, int channelId) {
  return showWorkspaceDetailSheet(
    context,
    title: AppLocalizations.of(context).chatTabFiles,
    glyph: AppGlyphs.folder,
    child: ChannelFilesPane(channelId: channelId),
  );
}

Future<void> showMemberDetailsSheet(
  BuildContext context,
  ClientView client, {
  bool isOffline = false,
}) {
  return showWorkspaceDetailSheet(
    context,
    title: AppLocalizations.of(context).memberDetails,
    glyph: AppGlyphs.account,
    child: MemberDetailsPane(client: client, isOffline: isOffline),
  );
}

/// 主区域：频道标题 + 消息 / 媒体两个视图，以及掉线后的空状态。
class WorkspacePage extends ConsumerStatefulWidget {
  const WorkspacePage({this.forceCompact = false, super.key});

  /// 由窄屏频道页路由承载时固定使用单栏布局，窗口变宽也不切成缺少侧栏的宽屏骨架。
  final bool forceCompact;

  @override
  ConsumerState<WorkspacePage> createState() => _WorkspacePageState();
}

class _WorkspacePageState extends ConsumerState<WorkspacePage> {
  bool _chatSearchOpen = false;

  void _setChatSearchOpen(bool open) {
    if (_chatSearchOpen == open) {
      return;
    }
    setState(() => _chatSearchOpen = open);
  }

  void _selectTab(WorkspaceMainTab tab) {
    if (tab == ref.read(workspaceMainTabProvider)) {
      return;
    }
    if (tab != WorkspaceMainTab.chat && _chatSearchOpen) {
      _chatSearchOpen = false;
    }
    if (tab == WorkspaceMainTab.chat) {
      final selectedMember = ref.read(selectedMemberProvider);
      if (selectedMember != null &&
          selectedMember.serverId ==
              ref.read(sessionViewProvider).activeServerId) {
        ref
            .read(sessionViewProvider.notifier)
            .selectDirectRecipient(
              selectedMember.uid,
              clientId: selectedMember.clientId,
            );
      }
    }
    ref.read(workspaceMainTabProvider.notifier).select(tab);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!widget.forceCompact ||
        MediaQuery.sizeOf(context).width < Breakpoints.compact) {
      return;
    }
    // 频道页只在窄屏作为路由承载；窗口变宽后退回宽屏三栏骨架。
    if (ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        unawaited(Navigator.of(context).maybePop());
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final compact =
        widget.forceCompact ||
        MediaQuery.sizeOf(context).width < Breakpoints.compact;

    // 窄屏二级频道页是推入的路由；连接结束后退回一级频道总览，深休眠期间也保持监听。
    ref.listen<bool>(
      sessionViewProvider.select(
        (view) => view.connected || view.connecting || view.reconnecting,
      ),
      (previous, hasSession) {
        if (hasSession || !mounted || !compact) {
          return;
        }
        final navigator = Navigator.maybeOf(context);
        if (navigator?.canPop() == true) {
          unawaited(navigator!.maybePop());
        }
      },
    );

    // 切换频道、聊天目标或断线重连立即清空外部图片临时确认状态，确保重新进入时再次确认。
    ref.listen(
      sessionViewProvider.select(
        (view) => (
          connected: view.connected,
          serverId: view.activeServerId,
          connectionEpoch: view.connectionEpoch,
          chatScope: view.chatScope,
          directRecipientUid: view.chatScope == ChatScope.direct
              ? view.directRecipientUid
              : null,
        ),
      ),
      (previous, next) {
        if (previous != next) {
          if (previous?.serverId != next.serverId && _chatSearchOpen) {
            setState(() => _chatSearchOpen = false);
          }
          ref.read(externalImageApprovalsProvider.notifier).setActiveScope((
            connected: next.connected,
            serverId: next.serverId,
            connectionEpoch: next.connectionEpoch,
            channelId: ref.read(activeChannelIdProvider),
            chatScope: next.chatScope,
            directRecipientUid: next.directRecipientUid,
          ));
        }
      },
    );
    ref.listen<int?>(activeChannelIdProvider, (previous, next) {
      if (previous != next) {
        if (_chatSearchOpen) {
          setState(() => _chatSearchOpen = false);
        }
        final view = ref.read(sessionViewProvider);
        ref.read(externalImageApprovalsProvider.notifier).setActiveScope((
          connected: view.connected,
          serverId: view.activeServerId,
          connectionEpoch: view.connectionEpoch,
          channelId: next,
          chatScope: view.chatScope,
          directRecipientUid: view.chatScope == ChatScope.direct
              ? view.directRecipientUid
              : null,
        ));
      }
    });

    if (ref.watch(isAppDeepSleepProvider)) {
      return ColoredBox(color: context.pageColor);
    }

    final l10n = AppLocalizations.of(context);
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final channelId = ref.watch(activeChannelIdProvider);
    final (
      :connected,
      :connecting,
      :reconnecting,
      :reconnectAttempt,
      :activeServerId,
      :connectionEpoch,
      :identityUpgradeTarget,
      :selfChannelId,
      :channel,
    ) = ref.watch(
      sessionViewProvider.select(
        (view) => (
          connected: view.connected,
          connecting: view.connecting,
          reconnecting: view.reconnecting,
          reconnectAttempt: view.reconnectAttempt,
          activeServerId: view.activeServerId,
          connectionEpoch: view.connectionEpoch,
          identityUpgradeTarget: view.identityUpgradeTarget,
          selfChannelId: view.selfChannelId,
          channel: channelId == null ? null : view.channelById(channelId),
        ),
      ),
    );

    if (compact) {
      final fullScreen = ref.watch(
        streamViewerProvider.select((state) => state.isFullScreen),
      );
      final menuItems = channel == null
          ? const <PopupMenuItem>[]
          : <PopupMenuItem>[
              PopupMenuItem(
                glyph: AppGlyphs.info,
                label: l10n.channelDetails,
                onPressed: () =>
                    unawaited(showChannelDetailsSheet(context, channel)),
              ),
              PopupMenuItem(
                glyph: AppGlyphs.folder,
                label: l10n.chatTabFiles,
                onPressed: () =>
                    unawaited(showChannelFilesSheet(context, channel.id)),
              ),
              PopupMenuItem(
                glyph: AppGlyphs.photos,
                label: l10n.chatTabMedia,
                onPressed: () => unawaited(
                  showWorkspaceDetailSheet(
                    context,
                    title: l10n.chatTabMedia,
                    glyph: AppGlyphs.photos,
                    child: _ChannelMediaBody(channelId: channel.id),
                  ),
                ),
              ),
            ];
      final trailingGroup = <Widget>[
        if (connected && selfChannelId != null)
          const _CompactScreenShareButton(),
        if (menuItems.isNotEmpty) _CompactMoreMenuButton(items: menuItems),
      ];
      return PopScope(
        canPop: !fullScreen,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop && fullScreen) {
            unawaited(
              ref.read(streamViewerProvider.notifier).setFullScreen(false),
            );
          }
        },
        child: app_scaffold.Scaffold(
          backgroundColor: context.pageColor,
          titleWidget: _WorkspaceHeaderTitle(
            channel: channel,
            tab: WorkspaceMainTab.chat,
            compact: true,
          ),
          backAction: () => navigateWorkspaceBack(context),
          actions: [
            if (channel != null)
              IconButton(
                onPressed: () => _setChatSearchOpen(!_chatSearchOpen),
                isSelected: _chatSearchOpen,
                icon: Icon(
                  Icons.search_rounded,
                  size: IconSizes.toolbar,
                  semanticLabel: l10n.chatSearchMessages,
                ),
              ),
            if (trailingGroup.isNotEmpty)
              TonalButtonGroup(children: trailingGroup),
          ],
          body: Builder(
            builder: (context) => Material(
              type: MaterialType.transparency,
              child: Padding(
                padding: EdgeInsets.only(top: context.appBarInset),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (identityUpgradeTarget != null)
                      WorkspaceIdentityBanner(
                        target: identityUpgradeTarget,
                        onCancel: ref
                            .read(sessionViewProvider.notifier)
                            .cancelIdentityUpgrade,
                      ),
                    const WorkspaceVoiceAlerts(),
                    const _WorkspaceStreamViewer(),
                    if (channel != null && connected)
                      _CompactChannelMembersStrip(channelId: channel.id),
                    Expanded(
                      child: RepaintBoundary(
                        child: AnimatedSwitcher(
                          duration: reduceMotion
                              ? Duration.zero
                              : Motion.effectsDefault,
                          switchInCurve: Motion.effectsDefaultCurve,
                          switchOutCurve: Motion.effectsDefaultCurve.flipped,
                          layoutBuilder: (current, previous) => Stack(
                            alignment: Alignment.center,
                            children: [
                              for (final child in previous)
                                ExcludeFocus(
                                  child: IgnorePointer(
                                    child: ExcludeSemantics(child: child),
                                  ),
                                ),
                              ?current,
                            ],
                          ),
                          child: KeyedSubtree(
                            key: ValueKey((
                              activeServerId,
                              connectionEpoch,
                              channelId,
                              connected,
                              connecting || reconnecting,
                            )),
                            child: _buildCompactBody(
                              context,
                              l10n,
                              connected: connected,
                              connecting: connecting,
                              reconnecting: reconnecting,
                              reconnectAttempt: reconnectAttempt,
                              channel: channel,
                            ),
                          ),
                        ),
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

    final tab = ref.watch(workspaceMainTabProvider);
    final detailsTarget = ref.watch(activeDetailsTargetProvider);
    final detailsGlyph = detailsTarget is MemberDetailsTarget
        ? AppGlyphs.account
        : AppGlyphs.info;

    ref.listen(
      sessionViewProvider.select(
        (view) =>
            (view.chatScope, view.directRecipientUid, view.directRecipientId),
      ),
      (previous, next) {
        if (next.$1 != ChatScope.direct) return;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted &&
              ref.read(workspaceMainTabProvider) != WorkspaceMainTab.chat) {
            _selectTab(WorkspaceMainTab.chat);
          }
        });
      },
    );

    ref.listen(selectedMemberProvider, (previous, next) {
      if (next != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted &&
              ref.read(workspaceMainTabProvider) != WorkspaceMainTab.details) {
            _selectTab(WorkspaceMainTab.details);
          }
        });
      }
    });

    final mainPane = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (identityUpgradeTarget != null)
          WorkspaceIdentityBanner(
            target: identityUpgradeTarget,
            onCancel: ref
                .read(sessionViewProvider.notifier)
                .cancelIdentityUpgrade,
          ),
        const WorkspaceVoiceAlerts(),
        const _WorkspaceStreamViewer(),
        Expanded(
          // 频道或连接变化时整块内容走 crossfade（M3 effects default），不做位移；
          // 页签切换由内层 key 即时替换，指示器与图标动效由 GlyphSegmentedControl 承担。
          child: RepaintBoundary(
            child: WidthBuilder(
              builder: (context, width) => Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: RepaintBoundary(
                      child: AnimatedSwitcher(
                        duration: reduceMotion
                            ? Duration.zero
                            : Motion.effectsDefault,
                        switchInCurve: Motion.effectsDefaultCurve,
                        switchOutCurve: Motion.effectsDefaultCurve.flipped,
                        layoutBuilder: (current, previous) => Stack(
                          alignment: Alignment.center,
                          children: [
                            for (final child in previous)
                              ExcludeFocus(
                                child: IgnorePointer(
                                  child: ExcludeSemantics(child: child),
                                ),
                              ),
                            ?current,
                          ],
                        ),
                        child: KeyedSubtree(
                          key: ValueKey((
                            activeServerId,
                            connectionEpoch,
                            channelId,
                            connected,
                            connecting || reconnecting,
                          )),
                          child: KeyedSubtree(
                            key: ValueKey((
                              tab,
                              tab == WorkspaceMainTab.details
                                  ? detailsTarget
                                  : null,
                            )),
                            child: _buildBody(
                              context,
                              l10n,
                              tab: tab,
                              connected: connected,
                              connecting: connecting,
                              reconnecting: reconnecting,
                              reconnectAttempt: reconnectAttempt,
                              connectionEpoch: connectionEpoch,
                              channel: channel,
                              detailsTarget: detailsTarget,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (width >= 900 && channel != null && connected)
                    MembersPane(channelId: channel.id),
                ],
              ),
            ),
          ),
        ),
      ],
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _ChannelHeader(
          channel: channel,
          tab: tab,
          detailsTarget: detailsTarget,
          detailsGlyph: detailsGlyph,
          onTabSelected: _selectTab,
          chatSearchOpen: _chatSearchOpen,
          onToggleChatSearch: () => _setChatSearchOpen(!_chatSearchOpen),
        ),
        Expanded(child: SafeArea(top: false, left: false, child: mainPane)),
      ],
    );
  }

  Widget _buildCompactBody(
    BuildContext context,
    AppLocalizations l10n, {
    required bool connected,
    required bool connecting,
    required bool reconnecting,
    required int? reconnectAttempt,
    required ChannelView? channel,
  }) {
    if (connecting || reconnecting) {
      final scheme = context.scheme;
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const ActivityIndicator(size: 36),
            const SizedBox(height: 16),
            Text(
              reconnecting
                  ? l10n.voiceReconnectingAttempt(reconnectAttempt ?? 1)
                  : l10n.sessionConnecting,
              style: context.texts.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      );
    }

    if (channel == null) {
      return EmptyState(
        icon: connected ? Icons.forum_rounded : Icons.link_off_rounded,
        body: connected ? l10n.workspaceNoChannels : l10n.workspaceDropped,
      );
    }

    return _ChannelChatBody(
      channel: channel,
      searchOpen: _chatSearchOpen,
      onSearchOpenChanged: _setChatSearchOpen,
    );
  }

  Widget _buildBody(
    BuildContext context,
    AppLocalizations l10n, {
    required WorkspaceMainTab tab,
    required bool connected,
    required bool connecting,
    required bool reconnecting,
    required int? reconnectAttempt,
    required int connectionEpoch,
    required ChannelView? channel,
    required DetailsTarget? detailsTarget,
  }) {
    if (connecting || reconnecting) {
      final scheme = context.scheme;
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const ActivityIndicator(size: 36),
            const SizedBox(height: 16),
            Text(
              reconnecting
                  ? l10n.voiceReconnectingAttempt(reconnectAttempt ?? 1)
                  : l10n.sessionConnecting,
              style: context.texts.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      );
    }

    if (channel == null) {
      if (tab == WorkspaceMainTab.details &&
          detailsTarget is MemberDetailsTarget) {
        return MemberDetailsPane(
          key: ValueKey((
            detailsTarget.client.id,
            detailsTarget.client.uid,
            detailsTarget.isOffline,
            connectionEpoch,
          )),
          client: detailsTarget.client,
          isOffline: detailsTarget.isOffline,
        );
      }
      return EmptyState(
        icon: connected ? Icons.forum_rounded : Icons.link_off_rounded,
        body: connected ? l10n.workspaceNoChannels : l10n.workspaceDropped,
      );
    }

    switch (tab) {
      case WorkspaceMainTab.details:
        if (detailsTarget is MemberDetailsTarget) {
          return MemberDetailsPane(
            key: ValueKey((
              detailsTarget.client.id,
              detailsTarget.client.uid,
              detailsTarget.isOffline,
              connectionEpoch,
            )),
            client: detailsTarget.client,
            isOffline: detailsTarget.isOffline,
          );
        }
        return ChannelDetailsPane(
          key: ValueKey((channel.id, channel.iconId, channel.name)),
          channel: channel,
        );
      case WorkspaceMainTab.files:
        return ChannelFilesPane(
          key: ValueKey((connectionEpoch, channel.id)),
          channelId: channel.id,
        );
      case WorkspaceMainTab.media:
        return _ChannelMediaBody(channelId: channel.id);
      case WorkspaceMainTab.chat:
        return _ChannelChatBody(
          channel: channel,
          searchOpen: _chatSearchOpen,
          onSearchOpenChanged: _setChatSearchOpen,
        );
    }
  }
}
