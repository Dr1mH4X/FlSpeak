import 'dart:async';

import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart'
    hide
        ButtonStyle,
        FilledButton,
        IconButton,
        InputDecoration,
        OutlinedButton,
        PopupMenuItem,
        Slider,
        Switch,
        TextButton,
        TextField;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models.dart';
import '../../../core/providers.dart';
import '../../../l10n/app_localizations.dart';
import '../../../router.dart';
import '../../../theme/app_theme.dart';
import '../../../widgets/common.dart';
import '../../../widgets/prism.dart';
import '../workspace_state.dart';
import 'member_permissions_dialog.dart';
import 'kick_client_dialog.dart';

class ClientActionsButton extends ConsumerWidget {
  const ClientActionsButton({
    required this.client,
    this.child = const SizedBox.shrink(),
    this.compactMenuOnTap = false,
    this.onShowDetails,
    this.onDirectChat,
    this.onWatchStream,
    super.key,
  });

  final ClientView client;
  final Widget child;
  final bool compactMenuOnTap;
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

    Widget buildTile(VoidCallback? onTap) => Semantics(
      button: true,
      selected: isSelected,
      child: PressSurface(
        fill: isSelected ? scheme.primaryContainer : Colors.transparent,
        shape: AppShape.md,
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
      ),
    );

