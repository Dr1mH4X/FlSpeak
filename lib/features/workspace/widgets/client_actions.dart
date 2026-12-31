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
    final access = ref.watch(
      sessionAccessProvider.select((value) => value.asData?.value),
    );
    final canManage = access?.canManageMembers ?? false;
    final (:connected, :busy, :stream, :isWatchingStream) = ref.watch(
      sessionViewProvider.select((view) {
        final stream = view.streamForClient(client.id);
        return (
          connected: view.connected,
          busy: view.busy,
          stream: stream,
          isWatchingStream:
              stream != null && view.watchingStreamId == stream.id,
        );
      }),
    );
    final menuItems = [
      if (compactMenuOnTap && onShowDetails != null)
        PopupMenuItem(
          glyph: AppGlyphs.account,
          label: l10n.memberDetails,
          onPressed: onShowDetails,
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
            if (!context.mounted) return;
            final controller = ref.read(sessionViewProvider.notifier);
            if (isWatchingStream) {
              controller.leaveStream(stream.id);
            } else {
              controller.watchStream(stream);
            }
            if (onWatchStream != null) {
              onWatchStream!(stream);
            } else {
              ref.read(routerProvider).go(AppRoutes.workspace);
            }
          },
        ),
      if (clientSupportsWebPanel(client))
        PopupMenuItem(
          glyph: AppGlyphs.globe,
          label: l10n.webPanelOpenAction,
          onPressed: connected && !busy
              ? () => unawaited(openMemberWebPanel(context, ref, client))
              : null,
        ),
      PopupMenuItem(
        glyph: AppGlyphs.chat,
        label: l10n.chatDirectAction,
        onPressed: () {
          ref
              .read(sessionViewProvider.notifier)
              .selectDirectRecipient(client.uid, clientId: client.id);
          if (onDirectChat != null) {
            onDirectChat!();
          } else {
            ref.read(routerProvider).go(AppRoutes.workspace);
          }
        },
      ),
      PopupMenuItem(
        glyph: AppGlyphs.poke,
        label: l10n.pokeAction,
        onPressed: () => showAppModal<void>(
          context,
          title: l10n.pokeTitle(client.nickname),
          builder: (_) => _PokeForm(client: client),
        ),
      ),
      if (!client.isServerQuery)
        PopupMenuItem(
          glyph: AppGlyphs.volumeUp,
          label: l10n.memberLocalAudio,
          onPressed: () {
            if (!context.mounted) return;
            showMemberLocalAudio(context, client);
          },
        ),
      PopupMenuItem(
        glyph: AppGlyphs.permissions,
        label: l10n.memberPermissions,
        onPressed: connected && !busy && canManage
            ? () {
                if (!context.mounted) return;
                unawaited(showMemberPermissions(context, client));
              }
            : null,
      ),
      for (final target in KickTarget.values)
        PopupMenuItem(
          glyph: target == KickTarget.channel
              ? AppGlyphs.logout
              : AppGlyphs.personRemove,
          label: target == KickTarget.channel
              ? l10n.kickChannel
              : l10n.kickServer,
          danger: true,
          onPressed:
              connected &&
                  !busy &&
                  access?.connectionEpoch != null &&
                  (access?.canKick(target) ?? false)
              ? () => showKickClient(
                  context,
                  client,
                  target,
                  access!.connectionEpoch!,
                )
              : null,
        ),
    ];

    if (compactMenuOnTap) {
      final menuEnabled = connected && !busy;
      return PopupAnchor(
        bare: true,
        placement: PopupPlacement.overAnchorStart,
        targetBuilder: (open) => ContextMenuRegion(
          menuItems: menuEnabled ? menuItems : null,
          child: buildTile(menuEnabled ? open : (onShowDetails ?? () {})),
        ),
        popupBuilder: (_) => PopupMenu(items: menuItems),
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
      enabled: connected && !busy,
      moreSemanticLabel: l10n.memberActions(client.nickname),
      items: menuItems,
      builder: (_, _) => details,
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
