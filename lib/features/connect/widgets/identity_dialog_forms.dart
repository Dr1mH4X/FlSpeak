part of 'identity_dialog.dart';

extension _IdentityDialogFormBuilders on _MultiIdentityDialogContentState {
  Widget _buildCreateView(BuildContext context, AppLocalizations l10n) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Semantics(
            header: true,
            child: Text(l10n.identityCreate, style: context.texts.titleMedium),
          ),
        ),
        _IdentityNicknameFormFields(
          fieldKey: const ValueKey('identity-create-nickname-field'),
          switchKey: const ValueKey('identity-create-set-active'),
          controller: _createController,
          focusNode: _createFocus,
          errorText: _createError,
          setActive: _createSetActive,
          enabled: !_busy,
          onTextChanged: (_) {
            if (_createError != null) {
              _updateState(() => _createError = null);
            }
          },
          onSetActiveChanged: (value) =>
              _updateState(() => _createSetActive = value),
          onSubmitted: _submitCreate,
        ),
        const SizedBox(height: 20),
        ModalActionBar(
          actions: [
            ModalAction(
              key: const ValueKey('identity-create-cancel'),
              label: l10n.commonCancel,
              onPressed: _busy ? null : _returnToList,
            ),
            ModalAction(
              key: const ValueKey('identity-create-submit'),
              label: l10n.identityCreateAction,
              tone: ModalActionTone.primary,
              onPressed: _busy ? null : _submitCreate,
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildImportPreviewView(
    BuildContext context,
    AppLocalizations l10n,
    _IdentityDialogViewData view,
  ) {
    final scheme = context.scheme;
    final preview = _importPreview;
    if (preview == null) {
      return _buildListView(context, l10n, view);
    }
    final duplicateId = preview.duplicateIdentityId;
    final duplicateExisting = duplicateId == null
        ? null
        : view.identityById(duplicateId);
    final duplicateName = duplicateExisting != null
        ? normalizeDisplayNickname(duplicateExisting.nickname)
        : (duplicateId ?? '');

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Semantics(
            header: true,
            child: Text(
              l10n.identityImportTitle,
              style: context.texts.titleMedium,
            ),
          ),
        ),
        SurfaceCard(
          shape: AppShape.xl,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Text(
                      l10n.identitySecurityLevel,
                      style: context.texts.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    const Spacer(),
                    Text(
                      '${preview.securityLevel}',
                      style: context.texts.bodySmall?.copyWith(
                        fontWeight: FontWeight.w500,
                        fontFeatures: tabularFigures,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                _ReadOnlyUidRow(
                  label: l10n.identityTs3Uid,
                  value: preview.sha1Uid,
                ),
                const SizedBox(height: 8),
                _ReadOnlyUidRow(
                  label: l10n.identityTs6Uid,
                  value: preview.sha256Uid,
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        if (duplicateId != null) ...[
          Surface(
            key: const ValueKey('identity-import-duplicate-banner'),
            color: scheme.errorContainer,
            shape: AppShape.all(12),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: Row(
                children: [
                  ExcludeSemantics(
                    child: GlyphIcon(
                      AppGlyphs.info,
                      size: IconSizes.medium,
                      color: scheme.onErrorContainer,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      l10n.identityImportDuplicate(duplicateName),
                      style: context.texts.bodyMedium?.copyWith(
                        color: scheme.onErrorContainer,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 20),
          ModalActionBar(
            actions: [
              ModalAction(
                key: const ValueKey('identity-import-cancel'),
                label: l10n.commonCancel,
                onPressed: _busy
                    ? null
                    : () => _returnToList(clearImport: true),
              ),
              ModalAction(
                key: const ValueKey('identity-import-switch-existing'),
                label: l10n.identityImportSwitchExisting,
                tone: ModalActionTone.primary,
                onPressed:
                    (!_busy &&
                        !view.identityStoreLocked &&
                        duplicateExisting != null &&
                        !duplicateExisting.corrupted)
                    ? () => _switchToExistingDuplicate(duplicateExisting.id)
                    : null,
              ),
            ],
          ),
        ] else ...[
          _IdentityNicknameFormFields(
            fieldKey: const ValueKey('identity-import-nickname-field'),
            switchKey: const ValueKey('identity-import-set-active'),
            controller: _importController,
            focusNode: _importFocus,
            errorText: _importError,
            setActive: _importSetActive,
            enabled: !_busy,
            onTextChanged: (_) {
              if (_importError != null) {
                _updateState(() => _importError = null);
              }
            },
            onSetActiveChanged: (value) =>
                _updateState(() => _importSetActive = value),
            onSubmitted: _submitImport,
          ),
          const SizedBox(height: 20),
          ModalActionBar(
            actions: [
              ModalAction(
                key: const ValueKey('identity-import-cancel'),
                label: l10n.commonCancel,
                onPressed: _busy
                    ? null
                    : () => _returnToList(clearImport: true),
              ),
              ModalAction(
                key: const ValueKey('identity-import-submit'),
                label: l10n.identityImportAction,
                tone: ModalActionTone.primary,
                onPressed: _busy ? null : _submitImport,
              ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _buildDeleteConfirmView(
    BuildContext context,
    AppLocalizations l10n,
    _IdentityDialogViewData view,
  ) {
    final target = _deleteTarget;
    if (target == null) {
      return _buildListView(context, l10n, view);
    }
    final scheme = context.scheme;
    final displayName = normalizeDisplayNickname(target.nickname);
    final boundCount = view.boundServerCountForIdentity(target.id);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Semantics(
            header: true,
            child: Text(
              l10n.identityDeleteTitle(displayName),
              style: context.texts.titleMedium,
            ),
          ),
        ),
        Text(
          boundCount > 0
              ? l10n.identityDeleteBodyWithServers(boundCount)
              : l10n.identityDeleteBody,
          style: context.texts.bodyMedium?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 20),
        ModalActionBar(
          actions: [
            ModalAction(
              key: const ValueKey('identity-delete-cancel'),
              label: l10n.commonCancel,
              onPressed: _busy ? null : _returnToList,
            ),
            ModalAction(
              key: const ValueKey('identity-delete-confirm'),
              label: l10n.identityDeleteConfirm,
              tone: ModalActionTone.destructive,
              onPressed: _busy ? null : _confirmDelete,
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildAvatarView(
    BuildContext context,
    AppLocalizations l10n,
    _IdentityDialogViewData view,
  ) {
    final uid = _avatarUid;
    final nickname = _avatarNickname;
    if (uid == null || nickname == null) {
      return _buildListView(context, l10n, view);
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Semantics(
            header: true,
            child: Text(l10n.avatarTitle, style: context.texts.titleMedium),
          ),
        ),
        AvatarEditor(
          uid: uid,
          nickname: nickname,
          onDone: () {
            if (mounted) {
              _returnToList();
            }
          },
        ),
      ],
    );
  }
}

/// 新建与导入子视图共用的昵称输入框及「设为激活身份」开关区块，复用 `PrismRootScope` 统一样式。
class _IdentityNicknameFormFields extends StatelessWidget {
  const _IdentityNicknameFormFields({
    required this.fieldKey,
    required this.switchKey,
    required this.controller,
    required this.focusNode,
    required this.setActive,
    required this.enabled,
    required this.onTextChanged,
    required this.onSetActiveChanged,
    required this.onSubmitted,
    this.errorText,
  });

  final Key fieldKey;
  final Key switchKey;
  final TextEditingController controller;
  final FocusNode focusNode;
  final String? errorText;
  final bool setActive;
  final bool enabled;
  final ValueChanged<String> onTextChanged;
  final ValueChanged<bool> onSetActiveChanged;
  final VoidCallback onSubmitted;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final labelStyle = context.texts.bodyMedium?.copyWith(
      fontSize: 13,
      fontWeight: FontWeight.w500,
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(l10n.connectNicknameLabel, style: labelStyle),
        const SizedBox(height: 6),
        Semantics(
          label: l10n.connectNicknameLabel,
          child: TextField(
            key: fieldKey,
            controller: controller,
            focusNode: focusNode,
            autofocus: true,
            enabled: enabled,
            autocorrect: false,
            textInputAction: TextInputAction.done,
            onTapOutside: (_) => FocusManager.instance.primaryFocus?.unfocus(),
            onChanged: onTextChanged,
            onSubmitted: (_) => onSubmitted(),
            decoration: InputDecoration(
              hintText: SessionPreferences.fallbackNickname,
              errorText: errorText,
            ),
          ),
        ),
        const SizedBox(height: 16),
        Row(
          children: [
            Expanded(
              child: ExcludeSemantics(
                child: Text(
                  l10n.identitySetAsActive,
                  style: context.texts.bodyMedium,
                ),
              ),
            ),
            const SizedBox(width: 12),
            Switch(
              key: switchKey,
              semanticLabel: l10n.identitySetAsActive,
              value: setActive,
              onChanged: enabled ? onSetActiveChanged : null,
            ),
          ],
        ),
      ],
    );
  }
}

class _IdentityDialogContent extends ConsumerStatefulWidget {
  const _IdentityDialogContent({
    required this.nickname,
    this.onRename,
    this.onCommitRename,
    this.startEditing = false,
    this.avatarUid,
    this.avatarBytes,
  });

  final String nickname;
  final ValueChanged<String>? onRename;
  final Future<bool> Function(String)? onCommitRename;
  final bool startEditing;
  final String? avatarUid;
  final Uint8List? avatarBytes;

  @override
  ConsumerState<_IdentityDialogContent> createState() =>
      _IdentityDialogContentState();
}

class _IdentityDialogContentState
    extends ConsumerState<_IdentityDialogContent> {
  late final TextEditingController _draft = TextEditingController();
  late final FocusNode _nicknameFocus = FocusNode();
  late String _nickname = normalizeDisplayNickname(widget.nickname);
  bool _editing = false;
  bool _editingAvatar = false;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    if (widget.startEditing) {
      _editing = true;
      _draft.text = _nickname;
      _draft.selection = TextSelection(
        baseOffset: 0,
        extentOffset: _draft.text.length,
      );
    }
  }

  @override
  void didUpdateWidget(covariant _IdentityDialogContent oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.nickname != widget.nickname && !_editing) {
      _nickname = normalizeDisplayNickname(widget.nickname);
    }
  }

  @override
  void dispose() {
    _draft.dispose();
    _nicknameFocus.dispose();
    super.dispose();
  }

  void _startEditing() {
    setState(() {
      _editing = true;
      _draft.text = _nickname;
      _draft.selection = TextSelection(
        baseOffset: 0,
        extentOffset: _draft.text.length,
      );
    });
  }

  void _cancelEditing() {
    if (_busy) return;
    setState(() {
      _editing = false;
    });
  }

  Future<bool> commitIfEditing() async {
    if (_editing) {
      return _commit();
    }
    return true;
  }

  Future<bool> _commit() async {
    if (_busy) return false;
    final value = _draft.text;
    final error = _validateOptionalNickname(
      value,
      AppLocalizations.of(context),
    );
    if (error != null) {
      ref.read(noticeCenterProvider.notifier).show(error);
      return false;
    }
    final onCommit = widget.onCommitRename;
    if (onCommit != null) {
      setState(() => _busy = true);
      final ok = await onCommit(value);
      if (!mounted) return ok;
      setState(() {
        _busy = false;
        if (ok) {
          _nickname = normalizeDisplayNickname(value);
          _editing = false;
        }
      });
      return ok;
    }
    widget.onRename!(value);
    setState(() {
      _nickname = normalizeDisplayNickname(value);
      _editing = false;
    });
    return true;
  }

  Widget _avatar({
    required AppLocalizations l10n,
    required String labelNickname,
  }) {
    final uid = widget.avatarUid;
    if (uid == null) {
      return Consumer(
        builder: (context, ref, _) => AnimatedInkWell(
          key: const ValueKey('identity-avatar'),
          customBorder: AppShape.circle,
          onTap: () => ref
              .read(noticeCenterProvider.notifier)
              .show(l10n.avatarRequiresConnection, tone: NoticeTone.info),
          child: Semantics(
            label: l10n.avatarManage,
            child: IdentityAvatar(
              nickname: labelNickname,
              size: 36,
              image: widget.avatarBytes,
            ),
          ),
        ),
      );
    }
    return Consumer(
      builder: (context, ref, _) {
        final avatar = ref.watch(memberAvatarProvider(uid));
        final bytes = avatar is AsyncData<Uint8List?>
            ? avatar.value
            : widget.avatarBytes;
        return AnimatedInkWell(
          key: const ValueKey('identity-avatar'),
          customBorder: AppShape.circle,
          onTap: () => setState(() => _editingAvatar = true),
          child: Semantics(
            label: l10n.avatarManage,
            child: IdentityAvatar(
              nickname: labelNickname,
              size: 36,
              image: bytes,
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final avatarUid = widget.avatarUid;
    if (_editingAvatar && avatarUid != null) {
      final avatarNickname = _editing && _draft.text.trim().isNotEmpty
          ? _draft.text.trim()
          : _nickname;
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Semantics(
              header: true,
              child: Text(l10n.avatarTitle, style: context.texts.titleMedium),
            ),
          ),
          AvatarEditor(
            uid: avatarUid,
            nickname: avatarNickname,
            onDone: () {
              if (mounted) {
                setState(() => _editingAvatar = false);
              }
            },
          ),
        ],
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListenableBuilder(
          listenable: _nicknameFocus,
          builder: (context, child) {
            final scheme = context.scheme;
            final showFocusedBorder = _editing && _nicknameFocus.hasFocus;
            return DecoratedBox(
              decoration: ShapeDecoration(
                color: surfaceColorFor(
                  context.raisedSurfaceLevel,
                  context.prismScheme,
                ),
                shape: AppShape.xl.copyWith(
                  side: showFocusedBorder
                      ? BorderSide(color: scheme.primary, width: 2)
                      : BorderSide.none,
                ),
              ),
              child: Padding(padding: const EdgeInsets.all(8), child: child),
            );
          },
          child: AnimatedSwitcher(
            duration: Motion.effectsFast,
            switchInCurve: Motion.effectsFastCurve,
            switchOutCurve: Motion.effectsFastCurve.flipped,
            child: _editing
                ? KeyedSubtree(
                    key: const ValueKey('identity-editor'),
                    child: _InlineNicknameEditorRow(
                      avatar: _avatar(
                        l10n: l10n,
                        labelNickname: _draft.text.trim().isEmpty
                            ? _nickname
                            : _draft.text.trim(),
                      ),
                      controller: _draft,
                      focusNode: _nicknameFocus,
                      busy: _busy,
                      onChanged: () => setState(() {}),
                      onSave: _commit,
                      onCancel: _cancelEditing,
                    ),
                  )
                : KeyedSubtree(
                    key: const ValueKey('identity-row'),
                    child: _buildRow(context, l10n),
                  ),
          ),
        ),
        const SizedBox(height: 20),
        ModalActionBar(
          actions: [
            ModalAction(
              key: const ValueKey('identity-dialog-done'),
              label: l10n.commonDone,
              tone: ModalActionTone.primary,
              onPressed: _busy
                  ? null
                  : () async {
                      final ok = await commitIfEditing();
                      if (ok && context.mounted) {
                        Navigator.of(context).pop();
                      }
                    },
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildRow(BuildContext context, AppLocalizations l10n) {
    final scheme = context.scheme;
    return Row(
      children: [
        _avatar(l10n: l10n, labelNickname: _nickname),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            _nickname,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: context.texts.bodyLarge?.copyWith(
              fontSize: 14,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
        const SizedBox(width: 8),
        const SelectionBadge(size: 20),
        const SizedBox(width: 4),
        IconButton(
          key: const ValueKey('identity-edit'),
          semanticLabel: l10n.identityRename,
          onPressed: _startEditing,
          iconSize: IconSizes.small,
          style: ButtonStyle.from(
            foregroundColor: scheme.onSurfaceVariant,
            minimumSize: const Size(Sizes.touch, Sizes.touch),
            maximumSize: const Size(Sizes.touch, Sizes.touch),
            padding: EdgeInsets.zero,
          ),
          icon: const GlyphIcon(AppGlyphs.edit, size: IconSizes.small),
        ),
      ],
    );
  }
}
