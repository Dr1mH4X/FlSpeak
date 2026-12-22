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
import 'package:flspeak_ffi/flspeak_ffi.dart';

import '../../../core/models.dart';
import '../../../core/preferences.dart';
import '../../../core/providers.dart';
import '../../../core/server_icon.dart';
import '../../../l10n/app_localizations.dart';
import '../../../theme/app_motion.dart';
import '../../../theme/app_theme.dart';
import '../../../widgets/common.dart';
import '../../../widgets/expressive_frame.dart';
import '../../../widgets/monogram.dart';
import '../../../widgets/prism.dart';
import '../../../widgets/server_icon_picker.dart';
import 'secrets_reset_dialog.dart';

/// 添加服务器：只收 IP/域名与备注名；官方基础设施的最终边界由 Rust 决定。
///
/// 校验失败时错误写在地址字段下方，不弹第二个对话框——用户正在这一行输入。
Future<ServerProfileView?> showAddServerDialog(
  BuildContext context, {
  ServerProfileView? server,
}) {
  final formKey = GlobalKey<_AddServerFormState>();
  final submitting = ValueNotifier<bool>(false);

  return showAppModal<ServerProfileView>(
    context,
    title: server == null
        ? AppLocalizations.of(context).serverAdd
        : AppLocalizations.of(context).serverEdit,
    builder: (context) =>
        _AddServerForm(key: formKey, submitting: submitting, server: server),
    footer: (context) => ValueListenableBuilder<bool>(
      valueListenable: submitting,
      builder: (context, busy, _) {
        final l10n = AppLocalizations.of(context);
        final scheme = context.scheme;
        // 底部操作栏统一走 48px 等宽药丸按钮。
        return ModalActionBar(
          actions: [
            ModalAction(
              key: const ValueKey('server-dialog-cancel'),
              label: l10n.commonCancel,
              onPressed: busy ? null : () => Navigator.of(context).pop(),
            ),
            ModalAction(
              key: const ValueKey('server-dialog-submit'),
              label: server == null
                  ? l10n.serverAddAndConnect
                  : l10n.commonSave,
              tone: ModalActionTone.primary,
              onPressed: busy ? null : () => formKey.currentState?.submit(),
              child: AnimatedSwitcher(
                duration: Motion.effectsFast,
                switchInCurve: Motion.effectsFastCurve,
                switchOutCurve: Motion.effectsFastCurve.flipped,
                child: busy
                    ? Row(
                        key: const ValueKey('busy'),
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          SizedBox.square(
                            dimension: 16,
                            child: ActivityIndicator(
                              size: 16,
                              color: scheme.onPrimary,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            server == null
                                ? l10n.serverAddAndConnecting
                                : l10n.serverSaving,
                          ),
                        ],
                      )
                    : Row(
                        key: const ValueKey('idle'),
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            server == null
                                ? l10n.serverAddAndConnect
                                : l10n.commonSave,
                          ),
                          const SizedBox(width: 8),
                          GlyphIcon(
                            server == null
                                ? Glyphs.chevronForward
                                : Glyphs.check,
                            size: IconSizes.small,
                          ),
                        ],
                      ),
              ),
            ),
          ],
        );
      },
    ),
  );
}

class _AddServerForm extends ConsumerStatefulWidget {
  const _AddServerForm({required this.submitting, this.server, super.key});

  final ValueNotifier<bool> submitting;
  final ServerProfileView? server;

  @override
  ConsumerState<_AddServerForm> createState() => _AddServerFormState();
}

class _AddServerFormState extends ConsumerState<_AddServerForm> {
  ServerIconChoice _icon = ServerIconChoice.auto;
  final _address = TextEditingController();
  final _label = TextEditingController();
  final _defaultChannel = TextEditingController();
  final _serverPassword = TextEditingController();
  final _defaultChannelPassword = TextEditingController();
  final _privilegeKey = TextEditingController();
  final _addressFocus = FocusNode();

  bool _optionsExpanded = false;
  bool _hadServerPassword = false;
  bool _hadDefaultChannelPassword = false;
  bool _hadPrivilegeKey = false;
  bool _clearServerPassword = false;
  bool _clearDefaultChannelPassword = false;
  bool _clearPrivilegeKey = false;
  bool _serverPasswordEdited = false;
  bool _defaultChannelPasswordEdited = false;
  bool _privilegeKeyEdited = false;

