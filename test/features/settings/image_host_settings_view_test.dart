import 'dart:async';

import 'package:flspeak/core/image_host.dart';
import 'package:flspeak/core/models.dart';
import 'package:flspeak/core/notices.dart';
import 'package:flspeak/core/preferences.dart';
import 'package:flspeak/core/providers.dart';
import 'package:flspeak/core/update_check.dart';
import 'package:flspeak/features/settings/settings_page.dart';
import 'package:flspeak/features/settings/widgets/image_host_settings_view.dart';
import 'package:flspeak/features/settings/widgets/settings_section.dart';
import 'package:flspeak/l10n/app_localizations.dart';
import 'package:flspeak/localization.dart';
import 'package:flspeak/theme/app_theme.dart';
import 'package:flspeak/widgets/prism.dart';
import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart'
    hide
        ButtonStyle,
        FilledButton,
        IconButton,
        LinearProgressIndicator,
        OutlinedButton,
        PopupMenuItem,
        Switch,
        TextButton,
        TextField;

import '../../support/fake_rust_lib_api.dart';

class _Core extends Fake implements CoreSession {
  @override
  Future<AudioDevicesView> listAudioDevices() async =>
      const AudioDevicesView(inputs: [], outputs: []);
}

class _Session extends SessionController {
  @override
  SessionView build() => const SessionView();
}

class _FakeApi extends FakeRustLibApi {
  CloudImageQuotaView quota = CloudImageQuotaView(
    status: 'active',
    expiresAt: DateTime.utc(2027, 1, 20, 12).millisecondsSinceEpoch ~/ 1000,
    periodResetsAt:
        DateTime.utc(2027, 1, 10, 12).millisecondsSinceEpoch ~/ 1000,
    monthlyQuotaBytes: 2 * 1024 * 1024 * 1024,
    usedBytes: 512 * 1024 * 1024,
    maxSingleBytes: 5 * 1024 * 1024,
  );
  CoreError? quotaError;
  int quotaCalls = 0;
  int validateCalls = 0;
  Completer<CloudImageQuotaView>? pendingQuota;

  @override
  Future<void> crateApiSessionValidateImageHost({
    required String uploadBase,
    required String publicBase,
  }) async {
    validateCalls++;
  }

