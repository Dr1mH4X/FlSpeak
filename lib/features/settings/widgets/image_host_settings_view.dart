import 'dart:async';
import 'dart:math' as math;

import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart'
    hide
        FilledButton,
        IconButton,
        InputDecoration,
        LinearProgressIndicator,
        TextButton,
        TextField;

import '../../../core/image_host.dart';
import '../../../core/models.dart';
import '../../../core/notices.dart';
import '../../../core/update_check.dart';
import '../../../l10n/app_localizations.dart';
import '../../../theme/app_theme.dart';
import '../../../widgets/prism.dart';
import 'settings_section.dart';

String _describeImageHostError(
  CoreError error,
  AppLocalizations l10n,
) => switch (error) {
  CoreError_InvalidAddress() => l10n.imageHostErrorInvalid,
  CoreError_BlockedAddress() => l10n.imageHostErrorBlocked,
  CoreError_Connection() => l10n.imageHostErrorConnection,
  CoreError_ServerPasswordRequired() => l10n.serverPasswordWrong,
  CoreError_ChannelPasswordRequired() => l10n.channelPasswordWrong,
  CoreError_PrivilegeKeyInvalid() => l10n.privilegeKeyInvalid,
  CoreError_PrivilegeKeyPermissionDenied() => l10n.privilegeKeyPermissionDenied,
  CoreError_SecretsLocked() => l10n.secretsLockedHint,
  CoreError_AvatarTooLarge() ||
  CoreError_AvatarPermissionDenied() ||
  CoreError_AvatarUnsupportedFormat() ||
  CoreError_AvatarUnavailable() => l10n.imageHostErrorInternal,
  CoreError_ImageTooLarge(:final maxBytes) => l10n.chatImageTooLargeWithLimit(
    formatByteSize(maxBytes),
  ),
  CoreError_ImageUnsupportedFormat() => l10n.chatImageUnsupportedFormat,
  CoreError_ExternalImageConfirmationRequired() =>
    l10n.chatExternalImageTapToLoad,
  CoreError_CloudCdkInvalid() => l10n.cloudImageErrorInvalid,
  CoreError_CloudCdkExpired() => l10n.cloudImageErrorExpired,
  CoreError_CloudCdkBlocked() => l10n.cloudImageErrorBlocked,
  CoreError_FileAlreadyExists() => l10n.fileAlreadyExists,
  CoreError_FileNotFound() => l10n.fileNotFound,
  CoreError_FilePermissionDenied() => l10n.filePermissionDenied,
  CoreError_FileQuotaExceeded() => l10n.fileQuotaExceeded,
  CoreError_FileInvalidPath() => l10n.fileInvalidPath,
  CoreError_OperationUnsupported() => l10n.fileOperationUnsupported,
  CoreError_TransferCancelled() => l10n.fileTransferCancelled,
  CoreError_SoundCueTooLarge(:final maxBytes) => l10n.soundCueTooLarge(
    formatByteSize(maxBytes),
  ),
  CoreError_SoundCueTooLong(:final maxSecs) => l10n.soundCueTooLong(maxSecs),
  CoreError_SoundCueUnsupportedFormat() => l10n.soundCueUnsupportedFormat,
  CoreError_Internal() => l10n.imageHostErrorInternal,
};

bool _isInlineValidationError(CoreError error) => switch (error) {
  CoreError_InvalidAddress() ||
  CoreError_BlockedAddress() ||
  CoreError_CloudCdkInvalid() ||
  CoreError_CloudCdkExpired() ||
  CoreError_CloudCdkBlocked() => true,
  _ => false,
};

String _modeLabel(ImageUploadMode mode, AppLocalizations l10n) =>
    switch (mode) {
      ImageUploadMode.tsServer => l10n.imageUploadModeTsServer,
      ImageUploadMode.flspeakCloud => l10n.imageUploadModeCloud,
      ImageUploadMode.customHttpPut => l10n.imageUploadModeHttpPut,
    };

String _formatEpochDate(int epochSeconds) {
  final date = DateTime.fromMillisecondsSinceEpoch(
    epochSeconds * 1000,
    isUtc: true,
  ).toLocal();
  final year = date.year.toString().padLeft(4, '0');
  final month = date.month.toString().padLeft(2, '0');
  final day = date.day.toString().padLeft(2, '0');
  return '$year-$month-$day';
}

