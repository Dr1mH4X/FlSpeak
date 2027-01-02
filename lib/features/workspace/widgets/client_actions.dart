import 'dart:async';

import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:material_ui/material_ui.dart'
    hide
        ButtonStyle,
        FilledButton,
        IconButton,
        InputDecoration,
        OutlinedButton,
        PopupMenuItem,
        Switch,
        TextButton,
        TextField;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models.dart';
import '../../../core/providers.dart';
import '../../../core/web_panel.dart';
import '../../../l10n/app_localizations.dart';
import '../../../router.dart';
import '../../../theme/app_theme.dart';
import '../../../widgets/avatar_dialog.dart';
import '../../../widgets/common.dart';
import '../../../widgets/prism.dart';
import '../../connect/widgets/identity_dialog.dart';
import '../workspace_state.dart';
import 'member_audio_dialog.dart';
import 'member_permissions_dialog.dart';
import 'kick_client_dialog.dart';
import 'web_panel_dialog.dart';

class ClientActionsButton extends ConsumerWidget {
  const ClientActionsButton({
    required this.client,
    this.child = const SizedBox.shrink(),
    this.compactMenuOnTap = false,
    this.shape,
    this.radioSemanticLabel,
    this.onShowDetails,
    this.onDirectChat,
    this.onWatchStream,
    super.key,
  });

  final ClientView client;
  final Widget child;
  final bool compactMenuOnTap;
  final OutlinedBorder? shape;
  final String? radioSemanticLabel;
  final VoidCallback? onShowDetails;
  final VoidCallback? onDirectChat;
  final ValueChanged<StreamView>? onWatchStream;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final activeServerId = ref.watch(
      sessionViewProvider.select((view) => view.activeServerId),
    );
    final isSelf = ref.watch(
      sessionViewProvider.select((view) => view.selfClientId == client.id),
    );
    final scheme = context.scheme;
    final isSelected =
        !compactMenuOnTap &&
        ref.watch(
          selectedMemberProvider.select(
            (selected) =>
                selected != null &&
                selected.serverId == activeServerId &&
                selected.clientId == client.id &&
                selected.uid == client.uid,
          ),
        );
    final foreground = isSelected ? scheme.onPrimaryContainer : null;

    Widget buildTile(VoidCallback? onTap) {
      final surface = PressSurface(
        fill: isSelected ? scheme.primaryContainer : Colors.transparent,
        shape: shape ?? AppShape.md,
        foreground: foreground,
        selected: isSelected,
        clipsChild: true,
        childFills: true,
        onPressed: onTap,
        child: DefaultTextStyle.merge(
          style: isSelected ? TextStyle(color: foreground) : null,
          child: IconTheme.merge(
            data: isSelected
                ? IconThemeData(color: foreground)
                : const IconThemeData(),
            child: child,
          ),
        ),
      );
      final radioLabel = radioSemanticLabel;
      if (!compactMenuOnTap && radioLabel != null && onTap != null) {
        return Semantics(
          container: true,
          inMutuallyExclusiveGroup: true,
          checked: isSelected,
          selected: isSelected,
          enabled: true,
          label: radioLabel,
          onTap: onTap,
          child: ExcludeSemantics(child: surface),
        );
      }
      return surface;
    }