  String? _error;
  bool _submitting = false;

  @override
  void initState() {
    super.initState();
    final server = widget.server;
    if (server != null) {
      final hostText = server.host.contains(':')
          ? '[${server.host}]'
          : server.host;
      _address.text = (server.explicitPort || server.port != 9987)
          ? '$hostText:${server.port}'
          : hostText;
      _label.text = server.label;
      _defaultChannel.text = server.defaultChannel ?? '';
      _hadServerPassword = server.hasServerPassword;
      _hadDefaultChannelPassword = server.hasDefaultChannelPassword;
      _hadPrivilegeKey = server.hasPrivilegeKey;
      _optionsExpanded =
          (server.defaultChannel?.isNotEmpty ?? false) ||
          _hadServerPassword ||
          _hadDefaultChannelPassword ||
          _hadPrivilegeKey;
      _icon =
          ref.read(preferencesProvider).serverIcons[server.id] ??
          ServerIconChoice.auto;
    }
  }

  @override
  void dispose() {
    _address.dispose();
    _label.dispose();
    _defaultChannel.dispose();
    _serverPassword.dispose();
    _defaultChannelPassword.dispose();
    _privilegeKey.dispose();
    _addressFocus.dispose();
    super.dispose();
  }

  SecretUpdateView _buildSecretUpdate({
    required bool edited,
    required bool cleared,
    required bool hadExisting,
    required String value,
    required bool trim,
  }) {
    final normalized = trim ? value.trim() : value;
    if (edited) {
      if (normalized.isEmpty) {
        return hadExisting
            ? const SecretUpdateView.clear()
            : const SecretUpdateView.unchanged();
      }
      return SecretUpdateView.set_(value: normalized);
    }
    if (cleared && hadExisting) {
      return const SecretUpdateView.clear();
    }
    return const SecretUpdateView.unchanged();
  }

