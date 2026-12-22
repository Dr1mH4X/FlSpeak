import 'dart:convert';

import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter_test/flutter_test.dart';

/// 纯 Dart 单测的默认 [RustLibApi] 替身。
///
/// 继承 [Fake] 以保证所有未显式覆写的 FFI 方法立即抛出 [UnimplementedError]，
/// 及时暴露意外跨边界调用；仅实现同步契约常量与命令行转义预算规则，其边界行为与
/// Rust 侧 `plugins/flspeak_ffi/rust/src/api/session.rs` 契约测试保持对称。
class FakeRustLibApi extends Fake implements RustLibApi {
  static const int maxAvatarBytes = 1024 * 1024;
  static const int maxChatImageBytes = 20 * 1024 * 1024;
  static const int maxCloudChatImageBytes = 5 * 1024 * 1024;
  static const int historyLimit = 500;
  static const int defaultMaxStreamViewers = 0;
  static const int maxCommandLineBytes = 9150;
  static const int streamOfferCommandOverheadBytes = 160;

  CoreImageUploadSettings imageUploadSettings = const CoreImageUploadSettings(
    mode: CoreImageUploadMode.flspeakCloud,
    modeExplicit: false,
  );
  CoreError? imageUploadSaveError;

  static CoreImageUploadSettings _normalizeImageUploadSettings(
    CoreImageUploadSettings settings,
  ) {
    final cloudCdk = settings.cloudCdk?.trim();
    final uploadBase = settings.httpPutUploadBase?.trim();
    final publicBase = settings.httpPutPublicBase?.trim();
    final hasHttpPut =
        uploadBase != null &&
        uploadBase.isNotEmpty &&
        publicBase != null &&
        publicBase.isNotEmpty;
    final token = hasHttpPut ? settings.httpPutToken?.trim() : null;
    return CoreImageUploadSettings(
      mode: settings.mode,
      modeExplicit: settings.modeExplicit,
      httpPutUploadBase: hasHttpPut ? uploadBase : null,
      httpPutPublicBase: hasHttpPut ? publicBase : null,
      httpPutToken: (token == null || token.isEmpty) ? null : token,
      cloudCdk: (cloudCdk == null || cloudCdk.isEmpty) ? null : cloudCdk,
    );
  }

  @override
  CoreImageUploadSettings crateApiSessionGetImageUploadSettings() =>
      imageUploadSettings;

  @override
  Future<CoreImageUploadSettings> crateApiSessionSaveImageUploadSettings({
    required CoreImageUploadSettings settings,
  }) async {
    if (imageUploadSaveError != null) throw imageUploadSaveError!;
    imageUploadSettings = _normalizeImageUploadSettings(settings);
    return imageUploadSettings;
  }

  static const Set<int> _escapedBytes = <int>{
    0x20, // ' '
    0x2f, // '/'
    0x7c, // '|'
    0x0a, // '\n'
    0x0d, // '\r'
    0x09, // '\t'
    0x08, // '\b'
    0x0c, // '\f'
    0x0b, // '\v'
    0x5c, // '\\'
  };

  @override
  int crateApiSessionMaxAvatarBytes() => maxAvatarBytes;

  @override
  int crateApiSessionMaxChatImageBytes() => maxChatImageBytes;

  @override
  int crateApiSessionMaxCloudChatImageBytes() => maxCloudChatImageBytes;

  @override
  int crateApiSessionHistoryLimit() => historyLimit;

  @override
  int crateApiSessionDefaultMaxStreamViewers() => defaultMaxStreamViewers;

  @override
  int crateApiSessionTsEscapedLen({required String text}) {
    var length = 0;
    for (final byte in utf8.encode(text)) {
      length += _escapedBytes.contains(byte) ? 2 : 1;
    }
    return length;
  }

  @override
  bool crateApiSessionStreamOfferFitsCommand({required String sdp}) =>
      crateApiSessionTsEscapedLen(text: sdp) +
          streamOfferCommandOverheadBytes <=
      maxCommandLineBytes;

