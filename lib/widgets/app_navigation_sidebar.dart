// Adapted from FlClash (7fd417f/be84736, GPL-3.0): lib/ui/sidebar.dart & prism_ui lib/sidebar.dart. See assets/THIRD_PARTY_NOTICES.txt.

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flspeak_ffi/flspeak_ffi.dart';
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
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../core/identity/identity.dart';
import '../core/models.dart';
import '../core/preferences.dart';
import '../core/providers.dart';
import '../core/server_icon.dart';
import '../features/connect/widgets/add_server_dialog.dart';
import '../features/connect/widgets/connect_auth_dialog.dart';
import '../features/workspace/widgets/privilege_key_dialog.dart';
import '../l10n/app_localizations.dart';
import '../router.dart';
import '../theme/app_theme.dart';
import 'common.dart';
import 'monogram.dart';
import 'prism.dart';
import 'server_icon_picker.dart';
import 'window_header.dart';

const double _compactWidth = 48.0;
const double _expandedWidth = 220.0;
const double _itemSize = 40.0;
const double _itemGap = 4.0;
const double _toggleGap = 8.0;
const double _verticalInset = 4.0;
const double _maxSideInset = 12.0;
const double _iconSize = 24.0;
const double _labelGap = 12.0;
const double _indicatorWidth = 3.0;
const double _indicatorHeight = 16.0;
const Duration _expandDuration = Duration(milliseconds: 250);
const _itemShape = AppShape.full;

enum AppNavDestination { home, server, settings }

/// 全局侧边栏展开状态的受管控制器（按 `ProviderScope` 隔离，替代进程级静态变量）。
class SidebarExpandedNotifier extends Notifier<bool> {
  @override
  bool build() => false;

  void toggle() => state = !state;

  void setExpanded(bool expanded) => state = expanded;
}

final sidebarExpandedProvider = NotifierProvider<SidebarExpandedNotifier, bool>(
  SidebarExpandedNotifier.new,
);

/// 剥离已被常驻侧栏占据一侧的水平安全边距，避免右侧主区域重复退避。
class SidebarContentInset extends StatelessWidget {
  const SidebarContentInset({
    super.key,
    required this.hasSidebar,
    required this.child,
  });

  final bool hasSidebar;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final isLtr = Directionality.of(context) == TextDirection.ltr;
    return MediaQuery.removePadding(
      context: context,
      removeLeft: hasSidebar && isLtr,
      removeRight: hasSidebar && !isLtr,
      child: child,
    );
  }
}

/// 全局常驻侧边栏：
/// - 尺寸对齐 FlClash：项高 40px、图标 24px、间距 4px、展开 220px；
/// - 收起宽度动态计算：math.max(48.0, windowControls.width)（macOS 避让红绿灯时为 78px，无红绿灯时为 48px）；
/// - 展开交互：宽屏下就地展开/收起；窄屏或空间受限时通过 OverlayPortal 浮层弹出展开。
class AppNavigationSidebar extends ConsumerStatefulWidget {
  const AppNavigationSidebar({
    required this.selectedDestination,
    this.activeServerId,
    this.windowControls,
    super.key,
  });

  static const double compactWidth = _compactWidth;
  static const double expandedWidth = _expandedWidth;

  static double compactWidthOf(BuildContext context) {
    final windowControls = ViewScope.windowControlsOf(context);
    return math.max(_compactWidth, windowControls.width);
  }

  final AppNavDestination selectedDestination;
  final String? activeServerId;
  final Size? windowControls;

  @override
  ConsumerState<AppNavigationSidebar> createState() =>
      _AppNavigationSidebarState();
}