    if (isSelf || client.uid.isEmpty) {
      if (compactMenuOnTap) {
        return buildTile(client.uid.isNotEmpty ? onShowDetails : null);
      }
      return buildTile(() {
        ref
            .read(selectedMemberProvider.notifier)
            .select(client, serverId: activeServerId);
        ref.read(routerProvider).go(AppRoutes.workspace);
      });
    }
    final l10n = AppLocalizations.of(context);
    final access = ref.watch(
      sessionAccessProvider.select((value) => value.asData?.value),
    );
    final canManage = access?.canManageMembers ?? false;
    final (
      :connected,
      :busy,
      :stream,
      :isWatchingStream,
      :locallyMuted,
      :volumeOffsetPercent,
    ) = ref.watch(
      sessionViewProvider.select((view) {
        final stream = view.streamForClient(client.id);
        return (
          connected: view.connected,
          busy: view.busy,
          stream: stream,
          isWatchingStream:
              stream != null && view.watchingStreamId == stream.id,
          locallyMuted: view.isLocallyMuted(client.uid),
          volumeOffsetPercent: view.memberVolumeOffsetFor(client.uid),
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
      PopupMenuItem(
        glyph: locallyMuted ? AppGlyphs.volumeUp : AppGlyphs.volumeOff,
        label: locallyMuted ? l10n.memberLocalUnmute : l10n.memberLocalMute,
        onPressed: () {
          unawaited(
            ref
                .read(sessionViewProvider.notifier)
                .setMemberAudio(
                  client.uid,
                  volumeOffsetPercent: volumeOffsetPercent,
                  muted: !locallyMuted,
                  persist: true,
                ),
          );
        },
      ),
      if (stream != null)
        PopupMenuItem(
          glyph: isWatchingStream
              ? AppGlyphs.stopScreenShare
              : AppGlyphs.screenShare,
          label: isWatchingStream
              ? l10n.streamStopWatching
              : l10n.streamWatchScreen,
          onPressed: () {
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
      PopupMenuItem(
        glyph: AppGlyphs.permissions,
        label: l10n.memberPermissions,
        onPressed: canManage
            ? () => showMemberPermissions(context, client)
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

    Widget buildCompositePopup() => ConstrainedBox(
      constraints: const BoxConstraints(minWidth: 216, maxWidth: 236),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _MemberLocalVolumeCard(uid: client.uid),
          const SizedBox(height: 8),
          PopupMenu(items: menuItems),
        ],
      ),
    );

    if (compactMenuOnTap) {
      final menuEnabled = connected && !busy;
      return PopupAnchor(
        bare: true,
        placement: PopupPlacement.overAnchorStart,
        targetBuilder: (open) => _MemberContextMenuRegion(
          enabled: menuEnabled,
          popupBuilder: (_) => buildCompositePopup(),
          child: buildTile(menuEnabled ? open : (onShowDetails ?? () {})),
        ),
        popupBuilder: (_) => buildCompositePopup(),
      );
    }

    final details = buildTile(() {
      ref
          .read(selectedMemberProvider.notifier)
          .select(client, serverId: activeServerId);
      ref.read(routerProvider).go(AppRoutes.workspace);
    });

    final menuEnabled = connected && !busy;
    Widget content = details;
    if (context.isCompact) {
      content = Row(
        children: [
          Expanded(child: content),
          PopupAnchor(
            bare: true,
            targetBuilder: (open) => IconButton(
              onPressed: menuEnabled ? open : null,
              iconSize: IconSizes.toolbar,
              style: ButtonStyle.from(
                minimumSize: const Size(Sizes.touch, Sizes.touch),
                maximumSize: const Size(Sizes.touch, Sizes.touch),
                padding: EdgeInsets.zero,
              ),
              icon: Semantics(
                label: l10n.memberActions(client.nickname),
                child: const GlyphIcon(Glyphs.more, size: IconSizes.toolbar),
              ),
            ),
            popupBuilder: (_) => buildCompositePopup(),
          ),
        ],
      );
    }

    return _MemberContextMenuRegion(
      enabled: menuEnabled,
      popupBuilder: (_) => buildCompositePopup(),
      child: content,
    );
  }
}

class _MemberContextMenuRegion extends StatefulWidget {
  const _MemberContextMenuRegion({
    required this.enabled,
    required this.popupBuilder,
    required this.child,
  });

  final bool enabled;
  final WidgetBuilder popupBuilder;
  final Widget child;

  @override
  State<_MemberContextMenuRegion> createState() =>
      _MemberContextMenuRegionState();
}

const _memberTouchDevices = {
  PointerDeviceKind.touch,
  PointerDeviceKind.stylus,
  PointerDeviceKind.invertedStylus,
};

class _MemberContextMenuRegionState extends State<_MemberContextMenuRegion> {
  AnchoredPopupRoute<void>? _menu;

  @override
  void didUpdateWidget(_MemberContextMenuRegion oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled) {
      _closeMenu();
    }
  }

  @override
  void dispose() {
    _closeMenu();
    super.dispose();
  }

  void _closeMenu() {
    final menu = _menu;
    if (menu == null) return;
    _menu = null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (menu.isCurrent) {
        menu.navigator?.pop();
      }
    });
  }

  void _open(Offset globalPosition, {bool avoid = false}) {
    if (!widget.enabled) return;
    final navigator = Navigator.maybeOf(context);
    final navigatorBox = navigator?.context.findRenderObject();
    final box = context.findRenderObject();
    if (navigator == null ||
        navigatorBox is! RenderBox ||
        box is! RenderBox ||
        !box.hasSize) {
      return;
    }
    final point = navigatorBox.globalToLocal(globalPosition);
    final rowRect = MatrixUtils.transformRect(
      box.getTransformTo(navigatorBox),
      Offset.zero & box.size,
    );
    final menu = _menu = AnchoredPopupRoute<void>(
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
      placement: PopupPlacement.belowPoint,
      elevated: ElevatedSurfaceTheme.isIn(context),
      anchorOf: () => point & Size.zero,
      avoid: avoid ? rowRect : null,
      builder: widget.popupBuilder,
    );
    unawaited(
      navigator.push(menu).whenComplete(() {
        if (identical(_menu, menu)) {
          _menu = null;
        }
      }),
    );
  }

  void _openAtRow() {
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return;
    _open(box.localToGlobal(box.size.bottomLeft(Offset.zero)), avoid: true);
  }

  KeyEventResult _handleKey(KeyEvent event) {
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.contextMenu ||
        (key == LogicalKeyboardKey.f10 &&
            HardwareKeyboard.instance.isShiftPressed)) {
      if (event is KeyDownEvent) {
        _openAtRow();
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.enabled;
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: enabled ? (_, event) => _handleKey(event) : null,
      child: RawGestureDetector(
        gestures: {
          if (enabled) ...{
            TapGestureRecognizer:
                GestureRecognizerFactoryWithHandlers<TapGestureRecognizer>(
                  () => TapGestureRecognizer(debugOwner: this),
                  (recognizer) =>
                      recognizer.onSecondaryTapUp = (details) =>
                          _open(details.globalPosition),
                ),
            LongPressGestureRecognizer:
                GestureRecognizerFactoryWithHandlers<
                  LongPressGestureRecognizer
                >(
                  () => LongPressGestureRecognizer(
                    debugOwner: this,
                    supportedDevices: _memberTouchDevices,
                  ),
                  (recognizer) => recognizer.onLongPressStart = (details) {
                    Feedback.forLongPress(context);
                    _open(details.globalPosition, avoid: true);
                  },
                ),
          },
        },
        child: widget.child,
      ),
    );
  }
}

class _MemberLocalVolumeCard extends ConsumerStatefulWidget {
  const _MemberLocalVolumeCard({required this.uid});

  final String uid;