  Future<void> submit() async {
    if (_submitting) {
      return;
    }
    final l10n = AppLocalizations.of(context);
    final address = _address.text.trim();
    if (address.isEmpty) {
      setState(() => _error = l10n.serverAddressRequired);
      _addressFocus.requestFocus();
      return;
    }
    if (!_isAddressAllowed(address)) {
      setState(() => _error = l10n.serverInvalidAddress);
      _addressFocus.requestFocus();
      return;
    }

    _submitting = true;
    widget.submitting.value = true;
    setState(() => _error = null);

    final label = _label.text.trim();
    final defaultChannel = _defaultChannel.text.trim();
    final options = ServerProfileOptionsView(
      defaultChannel: defaultChannel.isEmpty ? null : defaultChannel,
      serverPassword: _buildSecretUpdate(
        edited: _serverPasswordEdited,
        cleared: _clearServerPassword,
        hadExisting: _hadServerPassword,
        value: _serverPassword.text,
        trim: false,
      ),
      defaultChannelPassword: _buildSecretUpdate(
        edited: _defaultChannelPasswordEdited,
        cleared: _clearDefaultChannelPassword,
        hadExisting: _hadDefaultChannelPassword,
        value: _defaultChannelPassword.text,
        trim: false,
      ),
      privilegeKey: _buildSecretUpdate(
        edited: _privilegeKeyEdited,
        cleared: _clearPrivilegeKey,
        hadExisting: _hadPrivilegeKey,
        value: _privilegeKey.text,
        trim: true,
      ),
    );
    final ServerProfileView profile;
    try {
      final controller = ref.read(sessionViewProvider.notifier);
      profile = widget.server == null
          ? await controller.addServer(
              label: label.isEmpty ? _hostOf(address) : label,
              address: address,
              options: options,
            )
          : await controller.updateServer(
              id: widget.server!.id,
              label: label.isEmpty ? _hostOf(address) : label,
              address: address,
              options: options,
            );
    } on CoreError catch (error) {
      widget.submitting.value = false;
      if (!mounted) {
        return;
      }
      setState(() {
        _submitting = false;
        _error = describeCoreError(error, AppLocalizations.of(context));
      });
      if (error is! CoreError_SecretsLocked) {
        _addressFocus.requestFocus();
      }
      return;
    }
    widget.submitting.value = false;
    if (!mounted) {
      return;
    }
    ref.read(preferencesProvider.notifier).setServerIcon(profile.id, _icon);
    Navigator.of(context).pop(profile);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = context.scheme;
    final view = ref.watch(sessionViewProvider);
    final addressLocked =
        widget.server != null &&
        view.activeServerId == widget.server!.id &&
        (view.connected || view.connecting || view.reconnecting);
    final labelStyle = context.texts.bodyMedium?.copyWith(
      fontSize: 13,
      fontWeight: FontWeight.w500,
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Text(l10n.connectAddressLabel, style: labelStyle),
            Text(' *', style: labelStyle?.copyWith(color: scheme.error)),
          ],
        ),
        const SizedBox(height: 6),
        TextField(
          key: const ValueKey('server-address-field'),
          controller: _address,
          enabled: !_submitting && !addressLocked,
          focusNode: _addressFocus,
          autofocus: true,
          autocorrect: false,
          keyboardType: TextInputType.url,
          textInputAction: TextInputAction.next,
          onTapOutside: (_) => FocusManager.instance.primaryFocus?.unfocus(),
          onChanged: (_) {
            if (_error != null) {
              setState(() => _error = null);
            }
          },
          style: context.texts.bodyMedium?.copyWith(
            fontFeatures: tabularFigures,
          ),
          decoration: InputDecoration(
            hintText: l10n.connectAddressHint,
            errorText: _error,
            helperText: addressLocked ? l10n.serverAddressDisconnect : null,
          ),
        ),
        const SizedBox(height: 16),
        Text(l10n.serverLabelField, style: labelStyle),
        const SizedBox(height: 6),
        TextField(
          key: const ValueKey('server-label-field'),
          controller: _label,
          enabled: !_submitting,
          autocorrect: false,
          textInputAction: _optionsExpanded
              ? TextInputAction.next
              : TextInputAction.done,
          onTapOutside: (_) => FocusManager.instance.primaryFocus?.unfocus(),
          onSubmitted: _optionsExpanded ? null : (_) => submit(),
          decoration: InputDecoration(hintText: l10n.serverLabelHint),
        ),
        const SizedBox(height: 16),
        _ConnectionOptionsToggle(
          key: const ValueKey('server-connection-options-toggle'),
          label: l10n.serverConnectionOptions,
          expanded: _optionsExpanded,
          onTap: () => setState(() => _optionsExpanded = !_optionsExpanded),
        ),
        if (_optionsExpanded) ...[
          const SizedBox(height: 12),
          if (view.secretsLocked) ...[
            const SecretsLockedBanner(),
            const SizedBox(height: 12),
          ],
          _SecretInputSection(
            key: const ValueKey('server-password-section'),
            fieldKey: const ValueKey('server-password-field'),
            clearKey: const ValueKey('server-password-clear'),
            label: l10n.serverPasswordLabel,
            labelStyle: labelStyle,
            controller: _serverPassword,
            enabled: !_submitting,
            obscureText: true,
            showSavedPlaceholder:
                _hadServerPassword &&
                !_clearServerPassword &&
                !_serverPasswordEdited,
            savedPlaceholder: l10n.serverSecretSavedPlaceholder,
            emptyHint: l10n.serverPasswordHint,
            clearLabel: l10n.serverSecretClear,
            onChanged: (_) => setState(() {
              _serverPasswordEdited = true;
              _clearServerPassword = false;
              if (_error != null) _error = null;
            }),
            onClear: () => setState(() {
              _serverPassword.clear();
              _serverPasswordEdited = false;
              _clearServerPassword = true;
            }),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: Text(l10n.serverDefaultChannelLabel, style: labelStyle),
              ),
              if (widget.server != null &&
                  view.connected &&
                  view.activeServerId == widget.server!.id &&
                  view.selfChannelId != null)
                TextButton(
                  key: const ValueKey('server-use-current-channel'),
                  onPressed: _submitting
                      ? null
                      : () {
                          final path = view.channelPathOf(view.selfChannelId!);
                          if (path != null && path.isNotEmpty) {
                            _defaultChannel.text = path;
                          }
                        },
                  child: Text(l10n.serverUseCurrentChannel),
                ),
            ],
          ),
          const SizedBox(height: 6),
          TextField(
            key: const ValueKey('server-default-channel-field'),
            controller: _defaultChannel,
            enabled: !_submitting,
            autocorrect: false,
            textInputAction: TextInputAction.next,
            onTapOutside: (_) => FocusManager.instance.primaryFocus?.unfocus(),
            decoration: InputDecoration(
              hintText: l10n.serverDefaultChannelHint,
            ),
          ),
          const SizedBox(height: 12),
          _SecretInputSection(
            key: const ValueKey('server-default-channel-password-section'),
            fieldKey: const ValueKey('server-default-channel-password-field'),
            clearKey: const ValueKey('server-default-channel-password-clear'),
            label: l10n.serverDefaultChannelPasswordLabel,
            labelStyle: labelStyle,
            controller: _defaultChannelPassword,
            enabled: !_submitting,
            obscureText: true,
            showSavedPlaceholder:
                _hadDefaultChannelPassword &&
                !_clearDefaultChannelPassword &&
                !_defaultChannelPasswordEdited,
            savedPlaceholder: l10n.serverSecretSavedPlaceholder,
            emptyHint: l10n.serverPasswordHint,
            clearLabel: l10n.serverSecretClear,
            onChanged: (_) => setState(() {
              _defaultChannelPasswordEdited = true;
              _clearDefaultChannelPassword = false;
              if (_error != null) _error = null;
            }),
            onClear: () => setState(() {
              _defaultChannelPassword.clear();
              _defaultChannelPasswordEdited = false;
              _clearDefaultChannelPassword = true;
            }),
          ),
          const SizedBox(height: 12),
          _SecretInputSection(
            key: const ValueKey('server-privilege-key-section'),
            fieldKey: const ValueKey('server-privilege-key-field'),
            clearKey: const ValueKey('server-privilege-key-clear'),
            label: l10n.serverPrivilegeKeyLabel,
            labelStyle: labelStyle,
            controller: _privilegeKey,
            enabled: !_submitting,
            obscureText: false,
            showSavedPlaceholder:
                _hadPrivilegeKey && !_clearPrivilegeKey && !_privilegeKeyEdited,
            savedPlaceholder: l10n.serverSecretSavedPlaceholder,
            emptyHint: l10n.serverPrivilegeKeyHint,
            clearLabel: l10n.serverSecretClear,
            onChanged: (_) => setState(() {
              _privilegeKeyEdited = true;
              _clearPrivilegeKey = false;
              if (_error != null) _error = null;
            }),
            onClear: () => setState(() {
              _privilegeKey.clear();
              _privilegeKeyEdited = false;
              _clearPrivilegeKey = true;
            }),
          ),
        ],
        const SizedBox(height: 20),
        Row(
          children: [
            ExpressiveFrame(
              size: 44,
              child: ServerIconGlyph(
                choice: _icon,
                serverIconBytes: widget.server == null
                    ? null
                    : view.serverIconBytes[widget.server!.id],
                size: 44,
                useAutoGlyph: true,
                fallbackColor: context.scheme.onPrimaryContainer,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(_icon.label(l10n), style: context.texts.bodyMedium),
            ),
            TextButton(
              key: const ValueKey('server-icon-change'),
              onPressed: _submitting
                  ? null
                  : () async {
                      final icon = await showServerIconPicker(
                        context,
                        _icon,
                        serverIconBytes: widget.server == null
                            ? null
                            : view.serverIconBytes[widget.server!.id],
                      );
                      if (icon != null && mounted) setState(() => _icon = icon);
                    },
              child: Text(l10n.serverIconChange),
            ),
          ],
        ),
        const SizedBox(height: 8),
      ],
    );
  }
}

