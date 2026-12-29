import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart'
    hide
        ButtonStyle,
        Divider,
        FilledButton,
        IconButton,
        OutlinedButton,
        PopupMenuItem,
        Switch,
        TextButton;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:go_router/go_router.dart';

import '../../core/models.dart';
import '../../core/network_quality.dart';
import '../../core/notices.dart';
import '../../core/power_mode.dart';
import '../../core/preferences.dart';
import '../../core/providers.dart';
import '../../core/server_icon.dart';
import '../../core/stream_viewer.dart';
import '../../l10n/app_localizations.dart';
import '../../router.dart';
import '../../theme/app_theme.dart';
import '../../widgets/app_navigation_sidebar.dart';
import '../../widgets/common.dart';
import '../../widgets/compact_navigation_shell.dart';
import '../../widgets/monogram.dart';
import '../../widgets/prism.dart';
import '../../widgets/scaffold/scaffold.dart' as app_scaffold;
import '../../widgets/server_icon_picker.dart';
import '../connect/widgets/add_server_dialog.dart';
import 'widgets/channel_pane.dart';
import 'widgets/channel_pane_resizer.dart';
import 'widgets/network_status.dart';
import 'widgets/privilege_key_dialog.dart';
import 'workspace_page.dart';

/// 工作区统一的返回动作：优先退出已入栈路由，否则回到连接页且保留会话连接。
void navigateWorkspaceBack(BuildContext context) {
  final router = GoRouter.maybeOf(context);
  if (router != null && router.canPop()) {
    router.pop();
  } else if (Navigator.of(context).canPop()) {
    Navigator.of(context).pop();
  } else if (router != null) {
    router.go(AppRoutes.connect);
  }
}

/// 工作区三栏布局；窄屏拆为一级「频道树」与二级「频道页」，彻底移除侧滑抽屉。
class WorkspaceShell extends ConsumerStatefulWidget {
  const WorkspaceShell({
    required this.location,
    required this.child,
    super.key,
  });

  final String location;
  final Widget child;

  @override
  ConsumerState<WorkspaceShell> createState() => _WorkspaceShellState();
}

class _WorkspaceShellState extends ConsumerState<WorkspaceShell> {
  void _openChannelPage() {
    Navigator.of(context)
        .push(CardPageRoute<void>(builder: (_) => widget.child));
  }

  void _handleBackPop(bool didPop, Object? result) {
    if (didPop) {
      return;
    }
    if (ref.read(streamViewerProvider).isFullScreen) {
      unawaited(ref.read(streamViewerProvider.notifier).setFullScreen(false));
      return;
    }
    final tabScope = CompactRootTabScope.maybeOf(context);
    if (tabScope != null && tabScope.active && tabScope.activeTabIndex == 1) {
      tabScope.onExitToHome?.call();
      return;
    }
    navigateWorkspaceBack(context);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);

    // 掉线重连期间每换一次尝试就在右上角刷新同一条提示；同一文案由
    // NoticeCenter 去重，不会叠成多张卡片。
    ref.listen<({bool reconnecting, int? attempt})>(
      sessionViewProvider.select(
        (view) =>
            (reconnecting: view.reconnecting, attempt: view.reconnectAttempt),
      ),
      (previous, next) {
        if (!next.reconnecting) {
          return;
        }
        if (previous?.reconnecting == true &&
            previous?.attempt == next.attempt) {
          return;
        }
        ref
            .read(noticeCenterProvider.notifier)
            .show(l10n.workspaceRetrying, tone: NoticeTone.info);
      },
    );

    if (ref.watch(isAppDeepSleepProvider)) {
      return PopScope(
        canPop: false,
        onPopInvokedWithResult: _handleBackPop,
        child: ColoredBox(color: context.pageColor),
      );
    }

    final scheme = context.scheme;
    final (
      :activeServerId,
      :activeServer,
      :activeServerLabel,
      :connected,
      :connecting,
      :reconnecting,
      :reconnectAttempt,
      :identityUpgradeTarget,
    ) = ref.watch(
      sessionViewProvider.select(
        (view) => (
          activeServerId: view.activeServerId,
          activeServer: view.activeServer,
          activeServerLabel: view.activeServer == null
              ? null
              : serverDisplayName(view.activeServer!),
          connected: view.connected,
          connecting: view.connecting,
          reconnecting: view.reconnecting,
          reconnectAttempt: view.reconnectAttempt,
          identityUpgradeTarget: view.identityUpgradeTarget,
        ),
      ),
    );
    final width = MediaQuery.sizeOf(context).width;
    final compact = width < Breakpoints.compact;
    final panelColor = context.isDark
        ? scheme.surfaceContainerLow
        : scheme.surfaceContainerLowest;

