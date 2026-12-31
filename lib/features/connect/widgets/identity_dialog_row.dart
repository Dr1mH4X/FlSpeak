part of 'identity_dialog.dart';

const double _renameOuterInset = 6.0;
const double _rowSelectHorizontalInset = 12.0;
const double _detailsOuterInset = 12.0;
const double _detailsInnerPadding = 8.0;

extension _IdentityDialogRowBuilders on _MultiIdentityDialogContentState {
  Widget _buildIdentityRow(
    BuildContext context,
    AppLocalizations l10n,
    _IdentityDialogViewData view,
    IdentityView identity, {
    required bool singleIdentity,
  }) {
    final scheme = context.scheme;
    final isEditing = _editingIdentityId == identity.id;
    final isActive = view.activeIdentity?.id == identity.id;
    final isSessionActive =
        view.connected || view.connecting || view.reconnecting;
    final isConnectedIdentity =
        view.connected && view.connectedIdentityId == identity.id;
    final isInUse = isSessionActive && view.connectedIdentityId == identity.id;
    final isUpgrading =
        view.identityUpgradeTarget != null &&
        view.identityUpgradeIdentityId == identity.id;
    final isExpanded = _expandedIdentityIds.contains(identity.id);
    final locked = view.identityStoreLocked;
    final rowInteractive = !locked && !_busy;
    final canDeleteNow = !isInUse && !isUpgrading;
    final displayName = normalizeDisplayNickname(identity.nickname);

    final selfUid = view.selfUid;
    final canEditAvatar = isConnectedIdentity && selfUid.isNotEmpty;

    final avatar = _IdentityRowAvatar(
      identityId: identity.id,
      nickname: isEditing && _renameController.text.trim().isNotEmpty
          ? _renameController.text.trim()
          : displayName,
      isActive: isActive,
      connectedSelfUid: canEditAvatar ? selfUid : null,
      onTap: canEditAvatar
          ? () => _openAvatarEditor(selfUid, displayName)
          : () => ref
                .read(noticeCenterProvider.notifier)
                .show(l10n.avatarRequiresConnection, tone: NoticeTone.info),
    );

    if (isEditing) {
      final renameCorner = Radii.inner(AppCorner.listGroup, _renameOuterInset);
      return Padding(
        key: ValueKey('identity-item-${identity.id}'),
        padding: const EdgeInsets.all(_renameOuterInset),
        child: ListenableBuilder(
          listenable: _renameFocus,
          builder: (context, child) => DecoratedBox(
            decoration: ShapeDecoration(
              color:
                  InputDecorationTheme.of(context).fillColor ??
                  inputFieldFillColor(context.prismScheme),
              shape: AppShape.all(renameCorner).copyWith(
                side: _renameFocus.hasFocus
                    ? BorderSide(color: scheme.primary, width: 2)
                    : BorderSide.none,
              ),
            ),
            child: Padding(
              padding: const EdgeInsetsDirectional.only(start: 6),
              child: child,
            ),
          ),
          child: _InlineNicknameEditorRow(
            avatar: avatar,
            controller: _renameController,
            focusNode: _renameFocus,
            busy: _busy,
            onChanged: () => _updateState(() {}),
            onSave: _commitRename,
            onCancel: _cancelRename,
          ),
        ),
      );
    }

    final radioSemanticLabel = identity.corrupted
        ? '$displayName, ${l10n.errorIdentityCorrupted}'
        : displayName;
    final useMacOsReadOnly =
        !rowInteractive && defaultTargetPlatform == TargetPlatform.macOS;

    void handleRowTap() {
      if (identity.corrupted) {
        ref
            .read(noticeCenterProvider.notifier)
            .show(l10n.errorIdentityCorrupted, tone: NoticeTone.error);
        return;
      }
      if (!isActive) {
        unawaited(_selectActiveIdentity(identity));
      }
    }

    final selectShape = AppShape.all(
      Radii.inner(AppCorner.listGroup, _rowSelectHorizontalInset),
    );
    final rowActions = <PopupMenuItem>[
      if (!locked)
        PopupMenuItem(
          glyph: AppGlyphs.edit,
          label: l10n.identityRename,
          onPressed: () => _startRename(identity),
        ),
      PopupMenuItem(
        glyph: AppGlyphs.info,
        label: isExpanded ? l10n.identityDetailsHide : l10n.identityDetailsShow,
        onPressed: () => _toggleDetails(identity.id),
      ),
      if (!locked && !singleIdentity)
        PopupMenuItem(
          glyph: AppGlyphs.delete,
          label: l10n.identityDelete,
          danger: canDeleteNow,
          section: const PopupMenuSection(),
          onPressed: canDeleteNow
              ? () => _openDeleteConfirm(identity)
              : () => _notifyCannotDelete(
                  isUpgrading
                      ? l10n.errorIdentityUpgrading
                      : l10n.errorIdentityInUse,
                ),
        ),
    ];

    return Column(
      key: ValueKey('identity-item-${identity.id}'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            _rowSelectHorizontalInset,
            6,
            4,
            6,
          ),
          child: Row(
            children: [
              avatar,
              const SizedBox(width: 8),
              Expanded(
                child: Semantics(
                  container: true,
                  inMutuallyExclusiveGroup: true,
                  checked: isActive,
                  selected: isActive,
                  enabled: useMacOsReadOnly ? null : rowInteractive,
                  readOnly: useMacOsReadOnly ? true : null,
                  label: radioSemanticLabel,
                  onTap: rowInteractive ? handleRowTap : null,
                  child: ExcludeSemantics(
                    child: PressSurface(
                      key: ValueKey('identity-select-${identity.id}'),
                      fill: Colors.transparent,
                      shape: selectShape,
                      look: PressLook.tint,
                      selected: isActive,
                      minimum: const BoxConstraints(minHeight: Sizes.touch),
                      onPressed: rowInteractive ? handleRowTap : null,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 6,
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                displayName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: context.texts.bodyLarge?.copyWith(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w500,
                                  color: identity.corrupted
                                      ? scheme.onSurfaceVariant
                                      : null,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            SizedBox.square(
                              dimension: 20,
                              child: isActive
                                  ? const SelectionBadge(size: 20)
                                  : null,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              PopupAnchor(
                bare: true,
                targetBuilder: (open) => IconButton(
                  key: ValueKey('identity-actions-${identity.id}'),
                  semanticLabel: l10n.identityActions(displayName),
                  onPressed: _busy ? null : open,
                  iconSize: IconSizes.toolbar,
                  style: ButtonStyle.from(
                    foregroundColor: scheme.onSurfaceVariant,
                    minimumSize: const Size(Sizes.touch, Sizes.touch),
                    maximumSize: const Size(Sizes.touch, Sizes.touch),
                    padding: EdgeInsets.zero,
                  ),
                  icon: const GlyphIcon(Glyphs.more, size: IconSizes.toolbar),
                ),
                popupBuilder: (_) => PopupMenu(items: rowActions),
              ),
            ],
          ),
        ),
        if (isExpanded) _buildIdentityDetails(context, l10n, identity),
      ],
    );
  }

  Widget _buildIdentityDetails(
    BuildContext context,
    AppLocalizations l10n,
    IdentityView identity,
  ) {
    final scheme = context.scheme;
    final detailsCorner = Radii.inner(AppCorner.listGroup, _detailsOuterInset);
    final uidRowCorner = Radii.inner(detailsCorner, _detailsInnerPadding);
    final panelLevel = context.surfaceLevel == SurfaceLevel.inset
        ? SurfaceLevel.block
        : context.raisedSurfaceLevel;
    return Padding(
      key: ValueKey('identity-details-${identity.id}'),
      padding: const EdgeInsets.fromLTRB(
        _detailsOuterInset,
        0,
        _detailsOuterInset,
        _detailsOuterInset,
      ),
      child: DecoratedBox(
        decoration: ShapeDecoration(
          color: surfaceColorFor(panelLevel, context.prismScheme),
          shape: AppShape.all(detailsCorner),
        ),
        child: Padding(
          padding: const EdgeInsets.all(_detailsInnerPadding),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (identity.corrupted)
                Padding(
                  padding: const EdgeInsets.all(4),
                  child: Text(
                    l10n.errorIdentityCorrupted,
                    style: context.texts.bodySmall?.copyWith(
                      color: scheme.error,
                    ),
                  ),
                )
              else ...[
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  child: Row(
                    children: [
                      Text(
                        l10n.identitySecurityLevel,
                        style: context.texts.labelSmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      const Spacer(),
                      Text(
                        '${identity.securityLevel}',
                        style: context.texts.bodySmall?.copyWith(
                          fontWeight: FontWeight.w500,
                          fontFeatures: tabularFigures,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 6),
                _CopyableUidRow(
                  key: ValueKey('identity-copy-sha1-${identity.id}'),
                  label: l10n.identityTs3Uid,
                  value: identity.sha1Uid,
                  copyLabel: l10n.commonCopy,
                  cornerRadius: uidRowCorner,
                  onCopy: () => unawaited(_copyUid(identity.sha1Uid)),
                ),
                const SizedBox(height: 4),
                _CopyableUidRow(
                  key: ValueKey('identity-copy-sha256-${identity.id}'),
                  label: l10n.identityTs6Uid,
                  value: identity.sha256Uid,
                  copyLabel: l10n.commonCopy,
                  cornerRadius: uidRowCorner,
                  onCopy: () => unawaited(_copyUid(identity.sha256Uid)),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// 多身份行内编辑与单身份弹窗共用的内联昵称输入行。
class _InlineNicknameEditorRow extends StatelessWidget {
  const _InlineNicknameEditorRow({
    required this.avatar,
    required this.controller,
    required this.focusNode,
    required this.busy,
    required this.onChanged,
    required this.onSave,
    required this.onCancel,
  });

  final Widget avatar;
  final TextEditingController controller;
  final FocusNode focusNode;
  final bool busy;
  final VoidCallback onChanged;
  final VoidCallback onSave;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = context.scheme;
    return Row(
      children: [
        avatar,
        const SizedBox(width: 8),
        Expanded(
          child: Semantics(
            label: l10n.connectNicknameLabel,
            child: TextField(
              key: const ValueKey('identity-nickname-field'),
              controller: controller,
              focusNode: focusNode,
              autofocus: true,
              enabled: !busy,
              autocorrect: false,
              textAlignVertical: TextAlignVertical.center,
              textInputAction: TextInputAction.done,
              onTapOutside: (_) =>
                  FocusManager.instance.primaryFocus?.unfocus(),
              style: context.texts.bodyLarge?.copyWith(fontSize: 14),
              onChanged: (_) => onChanged(),
              onSubmitted: (_) => onSave(),
              decoration: InputDecoration(
                hintText: l10n.connectNicknameLabel,
                filled: false,
                hoverColor: Colors.transparent,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 6,
                  vertical: 6,
                ),
                border: const NoInputBorder(),
                enabledBorder: const NoInputBorder(),
                focusedBorder: const NoInputBorder(),
                disabledBorder: const NoInputBorder(),
                errorBorder: const NoInputBorder(),
                focusedErrorBorder: const NoInputBorder(),
              ),
            ),
          ),
        ),
        IconButton(
          key: const ValueKey('identity-save'),
          semanticLabel: l10n.identitySave,
          onPressed: busy ? null : onSave,
          iconSize: IconSizes.small,
          style: ButtonStyle.from(
            foregroundColor: scheme.primary,
            minimumSize: const Size(Sizes.touch, Sizes.touch),
            maximumSize: const Size(Sizes.touch, Sizes.touch),
            padding: EdgeInsets.zero,
          ),
          icon: const GlyphIcon(Glyphs.check, size: IconSizes.small),
        ),
        IconButton(
          key: const ValueKey('identity-cancel'),
          semanticLabel: l10n.identityCancel,
          onPressed: busy ? null : onCancel,
          iconSize: IconSizes.small,
          style: ButtonStyle.from(
            foregroundColor: scheme.onSurfaceVariant,
            minimumSize: const Size(Sizes.touch, Sizes.touch),
            maximumSize: const Size(Sizes.touch, Sizes.touch),
            padding: EdgeInsets.zero,
          ),
          icon: const GlyphIcon(Glyphs.close, size: IconSizes.small),
        ),
      ],
    );
  }
}

class _IdentityRowAvatar extends ConsumerWidget {
  const _IdentityRowAvatar({
    required this.identityId,
    required this.nickname,
    required this.isActive,
    required this.connectedSelfUid,
    required this.onTap,
  });

  final String identityId;
  final String nickname;
  final bool isActive;
  final String? connectedSelfUid;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    Uint8List? bytes;
    if (connectedSelfUid != null) {
      final live = ref.watch(memberAvatarProvider(connectedSelfUid!));
      if (live is AsyncData<Uint8List?>) {
        bytes = live.value;
      } else {
        bytes = ref
            .watch(identityAvatarSnapshotProvider(identityId))
            .asData
            ?.value;
      }
    } else if (isActive) {
      bytes = ref.watch(identityAvatarProvider);
    } else {
      bytes = ref
          .watch(identityAvatarSnapshotProvider(identityId))
          .asData
          ?.value;
    }

    Widget button = AnimatedInkWell(
      key: ValueKey('identity-avatar-$identityId'),
      customBorder: AppShape.circle,
      onTap: onTap,
      child: Semantics(
        label: l10n.avatarManage,
        child: IdentityAvatar(nickname: nickname, size: 36, image: bytes),
      ),
    );
    if (isActive) {
      button = KeyedSubtree(
        key: const ValueKey('identity-avatar'),
        child: button,
      );
    }
    return button;
  }
}

class _CopyableUidRow extends StatelessWidget {
  const _CopyableUidRow({
    super.key,
    required this.label,
    required this.value,
    required this.copyLabel,
    required this.cornerRadius,
    required this.onCopy,
  });

  final String label;
  final String value;
  final String copyLabel;
  final double cornerRadius;
  final VoidCallback onCopy;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    return PressSurface(
      fill: Colors.transparent,
      shape: AppShape.all(cornerRadius),
      look: PressLook.tint,
      onPressed: value.isEmpty ? null : onCopy,
      child: Semantics(
        label: '$copyLabel $label',
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ExcludeSemantics(
                      child: Text(
                        label,
                        style: context.texts.labelSmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      value,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.texts.bodySmall?.copyWith(
                        fontFamily: 'monospace',
                        fontFamilyFallback: const [
                          'SF Mono',
                          'Menlo',
                          'Consolas',
                          'Roboto Mono',
                          'monospace',
                        ],
                        letterSpacing: 0.2,
                        fontFeatures: tabularFigures,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              ExcludeSemantics(
                child: GlyphIcon(
                  Glyphs.copy,
                  size: IconSizes.state,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ReadOnlyUidRow extends StatelessWidget {
  const _ReadOnlyUidRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: context.texts.labelSmall?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          value,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: context.texts.bodySmall?.copyWith(
            fontFamily: 'monospace',
            fontFamilyFallback: const [
              'SF Mono',
              'Menlo',
              'Consolas',
              'Roboto Mono',
              'monospace',
            ],
            letterSpacing: 0.2,
            fontFeatures: tabularFigures,
          ),
        ),
      ],
    );
  }
}