  @override
  Stream<CoreImageTransferEvent> crateApiSessionFetchImageStream({
    required String url,
    required bool allowUntrustedNetwork,
    required bool bypassNegativeCache,
  }) async* {
    try {
      final bytes = await crateApiSessionFetchImage(
        url: url,
        allowUntrustedNetwork: allowUntrustedNetwork,
        bypassNegativeCache: bypassNegativeCache,
      );
      yield CoreImageTransferEvent.downloaded(bytes: bytes);
    } on CoreError catch (error) {
      yield CoreImageTransferEvent.failed(error: error);
    }
  }

  @override
  Stream<CoreImageTransferEvent> crateApiSessionUploadCloudImageStream({
    required String cdk,
    required List<int> bytes,
  }) async* {
    try {
      final url = await crateApiSessionUploadCloudImage(cdk: cdk, bytes: bytes);
      yield CoreImageTransferEvent.uploaded(url: url);
    } on CoreError catch (error) {
      yield CoreImageTransferEvent.failed(error: error);
    }
  }

  @override
  Stream<CoreImageTransferEvent> crateApiSessionUploadImageStream({
    required String uploadBase,
    required String publicBase,
    String? token,
    required List<int> bytes,
  }) async* {
    try {
      final url = await crateApiSessionUploadImage(
        uploadBase: uploadBase,
        publicBase: publicBase,
        token: token,
        bytes: bytes,
      );
      yield CoreImageTransferEvent.uploaded(url: url);
    } on CoreError catch (error) {
      yield CoreImageTransferEvent.failed(error: error);
    }
  }

  @override
  Stream<CoreImageTransferEvent>
  crateApiSessionCoreSessionUploadChannelImageStream({
    required CoreSession that,
    required int channelId,
    required List<int> bytes,
    String? password,
  }) async* {
    try {
      final url = await crateApiSessionCoreSessionUploadChannelImage(
        that: that,
        channelId: channelId,
        bytes: bytes,
        password: password,
      );
      yield CoreImageTransferEvent.uploaded(url: url);
    } on CoreError catch (error) {
      yield CoreImageTransferEvent.failed(error: error);
    }
  }

  @override
  Stream<CoreImageTransferEvent>
  crateApiSessionCoreSessionFetchChannelImageStream({
    required CoreSession that,
    required int channelId,
    required String remotePath,
  }) async* {
    try {
      final bytes = await crateApiSessionCoreSessionFetchChannelImage(
        that: that,
        channelId: channelId,
        remotePath: remotePath,
      );
      yield CoreImageTransferEvent.downloaded(bytes: bytes);
    } on CoreError catch (error) {
      yield CoreImageTransferEvent.failed(error: error);
    }
  }
}

RustLibApi? _activeTestRustLibApi;

/// 安装测试用 [RustLibApi] 替身，替换已有实例。
///
/// 供 `test/flutter_test_config.dart` 在每个测试文件入口统一安装默认替身；
/// 具体用例需要定制 FFI 行为时应使用 [overrideRustLibApi] 以自动还原。
void installTestRustLibMock([RustLibApi? api]) {
  final next = api ?? FakeRustLibApi();
  if (RustLib.isInitialized) {
    RustLib.dispose();
  }
  RustLib.initMock(api: next);
  _activeTestRustLibApi = next;
}

/// 在当前 `setUpAll`、`setUp` 或 `test` 作用域内临时替换 [RustLibApi] 替身，
/// 并在该作用域结束时自动恢复上一个替身，避免全局单例状态污染。
void overrideRustLibApi(RustLibApi api) {
  final previous = _activeTestRustLibApi;
  installTestRustLibMock(api);
  addTearDown(() {
    if (previous != null) {
      installTestRustLibMock(previous);
    } else if (RustLib.isInitialized) {
      RustLib.dispose();
      _activeTestRustLibApi = null;
    }
  });
}