/// 二级「图片上传」设置页面：通过弹出选项切换上传方式，按当前方式动态展示对应配置区。
class ImageHostSettingsView extends ConsumerStatefulWidget {
  const ImageHostSettingsView({super.key});

  @override
  ConsumerState<ImageHostSettingsView> createState() =>
      _ImageHostSettingsViewState();
}

class _ImageHostSettingsViewState extends ConsumerState<ImageHostSettingsView> {
  final _upload = TextEditingController();
  final _public = TextEditingController();
  final _token = TextEditingController();
  final _cloudCdk = TextEditingController();
  final _cloudCdkFocus = FocusNode();
  ImageUploadMode _mode = ImageUploadMode.tsServer;
  ImageHostConfiguration? _savedHttpPut;
  String? _savedCloudCdk;
  CloudImageQuotaView? _quota;
  bool _quotaLoading = false;
  String? _quotaError;
  int _quotaSeq = 0;
  bool _quotaAutoLoaded = false;
  bool _loaded = false;
  bool _busy = false;
  bool _obscureCdk = true;
  Timer? _cdkDebounce;
  int _cloudSaveSeq = 0;
  String? _error;

  @override
  void dispose() {
    _cdkDebounce?.cancel();
    _upload.dispose();
    _public.dispose();
    _token.dispose();
    _cloudCdk.dispose();
    _cloudCdkFocus.dispose();
    super.dispose();
  }

  Future<void> _loadQuota(String rawCdk) async {
    final cdk = rawCdk.trim();
    if (cdk.isEmpty) {
      _quotaSeq++;
      setState(() {
        _quota = null;
        _quotaError = null;
        _quotaLoading = false;
      });
      return;
    }
    final seq = ++_quotaSeq;
    setState(() {
      _quotaLoading = true;
      _quotaError = null;
    });
    try {
      final result = await checkCloudImageQuota(cdk: cdk);
      if (!mounted || seq != _quotaSeq) return;
      setState(() {
        _quota = result;
        _quotaError = null;
        _quotaLoading = false;
      });
    } on CoreError catch (error) {
      if (!mounted || seq != _quotaSeq) return;
      final l10n = AppLocalizations.of(context);
      setState(() {
        _quota = null;
        _quotaError = _describeImageHostError(error, l10n);
        _quotaLoading = false;
      });
    } on Exception {
      if (!mounted || seq != _quotaSeq) return;
      final l10n = AppLocalizations.of(context);
      setState(() {
        _quota = null;
        _quotaError = l10n.cloudImageQuotaUnavailable;
        _quotaLoading = false;
      });
    }
  }

  void _onCloudCdkChanged(String raw) {
    _cdkDebounce?.cancel();
    _cloudSaveSeq++;
    final trimmed = raw.trim();
    setState(() {
      _error = null;
      if (trimmed.isEmpty && _savedCloudCdk == null) {
        _quota = null;
        _quotaError = null;
        _quotaLoading = false;
      }
    });
    if (trimmed.isEmpty) {
      if (_savedCloudCdk != null && _savedCloudCdk!.isNotEmpty) {
        _cdkDebounce = Timer(
          const Duration(milliseconds: 600),
          () => unawaited(_clearSavedIfEmpty()),
        );
      }
      return;
    }
    if (trimmed != _savedCloudCdk) {
      _cdkDebounce = Timer(
        const Duration(milliseconds: 600),
        () => unawaited(_autoSaveCloudCdk(trimmed)),
      );
    }
  }

  void _flushCloudCdkSave() {
    _cdkDebounce?.cancel();
    final trimmed = _cloudCdk.text.trim();
    if (trimmed.isEmpty) {
      if (_savedCloudCdk != null && _savedCloudCdk!.isNotEmpty) {
        unawaited(_clearSavedIfEmpty());
      }
      return;
    }
    if (trimmed != _savedCloudCdk || _error != null) {
      unawaited(_autoSaveCloudCdk(trimmed));
    }
  }

