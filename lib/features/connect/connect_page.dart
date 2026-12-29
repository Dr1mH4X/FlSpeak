// Adapted from FlClash (be84736, GPL-3.0): lib/ui/scaffold/scaffold_search.dart. See assets/THIRD_PARTY_NOTICES.txt.

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:material_ui/material_ui.dart'
    hide
        ButtonStyle,
        FilledButton,
        IconButton,
        InputBorder,
        InputDecoration,
        OutlinedButton,
        Scaffold,
        Switch,
        TextButton,
        TextField;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:go_router/go_router.dart';

import '../../core/identity/identity.dart';
import '../../core/notices.dart';
import '../../core/preferences.dart';
import '../../core/providers.dart';
import '../../l10n/app_localizations.dart';
import '../../router.dart';
import '../../theme/app_theme.dart';
import '../../widgets/app_navigation_sidebar.dart';
import '../../widgets/avatar_dialog.dart';
import '../../widgets/compact_navigation_shell.dart';
import '../../widgets/prism.dart' hide Divider;
import '../../widgets/scaffold/scaffold.dart';
import '../workspace/workspace_page.dart' show WorkspaceIdentityBanner;
import 'widgets/add_server_dialog.dart';
import 'widgets/connect_auth_dialog.dart';
import 'widgets/connect_greeting.dart';
import 'widgets/identity_card.dart';
import 'widgets/identity_dialog.dart';
import 'widgets/remove_server_dialog.dart';
import 'widgets/secrets_reset_dialog.dart';
import 'widgets/server_row.dart';

/// 连接页：服务器库、搜索与本机身份，沿用工作区的服务器导航。
class ConnectPage extends ConsumerStatefulWidget {
  const ConnectPage({this.serverId, super.key});

  /// 从工作区服务器栏跳进来时直接连接这台服务器。
  final String? serverId;

  @override
  ConsumerState<ConnectPage> createState() => _ConnectPageState();
}

class _ConnectPageState extends ConsumerState<ConnectPage> {
  static const Duration _doubleBackExitWindow = Duration(seconds: 2);

  /// 正在连接的目标。用来在状态事件到达前就把对应行标成连接中。
  String? _pendingServerId;
  bool _autoConnectTried = false;
  String _query = '';
  DateTime? _lastBackPressedAt;

