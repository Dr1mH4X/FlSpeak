import 'package:material_ui/material_ui.dart'
    hide
        ButtonStyle,
        FilledButton,
        IconButton,
        InputBorder,
        InputDecoration,
        OutlinedButton,
        Switch,
        TextButton,
        TextField;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/identity/avatars.dart';
import '../../../core/identity/identity.dart';
import '../../../core/notices.dart';
import '../../../core/preferences.dart';
import '../../../core/providers.dart';
import '../../../l10n/app_localizations.dart';
import '../../../theme/app_motion.dart';
import '../../../theme/app_theme.dart';
import '../../../widgets/avatar_dialog.dart';
import '../../../widgets/common.dart';
import '../../../widgets/monogram.dart';
import '../../../widgets/prism.dart';

/// 使用当前会话与偏好打开身份对话框，并联动已连接服务器实时改名。
Future<void> showCurrentIdentityDialog(
  BuildContext context,
  WidgetRef ref, {
  bool startEditing = false,
}) {
  final view = ref.read(sessionViewProvider);
  final self = view.selfClient;
  return showIdentityDialog(
    context,
    nickname: ref.read(activeIdentityProvider).nickname,
    serverCount: view.servers.length,
    onCommitRename: (value) =>
        ref.read(sessionViewProvider.notifier).updateNickname(value),
    startEditing: startEditing,
    avatarUid: view.connected && self != null && self.uid.isNotEmpty
        ? self.uid
        : null,
    avatarBytes: ref.read(identityAvatarProvider),
  );
}

/// 管理身份。后端只有单一身份，所以这一步的实际内容就是改昵称：
/// 点铅笔就地编辑，回车或勾保存，避免再套一层「编辑」对话框。
Future<void> showIdentityDialog(
  BuildContext context, {
  required String nickname,
  required int serverCount,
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
      serverCount: serverCount,
      onRename: onRename,
      onCommitRename: onCommitRename,
      startEditing: startEditing,
      avatarUid: avatarUid,
      avatarBytes: avatarBytes,
    ),
  );
}

class _IdentityDialogContent extends StatefulWidget {
  const _IdentityDialogContent({
    required this.nickname,
    required this.serverCount,
    this.onRename,
    this.onCommitRename,
    this.startEditing = false,
    this.avatarUid,
    this.avatarBytes,
  });

  final String nickname;
  final int serverCount;
  final ValueChanged<String>? onRename;
  final Future<bool> Function(String)? onCommitRename;
  final bool startEditing;
  final String? avatarUid;
  final Uint8List? avatarBytes;

  @override
  State<_IdentityDialogContent> createState() => _IdentityDialogContentState();
}

String _displayNickname(String raw) {
  final trimmed = raw.trim();
  return trimmed.isEmpty ? SessionPreferences.fallbackNickname : trimmed;
}

