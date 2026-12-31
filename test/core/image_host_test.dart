import 'dart:async';
import 'dart:ui';

import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flspeak/core/image_host.dart';
import 'package:flspeak/core/models.dart';
import 'package:flspeak/core/notices.dart';
import 'package:flspeak/core/providers.dart';
import 'package:flspeak/features/workspace/widgets/message_content.dart';
import 'package:flspeak/l10n/app_localizations.dart';

import '../support/fake_rust_lib_api.dart';

class _Api extends FakeRustLibApi {
  bool reject = false;
  Completer<void>? validation;
  int httpPutUploads = 0;
  int cloudUploads = 0;
  int cloudQuotaChecks = 0;
  String? lastCloudCdk;
  CoreError? cloudUploadError;
  CoreError? cloudQuotaError;
  Stream<CoreImageTransferEvent> Function()? cloudUploadStreamHandler;
  CloudImageQuotaView cloudQuota = const CloudImageQuotaView(
    status: 'active',
    expiresAt: 1800446400,
    periodResetsAt: 1799236800,
    monthlyQuotaBytes: 2147483648,
    usedBytes: 536870912,
    maxSingleBytes: 5242880,
    dailyIpUsed: 1,
    dailyIpLimit: 5,
    dailyIpResetsAt: 1799236800,
  );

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

  @override
  Future<CloudImageQuotaView> crateApiSessionCheckCloudImageQuota({
    required String cdk,
  }) async {
    cloudQuotaChecks++;
    lastCloudCdk = cdk;
    if (cloudQuotaError != null) throw cloudQuotaError!;
    return cloudQuota;
  }

  @override
  Future<String> crateApiSessionUploadCloudImage({
    required String cdk,
    required List<int> bytes,
  }) async {
    cloudUploads++;
    lastCloudCdk = cdk;
    if (cloudUploadError != null) throw cloudUploadError!;
    return 'https://i.146514.xyz/202612/deadbeef.webp';
  }