  @override
  Future<CloudImageQuotaView> crateApiSessionCheckCloudImageQuota({
    required String cdk,
  }) async {
    quotaCalls++;
    if (pendingQuota != null) {
      return pendingQuota!.future;
    }
    if (quotaError != null) throw quotaError!;
    return quota;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final api = _FakeApi();
  late List<String> openedUrls;

  setUpAll(() => overrideRustLibApi(api));

  setUp(() {
    openedUrls = <String>[];
    api.imageUploadSettings = const CoreImageUploadSettings(
      mode: CoreImageUploadMode.flspeakCloud,
      modeExplicit: false,
    );
    api.imageUploadSaveError = null;
    api.quota = CloudImageQuotaView(
      status: 'active',
      expiresAt: DateTime.utc(2027, 1, 20, 12).millisecondsSinceEpoch ~/ 1000,
      periodResetsAt:
          DateTime.utc(2027, 1, 10, 12).millisecondsSinceEpoch ~/ 1000,
      monthlyQuotaBytes: 2 * 1024 * 1024 * 1024,
      usedBytes: 512 * 1024 * 1024,
      maxSingleBytes: 5 * 1024 * 1024,
    );
    api.quotaError = null;
    api.quotaCalls = 0;
    api.validateCalls = 0;
    api.pendingQuota = null;
  });

  Future<ProviderContainer> pumpSettings(
    WidgetTester tester, {
    Brightness brightness = Brightness.light,
    Locale locale = const Locale('zh'),
  }) async {
    final container = ProviderContainer(
      overrides: [
        coreSessionProvider.overrideWithValue(_Core()),
        sessionViewProvider.overrideWith(_Session.new),
        storePathProvider.overrideWithValue(
          '/tmp/flspeak-test/preferences.json',
        ),
        preferencesStoreProvider.overrideWithValue(
          PreferencesStore.inMemory(
            preferences: SessionPreferences(
              nickname: 'Test',
              locale: locale.languageCode,
            ),
          ),
        ),
        externalUrlOpenerProvider.overrideWithValue((url) async {
          openedUrls.add(url);
          return true;
        }),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        key: ValueKey((brightness, locale)),
        container: container,
        child: MaterialApp(
          theme: buildAppTheme(brightness),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: locale,
          builder: (context, child) =>
              PrismRootScope(brightness: brightness, child: child!),
          home: const SettingsPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return container;
  }

  Future<void> openImageUploadSubpage(
    WidgetTester tester, {
    Locale locale = const Locale('zh'),
  }) async {
    final generalLabel = locale.languageCode == 'en' ? 'General' : '通用';
    final imageLabel = locale.languageCode == 'en' ? 'Image uploads' : '图片上传';
    await tester.tap(find.widgetWithText(SettingsTile, generalLabel));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(SettingsTile, imageLabel));
    await tester.pumpAndSettle();
  }

  Future<void> selectMode(
    WidgetTester tester,
    String optionLabel, {
    Locale locale = const Locale('zh'),
  }) async {
    final modeTitle = locale.languageCode == 'en' ? 'Upload mode' : '上传方式';
    final tile = find.widgetWithText(
      SettingsOptionsTile<ImageUploadMode>,
      modeTitle,
    );
    await tester.ensureVisible(tile);
    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(find.byType(PopupMenu), findsOneWidget);
    await tester.tap(find.text(optionLabel).last);
    await tester.pumpAndSettle();
  }

  testWidgets(
    'navigating General -> Image uploads pushes detail subpage and defaults fresh UI to cloud host',
    (tester) async {
      await pumpSettings(tester);
      await openImageUploadSubpage(tester);

      expect(find.byType(ImageHostSettingsView), findsOneWidget);
      expect(find.byType(FormSheetRoute), findsNothing);
      expect(find.byType(SegmentedControl<ImageUploadMode>), findsNothing);
      expect(
        find.widgetWithText(SettingsOptionsTile<ImageUploadMode>, '上传方式'),
        findsOneWidget,
      );
      // Fresh unconfigured UI defaults to Cloud host while core remains tsServer.
      expect(find.widgetWithText(ListHeader, '云图床'), findsOneWidget);
      expect(find.text('兑换码'), findsOneWidget);
      expect(find.text('清除配置'), findsNothing);
      expect(find.text('HTTP PUT 上传地址'), findsNothing);
      expect(find.byType(Tooltip), findsNothing);

      await tester.tap(find.text('获取兑换码'));
      await tester.pumpAndSettle();
      expect(openedUrls, ['https://flspeak.dreamhax.cc/#/sponsor']);

      // Verify popup menu places Cloud host first.
      final tile = find.widgetWithText(
        SettingsOptionsTile<ImageUploadMode>,
        '上传方式',
      );
      await tester.tap(tile);
      await tester.pumpAndSettle();
      expect(find.byType(PopupMenu), findsOneWidget);
      final cloudY = tester.getTopLeft(find.text('云图床').last).dy;
      final tsY = tester.getTopLeft(find.text('服务器文件').last).dy;
      final httpY = tester.getTopLeft(find.text('自定义图床').last).dy;
      expect(cloudY, lessThan(tsY));
      expect(tsY, lessThan(httpY));
      // Selecting Server files persists modeExplicit: true so reopening stays on it.
      await tester.tap(find.text('服务器文件').last);
      await tester.pumpAndSettle();
      expect(find.byType(ListHeader), findsNothing);
      expect(api.imageUploadSettings.mode, CoreImageUploadMode.tsServer);
      expect(api.imageUploadSettings.modeExplicit, isTrue);

      final backBtn = find.bySemanticsLabel(
        MaterialLocalizations.of(tester.element(find.byType(SettingsPage).last))
            .backButtonTooltip,
      );
      expect(backBtn, findsOneWidget);
      await tester.tap(backBtn);
      await tester.pumpAndSettle();
      expect(find.widgetWithText(SettingsTile, '图片上传'), findsOneWidget);
      expect(find.byType(ImageHostSettingsView), findsNothing);

      // Reopening stays on Server files because mode was explicitly chosen.
      await tester.tap(find.widgetWithText(SettingsTile, '图片上传'));
      await tester.pumpAndSettle();
      expect(find.byType(ListHeader), findsNothing);
      expect(find.text('兑换码'), findsNothing);
    },
  );

  testWidgets(
    'popup selector renders only selected mode section and tsServer persists immediately',
    (tester) async {
      const cdk = 'FLS-2345-6789-ABCD-EFGH';
      api.imageUploadSettings = const CoreImageUploadSettings(
        mode: CoreImageUploadMode.flspeakCloud,
        modeExplicit: true,
        cloudCdk: cdk,
        httpPutUploadBase: 'https://upload.example.com/',
        httpPutPublicBase: 'https://images.example.com/',
        httpPutToken: 'keep-me',
      );

      await pumpSettings(tester);
      await openImageUploadSubpage(tester);

      // Cloud host selected: shows CDK + quota card + sponsor link, hides HTTP PUT and bottom Save/Clear.
      expect(api.quotaCalls, 1);
      expect(find.widgetWithText(ListHeader, '云图床'), findsOneWidget);
      expect(find.text('兑换码'), findsOneWidget);
      expect(find.text('HTTP PUT 上传地址'), findsNothing);
      expect(find.text('保存'), findsNothing);
      expect(find.text('清除配置'), findsNothing);
      expect(find.widgetWithText(TonalChip, '有效'), findsOneWidget);
      expect(find.text('有效期至 2027-01-20'), findsOneWidget);
      expect(find.text('512.0 MiB / 2.0 GiB'), findsOneWidget);
      expect(find.text('剩余额度 1.5 GiB'), findsOneWidget);
      expect(find.text('重置于 2027-01-10'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      expect(find.text('取消'), findsNothing);

      await tester.tap(find.text('获取兑换码'));
      await tester.pumpAndSettle();
      expect(openedUrls, [flspeakSponsorUrl]);

      // Switch to customHttpPut: only HTTP PUT section renders with bottom Save/Clear buttons.
      await selectMode(tester, '自定义图床');
      expect(find.widgetWithText(ListHeader, '自定义图床'), findsOneWidget);
      expect(find.text('HTTP PUT 上传地址'), findsOneWidget);
      expect(find.text('保存'), findsOneWidget);
      expect(find.text('清除配置'), findsOneWidget);
      expect(find.text('兑换码'), findsNothing);
      expect(find.widgetWithText(TonalChip, '有效'), findsNothing);

      // Switch to tsServer: hides all form cards and immediately persists preserving both configs.
      await selectMode(tester, '服务器文件');
      expect(find.text('兑换码'), findsNothing);
      expect(find.text('HTTP PUT 上传地址'), findsNothing);
      expect(find.byType(ListHeader), findsNothing);
      expect(api.quotaCalls, 1);
      expect(api.validateCalls, 0);

      expect(api.imageUploadSettings.mode, CoreImageUploadMode.tsServer);
      expect(api.imageUploadSettings.cloudCdk, cdk);
      expect(api.imageUploadSettings.httpPutToken, 'keep-me');
    },
  );

  testWidgets(
    'eye toggles obscureText, debounce coalesces rapid edits, and Enter saves immediately',
    (tester) async {
      const firstCode = 'FLS-1111-2222-3333-4444';
      const secondCode = 'FLS-2345-6789-ABCD-EFGH';
      final container = await pumpSettings(tester);
      await openImageUploadSubpage(tester);

      // Obscured by default; eye button toggles obscureText cleanly.
      final fieldFinder = find.byType(TextField);
      expect(tester.widget<TextField>(fieldFinder).obscureText, isTrue);
      expect(find.bySemanticsLabel('显示兑换码'), findsOneWidget);
      expect(find.bySemanticsLabel('清除配置'), findsNothing);
      await tester.tap(find.bySemanticsLabel('显示兑换码'));
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(fieldFinder).obscureText, isFalse);
      await tester.tap(find.bySemanticsLabel('隐藏兑换码'));
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(fieldFinder).obscureText, isTrue);

      // Rapid edits within 600ms coalesce into a single quota/save call.
      await tester.enterText(fieldFinder, firstCode);
      await tester.pump(const Duration(milliseconds: 250));
      await tester.enterText(fieldFinder, secondCode);
      await tester.pump(const Duration(milliseconds: 400));
      expect(api.quotaCalls, 0);
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pumpAndSettle();

      expect(api.quotaCalls, 1);
      expect(find.byType(ImageHostSettingsView), findsOneWidget);
      expect(find.widgetWithText(TonalChip, '有效'), findsOneWidget);
      expect(find.bySemanticsLabel('清除配置'), findsOneWidget);
      final notices = container.read(noticeCenterProvider);
      expect(notices, isNotEmpty);
      expect(notices.first.message, '图片上传设置已保存');
      expect(notices.first.tone, NoticeTone.info);

      // Pressing Enter saves immediately without waiting 600ms.
      const enterCode = 'FLS-AAAA-BBBB-CCCC-DDDD';
      await tester.enterText(fieldFinder, enterCode);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(api.quotaCalls, 2);
      expect(api.imageUploadSettings.cloudCdk, enterCode);
    },
  );

  testWidgets('switching mode and disposing cancel pending CDK debounce timer', (
    tester,
  ) async {
    await pumpSettings(tester);
    await openImageUploadSubpage(tester);

    await tester.enterText(find.byType(TextField), 'FLS-2345-6789-ABCD-EFGH');
    await tester.pump(const Duration(milliseconds: 200));
    final tile = find.widgetWithText(
      SettingsOptionsTile<ImageUploadMode>,
      '上传方式',
    );
    // Invoke mode change directly before the 600ms debounce expires so the test
    // verifies _selectMode cancels the timer independently of popup close timing.
    tester
        .widget<SettingsOptionsTile<ImageUploadMode>>(tile)
        .onChanged(ImageUploadMode.customHttpPut);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 800));
    expect(find.text('HTTP PUT 上传地址'), findsOneWidget);
    expect(api.quotaCalls, 0);

    await selectMode(tester, '云图床');
    await tester.enterText(find.byType(TextField), 'FLS-3456-789A-BCDE-FGHJ');
    await tester.pump(const Duration(milliseconds: 200));
    final backBtn = find.bySemanticsLabel(
      MaterialLocalizations.of(tester.element(find.byType(SettingsPage).last))
          .backButtonTooltip,
    );
    await tester.tap(backBtn);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 800));
    expect(api.quotaCalls, 0);
  });

  testWidgets(
    'expired status and invalid CDK errors render inline without popping',
    (tester) async {
      const cdk = 'FLS-2345-6789-ABCD-EFGH';
      api.imageUploadSettings = const CoreImageUploadSettings(
        mode: CoreImageUploadMode.flspeakCloud,
        modeExplicit: true,
        cloudCdk: cdk,
      );
      api.quota = CloudImageQuotaView(
        status: 'expired',
        expiresAt: DateTime.utc(2026, 1, 15, 12).millisecondsSinceEpoch ~/ 1000,
        periodResetsAt:
            DateTime.utc(2026, 1, 15, 12).millisecondsSinceEpoch ~/ 1000,
        monthlyQuotaBytes: 2 * 1024 * 1024 * 1024,
        usedBytes: 2 * 1024 * 1024 * 1024,
        maxSingleBytes: 5 * 1024 * 1024,
      );

      await pumpSettings(tester);
      await openImageUploadSubpage(tester);

      expect(find.widgetWithText(TonalChip, '已过期'), findsOneWidget);
      expect(find.text('剩余额度 0 B'), findsOneWidget);

      // Quota card refresh surfaces invalid CDK error inline.
      api.quotaError = const CoreError.cloudCdkInvalid();
      await tester.tap(find.bySemanticsLabel('刷新额度'));
      await tester.pumpAndSettle();
      expect(find.text('兑换码无效。'), findsOneWidget);

      // Hot-saving an expired code surfaces inline error without popping.
      api.quotaError = null;
      await tester.enterText(find.byType(TextField), 'FLS-9999-9999-9999-9999');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(find.byType(ImageHostSettingsView), findsOneWidget);
      expect(find.text('兑换码已过期。'), findsOneWidget);
    },
  );

  testWidgets('ignores late quota reply after navigating back', (tester) async {
    api.imageUploadSettings = const CoreImageUploadSettings(
      mode: CoreImageUploadMode.flspeakCloud,
      modeExplicit: true,
      cloudCdk: 'FLS-2345-6789-ABCD-EFGH',
    );
    final pending = Completer<CloudImageQuotaView>();
    api.pendingQuota = pending;

    await pumpSettings(tester);
    await tester.tap(find.widgetWithText(SettingsTile, '通用'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(SettingsTile, '图片上传'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    expect(api.quotaCalls, 1);
    final backBtn = find.descendant(
      of: find.byType(SettingsPage).last,
      matching: find.bySemanticsLabel(
        MaterialLocalizations.of(tester.element(find.byType(SettingsPage).last))
            .backButtonTooltip,
      ),
    );
    await tester.tap(backBtn);
    await tester.pumpAndSettle();

    pending.complete(
      CloudImageQuotaView(
        status: 'blocked',
        expiresAt: DateTime.utc(2026, 6, 1, 12).millisecondsSinceEpoch ~/ 1000,
        periodResetsAt:
            DateTime.utc(2026, 5, 1, 12).millisecondsSinceEpoch ~/ 1000,
        monthlyQuotaBytes: 2 * 1024 * 1024 * 1024,
        usedBytes: 1024,
        maxSingleBytes: 5 * 1024 * 1024,
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'inline clear removes cloudCdk, preserves httpPut, and stays on cloud host with empty field',
    (tester) async {
      api.imageUploadSettings = const CoreImageUploadSettings(
        mode: CoreImageUploadMode.flspeakCloud,
        modeExplicit: true,
        cloudCdk: 'FLS-2345-6789-ABCD-EFGH',
        httpPutUploadBase: 'https://upload.example.com/',
        httpPutPublicBase: 'https://images.example.com/',
        httpPutToken: 'keep-me',
      );

      await pumpSettings(tester);
      await openImageUploadSubpage(tester);
      await tester.tap(find.bySemanticsLabel('清除配置'));
      await tester.pumpAndSettle();

      expect(find.byType(ImageHostSettingsView), findsOneWidget);
      expect(find.widgetWithText(ListHeader, '云图床'), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty,
      );
      expect(find.widgetWithText(TonalChip, '有效'), findsNothing);
      expect(api.imageUploadSettings.mode, CoreImageUploadMode.flspeakCloud);
      expect(api.imageUploadSettings.cloudCdk, isNull);
      expect(api.imageUploadSettings.httpPutToken, 'keep-me');
    },
  );

  testWidgets(
    'clearing HTTP PUT preserves cloudCdk and stays on page in tsServer mode',
    (tester) async {
      api.imageUploadSettings = const CoreImageUploadSettings(
        mode: CoreImageUploadMode.customHttpPut,
        modeExplicit: true,
        cloudCdk: 'FLS-2345-6789-ABCD-EFGH',
        httpPutUploadBase: 'https://upload.example.com/',
        httpPutPublicBase: 'https://images.example.com/',
        httpPutToken: 'remove-me',
      );

      await pumpSettings(tester);
      await openImageUploadSubpage(tester);
      await tester.tap(find.text('清除配置'));
      await tester.pumpAndSettle();

      expect(find.byType(ImageHostSettingsView), findsOneWidget);
      expect(find.text('HTTP PUT 上传地址'), findsNothing);
      expect(api.imageUploadSettings.mode, CoreImageUploadMode.tsServer);
      expect(api.imageUploadSettings.cloudCdk, 'FLS-2345-6789-ABCD-EFGH');
      expect(api.imageUploadSettings.httpPutUploadBase, isNull);
      expect(api.imageUploadSettings.httpPutPublicBase, isNull);
      expect(api.imageUploadSettings.httpPutToken, isNull);
    },
  );

  testWidgets('renders cleanly in dark and light themes with English locale', (
    tester,
  ) async {
    api.imageUploadSettings = const CoreImageUploadSettings(
      mode: CoreImageUploadMode.flspeakCloud,
      modeExplicit: true,
      cloudCdk: 'FLS-2345-6789-ABCD-EFGH',
    );

    await pumpSettings(
      tester,
      brightness: Brightness.dark,
      locale: const Locale('en'),
    );
    await openImageUploadSubpage(tester, locale: const Locale('en'));

    expect(find.text('Upload mode'), findsOneWidget);
    expect(find.text('Cloud host'), findsWidgets);
    expect(find.text('Get redemption code'), findsOneWidget);
    expect(find.widgetWithText(TonalChip, 'Active'), findsOneWidget);
    expect(find.byType(SurfaceCard), findsNWidgets(2));
    expect(find.byType(Tooltip), findsNothing);
    expect(tester.takeException(), isNull);

    await pumpSettings(
      tester,
      brightness: Brightness.light,
      locale: const Locale('en'),
    );
    await openImageUploadSubpage(tester, locale: const Locale('en'));
    expect(find.widgetWithText(TonalChip, 'Active'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'selecting Cloud host without CDK persists mode offline and emits NoticeCenter guidance',
    (tester) async {
      final container = await pumpSettings(tester);
      await openImageUploadSubpage(tester);

      // Move to Server files first so we can explicitly select Cloud host with no CDK.
      await selectMode(tester, '服务器文件');
      expect(api.imageUploadSettings.mode, CoreImageUploadMode.tsServer);
      await selectMode(tester, '云图床');
      expect(api.quotaCalls, 0);
      expect(api.imageUploadSettings.mode, CoreImageUploadMode.flspeakCloud);
      expect(api.imageUploadSettings.modeExplicit, isTrue);
      final guide = container.read(noticeCenterProvider).first;
      expect(guide.tone, NoticeTone.info);
      expect(guide.message, '尚未填写兑换码，填写后即可使用云图床');
    },
  );

  testWidgets(
    'switching Server files back to Cloud host with a saved CDK persists mode',
    (tester) async {
      const cdk = 'FLS-2345-6789-ABCD-EFGH';
      api.imageUploadSettings = const CoreImageUploadSettings(
        mode: CoreImageUploadMode.tsServer,
        modeExplicit: true,
        cloudCdk: cdk,
      );
      await pumpSettings(tester);
      await openImageUploadSubpage(tester);
      await selectMode(tester, '云图床');
      expect(api.quotaCalls, 1);
      expect(api.imageUploadSettings.mode, CoreImageUploadMode.flspeakCloud);
      expect(api.imageUploadSettings.modeExplicit, isTrue);
      expect(api.imageUploadSettings.cloudCdk, cdk);
      expect(find.widgetWithText(TonalChip, '有效'), findsOneWidget);
    },
  );

  testWidgets(
    'non-validation save errors route through NoticeCenter instead of inline form text',
    (tester) async {
      final container = await pumpSettings(tester);
      await openImageUploadSubpage(tester);

      // 1. CoreError.internal
      api.imageUploadSaveError = const CoreError.internal(
        message: 'write failed',
      );
      await tester.enterText(find.byType(TextField), 'FLS-1111-2222-3333-4444');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();

      expect(find.text('图床操作失败。'), findsNothing);
      final internalNotice = container.read(noticeCenterProvider).first;
      expect(internalNotice.tone, NoticeTone.error);
      expect(internalNotice.message, '图床操作失败。');
      expect(find.byType(ActivityIndicator), findsNothing);

      // 2. CoreError.secretsLocked
      api.imageUploadSaveError = const CoreError.secretsLocked(
        message: 'locked',
      );
      await tester.enterText(find.byType(TextField), 'FLS-5555-6666-7777-8888');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();

      final lockedNotice = container.read(noticeCenterProvider).first;
      expect(lockedNotice.tone, NoticeTone.error);
      expect(lockedNotice.message, '重置本地凭据库后才能保存新密码');
      expect(find.text('重置本地凭据库后才能保存新密码'), findsNothing);
      expect(find.byType(ActivityIndicator), findsNothing);
    },
  );
}
