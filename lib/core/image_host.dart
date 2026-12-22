import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter/foundation.dart' show immutable;
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pasteboard/pasteboard.dart';

import 'logging/logger.dart';

const flspeakSponsorUrl = 'https://flspeak.dreamhax.cc/#/sponsor';

/// 聊天图片上传模式：默认使用已连接 TS 服务器的频道文件（自动识别 S3/TCP），
/// 也可切换为 FlSpeak 云图床或外部自定义 HTTP PUT 图床（支持私聊与服务器聊天）。
enum ImageUploadMode { tsServer, flspeakCloud, customHttpPut }

@immutable
class ImageHostConfiguration {
  const ImageHostConfiguration({
    required this.uploadBase,
    required this.publicBase,
    this.token = '',
  });

  final String uploadBase;
  final String publicBase;
  final String token;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ImageHostConfiguration &&
          uploadBase == other.uploadBase &&
          publicBase == other.publicBase &&
          token == other.token;

  @override
  int get hashCode => Object.hash(uploadBase, publicBase, token);
}

@immutable
class ImageUploadSettings {
  const ImageUploadSettings({
    this.mode = ImageUploadMode.flspeakCloud,
    this.httpPut,
    this.cloudCdk,
    this.modeExplicit = false,
  });

  final ImageUploadMode mode;
  final ImageHostConfiguration? httpPut;
  final String? cloudCdk;
  final bool modeExplicit;

  ImageUploadSettings copyWith({
    ImageUploadMode? mode,
    ImageHostConfiguration? httpPut,
    bool clearHttpPut = false,
    String? cloudCdk,
    bool clearCloudCdk = false,
    bool? modeExplicit,
  }) => ImageUploadSettings(
    mode: mode ?? this.mode,
    httpPut: clearHttpPut ? null : (httpPut ?? this.httpPut),
    cloudCdk: clearCloudCdk ? null : (cloudCdk ?? this.cloudCdk),
    modeExplicit: modeExplicit ?? this.modeExplicit,
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ImageUploadSettings &&
          mode == other.mode &&
          httpPut == other.httpPut &&
          cloudCdk == other.cloudCdk &&
          modeExplicit == other.modeExplicit;

  @override
  int get hashCode => Object.hash(mode, httpPut, cloudCdk, modeExplicit);
}

/// 图片上传进度回调：`null` 表示不确定态预处理或未知总字节数，`0.0..=1.0` 表示确定比例。
typedef ImageUploadProgressCallback = void Function(double? progress);

double? _uploadRatio(int transferred, int? total) {
  if (total == null || total <= 0) return null;
  return (transferred / total).clamp(0.0, 1.0);
}

Future<String> _consumeUploadStream(
  Stream<CoreImageTransferEvent> stream, {
  ImageUploadProgressCallback? onProgress,
}) async {
  String? uploadedUrl;
  await for (final event in stream) {
    switch (event) {
      case CoreImageTransferEvent_Progress(:final transferred, :final total):
        onProgress?.call(_uploadRatio(transferred, total));
      case CoreImageTransferEvent_Uploaded(:final url):
        onProgress?.call(1.0);
        uploadedUrl = url;
      case CoreImageTransferEvent_Downloaded():
        break;
      case CoreImageTransferEvent_Failed(:final error):
        throw error;
    }
  }
  if (uploadedUrl == null) {
    throw const CoreError.internal(
      message: 'Image upload stream ended without a URL',
    );
  }
  return uploadedUrl;
}

/// 聊天图片上传策略抽象：TS 服务器文件、云图床与自定义 HTTP PUT 图床解耦。
abstract interface class ChatImageUploader {
  Future<String> upload(
    Uint8List bytes, {
    ImageUploadProgressCallback? onProgress,
  });
}

class TsServerChatImageUploader implements ChatImageUploader {
  const TsServerChatImageUploader({
    required this.core,
    required this.channelId,
    this.password,
  });

  final CoreSession core;
  final int channelId;
  final String? password;

  @override
  Future<String> upload(
    Uint8List bytes, {
    ImageUploadProgressCallback? onProgress,
  }) async {
    final Stream<CoreImageTransferEvent> stream;
    try {
      stream = core.uploadChannelImageStream(
        channelId: channelId,
        bytes: bytes,
        password: password,
      );
    } on UnimplementedError {
      return core.uploadChannelImage(
        channelId: channelId,
        bytes: bytes,
        password: password,
      );
    }
    return _consumeUploadStream(stream, onProgress: onProgress);
  }
}

class CloudChatImageUploader implements ChatImageUploader {
  const CloudChatImageUploader(this.cdk);