  @override
  Stream<CoreImageTransferEvent> crateApiSessionUploadCloudImageStream({
    required String cdk,
    required List<int> bytes,
  }) async* {
    if (cloudUploadStreamHandler != null) {
      cloudUploads++;
      lastCloudCdk = cdk;
      yield* cloudUploadStreamHandler!();
      return;
    }
    yield CoreImageTransferEvent.uploaded(
      url: await crateApiSessionUploadCloudImage(cdk: cdk, bytes: bytes),
    );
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

  setUpAll(() => overrideRustLibApi(api));
  setUp(() {
    api.imageUploadSettings = const CoreImageUploadSettings(
      mode: CoreImageUploadMode.flspeakCloud,
      modeExplicit: false,
    );
    api.imageUploadSaveError = null;
    api.reject = false;
    api.validation = null;
    api.httpPutUploads = 0;
    api.cloudUploads = 0;
    api.cloudQuotaChecks = 0;
    api.lastCloudCdk = null;
    api.cloudUploadError = null;
    api.cloudQuotaError = null;
    api.cloudUploadStreamHandler = null;
    api.cloudQuota = const CloudImageQuotaView(
      status: 'active',
      expiresAt: 1800446400,
      periodResetsAt: 1799236800,
      monthlyQuotaBytes: 2147483648,
      usedBytes: 536870912,
      maxSingleBytes: 5242880,
      dailyIpUsed: 1,
      dailyIpLimit: 5,
      dailyIpResetsAt: 1799236800,
    );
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
      expect(loaded.mode, ImageUploadMode.flspeakCloud);
      expect(loaded.httpPut, isNull);
    },
  );

  test('fresh installs default to Cloud host mode and mode switching preserves HTTP PUT config', () async {
    final first = ProviderContainer();
    addTearDown(first.dispose);
    final initial = await first.read(imageUploadSettingsProvider.future);
    expect(initial.mode, ImageUploadMode.flspeakCloud);
    expect(initial.modeExplicit, isFalse);
    expect(initial.httpPut, isNull);
    expect(flspeakSponsorUrl, 'https://flspeak.dreamhax.cc/#/sponsor');
    expect(
      flspeakSponsorUrlForLocale(const Locale('zh')),
      'https://flspeak.dreamhax.cc/?lang=zh#/sponsor',
    );
    expect(
      flspeakSponsorUrlForLocale(const Locale('zh', 'CN')),
      'https://flspeak.dreamhax.cc/?lang=zh#/sponsor',
    );
    expect(
      flspeakSponsorUrlForLocale(const Locale('en')),
      'https://flspeak.dreamhax.cc/?lang=en#/sponsor',
    );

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
    expect(cleared.modeExplicit, isFalse);
    expect(cleared.httpPut, isNull);
    expect(api.imageUploadSettings.httpPutUploadBase, isNull);
    expect(api.imageUploadSettings.httpPutPublicBase, isNull);
    expect(api.imageUploadSettings.httpPutToken, isNull);
    expect(api.imageUploadSettings.modeExplicit, isFalse);
  });

  test(
    'saveSettings surfaces SecretsLocked without mutating cached state',
    () async {
      const cdk = 'FLS-2345-6789-ABCD-EFGH';
      api.imageUploadSettings = const CoreImageUploadSettings(
        mode: CoreImageUploadMode.flspeakCloud,
        modeExplicit: true,
        cloudCdk: cdk,
      );
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final loaded = await container.read(imageUploadSettingsProvider.future);
      expect(loaded.cloudCdk, cdk);

      api.imageUploadSaveError = const CoreError.secretsLocked(
        message: 'secret store locked',
      );
      await expectLater(
        container
            .read(imageUploadSettingsProvider.notifier)
            .saveCloudCdk('FLS-9999-9999-9999-9999'),
        throwsA(isA<CoreError_SecretsLocked>()),
      );
      expect(
        container.read(imageUploadSettingsProvider).requireValue.cloudCdk,
        cdk,
      );
      expect(api.imageUploadSettings.cloudCdk, cdk);
    },
  );

  test(
    'TS server upload failure never silently falls back to saved HTTP PUT host',
    () async {
      api.imageUploadSettings = const CoreImageUploadSettings(
        mode: CoreImageUploadMode.tsServer,
        modeExplicit: true,
        httpPutUploadBase: 'https://upload.example.com/',
        httpPutPublicBase: 'https://images.example.com/',
        httpPutToken: 'secret',
      );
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
      api.imageUploadSettings = const CoreImageUploadSettings(
        mode: CoreImageUploadMode.tsServer,
        modeExplicit: true,
      );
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

  test('3-mode switching preserves both cloudCdk and httpPut, and clearing one keeps the other', () async {
    const httpPut = ImageHostConfiguration(
      uploadBase: 'https://upload.example.com/',
      publicBase: 'https://images.example.com/',
      token: 'http-token',
    );
    const cdk = 'FLS-2345-6789-ABCD-EFGH';
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final controller = container.read(imageUploadSettingsProvider.notifier);
    await container.read(imageUploadSettingsProvider.future);

    await controller.saveHttpPut(httpPut);
    await controller.saveSettings(
      const ImageUploadSettings(
        mode: ImageUploadMode.flspeakCloud,
        httpPut: httpPut,
        cloudCdk: '  $cdk  ',
      ),
    );
    expect(api.lastCloudCdk, cdk);
    expect(api.cloudQuotaChecks, 1);

    await controller.setMode(ImageUploadMode.tsServer);
    final reloaded = ProviderContainer();
    addTearDown(reloaded.dispose);
    final loaded = await reloaded.read(imageUploadSettingsProvider.future);
    expect(loaded.mode, ImageUploadMode.tsServer);
    expect(loaded.modeExplicit, isTrue);
    expect(loaded.cloudCdk, cdk);
    expect(loaded.httpPut, httpPut);

    // Clearing HTTP PUT preserves cloudCdk and keeps storage entry.
    await reloaded.read(imageUploadSettingsProvider.notifier).saveHttpPut(null);
    final afterClearHttp = ProviderContainer();
    addTearDown(afterClearHttp.dispose);
    final httpCleared = await afterClearHttp.read(
      imageUploadSettingsProvider.future,
    );
    expect(httpCleared.mode, ImageUploadMode.tsServer);
    expect(httpCleared.httpPut, isNull);
    expect(httpCleared.cloudCdk, cdk);
    expect(api.imageUploadSettings.cloudCdk, cdk);

    // Re-save HTTP PUT, switch to cloud, then clear only cloudCdk.
    final c = afterClearHttp.read(imageUploadSettingsProvider.notifier);
    await c.saveHttpPut(httpPut);
    await c.setMode(ImageUploadMode.flspeakCloud);
    await c.clearCloudCdk();
    final afterClearCloud = ProviderContainer();
    addTearDown(afterClearCloud.dispose);
    final cloudCleared = await afterClearCloud.read(
      imageUploadSettingsProvider.future,
    );
    expect(cloudCleared.mode, ImageUploadMode.flspeakCloud);
    expect(cloudCleared.cloudCdk, isNull);
    expect(cloudCleared.httpPut, httpPut);
    expect(api.imageUploadSettings.mode, CoreImageUploadMode.flspeakCloud);
    expect(api.imageUploadSettings.httpPutToken, 'http-token');

    // Deleting the last remaining config clears persisted fields and modeExplicit.
    await afterClearCloud
        .read(imageUploadSettingsProvider.notifier)
        .saveHttpPut(null);
    expect(api.imageUploadSettings.cloudCdk, isNull);
    expect(api.imageUploadSettings.httpPutUploadBase, isNull);
    expect(api.imageUploadSettings.modeExplicit, isFalse);

    // Explicitly selecting tsServer persists modeExplicit: true.
    await afterClearCloud
        .read(imageUploadSettingsProvider.notifier)
        .setMode(ImageUploadMode.tsServer);
    final explicitReload = ProviderContainer();
    addTearDown(explicitReload.dispose);
    final explicit = await explicitReload.read(
      imageUploadSettingsProvider.future,
    );
    expect(explicit.mode, ImageUploadMode.tsServer);
    expect(explicit.modeExplicit, isTrue);
    expect(api.imageUploadSettings.mode, CoreImageUploadMode.tsServer);
  });

  test(
    'saveCloudCdk validates once, persists modeExplicit and preserves httpPut',
    () async {
      const httpPut = ImageHostConfiguration(
        uploadBase: 'https://upload.example.com/',
        publicBase: 'https://images.example.com/',
        token: 'keep-http',
      );
      const cdk = 'FLS-2345-6789-ABCD-EFGH';
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final controller = container.read(imageUploadSettingsProvider.notifier);
      await container.read(imageUploadSettingsProvider.future);
      await controller.saveHttpPut(httpPut);

      await expectLater(
        controller.saveCloudCdk('   '),
        throwsA(isA<CoreError_CloudCdkInvalid>()),
      );
      expect(api.cloudQuotaChecks, 0);

      final quota = await controller.saveCloudCdk('  $cdk  ');
      expect(quota.status, 'active');
      expect(api.cloudQuotaChecks, 1);
      expect(api.lastCloudCdk, cdk);
      final stored = container.read(imageUploadSettingsProvider).requireValue;
      expect(stored.mode, ImageUploadMode.flspeakCloud);
      expect(stored.modeExplicit, isTrue);
      expect(stored.cloudCdk, cdk);
      expect(stored.httpPut, httpPut);

      expect(api.imageUploadSettings.mode, CoreImageUploadMode.flspeakCloud);
      expect(api.imageUploadSettings.cloudCdk, cdk);
      expect(api.imageUploadSettings.httpPutToken, 'keep-http');

      api.cloudQuota = const CloudImageQuotaView(
        status: 'expired',
        expiresAt: 1700000000,
        periodResetsAt: 1700000000,
        monthlyQuotaBytes: 2147483648,
        usedBytes: 0,
        maxSingleBytes: 5242880,
        dailyIpUsed: 0,
        dailyIpLimit: 5,
        dailyIpResetsAt: 1700000000,
      );
      await expectLater(
        controller.saveCloudCdk('FLS-9999-9999-9999-9999'),
        throwsA(isA<CoreError_CloudCdkExpired>()),
      );
      expect(
        container.read(imageUploadSettingsProvider).requireValue.cloudCdk,
        cdk,
      );

      api.cloudQuota = const CloudImageQuotaView(
        status: 'blocked',
        expiresAt: 1800446400,
        periodResetsAt: 1799236800,
        monthlyQuotaBytes: 2147483648,
        usedBytes: 0,
        maxSingleBytes: 5242880,
        dailyIpUsed: 0,
        dailyIpLimit: 5,
        dailyIpResetsAt: 1799236800,
      );
      await expectLater(
        controller.saveCloudCdk('FLS-8888-8888-8888-8888'),
        throwsA(isA<CoreError_CloudCdkBlocked>()),
      );
      expect(
        container.read(imageUploadSettingsProvider).requireValue.cloudCdk,
        cdk,
      );
    },
  );

  test('flspeakCloud validation rejects empty, expired, and blocked codes before saving', () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final controller = container.read(imageUploadSettingsProvider.notifier);
    await container.read(imageUploadSettingsProvider.future);

    await expectLater(
      controller.saveSettings(
        const ImageUploadSettings(
          mode: ImageUploadMode.flspeakCloud,
          cloudCdk: '   ',
        ),
      ),
      throwsA(isA<CoreError_CloudCdkInvalid>()),
    );
    expect(api.cloudQuotaChecks, 0);

    api.cloudQuota = const CloudImageQuotaView(
      status: 'expired',
      expiresAt: 1700000000,
      periodResetsAt: 1700000000,
      monthlyQuotaBytes: 2147483648,
      usedBytes: 0,
      maxSingleBytes: 5242880,
      dailyIpUsed: 0,
      dailyIpLimit: 5,
      dailyIpResetsAt: 1700000000,
    );
    await expectLater(
      controller.saveSettings(
        const ImageUploadSettings(
          mode: ImageUploadMode.flspeakCloud,
          cloudCdk: 'FLS-2345-6789-ABCD-EFGH',
        ),
      ),
      throwsA(isA<CoreError_CloudCdkExpired>()),
    );

    api.cloudQuota = const CloudImageQuotaView(
      status: 'blocked',
      expiresAt: 1800446400,
      periodResetsAt: 1799236800,
      monthlyQuotaBytes: 2147483648,
      usedBytes: 0,
      maxSingleBytes: 5242880,
      dailyIpUsed: 0,
      dailyIpLimit: 5,
      dailyIpResetsAt: 1799236800,
    );
    await expectLater(
      controller.saveSettings(
        const ImageUploadSettings(
          mode: ImageUploadMode.flspeakCloud,
          cloudCdk: 'FLS-2345-6789-ABCD-EFGH',
        ),
      ),
      throwsA(isA<CoreError_CloudCdkBlocked>()),
    );
    expect(api.imageUploadSettings.cloudCdk, isNull);
    expect(api.imageUploadSettings.modeExplicit, isFalse);
  });

  test('flspeakCloud supports direct, channel, and server scopes without falling back', () async {
    const cdk = 'FLS-2345-6789-ABCD-EFGH';
    api.imageUploadSettings = const CoreImageUploadSettings(
      mode: CoreImageUploadMode.flspeakCloud,
      modeExplicit: true,
      cloudCdk: cdk,
      httpPutUploadBase: 'https://upload.example.com/',
      httpPutPublicBase: 'https://images.example.com/',
      httpPutToken: 'secret',
    );
    final core = _FakeCoreSession();
    for (final scope in ChatScope.values) {
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          sessionViewProvider.overrideWith(
            () => _ConnectedSessionController(
              SessionView(
                state: const CoreSessionState.connected(
                  clientId: 1,
                  channelId: 5,
                ),
                chatScope: scope,
              ),
            ),
          ),
        ],
      );
      final url = await container
          .read(sessionViewProvider.notifier)
          .uploadChatImage(Uint8List.fromList([1, 2, 3]));
      expect(url, 'https://i.146514.xyz/202612/deadbeef.webp');
      container.dispose();
    }
    expect(api.cloudUploads, 3);
    expect(api.httpPutUploads, 0);
    expect(core.tsUploadCalls, 0);

    // Upload failure must never fall back to HTTP PUT or TS server files.
    api.cloudUploadError = const CoreError.cloudCdkBlocked();
    final failing = ProviderContainer(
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
    addTearDown(failing.dispose);
    final result = await failing
        .read(sessionViewProvider.notifier)
        .uploadChatImage(Uint8List.fromList([1, 2, 3]));
    expect(result, isNull);
    expect(api.cloudUploads, 4);
    expect(api.httpPutUploads, 0);
    expect(core.tsUploadCalls, 0);
  });

  test('fresh install and cleared Cloud CDK emit clickable NoticeCenter guidance with zero outbound calls', () async {
    final core = _FakeCoreSession();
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

    // Fresh install (never opened Settings) already defaults to flspeakCloud with no CDK.
    final session = container.read(sessionViewProvider.notifier);
    expect(await session.pickChatImage(), isNull);
    final freshPick = container.read(noticeCenterProvider).first;
    expect(freshPick.tone, NoticeTone.info);
    expect(freshPick.action, NoticeAction.openImageUploadSettings);
    expect(
      freshPick.message,
      lookupAppLocalizations(const Locale('en')).cloudImageCdkRequired,
    );
    expect(api.cloudQuotaChecks, 0);

    // Configure a CDK, then clear it; mode stays flspeakCloud with zero quota calls.
    await container
        .read(imageUploadSettingsProvider.notifier)
        .saveCloudCdk('FLS-2345-6789-ABCD-EFGH');
    expect(api.cloudQuotaChecks, 1);
    await container.read(imageUploadSettingsProvider.notifier).clearCloudCdk();
    expect(api.cloudQuotaChecks, 1);
    expect(api.imageUploadSettings.mode, CoreImageUploadMode.flspeakCloud);
    expect(api.imageUploadSettings.cloudCdk, isNull);

    // 1. pickChatImage
    expect(await session.pickChatImage(), isNull);
    final pickNotice = container.read(noticeCenterProvider).first;
    expect(pickNotice.tone, NoticeTone.info);
    expect(pickNotice.action, NoticeAction.openImageUploadSettings);
    expect(pickNotice.id, greaterThan(freshPick.id));

    // 2. pasteChatImage with clipboard bytes
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('pasteboard'), (
          call,
        ) async {
          return Uint8List.fromList([1, 2, 3]);
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel('pasteboard'), null),
    );
    final paste = await session.pasteChatImage();
    expect(paste.handled, isTrue);
    expect(paste.image, isNull);
    final pasteNotice = container.read(noticeCenterProvider).first;
    expect(pasteNotice.tone, NoticeTone.info);
    expect(pasteNotice.action, NoticeAction.openImageUploadSettings);
    expect(pasteNotice.id, greaterThan(pickNotice.id));

    // 3. uploadChatImage
    expect(
      await session.uploadChatImage(Uint8List.fromList([1, 2, 3])),
      isNull,
    );
    final uploadNotice = container.read(noticeCenterProvider).first;
    expect(uploadNotice.tone, NoticeTone.info);
    expect(uploadNotice.action, NoticeAction.openImageUploadSettings);
    expect(uploadNotice.id, greaterThan(pasteNotice.id));
    expect(api.cloudUploads, 0);
    expect(core.tsUploadCalls, 0);
  });

