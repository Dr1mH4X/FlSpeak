import 'dart:io';

import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter/foundation.dart' show Uint8List, visibleForTesting;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../../../core/image_host.dart';
import '../../../core/notices.dart';
import '../../../core/platform/file_export.dart';
import '../../../core/providers.dart';
import '../../../l10n/app_localizations.dart';
import '../../../widgets/remote_image.dart';

final Set<String> _inFlightMediaSaves = <String>{};

/// 图片地址末段文件名，作为浏览层标题与导出建议名；没有文件名时退回空串。
String mediaFileName(String url) {
  final tsRef = parseTsFileImageRef(url);
  if (tsRef != null) {
    final segments = tsRef.remotePath
        .split('/')
        .where((segment) => segment.isNotEmpty)
        .toList();
    return segments.isEmpty ? '' : segments.last;
  }
  final uri = Uri.tryParse(url);
  final segments = uri == null
      ? const <String>[]
      : uri.pathSegments.where((segment) => segment.isNotEmpty).toList();
  if (segments.isEmpty) {
    return '';
  }
  return segments.last;
}

/// 根据图片 URL 与实际字节魔数推导导出时的建议文件名。
@visibleForTesting
String suggestedMediaExportFileName(String url, Uint8List bytes) {
  final raw = mediaFileName(url).replaceAll(RegExp(r'[/\\:\x00-\x1F\x7F]'), '');
  final base = raw.trim().isEmpty ? 'image' : raw.trim();
  if (RegExp(
    r'\.(?:png|jpe?g|gif|webp|avif)$',
    caseSensitive: false,
  ).hasMatch(base)) {
    return base;
  }
  final ext = _detectImageExtension(bytes);
  return ext == null ? base : '$base.$ext';
}

String? _detectImageExtension(Uint8List bytes) {
  if (bytes.length >= 8 &&
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4E &&
      bytes[3] == 0x47 &&
      bytes[4] == 0x0D &&
      bytes[5] == 0x0A &&
      bytes[6] == 0x1A &&
      bytes[7] == 0x0A) {
    return 'png';
  }
  if (bytes.length >= 3 &&
      bytes[0] == 0xFF &&
      bytes[1] == 0xD8 &&
      bytes[2] == 0xFF) {
    return 'jpg';
  }
  if (bytes.length >= 6 &&
      bytes[0] == 0x47 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x38 &&
      (bytes[4] == 0x37 || bytes[4] == 0x39) &&
      bytes[5] == 0x61) {
    return 'gif';
  }
  if (bytes.length >= 12 &&
      bytes[0] == 0x52 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x46 &&
      bytes[8] == 0x57 &&
      bytes[9] == 0x45 &&
      bytes[10] == 0x42 &&
      bytes[11] == 0x50) {
    return 'webp';
  }
  return null;
}

Future<Uint8List> _readMediaImageBytes(
  BuildContext context,
  ProviderContainer container,
  MediaImageItem item,
) async {
  final tsRef = parseTsFileImageRef(item.url);
  if (tsRef != null) {
    if (item.channelId == null || tsRef.channelId != item.channelId) {
      throw const CoreError.fileNotFound();
    }
    return container
        .read(coreSessionProvider)
        .fetchChannelImage(
          channelId: item.channelId!,
          remotePath: tsRef.remotePath,
        );
  }
  final approved = container
      .read(externalImageApprovalsProvider)
      .contains(item.url.trim());
  try {
    return await fetchImage(
      url: item.url,
      allowUntrustedNetwork: approved,
      bypassNegativeCache: false,
    );
  } on CoreError_ExternalImageConfirmationRequired {
    if (!context.mounted) {
      throw const CoreError.transferCancelled();
    }
    final confirmed = await showExternalImageConfirmDialog(
      context,
      url: item.url.trim(),
    );
    if (!confirmed || !context.mounted) {
      throw const CoreError.transferCancelled();
    }
    container.read(externalImageApprovalsProvider.notifier).approve(item.url);
    return fetchImage(
      url: item.url,
      allowUntrustedNetwork: true,
      bypassNegativeCache: true,
    );
  }
}

/// 统一读取并导出单张图片（支持 `tsfile://` 与 HTTP/HTTPS 外链确认），
/// 复用于全屏浏览、媒体墙与聊天右键「保存图片」。
Future<bool> saveMediaImage(BuildContext context, MediaImageItem item) async {
  final saveKey = '${item.channelId ?? ''}:${item.url.trim()}';
  if (!_inFlightMediaSaves.add(saveKey)) {
    return false;
  }
  final l10n = AppLocalizations.of(context);
  final container = ProviderScope.containerOf(context, listen: false);
  final export = container.read(fileExportProvider);
  Directory? tempDir;
  try {
    final bytes = await _readMediaImageBytes(context, container, item);
    if (bytes.isEmpty) {
      return false;
    }
    final suggestedName = suggestedMediaExportFileName(item.url, bytes);
    final root = await getTemporaryDirectory();
    tempDir = await Directory(root.path).createTemp('flspeak-media-');
    final tempFile = File('${tempDir.path}/image');
    await tempFile.writeAsBytes(bytes, flush: true);
    final saved = await export(tempFile.path, suggestedName);
    if (saved && context.mounted) {
      container
          .read(noticeCenterProvider.notifier)
          .show(l10n.mediaSaveSuccess, tone: NoticeTone.info);
    }
    return saved;
  } on CoreError_TransferCancelled {
    return false;
  } on CoreError {
    if (context.mounted) {
      container.read(noticeCenterProvider.notifier).show(l10n.mediaSaveFailed);
    }
    return false;
  } on Exception {
    if (context.mounted) {
      container.read(noticeCenterProvider.notifier).show(l10n.mediaSaveFailed);
    }
    return false;
  } finally {
    _inFlightMediaSaves.remove(saveKey);
    if (tempDir != null) {
      try {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      } on FileSystemException {
        // Best-effort temp cleanup.
      }
    }
  }
}
