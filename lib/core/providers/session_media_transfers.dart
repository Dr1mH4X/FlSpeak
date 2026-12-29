part of '../providers.dart';

mixin _SessionMediaTransfersMixin on _SessionControllerBase {
  /// 上传可能跨越服务器/频道切换；发送闭包绑定用户发起操作时的目标。
  Future<bool> Function(String) prepareMessageSender() {
    final target = _messageDestination;
    return (text) {
      if (!ref.mounted) return Future.value(false);
      if (target != _messageDestination) {
        _notify(ref.read(appLocalizationsProvider).chatDestinationChanged);
        return Future.value(false);
      }
      return sendMessage(text);
    };
  }

  Object get _messageDestination => (
    state.activeServerId,
    state.connectionEpoch,
    state.chatScope,
    state.chatScope == ChatScope.direct
        ? (state.directRecipientUid, state.directRecipient?.id)
        : state.chatScope == ChatScope.channel
        ? state.selfChannelId
        : null,
  );

  Future<String?> uploadChatImage(
    Uint8List bytes, {
    ImageUploadProgressCallback? onProgress,
  }) async {
    final l10n = ref.read(appLocalizationsProvider);
    ref.read(activeChatImageUploadsProvider.notifier).increment();
    try {
      final settings = await ref.read(imageUploadSettingsProvider.future);
      if (!ref.mounted) return null;
      final ChatImageUploader uploader;
      switch (settings.mode) {
        case ImageUploadMode.tsServer:
          final channelId = state.selfChannelId;
          if (!state.connected ||
              state.chatScope != ChatScope.channel ||
              channelId == null) {
            _notify(l10n.chatImageTsChannelOnly);
            return null;
          }
          uploader = TsServerChatImageUploader(
            core: ref.read(coreSessionProvider),
            channelId: channelId,
          );
        case ImageUploadMode.flspeakCloud:
          final cdk = settings.cloudCdk?.trim() ?? '';
          if (cdk.isEmpty) {
            _notify(
              l10n.cloudImageCdkRequired,
              tone: NoticeTone.info,
              action: NoticeAction.openImageUploadSettings,
            );
            return null;
          }
          uploader = CloudChatImageUploader(
            cdk,
            onQuotaUpdated: (quota) {
              if (!ref.mounted) return;
              if (ref
                  .read(cloudQuotaWarningTrackerProvider)
                  .shouldNotifyLowQuota(cdk, quota)) {
                final remaining = quota.monthlyQuotaBytes > quota.usedBytes
                    ? quota.monthlyQuotaBytes - quota.usedBytes
                    : 0;
                _notify(
                  l10n.cloudImageQuotaLowWarning(formatByteSize(remaining)),
                  tone: NoticeTone.warning,
                  action: NoticeAction.openImageUploadSettings,
                );
              }
            },
          );
        case ImageUploadMode.customHttpPut:
          final config = settings.httpPut;
          if (config == null) {
            _notify(
              l10n.imageHostRequired,
              action: NoticeAction.openImageUploadSettings,
            );
            return null;
          }
          uploader = HttpPutChatImageUploader(config);
      }
      return await uploader.upload(bytes, onProgress: onProgress);
    } on CoreError catch (error) {
      if (ref.mounted) {
        switch (error) {
          case CoreError_CloudQuotaExceeded() || CoreError_CloudDailyIpLimit():
            _notify(
              describeCoreError(error, l10n),
              tone: NoticeTone.warning,
              action: NoticeAction.openImageUploadSettings,
            );
          default:
            _notifyCoreError(error);
        }
      }
      return null;
    } on Exception {
      if (ref.mounted) _notify(l10n.imageHostStorageFailed);
      return null;
    } finally {
      if (ref.mounted) {
        ref.read(activeChatImageUploadsProvider.notifier).decrement();
      }
    }
  }

  /// 上传当前服务器上的自己的头像；错误由 `_run` 统一转成 NoticeCenter 文案。
  Future<bool> uploadAvatar(Uint8List bytes) async {
    final targetIdentityId =
        state.connectedIdentityId ?? state.activeIdentityId;
    final saved = await _run(
      () => ref.read(coreSessionProvider).uploadAvatar(bytes: bytes),
    );
    if (saved && ref.mounted) {
      _bumpSelfAvatarSnapshotRevision(targetIdentityId);
    }
    return saved;
  }

  /// 删除当前服务器上的自己的头像。
  Future<bool> deleteAvatar() async {
    final targetIdentityId =
        state.connectedIdentityId ?? state.activeIdentityId;
    final deleted = await _run(
      () => ref.read(coreSessionProvider).deleteAvatar(),
    );
    if (deleted && ref.mounted) {
      _bumpSelfAvatarSnapshotRevision(targetIdentityId);
    }
    return deleted;
  }

  void _bumpSelfAvatarSnapshotRevision(String? targetIdentityId) {
    final resolvedId =
        targetIdentityId ?? state.connectedIdentityId ?? state.activeIdentityId;
    final key = resolvedId ?? '';
    final nextRevisions = Map<String, int>.unmodifiable({
      ...state.selfAvatarSnapshotRevisions,
      key: (state.selfAvatarSnapshotRevisions[key] ?? 0) + 1,
    });
    state = state.copyWith(selfAvatarSnapshotRevisions: nextRevisions);
  }

  Future<bool> _ensureImageHostConfigured(AppLocalizations l10n) async {
    try {
      final settings = await ref.read(imageUploadSettingsProvider.future);
      if (!ref.mounted) return false;
      switch (settings.mode) {
        case ImageUploadMode.tsServer:
          if (!state.connected ||
              state.chatScope != ChatScope.channel ||
              state.selfChannelId == null) {
            _notify(l10n.chatImageTsChannelOnly);
            return false;
          }
          return true;
        case ImageUploadMode.flspeakCloud:
          if ((settings.cloudCdk?.trim() ?? '').isEmpty) {
            _notify(
              l10n.cloudImageCdkRequired,
              tone: NoticeTone.info,
              action: NoticeAction.openImageUploadSettings,
            );
            return false;
          }
          return true;
        case ImageUploadMode.customHttpPut:
          if (settings.httpPut == null) {
            _notify(
              l10n.imageHostRequired,
              action: NoticeAction.openImageUploadSettings,
            );
            return false;
          }
          return true;
      }
    } on Exception {
      if (ref.mounted) _notify(l10n.imageHostStorageFailed);
      return false;
    }
  }

  Future<PickedChatImage?> pickChatImage() async {
    final l10n = ref.read(appLocalizationsProvider);
    if (!await _ensureImageHostConfigured(l10n)) {
      return null;
    }
    try {
      return await ref.read(imageInputProvider).pick();
    } on ImageInputException catch (error) {
      if (ref.mounted) {
        _notify(switch (error.failure) {
          ImageInputFailure.tooLarge => l10n.chatImageTooLargeWithLimit(
            formatByteSize(maxChatImageBytes()),
          ),
        });
      }
    } on Exception {
      if (ref.mounted) _notify(l10n.chatImageInputFailed);
    }
    return null;
  }

  /// 聊天输入框快捷键粘贴：剪贴板无图时返回 `handled: false` 让文本粘贴继续；
  /// 有图时先校验图床配置和大小限制，再决定附带预览或报错拦截。
  Future<ChatImagePasteResult> pasteChatImage() async {
    final l10n = ref.read(appLocalizationsProvider);
    Uint8List? bytes;
    try {
      bytes = await ref.read(imageInputProvider).readClipboardImageBytes();
    } on Exception {
      return (handled: false, image: null);
    }
    if (!ref.mounted || bytes == null || bytes.isEmpty) {
      return (handled: false, image: null);
    }
    if (!await _ensureImageHostConfigured(l10n)) {
      return (handled: true, image: null);
    }
    if (bytes.length > maxChatImageBytes()) {
      if (ref.mounted) {
        _notify(
          l10n.chatImageTooLargeWithLimit(formatByteSize(maxChatImageBytes())),
        );
      }
      return (handled: true, image: null);
    }
    return (
      handled: true,
      image: PickedChatImage(bytes: bytes, name: 'clipboard.png'),
    );
  }

  void _trackChannelTransfer(int epoch, int channelId, int transferId) {
    if (!ref.mounted) return;
    final key = (epoch, channelId);
    final existing = state.channelTransferIds[key] ?? const <int>[];
    if (existing.contains(transferId)) return;
    state = state.copyWith(
      channelTransferIds: {
        ...state.channelTransferIds,
        key: [...existing, transferId],
      },
    );
  }

  @override
  Map<(int, int), List<int>> _withoutChannelTransfer(
    Map<(int, int), List<int>> current,
    int transferId,
  ) {
    var changed = false;
    final next = <(int, int), List<int>>{};
    for (final entry in current.entries) {
      if (entry.value.contains(transferId)) {
        changed = true;
        final remaining = entry.value
            .where((id) => id != transferId)
            .toList(growable: false);
        if (remaining.isNotEmpty) {
          next[entry.key] = remaining;
        }
      } else {
        next[entry.key] = entry.value;
      }
    }
    return changed ? next : current;
  }

  Future<bool> saveChannelFile(
    int channelId,
    String remotePath,
    String name, {
    String? password,
    ValueChanged<int>? onStarted,
  }) async {
    final l10n = ref.read(appLocalizationsProvider);
    final epoch = state.connectionEpoch;
    final key = (epoch, channelId);
    final fileKey = (epoch, channelId, remotePath);
    if (!_inFlightDownloadKeys.add(fileKey)) return false;
    final target = (state.activeServerId, epoch);
    final export = ref.read(fileExportProvider);
    _activeDownloadCounts[key] = (_activeDownloadCounts[key] ?? 0) + 1;
    state = state.copyWith(
      activeFileDownloads: {...state.activeFileDownloads, key: null},
    );
    Directory? directory;
    try {
      final root = await getTemporaryDirectory();
      directory = await Directory(root.path).createTemp('flspeak-download-');
      if (!ref.mounted) return false;
      if (!state.connected ||
          target != (state.activeServerId, state.connectionEpoch)) {
        _notify(l10n.fileConnectionChanged);
        return false;
      }
      final path = '${directory.path}/download';
      final downloaded = await downloadChannelFile(
        channelId,
        remotePath,
        path,
        password: password,
        onStarted: (id) {
          if (ref.mounted && state.activeFileDownloads.containsKey(key)) {
            state = state.copyWith(
              activeFileDownloads: {...state.activeFileDownloads, key: id},
            );
          }
          onStarted?.call(id);
        },
      );
      if (!downloaded || !ref.mounted) return false;
      final saved = await export(path, name);
      if (saved && ref.mounted) {
        _notify(l10n.fileDownloadSaved, tone: NoticeTone.info);
      }
      return saved;
    } on CoreError_ChannelPasswordRequired {
      rethrow;
    } on Exception {
      if (ref.mounted) _notify(l10n.fileDownloadFailed);
      return false;
    } finally {
      _inFlightDownloadKeys.remove(fileKey);
      final remaining = (_activeDownloadCounts[key] ?? 1) - 1;
      if (remaining <= 0) {
        _activeDownloadCounts.remove(key);
        if (ref.mounted && state.activeFileDownloads.containsKey(key)) {
          final next = {...state.activeFileDownloads}..remove(key);
          state = state.copyWith(activeFileDownloads: next);
        }
      } else {
        _activeDownloadCounts[key] = remaining;
      }
      try {
        if (directory != null && await directory.exists()) {
          await directory.delete(recursive: true);
        }
      } on FileSystemException {
        if (ref.mounted) _notify(l10n.fileCleanupFailed);
      }
    }
  }

  Future<bool> downloadChannelFile(
    int channelId,
    String path,
    String localPath, {
    String? password,
    ValueChanged<int>? onStarted,
  }) async {
    final epoch = state.connectionEpoch;
    int? transferId;
    final started = await _run(() async {
      transferId = await ref
          .read(coreSessionProvider)
          .downloadFile(
            remotePath: path,
            localPath: localPath,
            channelId: channelId,
            password: password,
          );
    }, passwordPrompt: true);
    if (!started || !ref.mounted) return false;
    final id = transferId!;
    final transfer = state.transfers[id];
    if (transfer?.finished != true) {
      _trackChannelTransfer(epoch, channelId, id);
    }
    onStarted?.call(id);
    final reply = transfer?.finished == true
        ? (
            ok: transfer!.error == null && !transfer.cancelled,
            cancelled: transfer.cancelled,
          )
        : await _transferReplies
              .putIfAbsent(id, Completer<_TransferReply>.new)
              .future;
    if (ref.mounted) {
      if (reply.cancelled) {
        _notify(
          ref.read(appLocalizationsProvider).fileTransferCancelled,
          tone: NoticeTone.info,
        );
      } else if (!reply.ok) {
        _notify(ref.read(appLocalizationsProvider).fileDownloadFailed);
      }
    }
    return reply.ok;
  }

  Future<bool> uploadChannelFile(
    int channelId,
    String localPath,
    String remotePath, {
    String? password,
    bool overwrite = false,
    ValueChanged<int>? onStarted,
  }) async {
    final epoch = state.connectionEpoch;
    final int id;
    try {
      id = await ref
          .read(coreSessionProvider)
          .uploadFile(
            localPath: localPath,
            remotePath: remotePath,
            channelId: channelId,
            password: password,
            overwrite: overwrite,
          );
    } on CoreError_ChannelPasswordRequired {
      rethrow;
    } on CoreError_FileAlreadyExists {
      rethrow;
    } on CoreError catch (error) {
      if (ref.mounted) _notifyCoreError(error);
      return false;
    }
    if (!ref.mounted) return false;
    final transfer = state.transfers[id];
    if (transfer?.finished != true) {
      _trackChannelTransfer(epoch, channelId, id);
    }
    onStarted?.call(id);
    final reply = transfer?.finished == true
        ? (
            ok: transfer!.error == null && !transfer.cancelled,
            cancelled: transfer.cancelled,
          )
        : await _transferReplies
              .putIfAbsent(id, Completer<_TransferReply>.new)
              .future;
    if (ref.mounted) {
      final l10n = ref.read(appLocalizationsProvider);
      if (reply.cancelled) {
        _notify(l10n.fileTransferCancelled, tone: NoticeTone.info);
      } else if (reply.ok) {
        _notify(l10n.fileUploadSuccess, tone: NoticeTone.info);
      } else {
        _notify(l10n.fileUploadFailed);
      }
    }
    return reply.ok;
  }

  Future<void> cancelFileTransfer(int transferId) async {
    try {
      await ref.read(coreSessionProvider).cancelTransfer(id: transferId);
    } on CoreError_TransferCancelled {
      return;
    } on CoreError catch (error) {
      if (ref.mounted) _notifyCoreError(error);
    }
  }

  Future<bool> createChannelDirectory(
    int channelId,
    String path, {
    String? password,
  }) async {
    try {
      await ref
          .read(coreSessionProvider)
          .createDirectory(
            channelId: channelId,
            path: path,
            password: password,
          );
      return true;
    } on CoreError_ChannelPasswordRequired {
      rethrow;
    } on CoreError catch (error) {
      if (ref.mounted) _notifyCoreError(error);
      return false;
    }
  }

  Future<DirectorySummaryView?> inspectChannelDirectory(
    int channelId,
    String path, {
    String? password,
  }) async {
    try {
      return await ref
          .read(coreSessionProvider)
          .inspectDirectory(
            channelId: channelId,
            path: path,
            password: password,
          );
    } on CoreError_ChannelPasswordRequired {
      rethrow;
    } on CoreError catch (error) {
      if (ref.mounted) _notifyCoreError(error);
      return null;
    }
  }

  Future<BatchFileOperationView?> renameChannelFile(
    int channelId,
    String oldPath,
    String newPath, {
    required bool isDirectory,
    String? password,
  }) async {
    try {
      return await ref
          .read(coreSessionProvider)
          .renameFile(
            channelId: channelId,
            oldPath: oldPath,
            newPath: newPath,
            isDirectory: isDirectory,
            password: password,
          );
    } on CoreError_ChannelPasswordRequired {
      rethrow;
    } on CoreError catch (error) {
      if (ref.mounted) _notifyCoreError(error);
      return null;
    }
  }

  Future<BatchFileOperationView?> deleteChannelFile(
    int channelId,
    String path, {
    required bool isDirectory,
    String? password,
  }) async {
    try {
      return await ref
          .read(coreSessionProvider)
          .deleteFile(
            channelId: channelId,
            path: path,
            isDirectory: isDirectory,
            password: password,
          );
    } on CoreError_ChannelPasswordRequired {
      rethrow;
    } on CoreError catch (error) {
      if (ref.mounted) _notifyCoreError(error);
      return null;
    }
  }

  /// 按当前范围发送。频道范围要求已进入某个频道，否则拒绝发送而不是发错地方。
}