class _AppNavigationSidebarState extends ConsumerState<AppNavigationSidebar>
    with SingleTickerProviderStateMixin {
  final _overlayController = OverlayPortalController();
  late final AnimationController _overlayExpansion = AnimationController(
    vsync: this,
    duration: _expandDuration,
  );
  late final CurvedAnimation _overlayProgress = CurvedAnimation(
    parent: _overlayExpansion,
    curve: Easing.standard,
  );

  @override
  void dispose() {
    _overlayProgress.dispose();
    _overlayExpansion.dispose();
    super.dispose();
  }

  void _hideIfDismissed() {
    if (mounted && _overlayExpansion.isDismissed) {
      _overlayController.hide();
    }
  }

  void _closeOverlay() {
    _overlayExpansion.reverse().whenCompleteOrCancel(_hideIfDismissed);
  }

  void _handleToggle({required bool canExpandInPlace}) {
    if (canExpandInPlace) {
      ref.read(sidebarExpandedProvider.notifier).toggle();
    } else if (_overlayExpansion.isForwardOrCompleted) {
      _closeOverlay();
    } else {
      _overlayController.show();
      _overlayExpansion.forward();
    }
  }

  Future<void> _connect(ServerProfileView profile) async {
    final view = ref.read(sessionViewProvider);
    if (view.connected && view.activeServerId == profile.id) {
      if (context.mounted) {
        context.go(AppRoutes.workspace);
      }
      return;
    }
    if (view.busy || view.connecting || view.reconnecting) return;

    final ok = await connectWithAuthPrompts(
      context: context,
      ref: ref,
      profile: profile,
      nickname: resolveNicknameForServer(ref, profile),
    );
    if (!mounted) return;
    if (ok) {
      ref
          .read(preferencesProvider.notifier)
          .markConnected(profile.id, DateTime.now());
      context.go(AppRoutes.workspace);
    }
  }

  Future<void> _openAddServer() async {
    final profile = await showAddServerDialog(context);
    if (profile != null && mounted) {
      await _connect(profile);
    }
  }

  Future<void> _changeServerIcon(ServerProfileView server) async {
    final current =
        ref.read(preferencesProvider).serverIcons[server.id] ??
        ServerIconChoice.auto;
    final serverIconBytes = ref
        .read(sessionViewProvider)
        .serverIconBytes[server.id];
    final icon = await showServerIconPicker(
      context,
      current,
      serverIconBytes: serverIconBytes,
    );
    if (context.mounted && icon != null) {
      ref.read(preferencesProvider.notifier).setServerIcon(server.id, icon);
    }
  }

  @override
  Widget build(BuildContext context) {
    final (
      :servers,
      :activeServerId,
      :connected,
      :isConnectingOrReconnecting,
      :busy,
    ) = ref.watch(
      sessionViewProvider.select(
        (view) => (
          servers: view.servers,
          activeServerId: view.activeServerId,
          connected: view.connected,
          isConnectingOrReconnecting: view.connecting || view.reconnecting,
          busy: view.busy || view.connecting || view.reconnecting,
        ),
      ),
    );
    final scheme = context.scheme;
    final expanded = ref.watch(sidebarExpandedProvider);
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final windowControls =
        widget.windowControls ?? ViewScope.windowControlsOf(context);
    final canExpandInPlace = !context.isCompact;
    final safePadding = MediaQuery.paddingOf(context);

    Widget buildSidebarPane(double progress, {required bool isOverlay}) {
      return _SidebarPane(
        progress: progress,
        windowControls: windowControls,
        expanded: isOverlay ? true : expanded,
        selectedDestination: widget.selectedDestination,
        activeServerId: widget.activeServerId ?? activeServerId,
        servers: servers,
        connectedServerId: connected ? activeServerId : null,
        isConnectingOrReconnecting: isConnectingOrReconnecting,
        busy: busy,
        onToggle: () => _handleToggle(canExpandInPlace: canExpandInPlace),
        onHome: () {
          if (isOverlay) _closeOverlay();
          if (widget.selectedDestination != AppNavDestination.home) {
            context.go(AppRoutes.connect);
          }
        },
        onAddServer: () {
          if (isOverlay) _closeOverlay();
          _openAddServer();
        },
        onSettings: () {
          if (isOverlay) _closeOverlay();
          if (widget.selectedDestination != AppNavDestination.settings) {
            context.push(AppRoutes.settings);
          }
        },
        onConnectServer: (server) {
          if (isOverlay) _closeOverlay();
          _connect(server);
        },
        onDisconnectServer: () async {
          await ref.read(sessionViewProvider.notifier).disconnect();
        },
        onRedeemPrivilegeKey: () {
          if (isOverlay) _closeOverlay();
          unawaited(showPrivilegeKeyDialog(context, ref));
        },
        onChangeServerIcon: (server) => _changeServerIcon(server),
      );
    }

    return OverlayPortal.overlayChildLayoutBuilder(
      controller: _overlayController,
      overlayChildBuilder: (context, info) {
        return _SidebarOverlay(
          anchor: MatrixUtils.transformRect(
            info.childPaintTransform,
            Offset.zero & info.childSize,
          ),
          overlayWidth: info.overlaySize.width,
          progress: _overlayProgress,
          onDismiss: _closeOverlay,
          builder: (progress) => Padding(
            padding: safePadding,
            child: buildSidebarPane(progress, isOverlay: true),
          ),
        );
      },
      child: Surface(
        color: scheme.surfaceContainerLowest,
        shape: BorderDirectional(
          end: BorderSide(color: dividerColorOf(context), width: 1),
        ),
        child: MediaQuery.removePadding(
          context: context,
          removeLeft: Directionality.of(context) != TextDirection.ltr,
          removeRight: Directionality.of(context) == TextDirection.ltr,
          child: SafeArea(
            child: TweenAnimationBuilder<double>(
              tween: Tween(end: (canExpandInPlace && expanded) ? 1.0 : 0.0),
              duration: reduceMotion ? Duration.zero : _expandDuration,
              curve: Easing.standard,
              builder: (context, progress, _) =>
                  buildSidebarPane(progress, isOverlay: false),
            ),
          ),
        ),
      ),
    );
  }
}