class _ConnectionOptionsToggle extends StatelessWidget {
  const _ConnectionOptionsToggle({
    super.key,
    required this.label,
    required this.expanded,
    required this.onTap,
  });

  final String label;
  final bool expanded;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    return Semantics(
      button: true,
      expanded: expanded,
      child: PressSurface(
        fill: Colors.transparent,
        shape: AppShape.all(8),
        look: PressLook.tint,
        onPressed: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  style: context.texts.bodyMedium?.copyWith(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
              Icon(
                expanded
                    ? Icons.expand_less_rounded
                    : Icons.expand_more_rounded,
                size: IconSizes.medium,
                color: scheme.onSurfaceVariant,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SecretInputSection extends StatelessWidget {
  const _SecretInputSection({
    super.key,
    required this.fieldKey,
    required this.clearKey,
    required this.label,
    required this.labelStyle,
    required this.controller,
    required this.enabled,
    required this.obscureText,
    required this.showSavedPlaceholder,
    required this.savedPlaceholder,
    required this.emptyHint,
    required this.clearLabel,
    required this.onChanged,
    required this.onClear,
  });

  final Key fieldKey;
  final Key clearKey;
  final String label;
  final TextStyle? labelStyle;
  final TextEditingController controller;
  final bool enabled;
  final bool obscureText;
  final bool showSavedPlaceholder;
  final String savedPlaceholder;
  final String emptyHint;
  final String clearLabel;
  final ValueChanged<String> onChanged;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(child: Text(label, style: labelStyle)),
            if (showSavedPlaceholder)
              TextButton(
                key: clearKey,
                onPressed: enabled ? onClear : null,
                child: Text(clearLabel),
              ),
          ],
        ),
        const SizedBox(height: 6),
        TextField(
          key: fieldKey,
          controller: controller,
          enabled: enabled,
          obscureText: obscureText,
          autocorrect: false,
          enableSuggestions: false,
          onTapOutside: (_) => FocusManager.instance.primaryFocus?.unfocus(),
          onChanged: onChanged,
          decoration: InputDecoration(
            hintText: showSavedPlaceholder ? savedPlaceholder : emptyHint,
          ),
        ),
      ],
    );
  }
}