  final String cdk;

  @override
  Future<String> upload(
    Uint8List bytes, {
    ImageUploadProgressCallback? onProgress,
  }) => _consumeUploadStream(
    uploadCloudImageStream(cdk: cdk, bytes: bytes),
    onProgress: onProgress,
  );
}

class HttpPutChatImageUploader implements ChatImageUploader {
  const HttpPutChatImageUploader(this.config);

  final ImageHostConfiguration config;

  @override
  Future<String> upload(
    Uint8List bytes, {
    ImageUploadProgressCallback? onProgress,
  }) => _consumeUploadStream(
    uploadImageStream(
      uploadBase: config.uploadBase,
      publicBase: config.publicBase,
      token: config.token.isEmpty ? null : config.token,
      bytes: bytes,
    ),
    onProgress: onProgress,
  );
}

/// 媒体网格与全屏查看器的图片项：携带消息所属频道 ID，用于严格钉死 `tsfile://` 权限边界。
@immutable
class MediaImageItem {
  const MediaImageItem({required this.url, this.channelId});

  final String url;
  final int? channelId;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MediaImageItem &&
          url == other.url &&
          channelId == other.channelId;

  @override
  int get hashCode => Object.hash(url, channelId);
}

/// 已校验的 `tsfile://<cid><percent-encoded-path>` 频道图片引用。
@immutable
class TsFileImageRef {
  const TsFileImageRef({required this.channelId, required this.remotePath});

  final int channelId;
  final String remotePath;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is TsFileImageRef &&
          channelId == other.channelId &&
          remotePath == other.remotePath;

