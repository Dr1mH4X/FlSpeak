import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter/foundation.dart' show immutable;
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:pasteboard/pasteboard.dart';

import 'logging/logger.dart';

const _storageKey = 'flspeak.image-host';

/// 聊天图片上传模式：默认使用已连接 TS 服务器的频道文件（自动识别 S3/TCP），
/// 也可切换为外部自定义 HTTP PUT 图床（支持私聊与服务器聊天）。
enum ImageUploadMode { tsServer, customHttpPut }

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
    this.mode = ImageUploadMode.tsServer,
    this.httpPut,
  });

  final ImageUploadMode mode;
  final ImageHostConfiguration? httpPut;

  ImageUploadSettings copyWith({
    ImageUploadMode? mode,
    ImageHostConfiguration? httpPut,
    bool clearHttpPut = false,
  }) => ImageUploadSettings(
    mode: mode ?? this.mode,
    httpPut: clearHttpPut ? null : (httpPut ?? this.httpPut),
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ImageUploadSettings &&
          mode == other.mode &&
          httpPut == other.httpPut;

  @override
  int get hashCode => Object.hash(mode, httpPut);
}

/// 聊天图片上传策略抽象：TS 服务器文件与自定义 HTTP PUT 图床解耦。
abstract interface class ChatImageUploader {
  Future<String> upload(Uint8List bytes);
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
  Future<String> upload(Uint8List bytes) => core.uploadChannelImage(
    channelId: channelId,
    bytes: bytes,
    password: password,
  );
}

class HttpPutChatImageUploader implements ChatImageUploader {
  const HttpPutChatImageUploader(this.config);

  final ImageHostConfiguration config;

  @override
  Future<String> upload(Uint8List bytes) => uploadImage(
    uploadBase: config.uploadBase,
    publicBase: config.publicBase,
    token: config.token.isEmpty ? null : config.token,
    bytes: bytes,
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

final imageHostStorageProvider = Provider<FlutterSecureStorage>(
  (ref) => Platform.isMacOS
      ? const FlutterSecureStorage(
          mOptions: MacOsOptions(usesDataProtectionKeychain: false),
        )
      : const FlutterSecureStorage(),
);

final imageUploadSettingsProvider =
    AsyncNotifierProvider<ImageUploadSettingsController, ImageUploadSettings>(
      ImageUploadSettingsController.new,
    );

ImageHostConfiguration? _parseHttpPutMap(Object? raw) {
  if (raw is! Map) return null;
  final uploadBase = raw['uploadBase'];
  final publicBase = raw['publicBase'];
  final token = raw['token'];
  if (uploadBase is! String ||
      publicBase is! String ||
      uploadBase.trim().isEmpty ||
      publicBase.trim().isEmpty) {
    return null;
  }
  return ImageHostConfiguration(
    uploadBase: uploadBase,
    publicBase: publicBase,
    token: token is String ? token : '',
  );
}

class ImageUploadSettingsController extends AsyncNotifier<ImageUploadSettings> {
  @override
  Future<ImageUploadSettings> build() async {
    final raw = await ref.read(imageHostStorageProvider).read(key: _storageKey);
    if (raw == null || raw.trim().isEmpty) {
      return const ImageUploadSettings();
    }
    final decoded = jsonDecode(raw);
    if (decoded is! Map<String, dynamic>) {
      return const ImageUploadSettings();
    }
    final httpPut =
        _parseHttpPutMap(decoded['httpPut']) ?? _parseHttpPutMap(decoded);
    final rawMode = decoded['mode'];
    final ImageUploadMode mode;
    if (rawMode == 'tsServer') {
      mode = ImageUploadMode.tsServer;
    } else if (rawMode == 'customHttpPut') {
      mode = ImageUploadMode.customHttpPut;
    } else {
      // 无 mode 字段的旧配置：已有合法图床时自动无损迁移至自定义 HTTP PUT，否则默认服务器文件。
      mode = httpPut != null
          ? ImageUploadMode.customHttpPut
          : ImageUploadMode.tsServer;
    }
    return ImageUploadSettings(mode: mode, httpPut: httpPut);
  }

  Future<void> saveSettings(ImageUploadSettings next) async {
    if (next.mode == ImageUploadMode.customHttpPut) {
      final config = next.httpPut;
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
    final storage = ref.read(imageHostStorageProvider);
    if (next.mode == ImageUploadMode.tsServer && next.httpPut == null) {
      await storage.delete(key: _storageKey);
    } else {
      await storage.write(
        key: _storageKey,
        value: jsonEncode({
          'mode': next.mode == ImageUploadMode.customHttpPut
              ? 'customHttpPut'
              : 'tsServer',
          if (next.httpPut != null)
            'httpPut': {
              'uploadBase': next.httpPut!.uploadBase,
              'publicBase': next.httpPut!.publicBase,
              'token': next.httpPut!.token,
            },
        }),
      );
    }
    if (ref.mounted) state = AsyncData(next);
  }

  /// 仅切换上传模式；切回服务器文件时保留已填写的 HTTP PUT 配置不丢失。
  Future<void> setMode(ImageUploadMode mode) async {
    final current = state.value ?? await future;
    await saveSettings(current.copyWith(mode: mode));
  }

  /// 兼容辅助：保存或清除自定义 HTTP PUT 配置。
  Future<void> saveHttpPut(ImageHostConfiguration? config) async {
    if (config == null) {
      await saveSettings(const ImageUploadSettings());
      return;
    }
    await saveSettings(
      ImageUploadSettings(mode: ImageUploadMode.customHttpPut, httpPut: config),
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

/// 可见视图共用受控抓取结果；最后一个视图离开后释放图片字节。
final remoteImageProvider = FutureProvider.autoDispose
    .family<Uint8List, String>(
      (ref, url) => fetchImage(url: url),
      retry: (retryCount, error) => null,
    );
