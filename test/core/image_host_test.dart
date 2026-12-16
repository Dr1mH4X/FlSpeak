import 'dart:async';
import 'dart:convert';
import 'dart:ui';

import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flspeak/core/image_host.dart';
import 'package:flspeak/core/models.dart';
import 'package:flspeak/core/providers.dart';
import 'package:flspeak/features/workspace/widgets/message_content.dart';
import 'package:flspeak/l10n/app_localizations.dart';

class _Api extends Fake implements RustLibApi {
  bool reject = false;
  Completer<void>? validation;
  int httpPutUploads = 0;

  @override
  int crateApiSessionMaxChatImageBytes() => 20 * 1024 * 1024;

  @override
  Future<void> crateApiSessionValidateImageHost({
    required String uploadBase,
    required String publicBase,
  }) async {
    await validation?.future;
    if (reject) throw const CoreError.invalidAddress(message: 'invalid host');
  }

  @override
  Future<String> crateApiSessionUploadImage({
    required String uploadBase,
    required String publicBase,
    String? token,
    required List<int> bytes,
  }) async {
    httpPutUploads++;
    return '${publicBase}uploaded.png';
  }
}

class _FakeCoreSession extends Fake implements CoreSession {
  int tsUploadCalls = 0;
  CoreError? tsUploadError;
  String tsUploadResult =
      'tsfile://5/flspeak-images/20261215-010203-aabbccdd.png';

  @override
  Stream<CoreEvent> events() => const Stream<CoreEvent>.empty();

  @override
  Future<String> uploadChannelImage({
    required int channelId,
    required List<int> bytes,
    String? password,
  }) async {
    tsUploadCalls++;
    if (tsUploadError != null) throw tsUploadError!;
    return tsUploadResult;
  }
}

class _ConnectedSessionController extends SessionController {
  _ConnectedSessionController(this._initial);

  final SessionView _initial;

  @override
  SessionView build() => _initial;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final api = _Api();
  late Map<String, String> values;

  setUpAll(() => RustLib.initMock(api: api));
  setUp(() {
    values = <String, String>{};
    const channel = MethodChannel(
      'plugins.it_nomads.com/flutter_secure_storage',
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          final args = call.arguments as Map;
          final key = args['key'] as String;
          switch (call.method) {
            case 'read':
              return values[key];
            case 'write':
              values[key] = args['value'] as String;
              return null;
            case 'delete':
              values.remove(key);
              return null;
            default:
              throw StateError('Unexpected storage method: ${call.method}');
          }
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );
    api.reject = false;
    api.validation = null;
    api.httpPutUploads = 0;
  });

  test(
    'closing the provider during host validation stops the deferred save',
    () async {
      final container = ProviderContainer();
      await container.read(imageUploadSettingsProvider.future);
      final validation = Completer<void>();
      api.validation = validation;
      final saving = container
          .read(imageUploadSettingsProvider.notifier)
          .saveHttpPut(
            const ImageHostConfiguration(
              uploadBase: 'https://upload.example.com/',
              publicBase: 'https://images.example.com/',
            ),
          );
      container.dispose();
      validation.complete();
      await saving;
      final reopened = ProviderContainer();
      addTearDown(reopened.dispose);
      final loaded = await reopened.read(imageUploadSettingsProvider.future);
      expect(loaded.mode, ImageUploadMode.tsServer);
      expect(loaded.httpPut, isNull);
    },
  );

  test('fresh installs default to TS server mode and mode switching preserves HTTP PUT config', () async {
    final first = ProviderContainer();
    addTearDown(first.dispose);
    final initial = await first.read(imageUploadSettingsProvider.future);
    expect(initial.mode, ImageUploadMode.tsServer);
    expect(initial.httpPut, isNull);

    await first
        .read(imageUploadSettingsProvider.notifier)
        .saveHttpPut(
          const ImageHostConfiguration(
            uploadBase: 'https://upload.example.com/',
            publicBase: 'https://images.example.com/',
            token: 'test-secret',
          ),
        );

    final second = ProviderContainer();
    addTearDown(second.dispose);
    final loaded = await second.read(imageUploadSettingsProvider.future);
    expect(loaded.mode, ImageUploadMode.customHttpPut);
    expect(loaded.httpPut!.token, 'test-secret');
    expect(loaded.httpPut!.uploadBase, 'https://upload.example.com/');

    // Switching back to TS server mode keeps HTTP PUT config intact.
    await second
        .read(imageUploadSettingsProvider.notifier)
        .setMode(ImageUploadMode.tsServer);
    final third = ProviderContainer();
    addTearDown(third.dispose);
    final switched = await third.read(imageUploadSettingsProvider.future);
    expect(switched.mode, ImageUploadMode.tsServer);
    expect(switched.httpPut!.token, 'test-secret');
    expect(switched.httpPut!.publicBase, 'https://images.example.com/');

    // Rejected validation preserves previous stored settings.
    api.reject = true;
    await expectLater(
      third
          .read(imageUploadSettingsProvider.notifier)
          .saveHttpPut(
            const ImageHostConfiguration(
              uploadBase: 'invalid',
              publicBase: 'invalid',
            ),
          ),
      throwsA(isA<CoreError>()),
    );
    expect(
      third.read(imageUploadSettingsProvider).requireValue.httpPut!.token,
      'test-secret',
    );

    // Clearing configuration resets to default TS server mode with no HTTP PUT.
    await third.read(imageUploadSettingsProvider.notifier).saveHttpPut(null);
    final fourth = ProviderContainer();
    addTearDown(fourth.dispose);
    final cleared = await fourth.read(imageUploadSettingsProvider.future);
    expect(cleared.mode, ImageUploadMode.tsServer);
    expect(cleared.httpPut, isNull);
  });