/// 没填备注名时用地址的主机名兜底，列表里不会出现一长串 `host:port`。
String _hostOf(String address) {
  if (address.startsWith('[')) {
    return address.substring(1, address.indexOf(']'));
  }
  final withoutScheme = address.contains('://')
      ? address.split('://').last
      : address;
  final host = withoutScheme.split(':').first;
  return host.isEmpty ? address : host;
}

/// UI 只负责挡住裸昵称和明显错误的格式；官方域名由 Rust 的最终出口拒绝。
bool _isAddressAllowed(String raw) {
  final address = raw.trim();
  if (address.isEmpty ||
      address.contains(RegExp(r'\s')) ||
      address.contains('://')) {
    return false;
  }

  if (address.startsWith('[')) {
    final end = address.indexOf(']');
    if (end <= 1 || !_isIpv6(address.substring(1, end))) {
      return false;
    }
    final tail = address.substring(end + 1);
    if (tail.isEmpty) {
      return true;
    }
    return tail.startsWith(':') && _validPort(tail.substring(1));
  }

  final colon = address.lastIndexOf(':');
  if (colon >= 0) {
    final host = address.substring(0, colon);
    return !host.contains(':') &&
        _validPort(address.substring(colon + 1)) &&
        _validHost(host);
  }
  return _validHost(address);
}

bool _validHost(String host) {
  if (host.isEmpty) {
    return false;
  }
  if (host.toLowerCase() == 'localhost' || _isIpv4(host)) {
    return true;
  }
  if (!host.contains('.')) {
    return false;
  }
  final labels =
      (host.endsWith('.') ? host.substring(0, host.length - 1) : host).split(
        '.',
      );
  if (labels.length < 2) {
    return false;
  }
  return labels.every(
    (label) =>
        label.isNotEmpty &&
        label.length <= 63 &&
        RegExp(r'^[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?$').hasMatch(label),
  );
}

bool _isIpv4(String host) {
  final parts = host.split('.');
  if (parts.length != 4) {
    return false;
  }
  return parts.every((part) {
    final value = int.tryParse(part);
    return part.isNotEmpty &&
        part.length <= 3 &&
        value != null &&
        value >= 0 &&
        value <= 255;
  });
}

bool _isIpv6(String host) {
  try {
    return Uri.parse('http://[$host]').host == host;
  } on FormatException {
    return false;
  }
}

bool _validPort(String raw) {
  final port = int.tryParse(raw);
  return port != null && port >= 1 && port <= 65535;
}