  @override
  void didUpdateWidget(ConnectPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.serverId != oldWidget.serverId) {
      _autoConnectTried = false;
    }
  }

  void _setPendingServerId(String? id) {
    if (_pendingServerId == id) {
      return;
    }
    if (!mounted) {
      _pendingServerId = id;
      return;
    }
    setState(() => _pendingServerId = id);
  }

  Future<void> _connect(ServerProfileView profile) async {
    if (!mounted || _pendingServerId != null) {
      return;
    }
    final view = ref.read(sessionViewProvider);
    if (view.connected && view.activeServerId == profile.id) {
      context.go(AppRoutes.workspace);
      return;
    }
    if (view.connecting || view.busy) {
      return;
    }

    _setPendingServerId(profile.id);
    final bool ok;
    try {
      ok = await connectWithAuthPrompts(
        context: context,
        ref: ref,
        profile: profile,
        nickname: resolveNicknameForServer(ref, profile),
      );
    } catch (_) {
      _setPendingServerId(null);
      rethrow;
    }
    if (!mounted) {
      return;
    }
    // 正常路径由 build 里的 listen 处理；这里兜住「事件已经处理完」的时序。
    final next = ref.read(sessionViewProvider);
    if (next.connected && next.activeServerId == profile.id) {
      if (_pendingServerId == profile.id) {
        _setPendingServerId(null);
        ref
            .read(preferencesProvider.notifier)
            .markConnected(profile.id, DateTime.now());
        context.go(AppRoutes.workspace);
      }
      return;
    }
    if (!ok ||
        (next.activeServerId != null && next.activeServerId != profile.id)) {
      _setPendingServerId(null);
    }
  }

  Future<void> _openAddServer() async {
    final profile = await showAddServerDialog(context);
    if (profile != null && mounted) {
      await _connect(profile);
    }
  }

  Future<void> _openIdentity() async {
    await showCurrentIdentityDialog(context, ref);
  }

  Future<void> _openAvatar() async {
    final view = ref.read(sessionViewProvider);
    final self = view.selfClient;
    if (!view.connected ||
        view.connectedIdentityId != view.activeIdentityId ||
        self == null ||
        self.uid.isEmpty) {
      ref
          .read(noticeCenterProvider.notifier)
          .show(
            AppLocalizations.of(context).avatarRequiresConnection,
            tone: NoticeTone.info,
          );
      return;
    }
    await showAvatarDialog(context, uid: self.uid, nickname: self.nickname);
  }

  Future<void> _removeServer(ServerProfileView profile) async {
    final confirmed = await showRemoveServerDialog(context, profile);
    if (confirmed && mounted) {
      await ref.read(sessionViewProvider.notifier).removeServer(profile.id);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final (
      :servers,
      :connected,
      :connecting,
      :reconnecting,
      :activeServerId,
      :sessionBusy,
      :secretsLocked,
      :identityStoreLocked,
      :identityUpgradeTarget,
    ) = ref.watch(
      sessionViewProvider.select(
        (view) => (
          servers: view.servers,
          connected: view.connected,
          connecting: view.connecting,
          reconnecting: view.reconnecting,
          activeServerId: view.activeServerId,
          sessionBusy: view.busy,
          secretsLocked: view.secretsLocked,
          identityStoreLocked: view.identityStoreLocked,
          identityUpgradeTarget: view.identityUpgradeTarget,
        ),
      ),
    );
    final avatarBytes = ref.watch(identityAvatarProvider);
    final nickname = ref.watch(
      activeIdentityProvider.select((identity) => identity.nickname),
    );
    final lastConnected = ref.watch(
      preferencesProvider.select((prefs) => prefs.lastConnected),
    );
    final size = MediaQuery.sizeOf(context);
    final desktop = size.width >= Breakpoints.compact;
    final wide = size.width >= Breakpoints.wide;

    ref.listen<
      ({
        bool connected,
        String? activeServerId,
        int failureSeq,
        bool busy,
        bool connecting,
        bool reconnecting,
      })
    >(
      sessionViewProvider.select(
        (view) => (
          connected: view.connected,
          activeServerId: view.activeServerId,
          failureSeq: view.failureSeq,
          busy: view.busy,
          connecting: view.connecting,
          reconnecting: view.reconnecting,
        ),
      ),
      (previous, next) {
        final pending = _pendingServerId;
        if (pending == null) {
          return;
        }
        if (next.connected && next.activeServerId == pending) {
          _setPendingServerId(null);
          ref
              .read(preferencesProvider.notifier)
              .markConnected(pending, DateTime.now());
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) {
              context.go(AppRoutes.workspace);
            }
          });
        } else if ((previous != null &&
                next.failureSeq != previous.failureSeq) ||
            (!next.busy &&
                !next.connecting &&
                !next.reconnecting &&
                next.activeServerId != null &&
                next.activeServerId != pending)) {
          // 只有明确的失败/换目标才放掉连接中状态；busy 结束不等于连上。
          _setPendingServerId(null);
        }
      },
    );

    if (!_autoConnectTried && widget.serverId != null) {
      final target = _serverById(servers, widget.serverId!);
      if (target != null) {
        _autoConnectTried = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            _connect(target);
          }
        });
      }
    }

    final connectedId = connected ? activeServerId : null;
    final connectingId =
        _pendingServerId ??
        ((connecting || reconnecting) ? activeServerId : null);
    final busy = _pendingServerId != null || connecting || reconnecting;
    final orderedServers = _orderedServers(
      servers,
      connected: connected,
      activeServerId: activeServerId,
      lastConnected: lastConnected,
    );
    final filtered = orderedServers
        .where(
          (server) => '${server.label} ${server.host}'.toLowerCase().contains(
            _query.toLowerCase().trim(),
          ),
        )
        .toList();

    final section = _ServerSection(
      servers: filtered,
      hasServers: orderedServers.isNotEmpty,
      onSearch: (value) => setState(() => _query = value),
      lastConnected: lastConnected,
      connectedId: connectedId,
      connectingId: connectingId,
      enabled: !busy && !sessionBusy,
      onAdd: _openAddServer,
      onConnect: _connect,
      onRemove: _removeServer,
    );

    final identity = wide
        ? IdentityCard(
            nickname: nickname,
            onManage: _openIdentity,
            avatarBytes: avatarBytes,
            onAvatarTap: _openAvatar,
          )
        : IdentityStrip(
            nickname: nickname,
            onManage: _openIdentity,
            avatarBytes: avatarBytes,
            onAvatarTap: _openAvatar,
          );

    final horizontal = wide ? 40.0 : 20.0;
    const intro = ConnectGreeting();

    final bottomDockInset = CompactBottomInsetScope.of(context);
    final inCompactTabs = CompactRootTabScope.maybeOf(context)?.active ?? false;
    final showAppBar = desktop || !inCompactTabs;
    final body = Builder(
      builder: (context) {
        final safePadding = MediaQuery.paddingOf(context);
        final scrollView = SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(
            horizontal + safePadding.left,
            showAppBar
                ? context.appBarInset + (wide ? 24.0 : 16.0)
                : safePadding.top + 24.0,
            horizontal + safePadding.right,
            32.0 + bottomDockInset + safePadding.bottom,
          ),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: Sizes.connectContent),
              child: wide
                  ? Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              intro,
                              if (identityUpgradeTarget != null) ...[
                                const SizedBox(height: 20),
                                WorkspaceIdentityBanner(
                                  key: const ValueKey(
                                    'connect-identity-upgrade-banner',
                                  ),
                                  target: identityUpgradeTarget,
                                  margin: EdgeInsets.zero,
                                  onCancel: ref
                                      .read(sessionViewProvider.notifier)
                                      .cancelIdentityUpgrade,
                                ),
                              ],
                              if (identityStoreLocked) ...[
                                const SizedBox(height: 20),
                                const IdentityStoreLockedBanner(
                                  key: ValueKey(
                                    'connect-identity-store-locked-banner',
                                  ),
                                ),
                              ],
                              if (secretsLocked) ...[
                                const SizedBox(height: 20),
                                const SecretsLockedBanner(),
                              ],
                              const SizedBox(height: 36),
                              section,
                            ],
                          ),
                        ),
                        const SizedBox(width: 28),
                        SizedBox(width: Sizes.identityColumn, child: identity),
                      ],
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        intro,
                        if (identityUpgradeTarget != null) ...[
                          const SizedBox(height: 16),
                          WorkspaceIdentityBanner(
                            key: const ValueKey(
                              'connect-identity-upgrade-banner',
                            ),
                            target: identityUpgradeTarget,
                            margin: EdgeInsets.zero,
                            onCancel: ref
                                .read(sessionViewProvider.notifier)
                                .cancelIdentityUpgrade,
                          ),
                        ],
                        if (identityStoreLocked) ...[
                          const SizedBox(height: 16),
                          const IdentityStoreLockedBanner(
                            key: ValueKey(
                              'connect-identity-store-locked-banner',
                            ),
                          ),
                        ],
                        if (secretsLocked) ...[
                          const SizedBox(height: 16),
                          const SecretsLockedBanner(),
                        ],
                        const SizedBox(height: 28),
                        identity,
                        const SizedBox(height: 28),
                        section,
                      ],
                    ),
            ),
          ),
        );
        if (showAppBar) {
          return scrollView;
        }
        return Stack(
          children: [
            Positioned(
              left: 0,
              top: 0,
              right: 0,
              bottom: MediaQuery.viewInsetsOf(context).bottom,
              child: scrollView,
            ),
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: RepaintBoundary(
                child: FloatingHeader(
                  backgroundColor: context.pageColor,
                  fadeStart: 1.0,
                  overhang: 16.0,
                  child: SizedBox(height: safePadding.top),
                ),
              ),
            ),
          ],
        );
      },
    );

    final pageScaffold = SurfaceScope(
      level: SurfaceLevel.page,
      child: showAppBar
          ? Scaffold(
              backgroundColor: context.pageColor,
              title: l10n.homeTitle,
              actions: [
                if (connected)
                  ElasticPress(
                    child: AppBarActionButton(
                      data: IconButtonData(
                        glyph: Glyphs.chevronForward,
                        onPressed: () => context.go(AppRoutes.workspace),
                      ),
                      icon: Semantics(
                        label: l10n.workspaceReturn,
                        child: const GlyphIcon(Glyphs.chevronForward),
                      ),
                    ),
                  ),
                if (!desktop)
                  IconButton(
                    onPressed: () => context.push(AppRoutes.settings),
                    icon: Icon(
                      Icons.settings_outlined,
                      semanticLabel: l10n.settingsTitle,
                    ),
                  ),
              ],
              body: body,
            )
          : body,
    );

    final tabScope = CompactRootTabScope.maybeOf(context);
    final isActiveTab = tabScope == null || tabScope.activeTabIndex == 0;
    if (!isActiveTab) {
      _lastBackPressedAt = null;
    }
    final isAndroid =
        !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
    final hasRouteBack =
        (GoRouter.maybeOf(context)?.canPop() ?? false) ||
        Navigator.of(context).canPop();
    final interceptAndroidRootBack = isAndroid && isActiveTab && !hasRouteBack;

    return PopScope(
      canPop: !interceptAndroidRootBack,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop || !interceptAndroidRootBack) {
          return;
        }
        unawaited(_handleAndroidRootBack());
      },
      child: Material(
        color: context.pageColor,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (desktop)
              const AppNavigationSidebar(
                selectedDestination: AppNavDestination.home,
              ),
            Expanded(
              child: SidebarContentInset(
                hasSidebar: desktop,
                child: pageScaffold,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _handleAndroidRootBack() async {
    final view = ref.read(sessionViewProvider);
    if (view.connected || view.connecting || view.reconnecting) {
      _lastBackPressedAt = null;
      await ref.read(androidAppLifecycleProvider).moveToBackground();
      return;
    }
    final now = ref.read(clockProvider)();
    final last = _lastBackPressedAt;
    if (last != null && now.difference(last) <= _doubleBackExitWindow) {
      _lastBackPressedAt = null;
      await ref.read(androidAppLifecycleProvider).exitApp();
      return;
    }
    _lastBackPressedAt = now;
    ref
        .read(noticeCenterProvider.notifier)
        .show(
          AppLocalizations.of(context).pressBackAgainToExit,
          tone: NoticeTone.info,
        );
  }
}

List<ServerProfileView> _orderedServers(
  List<ServerProfileView> source, {
  required bool connected,
  required String? activeServerId,
  required Map<String, DateTime> lastConnected,
}) {
  final order = <String, int>{
    for (var index = 0; index < source.length; index++) source[index].id: index,
  };
  final servers = [...source];
  servers.sort((a, b) {
    final aConnected = connected && activeServerId == a.id;
    final bConnected = connected && activeServerId == b.id;
    if (aConnected != bConnected) {
      return aConnected ? -1 : 1;
    }
    final aTime = lastConnected[a.id];
    final bTime = lastConnected[b.id];
    if (aTime != null || bTime != null) {
      if (aTime == null) {
        return 1;
      }
      if (bTime == null) {
        return -1;
      }
      final byTime = bTime.compareTo(aTime);
      if (byTime != 0) {
        return byTime;
      }
    }
    return (order[a.id] ?? 0).compareTo(order[b.id] ?? 0);
  });
  return servers;
}

ServerProfileView? _serverById(List<ServerProfileView> servers, String id) {
  for (final server in servers) {
    if (server.id == id) {
      return server;
    }
  }
  return null;
}

class _ServerSection extends StatelessWidget {
  const _ServerSection({
    required this.servers,
    required this.hasServers,
    required this.onSearch,
    required this.lastConnected,
    required this.connectedId,
    required this.connectingId,
    required this.enabled,
    required this.onAdd,
    required this.onConnect,
    required this.onRemove,
  });

  final List<ServerProfileView> servers;
  final bool hasServers;
  final ValueChanged<String> onSearch;
  final Map<String, DateTime> lastConnected;
  final String? connectedId;
  final String? connectingId;
  final bool enabled;
  final VoidCallback onAdd;
  final ValueChanged<ServerProfileView> onConnect;
  final ValueChanged<ServerProfileView> onRemove;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = context.scheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) => Row(
                  children: [
                    Flexible(
                      child: Text(
                        l10n.serversTitle,
                        style: context.texts.titleLarge,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: 12),
                    _ServerSearchControl(
                      maxRowWidth: constraints.maxWidth,
                      onChanged: onSearch,
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 12),
            if (context.isCompact)
              TonalButtonTheme(
                size: TonalButtonSize.section,
                child: ElasticPress(
                  child: IconButton(
                    key: const ValueKey('connect-add-server'),
                    semanticLabel: l10n.serverAdd,
                    onPressed: onAdd,
                    icon: const GlyphIcon(AppGlyphs.addCircle),
                  ),
                ),
              )
            else
              TonalButton(
                key: const ValueKey('connect-add-server'),
                size: TonalButtonSize.section,
                glyph: AppGlyphs.addCircle,
                label: l10n.serverAdd,
                onPressed: onAdd,
              ),
          ],
        ),
        const SizedBox(height: 20),
        if (!hasServers)
          _EmptyServers(onAdd: onAdd)
        else if (servers.isEmpty)
          Padding(
            padding: const EdgeInsets.all(32),
            child: Text(
              l10n.serverSearchEmpty,
              style: context.texts.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          )
        else
          SurfaceCard(
            shape: AppShape.all(AppCorner.listGroup),
            clip: true,
            child: Column(
              children: [
                for (var index = 0; index < servers.length; index++) ...[
                  if (index > 0)
                    Divider(
                      height: 1,
                      indent: 20,
                      endIndent: 20,
                      color: dividerColorOf(context),
                    ),
                  ItemPositionProvider(
                    position: ItemPosition.get(index, servers.length),
                    child: ServerRow(
                      key: ValueKey('server-row-${servers[index].id}'),
                      profile: servers[index],
                      lastConnected: lastConnected[servers[index].id],
                      connected: servers[index].id == connectedId,
                      connecting: servers[index].id == connectingId,
                      enabled: enabled && servers[index].id != connectingId,
                      onTap: () => onConnect(servers[index]),
                      onRemove: () => onRemove(servers[index]),
                    ),
                  ),
                ],
              ],
            ),
          ),
      ],
    );
  }
}