    if (client.uid.isEmpty) {
      if (compactMenuOnTap) {
        return buildTile(null);
      }
      return buildTile(() {
        ref
            .read(selectedMemberProvider.notifier)
            .select(client, serverId: activeServerId);
        ref.read(routerProvider).go(AppRoutes.workspace);
      });
    }
    final l10n = AppLocalizations.of(context);
    if (isSelf) {
      final (:connected, :busy) = ref.watch(
        sessionViewProvider.select(
          (view) => (connected: view.connected, busy: view.busy),
        ),
      );
      final canManage = ref.watch(
        sessionAccessProvider.select(
          (value) => value.asData?.value.canManageMembers ?? false,
        ),
      );
      final menuEnabled = connected && !busy;
      final selfMenuItems = [
        if (compactMenuOnTap && onShowDetails != null)
          PopupMenuItem(
            glyph: AppGlyphs.account,
            label: l10n.memberDetails,
            onPressed: onShowDetails,
          ),
        PopupMenuItem(
          glyph: AppGlyphs.edit,
          label: l10n.identityRename,
          onPressed: menuEnabled
              ? () {
                  if (!context.mounted) return;
                  final view = ref.read(sessionViewProvider);
                  final targetId =
                      view.connectedIdentityId ?? view.activeIdentityId;
                  unawaited(
                    showCurrentIdentityDialog(
                      context,
                      ref,
                      startEditing: true,
                      initialEditIdentityId: targetId,
                    ),
                  );
                }
              : null,
        ),
        PopupMenuItem(
          glyph: AppGlyphs.photos,
          label: l10n.avatarManage,
          onPressed: menuEnabled
              ? () {
                  if (!context.mounted) return;
                  unawaited(
                    showAvatarDialog(
                      context,
                      uid: client.uid,
                      nickname: client.nickname,
                    ),
                  );
                }
              : null,
        ),
        PopupMenuItem(
          glyph: AppGlyphs.permissions,
          label: l10n.memberPermissions,
          onPressed: menuEnabled && canManage
              ? () {
                  if (!context.mounted) return;
                  unawaited(showMemberPermissions(context, client));
                }
              : null,
        ),
      ];
      if (compactMenuOnTap) {
        return PopupAnchor(
          bare: true,
          placement: PopupPlacement.overAnchorStart,
          targetBuilder: (open) => ContextMenuRegion(
            menuItems: menuEnabled ? selfMenuItems : null,
            child: buildTile(menuEnabled ? open : (onShowDetails ?? () {})),
          ),
          popupBuilder: (_) => PopupMenu(items: selfMenuItems),
        );
      }
      final details = buildTile(() {
        ref
            .read(selectedMemberProvider.notifier)
            .select(client, serverId: activeServerId);
        ref.read(routerProvider).go(AppRoutes.workspace);
      });
      return SecondaryMenu(
        openOnSecondaryTap: true,
        enabled: menuEnabled,
        moreSemanticLabel: l10n.memberActions(client.nickname),
        items: selfMenuItems,
        builder: (_, _) => details,
      );
    }
    return _PeerClientActionsButton(
      client: client,
      activeServerId: activeServerId,
      compactMenuOnTap: compactMenuOnTap,
      onShowDetails: onShowDetails,
      onDirectChat: onDirectChat,
      onWatchStream: onWatchStream,
      tileBuilder: buildTile,
    );
  }
}

class _HostLifecycle {
  bool _alive = true;
  final Set<VoidCallback> _listeners = <VoidCallback>{};

  bool get isAlive => _alive;

  void addListener(VoidCallback listener) {
    if (_alive) {
      _listeners.add(listener);
    } else {
      listener();
    }
  }

  void removeListener(VoidCallback listener) {
    _listeners.remove(listener);
  }

  void dispose() {
    if (!_alive) return;
    _alive = false;
    final listeners = List<VoidCallback>.of(_listeners);
    _listeners.clear();
    for (final listener in listeners) {
      listener();
    }
  }
}

class _PeerClientActionsButton extends ConsumerStatefulWidget {
  const _PeerClientActionsButton({
    required this.client,
    required this.activeServerId,
    required this.compactMenuOnTap,
    required this.onShowDetails,
    required this.onDirectChat,
    required this.onWatchStream,
    required this.tileBuilder,
  });

  final ClientView client;
  final String? activeServerId;
  final bool compactMenuOnTap;
  final VoidCallback? onShowDetails;
  final VoidCallback? onDirectChat;
  final ValueChanged<StreamView>? onWatchStream;
  final Widget Function(VoidCallback? onTap) tileBuilder;

  @override
  ConsumerState<_PeerClientActionsButton> createState() =>
      _PeerClientActionsButtonState();
}

class _PeerClientActionsButtonState
    extends ConsumerState<_PeerClientActionsButton> {
  final _hostLifecycle = _HostLifecycle();

  @override
  void dispose() {
    _hostLifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final (:connected, :busy) = ref.watch(
      sessionViewProvider.select(
        (view) => (connected: view.connected, busy: view.busy),
      ),
    );
    final menuEnabled = connected && !busy;
    final host = (
      context: context,
      ref: ref,
      compactMenuOnTap: widget.compactMenuOnTap,
      onShowDetails: widget.onShowDetails,
      onDirectChat: widget.onDirectChat,
      onWatchStream: widget.onWatchStream,
    );
    Widget livePeerMenu(BuildContext _) => _ClientActionsPopupMenu(
      host: host,
      hostLifecycle: _hostLifecycle,
      client: widget.client,
    );

    if (widget.compactMenuOnTap) {
      return SecondaryMenu.live(
        openOnSecondaryTap: true,
        openOnPrimaryTap: true,
        enabled: menuEnabled,
        livePopupBuilder: livePeerMenu,
        builder: (_, open) =>
            widget.tileBuilder(open ?? (widget.onShowDetails ?? () {})),
      );
    }

    final details = widget.tileBuilder(() {
      ref
          .read(selectedMemberProvider.notifier)
          .select(widget.client, serverId: widget.activeServerId);
      ref.read(routerProvider).go(AppRoutes.workspace);
    });

    return SecondaryMenu.live(
      openOnSecondaryTap: true,
      enabled: menuEnabled,
      moreSemanticLabel: l10n.memberActions(widget.client.nickname),
      livePopupBuilder: livePeerMenu,
      builder: (_, _) => details,
    );
  }
}