    /// 宽屏断开后回到服务器列表；窄屏原地退化为空状态页并保留根底栏。
    Future<void> disconnect() async {
      // 以 core 的断开结果为准，不读刚被事件改写的会话状态：广播是异步的，
      // 读状态可能抢在 Disconnected 事件之前。
      final disconnected = await ref
          .read(sessionViewProvider.notifier)
          .disconnect();
      if (disconnected && context.mounted && !compact) {
        context.go(AppRoutes.connect);
      }
    }

    // 设置页或连接页嵌在外壳里时，选中频道要回到工作区主区域。
    void selectChannel() {
      if (widget.location != AppRoutes.workspace) {
        context.go(AppRoutes.workspace);
      }
    }

    final compactWidth = AppNavigationSidebar.compactWidthOf(context);

    final Widget scaffold;
    if (compact) {
      final bottomDockInset = CompactBottomInsetScope.of(context);
      final Widget overviewPage;
      if (connecting || reconnecting) {
        overviewPage = app_scaffold.Scaffold(
          backgroundColor: context.pageColor,
          title: l10n.navWorkspace,
          body: Center(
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
          ),
        );
      } else if (!connected) {
        overviewPage = app_scaffold.Scaffold(
          backgroundColor: context.pageColor,
          title: l10n.navWorkspace,
          body: Builder(
            builder: (context) => Padding(
              padding: EdgeInsets.only(
                top: context.appBarInset,
                bottom: bottomDockInset + MediaQuery.paddingOf(context).bottom,
              ),
              child: EmptyState(
                icon: Icons.link_off_rounded,
                body: l10n.workspaceDropped,
              ),
            ),
          ),
        );
      } else {
        overviewPage = app_scaffold.Scaffold(
          backgroundColor: context.pageColor,
          titleWidget: _CompactOverviewTitle(
            serverId: activeServerId,
            server: activeServer,
            serverLabel: activeServerLabel ?? l10n.navWorkspace,
          ),
          actions: [
            const TonalButtonGroup(
              children: [_CompactMicButton(), _CompactSpeakerButton()],
            ),
            _CompactDisconnectButton(
              onDisconnect: () => unawaited(disconnect()),
            ),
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
                    Expanded(
                      child: ChannelPanel(
                        showHeader: false,
                        showUserFooter: false,
                        bottomInset:
                            bottomDockInset +
                            MediaQuery.paddingOf(context).bottom,
                        onChannelSelected: _openChannelPage,
                        onCompactDirectChat: _openChannelPage,
                        onCompactWatchStream: (_) => _openChannelPage(),
                        onShowChannelDetails: (channel) => unawaited(
                          showChannelDetailsSheet(context, channel),
                        ),
                        onShowChannelFiles: (channel) => unawaited(
                          showChannelFilesSheet(context, channel.id),
                        ),
                        onShowMemberDetails: (client) =>
                            unawaited(showMemberDetailsSheet(context, client)),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      }

      scaffold = overviewPage;
    } else {
      final rail = RepaintBoundary(
        child: AppNavigationSidebar(
          selectedDestination: AppNavDestination.server,
          activeServerId: activeServerId,
        ),
      );
      final panel = RepaintBoundary(
        child: ColoredBox(
          color: panelColor,
          child: ChannelPanel(
            onChannelSelected: selectChannel,
            onDisconnect: () => unawaited(disconnect()),
          ),
        ),
      );
      final surface = RepaintBoundary(
        child: _MainSurface(compact: compact, child: widget.child),
      );
      scaffold = Scaffold(
        backgroundColor: context.pageColor,
        body: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            rail,
            Expanded(
              child: SidebarContentInset(
                hasSidebar: true,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ChannelPaneResizer(
                      // 分隔条自身也占地，算上限时一并扣掉，主区域不再被它挤穿。
                      maxWidth: math.max(
                        Sizes.channelPanelMin,
                        width -
                            compactWidth -
                            Sizes.mainPaneMin -
                            ChannelPaneResizer.handleWidth,
                      ),
                      child: panel,
                    ),
                    Expanded(child: surface),
                  ],
                ),
              ),
            ),
          ],
        ),
      );
    }

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: _handleBackPop,
      child: scaffold,
    );
  }
}

class _CompactOverviewTitle extends ConsumerStatefulWidget {
  const _CompactOverviewTitle({
    required this.serverId,
    required this.server,
    required this.serverLabel,
  });

