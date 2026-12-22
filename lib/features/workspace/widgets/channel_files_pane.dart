import 'dart:async' show unawaited;

import 'package:file_selector/file_selector.dart';
import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart'
    hide
        ButtonStyle,
        FilledButton,
        IconButton,
        InputDecoration,
        LinearProgressIndicator,
        OutlinedButton,
        PopupMenuItem,
        Switch,
        TextButton,
        TextField;

import '../../../core/models.dart';
import '../../../core/notices.dart';
import '../../../core/platform/file_drop.dart';
import '../../../core/providers.dart';
import '../../../l10n/app_localizations.dart';
import '../../../theme/app_theme.dart';
import '../../../widgets/common.dart';
import '../../../widgets/prism.dart';

/// 本地文件多选回调；测试可覆盖以避免弹出系统文件选择器。
final channelFilePickerProvider = Provider<Future<List<String>> Function()>(
  (ref) => () async {
    final files = await openFiles();
    return [
      for (final file in files)
        if (file.path.isNotEmpty) file.path,
    ];
  },
);

String _localFileName(String localPath) {
  final normalized = localPath.replaceAll(r'\', '/');
  final idx = normalized.lastIndexOf('/');
  return idx < 0 ? normalized : normalized.substring(idx + 1);
}

String _remoteFileName(String remotePath) {
  final trimmed = remotePath.endsWith('/') && remotePath.length > 1
      ? remotePath.substring(0, remotePath.length - 1)
      : remotePath;
  final idx = trimmed.lastIndexOf('/');
  return idx < 0 ? trimmed : trimmed.substring(idx + 1);
}

String _joinRemotePath(String dir, String name) {
  final cleanDir = dir.endsWith('/') ? dir : '$dir/';
  return '$cleanDir$name';
}

bool _isValidEntryName(String raw) {
  final name = raw.trim();
  if (name.isEmpty || name == '.' || name == '..') return false;
  if (name.contains('/') || name.contains(r'\')) return false;
  return !name.codeUnits.any((c) => c < 0x20 || c == 0x7F);
}

class ChannelFilesPane extends ConsumerStatefulWidget {
  const ChannelFilesPane({required this.channelId, super.key});

  final int channelId;

  @override
  ConsumerState<ChannelFilesPane> createState() => _ChannelFilesPaneState();
}

class _ChannelFilesPaneState extends ConsumerState<ChannelFilesPane> {
  final _password = TextEditingController();
  final ValueNotifier<bool> _draggingOver = ValueNotifier<bool>(false);
  String _path = '/';
  List<ChannelFileView> _files = [];
  bool _loading = true;
  bool _failed = false;
  bool _passwordRequired = false;
  bool _mutating = false;
  int _loadRevision = 0;
  late final _epoch = ref.read(sessionViewProvider).connectionEpoch;

  @override
  void initState() {
    super.initState();
    unawaited(_load(initial: true));
  }

  @override
  void dispose() {
    _draggingOver.dispose();
    _password.dispose();
    super.dispose();
  }

  bool get _available {
    final view = ref.read(sessionViewProvider);
    return view.connected && view.connectionEpoch == _epoch;
  }

  Future<void> _load({bool initial = false}) async {
    if (!mounted || !_available) return;
    final revision = ++_loadRevision;
    bool current() => mounted && _available && revision == _loadRevision;
    if (!initial) {
      setState(() {
        _loading = true;
        _failed = false;
      });
    }
    try {
      final files = await ref
          .read(coreSessionProvider)
          .listFiles(
            channelId: widget.channelId,
            path: _path,
            password: _password.text,
          );
      if (current()) {
        setState(() {
          _files = List<ChannelFileView>.of(files)
            ..sort(
              (a, b) => a.directory == b.directory
                  ? a.name.compareTo(b.name)
                  : a.directory
                  ? -1
                  : 1,
            );
          _passwordRequired = false;
        });
      }
    } on CoreError_ChannelPasswordRequired {
      if (current()) setState(() => _passwordRequired = true);
    } on CoreError catch (error) {
      if (mounted && current()) {
        setState(() => _failed = true);
        ref
            .read(noticeCenterProvider.notifier)
            .show(describeCoreError(error, AppLocalizations.of(context)));
      }
    } finally {
      if (current()) setState(() => _loading = false);
    }
  }

  Future<void> _download(ChannelFileView file) async {
    if (!_available) return;
    try {
      await ref
          .read(sessionViewProvider.notifier)
          .saveChannelFile(
            widget.channelId,
            file.path,
            file.name,
            password: _password.text,
          );
    } on CoreError_ChannelPasswordRequired {
      if (mounted) setState(() => _passwordRequired = true);
    }
  }

  Future<bool> _confirmOverwrite(String fileName) async {
    final l10n = AppLocalizations.of(context);
    final confirmed = await showAppModal<bool>(
      context,
      title: l10n.fileOverwriteTitle,
      description: l10n.fileOverwriteBody(fileName),
      builder: (_) => const SizedBox.shrink(),
      footer: (dialogContext) => ModalActionBar(
        actions: [
          ModalAction(
            key: const ValueKey('file-overwrite-cancel'),
            label: l10n.commonCancel,
            onPressed: () => Navigator.of(dialogContext).pop(false),
          ),
          ModalAction(
            key: const ValueKey('file-overwrite-confirm'),
            label: l10n.fileOverwriteConfirm,
            tone: ModalActionTone.primary,
            onPressed: () => Navigator.of(dialogContext).pop(true),
          ),
        ],
      ),
    );
    return confirmed ?? false;
  }

  Future<void> _uploadLocalFiles(List<String> localPaths) async {
    if (localPaths.isEmpty || !_available || !mounted) return;
    var anyUploaded = false;
    final controller = ref.read(sessionViewProvider.notifier);
    for (final localPath in localPaths) {
      if (!mounted || !_available) break;
      final fileName = _localFileName(localPath);
      if (!_isValidEntryName(fileName)) continue;
      final remotePath = _joinRemotePath(_path, fileName);
      var overwrite = false;
      final existsLocally = _files.any(
        (entry) => !entry.directory && entry.name == fileName,
      );
      if (existsLocally) {
        overwrite = await _confirmOverwrite(fileName);
        if (!overwrite || !mounted || !_available) continue;
      }
      try {
        final ok = await controller.uploadChannelFile(
          widget.channelId,
          localPath,
          remotePath,
          password: _password.text,
          overwrite: overwrite,
        );
        if (ok) anyUploaded = true;
      } on CoreError_FileAlreadyExists {
        if (!mounted || !_available) break;
        final replace = await _confirmOverwrite(fileName);
        if (!replace || !mounted || !_available) continue;
        try {
          final ok = await controller.uploadChannelFile(
            widget.channelId,
            localPath,
            remotePath,
            password: _password.text,
            overwrite: true,
          );
          if (ok) anyUploaded = true;
        } on CoreError_ChannelPasswordRequired {
          if (mounted) setState(() => _passwordRequired = true);
          break;
        } on CoreError_FileAlreadyExists {
          // Replaced explicitly; ignore unlikely race.
        }
      } on CoreError_ChannelPasswordRequired {
        if (mounted) setState(() => _passwordRequired = true);
        break;
      }
    }
    if (anyUploaded && mounted && _available) {
      await _load();
    }
  }

  Future<void> _pickAndUpload() async {
    if (!_available) return;
    final paths = await ref.read(channelFilePickerProvider)();
    if (!mounted || paths.isEmpty) return;
    await _uploadLocalFiles(paths);
  }

  Future<void> _handleDroppedPaths(List<String> rawPaths) async {
    try {
      if (!mounted || !_available) return;
      final l10n = AppLocalizations.of(context);
      final validated = validateDroppedFilePaths(rawPaths);
      if (validated.rejectedDirectories > 0) {
        ref
            .read(noticeCenterProvider.notifier)
            .show(
              l10n.fileDropDirectoriesUnsupported(
                validated.rejectedDirectories,
              ),
              tone: NoticeTone.info,
            );
      }
      if (validated.rejectedInvalid > 0) {
        ref
            .read(noticeCenterProvider.notifier)
            .show(
              l10n.fileDropInvalidSkipped(validated.rejectedInvalid),
              tone: NoticeTone.info,
            );
      }
      if (validated.files.isNotEmpty) {
        await _uploadLocalFiles(validated.files);
      }
    } finally {
      unawaited(
        ref.read(desktopFileDropChannelProvider).releasePaths(rawPaths),
      );
    }
  }

  Future<void> _promptCreateDirectory() async {
    if (!_available || _mutating) return;
    final l10n = AppLocalizations.of(context);
    final name = await _showNameInputModal(
      title: l10n.fileNewFolderTitle,
      hintText: l10n.fileNewFolderHint,
      confirmLabel: l10n.fileNewFolderConfirm,
    );
    if (name == null || !mounted || !_available) return;
    setState(() => _mutating = true);
    try {
      final created = await ref
          .read(sessionViewProvider.notifier)
          .createChannelDirectory(
            widget.channelId,
            _joinRemotePath(_path, name),
            password: _password.text,
          );
      if (created && mounted && _available) {
        await _load();
      }
    } on CoreError_ChannelPasswordRequired {
      if (mounted) setState(() => _passwordRequired = true);
    } finally {
      if (mounted) setState(() => _mutating = false);
    }
  }

  Future<void> _promptRename(ChannelFileView entry) async {
    if (!_available || _mutating) return;
    final l10n = AppLocalizations.of(context);
    final nextName = await _showNameInputModal(
      title: l10n.fileRenameTitle,
      hintText: l10n.fileRenameHint,
      confirmLabel: l10n.fileRenameConfirm,
      initialValue: entry.name,
    );
    if (nextName == null || nextName == entry.name || !mounted || !_available) {
      return;
    }
    setState(() => _mutating = true);
    try {
      final result = await ref
          .read(sessionViewProvider.notifier)
          .renameChannelFile(
            widget.channelId,
            entry.path,
            _joinRemotePath(_path, nextName),
            isDirectory: entry.directory,
            password: _password.text,
          );
      if (result != null && mounted) {
        _reportBatchOutcome(result);
      }
    } on CoreError_ChannelPasswordRequired {
      if (mounted) setState(() => _passwordRequired = true);
    } finally {
      if (mounted) {
        setState(() => _mutating = false);
        if (_available && !_passwordRequired) {
          await _load();
        }
      }
    }
  }

  Future<void> _promptDelete(ChannelFileView entry) async {
    if (!_available || _mutating) return;
    final l10n = AppLocalizations.of(context);
    String description = l10n.fileDeleteBody;
    if (entry.directory) {
      setState(() => _mutating = true);
      try {
        final summary = await ref
            .read(sessionViewProvider.notifier)
            .inspectChannelDirectory(
              widget.channelId,
              entry.path,
              password: _password.text,
            );
        if (!mounted) return;
        if (summary == null) return;
        description = summary.fileCount > 0
            ? l10n.fileDeleteDirBody(
                summary.fileCount,
                formatByteSize(summary.totalBytes),
              )
            : l10n.fileDeleteBody;
      } on CoreError_ChannelPasswordRequired {
        if (mounted) setState(() => _passwordRequired = true);
        return;
      } finally {
        if (mounted) setState(() => _mutating = false);
      }
    }
    if (!mounted || !_available) return;
    final confirmed = await showAppModal<bool>(
      context,
      title: l10n.fileDeleteTitle(entry.name),
      description: description,
      builder: (_) => const SizedBox.shrink(),
      footer: (dialogContext) => ModalActionBar(
        actions: [
          ModalAction(
            key: const ValueKey('file-delete-cancel'),
            label: l10n.commonCancel,
            onPressed: () => Navigator.of(dialogContext).pop(false),
          ),
          ModalAction(
            key: const ValueKey('file-delete-confirm'),
            label: l10n.fileDeleteConfirm,
            tone: ModalActionTone.destructive,
            onPressed: () => Navigator.of(dialogContext).pop(true),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted || !_available) return;
    setState(() => _mutating = true);
    try {
      final result = await ref
          .read(sessionViewProvider.notifier)
          .deleteChannelFile(
            widget.channelId,
            entry.path,
            isDirectory: entry.directory,
            password: _password.text,
          );
      if (result != null && mounted) {
        _reportBatchOutcome(result);
      }
    } on CoreError_ChannelPasswordRequired {
      if (mounted) setState(() => _passwordRequired = true);
    } finally {
      if (mounted) {
        setState(() => _mutating = false);
        if (_available && !_passwordRequired) {
          await _load();
        }
      }
    }
  }

  void _reportBatchOutcome(BatchFileOperationView result) {
    final l10n = AppLocalizations.of(context);
    if (result.cancelled) {
      ref
          .read(noticeCenterProvider.notifier)
          .show(
            l10n.fileBatchCancelled(result.succeeded),
            tone: NoticeTone.info,
          );
    } else if (result.failed > 0) {
      ref
          .read(noticeCenterProvider.notifier)
          .show(l10n.fileBatchPartialFailure(result.succeeded, result.failed));
    }
  }

  Future<String?> _showNameInputModal({
    required String title,
    required String hintText,
    required String confirmLabel,
    String initialValue = '',
  }) {
    final l10n = AppLocalizations.of(context);
    return showAppModal<String>(
      context,
      title: title,
      builder: (dialogContext) => _EntryNameForm(
        initialValue: initialValue,
        hintText: hintText,
        cancelLabel: l10n.commonCancel,
        confirmLabel: confirmLabel,
        invalidMessage: l10n.fileInvalidPath,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final accessAsync = ref.watch(channelFileAccessProvider(widget.channelId));
    final access =
        accessAsync.value ?? const ChannelFileAccessView(canBrowse: true);
    final canInteract = _available && !_loading && !_passwordRequired;
    final canUpload = canInteract && access.canUpload;
    final showS3FolderHint =
        !access.supportsCreateDirectory && access.canUpload;
    final showCreateFolder =
        (access.supportsCreateDirectory && access.canCreateDirectory) ||
        showS3FolderHint;

    final fileListBody = _loading
        ? const SizedBox.shrink()
        : _passwordRequired
        ? Center(
            child: Text(
              l10n.channelPasswordTitle,
              key: const ValueKey('file-password-required'),
            ),
          )
        : _failed
        ? Center(
            child: TextButton(onPressed: _load, child: Text(l10n.commonRetry)),
          )
        : _files.isEmpty
        ? Center(
            child: Text(
              l10n.fileListEmpty,
              key: const ValueKey('file-list-empty'),
            ),
          )
        : PrismListView(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            estimatedItemExtent: 56,
            itemCount: _files.length,
            itemBuilder: (context, index) {
              final file = _files[index];
              final menuItems = <PopupMenuItem>[
                if (!file.directory && access.canDownload)
                  PopupMenuItem(
                    label: l10n.fileDownload,
                    onPressed: _available ? () => _download(file) : null,
                  ),
                if (access.canRename)
                  PopupMenuItem(
                    glyph: AppGlyphs.edit,
                    label: l10n.fileRename,
                    onPressed: _available && !_mutating
                        ? () => _promptRename(file)
                        : null,
                  ),
                if (access.canDelete)
                  PopupMenuItem(
                    glyph: AppGlyphs.delete,
                    label: l10n.fileDelete,
                    danger: true,
                    onPressed: _available && !_mutating
                        ? () => _promptDelete(file)
                        : null,
                  ),
              ];
              final overflowItems = <PopupMenuItem>[
                if (access.canRename)
                  PopupMenuItem(
                    glyph: AppGlyphs.edit,
                    label: l10n.fileRename,
                    onPressed: _available && !_mutating
                        ? () => _promptRename(file)
                        : null,
                  ),
                if (access.canDelete)
                  PopupMenuItem(
                    glyph: AppGlyphs.delete,
                    label: l10n.fileDelete,
                    danger: true,
                    onPressed: _available && !_mutating
                        ? () => _promptDelete(file)
                        : null,
                  ),
              ];
              final trailingWidgets = <Widget>[
                if (!file.directory && access.canDownload)
                  IconButton(
                    onPressed: !_available ? null : () => _download(file),
                    icon: Icon(
                      Icons.download_rounded,
                      semanticLabel: l10n.fileDownload,
                    ),
                  ),
                if (overflowItems.isNotEmpty)
                  PopupAnchor(
                    bare: true,
                    targetBuilder: (open) => IconButton(
                      onPressed: _available && !_mutating ? open : null,
                      icon: Icon(
                        Icons.more_horiz_rounded,
                        semanticLabel: l10n.fileMoreActions,
                      ),
                    ),
                    popupBuilder: (_) => PopupMenu(items: overflowItems),
                  ),
              ];
              final row = ListRow(
                leading: Icon(
                  file.directory
                      ? Icons.folder_outlined
                      : Icons.insert_drive_file_outlined,
                ),
                title: Text(file.name),
                subtitle: file.directory
                    ? null
                    : Text(formatByteSize(file.size)),
                trailing: trailingWidgets.isEmpty
                    ? null
                    : Row(
                        mainAxisSize: MainAxisSize.min,
                        children: trailingWidgets,
                      ),
              );
              final interactiveRow = file.directory
                  ? AnimatedInkWell(
                      customBorder: AppShape.md,
                      onTap: _loading
                          ? null
                          : () {
                              setState(() => _path = file.path);
                              _load();
                            },
                      child: row,
                    )
                  : row;
              if (menuItems.isEmpty) return interactiveRow;
              return ContextMenuRegion(
                menuItems: menuItems,
                child: interactiveRow,
              );
            },
          );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              ElasticButton(
                child: IconButton(
                  onPressed: _path == '/' || _loading
                      ? null
                      : () {
                          setState(
                            () => _path =
                                _path
                                    .substring(0, _path.lastIndexOf('/'))
                                    .isEmpty
                                ? '/'
                                : _path.substring(0, _path.lastIndexOf('/')),
                          );
                          _load();
                        },
                  icon: Icon(
                    Icons.arrow_upward_rounded,
                    semanticLabel: l10n.fileParent,
                  ),
                ),
              ),
              Expanded(
                child: Text(
                  _path,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (access.canUpload)
                ElasticButton(
                  child: IconButton(
                    onPressed: canUpload ? _pickAndUpload : null,
                    icon: Icon(
                      Icons.upload_file_rounded,
                      semanticLabel: l10n.fileUpload,
                    ),
                  ),
                ),
              if (showCreateFolder)
                ElasticButton(
                  child: IconButton(
                    onPressed: !canInteract || _mutating
                        ? null
                        : showS3FolderHint
                        ? () => ref
                              .read(noticeCenterProvider.notifier)
                              .show(
                                l10n.fileNewFolderUnsupported,
                                tone: NoticeTone.info,
                              )
                        : _promptCreateDirectory,
                    icon: Icon(
                      Icons.create_new_folder_outlined,
                      color: showS3FolderHint
                          ? context.scheme.onSurfaceVariant
                          : null,
                      semanticLabel: showS3FolderHint
                          ? '${l10n.fileNewFolder}: ${l10n.fileNewFolderUnsupported}'
                          : l10n.fileNewFolder,
                    ),
                  ),
                ),
              ElasticButton(
                child: IconButton(
                  onPressed: _loading ? null : _load,
                  icon: Icon(
                    Icons.refresh_rounded,
                    semanticLabel: l10n.commonRetry,
                  ),
                ),
              ),
            ],
          ),
        ),
        if (_passwordRequired)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    key: const ValueKey('file-password-field'),
                    controller: _password,
                    obscureText: true,
                    autocorrect: false,
                    enableSuggestions: false,
                    decoration: InputDecoration(
                      hintText: l10n.channelPasswordLabel,
                    ),
                    onSubmitted: (_) => _load(),
                  ),
                ),
                const SizedBox(width: 12),
                FilledButton(
                  key: const ValueKey('file-unlock-button'),
                  onPressed: _loading ? null : _load,
                  child: Text(l10n.fileUnlock),
                ),
              ],
            ),
          ),
        if (_loading || _mutating) const LinearProgressIndicator(),
        _ChannelTransfersPanel(epoch: _epoch, channelId: widget.channelId),
        Expanded(
          child: FileDropTarget(
            enabled: canUpload,
            onDraggingChanged: (value) => _draggingOver.value = value,
            onFilesDropped: _handleDroppedPaths,
            child: Stack(
              fit: StackFit.expand,
              children: [
                fileListBody,
                ValueListenableBuilder<bool>(
                  valueListenable: _draggingOver,
                  builder: (context, isDraggingOver, _) => isDraggingOver
                      ? _DropHighlightOverlay(
                          key: const ValueKey('file-drop-hint'),
                          label: l10n.fileDropHint,
                        )
                      : const SizedBox.shrink(),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _DropHighlightOverlay extends StatelessWidget {
  const _DropHighlightOverlay({super.key, required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    final reducedMotion = MediaQuery.disableAnimationsOf(context);
    final overlay = IgnorePointer(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: DecoratedBox(
          decoration: ShapeDecoration(
            color: scheme.primaryContainer.withValues(alpha: 0.72),
            shape: RoundedSuperellipseBorder(
              borderRadius: Radii.mediumAll,
              side: BorderSide(color: scheme.primary, width: 2),
            ),
          ),
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.upload_file_rounded,
                  size: IconSizes.display,
                  color: scheme.onPrimaryContainer,
                ),
                const SizedBox(height: 8),
                Text(
                  label,
                  style: context.texts.titleSmall?.copyWith(
                    color: scheme.onPrimaryContainer,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (reducedMotion) return overlay;
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 140),
      child: overlay,
    );
  }
}

/// 隔离于文件列表之外的传输队列面板：仅在传输 ID 集合增减时重建，
/// 200ms 进度更新全部下沉至叶节点 [_TransferProgressRow]。
class _ChannelTransfersPanel extends ConsumerWidget {
  const _ChannelTransfersPanel({required this.epoch, required this.channelId});

  final int epoch;
  final int channelId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (transferIds, hasPendingDownload) = ref.watch(
      sessionViewProvider.select((view) {
        final key = (epoch, channelId);
        return (
          view.channelTransferIds[key] ?? const <int>[],
          view.activeFileDownloads.containsKey(key),
        );
      }),
    );
    if (transferIds.isEmpty) {
      if (hasPendingDownload) {
        return const LinearProgressIndicator();
      }
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final id in transferIds)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: _TransferProgressRow(
                key: ValueKey('channel-transfer-$id'),
                transferId: id,
              ),
            ),
        ],
      ),
    );
  }
}

class _TransferProgressRow extends ConsumerWidget {
  const _TransferProgressRow({required this.transferId, super.key});

  final int transferId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final transfer = ref.watch(
      sessionViewProvider.select((view) => view.transfers[transferId]),
    );
    if (transfer == null) return const SizedBox.shrink();
    final l10n = AppLocalizations.of(context);
    final scheme = context.scheme;
    final progress = transfer.total > 0
        ? (transfer.transferred / transfer.total).clamp(0.0, 1.0)
        : null;
    final fileName = _remoteFileName(transfer.remotePath);
    final progressText = transfer.total > 0
        ? '${formatByteSize(transfer.transferred)} / ${formatByteSize(transfer.total)}'
        : formatByteSize(transfer.transferred);

    return RepaintBoundary(
      child: SurfaceCard(
        shape: AppShape.sm,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(
                    transfer.direction == CoreTransferDirection.upload
                        ? Icons.upload_rounded
                        : Icons.download_rounded,
                    size: IconSizes.medium,
                    color: scheme.primary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      fileName.isEmpty ? transfer.remotePath : fileName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.texts.bodySmall?.copyWith(
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    progressText,
                    style: context.texts.labelSmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                  IconButton(
                    onPressed: () => ref
                        .read(sessionViewProvider.notifier)
                        .cancelFileTransfer(transferId),
                    icon: Icon(
                      Icons.close_rounded,
                      size: IconSizes.medium,
                      semanticLabel: l10n.fileTransferCancel,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              LinearProgressIndicator(value: progress),
            ],
          ),
        ),
      ),
    );
  }
}

class _EntryNameForm extends StatefulWidget {
  const _EntryNameForm({
    required this.initialValue,
    required this.hintText,
    required this.cancelLabel,
    required this.confirmLabel,
    required this.invalidMessage,
  });

  final String initialValue;
  final String hintText;
  final String cancelLabel;
  final String confirmLabel;
  final String invalidMessage;

  @override
  State<_EntryNameForm> createState() => _EntryNameFormState();
}

class _EntryNameFormState extends State<_EntryNameForm> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialValue,
  );
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final value = _controller.text.trim();
    if (!_isValidEntryName(value)) {
      setState(() => _error = widget.invalidMessage);
      return;
    }
    Navigator.of(context).pop(value);
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          key: const ValueKey('file-name-field'),
          controller: _controller,
          autofocus: true,
          autocorrect: false,
          decoration: InputDecoration(hintText: widget.hintText),
          onSubmitted: (_) => _submit(),
        ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(_error!, style: TextStyle(color: context.scheme.error)),
          ),
        const SizedBox(height: 16),
        ModalActionBar(
          actions: [
            ModalAction(
              key: const ValueKey('file-name-cancel'),
              label: widget.cancelLabel,
              onPressed: () => Navigator.of(context).pop(),
            ),
            ModalAction(
              key: const ValueKey('file-name-confirm'),
              label: widget.confirmLabel,
              tone: ModalActionTone.primary,
              onPressed: _submit,
            ),
          ],
        ),
      ],
    );
  }
}
