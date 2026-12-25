import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:material_ui/material_ui.dart'
    hide
        ButtonStyle,
        Checkbox,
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

sealed class _ConnectPromptResult {
  const _ConnectPromptResult();
}

final class _SubmitPassword extends _ConnectPromptResult {
  const _SubmitPassword({required this.password, required this.save});
  final String password;
  final bool save;
}

final class _SkipDefaultChannel extends _ConnectPromptResult {
  const _SkipDefaultChannel();
}

/// 统一的建连认证协调器：处理服务器密码（`1028`）与默认频道密码（`781`）的连续弹窗。
///
/// 连续触发 `1028` → `781` 时保留上一步输入的 `serverPassword` 与 `saveServerPassword`，
/// 避免二次重试退回 `1028`；未保存书签或凭据库锁定时隐藏「保存密码」勾选框。
Future<bool> connectWithAuthPrompts({
  required BuildContext context,
  required WidgetRef ref,
  required ServerProfileView profile,
  required String nickname,
  ConnectPasswordKindView? initialPromptKind,
}) async {
  String? serverPassword;
  var saveServerPassword = false;
  String? defaultChannelPassword;
  var saveDefaultChannelPassword = false;
  var skipDefaultChannel = false;

  var pendingPrompt = initialPromptKind;
  var showServerWrong = false;
  var showChannelWrong = false;

  while (context.mounted) {
    if (pendingPrompt != null) {
      final view = ref.read(sessionViewProvider);
      final isSavedBookmark = view.servers.any((s) => s.id == profile.id);
      final canSave = isSavedBookmark && !view.secretsLocked;
      final kind = pendingPrompt;
      pendingPrompt = null;

      final result = await showAppModal<_ConnectPromptResult>(
        context,
        title: kind == ConnectPasswordKindView.server
            ? AppLocalizations.of(context).serverPasswordTitle
            : AppLocalizations.of(context).serverDefaultChannelPasswordTitle,
        builder: (_) => _ConnectPasswordForm(
          kind: kind,
          canSave: canSave,
          initialError: kind == ConnectPasswordKindView.server
              ? (showServerWrong
                    ? AppLocalizations.of(context).serverPasswordWrong
                    : null)
              : (showChannelWrong
                    ? AppLocalizations.of(context).channelPasswordWrong
                    : null),
        ),
      );
      if (!context.mounted || result == null) {
        return false;
      }
      switch (result) {
        case _SubmitPassword(:final password, :final save):
          if (kind == ConnectPasswordKindView.server) {
            serverPassword = password;
            saveServerPassword = canSave && save;
          } else {
            defaultChannelPassword = password;
            saveDefaultChannelPassword = canSave && save;
            skipDefaultChannel = false;
          }
        case _SkipDefaultChannel():
          skipDefaultChannel = true;
          defaultChannelPassword = null;
          saveDefaultChannelPassword = false;
      }
    }

    final hasOverrides =
        serverPassword != null ||
        defaultChannelPassword != null ||
        skipDefaultChannel ||
        saveServerPassword ||
        saveDefaultChannelPassword;
    try {
      return await ref
          .read(sessionViewProvider.notifier)
          .connect(
            id: profile.id,
            nickname: nickname,
            options: hasOverrides
                ? ConnectAuthOptionsView(
                    serverPassword: serverPassword,
                    defaultChannelPassword: defaultChannelPassword,
                    skipDefaultChannel: skipDefaultChannel,
                    saveServerPassword: saveServerPassword,
                    saveDefaultChannelPassword: saveDefaultChannelPassword,
                  )
                : null,
            passwordPrompt: true,
          );
    } on CoreError_ServerPasswordRequired {
      if (!context.mounted) return false;
      showServerWrong = serverPassword != null || profile.hasServerPassword;
      pendingPrompt = ConnectPasswordKindView.server;
    } on CoreError_ChannelPasswordRequired {
      if (!context.mounted) return false;
      showChannelWrong =
          defaultChannelPassword != null || profile.hasDefaultChannelPassword;
      pendingPrompt = ConnectPasswordKindView.defaultChannel;
    }
  }
  return false;
}

class _ConnectPasswordForm extends StatefulWidget {
  const _ConnectPasswordForm({
    required this.kind,
    required this.canSave,
    this.initialError,
  });

  final ConnectPasswordKindView kind;
  final bool canSave;
  final String? initialError;

  @override
  State<_ConnectPasswordForm> createState() => _ConnectPasswordFormState();
}

class _ConnectPasswordFormState extends State<_ConnectPasswordForm> {
  final _password = TextEditingController();
  bool _save = false;
  late String? _error = widget.initialError;

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  void _submit() {
    Navigator.of(context)
        .pop(_SubmitPassword(password: _password.text, save: _save));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final isServer = widget.kind == ConnectPasswordKindView.server;
    final labelStyle = context.texts.bodyMedium?.copyWith(
      fontSize: 13,
      fontWeight: FontWeight.w500,
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          isServer
              ? l10n.serverPasswordLabel
              : l10n.serverDefaultChannelPasswordLabel,
          style: labelStyle,
        ),
        const SizedBox(height: 6),
        Semantics(
          label: isServer
              ? l10n.serverPasswordLabel
              : l10n.serverDefaultChannelPasswordLabel,
          child: TextField(
            key: const ValueKey('connect-auth-password-field'),
            controller: _password,
            autofocus: true,
            obscureText: true,
            autocorrect: false,
            enableSuggestions: false,
            onChanged: (_) {
              if (_error != null) {
                setState(() => _error = null);
              }
            },
            onSubmitted: (_) => _submit(),
            decoration: InputDecoration(errorText: _error),
          ),
        ),
        if (widget.canSave) ...[
          const SizedBox(height: 12),
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => setState(() => _save = !_save),
            child: Row(
              children: [
                Checkbox(
                  key: const ValueKey('connect-auth-save-checkbox'),
                  value: _save,
                  onChanged: (value) => setState(() => _save = value ?? false),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    isServer
                        ? l10n.serverPasswordSaveOption
                        : l10n.serverDefaultChannelPasswordSaveOption,
                    style: context.texts.bodyMedium,
                  ),
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 16),
        ModalActionBar(
          actions: [
            if (!isServer)
              ModalAction(
                key: const ValueKey('connect-auth-skip'),
                label: l10n.serverSkipDefaultChannel,
                onPressed: () =>
                    Navigator.of(context).pop(const _SkipDefaultChannel()),
              ),
            ModalAction(
              key: const ValueKey('connect-auth-cancel'),
              label: l10n.commonCancel,
              onPressed: () => Navigator.of(context).pop(),
            ),
            ModalAction(
              key: const ValueKey('connect-auth-submit'),
              label: l10n.serverConnectAction,
              tone: ModalActionTone.primary,
              onPressed: _submit,
            ),
          ],
        ),
      ],
    );
  }
}