  final String? serverId;
  final ServerProfileView? server;
  final String serverLabel;

  @override
  ConsumerState<_CompactOverviewTitle> createState() =>
      _CompactOverviewTitleState();
}

class _CompactOverviewTitleState extends ConsumerState<_CompactOverviewTitle> {
  final _networkDotKey = GlobalKey();

  Rect? _rectInNavigator(BuildContext context, RenderObject? renderObject) {
    if (renderObject is! RenderBox ||
        !renderObject.attached ||
        !renderObject.hasSize) {
      return null;
    }
    final navigatorBox =
        sheetNavigatorOf(context).context.findRenderObject() as RenderBox?;
    if (navigatorBox == null || !navigatorBox.attached) {
      return null;
    }
    final origin = renderObject.localToGlobal(
      Offset.zero,
      ancestor: navigatorBox,
    );
    return origin & renderObject.size;
  }

  void _openNetworkPopover(BuildContext context) {
    final avoid = _rectInNavigator(
      context,
      _networkDotKey.currentContext?.findRenderObject(),
    );
    final capturedThemes = InheritedTheme.capture(
      from: context,
      to: sheetNavigatorOf(context).context,
    );
    sheetNavigatorOf(context).push(
      AnchoredPopupRoute<void>(
        barrierLabel: UiLocalizations.of(context).close,
        placement: PopupPlacement.belowPoint,
        elevated: ElevatedSurfaceTheme.isIn(context),
        anchorOf: () => _rectInNavigator(
          context,
          _networkDotKey.currentContext?.findRenderObject(),
        ),
        avoid: avoid,
        builder: (popupContext) => capturedThemes.wrap(
          _CompactNetworkPopoverCard(
            onClose: () => Navigator.of(popupContext).maybePop(),
          ),
        ),
      ),
    );
  }