  test('legacy secure storage JSON without mode migrates losslessly to custom HTTP PUT', () async {
    values['flspeak.image-host'] = jsonEncode({
      'uploadBase': 'https://legacy.example.com/upload/',
      'publicBase': 'https://legacy.example.com/files/',
      'token': 'legacy-token',
    });
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final migrated = await container.read(imageUploadSettingsProvider.future);
    expect(migrated.mode, ImageUploadMode.customHttpPut);
    expect(migrated.httpPut, isNotNull);
    expect(migrated.httpPut!.uploadBase, 'https://legacy.example.com/upload/');
    expect(migrated.httpPut!.publicBase, 'https://legacy.example.com/files/');
    expect(migrated.httpPut!.token, 'legacy-token');
  });

  test(
    'TS server upload failure never silently falls back to saved HTTP PUT host',
    () async {
      values['flspeak.image-host'] = jsonEncode({
        'mode': 'tsServer',
        'httpPut': {
          'uploadBase': 'https://upload.example.com/',
          'publicBase': 'https://images.example.com/',
          'token': 'secret',
        },
      });
      final core = _FakeCoreSession()
        ..tsUploadError = const CoreError.filePermissionDenied();
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          sessionViewProvider.overrideWith(
            () => _ConnectedSessionController(
              const SessionView(
                state: CoreSessionState.connected(clientId: 1, channelId: 5),
                chatScope: ChatScope.channel,
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      final result = await container
          .read(sessionViewProvider.notifier)
          .uploadChatImage(Uint8List.fromList([1, 2, 3]));
      expect(result, isNull);
      expect(core.tsUploadCalls, 1);
      expect(api.httpPutUploads, 0);
    },
  );

  test(
    'TS server mode rejects direct and server chat scopes without falling back',
    () async {
      final core = _FakeCoreSession();
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          sessionViewProvider.overrideWith(
            () => _ConnectedSessionController(
              const SessionView(
                state: CoreSessionState.connected(clientId: 1, channelId: 5),
                chatScope: ChatScope.direct,
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      final result = await container
          .read(sessionViewProvider.notifier)
          .uploadChatImage(Uint8List.fromList([1, 2, 3]));
      expect(result, isNull);
      expect(core.tsUploadCalls, 0);
      expect(api.httpPutUploads, 0);
    },
  );

  test('parseTsFileImageRef and parseImageUrl strictly enforce path safety and pinned channelId', () {
    final ok = parseTsFileImageRef(
      'tsfile://5/flspeak-images/20261215-010203-aabbccdd.png',
    );
    expect(ok, isNotNull);
    expect(ok!.channelId, 5);
    expect(ok.remotePath, '/flspeak-images/20261215-010203-aabbccdd.png');

    // Decodes percent-encoded UTF-8 & spaces safely.
    final utf8Ref = parseTsFileImageRef(
      'tsfile://5/flspeak-images/my%20photo%20%281%29.png',
    );
    expect(utf8Ref!.remotePath, '/flspeak-images/my photo (1).png');

    // Rejects traversal, encoded slashes, null bytes, query/fragment, invalid cid.
    expect(parseTsFileImageRef('tsfile://5/../secret.png'), isNull);
    expect(parseTsFileImageRef('tsfile://5/a%2Fb.png'), isNull);
    expect(parseTsFileImageRef('tsfile://5/a%5Cb.png'), isNull);
    expect(parseTsFileImageRef('tsfile://5/a%00b.png'), isNull);
    expect(parseTsFileImageRef('tsfile://5/a.png?x=1'), isNull);
    expect(parseTsFileImageRef('tsfile://0/a.png'), isNull);

    const markdown = '![](<tsfile://5/flspeak-images/a.png>)';
    expect(
      parseImageUrl(markdown, pinnedChannelId: 5),
      'tsfile://5/flspeak-images/a.png',
    );
    // Cross-channel & non-channel contexts must reject tsfile://.
    expect(parseImageUrl(markdown, pinnedChannelId: 6), isNull);
    expect(parseImageUrl(markdown), isNull);
  });

  test(
    'clipboard image input returns null when empty and raw bytes when present',
    () async {
      Object? content;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel('pasteboard'), (
            call,
          ) async {
            expect(call.method, 'image');
            return content;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(const MethodChannel('pasteboard'), null),
      );
      const input = ImageInput();
      expect(await input.readClipboardImageBytes(), isNull);
      content = Uint8List.fromList([1, 2, 3]);
      expect(await input.readClipboardImageBytes(), [1, 2, 3]);
    },
  );

  test('describeCoreError maps typed chat image and file errors in Chinese and English', () {
    final en = lookupAppLocalizations(const Locale('en'));
    final zh = lookupAppLocalizations(const Locale('zh'));

    final tooLarge = CoreError.imageTooLarge(maxBytes: maxChatImageBytes());
    expect(describeCoreError(tooLarge, en), contains('20.0 MiB'));
    expect(describeCoreError(tooLarge, zh), contains('20.0 MiB'));

    const unsupported = CoreError.imageUnsupportedFormat();
    expect(describeCoreError(unsupported, en), en.chatImageUnsupportedFormat);
    expect(describeCoreError(unsupported, zh), zh.chatImageUnsupportedFormat);

    expect(
      describeCoreError(const CoreError.fileAlreadyExists(), en),
      en.fileAlreadyExists,
    );
    expect(
      describeCoreError(const CoreError.filePermissionDenied(), zh),
      zh.filePermissionDenied,
    );
    expect(
      describeCoreError(const CoreError.operationUnsupported(), en),
      en.fileOperationUnsupported,
    );
  });
}