class _SidebarColors {
  _SidebarColors(ColorScheme scheme)
    : selectedFill = scheme.onSurface.withValues(alpha: 0.08),
      label = scheme.onSurface,
      icon = scheme.onSurfaceVariant,
      indicator = scheme.primary;

  final Color selectedFill;
  final Color label;
  final Color icon;
  final Color indicator;
}

class _SidebarButton extends StatelessWidget {
  const _SidebarButton({
    super.key,
    required this.colors,
    required this.height,
    required this.sideInset,
    required this.onTap,
    required this.child,
    this.selected = false,
    this.radio = false,
    this.semanticLabel,
  });

  final _SidebarColors colors;
  final double height;
  final double sideInset;
  final bool selected;
  final bool radio;
  final String? semanticLabel;
  final VoidCallback onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final Widget body = IconTheme.merge(
      data: IconThemeData(size: _iconSize, color: colors.icon),
      child: SizedBox(height: height, child: child),
    );
    final Widget surface = FocusRing(
      shape: _itemShape,
      child: PressSurface(
        fill: selected ? colors.selectedFill : Colors.transparent,
        shape: _itemShape,
        look: PressLook.tint,
        onPressed: onTap,
        selected: selected,
        childFills: true,
        child: !radio && semanticLabel != null
            ? Semantics(
                label: semanticLabel,
                excludeSemantics: true,
                child: body,
              )
            : body,
      ),
    );
    final Widget padded = Padding(
      padding: EdgeInsets.symmetric(
        horizontal: sideInset,
        vertical: _itemGap / 2,
      ),
      child: radio
          ? Semantics(
              container: true,
              inMutuallyExclusiveGroup: true,
              checked: selected,
              selected: selected,
              enabled: true,
              label: semanticLabel,
              onTap: onTap,
              child: ExcludeSemantics(child: surface),
            )
          : surface,
    );
    if (!selected) {
      return padded;
    }
    return Stack(
      alignment: AlignmentDirectional.centerStart,
      children: [
        padded,
        PositionedDirectional(
          start: 0,
          width: _indicatorWidth,
          height: _indicatorHeight,
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: ShapeDecoration(
                color: colors.indicator,
                shape: AppShape.full,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _SidebarPane extends StatelessWidget {
  const _SidebarPane({
    required this.progress,
    required this.windowControls,
    required this.expanded,
    required this.selectedDestination,
    required this.activeServerId,
    required this.servers,
    required this.connectedServerId,
    required this.isConnectingOrReconnecting,
    required this.busy,
    required this.onToggle,
    required this.onHome,
    required this.onAddServer,
    required this.onSettings,
    required this.onConnectServer,
    required this.onDisconnectServer,
    required this.onRedeemPrivilegeKey,
    required this.onChangeServerIcon,
  });

  final double progress;
  final Size windowControls;
  final bool expanded;
  final AppNavDestination selectedDestination;
  final String? activeServerId;
  final List<ServerProfileView> servers;
  final String? connectedServerId;
  final bool isConnectingOrReconnecting;
  final bool busy;
  final VoidCallback onToggle;
  final VoidCallback onHome;
  final VoidCallback onAddServer;
  final VoidCallback onSettings;
  final ValueChanged<ServerProfileView> onConnectServer;
  final VoidCallback onDisconnectServer;
  final VoidCallback onRedeemPrivilegeKey;
  final void Function(ServerProfileView server) onChangeServerIcon;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = context.scheme;
    final colors = _SidebarColors(scheme);
    final labelOpacity = ((progress - 0.4) / 0.6).clamp(0.0, 1.0);

    final compactWidth = math.max(_compactWidth, windowControls.width);
    final compactSideInset = (compactWidth - _itemSize) / 2;
    final expandedSideInset = math.min(_maxSideInset, compactSideInset);
    final sideInset = lerpDouble(
      compactSideInset,
      expandedSideInset,
      progress,
    )!;
    final iconShift = compactSideInset - expandedSideInset;
    final iconInset = lerpDouble(
      (_itemSize - _iconSize) / 2,
      (_itemSize - _iconSize) / 2 + iconShift,
      progress,
    )!;
    final iconSlotWidth = lerpDouble(
      _itemSize,
      _itemSize + iconShift * 2,
      progress,
    )!;
    final rowWidth = _expandedWidth - expandedSideInset * 2;
    final currentWidth = lerpDouble(compactWidth, _expandedWidth, progress)!;

    return SizedBox(
      width: currentWidth,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 1. 窗口避让区
          if (windowControls.height > 0)
            SizedBox(
              height: windowControls.height + _verticalInset,
              child: const WindowDragRegion(child: SizedBox.expand()),
            )
          else
            const SizedBox(height: _verticalInset),

          // 2. 折叠/展开按钮
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: _SidebarButton(
              key: const ValueKey('sidebar-toggle'),
              colors: colors,
              height: _itemSize,
              sideInset: sideInset,
              semanticLabel: expanded
                  ? l10n.sidebarCollapse
                  : l10n.sidebarExpand,
              onTap: onToggle,
              child: SizedBox(
                width: iconSlotWidth,
                child: Center(child: GlyphIcon(Glyphs.sidebar(progress))),
              ),
            ),
          ),
          const SizedBox(height: _toggleGap),

          // 3. 首页导航项
          _SidebarButton(
            key: const ValueKey('sidebar-home'),
            colors: colors,
            height: _itemSize,
            sideInset: sideInset,
            selected: selectedDestination == AppNavDestination.home,
            radio: true,
            semanticLabel: l10n.homeTitle,
            onTap: onHome,
            child: _SidebarNavRow(
              icon: selectedDestination == AppNavDestination.home
                  ? Icons.home_rounded
                  : Icons.home_outlined,
              label: l10n.homeTitle,
              selected: selectedDestination == AppNavDestination.home,
              width: rowWidth,
              iconInset: iconInset,
              labelOpacity: labelOpacity,
              colors: colors,
            ),
          ),

          // 4. 分割线
          Padding(
            padding: EdgeInsets.symmetric(
              horizontal: math.max(6.0, sideInset + 2),
              vertical: 4,
            ),
            child: const Divider(height: 1, thickness: 1),
          ),

          // 5. 服务器列表（中间滚动区）
          Expanded(
            child: servers.isEmpty
                ? const SizedBox.shrink()
                : PrismListView(
                    padding: EdgeInsets.zero,
                    itemExtent: _itemSize + _itemGap,
                    itemCount: servers.length,
                    itemBuilder: (context, index) {
                      final server = servers[index];
                      final isSelected =
                          selectedDestination == AppNavDestination.server &&
                          (activeServerId == server.id);
                      final isConnected = connectedServerId == server.id;
                      final isLoading =
                          activeServerId == server.id &&
                          isConnectingOrReconnecting;

                      return MemoBuilder(
                        inputs: [
                          server,
                          isSelected,
                          isConnected,
                          isLoading,
                          busy,
                          iconSlotWidth,
                          rowWidth,
                          iconInset,
                          sideInset,
                          labelOpacity,
                          colors.selectedFill,
                          colors.label,
                          colors.icon,
                          colors.indicator,
                        ],
                        builder: (context) => _SidebarServerTile(
                          key: ValueKey('sidebar-server-${server.id}'),
                          server: server,
                          selected: isSelected,
                          connected: isConnected,
                          loading: isLoading,
                          itemWidth: iconSlotWidth,
                          rowWidth: rowWidth,
                          iconInset: iconInset,
                          sideInset: sideInset,
                          labelOpacity: labelOpacity,
                          colors: colors,
                          onTap: busy ? null : () => onConnectServer(server),
                          onDisconnect: onDisconnectServer,
                          onRedeemPrivilegeKey: onRedeemPrivilegeKey,
                          onChangeIcon: () => onChangeServerIcon(server),
                        ),
                      );
                    },
                  ),
          ),

          // 6. 添加服务器项
          _SidebarButton(
            key: const ValueKey('sidebar-add-server'),
            colors: colors,
            height: _itemSize,
            sideInset: sideInset,
            semanticLabel: l10n.serverAdd,
            onTap: onAddServer,
            child: _SidebarNavRow(
              icon: Icons.add_rounded,
              label: l10n.serverAdd,
              selected: false,
              width: rowWidth,
              iconInset: iconInset,
              labelOpacity: labelOpacity,
              colors: colors,
            ),
          ),

          // 7. 设置项
          _SidebarButton(
            key: const ValueKey('sidebar-settings'),
            colors: colors,
            height: _itemSize,
            sideInset: sideInset,
            selected: selectedDestination == AppNavDestination.settings,
            radio: true,
            semanticLabel: l10n.settingsTitle,
            onTap: onSettings,
            child: _SidebarNavRow(
              icon: selectedDestination == AppNavDestination.settings
                  ? Icons.settings_rounded
                  : Icons.settings_outlined,
              label: l10n.settingsTitle,
              selected: selectedDestination == AppNavDestination.settings,
              width: rowWidth,
              iconInset: iconInset,
              labelOpacity: labelOpacity,
              colors: colors,
            ),
          ),
          const SizedBox(height: _verticalInset + 4),
        ],
      ),
    );
  }
}

class _SidebarNavRow extends StatelessWidget {
  const _SidebarNavRow({
    required this.icon,
    required this.label,
    required this.selected,
    required this.width,
    required this.iconInset,
    required this.labelOpacity,
    required this.colors,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final double width;
  final double iconInset;
  final double labelOpacity;
  final _SidebarColors colors;

  @override
  Widget build(BuildContext context) {
    return ClipRect(
      child: OverflowBox(
        alignment: AlignmentDirectional.centerStart,
        minWidth: width,
        maxWidth: width,
        child: Row(
          children: [
            SizedBox(width: iconInset),
            Icon(
              icon,
              size: _iconSize,
              color: selected ? colors.indicator : colors.icon,
            ),
            const SizedBox(width: _labelGap),
            Expanded(
              child: Opacity(
                opacity: labelOpacity,
                alwaysIncludeSemantics: true,
                child: Text(
                  label,
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.ellipsis,
                  style: context.texts.bodyMedium?.copyWith(
                    color: colors.label,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ),
            const SizedBox(width: _labelGap),
          ],
        ),
      ),
    );
  }
}

class _SidebarServerTile extends StatelessWidget {
  const _SidebarServerTile({
    super.key,
    required this.server,
    required this.selected,
    required this.connected,
    required this.loading,
    required this.itemWidth,
    required this.rowWidth,
    required this.iconInset,
    required this.sideInset,
    required this.labelOpacity,
    required this.colors,
    required this.onTap,
    required this.onDisconnect,
    required this.onRedeemPrivilegeKey,
    required this.onChangeIcon,
  });

  final ServerProfileView server;
  final bool selected;
  final bool connected;
  final bool loading;
  final double itemWidth;
  final double rowWidth;
  final double iconInset;
  final double sideInset;
  final double labelOpacity;
  final _SidebarColors colors;
  final VoidCallback? onTap;
  final VoidCallback onDisconnect;
  final VoidCallback onRedeemPrivilegeKey;
  final VoidCallback onChangeIcon;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);

    return SecondaryMenu(
      openOnSecondaryTap: true,
      items: [
        PopupMenuItem(
          glyph: AppGlyphs.edit,
          label: l10n.serverEdit,
          onPressed: loading
              ? null
              : () => showAddServerDialog(context, server: server),
        ),
        PopupMenuItem(
          glyph: AppGlyphs.palette,
          label: l10n.serverIconChange,
          onPressed: onChangeIcon,
        ),
        if (connected) ...[
          PopupMenuItem(
            glyph: AppGlyphs.key,
            label: l10n.privilegeKeyMenu,
            onPressed: onRedeemPrivilegeKey,
          ),
          PopupMenuItem(
            glyph: AppGlyphs.logout,
            label: l10n.serverDisconnect,
            onPressed: onDisconnect,
          ),
        ],
      ],
      builder: (context, _) => _SidebarButton(
        colors: colors,
        height: _itemSize,
        sideInset: sideInset,
        selected: selected,
        radio: true,
        semanticLabel:
            '${serverDisplayName(server)} · ${server.host}:${server.port}',
        onTap: () => onTap?.call(),
        child: _SidebarServerRow(
          server: server,
          selected: selected,
          connected: connected,
          loading: loading,
          width: rowWidth,
          itemWidth: itemWidth,
          labelOpacity: labelOpacity,
          colors: colors,
        ),
      ),
    );
  }
}

class _SidebarServerRow extends StatelessWidget {
  const _SidebarServerRow({
    required this.server,
    required this.selected,
    required this.connected,
    required this.loading,
    required this.width,
    required this.itemWidth,
    required this.labelOpacity,
    required this.colors,
  });

  final ServerProfileView server;
  final bool selected;
  final bool connected;
  final bool loading;
  final double width;
  final double itemWidth;
  final double labelOpacity;
  final _SidebarColors colors;

  @override
  Widget build(BuildContext context) {
    return ClipRect(
      child: OverflowBox(
        alignment: AlignmentDirectional.centerStart,
        minWidth: width,
        maxWidth: width,
        child: Row(
          children: [
            SizedBox(
              width: itemWidth,
              child: Center(
                child: ServerBadge(
                  id: server.id,
                  size: 32,
                  selected: selected,
                  loading: loading,
                  online: connected,
                ),
              ),
            ),
            const SizedBox(width: _labelGap),
            Expanded(
              child: Opacity(
                opacity: labelOpacity,
                alwaysIncludeSemantics: true,
                child: Text(
                  serverDisplayName(server),
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.ellipsis,
                  style: context.texts.bodyMedium?.copyWith(
                    color: colors.label,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ),
            const SizedBox(width: _labelGap),
          ],
        ),
      ),
    );
  }
}

class _SidebarOverlay extends StatelessWidget {
  const _SidebarOverlay({
    required this.anchor,
    required this.overlayWidth,
    required this.progress,
    required this.onDismiss,
    required this.builder,
  });

  final Rect anchor;
  final double overlayWidth;
  final Animation<double> progress;
  final VoidCallback onDismiss;
  final Widget Function(double progress) builder;

  @override
  Widget build(BuildContext context) {
    final isLtr = Directionality.of(context) == TextDirection.ltr;
    final scheme = context.scheme;
    return Stack(
      children: [
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onDismiss,
          ),
        ),
        Positioned(
          left: isLtr ? anchor.left : null,
          right: isLtr ? null : overlayWidth - anchor.right,
          top: anchor.top,
          height: anchor.height,
          child: Shortcuts(
            shortcuts: const {
              SingleActivator(LogicalKeyboardKey.escape): DismissIntent(),
            },
            child: Actions(
              actions: {
                DismissIntent: CallbackAction<DismissIntent>(
                  onInvoke: (_) {
                    onDismiss();
                    return null;
                  },
                ),
              },
              child: FocusScope(
                autofocus: true,
                child: LiquidGlassScope.of(context)
                    ? LiquidGlass(
                        style: glassMenuStyleOf(context),
                        borderRadius: const BorderRadiusDirectional.horizontal(
                          end: Radius.circular(AppCorner.lg),
                        ).resolve(Directionality.of(context)),
                        shadows: menuShadowsOf(context),
                        child: SurfaceScope(
                          level: floatingSurfaceLevelFor(context.prismScheme),
                          child: AnimatedBuilder(
                            animation: progress,
                            builder: (_, _) => builder(progress.value),
                          ),
                        ),
                      )
                    : Surface(
                        color: scheme.surfaceContainerLowest,
                        shape: BorderDirectional(
                          end: BorderSide(
                            color: dividerColorOf(context),
                            width: 1,
                          ),
                        ),
                        elevation: 8,
                        shadowColor: scheme.shadow,
                        child: AnimatedBuilder(
                          animation: progress,
                          builder: (_, _) => builder(progress.value),
                        ),
                      ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
