import 'dart:async';

import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart'
    hide
        ButtonStyle,
        FilledButton,
        IconButton,
        InputBorder,
        InputDecoration,
        InputDecorationTheme,
        OutlinedButton,
        PopupMenuItem,
        Switch,
        TextButton,
        TextField;

import '../../../core/identity/avatars.dart';
import '../../../core/identity/identity.dart';
import '../../../core/models.dart';
import '../../../core/notices.dart';
import '../../../core/preferences.dart';
import '../../../core/providers.dart';
import '../../../l10n/app_localizations.dart';
import '../../../theme/app_motion.dart';
import '../../../theme/app_theme.dart';
import '../../../widgets/avatar_dialog.dart';
import '../../../widgets/common.dart';
import '../../../widgets/monogram.dart';
import '../../../widgets/prism.dart' hide Divider;

part 'identity_dialog_row.dart';
part 'identity_dialog_forms.dart';

/// 本地身份库锁定时展示的只读警告横幅：提示身份文件不可读、已保留原文件以防数据丢失。
class IdentityStoreLockedBanner extends StatelessWidget {
  const IdentityStoreLockedBanner({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = context.scheme;
    return Surface(
      color: scheme.errorContainer,
      shape: AppShape.all(12),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(
          children: [
            ExcludeSemantics(
              child: Icon(
                Icons.lock_outline_rounded,
                size: IconSizes.medium,
                color: scheme.onErrorContainer,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l10n.identityStoreLockedBanner,
                    style: context.texts.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                      color: scheme.onErrorContainer,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    l10n.identityStoreLockedHint,
                    style: context.texts.bodySmall?.copyWith(
                      color: scheme.onErrorContainer,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 使用当前会话与偏好打开身份管理弹窗：
/// - 多身份列表已加载（或身份库锁定）时进入完整多身份管理视图；
/// - 无多身份数据时保留旧单身份兼容路径。
Future<void> showCurrentIdentityDialog(
  BuildContext context,
  WidgetRef ref, {
  bool startEditing = false,
  String? initialEditIdentityId,
}) {
  final view = ref.read(sessionViewProvider);
  if (view.identities.isNotEmpty || view.identityStoreLocked) {
    final editTargetId =
        initialEditIdentityId ??
        (startEditing
            ? (view.connected
                  ? (view.connectedIdentityId ?? view.activeIdentityId)
                  : view.activeIdentityId)
            : null);
    return showAppModal<void>(
      context,
      title: AppLocalizations.of(context).identityTitle,
      builder: (_) =>
          _MultiIdentityDialogContent(initialEditIdentityId: editTargetId),
    );
  }
  final self = view.selfClient;
  return showIdentityDialog(
    context,
    nickname: ref.read(activeIdentityProvider).nickname,
    onCommitRename: (value) =>
        ref.read(sessionViewProvider.notifier).updateNickname(value),
    startEditing: startEditing,
    avatarUid: view.connected && self != null && self.uid.isNotEmpty
        ? self.uid
        : null,
    avatarBytes: ref.read(identityAvatarProvider),
  );
}

/// 单身份兼容入口：点铅笔就地编辑，回车或勾保存，避免再套一层对话框。
Future<void> showIdentityDialog(
  BuildContext context, {
  required String nickname,
  ValueChanged<String>? onRename,
  Future<bool> Function(String)? onCommitRename,
  bool startEditing = false,
  String? avatarUid,
  Uint8List? avatarBytes,
}) {
  assert(
    onRename != null || onCommitRename != null,
    'Either onRename or onCommitRename must be provided',
  );
  return showAppModal<void>(
    context,
    title: AppLocalizations.of(context).identityTitle,
    builder: (context) => _IdentityDialogContent(
      nickname: nickname,
      onRename: onRename,
      onCommitRename: onCommitRename,
      startEditing: startEditing,
      avatarUid: avatarUid,
      avatarBytes: avatarBytes,
    ),
  );
}

String? _validateOptionalNickname(String raw, AppLocalizations l10n) {
  final trimmed = raw.trim();
  if (trimmed.isNotEmpty && !isValidClientNicknameLength(trimmed)) {
    return l10n.nicknameInvalidLength(
      clientNicknameMinChars,
      clientNicknameMaxChars,
    );
  }
  return null;
}

typedef _IdentityDialogViewData = ({
  List<IdentityView> identities,
  String? activeIdentityId,
  String? connectedIdentityId,
  bool identityStoreLocked,
  bool connected,
  bool connecting,
  bool reconnecting,
  int? identityUpgradeTarget,
  String? identityUpgradeIdentityId,
  List<ServerProfileView> servers,
  String selfUid,
});

extension _IdentityDialogViewDataX on _IdentityDialogViewData {
  IdentityView? identityById(String? id) =>
      SessionView.findIdentityById(identities, id);

  IdentityView? get activeIdentity =>
      SessionView.resolveActiveIdentity(identities, activeIdentityId);

  int boundServerCountForIdentity(String identityId) =>
      SessionView.countBoundServersForIdentity(servers, identityId);
}

enum _IdentityDialogMode { list, create, importPreview, deleteConfirm, avatar }

class _MultiIdentityDialogContent extends ConsumerStatefulWidget {
  const _MultiIdentityDialogContent({this.initialEditIdentityId});

  final String? initialEditIdentityId;

  @override
  ConsumerState<_MultiIdentityDialogContent> createState() =>
      _MultiIdentityDialogContentState();
}

class _MultiIdentityDialogContentState
    extends ConsumerState<_MultiIdentityDialogContent> {
  final _renameController = TextEditingController();
  final _renameFocus = FocusNode();
  final _createController = TextEditingController();
  final _createFocus = FocusNode();
  final _importController = TextEditingController();
  final _importFocus = FocusNode();

  _IdentityDialogMode _mode = _IdentityDialogMode.list;
  String? _editingIdentityId;
  final Set<String> _expandedIdentityIds = <String>{};
  bool _busy = false;

  bool _createSetActive = false;
  String? _createError;

  String? _pendingImportPath;
  Ts3IdentityImportPreviewView? _importPreview;
  bool _importSetActive = false;
  String? _importError;

  IdentityView? _deleteTarget;

  String? _avatarUid;
  String? _avatarNickname;

  @override
  void initState() {
    super.initState();
    final editId = widget.initialEditIdentityId;
    if (editId != null && editId.isNotEmpty) {
      final view = ref.read(sessionViewProvider);
      final target = view.identityById(editId);
      if (target != null && !view.identityStoreLocked) {
        _editingIdentityId = target.id;
        _renameController.text = normalizeDisplayNickname(target.nickname);
        _renameController.selection = TextSelection(
          baseOffset: 0,
          extentOffset: _renameController.text.length,
        );
      }
    }
  }

  @override
  void dispose() {
    _clearPendingImportFile();
    _renameController.dispose();
    _renameFocus.dispose();
    _createController.dispose();
    _createFocus.dispose();
    _importController.dispose();
    _importFocus.dispose();
    super.dispose();
  }

  void _clearPendingImportFile() {
    final path = _pendingImportPath;
    _pendingImportPath = null;
    if (path != null) {
      unawaited(cleanupPickedImportTempFile(path));
    }
  }

  void _returnToList({bool clearImport = false}) {
    if (clearImport) {
      _clearPendingImportFile();
      _importPreview = null;
      _importError = null;
      _importSetActive = false;
      _importController.clear();
    }
    _deleteTarget = null;
    _avatarUid = null;
    _avatarNickname = null;
    ModalTitleScope.set(context, AppLocalizations.of(context).identityTitle);
    setState(() => _mode = _IdentityDialogMode.list);
  }

  void _startRename(IdentityView identity) {
    if (!mounted || _busy) return;
    final currentName = normalizeDisplayNickname(identity.nickname);
    setState(() {
      _editingIdentityId = identity.id;
      _renameController.text = currentName;
      _renameController.selection = TextSelection(
        baseOffset: 0,
        extentOffset: currentName.length,
      );
    });
  }

  void _cancelRename() {
    if (_busy) return;
    setState(() => _editingIdentityId = null);
  }

  Future<bool> _commitRename() async {
    final id = _editingIdentityId;
    if (id == null) return true;
    if (_busy) return false;
    final value = _renameController.text;
    final error = _validateOptionalNickname(
      value,
      AppLocalizations.of(context),
    );
    if (error != null) {
      ref.read(noticeCenterProvider.notifier).show(error);
      return false;
    }
    setState(() => _busy = true);
    final ok = await ref
        .read(sessionViewProvider.notifier)
        .renameIdentity(id: id, nickname: value);
    if (!mounted) return ok;
    setState(() {
      _busy = false;
      if (ok) {
        _editingIdentityId = null;
      }
    });
    return ok;
  }

  Future<void> _selectActiveIdentity(IdentityView identity) async {
    if (_busy || identity.corrupted) return;
    if (_editingIdentityId != null) {
      final committed = await _commitRename();
      if (!committed || !mounted) return;
    }
    setState(() => _busy = true);
    await ref.read(sessionViewProvider.notifier).setActiveIdentity(identity.id);
    if (mounted) {
      setState(() => _busy = false);
    }
  }

  void _toggleDetails(String id) {
    if (!mounted) return;
    setState(() {
      if (!_expandedIdentityIds.remove(id)) {
        _expandedIdentityIds.add(id);
      }
    });
  }

  Future<void> _copyUid(String value) async {
    if (value.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: value));
    if (!mounted) return;
    ref
        .read(noticeCenterProvider.notifier)
        .show(AppLocalizations.of(context).commonCopied, tone: NoticeTone.info);
  }

  void _openCreate() {
    if (_busy) return;
    ModalTitleScope.set(context, AppLocalizations.of(context).identityCreate);
    setState(() {
      _editingIdentityId = null;
      _createController.clear();
      _createError = null;
      _createSetActive = false;
      _mode = _IdentityDialogMode.create;
    });
  }

  Future<void> _submitCreate() async {
    if (_busy) return;
    final l10n = AppLocalizations.of(context);
    final raw = _createController.text;
    final error = _validateOptionalNickname(raw, l10n);
    if (error != null) {
      setState(() => _createError = error);
      _createFocus.requestFocus();
      return;
    }
    setState(() {
      _busy = true;
      _createError = null;
    });
    final created = await ref
        .read(sessionViewProvider.notifier)
        .createIdentity(nickname: raw, setActive: _createSetActive);
    if (!mounted) return;
    setState(() => _busy = false);
    if (created != null) {
      _returnToList();
    }
  }

  Future<void> _pickAndPreviewImport() async {
    if (_busy) return;
    final l10n = AppLocalizations.of(context);
    final String? path;
    try {
      path = await ref.read(ts3IdentityFilePickerProvider)();
    } on Object {
      if (mounted) {
        ref
            .read(noticeCenterProvider.notifier)
            .show(l10n.identityImportPickFailed);
      }
      return;
    }
    if (path == null || path.isEmpty) {
      return;
    }
    if (!mounted) {
      unawaited(cleanupPickedImportTempFile(path));
      return;
    }

    _clearPendingImportFile();
    _pendingImportPath = path;
    setState(() {
      _busy = true;
      _editingIdentityId = null;
    });

    final preview = await ref
        .read(sessionViewProvider.notifier)
        .previewTs3IdentityImport(path);
    if (!mounted) {
      _clearPendingImportFile();
      return;
    }
    if (preview == null) {
      _clearPendingImportFile();
      setState(() => _busy = false);
      return;
    }
    ModalTitleScope.set(context, l10n.identityImportTitle);
    setState(() {
      _busy = false;
      _importPreview = preview;
      _importController.text = preview.suggestedNickname?.trim() ?? '';
      _importError = null;
      _importSetActive = false;
      _mode = _IdentityDialogMode.importPreview;
    });
  }

  Future<void> _submitImport() async {
    final path = _pendingImportPath;
    if (_busy || path == null) return;
    final l10n = AppLocalizations.of(context);
    final trimmed = _importController.text.trim();
    final error = _validateOptionalNickname(trimmed, l10n);
    if (error != null) {
      setState(() => _importError = error);
      _importFocus.requestFocus();
      return;
    }
    setState(() {
      _busy = true;
      _importError = null;
    });
    // 清空输入框时传入空串 `''`（而非 `null`），显式告知 Rust 回退默认昵称。
    final imported = await ref
        .read(sessionViewProvider.notifier)
        .importTs3Identity(
          path: path,
          nickname: trimmed,
          setActive: _importSetActive,
        );
    if (!mounted) return;
    setState(() => _busy = false);
    if (imported != null) {
      _returnToList(clearImport: true);
    }
  }

  Future<void> _switchToExistingDuplicate(String existingId) async {
    if (_busy) return;
    setState(() => _busy = true);
    final ok = await ref
        .read(sessionViewProvider.notifier)
        .setActiveIdentity(existingId);
    if (!mounted) return;
    setState(() => _busy = false);
    if (ok) {
      _returnToList(clearImport: true);
    }
  }

  void _openDeleteConfirm(IdentityView target) {
    if (!mounted || _busy) return;
    ModalTitleScope.set(
      context,
      AppLocalizations.of(context)
          .identityDeleteTitle(normalizeDisplayNickname(target.nickname)),
    );
    setState(() {
      _editingIdentityId = null;
      _deleteTarget = target;
      _mode = _IdentityDialogMode.deleteConfirm;
    });
  }

  void _notifyCannotDelete(String message) {
    if (!mounted || _busy) return;
    ref
        .read(noticeCenterProvider.notifier)
        .show(message, tone: NoticeTone.info);
  }

  Future<void> _confirmDelete() async {
    final target = _deleteTarget;
    if (_busy || target == null) return;
    setState(() => _busy = true);
    final ok = await ref
        .read(sessionViewProvider.notifier)
        .deleteIdentity(target.id);
    if (!mounted) return;
    setState(() => _busy = false);
    if (ok) {
      _expandedIdentityIds.remove(target.id);
      _returnToList();
    }
  }

  void _updateState(VoidCallback fn) {
    setState(fn);
  }

  void _openAvatarEditor(String uid, String nickname) {
    ModalTitleScope.set(context, AppLocalizations.of(context).avatarTitle);
    setState(() {
      _avatarUid = uid;
      _avatarNickname = nickname;
      _mode = _IdentityDialogMode.avatar;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final dialogState = ref.watch(
      sessionViewProvider.select<_IdentityDialogViewData>(
        (view) => (
          identities: view.identities,
          activeIdentityId: view.activeIdentityId,
          connectedIdentityId: view.connectedIdentityId,
          identityStoreLocked: view.identityStoreLocked,
          connected: view.connected,
          connecting: view.connecting,
          reconnecting: view.reconnecting,
          identityUpgradeTarget: view.identityUpgradeTarget,
          identityUpgradeIdentityId: view.identityUpgradeIdentityId,
          servers: view.servers,
          selfUid: view.selfClient?.uid ?? '',
        ),
      ),
    );

    return switch (_mode) {
      _IdentityDialogMode.list => _buildListView(context, l10n, dialogState),
      _IdentityDialogMode.create => _buildCreateView(context, l10n),
      _IdentityDialogMode.importPreview => _buildImportPreviewView(
        context,
        l10n,
        dialogState,
      ),
      _IdentityDialogMode.deleteConfirm => _buildDeleteConfirmView(
        context,
        l10n,
        dialogState,
      ),
      _IdentityDialogMode.avatar => _buildAvatarView(
        context,
        l10n,
        dialogState,
      ),
    };
  }

  Widget _buildListView(
    BuildContext context,
    AppLocalizations l10n,
    _IdentityDialogViewData view,
  ) {
    final identities = view.identities;
    final locked = view.identityStoreLocked;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (locked) ...[
          const IdentityStoreLockedBanner(
            key: ValueKey('identity-store-locked-banner'),
          ),
          const SizedBox(height: 12),
        ],
        if (identities.isNotEmpty) ...[
          SurfaceCard(
            shape: AppShape.all(AppCorner.listGroup),
            clip: true,
            child: Builder(
              builder: (cardContext) => Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var index = 0; index < identities.length; index++) ...[
                    if (index > 0)
                      Divider(
                        height: 1,
                        indent: 16,
                        endIndent: 16,
                        color: dividerColorOf(cardContext),
                      ),
                    _buildIdentityRow(
                      cardContext,
                      l10n,
                      view,
                      identities[index],
                      singleIdentity: identities.length == 1,
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
        ],
        Row(
          spacing: 8,
          children: [
            Expanded(
              child: OutlinedButton.icon(
                key: const ValueKey('identity-create-open'),
                onPressed: (!locked && !_busy) ? _openCreate : null,
                style: ButtonStyle.from(
                  minimumSize: const Size.fromHeight(Sizes.touch),
                ),
                icon: const GlyphIcon(AppGlyphs.add, size: IconSizes.medium),
                label: Text(
                  l10n.identityCreateButton,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
            Expanded(
              child: OutlinedButton.icon(
                key: const ValueKey('identity-import-open'),
                onPressed: (!locked && !_busy) ? _pickAndPreviewImport : null,
                style: ButtonStyle.from(
                  minimumSize: const Size.fromHeight(Sizes.touch),
                ),
                icon: const GlyphIcon(AppGlyphs.upload, size: IconSizes.medium),
                label: Text(
                  l10n.identityImportAction,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
          ],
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
                      final ok = await _commitRename();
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
}