class _IdentityDialogContentState extends State<_IdentityDialogContent> {
  late final TextEditingController _draft = TextEditingController();
  late String _nickname = _displayNickname(widget.nickname);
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
      _nickname = _displayNickname(widget.nickname);
    }
  }

  @override
  void dispose() {
    _draft.dispose();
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
    final onCommit = widget.onCommitRename;
    if (onCommit != null) {
      setState(() => _busy = true);
      final ok = await onCommit(value);
      if (!mounted) return ok;
      setState(() {
        _busy = false;
        if (ok) {
          _nickname = _displayNickname(value);
          _editing = false;
        }
      });
      return ok;
    }
    widget.onRename!(value);
    setState(() {
      _nickname = _displayNickname(value);
      _editing = false;
    });
    return true;
  }

  Widget _avatar({
    required AppLocalizations l10n,
    required String labelNickname,
    required String dialogNickname,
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
    final scheme = context.scheme;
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
        Container(
          padding: const EdgeInsets.all(8),
          decoration: ShapeDecoration(
            color: surfaceColorFor(context.raisedSurfaceLevel, scheme),
            shape: AppShape.xl,
          ),
          child: AnimatedSwitcher(
            duration: Motion.effectsFast,
            switchInCurve: Motion.effectsFastCurve,
            switchOutCurve: Motion.effectsFastCurve.flipped,
            child: _editing
                ? KeyedSubtree(
                    key: const ValueKey('identity-editor'),
                    child: _buildEditor(context, l10n),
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
              onPressed: () async {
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
        _avatar(
          l10n: l10n,
          labelNickname: _nickname,
          dialogNickname: _nickname,
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                _nickname,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: context.texts.bodyLarge?.copyWith(
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                l10n.serversUsedBy(widget.serverCount),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: context.texts.bodySmall?.copyWith(
                  fontSize: 12,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 8),
        const SelectionBadge(size: 20),
        const SizedBox(width: 4),
        IconButton(
          key: const ValueKey('identity-edit'),
          onPressed: _startEditing,
          iconSize: IconSizes.small,
          style: ButtonStyle.from(
            foregroundColor: scheme.onSurfaceVariant,
            minimumSize: const Size(Sizes.touch, Sizes.touch),
            maximumSize: const Size(Sizes.touch, Sizes.touch),
            padding: EdgeInsets.zero,
          ),
          icon: Icon(Icons.edit_rounded, semanticLabel: l10n.identityRename),
        ),
      ],
    );
  }

  Widget _buildEditor(BuildContext context, AppLocalizations l10n) {
    final scheme = context.scheme;
    return Row(
      children: [
        _avatar(
          l10n: l10n,
          labelNickname: _draft.text.trim().isEmpty
              ? _nickname
              : _draft.text.trim(),
          dialogNickname: _draft.text.trim().isEmpty
              ? _nickname
              : _draft.text.trim(),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Semantics(
            label: l10n.connectNicknameLabel,
            child: TextField(
              key: const ValueKey('identity-nickname-field'),
              controller: _draft,
              autofocus: true,
              enabled: !_busy,
              autocorrect: false,
              textInputAction: TextInputAction.done,
              onTapOutside: (_) =>
                  FocusManager.instance.primaryFocus?.unfocus(),
              inputFormatters: [LengthLimitingTextInputFormatter(32)],
              style: context.texts.bodyLarge?.copyWith(fontSize: 14),
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) => _commit(),
              decoration: InputDecoration(
                isDense: true,
                hintText: l10n.connectNicknameLabel,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 8,
                  vertical: 8,
                ),
                border: AppShape.input.copyWith(
                  borderRadius: AppRadius.sm,
                  borderSide: BorderSide(color: scheme.outline),
                ),
                enabledBorder: AppShape.input.copyWith(
                  borderRadius: AppRadius.sm,
                  borderSide: BorderSide(color: scheme.outline),
                ),
                focusedBorder: AppShape.input.copyWith(
                  borderRadius: AppRadius.sm,
                  borderSide: BorderSide(color: scheme.primary, width: 2),
                ),
              ),
            ),
          ),
        ),
        IconButton(
          key: const ValueKey('identity-save'),
          onPressed: _busy ? null : _commit,
          iconSize: IconSizes.small,
          style: ButtonStyle.from(
            foregroundColor: scheme.primary,
            minimumSize: const Size(Sizes.touch, Sizes.touch),
            maximumSize: const Size(Sizes.touch, Sizes.touch),
            padding: EdgeInsets.zero,
          ),
          icon: Icon(Icons.check_rounded, semanticLabel: l10n.identitySave),
        ),
        IconButton(
          key: const ValueKey('identity-cancel'),
          onPressed: _busy ? null : _cancelEditing,
          iconSize: IconSizes.small,
          style: ButtonStyle.from(
            foregroundColor: scheme.onSurfaceVariant,
            minimumSize: const Size(Sizes.touch, Sizes.touch),
            maximumSize: const Size(Sizes.touch, Sizes.touch),
            padding: EdgeInsets.zero,
          ),
          icon: Icon(Icons.close_rounded, semanticLabel: l10n.identityCancel),
        ),
      ],
    );
  }
}