  @override
  int get hashCode => Object.hash(channelId, remotePath);
}

/// 解析并做前置路径清洗 `tsfile://<cid><percent-encoded-path>`；
/// 调用方还必须把 `channelId` 与消息所属频道绑定，禁止跨频道拉取。
TsFileImageRef? parseTsFileImageRef(String raw) {
  final trimmed = raw.trim();
  const prefix = 'tsfile://';
  if (trimmed.length <= prefix.length ||
      trimmed.substring(0, prefix.length).toLowerCase() != prefix) {
    return null;
  }
  final rest = trimmed.substring(prefix.length);
  final slash = rest.indexOf('/');
  if (slash <= 0) return null;
  final cidText = rest.substring(0, slash);
  final channelId = int.tryParse(cidText);
  if (channelId == null || channelId <= 0) return null;
  final rawPath = rest.substring(slash);
  if (rawPath.contains('?') ||
      rawPath.contains('#') ||
      rawPath.contains(r'\')) {
    return null;
  }
  final upper = rawPath.toUpperCase();
  if (upper.contains('%2F') || upper.contains('%5C') || upper.contains('%00')) {
    return null;
  }
  final rawSegments = rawPath.split('/');
  if (rawSegments.length < 2 || rawSegments.first.isNotEmpty) return null;
  final decoded = <String>[];
  for (final rawSegment in rawSegments.skip(1)) {
    if (rawSegment.isEmpty) return null;
    final String segment;
    try {
      segment = Uri.decodeComponent(rawSegment);
    } on ArgumentError {
      return null;
    }
    if (segment.isEmpty ||
        segment == '.' ||
        segment == '..' ||
        segment.contains('/') ||
        segment.contains(r'\') ||
        segment.codeUnits.any((unit) => unit < 0x20 || unit == 0x7F)) {
      return null;
    }
    decoded.add(segment);
  }
  return TsFileImageRef(
    channelId: channelId,
    remotePath: '/${decoded.join('/')}',
  );
}

final imageUploadSettingsProvider =
    AsyncNotifierProvider<ImageUploadSettingsController, ImageUploadSettings>(
      ImageUploadSettingsController.new,
    );

CoreImageUploadMode _toCoreMode(ImageUploadMode mode) => switch (mode) {
  ImageUploadMode.tsServer => CoreImageUploadMode.tsServer,
  ImageUploadMode.flspeakCloud => CoreImageUploadMode.flspeakCloud,
  ImageUploadMode.customHttpPut => CoreImageUploadMode.customHttpPut,
};

ImageUploadMode _fromCoreMode(CoreImageUploadMode mode) => switch (mode) {
  CoreImageUploadMode.tsServer => ImageUploadMode.tsServer,
  CoreImageUploadMode.flspeakCloud => ImageUploadMode.flspeakCloud,
  CoreImageUploadMode.customHttpPut => ImageUploadMode.customHttpPut,
};

CoreImageUploadSettings _toCoreSettings(ImageUploadSettings settings) {
  final httpPut = settings.httpPut;
  final token = httpPut?.token.trim();
  return CoreImageUploadSettings(
    mode: _toCoreMode(settings.mode),
    modeExplicit: settings.modeExplicit,
    httpPutUploadBase: httpPut?.uploadBase,
    httpPutPublicBase: httpPut?.publicBase,
    httpPutToken: (token == null || token.isEmpty) ? null : token,
    cloudCdk: _normalizeCloudCdk(settings.cloudCdk),
  );
}

ImageUploadSettings _fromCoreSettings(CoreImageUploadSettings settings) {
  final uploadBase = settings.httpPutUploadBase?.trim() ?? '';
  final publicBase = settings.httpPutPublicBase?.trim() ?? '';
  final httpPut = (uploadBase.isNotEmpty && publicBase.isNotEmpty)
      ? ImageHostConfiguration(
          uploadBase: uploadBase,
          publicBase: publicBase,
          token: settings.httpPutToken ?? '',
        )
      : null;
  return ImageUploadSettings(
    mode: _fromCoreMode(settings.mode),
    httpPut: httpPut,
    cloudCdk: _normalizeCloudCdk(settings.cloudCdk),
    modeExplicit: settings.modeExplicit,
  );
}

String? _normalizeCloudCdk(Object? raw) {
  if (raw is! String) return null;
  final trimmed = raw.trim();
  return trimmed.isEmpty ? null : trimmed;
}

class ImageUploadSettingsController extends AsyncNotifier<ImageUploadSettings> {
  @override
  Future<ImageUploadSettings> build() async =>
      _fromCoreSettings(getImageUploadSettings());

  Future<void> saveSettings(ImageUploadSettings next) async {
    final normalizedCdk = _normalizeCloudCdk(next.cloudCdk);
    final sanitized = ImageUploadSettings(
      mode: next.mode,
      httpPut: next.httpPut,
      cloudCdk: normalizedCdk,
      modeExplicit: next.modeExplicit,
    );
    switch (sanitized.mode) {
      case ImageUploadMode.tsServer:
        break;
      case ImageUploadMode.flspeakCloud:
        if (normalizedCdk == null) {
          throw const CoreError.cloudCdkInvalid();
        }
        final quota = await checkCloudImageQuota(cdk: normalizedCdk);
        if (!ref.mounted) return;
        switch (quota.status) {
          case 'blocked':
            throw const CoreError.cloudCdkBlocked();
          case 'expired':
            throw const CoreError.cloudCdkExpired();
          default:
            break;
        }
      case ImageUploadMode.customHttpPut:
        final config = sanitized.httpPut;
        if (config == null) {
          throw const CoreError.invalidAddress(
            message: 'image host configuration required',
          );
        }
        await validateImageHost(
          uploadBase: config.uploadBase,
          publicBase: config.publicBase,
        );
        if (!ref.mounted) return;
    }
    final saved = _fromCoreSettings(
      await saveImageUploadSettings(settings: _toCoreSettings(sanitized)),
    );
    if (ref.mounted) state = AsyncData(saved);
  }

  /// 仅切换上传模式；保留已填写的云图床兑换码与 HTTP PUT 配置不丢失。
  /// 未填兑换码而显式切到云图床时直接持久化模式，不发起外部额度查询。
  Future<void> setMode(ImageUploadMode mode) async {
    final current = state.value ?? await future;
    final next = current.copyWith(mode: mode, modeExplicit: true);
    if (mode == ImageUploadMode.flspeakCloud &&
        _normalizeCloudCdk(current.cloudCdk) == null) {
      final saved = _fromCoreSettings(
        await saveImageUploadSettings(settings: _toCoreSettings(next)),
      );
      if (ref.mounted) state = AsyncData(saved);
      return;
    }
    await saveSettings(next);
  }

  /// 校验并热保存云图床兑换码：仅查询一次额度，成功后切换至云图床模式并持久化。
  Future<CloudImageQuotaView> saveCloudCdk(String rawCdk) async {
    final normalized = _normalizeCloudCdk(rawCdk);
    if (normalized == null) {
      throw const CoreError.cloudCdkInvalid();
    }
    final quota = await checkCloudImageQuota(cdk: normalized);
    if (!ref.mounted) return quota;
    switch (quota.status) {
      case 'blocked':
        throw const CoreError.cloudCdkBlocked();
      case 'expired':
        throw const CoreError.cloudCdkExpired();
      default:
        break;
    }
    final current = state.value ?? await future;
    if (!ref.mounted) return quota;
    final next = current.copyWith(
      mode: ImageUploadMode.flspeakCloud,
      cloudCdk: normalized,
      modeExplicit: true,
    );
    final saved = _fromCoreSettings(
      await saveImageUploadSettings(settings: _toCoreSettings(next)),
    );
    if (ref.mounted) state = AsyncData(saved);
    return quota;
  }

  /// 仅清除云图床兑换码并保留当前上传模式与自定义 HTTP PUT 配置；不发起外部额度查询。
  Future<void> clearCloudCdk() async {
    final current = state.value ?? await future;
    final hasOther = current.httpPut != null;
    final next = current.copyWith(
      clearCloudCdk: true,
      modeExplicit: current.mode == ImageUploadMode.flspeakCloud && !hasOther
          ? false
          : current.modeExplicit,
    );
    if (next.mode == ImageUploadMode.flspeakCloud) {
      final saved = _fromCoreSettings(
        await saveImageUploadSettings(settings: _toCoreSettings(next)),
      );
      if (ref.mounted) state = AsyncData(saved);
      return;
    }
    await saveSettings(next);
  }

  /// 兼容辅助：保存或清除自定义 HTTP PUT 配置，不影响已保存的云图床兑换码。
  Future<void> saveHttpPut(ImageHostConfiguration? config) async {
    final current = state.value ?? await future;
    if (config == null) {
      final nextMode = current.mode == ImageUploadMode.customHttpPut
          ? ImageUploadMode.tsServer
          : current.mode;
      final hasOther = _normalizeCloudCdk(current.cloudCdk) != null;
      final next = current.copyWith(
        mode: nextMode,
        clearHttpPut: true,
        modeExplicit: hasOther ? current.modeExplicit : false,
      );
      if (next.mode == ImageUploadMode.flspeakCloud && !hasOther) {
        final saved = _fromCoreSettings(
          await saveImageUploadSettings(settings: _toCoreSettings(next)),
        );
        if (ref.mounted) state = AsyncData(saved);
        return;
      }
      await saveSettings(next);
      return;
    }
    await saveSettings(
      current.copyWith(
        mode: ImageUploadMode.customHttpPut,
        httpPut: config,
        modeExplicit: true,
      ),
    );
  }
}

class PickedChatImage {
  const PickedChatImage({required this.bytes, required this.name});
  final Uint8List bytes;
  final String name;
}

typedef ChatImagePasteResult = ({bool handled, PickedChatImage? image});

enum ImageInputFailure { tooLarge }

class ImageInputException implements Exception {
  const ImageInputException(this.failure);
  final ImageInputFailure failure;
}

final imageInputProvider = Provider<ImageInput>((ref) => const ImageInput());

class ImageInput {
  const ImageInput();
  Future<PickedChatImage?> pick() async {
    final XFile? file;
    try {
      file = await openFile(
        acceptedTypeGroups: [
          const XTypeGroup(
            extensions: ['png', 'jpg', 'jpeg', 'gif', 'webp'],
            mimeTypes: ['image/png', 'image/jpeg', 'image/gif', 'image/webp'],
            uniformTypeIdentifiers: [
              'public.png',
              'public.jpeg',
              'com.compuserve.gif',
              'org.webmproject.webp',
            ],
          ),
        ],
      );
    } on Object catch (e, st) {
      _logImageInputFailure('openFile', e, st);
      rethrow;
    }
    if (file == null) return null;
    final limit = maxChatImageBytes();
    try {
      if (await file.length() > limit) {
        throw const ImageInputException(ImageInputFailure.tooLarge);
      }
      final bytes = await file.readAsBytes();
      if (bytes.length > limit) {
        throw const ImageInputException(ImageInputFailure.tooLarge);
      }
      return PickedChatImage(bytes: bytes, name: file.name);
    } on ImageInputException {
      rethrow;
    } on Object catch (e, st) {
      _logImageInputFailure('readPickedImage', e, st);
      rethrow;
    }
  }

  Future<Uint8List?> readClipboardImageBytes() async {
    try {
      return await Pasteboard.image;
    } on Object catch (e, st) {
      _logImageInputFailure('readClipboardImage', e, st);
      rethrow;
    }
  }

  static void _logImageInputFailure(
    String operation,
    Object error,
    StackTrace stackTrace,
  ) {
    logWarn(
      'image input failed',
      target: 'app',
      fields: <String, dynamic>{
        'operation': operation,
        'error_type': error.runtimeType.toString(),
        if (error is PlatformException) 'code': error.code,
      },
      error: error is PlatformException ? error : null,
      stackTrace: stackTrace,
    );
  }
}
