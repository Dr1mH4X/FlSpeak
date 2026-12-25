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

import '../../../core/providers.dart';
import '../../../l10n/app_localizations.dart';
import '../../../theme/app_theme.dart';
import '../../../widgets/common.dart';
import '../../../widgets/prism.dart';

Future<bool> requestChannelPassword(
  BuildContext context,
  WidgetRef ref,
  int channelId,
) async {
  if (!context.mounted) return false;
  final view = ref.read(sessionViewProvider);
  return await showAppModal<bool>(
        context,
        title: AppLocalizations.of(context).channelPasswordTitle,
        builder: (_) => _PasswordForm(
          channelId: channelId,
          serverId: view.activeServerId,
          epoch: view.connectionEpoch,
        ),
      ) ??
      false;
}

class _PasswordForm extends ConsumerStatefulWidget {
  const _PasswordForm({
    required this.channelId,
    required this.serverId,
    required this.epoch,
  });
  final int channelId;
  final String? serverId;
  final int epoch;
  @override
  ConsumerState<_PasswordForm> createState() => _PasswordFormState();
}

class _PasswordFormState extends ConsumerState<_PasswordForm> {
  final _password = TextEditingController();
  bool _busy = false;
  String? _error;
  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  Future<void> _join() async {
    if (_busy) return;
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
      final moved = await ref
          .read(sessionViewProvider.notifier)
          .joinChannel(widget.channelId, password: _password.text);
      if (mounted && moved) Navigator.of(context).pop(true);
    } on CoreError_ChannelPasswordRequired {
      if (mounted) {
        setState(
          () => _error = AppLocalizations.of(context).channelPasswordWrong,
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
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
          l10n.channelPasswordLabel,
          style: context.texts.bodyMedium?.copyWith(
            fontSize: 13,
            fontWeight: FontWeight.w500,
          ),
        ),
        const SizedBox(height: 6),
        Semantics(
          label: l10n.channelPasswordLabel,
          child: TextField(
            key: const ValueKey('channel-password-field'),
            controller: _password,
            autofocus: true,
            obscureText: true,
            autocorrect: false,
            enableSuggestions: false,
            enabled: !_busy,
            decoration: InputDecoration(errorText: _error),
            onSubmitted: (_) => _join(),
          ),
        ),
        const SizedBox(height: 16),
        ModalActionBar(
          actions: [
            ModalAction(
              key: const ValueKey('channel-password-cancel'),
              label: l10n.commonCancel,
              onPressed: _busy ? null : () => Navigator.of(context).pop(false),
            ),
            ModalAction(
              key: const ValueKey('channel-password-submit'),
              label: l10n.channelJoinMenu,
              tone: ModalActionTone.primary,
              onPressed: _busy ? null : _join,
            ),
          ],
        ),
      ],
    );
  }
}