  test('uploadChatImage propagates streamed upload progress ratios', () async {
    api.imageUploadSettings = const CoreImageUploadSettings(
      mode: CoreImageUploadMode.flspeakCloud,
      modeExplicit: true,
      cloudCdk: 'FLS-2345-6789-ABCD-EFGH',
    );
    api.cloudUploadStreamHandler = () async* {
      yield const CoreImageTransferEvent.progress(transferred: 0, total: null);
      yield const CoreImageTransferEvent.progress(transferred: 25, total: 100);
      yield const CoreImageTransferEvent.progress(transferred: 100, total: 100);
      yield const CoreImageTransferEvent.uploaded(
        url: 'https://i.146514.xyz/202612/streamed.webp',
      );
    };
    final core = _FakeCoreSession();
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

    final progress = <double?>[];
    final url = await container
        .read(sessionViewProvider.notifier)
        .uploadChatImage(
          Uint8List.fromList([1, 2, 3]),
          onProgress: progress.add,
        );
    expect(url, 'https://i.146514.xyz/202612/streamed.webp');
    expect(progress, [null, 0.25, 1.0, 1.0]);
  });

  test('uploadChatImage propagates typed CoreError from CoreImageTransferEvent.failed', () async {
    api.imageUploadSettings = const CoreImageUploadSettings(
      mode: CoreImageUploadMode.flspeakCloud,
      modeExplicit: true,
      cloudCdk: 'FLS-2345-6789-ABCD-EFGH',
    );
    api.cloudUploadStreamHandler = () async* {
      yield const CoreImageTransferEvent.failed(
        error: CoreError.imageTooLarge(maxBytes: 5 * 1024 * 1024),
      );
    };
    final core = _FakeCoreSession();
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

    final url = await container
        .read(sessionViewProvider.notifier)
        .uploadChatImage(Uint8List.fromList([1, 2, 3]));
    expect(url, isNull);
    final notice = container.read(noticeCenterProvider).first;
    final en = lookupAppLocalizations(const Locale('en'));
    expect(
      notice.message,
      describeCoreError(
        const CoreError.imageTooLarge(maxBytes: 5 * 1024 * 1024),
        en,
      ),
    );
  });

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
      describeCoreError(const CoreError.cloudCdkInvalid(), en),
      en.cloudImageErrorInvalid,
    );
    expect(
      describeCoreError(const CoreError.cloudCdkInvalid(), zh),
      zh.cloudImageErrorInvalid,
    );
    expect(
      describeCoreError(const CoreError.cloudCdkExpired(), en),
      en.cloudImageErrorExpired,
    );
    expect(
      describeCoreError(const CoreError.cloudCdkExpired(), zh),
      zh.cloudImageErrorExpired,
    );
    expect(
      describeCoreError(const CoreError.cloudCdkBlocked(), en),
      en.cloudImageErrorBlocked,
    );
    expect(
      describeCoreError(const CoreError.cloudCdkBlocked(), zh),
      zh.cloudImageErrorBlocked,
    );
    expect(
      describeCoreError(const CoreError.cloudQuotaExceeded(resetsAt: null), en),
      en.cloudImageErrorQuotaExceeded,
    );
    expect(
      describeCoreError(const CoreError.cloudQuotaExceeded(resetsAt: null), zh),
      zh.cloudImageErrorQuotaExceeded,
    );
    final resetTs = DateTime.utc(2027, 5, 1, 12).millisecondsSinceEpoch ~/ 1000;
    expect(
      describeCoreError(CoreError.cloudQuotaExceeded(resetsAt: resetTs), en),
      contains(formatLocalEpochDate(resetTs)),
    );
    expect(
      describeCoreError(CoreError.cloudQuotaExceeded(resetsAt: resetTs), zh),
      contains(formatLocalEpochDate(resetTs)),
    );
    expect(
      describeCoreError(const CoreError.cloudDailyIpLimit(resetsAt: null), en),
      en.cloudImageErrorDailyIpLimit,
    );
    expect(
      describeCoreError(const CoreError.cloudDailyIpLimit(resetsAt: null), zh),
      zh.cloudImageErrorDailyIpLimit,
    );
    expect(
      describeCoreError(const CoreError.cloudContentBlocked(), en),
      en.cloudImageErrorContentBlocked,
    );
    expect(
      describeCoreError(const CoreError.cloudContentBlocked(), zh),
      zh.cloudImageErrorContentBlocked,
    );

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
    expect(
      describeCoreError(const CoreError.permissionDenied(), en),
      en.errorPermissionDenied,
    );
    expect(
      describeCoreError(const CoreError.permissionDenied(), zh),
      zh.errorPermissionDenied,
    );
    expect(
      describeCoreError(const CoreError.memberUnavailable(), en),
      en.kickTargetUnavailable,
    );
    expect(
      describeCoreError(const CoreError.memberUnavailable(), zh),
      zh.kickTargetUnavailable,
    );
    expect(
      describeCoreError(const CoreError.groupUnavailable(), en),
      en.groupActionUnavailable,
    );
    expect(
      describeCoreError(const CoreError.groupUnavailable(), zh),
      zh.groupActionUnavailable,
    );
    expect(
      describeCoreError(const CoreError.operationFailed(), en),
      en.noticeUnknown,
    );
    expect(
      describeCoreError(const CoreError.operationFailed(), zh),
      zh.noticeUnknown,
    );
  });

  test('uploadChatImage routes cloud quota/IP limits to clickable warning banners and blocks content as error', () async {
    api.imageUploadSettings = const CoreImageUploadSettings(
      mode: CoreImageUploadMode.flspeakCloud,
      modeExplicit: true,
      cloudCdk: 'FLS-2345-6789-ABCD-EFGH',
    );
    final core = _FakeCoreSession();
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

    final resetTs = DateTime.utc(2027, 5, 1, 12).millisecondsSinceEpoch ~/ 1000;
    api.cloudUploadError = CoreError.cloudQuotaExceeded(resetsAt: resetTs);
    expect(
      await container
          .read(sessionViewProvider.notifier)
          .uploadChatImage(Uint8List.fromList([1, 2, 3])),
      isNull,
    );
    final quotaNotice = container.read(noticeCenterProvider).first;
    expect(quotaNotice.tone, NoticeTone.warning);
    expect(quotaNotice.action, NoticeAction.openImageUploadSettings);
    expect(quotaNotice.message, contains(formatLocalEpochDate(resetTs)));

    api.cloudUploadError = CoreError.cloudDailyIpLimit(resetsAt: resetTs);
    expect(
      await container
          .read(sessionViewProvider.notifier)
          .uploadChatImage(Uint8List.fromList([1, 2, 3])),
      isNull,
    );
    final ipNotice = container.read(noticeCenterProvider).first;
    expect(ipNotice.tone, NoticeTone.warning);
    expect(ipNotice.action, NoticeAction.openImageUploadSettings);
    expect(
      ipNotice.message,
      lookupAppLocalizations(const Locale('en')).cloudImageErrorDailyIpLimit,
    );

    api.cloudUploadError = const CoreError.cloudContentBlocked();
    expect(
      await container
          .read(sessionViewProvider.notifier)
          .uploadChatImage(Uint8List.fromList([1, 2, 3])),
      isNull,
    );
    final contentNotice = container.read(noticeCenterProvider).first;
    expect(contentNotice.tone, NoticeTone.error);
    expect(contentNotice.action, isNull);
    expect(
      contentNotice.message,
      lookupAppLocalizations(const Locale('en')).cloudImageErrorContentBlocked,
    );
  });

  test('uploadChatImage emits 85% low-quota warning once per (CDK, periodResetsAt) cycle', () async {
    const total = 1000 * 1024 * 1024;
    api.imageUploadSettings = const CoreImageUploadSettings(
      mode: CoreImageUploadMode.flspeakCloud,
      modeExplicit: true,
      cloudCdk: 'FLS-2345-6789-ABCD-EFGH',
    );
    final core = _FakeCoreSession();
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

    // 80%: below threshold, no warning
    api.cloudUploadStreamHandler = () async* {
      yield const CoreImageTransferEvent.uploaded(
        url: 'https://i.146514.xyz/202612/below.webp',
        cloudQuota: CloudUploadQuotaView(
          usedBytes: 800 * 1024 * 1024,
          monthlyQuotaBytes: total,
          periodResetsAt: 1900000000,
          dailyIpUsed: 1,
          dailyIpLimit: 5,
          dailyIpResetsAt: 1899999999,
        ),
      );
    };
    expect(
      await container
          .read(sessionViewProvider.notifier)
          .uploadChatImage(Uint8List.fromList([1, 2, 3])),
      'https://i.146514.xyz/202612/below.webp',
    );
    expect(container.read(noticeCenterProvider), isEmpty);

    // 85%: first crossing emits clickable warning
    api.cloudUploadStreamHandler = () async* {
      yield const CoreImageTransferEvent.uploaded(
        url: 'https://i.146514.xyz/202612/warn1.webp',
        cloudQuota: CloudUploadQuotaView(
          usedBytes: 850 * 1024 * 1024,
          monthlyQuotaBytes: total,
          periodResetsAt: 1900000000,
          dailyIpUsed: 1,
          dailyIpLimit: 5,
          dailyIpResetsAt: 1899999999,
        ),
      );
    };
    await container
        .read(sessionViewProvider.notifier)
        .uploadChatImage(Uint8List.fromList([1, 2, 3]));
    final firstNotices = container.read(noticeCenterProvider);
    expect(firstNotices, hasLength(1));
    expect(firstNotices.first.tone, NoticeTone.warning);
    expect(firstNotices.first.action, NoticeAction.openImageUploadSettings);
    expect(firstNotices.first.message, contains('150.0 MiB'));

    // 92% in the same cycle: deduplicated, no duplicate banner
    api.cloudUploadStreamHandler = () async* {
      yield const CoreImageTransferEvent.uploaded(
        url: 'https://i.146514.xyz/202612/warn2.webp',
        cloudQuota: CloudUploadQuotaView(
          usedBytes: 920 * 1024 * 1024,
          monthlyQuotaBytes: total,
          periodResetsAt: 1900000000,
          dailyIpUsed: 1,
          dailyIpLimit: 5,
          dailyIpResetsAt: 1899999999,
        ),
      );
    };
    await container
        .read(sessionViewProvider.notifier)
        .uploadChatImage(Uint8List.fromList([1, 2, 3]));
    expect(container.read(noticeCenterProvider), hasLength(1));
    expect(
      container.read(noticeCenterProvider).first.id,
      firstNotices.first.id,
    );

    // Next rolling cycle crossing 85% notifies again
    api.cloudUploadStreamHandler = () async* {
      yield const CoreImageTransferEvent.uploaded(
        url: 'https://i.146514.xyz/202612/warn3.webp',
        cloudQuota: CloudUploadQuotaView(
          usedBytes: 900 * 1024 * 1024,
          monthlyQuotaBytes: total,
          periodResetsAt: 1902678400,
          dailyIpUsed: 1,
          dailyIpLimit: 5,
          dailyIpResetsAt: 1902678000,
        ),
      );
    };
    await container
        .read(sessionViewProvider.notifier)
        .uploadChatImage(Uint8List.fromList([1, 2, 3]));
    expect(
      container.read(noticeCenterProvider).first.id,
      greaterThan(firstNotices.first.id),
    );
    expect(
      container.read(noticeCenterProvider).first.message,
      contains('100.0 MiB'),
    );
  });

  test('deriveCloudThumbnailUrl only rewrites valid paired cloud p_ URLs', () {
    const paired =
        'https://i.146514.xyz/202612/p_0123456789abcdef0123456789abcdef.webp';
    const thumb =
        'https://i.146514.xyz/202612/t_0123456789abcdef0123456789abcdef.webp';
    expect(deriveCloudThumbnailUrl(paired), thumb);

    const pairedUpperPng =
        'https://i.146514.xyz/202612/p_0123456789ABCDEF0123456789ABCDEF.PNG';
    expect(deriveCloudThumbnailUrl(pairedUpperPng), thumb);

    const pairedUpperWebp =
        'https://i.146514.xyz/202612/p_0123456789abcdef0123456789abcdef.WEBP';
    expect(deriveCloudThumbnailUrl(pairedUpperWebp), thumb);

    for (final raw in [
      'https://i.146514.xyz/202612/0123456789abcdef0123456789abcdef.webp',
      'https://i.146514.xyz/202612/t_0123456789abcdef0123456789abcdef.webp',
      'https://i.146514.xyz/202612/P_0123456789abcdef0123456789abcdef.webp',
      'https://i.146514.xyz/202612/p_0123456789abcdef0123456789abcdef.foo.webp',
      'https://i.146514.xyz/202612/p_short.webp',
      'https://i.146514.xyz/202612/extra/p_0123456789abcdef0123456789abcdef.webp',
      'https://other.example.com/202612/p_0123456789abcdef0123456789abcdef.webp',
      'https://i.146514.xyz/202612/p_0123456789abcdef0123456789abcdef.webp?v=1',
      'http://i.146514.xyz/202612/p_0123456789abcdef0123456789abcdef.webp',
      'tsfile://5/flspeak-images/p_0123456789abcdef0123456789abcdef.webp',
    ]) {
      expect(deriveCloudThumbnailUrl(raw), isNull, reason: raw);
    }
  });
}