typedef _ClientMenuHost = ({
  BuildContext context,
  WidgetRef ref,
  bool compactMenuOnTap,
  VoidCallback? onShowDetails,
  VoidCallback? onDirectChat,
  ValueChanged<StreamView>? onWatchStream,
});

typedef _PeerMenuGuardState = ({
  bool connected,
  bool busy,
  int connectionEpoch,
  String? activeServerId,
  int? selfChannelId,
  bool targetPresent,
});

List<PopupMenuItem> _buildPeerMenuItems({
  required _ClientMenuHost host,
  required AppLocalizations l10n,
  required ClientView client,
  required bool connected,
  required bool busy,
  required AccessView? access,
  required StreamView? stream,
  required bool isWatchingStream,
}) {
  final canManage = access?.canManageMembers ?? false;
  return [
    if (host.compactMenuOnTap)
      if (host.onShowDetails case final onShowDetails?)
        PopupMenuItem(
          glyph: AppGlyphs.account,
          label: l10n.memberDetails,
          onPressed: () {
            if (!host.context.mounted) return;
            onShowDetails();
          },
        ),
    if (!client.isServerQuery && stream != null)
      PopupMenuItem(
        glyph: isWatchingStream
            ? AppGlyphs.stopScreenShare
            : AppGlyphs.screenShare,
        label: isWatchingStream
            ? l10n.streamStopWatching
            : l10n.streamWatchScreen,
        onPressed: () {
          if (!host.context.mounted) return;
          final controller = host.ref.read(sessionViewProvider.notifier);
          if (isWatchingStream) {
            controller.leaveStream(stream.id);
          } else {
            controller.watchStream(stream);
          }
          if (host.onWatchStream case final onWatchStream?) {
            onWatchStream(stream);
          } else {
            host.ref.read(routerProvider).go(AppRoutes.workspace);
          }
        },
      ),
    if (clientSupportsWebPanel(client))
      PopupMenuItem(
        glyph: AppGlyphs.globe,
        label: l10n.webPanelOpenAction,
        onPressed: connected && !busy
            ? () {
                if (!host.context.mounted) return;
                unawaited(openMemberWebPanel(host.context, host.ref, client));
              }
            : null,
      ),
    PopupMenuItem(
      glyph: AppGlyphs.chat,
      label: l10n.chatDirectAction,
      onPressed: () {
        if (!host.context.mounted) return;
        host.ref
            .read(sessionViewProvider.notifier)
            .selectDirectRecipient(client.uid, clientId: client.id);
        if (host.onDirectChat case final onDirectChat?) {
          onDirectChat();
        } else {
          host.ref.read(routerProvider).go(AppRoutes.workspace);
        }
      },
    ),
    PopupMenuItem(
      glyph: AppGlyphs.poke,
      label: l10n.pokeAction,
      onPressed: () {
        if (!host.context.mounted) return;
        showAppModal<void>(
          host.context,
          title: l10n.pokeTitle(client.nickname),
          builder: (_) => _PokeForm(client: client),
        );
      },
    ),
    if (!client.isServerQuery)
      PopupMenuItem(
        glyph: AppGlyphs.volumeUp,
        label: l10n.memberLocalAudio,
        onPressed: () {
          if (!host.context.mounted) return;
          showMemberLocalAudio(host.context, client);
        },
      ),
    PopupMenuItem(
      glyph: AppGlyphs.permissions,
      label: l10n.memberPermissions,
      onPressed: connected && !busy && canManage
          ? () {
              if (!host.context.mounted) return;
              unawaited(showMemberPermissions(host.context, client));
            }
          : null,
    ),
    ...KickTarget.values.expand((target) {
      if (!connected || busy || !(access?.canKick(target) ?? false)) {
        return const <PopupMenuItem>[];
      }
      final epoch = access?.connectionEpoch;
      if (epoch == null) return const <PopupMenuItem>[];
      final (glyph, label) = switch (target) {
        KickTarget.channel => (AppGlyphs.logout, l10n.kickChannel),
        KickTarget.server => (AppGlyphs.personRemove, l10n.kickServer),
      };
      return [
        PopupMenuItem(
          glyph: glyph,
          label: label,
          danger: true,
          onPressed: () {
            if (!host.context.mounted) return;
            showKickClient(host.context, client, target, epoch);
          },
        ),
      ];
    }),
  ];
}