  Future<void> _autoSaveCloudCdk(String cdk) async {
    final seq = ++_cloudSaveSeq;
    _quotaSeq++;
    setState(() {
      _quotaLoading = true;
      _error = null;
      _quotaError = null;
    });
    try {
      final quota = await ref
          .read(imageUploadSettingsProvider.notifier)
          .saveCloudCdk(cdk);
      if (!mounted ||
          seq != _cloudSaveSeq ||
          _mode != ImageUploadMode.flspeakCloud ||
          _cloudCdk.text.trim() != cdk) {
        return;
      }
      final l10n = AppLocalizations.of(context);
      setState(() {
        _savedCloudCdk = cdk;
        _quota = quota;
        _quotaLoading = false;
        _error = null;
      });
      ref
          .read(noticeCenterProvider.notifier)
          .show(l10n.imageHostSaved, tone: NoticeTone.info);
    } on CoreError catch (error) {
      if (!mounted ||
          seq != _cloudSaveSeq ||
          _mode != ImageUploadMode.flspeakCloud ||
          _cloudCdk.text.trim() != cdk) {
        return;
      }
      final message = _describeImageHostError(
        error,
        AppLocalizations.of(context),
      );
      if (_isInlineValidationError(error)) {
        setState(() {
          _quota = null;
          _quotaLoading = false;
          _error = message;
        });
      } else {
        setState(() {
          _quota = null;
          _quotaLoading = false;
          _error = null;
        });
        ref.read(noticeCenterProvider.notifier).show(message);
      }
    } on Exception {
      if (!mounted ||
          seq != _cloudSaveSeq ||
          _mode != ImageUploadMode.flspeakCloud ||
          _cloudCdk.text.trim() != cdk) {
        return;
      }
      setState(() {
        _quotaLoading = false;
        _error = null;
      });
      ref
          .read(noticeCenterProvider.notifier)
          .show(AppLocalizations.of(context).imageHostStorageFailed);
    }
  }

  Future<void> _clearSavedIfEmpty() async {
    if (!mounted ||
        _mode != ImageUploadMode.flspeakCloud ||
        _cloudCdk.text.trim().isNotEmpty ||
        _savedCloudCdk == null) {
      return;
    }
    final seq = ++_cloudSaveSeq;
    _quotaSeq++;
    try {
      await ref.read(imageUploadSettingsProvider.notifier).clearCloudCdk();
      if (!mounted ||
          seq != _cloudSaveSeq ||
          _mode != ImageUploadMode.flspeakCloud ||
          _cloudCdk.text.trim().isNotEmpty) {
        return;
      }
      setState(() {
        _savedCloudCdk = null;
        _quota = null;
        _quotaError = null;
        _quotaLoading = false;
        _error = null;
      });
    } on CoreError catch (error) {
      if (!mounted || seq != _cloudSaveSeq) return;
      ref
          .read(noticeCenterProvider.notifier)
          .show(_describeImageHostError(error, AppLocalizations.of(context)));
    } on Exception {
      if (!mounted || seq != _cloudSaveSeq) return;
      ref
          .read(noticeCenterProvider.notifier)
          .show(AppLocalizations.of(context).imageHostStorageFailed);
    }
  }

