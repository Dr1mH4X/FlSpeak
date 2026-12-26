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
import 'package:flutter/semantics.dart';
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
    final tile = find.byKey(const ValueKey('settings-image-upload'));
    await tester.ensureVisible(tile);
    await tester.tap(tile);
    await tester.pumpAndSettle();
  }

  String modeLabel(Locale locale, ImageUploadMode mode) {
    final l10n = lookupAppLocalizations(locale);
    return switch (mode) {
      ImageUploadMode.tsServer => l10n.imageUploadModeTsServer,
      ImageUploadMode.flspeakCloud => l10n.imageUploadModeCloud,
      ImageUploadMode.customHttpPut => l10n.imageUploadModeHttpPut,
    };
  }

  Future<void> selectMode(
    WidgetTester tester,
    ImageUploadMode mode, {
    Locale locale = const Locale('zh'),
  }) async {
    final tile = find.byKey(const ValueKey('image-host-mode'));
    await tester.ensureVisible(tile);
    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(find.byType(PopupMenu), findsOneWidget);
    await tester.tap(find.text(modeLabel(locale, mode)).last);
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
      final zh = lookupAppLocalizations(const Locale('zh'));
      expect(find.byKey(const ValueKey('image-host-mode')), findsOneWidget);
      // Fresh unconfigured UI defaults to Cloud host while core remains tsServer.
      expect(
        find.byKey(const ValueKey('image-host-cloud-header')),
        findsOneWidget,
      );
      expect(find.text(zh.cloudImageCdkLabel), findsOneWidget);
      expect(find.byKey(const ValueKey('image-host-remove')), findsNothing);
      expect(
        find.byKey(const ValueKey('image-host-http-header')),
        findsNothing,
      );
      expect(find.byType(Tooltip), findsNothing);

      await tester.tap(find.byKey(const ValueKey('image-host-cloud-get-code')));
      await tester.pumpAndSettle();
      expect(openedUrls, ['https://flspeak.dreamhax.cc/#/sponsor']);

      // Verify popup menu places Cloud host first.
      final tile = find.byKey(const ValueKey('image-host-mode'));
      await tester.tap(tile);
      await tester.pumpAndSettle();
      expect(find.byType(PopupMenu), findsOneWidget);
      final cloudY = tester
          .getTopLeft(
            find
                .text(
                  modeLabel(const Locale('zh'), ImageUploadMode.flspeakCloud),
                )
                .last,
          )
          .dy;
      final tsY = tester
          .getTopLeft(
            find
                .text(modeLabel(const Locale('zh'), ImageUploadMode.tsServer))
                .last,
          )
          .dy;
      final httpY = tester
          .getTopLeft(
            find
                .text(
                  modeLabel(const Locale('zh'), ImageUploadMode.customHttpPut),
                )
                .last,
          )
          .dy;
      expect(cloudY, lessThan(tsY));
      expect(tsY, lessThan(httpY));
      // Selecting Server files persists modeExplicit: true so reopening stays on it.
      await tester.tap(
        find.text(modeLabel(const Locale('zh'), ImageUploadMode.tsServer)).last,
      );
      await tester.pumpAndSettle();
      expect(find.byType(ListHeader), findsOneWidget);
      expect(
        find.byKey(const ValueKey('image-host-cloud-header')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('image-host-http-header')),
        findsNothing,
      );
      expect(api.imageUploadSettings.mode, CoreImageUploadMode.tsServer);
      expect(api.imageUploadSettings.modeExplicit, isTrue);

      final backBtn = find.bySemanticsLabel(
        MaterialLocalizations.of(tester.element(find.byType(SettingsPage).last))
            .backButtonTooltip,
      );
      expect(backBtn, findsOneWidget);
      await tester.tap(backBtn);
      await tester.pumpAndSettle();
      final imageUploadEntry = find.byKey(
        const ValueKey('settings-image-upload'),
      );
      expect(imageUploadEntry, findsOneWidget);
      expect(find.byType(ImageHostSettingsView), findsNothing);

      // Reopening stays on Server files because mode was explicitly chosen.
      await tester.ensureVisible(imageUploadEntry);
      await tester.tap(imageUploadEntry);
      await tester.pumpAndSettle();
      expect(find.byType(ListHeader), findsOneWidget);
      expect(find.text(zh.cloudImageCdkLabel), findsNothing);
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

      final zh = lookupAppLocalizations(const Locale('zh'));
      // Cloud host selected: shows CDK + quota card + sponsor link, hides HTTP PUT and bottom Save/Clear.
      expect(api.quotaCalls, 1);
      expect(
        find.byKey(const ValueKey('image-host-cloud-header')),
        findsOneWidget,
      );
      expect(find.text(zh.cloudImageCdkLabel), findsOneWidget);
      expect(
        find.byKey(const ValueKey('image-host-http-header')),
        findsNothing,
      );
      expect(find.byKey(const ValueKey('image-host-save')), findsNothing);
      expect(find.byKey(const ValueKey('image-host-remove')), findsNothing);
      final statusChip = find.byKey(const ValueKey('image-host-cloud-status'));
      expect(
        find.descendant(
          of: statusChip,
          matching: find.text(zh.cloudImageStatusActive),
        ),
        findsOneWidget,
      );
      expect(
        tester
            .widget<Text>(
              find.byKey(const ValueKey('image-host-cloud-expires')),
            )
            .data,
        contains('2027-01-20'),
      );
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('image-host-cloud-usage')))
            .data,
        allOf(contains('512.0 MiB'), contains('2.0 GiB')),
      );
      expect(
        tester
            .widget<Text>(
              find.byKey(const ValueKey('image-host-cloud-remaining')),
            )
            .data,
        contains('1.5 GiB'),
      );
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('image-host-cloud-resets')))
            .data,
        contains('2027-01-10'),
      );
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      expect(find.text(zh.commonCancel), findsNothing);

      await tester.tap(find.byKey(const ValueKey('image-host-cloud-get-code')));
      await tester.pumpAndSettle();
      expect(openedUrls, [flspeakSponsorUrl]);

      // Switch to customHttpPut: only HTTP PUT section renders with bottom Save/Clear buttons.
      await selectMode(tester, ImageUploadMode.customHttpPut);
      expect(
        find.byKey(const ValueKey('image-host-http-header')),
        findsOneWidget,
      );
      expect(find.text(zh.imageHostUploadBase), findsOneWidget);
      expect(find.byKey(const ValueKey('image-host-save')), findsOneWidget);
      expect(find.byKey(const ValueKey('image-host-remove')), findsOneWidget);
      expect(find.text(zh.cloudImageCdkLabel), findsNothing);
      expect(
        find.byKey(const ValueKey('image-host-cloud-status')),
        findsNothing,
      );

      // Switch to tsServer: hides all form cards and immediately persists preserving both configs.
      await selectMode(tester, ImageUploadMode.tsServer);
      expect(find.text(zh.cloudImageCdkLabel), findsNothing);
      expect(
        find.byKey(const ValueKey('image-host-http-header')),
        findsNothing,
      );
      expect(find.byType(ListHeader), findsOneWidget);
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

      final zh = lookupAppLocalizations(const Locale('zh'));
      // Obscured by default; eye button toggles obscureText cleanly.
      final fieldFinder = find.byKey(const ValueKey('image-host-cloud-cdk'));
      expect(tester.widget<TextField>(fieldFinder).obscureText, isTrue);
      final visibilityButton = find.byKey(
        const ValueKey('image-host-cloud-cdk-visibility'),
      );
      expect(
        find.descendant(
          of: visibilityButton,
          matching: find.bySemanticsLabel(zh.cloudImageShowCode),
        ),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('image-host-remove')), findsNothing);
      await tester.tap(visibilityButton);
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(fieldFinder).obscureText, isFalse);
      expect(
        find.descendant(
          of: visibilityButton,
          matching: find.bySemanticsLabel(zh.cloudImageHideCode),
        ),
        findsOneWidget,
      );
      await tester.tap(visibilityButton);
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
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('image-host-cloud-status')),
          matching: find.text(zh.cloudImageStatusActive),
        ),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('image-host-cloud-cdk-clear')),
        findsOneWidget,
      );
      final notices = container.read(noticeCenterProvider);
      expect(notices, isNotEmpty);
      expect(notices.first.message, zh.imageHostSaved);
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
    final tile = find.byKey(const ValueKey('image-host-mode'));
    // Invoke mode change directly before the 600ms debounce expires so the test
    // verifies _selectMode cancels the timer independently of popup close timing.
    tester
        .widget<SettingsOptionsTile<ImageUploadMode>>(tile)
        .onChanged(ImageUploadMode.customHttpPut);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 800));
    expect(
      find.byKey(const ValueKey('image-host-http-header')),
      findsOneWidget,
    );
    expect(api.quotaCalls, 0);

    await selectMode(tester, ImageUploadMode.flspeakCloud);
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

      final zh = lookupAppLocalizations(const Locale('zh'));
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('image-host-cloud-status')),
          matching: find.text(zh.cloudImageStatusExpired),
        ),
        findsOneWidget,
      );
      expect(
        tester
            .widget<Text>(
              find.byKey(const ValueKey('image-host-cloud-remaining')),
            )
            .data,
        contains('0 B'),
      );

      // Quota card refresh surfaces invalid CDK error inline.
      api.quotaError = const CoreError.cloudCdkInvalid();
      await tester.tap(
        find.byKey(const ValueKey('image-host-cloud-quota-refresh')),
      );
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<Text>(
              find.byKey(const ValueKey('image-host-cloud-quota-error')),
            )
            .data,
        zh.cloudImageErrorInvalid,
      );

      // Hot-saving an expired code surfaces inline error without popping.
      api.quotaError = null;
      await tester.enterText(
        find.byKey(const ValueKey('image-host-cloud-cdk')),
        'FLS-9999-9999-9999-9999',
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(find.byType(ImageHostSettingsView), findsOneWidget);
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('image-host-cloud-error')))
            .data,
        zh.cloudImageErrorExpired,
      );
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
    final imageUploadEntry = find.byKey(
      const ValueKey('settings-image-upload'),
    );
    await tester.ensureVisible(imageUploadEntry);
    await tester.tap(imageUploadEntry);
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

      final zh = lookupAppLocalizations(const Locale('zh'));
      await pumpSettings(tester);
      await openImageUploadSubpage(tester);
      await tester.tap(
        find.byKey(const ValueKey('image-host-cloud-cdk-clear')),
      );
      await tester.pumpAndSettle();

      expect(find.byType(ImageHostSettingsView), findsOneWidget);
      expect(
        find.byKey(const ValueKey('image-host-cloud-header')),
        findsOneWidget,
      );
      expect(
        tester
            .widget<TextField>(
              find.byKey(const ValueKey('image-host-cloud-cdk')),
            )
            .controller!
            .text,
        isEmpty,
      );
      expect(
        find.byKey(const ValueKey('image-host-cloud-status')),
        findsNothing,
      );
      expect(find.text(zh.cloudImageStatusActive), findsNothing);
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
      await tester.tap(find.byKey(const ValueKey('image-host-remove')));
      await tester.pumpAndSettle();

      expect(find.byType(ImageHostSettingsView), findsOneWidget);
      expect(
        find.byKey(const ValueKey('image-host-http-header')),
        findsNothing,
      );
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

    final en = lookupAppLocalizations(const Locale('en'));
    expect(find.byKey(const ValueKey('image-host-mode')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('image-host-cloud-header')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('image-host-cloud-get-code')),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('image-host-cloud-status')),
        matching: find.text(en.cloudImageStatusActive),
      ),
      findsOneWidget,
    );
    expect(find.byType(SurfaceCard), findsNWidgets(2));
    expect(find.byType(Tooltip), findsNothing);
    expect(tester.takeException(), isNull);

    await pumpSettings(
      tester,
      brightness: Brightness.light,
      locale: const Locale('en'),
    );
    await openImageUploadSubpage(tester, locale: const Locale('en'));
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('image-host-cloud-status')),
        matching: find.text(en.cloudImageStatusActive),
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'selecting Cloud host without CDK persists mode offline and emits NoticeCenter guidance',
    (tester) async {
      final container = await pumpSettings(tester);
      final zh = lookupAppLocalizations(const Locale('zh'));
      await openImageUploadSubpage(tester);

      // Move to Server files first so we can explicitly select Cloud host with no CDK.
      await selectMode(tester, ImageUploadMode.tsServer);
      expect(api.imageUploadSettings.mode, CoreImageUploadMode.tsServer);
      await selectMode(tester, ImageUploadMode.flspeakCloud);
      expect(api.quotaCalls, 0);
      expect(api.imageUploadSettings.mode, CoreImageUploadMode.flspeakCloud);
      expect(api.imageUploadSettings.modeExplicit, isTrue);
      final guide = container.read(noticeCenterProvider).first;
      expect(guide.tone, NoticeTone.info);
      expect(guide.message, zh.cloudImageCdkMissingGuide);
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
      final zh = lookupAppLocalizations(const Locale('zh'));
      await pumpSettings(tester);
      await openImageUploadSubpage(tester);
      await selectMode(tester, ImageUploadMode.flspeakCloud);
      expect(api.quotaCalls, 1);
      expect(api.imageUploadSettings.mode, CoreImageUploadMode.flspeakCloud);
      expect(api.imageUploadSettings.modeExplicit, isTrue);
      expect(api.imageUploadSettings.cloudCdk, cdk);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('image-host-cloud-status')),
          matching: find.text(zh.cloudImageStatusActive),
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'non-validation save errors route through NoticeCenter instead of inline form text',
    (tester) async {
      final container = await pumpSettings(tester);
      final zh = lookupAppLocalizations(const Locale('zh'));
      await openImageUploadSubpage(tester);
      final cdkField = find.byKey(const ValueKey('image-host-cloud-cdk'));

      // 1. CoreError.internal
      api.imageUploadSaveError = const CoreError.internal(
        message: 'write failed',
      );
      await tester.enterText(cdkField, 'FLS-1111-2222-3333-4444');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('image-host-cloud-error')),
        findsNothing,
      );
      final internalNotice = container.read(noticeCenterProvider).first;
      expect(internalNotice.tone, NoticeTone.error);
      expect(internalNotice.message, zh.imageHostErrorInternal);
      expect(find.byType(ActivityIndicator), findsNothing);

      // 2. CoreError.secretsLocked
      api.imageUploadSaveError = const CoreError.secretsLocked(
        message: 'locked',
      );
      await tester.enterText(cdkField, 'FLS-5555-6666-7777-8888');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();

      final lockedNotice = container.read(noticeCenterProvider).first;
      expect(lockedNotice.tone, NoticeTone.error);
      expect(lockedNotice.message, zh.secretsLockedHint);
      expect(find.text(zh.secretsLockedHint), findsNothing);
      expect(find.byType(ActivityIndicator), findsNothing);
    },
  );

  testWidgets(
    'cloud CDK visibility and clear buttons are semantic siblings outside the text field node',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        await pumpSettings(tester);
        final zh = lookupAppLocalizations(const Locale('zh'));
        await openImageUploadSubpage(tester);

        final cdkFinder = find.byKey(const ValueKey('image-host-cloud-cdk'));
        await tester.enterText(cdkFinder, 'FLS-1111-2222-3333-4444');
        await tester.pump();

        final fieldNode = tester.getSemantics(cdkFinder);
        expect(
          fieldNode.getSemanticsData().flagsCollection.isTextField,
          isTrue,
        );
        expect(fieldNode.label, contains(zh.cloudImageCdkLabel));

        for (final (keyName, expectedLabel) in [
          ('image-host-cloud-cdk-visibility', zh.cloudImageShowCode),
          ('image-host-cloud-cdk-clear', zh.cloudImageClearCode),
        ]) {
          final node = tester.getSemantics(find.byKey(ValueKey(keyName)));
          final data = node.getSemanticsData();
          expect(data.flagsCollection.isButton, isTrue, reason: keyName);
          expect(data.label, expectedLabel, reason: keyName);
          expect(data.hasAction(SemanticsAction.tap), isTrue, reason: keyName);
          SemanticsNode? ancestor = node.parent;
          while (ancestor != null) {
            expect(
              ancestor.getSemanticsData().flagsCollection.isTextField,
              isFalse,
              reason:
                  '$keyName must not sit inside a text field semantics node',
            );
            ancestor = ancestor.parent;
          }
        }
      } finally {
        semantics.dispose();
      }
    },
  );
}