class _ClientActionsPopupMenu extends ConsumerStatefulWidget {
  const _ClientActionsPopupMenu({
    required this.host,
    required this.hostLifecycle,
    required this.client,
  });

  final _ClientMenuHost host;
  final _HostLifecycle hostLifecycle;
  final ClientView client;

  @override
  ConsumerState<_ClientActionsPopupMenu> createState() =>
      _ClientActionsPopupMenuState();
}

class _ClientActionsPopupMenuState
    extends ConsumerState<_ClientActionsPopupMenu> {
  late final int _openedEpoch;
  late final String? _openedServerId;
  late final int _targetClientId;
  late final String _targetClientUid;
  int? _openedAccessEpoch;
  int? _lastAccessChannelId;
  AccessView? _lastAccess;
  bool _accessEpochMismatch = false;
  bool _closeScheduled = false;

  ClientView? _findTargetClient(SessionView view) {
    for (final peer in view.clients) {
      if (peer.id == _targetClientId &&
          peer.uid == _targetClientUid &&
          peer.id != view.selfClientId) {
        return peer;
      }
    }
    return null;
  }

  bool _isSameConnection(SessionView view) =>
      view.connected &&
      !view.busy &&
      view.connectionEpoch == _openedEpoch &&
      view.activeServerId == _openedServerId;

  bool _shouldStayOpen(SessionView view) =>
      widget.hostLifecycle.isAlive &&
      !_accessEpochMismatch &&
      _isSameConnection(view) &&
      _findTargetClient(view) != null;

  void _onHostDisposed() {
    _clearLastAccess();
    _scheduleClose();
  }

  _PeerMenuGuardState _selectGuardState(SessionView view) => (
    connected: view.connected,
    busy: view.busy,
    connectionEpoch: view.connectionEpoch,
    activeServerId: view.activeServerId,
    selfChannelId: view.selfChannelId,
    targetPresent: _findTargetClient(view) != null,
  );

  void _clearLastAccess() {
    _lastAccess = null;
    _lastAccessChannelId = null;
  }

  void _onAccessChanged(
    AsyncValue<AccessView>? previous,
    AsyncValue<AccessView> next,
  ) {
    final view = ref.read(sessionViewProvider);
    if (!widget.hostLifecycle.isAlive ||
        _accessEpochMismatch ||
        !_isSameConnection(view)) {
      _clearLastAccess();
      _scheduleClose();
      return;
    }
    switch (next) {
      case AsyncData(:final value):
        if (_openedAccessEpoch != null &&
            value.connectionEpoch != _openedAccessEpoch) {
          _accessEpochMismatch = true;
          _clearLastAccess();
          _scheduleClose();
          return;
        }
        _openedAccessEpoch ??= value.connectionEpoch;
        _lastAccess = value;
        _lastAccessChannelId = view.selfChannelId;
      case AsyncError():
        _clearLastAccess();
      case AsyncLoading():
        if (_lastAccessChannelId != view.selfChannelId) {
          _clearLastAccess();
        }
    }
  }

  void _onSessionGuardChanged(_PeerMenuGuardState next) {
    final sameConnection =
        next.connected &&
        !next.busy &&
        next.connectionEpoch == _openedEpoch &&
        next.activeServerId == _openedServerId;
    if (!widget.hostLifecycle.isAlive ||
        _accessEpochMismatch ||
        !sameConnection ||
        !next.targetPresent) {
      _clearLastAccess();
      _scheduleClose();
      return;
    }
    if (next.selfChannelId != _lastAccessChannelId) {
      _clearLastAccess();
    }
  }

  void _scheduleClose() {
    if (_closeScheduled) return;
    _closeScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _closeScheduled = false;
      if (!mounted) return;
      if (_shouldStayOpen(ref.read(sessionViewProvider))) return;
      final route = ModalRoute.of(context);
      if ((route?.isCurrent ?? false) &&
          (Navigator.maybeOf(context)?.mounted ?? false)) {
        Navigator.of(context).pop();
      }
    });
  }

  @override
  void initState() {
    super.initState();
    final initialView = ref.read(sessionViewProvider);
    _openedEpoch = initialView.connectionEpoch;
    _openedServerId = initialView.activeServerId;
    _targetClientId = widget.client.id;
    _targetClientUid = widget.client.uid;

    final initialAccess = ref.read(sessionAccessProvider);
    if (initialAccess case AsyncData(:final value)
        when _isSameConnection(initialView)) {
      _openedAccessEpoch = value.connectionEpoch;
      _lastAccess = value;
      _lastAccessChannelId = initialView.selfChannelId;
    }

    widget.hostLifecycle.addListener(_onHostDisposed);
    ref.listenManual<AsyncValue<AccessView>>(
      sessionAccessProvider,
      _onAccessChanged,
    );
    ref.listenManual<_PeerMenuGuardState>(
      sessionViewProvider.select(_selectGuardState),
      (_, next) => _onSessionGuardChanged(next),
    );

    if (!_shouldStayOpen(initialView)) {
      _scheduleClose();
    }
  }

  @override
  void dispose() {
    widget.hostLifecycle.removeListener(_onHostDisposed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final accessAsync = ref.watch(sessionAccessProvider);
    final viewState = ref.watch(
      sessionViewProvider.select((view) {
        final target = _findTargetClient(view);
        final stream = target == null ? null : view.streamForClient(target.id);
        return (
          sameConnection: _isSameConnection(view),
          busy: view.busy,
          selfChannelId: view.selfChannelId,
          target: target,
          stream: stream,
          isWatchingStream:
              stream != null && view.watchingStreamId == stream.id,
        );
      }),
    );
    final target = viewState.target;
    if (!widget.hostLifecycle.isAlive ||
        _accessEpochMismatch ||
        !viewState.sameConnection ||
        target == null) {
      return const SizedBox.shrink();
    }
    final effectiveAccess = switch (accessAsync) {
      AsyncError() => null,
      AsyncData(:final value)
          when _openedAccessEpoch == null ||
              value.connectionEpoch == _openedAccessEpoch =>
        value,
      AsyncLoading() when _lastAccessChannelId == viewState.selfChannelId =>
        _lastAccess,
      _ => null,
    };
    return PopupMenu(
      items: _buildPeerMenuItems(
        host: widget.host,
        l10n: l10n,
        client: target,
        connected: viewState.sameConnection,
        busy: viewState.busy,
        access: effectiveAccess,
        stream: viewState.stream,
        isWatchingStream: viewState.isWatchingStream,
      ),
    );
  }
}