  Future<void> _changeServerIcon(String serverId) async {
    final current =
        ref.read(preferencesProvider).serverIcons[serverId] ??
        ServerIconChoice.auto;
    final serverIconBytes = ref
        .read(sessionViewProvider)
        .serverIconBytes[serverId];
    final icon = await showServerIconPicker(
      context,
      current,
      serverIconBytes: serverIconBytes,
    );
    if (mounted && icon != null) {
      ref.read(preferencesProvider.notifier).setServerIcon(serverId, icon);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final (:connected, :network) = ref.watch(
      sessionViewProvider.select(
        (view) => (connected: view.connected, network: view.network),
      ),
    );
    final qualityColor = networkQualityColorOf(
      context,
      connected: connected,
      telemetry: network,
    );
    final statusLabel = switch (networkQuality(network)) {
      NetworkQuality.unknown => l10n.networkMeasuring,
      NetworkQuality.good => l10n.voiceConnected,
      NetworkQuality.degraded => l10n.networkDegraded,
      NetworkQuality.poor => l10n.networkPoor,
    };
    final server = widget.server;
    final serverId = widget.serverId;
    final serverMenuItems = <PopupMenuItem>[
      PopupMenuItem(
        section: PopupMenuSection(title: widget.serverLabel),
        glyph: AppGlyphs.edit,
        label: l10n.serverEdit,
        onPressed: server == null
            ? null
            : () => unawaited(showAddServerDialog(context, server: server)),
      ),
      PopupMenuItem(
        glyph: AppGlyphs.palette,
        label: l10n.serverIconChange,
        onPressed: serverId == null
            ? null
            : () => unawaited(_changeServerIcon(serverId)),
      ),
      PopupMenuItem(
        glyph: AppGlyphs.key,
        label: l10n.privilegeKeyMenu,
        onPressed: () => unawaited(showPrivilegeKeyDialog(context, ref)),
      ),
    ];

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: PopupAnchor(
            bare: true,
            placement: PopupPlacement.overAnchorStart,
            targetBuilder: (open) => AnimatedInkWell(
              key: const ValueKey('compact-server-menu-trigger'),
              onTap: open,
              customBorder: AppShape.full,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (serverId != null) ...[
                      ServerBadge(id: serverId, size: 32),
                      const SizedBox(width: 8),
                    ],
                    Flexible(
                      child: Text(
                        widget.serverLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTextStyle.subheadline
                            .of(context, emphasized: true)
                            .copyWith(fontSize: 16),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            popupBuilder: (_) => PopupMenu(items: serverMenuItems),
          ),
        ),
        const SizedBox(width: 4),
        PressSurface(
          key: _networkDotKey,
          fill: Colors.transparent,
          shape: AppShape.circle,
          look: PressLook.tint,
          onPressed: () => _openNetworkPopover(context),
          child: Semantics(
            label: '${l10n.networkStatus}: $statusLabel',
            excludeSemantics: true,
            child: SizedBox.square(
              key: const ValueKey('compact-network-status-trigger'),
              dimension: 32,
              child: Center(
                child: DecoratedBox(
                  decoration: ShapeDecoration(
                    color: qualityColor,
                    shape: AppShape.circle,
                  ),
                  child: const SizedBox.square(dimension: 9),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _CompactNetworkPopoverCard extends StatelessWidget {
  const _CompactNetworkPopoverCard({required this.onClose});

  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final prismScheme = context.prismScheme;
    final floatingLevel = floatingSurfaceLevelFor(prismScheme);
    final useGlass = LiquidGlassScope.of(context);
    final availableWidth = math.max(0.0, MediaQuery.sizeOf(context).width - 32);
    final maxWidth = math.min(300.0, availableWidth);
    final minWidth = math.min(260.0, maxWidth);

    final content = SurfaceScope(
      level: floatingLevel,
      child: Material(
        type: MaterialType.transparency,
        child: ConstrainedBox(
          constraints: BoxConstraints(minWidth: minWidth, maxWidth: maxWidth),
          child: NetworkTelemetryPanel(showPinButton: false, onClose: onClose),
        ),
      ),
    );

    final clipped = ClipRSuperellipse(
      borderRadius: AppRadius.xl,
      child: content,
    );

    if (useGlass) {
      return LiquidGlass(
        style: glassMenuStyleOf(context),
        borderRadius: AppRadius.xl,
        shadows: menuShadowsOf(context),
        child: clipped,
      );
    }
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: surfaceColorFor(floatingLevel, prismScheme),
        shape: AppShape.xl,
        shadows: menuShadowsOf(context),
      ),
      child: clipped,
    );
  }
}

class _CompactMicButton extends ConsumerWidget {
  const _CompactMicButton();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final scheme = context.scheme;
    final (:muted, :selfSpeaking) = ref.watch(
      sessionViewProvider.select(
        (view) => (muted: view.muted, selfSpeaking: view.selfSpeaking),
      ),
    );
    final active = muted || selfSpeaking;
    return IconButton(
      onPressed: () =>
          unawaited(ref.read(sessionViewProvider.notifier).setMuted(!muted)),
      isSelected: active,
      style: active
          ? ButtonStyle.from(
              foregroundColor: muted ? scheme.error : scheme.primary,
            )
          : null,
      icon: Icon(
        muted ? Icons.mic_off_rounded : Icons.mic_rounded,
        size: IconSizes.toolbar,
        semanticLabel: muted ? l10n.voiceUnmute : l10n.voiceMute,
      ),
    );
  }
}

class _CompactSpeakerButton extends ConsumerWidget {
  const _CompactSpeakerButton();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final scheme = context.scheme;
    final deafened = ref.watch(
      sessionViewProvider.select((view) => view.deafened),
    );
    return IconButton(
      onPressed: () => unawaited(
        ref.read(sessionViewProvider.notifier).setDeafened(!deafened),
      ),
      isSelected: deafened,
      style: deafened ? ButtonStyle.from(foregroundColor: scheme.error) : null,
      icon: Icon(
        deafened ? Icons.headset_off_rounded : Icons.headphones_rounded,
        size: IconSizes.toolbar,
        semanticLabel: deafened ? l10n.voiceUndeafen : l10n.voiceDeafen,
      ),
    );
  }
}

class _CompactDisconnectButton extends ConsumerWidget {
  const _CompactDisconnectButton({required this.onDisconnect});

  final VoidCallback onDisconnect;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final scheme = context.scheme;
    final busy = ref.watch(sessionViewProvider.select((view) => view.busy));
    return IconButton.filled(
      onPressed: busy ? null : onDisconnect,
      style: ButtonStyle.from(
        backgroundColor: scheme.error,
        foregroundColor: scheme.onError,
      ),
      icon: Icon(
        Icons.call_end_rounded,
        size: IconSizes.toolbar,
        semanticLabel: l10n.serverDisconnect,
      ),
    );
  }
}

/// 主内容区在桌面与导航分隔，顶栏直通窗口上沿。
class _MainSurface extends StatelessWidget {
  const _MainSurface({required this.compact, required this.child});

  final bool compact;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Surface(
      color: context.pageColor,
      shape: AppShape.none,
      clipBehavior: Clip.antiAlias,
      child: child,
    );
  }
}