  @override
  ConsumerState<_MemberLocalVolumeCard> createState() =>
      _MemberLocalVolumeCardState();
}

class _MemberLocalVolumeCardState
    extends ConsumerState<_MemberLocalVolumeCard> {
  static const int _minOffset = -100;
  static const int _maxOffset = 100;
  static const int _divisions = _maxOffset - _minOffset;

  int? _draggingOffset;
  bool? _draggingMuted;
  SessionController? _controller;

  @override
  void initState() {
    super.initState();
    _controller = ref.read(sessionViewProvider.notifier);
  }

  @override
  void dispose() {
    if (_draggingOffset case final pendingOffset?) {
      final controller = _controller;
      if (controller != null) {
        unawaited(
          controller.setMemberAudio(
            widget.uid,
            volumeOffsetPercent: pendingOffset,
            muted: _draggingMuted ?? false,
            persist: true,
          ),
        );
      }
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = context.scheme;
    final memberAudio = ref.watch(
      sessionViewProvider.select((view) => view.memberAudioFor(widget.uid)),
    );
    final committedOffset = memberAudio?.volumeOffsetPercent ?? 0;
    final committedMuted = memberAudio?.muted ?? false;
    final effectiveOffset = (_draggingOffset ?? committedOffset).clamp(
      _minOffset,
      _maxOffset,
    );
    final effectiveMuted = _draggingMuted ?? committedMuted;
    final formatted = formatSignedPercent(effectiveOffset);
    const radius = AppCorner.md + 8;

    final content = Surface.transparent(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    l10n.memberLocalVolume,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTextStyle.subheadline
                        .of(context)
                        .copyWith(color: scheme.onSurface),
                  ),
                ),
                if (effectiveOffset != 0) ...[
                  TonalButtonTheme(
                    size: TonalButtonSize.section,
                    child: ElasticPress(
                      child: IconButton(
                        onPressed: () {
                          setState(() {
                            _draggingOffset = null;
                            _draggingMuted = null;
                          });
                          unawaited(
                            ref
                                .read(sessionViewProvider.notifier)
                                .setMemberAudio(
                                  widget.uid,
                                  volumeOffsetPercent: 0,
                                  muted: committedMuted,
                                  persist: true,
                                ),
                          );
                        },
                        icon: Semantics(
                          label: l10n.memberLocalVolumeReset,
                          child: const GlyphIcon(AppGlyphs.reset),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                ],
                Text(
                  formatted,
                  style: AppTextStyle.subheadline
                      .of(context, emphasized: effectiveOffset != 0)
                      .copyWith(
                        color: scheme.onSurfaceVariant,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                ),
              ],
            ),
            MergeSemantics(
              child: Semantics(
                label: l10n.memberLocalVolume,
                child: Slider(
                  min: _minOffset.toDouble(),
                  max: _maxOffset.toDouble(),
                  divisions: _divisions,
                  value: effectiveOffset.toDouble(),
                  label: formatted,
                  onChanged: (value) {
                    final nextOffset = value.round().clamp(
                      _minOffset,
                      _maxOffset,
                    );
                    final nextMuted =
                        effectiveMuted && nextOffset <= _minOffset;
                    setState(() {
                      _draggingOffset = nextOffset;
                      _draggingMuted = nextMuted;
                    });
                    unawaited(
                      ref
                          .read(sessionViewProvider.notifier)
                          .setMemberAudio(
                            widget.uid,
                            volumeOffsetPercent: nextOffset,
                            muted: nextMuted,
                            persist: false,
                          ),
                    );
                  },
                  onChangeEnd: (value) {
                    final nextOffset = value.round().clamp(
                      _minOffset,
                      _maxOffset,
                    );
                    final nextMuted =
                        effectiveMuted && nextOffset <= _minOffset;
                    setState(() {
                      _draggingOffset = null;
                      _draggingMuted = null;
                    });
                    unawaited(
                      ref
                          .read(sessionViewProvider.notifier)
                          .setMemberAudio(
                            widget.uid,
                            volumeOffsetPercent: nextOffset,
                            muted: nextMuted,
                            persist: true,
                          ),
                    );
                  },
                ),
              ),
            ),
          ],
        ),
      ),
    );

    final prismScheme = context.colorScheme;
    if (LiquidGlassScope.of(context)) {
      return LiquidGlass(
        style: LiquidGlassStyle.menu(prismScheme),
        borderRadius: BorderRadius.circular(radius),
        shadows: menuShadows(prismScheme),
        child: content,
      );
    }
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: SurfaceLevel.floatingOf(prismScheme).colorOf(prismScheme),
        shape: AppShape.all(radius),
        shadows: menuShadows(prismScheme),
      ),
      child: content,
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
    if (_busy || _message.text.trim().isEmpty) return;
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
        TextField(
          controller: _message,
          autofocus: true,
          enabled: !_busy,
          decoration: const InputDecoration(),
          onSubmitted: (_) => _send(),
        ),
        const SizedBox(height: 16),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            TextButton(
              onPressed: _busy ? null : () => Navigator.of(context).pop(),
              child: Text(l10n.commonCancel),
            ),
            const SizedBox(width: 8),
            ValueListenableBuilder(
              valueListenable: _message,
              builder: (context, value, _) => FilledButton(
                onPressed: _busy || value.text.trim().isEmpty ? null : _send,
                child: Text(l10n.pokeAction),
              ),
            ),
          ],
        ),
      ],
    );
  }
}