class _PokeForm extends ConsumerStatefulWidget {
  const _PokeForm({required this.client});
  final ClientView client;
  @override
  ConsumerState<_PokeForm> createState() => _PokeFormState();
}

class _PokeFormState extends ConsumerState<_PokeForm> {
  final _message = TextEditingController();
  bool _busy = false;
  @override
  void dispose() {
    _message.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    if (_busy) return;
    setState(() => _busy = true);
    final sent = await ref
        .read(sessionViewProvider.notifier)
        .pokeClient(
          widget.client.uid,
          _message.text.trim(),
          clientId: widget.client.id,
        );
    if (!mounted) return;
    setState(() => _busy = false);
    if (sent) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          l10n.pokeMessage,
          style: context.texts.bodyMedium?.copyWith(
            fontSize: 13,
            fontWeight: FontWeight.w500,
          ),
        ),
        const SizedBox(height: 6),
        Semantics(
          label: l10n.pokeMessage,
          child: TextField(
            key: const ValueKey('poke-message-field'),
            controller: _message,
            autofocus: true,
            enabled: !_busy,
            decoration: const InputDecoration(),
            onSubmitted: (_) => _send(),
          ),
        ),
        const SizedBox(height: 16),
        ModalActionBar(
          actions: [
            ModalAction(
              key: const ValueKey('poke-cancel'),
              label: l10n.commonCancel,
              onPressed: _busy ? null : () => Navigator.of(context).pop(),
            ),
            ModalAction(
              key: const ValueKey('poke-submit'),
              label: l10n.pokeAction,
              tone: ModalActionTone.primary,
              onPressed: _busy ? null : _send,
            ),
          ],
        ),
      ],
    );
  }
}