  Future<void> _clearCloudCdkInline() async {
    if (_busy) return;
    _cdkDebounce?.cancel();
    _cloudSaveSeq++;
    _quotaSeq++;
    final hadSaved = _savedCloudCdk != null && _savedCloudCdk!.isNotEmpty;
    _cloudCdk.clear();
    setState(() {
      _quota = null;
      _quotaError = null;
      _quotaLoading = false;
      _error = null;
    });
    if (!hadSaved) return;
    setState(() => _busy = true);
    try {
      await ref.read(imageUploadSettingsProvider.notifier).clearCloudCdk();
      if (!mounted) return;
      setState(() => _savedCloudCdk = null);
    } on CoreError catch (error) {
      if (mounted) {
        ref
            .read(noticeCenterProvider.notifier)
            .show(_describeImageHostError(error, AppLocalizations.of(context)));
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

  Future<void> _selectMode(ImageUploadMode mode) async {
    if (_busy || mode == _mode) return;
    switch (mode) {
      case ImageUploadMode.tsServer:
        _cdkDebounce?.cancel();
        _cloudSaveSeq++;
        final previous = _mode;
        setState(() {
          _mode = ImageUploadMode.tsServer;
          _error = null;
          _busy = true;
        });
        try {
          await ref
              .read(imageUploadSettingsProvider.notifier)
              .saveSettings(
                ImageUploadSettings(
                  mode: ImageUploadMode.tsServer,
                  httpPut: _savedHttpPut,
                  cloudCdk: _savedCloudCdk,
                  modeExplicit: true,
                ),
              );
        } on CoreError catch (error) {
          if (mounted) {
            setState(() => _mode = previous);
            ref
                .read(noticeCenterProvider.notifier)
                .show(
                  _describeImageHostError(error, AppLocalizations.of(context)),
                );
          }
        } on Exception {
          if (mounted) {
            setState(() => _mode = previous);
            ref
                .read(noticeCenterProvider.notifier)
                .show(AppLocalizations.of(context).imageHostStorageFailed);
          }
        } finally {
          if (mounted) setState(() => _busy = false);
        }
      case ImageUploadMode.flspeakCloud:
        _cdkDebounce?.cancel();
        _cloudSaveSeq++;
        final previous = _mode;
        final saved = _savedCloudCdk?.trim();
        setState(() {
          _mode = ImageUploadMode.flspeakCloud;
          _error = null;
          _busy = true;
        });
        try {
          if (saved == null || saved.isEmpty) {
            await ref
                .read(imageUploadSettingsProvider.notifier)
                .setMode(ImageUploadMode.flspeakCloud);
            if (!mounted) return;
            ref
                .read(noticeCenterProvider.notifier)
                .show(
                  AppLocalizations.of(context).cloudImageCdkMissingGuide,
                  tone: NoticeTone.info,
                );
          } else {
            final quota = await ref
                .read(imageUploadSettingsProvider.notifier)
                .saveCloudCdk(saved);
            if (!mounted) return;
            setState(() {
              _quota = quota;
              _quotaError = null;
              _quotaLoading = false;
            });
          }
        } on CoreError catch (error) {
          if (!mounted) return;
          final message = _describeImageHostError(
            error,
            AppLocalizations.of(context),
          );
          if (saved != null &&
              saved.isNotEmpty &&
              (error is CoreError_CloudCdkInvalid ||
                  error is CoreError_CloudCdkExpired ||
                  error is CoreError_CloudCdkBlocked)) {
            setState(() => _error = message);
          } else {
            setState(() => _mode = previous);
            ref.read(noticeCenterProvider.notifier).show(message);
          }
        } on Exception {
          if (!mounted) return;
          setState(() => _mode = previous);
          ref
              .read(noticeCenterProvider.notifier)
              .show(AppLocalizations.of(context).imageHostStorageFailed);
        } finally {
          if (mounted) setState(() => _busy = false);
        }
      case ImageUploadMode.customHttpPut:
        _cdkDebounce?.cancel();
        _cloudSaveSeq++;
        setState(() {
          _mode = ImageUploadMode.customHttpPut;
          _error = null;
        });
    }
  }

  Future<void> _saveCurrentMode() async {
    if (_busy || _mode != ImageUploadMode.customHttpPut) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final controller = ref.read(imageUploadSettingsProvider.notifier);
      final l10n = AppLocalizations.of(context);
      final config = ImageHostConfiguration(
        uploadBase: _upload.text.trim(),
        publicBase: _public.text.trim(),
        token: _token.text.trim(),
      );
      final next = ImageUploadSettings(
        mode: ImageUploadMode.customHttpPut,
        httpPut: config,
        cloudCdk: _savedCloudCdk,
        modeExplicit: true,
      );
      await controller.saveSettings(next);
      if (!mounted) return;
      setState(() => _savedHttpPut = config);
      ref
          .read(noticeCenterProvider.notifier)
          .show(l10n.imageHostSaved, tone: NoticeTone.info);
    } on CoreError catch (error) {
      if (mounted) {
        final message = _describeImageHostError(
          error,
          AppLocalizations.of(context),
        );
        if (_isInlineValidationError(error)) {
          setState(() => _error = message);
        } else {
          setState(() => _error = null);
          ref.read(noticeCenterProvider.notifier).show(message);
        }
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

  Future<void> _clearCurrentMode() async {
    if (_busy || _mode != ImageUploadMode.customHttpPut) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref.read(imageUploadSettingsProvider.notifier).saveHttpPut(null);
      if (!mounted) return;
      _upload.clear();
      _public.clear();
      _token.clear();
      setState(() {
        _savedHttpPut = null;
        _mode = ImageUploadMode.tsServer;
        _error = null;
      });
    } on CoreError catch (error) {
      if (mounted) {
        ref
            .read(noticeCenterProvider.notifier)
            .show(_describeImageHostError(error, AppLocalizations.of(context)));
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

  Widget _buildActionsRow(AppLocalizations l10n, {required bool canRemove}) =>
      Wrap(
        alignment: WrapAlignment.end,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 8,
        runSpacing: 8,
        children: [
          if (canRemove)
            TextButton(
              key: const ValueKey('image-host-remove'),
              onPressed: _busy ? null : _clearCurrentMode,
              child: Text(l10n.imageHostRemove),
            ),
          ElasticButton(
            child: FilledButton(
              key: const ValueKey('image-host-save'),
              onPressed: _busy ? null : _saveCurrentMode,
              child: Text(l10n.imageHostSave),
            ),
          ),
        ],
      );

  Widget _buildCloudQuotaCard(BuildContext context, AppLocalizations l10n) {
    final scheme = context.scheme;
    final texts = context.texts;
    final quota = _quota;
    final (statusLabel, chipColor, chipForeground) = switch (quota?.status) {
      'active' => (
        l10n.cloudImageStatusActive,
        scheme.primaryContainer,
        scheme.onPrimaryContainer,
      ),
      'expired' => (
        l10n.cloudImageStatusExpired,
        scheme.tertiaryContainer,
        scheme.onTertiaryContainer,
      ),
      'blocked' => (
        l10n.cloudImageStatusBlocked,
        scheme.errorContainer,
        scheme.onErrorContainer,
      ),
      _ => (
        l10n.cloudImageStatusExpired,
        scheme.surfaceContainerHighest,
        scheme.onSurfaceVariant,
      ),
    };
    final total = quota?.monthlyQuotaBytes ?? 0;
    final used = quota?.usedBytes ?? 0;
    final remaining = math.max(0, total - used);
    final progress = total > 0 ? (used / total).clamp(0.0, 1.0) : 0.0;

    return SurfaceCard(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: quota == null && _quotaLoading
                      ? Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Semantics(
                              label: l10n.cloudImageQuotaRefresh,
                              child: const ActivityIndicator(size: 18),
                            ),
                          ],
                        )
                      : Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            if (quota != null)
                              TonalChip(
                                key: const ValueKey('image-host-cloud-status'),
                                label: statusLabel,
                                color: chipColor,
                                foregroundColor: chipForeground,
                              ),
                            if (quota != null && quota.expiresAt > 0)
                              Text(
                                l10n.cloudImageExpiresAt(
                                  _formatEpochDate(quota.expiresAt),
                                ),
                                key: const ValueKey('image-host-cloud-expires'),
                                style: texts.bodySmall?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                          ],
                        ),
                ),
                IconButton(
                  key: const ValueKey('image-host-cloud-quota-refresh'),
                  onPressed: (_busy || _quotaLoading)
                      ? null
                      : () => unawaited(_loadQuota(_cloudCdk.text)),
                  icon: _quotaLoading && quota != null
                      ? Semantics(
                          label: l10n.cloudImageQuotaRefresh,
                          child: const ActivityIndicator(size: 16),
                        )
                      : Semantics(
                          label: l10n.cloudImageQuotaRefresh,
                          child: GlyphIcon(
                            AppGlyphs.sync,
                            size: 18,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                ),
              ],
            ),
            if (quota != null) ...[
              const SizedBox(height: 10),
              LinearProgressIndicator(value: progress),
              const SizedBox(height: 8),
              Wrap(
                spacing: 12,
                runSpacing: 4,
                children: [
                  Text(
                    l10n.cloudImageQuotaUsage(
                      formatByteSize(used),
                      formatByteSize(total),
                    ),
                    key: const ValueKey('image-host-cloud-usage'),
                    style: texts.bodySmall?.copyWith(color: scheme.onSurface),
                  ),
                  Text(
                    l10n.cloudImageQuotaRemaining(formatByteSize(remaining)),
                    key: const ValueKey('image-host-cloud-remaining'),
                    style: texts.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
              if (quota.periodResetsAt > 0) ...[
                const SizedBox(height: 4),
                Text(
                  l10n.cloudImageQuotaResetsAt(
                    _formatEpochDate(quota.periodResetsAt),
                  ),
                  key: const ValueKey('image-host-cloud-resets'),
                  style: texts.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ],
            if (_quotaError != null && !_quotaLoading) ...[
              if (quota != null) const SizedBox(height: 8),
              Text(
                _quotaError!,
                key: const ValueKey('image-host-cloud-quota-error'),
                style: texts.bodySmall?.copyWith(color: scheme.error),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildCloudSection(BuildContext context, AppLocalizations l10n) {
    final scheme = context.scheme;
    final labelStyle = context.texts.bodyMedium?.copyWith(
      fontSize: 13,
      fontWeight: FontWeight.w500,
    );
    final hasTextOrSaved =
        _cloudCdk.text.isNotEmpty ||
        (_savedCloudCdk != null && _savedCloudCdk!.isNotEmpty);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListHeader(
          key: const ValueKey('image-host-cloud-header'),
          title: l10n.imageUploadModeCloud,
          trailing: TextButton(
            key: const ValueKey('image-host-cloud-get-code'),
            onPressed: _busy
                ? null
                : () => unawaited(
                    ref.read(externalUrlOpenerProvider)(flspeakSponsorUrl),
                  ),
            child: Text(l10n.cloudImageGetCode),
          ),
        ),
        SurfaceCard(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(l10n.cloudImageCdkLabel, style: labelStyle),
                const SizedBox(height: 6),
                ListenableBuilder(
                  listenable: _cloudCdkFocus,
                  builder: (context, _) {
                    final prismScheme = PrismTheme.of(context).colorScheme;
                    final focused = _cloudCdkFocus.hasFocus && !_busy;
                    final hasError = _error != null;
                    final borderColor = hasError
                        ? prismScheme.error
                        : focused
                        ? prismScheme.primary
                        : prismScheme.outline;
                    return DecoratedBox(
                      decoration: ShapeDecoration(
                        color: prismScheme.surfaceContainer,
                        shape: AppShape.md.copyWith(
                          side: BorderSide(
                            color: borderColor,
                            width: focused ? 2 : 1,
                          ),
                        ),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Semantics(
                              label: l10n.cloudImageCdkLabel,
                              child: TextField(
                                key: const ValueKey('image-host-cloud-cdk'),
                                controller: _cloudCdk,
                                focusNode: _cloudCdkFocus,
                                enabled: !_busy,
                                obscureText: _obscureCdk,
                                autocorrect: false,
                                enableSuggestions: false,
                                onChanged: _onCloudCdkChanged,
                                onSubmitted: (_) => _flushCloudCdkSave(),
                                decoration: InputDecoration(
                                  hintText: l10n.cloudImageCdkHint,
                                  filled: false,
                                  hoverColor: Colors.transparent,
                                  border: const NoInputBorder(),
                                  enabledBorder: const NoInputBorder(),
                                  focusedBorder: const NoInputBorder(),
                                  disabledBorder: const NoInputBorder(),
                                  errorBorder: const NoInputBorder(),
                                  focusedErrorBorder: const NoInputBorder(),
                                  contentPadding:
                                      const EdgeInsetsDirectional.fromSTEB(
                                        16,
                                        16,
                                        8,
                                        16,
                                      ),
                                ),
                              ),
                            ),
                          ),
                          Padding(
                            padding: const EdgeInsetsDirectional.only(end: 6),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton(
                                  key: const ValueKey(
                                    'image-host-cloud-cdk-visibility',
                                  ),
                                  semanticLabel: _obscureCdk
                                      ? l10n.cloudImageShowCode
                                      : l10n.cloudImageHideCode,
                                  onPressed: _busy
                                      ? null
                                      : () => setState(
                                          () => _obscureCdk = !_obscureCdk,
                                        ),
                                  icon: Icon(
                                    _obscureCdk
                                        ? Icons.visibility_outlined
                                        : Icons.visibility_off_outlined,
                                    size: 18,
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                                if (hasTextOrSaved)
                                  IconButton(
                                    key: const ValueKey(
                                      'image-host-cloud-cdk-clear',
                                    ),
                                    semanticLabel: l10n.cloudImageClearCode,
                                    onPressed: _busy
                                        ? null
                                        : () =>
                                              unawaited(_clearCloudCdkInline()),
                                    icon: GlyphIcon(
                                      Glyphs.close,
                                      size: 16,
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
                if (_error != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    _error!,
                    key: const ValueKey('image-host-cloud-error'),
                    style: TextStyle(color: scheme.error),
                  ),
                ],
              ],
            ),
          ),
        ),
        if (_quotaLoading || _quota != null || _quotaError != null) ...[
          const SizedBox(height: 12),
          _buildCloudQuotaCard(context, l10n),
        ],
      ],
    );
  }

  Widget _buildHttpPutSection(BuildContext context, AppLocalizations l10n) {
    final labelStyle = context.texts.bodyMedium?.copyWith(
      fontSize: 13,
      fontWeight: FontWeight.w500,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListHeader(
          key: const ValueKey('image-host-http-header'),
          title: l10n.imageUploadModeHttpPut,
        ),
        SurfaceCard(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(l10n.imageHostUploadBase, style: labelStyle),
                const SizedBox(height: 6),
                Semantics(
                  label: l10n.imageHostUploadBase,
                  child: TextField(
                    key: const ValueKey('image-host-http-upload'),
                    controller: _upload,
                    enabled: !_busy,
                    autocorrect: false,
                    decoration: InputDecoration(
                      hintText: l10n.imageHostUploadHint,
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Text(l10n.imageHostPublicBase, style: labelStyle),
                const SizedBox(height: 6),
                Semantics(
                  label: l10n.imageHostPublicBase,
                  child: TextField(
                    key: const ValueKey('image-host-http-public'),
                    controller: _public,
                    enabled: !_busy,
                    autocorrect: false,
                    decoration: InputDecoration(
                      hintText: l10n.imageHostPublicHint,
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Text(l10n.imageHostToken, style: labelStyle),
                const SizedBox(height: 6),
                Semantics(
                  label: l10n.imageHostToken,
                  child: TextField(
                    key: const ValueKey('image-host-http-token'),
                    controller: _token,
                    enabled: !_busy,
                    obscureText: true,
                    autocorrect: false,
                    enableSuggestions: false,
                    decoration: const InputDecoration(),
                  ),
                ),
                if (_error != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    _error!,
                    key: const ValueKey('image-host-http-error'),
                    style: TextStyle(color: context.scheme.error),
                  ),
                ],
                const SizedBox(height: 16),
                _buildActionsRow(l10n, canRemove: _savedHttpPut != null),
              ],
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final settings = ref.watch(imageUploadSettingsProvider);
    return settings.when(
      loading: () => const Padding(
        padding: EdgeInsets.symmetric(vertical: 32),
        child: Center(child: ActivityIndicator(size: 36)),
      ),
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
          _savedCloudCdk = value.cloudCdk;
          _upload.text = value.httpPut?.uploadBase ?? '';
          _public.text = value.httpPut?.publicBase ?? '';
          _token.text = value.httpPut?.token ?? '';
          _cloudCdk.text = value.cloudCdk ?? '';
          if (!_quotaAutoLoaded &&
              _mode == ImageUploadMode.flspeakCloud &&
              _savedCloudCdk != null &&
              _savedCloudCdk!.isNotEmpty) {
            _quotaAutoLoaded = true;
            final cdk = _savedCloudCdk!;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) {
                unawaited(_loadQuota(cdk));
              }
            });
          }
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            generateSection(
              title: l10n.imageUploadService,
              items: [
                SettingsOptionsTile<ImageUploadMode>(
                  key: const ValueKey('image-host-mode'),
                  title: l10n.imageUploadModeLabel,
                  icon: Icons.cloud_upload_outlined,
                  options: const [
                    ImageUploadMode.flspeakCloud,
                    ImageUploadMode.tsServer,
                    ImageUploadMode.customHttpPut,
                  ],
                  value: _mode,
                  textBuilder: (mode) => _modeLabel(mode, l10n),
                  onChanged: (mode) => unawaited(_selectMode(mode)),
                ),
              ],
            ),
            ...switch (_mode) {
              ImageUploadMode.tsServer => const <Widget>[],
              ImageUploadMode.flspeakCloud => [
                _buildCloudSection(context, l10n),
              ],
              ImageUploadMode.customHttpPut => [
                _buildHttpPutSection(context, l10n),
              ],
            },
          ],
        );
      },
    );
  }
}
