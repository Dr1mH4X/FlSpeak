import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:material_ui/material_ui.dart'
    hide
        ButtonStyle,
        FilledButton,
        IconButton,
        InputDecoration,
        OutlinedButton,
        Switch,
        TextButton,
        TextField;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models.dart';
import '../../../core/notices.dart';
import '../../../core/providers.dart';
import '../../../l10n/app_localizations.dart';
import '../../../theme/app_theme.dart';
import '../../../widgets/common.dart';
import '../../../widgets/prism.dart';

/// 已连接状态下兑换权限密钥。
Future<bool> showPrivilegeKeyDialog(BuildContext context, WidgetRef ref) async {
  if (!context.mounted) return false;
  final view = ref.read(sessionViewProvider);
  if (!view.connected) return false;
  return await showAppModal<bool>(
        context,
        title: AppLocalizations.of(context).privilegeKeyTitle,
        builder: (_) => _PrivilegeKeyForm(
          serverId: view.activeServerId,
          epoch: view.connectionEpoch,
        ),
      ) ??
      false;
}

class _PrivilegeKeyForm extends ConsumerStatefulWidget {
  const _PrivilegeKeyForm({required this.serverId, required this.epoch});

  final String? serverId;
  final int epoch;

  @override
  ConsumerState<_PrivilegeKeyForm> createState() => _PrivilegeKeyFormState();
}

class _PrivilegeKeyFormState extends ConsumerState<_PrivilegeKeyForm> {
  final _token = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _token.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    final l10n = AppLocalizations.of(context);
    final token = _token.text.trim();
    if (token.isEmpty) {
      setState(() => _error = l10n.privilegeKeyRequired);
      return;
    }
    final view = ref.read(sessionViewProvider);
    if (!view.connected ||
        view.activeServerId != widget.serverId ||
        view.connectionEpoch != widget.epoch) {
      Navigator.of(context).pop(false);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref.read(sessionViewProvider.notifier).usePrivilegeKey(token);
      if (!mounted) return;
      ref
          .read(noticeCenterProvider.notifier)
          .show(
            AppLocalizations.of(context).privilegeKeySuccess,
            tone: NoticeTone.info,
          );
      Navigator.of(context).pop(true);
    } on CoreError_PrivilegeKeyInvalid {
      if (mounted) {
        setState(
          () => _error = AppLocalizations.of(context).privilegeKeyInvalid,
        );
      }
    } on CoreError_PrivilegeKeyPermissionDenied {
      if (mounted) {
        setState(
          () =>
              _error = AppLocalizations.of(context)
                  .privilegeKeyPermissionDenied,
        );
      }
    } on CoreError catch (error) {
      if (mounted) {
        setState(
          () => _error = describeCoreError(error, AppLocalizations.of(context)),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          l10n.privilegeKeyLabel,
          style: context.texts.bodyMedium?.copyWith(
            fontSize: 13,
            fontWeight: FontWeight.w500,
          ),
        ),
        const SizedBox(height: 6),
        Semantics(
          label: l10n.privilegeKeyLabel,
          child: TextField(
            key: const ValueKey('privilege-key-field'),
            controller: _token,
            autofocus: true,
            autocorrect: false,
            enableSuggestions: false,
            enabled: !_busy,
            onChanged: (_) {
              if (_error != null) {
                setState(() => _error = null);
              }
            },
            onSubmitted: (_) => _submit(),
            decoration: InputDecoration(errorText: _error),
          ),
        ),
        const SizedBox(height: 16),
        ModalActionBar(
          actions: [
            ModalAction(
              key: const ValueKey('privilege-key-cancel'),
              label: l10n.commonCancel,
              onPressed: _busy ? null : () => Navigator.of(context).pop(false),
            ),
            ModalAction(
              key: const ValueKey('privilege-key-submit'),
              label: l10n.privilegeKeyRedeem,
              tone: ModalActionTone.primary,
              onPressed: _busy ? null : _submit,
            ),
          ],
        ),
      ],
    );
  }
}
