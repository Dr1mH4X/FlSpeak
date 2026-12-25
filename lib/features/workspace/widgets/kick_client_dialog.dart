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

Future<void> showKickClient(
  BuildContext context,
  ClientView client,
  KickTarget target,
  int connectionEpoch,
) => showAppModal<void>(
  context,
  title: target == KickTarget.channel
      ? AppLocalizations.of(context).kickChannel
      : AppLocalizations.of(context).kickServer,
  builder: (_) => _KickForm(
    client: client,
    target: target,
    connectionEpoch: connectionEpoch,
  ),
);

class _KickForm extends ConsumerStatefulWidget {
  const _KickForm({
    required this.client,
    required this.target,
    required this.connectionEpoch,
  });
  final ClientView client;
  final KickTarget target;
  final int connectionEpoch;
  @override
  ConsumerState<_KickForm> createState() => _KickFormState();
}

class _KickFormState extends ConsumerState<_KickForm> {
  final _reason = TextEditingController();
  late final _connection = (
    ref.read(sessionViewProvider).activeServerId,
    ref.read(sessionViewProvider).connectionEpoch,
  );
  bool _busy = false;

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  Future<void> _kick() async {
    if (_busy) return;
    final view = ref.read(sessionViewProvider);
    if (!view.connected ||
        _connection != (view.activeServerId, view.connectionEpoch)) {
      return;
    }
    setState(() => _busy = true);
    try {
      final sent = await ref
          .read(sessionViewProvider.notifier)
          .kickClient(
            widget.client,
            widget.target,
            _reason.text,
            widget.connectionEpoch,
          );
      if (mounted && sent) Navigator.of(context).pop();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final view = ref.watch(sessionViewProvider);
    final sameConnection =
        view.connected &&
        _connection == (view.activeServerId, view.connectionEpoch);
    final access = ref.watch(sessionAccessProvider).asData?.value;
    final targetAvailable =
        view.findKickablePeer(widget.client, widget.target) != null;
    final allowed =
        access?.connectionEpoch == widget.connectionEpoch &&
        (access?.canKick(widget.target) ?? false);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          widget.target == KickTarget.channel
              ? l10n.kickChannelConfirm(widget.client.nickname)
              : l10n.kickServerConfirm(widget.client.nickname),
        ),
        const SizedBox(height: 16),
        Text(
          l10n.kickReason,
          style: context.texts.bodyMedium?.copyWith(
            fontSize: 13,
            fontWeight: FontWeight.w500,
          ),
        ),
        const SizedBox(height: 6),
        Semantics(
          label: l10n.kickReason,
          child: TextField(
            key: const ValueKey('kick-reason-field'),
            controller: _reason,
            enabled: !_busy && sameConnection,
            maxLines: 2,
            decoration: const InputDecoration(),
          ),
        ),
        if (sameConnection && !targetAvailable)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(l10n.kickTargetUnavailable),
          ),
        if (!sameConnection)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(l10n.kickConnectionChanged),
          ),
        const SizedBox(height: 16),
        ModalActionBar(
          actions: [
            ModalAction(
              key: const ValueKey('kick-cancel'),
              label: l10n.commonCancel,
              onPressed: _busy ? null : () => Navigator.of(context).pop(),
            ),
            ModalAction(
              key: const ValueKey('kick-confirm'),
              label: l10n.kickConfirm,
              tone: ModalActionTone.destructive,
              onPressed:
                  _busy || !sameConnection || !targetAvailable || !allowed
                  ? null
                  : _kick,
            ),
          ],
        ),
      ],
    );
  }
}
