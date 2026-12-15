import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart'
    hide FilledButton, InputDecoration, TextButton, TextField;

import '../../../core/image_host.dart';
import '../../../core/models.dart';
import '../../../core/notices.dart';
import '../../../l10n/app_localizations.dart';
import '../../../theme/app_theme.dart';
import '../../../widgets/common.dart';
import '../../../widgets/prism.dart';

Future<void> showImageHostSettings(BuildContext context) => showAppModal<void>(
  context,
  title: AppLocalizations.of(context).imageHostTitle,
  builder: (_) => const _ImageHostForm(),
);

class _ImageHostForm extends ConsumerStatefulWidget {
  const _ImageHostForm();
  @override
  ConsumerState<_ImageHostForm> createState() => _ImageHostFormState();
}

String _describeImageHostError(CoreError error, AppLocalizations l10n) =>
    switch (error) {
      CoreError_InvalidAddress() => l10n.imageHostErrorInvalid,
      CoreError_BlockedAddress() => l10n.imageHostErrorBlocked,
      CoreError_Connection() => l10n.imageHostErrorConnection,
      CoreError_ServerPasswordRequired() => l10n.serverPasswordWrong,
      CoreError_ChannelPasswordRequired() => l10n.channelPasswordWrong,
      CoreError_PrivilegeKeyInvalid() => l10n.privilegeKeyInvalid,
      CoreError_PrivilegeKeyPermissionDenied() =>
        l10n.privilegeKeyPermissionDenied,
      CoreError_SecretsLocked() => l10n.secretsLockedHint,
      CoreError_AvatarTooLarge() ||
      CoreError_AvatarPermissionDenied() ||
      CoreError_AvatarUnsupportedFormat() ||
      CoreError_AvatarUnavailable() => l10n.imageHostErrorInternal,
      CoreError_ImageTooLarge(:final maxBytes) =>
        l10n.chatImageTooLargeWithLimit(formatByteSize(maxBytes)),
      CoreError_ImageUnsupportedFormat() => l10n.chatImageUnsupportedFormat,
      CoreError_FileAlreadyExists() => l10n.fileAlreadyExists,
      CoreError_FileNotFound() => l10n.fileNotFound,
      CoreError_FilePermissionDenied() => l10n.filePermissionDenied,
      CoreError_FileQuotaExceeded() => l10n.fileQuotaExceeded,
      CoreError_FileInvalidPath() => l10n.fileInvalidPath,
      CoreError_OperationUnsupported() => l10n.fileOperationUnsupported,
      CoreError_TransferCancelled() => l10n.fileTransferCancelled,
      CoreError_Internal() => l10n.imageHostErrorInternal,
    };

class _ImageHostFormState extends ConsumerState<_ImageHostForm> {
  final _upload = TextEditingController();
  final _public = TextEditingController();
  final _token = TextEditingController();
  ImageUploadMode _mode = ImageUploadMode.tsServer;
  ImageHostConfiguration? _savedHttpPut;
  bool _loaded = false;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _upload.dispose();
    _public.dispose();
    _token.dispose();
    super.dispose();
  }

  Future<void> _save({bool remove = false}) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final controller = ref.read(imageUploadSettingsProvider.notifier);
      if (remove) {
        await controller.saveHttpPut(null);
      } else if (_mode == ImageUploadMode.tsServer) {
        // 切回 TS 服务器文件时保留已有自定义图床配置，不清空用户填写。
        await controller.saveSettings(
          ImageUploadSettings(
            mode: ImageUploadMode.tsServer,
            httpPut: _savedHttpPut,
          ),
        );
      } else {
        await controller.saveSettings(
          ImageUploadSettings(
            mode: ImageUploadMode.customHttpPut,
            httpPut: ImageHostConfiguration(
              uploadBase: _upload.text.trim(),
              publicBase: _public.text.trim(),
              token: _token.text.trim(),
            ),
          ),
        );
      }
      if (mounted) Navigator.of(context).pop();
    } on CoreError catch (error) {
      if (mounted) {
        setState(
          () => _error = _describeImageHostError(
            error,
            AppLocalizations.of(context),
          ),
        );
      }
    } on Exception {
      if (mounted) {
        ref
            .read(noticeCenterProvider.notifier)
            .show(AppLocalizations.of(context).imageHostStorageFailed);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final settings = ref.watch(imageUploadSettingsProvider);
    return settings.when(
      loading: () => const Center(child: ActivityIndicator(size: 36)),
      error: (error, stack) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(l10n.imageHostStorageFailed),
          TextButton(
            onPressed: () => ref.invalidate(imageUploadSettingsProvider),
            child: Text(l10n.commonRetry),
          ),
        ],
      ),
      data: (value) {
        if (!_loaded) {
          _loaded = true;
          _mode = value.mode;
          _savedHttpPut = value.httpPut;
          _upload.text = value.httpPut?.uploadBase ?? '';
          _public.text = value.httpPut?.publicBase ?? '';
          _token.text = value.httpPut?.token ?? '';
        }
        final labelStyle = context.texts.bodyMedium?.copyWith(
          fontSize: 13,
          fontWeight: FontWeight.w500,
        );
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SegmentedControl<ImageUploadMode>(
              segments: [
                (ImageUploadMode.tsServer, l10n.imageUploadModeTsServer),
                (ImageUploadMode.customHttpPut, l10n.imageUploadModeHttpPut),
              ],
              value: _mode,
              onChanged: _busy
                  ? (_) {}
                  : (mode) => setState(() {
                      _mode = mode;
                      _error = null;
                    }),
            ),
            const SizedBox(height: 16),
            if (_mode == ImageUploadMode.tsServer)
              Text(
                l10n.imageUploadModeTsServerNote,
                style: context.texts.bodyMedium?.copyWith(
                  color: context.scheme.onSurfaceVariant,
                ),
              )
            else ...[
              Text(l10n.imageHostUploadBase, style: labelStyle),
              const SizedBox(height: 6),
              TextField(
                controller: _upload,
                enabled: !_busy,
                autocorrect: false,
                decoration: InputDecoration(hintText: l10n.imageHostUploadHint),
              ),
              const SizedBox(height: 12),
              Text(l10n.imageHostPublicBase, style: labelStyle),
              const SizedBox(height: 6),
              TextField(
                controller: _public,
                enabled: !_busy,
                autocorrect: false,
                decoration: InputDecoration(hintText: l10n.imageHostPublicHint),
              ),
              const SizedBox(height: 12),
              Text(l10n.imageHostToken, style: labelStyle),
              const SizedBox(height: 6),
              TextField(
                controller: _token,
                enabled: !_busy,
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                decoration: const InputDecoration(),
              ),
            ],
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            const SizedBox(height: 16),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                if (_mode == ImageUploadMode.customHttpPut &&
                    value.httpPut != null)
                  TextButton(
                    onPressed: _busy ? null : () => _save(remove: true),
                    child: Text(l10n.imageHostRemove),
                  ),
                TextButton(
                  onPressed: _busy ? null : () => Navigator.of(context).pop(),
                  child: Text(l10n.commonCancel),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: _busy ? null : _save,
                  child: Text(l10n.imageHostSave),
                ),
              ],
            ),
          ],
        );
      },
    );
  }
}