class _ServerSearchControl extends StatefulWidget {
  const _ServerSearchControl({
    required this.maxRowWidth,
    required this.onChanged,
  });

  final double maxRowWidth;
  final ValueChanged<String> onChanged;

  @override
  State<_ServerSearchControl> createState() => _ServerSearchControlState();
}

class _ServerSearchControlState extends State<_ServerSearchControl>
    with SingleTickerProviderStateMixin {
  static final double _collapsedSize = TonalButtonSize.section.button;
  static const double _expandedMaxWidth = 260.0;
  static final Curve _openCurve = SpringCurve(
    SpringDescription.withDampingRatio(mass: 1, stiffness: 390, ratio: 0.75),
    seconds: 0.45,
  );
  static final Curve _closeCurve = SpringCurve(
    SpringDescription.withDampingRatio(mass: 1, stiffness: 600, ratio: 0.75),
    seconds: 0.25,
  );

  bool _expanded = false;

  late final TextEditingController _controller = TextEditingController()
    ..addListener(_handleTextChanged);
  late final FocusNode _focusNode = FocusNode(onKeyEvent: _handleKeyEvent)
    ..addListener(_handleFocusChanged);
  late final AnimationController _expandController = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 450),
    reverseDuration: const Duration(milliseconds: 250),
  );
  late final Animation<double> _expandAnimation = CurvedAnimation(
    parent: _expandController,
    curve: _openCurve,
    reverseCurve: _closeCurve,
  );

  @override
  void dispose() {
    _expandController.dispose();
    _focusNode.removeListener(_handleFocusChanged);
    _focusNode.dispose();
    _controller.removeListener(_handleTextChanged);
    _controller.dispose();
    super.dispose();
  }

  void _animateExpand(bool expand) {
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    if (reduceMotion) {
      _expandController.value = expand ? 1.0 : 0.0;
    } else if (expand) {
      _expandController.forward();
    } else {
      _expandController.reverse();
    }
  }

  void _open() {
    if (!_expanded) {
      setState(() => _expanded = true);
    }
    _animateExpand(true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _expanded) {
        _focusNode.requestFocus();
      }
    });
  }

  void _collapseAndClear() {
    if (_controller.text.isNotEmpty) {
      _controller.clear();
      widget.onChanged('');
    }
    if (_expanded) {
      setState(() => _expanded = false);
    }
    _animateExpand(false);
    _focusNode.unfocus();
  }

  void _handleChanged(String value) {
    widget.onChanged(value);
    if (value.isEmpty && _expanded && !_focusNode.hasFocus) {
      _focusNode.requestFocus();
    }
  }

  void _handleTextChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  void _handleFocusChanged() {
    if (!_focusNode.hasFocus && _expanded && _controller.text.isEmpty) {
      setState(() => _expanded = false);
      _animateExpand(false);
    }
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.escape &&
        _expanded) {
      _collapseAndClear();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = context.scheme;
    final surfaceFill = context.raisedSurfaceColor;
    final availableWidth = math.max(0.0, widget.maxRowWidth - 12);
    final collapsedWidth = math.min(_collapsedSize, availableWidth);
    final expandedWidth = math.min(
      _expandedMaxWidth,
      math.max(collapsedWidth, availableWidth * 0.65),
    );

    return GooSurface(
      color: surfaceFill,
      child: AnimatedBuilder(
        animation: _expandController,
        builder: (context, _) {
          if (!_expanded && _expandController.isDismissed) {
            return TonalButtonTheme(
              size: TonalButtonSize.section,
              child: ElasticPress(
                child: SizedBox(
                  width: collapsedWidth,
                  height: _collapsedSize,
                  child: IconButton(
                    key: const ValueKey('connect-search-button'),
                    onPressed: _open,
                    style: ButtonStyle.from(
                      backgroundColor: Colors.transparent,
                      foregroundColor: scheme.onSurface,
                      fixedSize: Size.square(collapsedWidth),
                      minimumSize: Size.square(collapsedWidth),
                      padding: EdgeInsets.zero,
                      iconSize: TonalButtonSize.section.icon,
                      shape: AppShape.full,
                    ),
                    icon: Semantics(
                      label: l10n.serverSearchLabel,
                      child: const GlyphIcon(Glyphs.search),
                    ),
                  ),
                ),
              ),
            );
          }

          final currentWidth = lerpDouble(
            collapsedWidth,
            expandedWidth,
            _expandAnimation.value,
          )!.clamp(collapsedWidth, availableWidth);

          return ElasticPress(
            child: GooPane(
              child: FocusRing(
                shape: AppShape.full,
                child: ClipRSuperellipse(
                  borderRadius: AppRadius.full,
                  child: SizedBox(
                    width: currentWidth,
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      physics: const NeverScrollableScrollPhysics(),
                      child: SizedBox(
                        width: expandedWidth,
                        child: TapRegion(
                          onTapOutside: (_) => _focusNode.unfocus(),
                          child: SearchField(
                            key: const ValueKey('connect-search-field'),
                            controller: _controller,
                            focusNode: _focusNode,
                            height: _collapsedSize,
                            fill: Colors.transparent,
                            hintText: l10n.serverSearchLabel,
                            onChanged: _handleChanged,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _EmptyServers extends StatelessWidget {
  const _EmptyServers({required this.onAdd});
  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = context.scheme;
    return SurfaceCard(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 48),
        child: Column(
          children: [
            Icon(
              Icons.forum_outlined,
              size: IconSizes.display,
              color: scheme.onSurfaceVariant,
            ),
            const SizedBox(height: 24),
            Text(
              l10n.serverEmptyTitle,
              style: context.texts.titleLarge,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 24),
            TonalButton(
              key: const ValueKey('connect-empty-add-server'),
              size: TonalButtonSize.bar,
              glyph: AppGlyphs.addCircle,
              label: l10n.serverEmptyAction,
              onPressed: onAdd,
            ),
          ],
        ),
      ),
    );
  }
}
