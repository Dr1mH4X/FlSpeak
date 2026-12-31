import 'dart:async';

import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/gestures.dart'
    show
        PointerDeviceKind,
        kBackMouseButton,
        kForwardMouseButton,
        kMiddleMouseButton,
        kPrimaryMouseButton,
        kSecondaryMouseButton;
import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:material_ui/material_ui.dart'
    hide
        ButtonStyle,
        FilledButton,
        IconButton,
        OutlinedButton,
        PopupMenuItem,
        Switch,
        TextButton;
import 'package:flutter/rendering.dart' show SemanticsNode;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flspeak/core/audio_selection.dart';
import 'package:flspeak/core/hotkey_runtime.dart';
import 'package:flspeak/core/hotkeys.dart';
import 'package:flspeak/core/logging/log_export.dart';
import 'package:flspeak/core/logging/logger.dart';
import 'package:flspeak/core/models.dart';
import 'package:flspeak/core/notices.dart';
import 'package:flspeak/core/platform/file_export.dart';
import 'package:flspeak/core/preferences.dart';
import 'package:flspeak/core/providers.dart';
import 'package:flspeak/core/update_check.dart';
import 'package:flspeak/features/settings/settings_page.dart';
import 'package:flspeak/features/settings/widgets/hotkey_recorder.dart';
import 'package:flspeak/features/settings/widgets/settings_section.dart';
import 'package:flspeak/l10n/app_localizations.dart';
import 'package:flspeak/localization.dart';
import 'package:flspeak/theme/app_theme.dart';
import 'package:flspeak/widgets/app_navigation_sidebar.dart';
import 'package:flspeak/widgets/prism.dart';
import 'package:flspeak/widgets/update_dot.dart';

final _zh = lookupAppLocalizations(const Locale('zh'));

void _expectRecorderError(WidgetTester tester, String expected) {
  final error = find.byKey(const ValueKey('hotkey-recorder-error'));
  expect(error, findsOneWidget);
  expect(tester.widget<Text>(error).data, expected);
}

class _Core extends Fake implements CoreSession {
  _Core({AudioDevicesView? devices})
    : devices = devices ?? const AudioDevicesView(inputs: [], outputs: []);

  final AudioDevicesView devices;
  int clearHistoryCalls = 0;
  int clearMediaCacheCalls = 0;

  @override
  Future<AudioDevicesView> listAudioDevices() async => devices;

  @override
  Future<void> clearHistory() async {
    clearHistoryCalls++;
  }

  @override
  Future<void> clearMediaCache() async {
    clearMediaCacheCalls++;
  }
}

class _Session extends SessionController {
  @override
  SessionView build() => const SessionView();

  void setView(SessionView next) {
    state = next;
  }
}

class _ModeSession extends SessionController {
  @override
  SessionView build() => const SessionView(
    state: CoreSessionState.connected(clientId: 1, channelId: 5),
    pttMode: true,
  );

  @override
  Future<void> setPttMode(bool enabled) async {
    state = state.copyWith(pttMode: enabled);
  }
}

class _Update extends UpdateController {
  @override
  UpdateStateView build() => const UpdateStateView(
    available: true,
    latestVersion: '0.2.0',
    releaseUrl: 'https://github.com/Dr1mH4X/FlSpeak/releases/tag/v0.2.0',
  );
}

void main() {
  testWidgets(
    'closing settings before its picker returns does not access a disposed ref',
    (tester) async {
      final visible = ValueNotifier(true);
      addTearDown(visible.dispose);
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(_Core()),
          sessionViewProvider.overrideWith(_Session.new),
          storePathProvider.overrideWithValue(
            '/tmp/flspeak-test/preferences.json',
          ),
          preferencesStoreProvider.overrideWithValue(
            PreferencesStore.inMemory(
              preferences: const SessionPreferences(
                nickname: 'Test',
                locale: 'zh',
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildAppTheme(Brightness.light),
            locale: const Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) =>
                PrismRootScope(brightness: Brightness.light, child: child!),
            home: ValueListenableBuilder<bool>(
              valueListenable: visible,
              builder: (_, show, child) =>
                  show ? const SettingsPage() : const SizedBox.shrink(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final row = find.byKey(const ValueKey('settings-language'));
      await tester.ensureVisible(row);
      await tester.tap(row);
      await tester.pumpAndSettle();
      visible.value = false;
      await tester.pump();
      await tester.tap(find.text('English').last);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(container.read(preferencesProvider).locale, 'zh');
    },
  );

  testWidgets(
    'picking language preference updates provider state and displays in trailing',
    (tester) async {
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(_Core()),
          sessionViewProvider.overrideWith(_Session.new),
          updateProvider.overrideWith(_Update.new),
          appVersionProvider.overrideWithValue('0.1.0'),
          storePathProvider.overrideWithValue(
            '/tmp/flspeak-test/preferences.json',
          ),
          preferencesStoreProvider.overrideWithValue(
            PreferencesStore.inMemory(
              preferences: const SessionPreferences(
                nickname: 'Test',
                locale: 'zh',
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildAppTheme(Brightness.light),
            locale: const Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) =>
                PrismRootScope(brightness: Brightness.light, child: child!),
            home: const SettingsPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 一级概览卡片第一项即为语言选择
      final languageTile = find.byKey(const ValueKey('settings-language'));
      expect(languageTile, findsOneWidget);
      expect(find.text('中文'), findsOneWidget);

      // 点击语言项打开弹出菜单
      await tester.tap(languageTile);
      await tester.pumpAndSettle();

      // 弹出菜单中包含选项
      expect(find.text(_zh.settingsLanguageSystem), findsOneWidget);
      expect(find.text('English'), findsOneWidget);

      // 点击选择 English
      await tester.tap(find.text('English').last);
      await tester.pumpAndSettle();

      expect(container.read(preferencesProvider).locale, 'en');
    },
  );

  testWidgets(
    'global navigation sidebar toggles expansion and subpage navigation operates cleanly',
    (tester) async {
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(_Core()),
          sessionViewProvider.overrideWith(_Session.new),
          updateProvider.overrideWith(_Update.new),
          appVersionProvider.overrideWithValue('0.1.0'),
          storePathProvider.overrideWithValue(
            '/tmp/flspeak-test/preferences.json',
          ),
          preferencesStoreProvider.overrideWithValue(
            PreferencesStore.inMemory(
              preferences: const SessionPreferences(nickname: 'Test'),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildAppTheme(Brightness.light),
            locale: const Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) =>
                PrismRootScope(brightness: Brightness.light, child: child!),
            home: const SettingsPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 侧边栏存在且遵守全仓无 Tooltip 约束
      expect(find.byType(AppNavigationSidebar), findsOneWidget);
      expect(find.byType(Tooltip), findsNothing);

      // 切换展开/收起
      final toggle = find.byKey(const ValueKey('sidebar-toggle'));
      if (toggle.evaluate().isNotEmpty) {
        await tester.tap(toggle);
        await tester.pumpAndSettle();
        expect(find.bySemanticsLabel(_zh.sidebarCollapse), findsOneWidget);
      }

      // 一级分组目录直接展示通话、偏好、数据、其他四组入口
      expect(find.byType(ListHeader), findsNWidgets(4));
      expect(find.byKey(const ValueKey('settings-voice')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('settings-screen-share')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('settings-image-upload')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('settings-voice-ptt-mode')),
        findsNothing,
      );

      // 点击一级「语音」直接进入二级终末页
      final voiceTile = find.byKey(const ValueKey('settings-voice'));
      await tester.ensureVisible(voiceTile);
      await tester.tap(voiceTile);
      await tester.pumpAndSettle();

      // 二级语音终末页使用分组小标题并完整展示配置
      expect(
        find.widgetWithText(ListHeader, _zh.settingsVoiceMicrophone),
        findsOneWidget,
      );
      expect(
        find.widgetWithText(ListHeader, _zh.settingsVoiceDevices),
        findsOneWidget,
      );
      expect(
        find.widgetWithText(ListHeader, _zh.settingsVoiceDisplay),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('settings-voice-ptt-mode')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('settings-voice-input-device')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('settings-voice-output-device')),
        findsOneWidget,
      );

      // 点击顶部返回按钮直接返回一级分组目录
      final backBtn = find.bySemanticsLabel(
        MaterialLocalizations.of(tester.element(find.byType(SettingsPage)))
            .backButtonTooltip,
      );
      expect(backBtn, findsOneWidget);
      await tester.tap(backBtn);
      await tester.pumpAndSettle();

      // 返回一级目录后重新见到分组入口且不再展示语音终末页内容
      expect(find.byKey(const ValueKey('settings-voice')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('settings-screen-share')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('settings-theme')), findsOneWidget);
      expect(find.byKey(const ValueKey('settings-about')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('settings-voice-ptt-mode')),
        findsNothing,
      );
    },
  );

  testWidgets(
    'compact mobile mode hides sidebar and allows navigating to subpage',
    (tester) async {
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(_Core()),
          sessionViewProvider.overrideWith(_Session.new),
          updateProvider.overrideWith(_Update.new),
          appVersionProvider.overrideWithValue('0.1.0'),
          storePathProvider.overrideWithValue(
            '/tmp/flspeak-test/preferences.json',
          ),
          preferencesStoreProvider.overrideWithValue(
            PreferencesStore.inMemory(
              preferences: const SessionPreferences(nickname: 'Test'),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      tester.view.physicalSize = const Size(500, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildAppTheme(Brightness.light),
            locale: const Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) =>
                PrismRootScope(brightness: Brightness.light, child: child!),
            home: const SettingsPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 窄屏下侧栏隐藏
      expect(find.byType(AppNavigationSidebar), findsNothing);

      // 一级目录直接呈现直出选项与模块入口
      expect(
        find.byKey(const ValueKey('settings-auto-update')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('settings-log-level')), findsOneWidget);

      // 点击语音进入二级终末页
      final voiceCategory = find.byKey(const ValueKey('settings-voice'));
      await tester.ensureVisible(voiceCategory);
      await tester.tap(voiceCategory);
      await tester.pumpAndSettle();

      // 二级终末页已呈现并包含返回按钮与语音选项
      expect(
        find.bySemanticsLabel(
          MaterialLocalizations.of(tester.element(find.byType(SettingsPage)))
              .backButtonTooltip,
        ),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('settings-voice-ptt-mode')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('settings-voice-meter')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'overview toggles auto check update and switches log level directly via popup',
    (tester) async {
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(_Core()),
          sessionViewProvider.overrideWith(_Session.new),
          updateProvider.overrideWith(_Update.new),
          appVersionProvider.overrideWithValue('0.1.0'),
          storePathProvider.overrideWithValue(
            '/tmp/flspeak-test/preferences.json',
          ),
          preferencesStoreProvider.overrideWithValue(
            PreferencesStore.inMemory(
              preferences: const SessionPreferences(nickname: 'Test'),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildAppTheme(Brightness.light),
            locale: const Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) =>
                PrismRootScope(brightness: Brightness.light, child: child!),
            home: const SettingsPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 自动检查更新默认开启，一级直接切换后更新偏好
      expect(container.read(preferencesProvider).autoCheckUpdate, isTrue);
      final autoUpdateTile = find.byKey(const ValueKey('settings-auto-update'));
      await tester.ensureVisible(autoUpdateTile);
      await tester.tap(autoUpdateTile);
      await tester.pumpAndSettle();
      expect(container.read(preferencesProvider).autoCheckUpdate, isFalse);

      // 日志等级在一级通过 popup 菜单直接切换
      final logLevelTile = find.byKey(const ValueKey('settings-log-level'));
      await tester.ensureVisible(logLevelTile);
      expect(
        find.descendant(
          of: logLevelTile,
          matching: find.text(AppLogLevel.defaultForBuild.id),
        ),
        findsOneWidget,
      );

      await tester.tap(logLevelTile);
      await tester.pumpAndSettle();

      expect(find.text('debug'), findsWidgets);
      expect(find.text('info'), findsWidgets);
      expect(find.text('warning'), findsWidgets);
      expect(find.text('error'), findsWidgets);

      await tester.tap(find.text('warning').last);
      await tester.pumpAndSettle();
      expect(container.read(preferencesProvider).logLevel, AppLogLevel.warning);
      expect(find.byType(Tooltip), findsNothing);
    },
  );

  testWidgets(
    'screen share settings category updates resolution, framerate, codec, and degradation preferences',
    (tester) async {
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(_Core()),
          sessionViewProvider.overrideWith(_Session.new),
          updateProvider.overrideWith(_Update.new),
          appVersionProvider.overrideWithValue('0.1.0'),
          storePathProvider.overrideWithValue(
            '/tmp/flspeak-test/preferences.json',
          ),
          preferencesStoreProvider.overrideWithValue(
            PreferencesStore.inMemory(
              preferences: const SessionPreferences(nickname: 'Test'),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildAppTheme(Brightness.light),
            locale: const Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) =>
                PrismRootScope(brightness: Brightness.light, child: child!),
            home: const SettingsPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final screenShareTile = find.byKey(
        const ValueKey('settings-screen-share'),
      );
      expect(screenShareTile, findsOneWidget);
      await tester.ensureVisible(screenShareTile);
      await tester.tap(screenShareTile);
      await tester.pumpAndSettle();

      expect(find.byType(Tooltip), findsNothing);

      final resolutionRow = find.byKey(
        const ValueKey('settings-screen-share-resolution'),
      );
      await tester.tap(resolutionRow);
      await tester.pumpAndSettle();
      expect(find.byType(PopupMenu), findsOneWidget);
      await tester.tap(find.text(_zh.settingsScreenShareResolution720p).last);
      await tester.pumpAndSettle();
      expect(
        container.read(preferencesProvider).screenShareResolution,
        ScreenShareResolutionPreset.p720,
      );

      final codecRow = find.byKey(
        const ValueKey('settings-screen-share-codec'),
      );
      await tester.tap(codecRow);
      await tester.pumpAndSettle();
      expect(find.byType(PopupMenu), findsOneWidget);
      await tester.tap(find.text(_zh.settingsScreenShareCodecVp8).last);
      await tester.pumpAndSettle();
      expect(
        container.read(preferencesProvider).screenShareCodec,
        ScreenShareCodecPreference.vp8,
      );
    },
  );

  testWidgets(
    'ESC key navigates directly from level 2 terminal page back to level 1 grouped hub',
    (tester) async {
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(_Core()),
          sessionViewProvider.overrideWith(_Session.new),
          updateProvider.overrideWith(_Update.new),
          appVersionProvider.overrideWithValue('0.1.0'),
          storePathProvider.overrideWithValue(
            '/tmp/flspeak-test/preferences.json',
          ),
          preferencesStoreProvider.overrideWithValue(
            PreferencesStore.inMemory(
              preferences: const SessionPreferences(nickname: 'Test'),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildAppTheme(Brightness.light),
            locale: const Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) =>
                PrismRootScope(brightness: Brightness.light, child: child!),
            home: const SettingsPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 一级概览使用四组分段小标题
      expect(find.text(_zh.settingsTitle), findsWidgets);
      expect(find.byType(ListHeader), findsNWidgets(4));

      final voiceTile = find.byKey(const ValueKey('settings-voice'));
      await tester.ensureVisible(voiceTile);
      await tester.tap(voiceTile);
      await tester.pumpAndSettle();

      // 二级语音拥有完整小标题
      expect(
        find.widgetWithText(ListHeader, _zh.settingsVoiceMicrophone),
        findsOneWidget,
      );
      expect(
        find.widgetWithText(ListHeader, _zh.settingsVoiceDevices),
        findsOneWidget,
      );
      expect(
        find.widgetWithText(ListHeader, _zh.settingsVoiceDisplay),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('settings-voice-ptt-mode')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('settings-voice-input-device')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('settings-voice-output-device')),
        findsOneWidget,
      );

      // 按 ESC 一步退回一级分组目录
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('settings-voice')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('settings-screen-share')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('settings-theme')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('settings-voice-ptt-mode')),
        findsNothing,
      );
    },
  );

  testWidgets('shows an update dot on the About entry', (tester) async {
    final container = ProviderContainer(
      overrides: [
        coreSessionProvider.overrideWithValue(_Core()),
        sessionViewProvider.overrideWith(_Session.new),
        updateProvider.overrideWith(_Update.new),
        storePathProvider.overrideWithValue(
          '/tmp/flspeak-test/preferences.json',
        ),
        preferencesStoreProvider.overrideWithValue(
          PreferencesStore.inMemory(
            preferences: const SessionPreferences(
              nickname: 'Test',
              locale: 'zh',
            ),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: buildAppTheme(Brightness.light),
          locale: const Locale('zh'),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (context, child) =>
              PrismRootScope(brightness: Brightness.light, child: child!),
          home: const SettingsPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      tester.widget<UpdateDot>(find.byType(UpdateDot)).semanticLabel,
      _zh.updateAvailableBadge('0.2.0'),
    );
  });

  testWidgets(
    'settings subpage push and back use a full-page fade without InkSparkle',
    (tester) async {
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(_Core()),
          sessionViewProvider.overrideWith(_Session.new),
          updateProvider.overrideWith(_Update.new),
          appVersionProvider.overrideWithValue('0.1.0'),
          storePathProvider.overrideWithValue(
            '/tmp/flspeak-test/preferences.json',
          ),
          preferencesStoreProvider.overrideWithValue(
            PreferencesStore.inMemory(
              preferences: const SessionPreferences(
                nickname: 'Test',
                locale: 'zh',
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildAppTheme(Brightness.light),
            locale: const Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) =>
                PrismRootScope(brightness: Brightness.light, child: child!),
            home: const SettingsPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 概览页单行普通项与语言 Popup 项高度严格一致
      final baseX = tester.getTopLeft(find.byType(SettingsPage)).dx;
      final overviewHeights = tester
          .renderObjectList<RenderBox>(find.byType(ListRow))
          .map((box) => box.size.height)
          .toList();
      expect(overviewHeights.every((h) => h >= 48.0), isTrue);

      // 进入语音二级页：整页路由淡入，页面不做水平位移。
      await tester.tap(find.byKey(const ValueKey('settings-voice')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));

      final route = ModalRoute.of(
        tester.element(find.byType(SettingsPage).last),
      )!;
      expect(route.animation!.value, inExclusiveRange(0.0, 1.0));
      final incomingVoiceBox = tester.renderObject<RenderBox>(
        find.byType(SettingsPage).last,
      );
      expect(
        incomingVoiceBox.localToGlobal(Offset.zero).dx,
        closeTo(baseX, 0.01),
      );
      await tester.pumpAndSettle();

      // 语音页使用 Switch 且行高一致
      expect(find.byType(Switch), findsWidgets);
      final detailHeights = tester
          .renderObjectList<RenderBox>(find.byType(ListRow))
          .map((box) => box.size.height)
          .toList();
      expect(detailHeights.every((h) => h >= 48.0), isTrue);

      // 返回概览页：整页路由退栈。
      final backFinder = find.bySemanticsLabel(
        MaterialLocalizations.of(tester.element(find.byType(SettingsPage)))
            .backButtonTooltip,
      );
      await tester.tap(backFinder);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('settings-voice')), findsOneWidget);

      // 进入关于二级页并验证无 InkSparkle 污染
      final aboutEntry = find.byKey(const ValueKey('settings-about'));
      await tester.ensureVisible(aboutEntry);
      await tester.tap(aboutEntry);
      await tester.pumpAndSettle();
      for (final ink in tester.widgetList<InkWell>(find.byType(InkWell))) {
        expect(ink.splashFactory, NoSplash.splashFactory);
      }
      await tester.tap(backFinder);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('settings-about')), findsOneWidget);
    },
  );

  testWidgets(
    'appearance liquid glass defaults to none and updates preference',
    (tester) async {
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(_Core()),
          sessionViewProvider.overrideWith(_Session.new),
          updateProvider.overrideWith(_Update.new),
          appVersionProvider.overrideWithValue('0.1.0'),
          storePathProvider.overrideWithValue(
            '/tmp/flspeak-test/preferences.json',
          ),
          preferencesStoreProvider.overrideWithValue(
            PreferencesStore.inMemory(
              preferences: const SessionPreferences(
                nickname: 'Test',
                locale: 'zh',
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildAppTheme(Brightness.light),
            locale: const Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) =>
                PrismRootScope(brightness: Brightness.light, child: child!),
            home: const SettingsPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final appearance = find.byKey(const ValueKey('settings-theme'));
      await tester.ensureVisible(appearance);
      await tester.tap(appearance);
      await tester.pumpAndSettle();

      final noneOption = find.byKey(const ValueKey('liquid-glass-none'));
      await tester.ensureVisible(noneOption);
      await tester.pumpAndSettle();
      expect(
        container.read(preferencesProvider).liquidGlass,
        LiquidGlassMode.none,
      );
      await tester.ensureVisible(noneOption);
      expect(
        find.descendant(of: noneOption, matching: find.byType(SelectionCheck)),
        findsOneWidget,
      );

      final standardOption = find.byKey(
        const ValueKey('liquid-glass-standard'),
      );
      await tester.ensureVisible(standardOption);
      await tester.tap(standardOption);
      await tester.pumpAndSettle();
      expect(
        container.read(preferencesProvider).liquidGlass,
        LiquidGlassMode.standard,
      );

      final ultraOption = find.byKey(const ValueKey('liquid-glass-ultra'));
      await tester.ensureVisible(ultraOption);
      await tester.tap(ultraOption);
      await tester.pumpAndSettle();
      expect(
        container.read(preferencesProvider).liquidGlass,
        LiquidGlassMode.ultra,
      );
    },
  );

  testWidgets(
    'settings overview has no back button and detail back button stays at top-left when window widens',
    (tester) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      tester.view.devicePixelRatio = 1;

      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(_Core()),
          sessionViewProvider.overrideWith(_Session.new),
          updateProvider.overrideWith(_Update.new),
          appVersionProvider.overrideWithValue('0.1.0'),
          storePathProvider.overrideWithValue(
            '/tmp/flspeak-test/preferences.json',
          ),
          preferencesStoreProvider.overrideWithValue(
            PreferencesStore.inMemory(
              preferences: const SessionPreferences(
                nickname: 'Test',
                locale: 'zh',
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      Widget app() => UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: buildAppTheme(Brightness.light),
          locale: const Locale('zh'),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (context, child) =>
              PrismRootScope(brightness: Brightness.light, child: child!),
          home: const SettingsPage(),
        ),
      );

      tester.view.physicalSize = const Size(1000, 700);
      await tester.pumpWidget(app());
      await tester.pumpAndSettle();

      final backFinder = find.bySemanticsLabel(
        MaterialLocalizations.of(tester.element(find.byType(SettingsPage)))
            .backButtonTooltip,
      );
      expect(backFinder, findsNothing);

      await tester.tap(find.byKey(const ValueKey('settings-voice')));
      await tester.pumpAndSettle();
      expect(backFinder, findsOneWidget);

      final backAtNarrow = tester.getTopLeft(backFinder);
      final cardAtNarrow = tester.getTopLeft(
        find.byKey(const ValueKey('settings-voice-ptt-mode')),
      );

      tester.view.physicalSize = const Size(1600, 700);
      await tester.pumpAndSettle();

      final backAtWide = tester.getTopLeft(backFinder);
      final cardAtWide = tester.getTopLeft(
        find.byKey(const ValueKey('settings-voice-ptt-mode')),
      );

      expect(backAtWide.dx, backAtNarrow.dx);
      expect(backAtWide.dy, backAtNarrow.dy);
      expect(backAtWide.dx, lessThan(40));
      expect(cardAtWide.dx, greaterThan(cardAtNarrow.dx));
    },
  );

  testWidgets(
    'settings page clears status bar in both compact and wide layouts',
    (tester) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      tester.view.devicePixelRatio = 1.0;

      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(_Core()),
          sessionViewProvider.overrideWith(_Session.new),
          updateProvider.overrideWith(_Update.new),
          appVersionProvider.overrideWithValue('0.1.0'),
          storePathProvider.overrideWithValue(
            '/tmp/flspeak-test/preferences.json',
          ),
          preferencesStoreProvider.overrideWithValue(
            PreferencesStore.inMemory(
              preferences: const SessionPreferences(
                nickname: 'Test',
                locale: 'zh',
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      Future<void> verifyForSize(Size size, {required bool wide}) async {
        tester.view.physicalSize = size;
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: buildAppTheme(Brightness.light),
              locale: const Locale('zh'),
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(padding: const EdgeInsets.only(top: 40, bottom: 24)),
                child: PrismRootScope(
                  brightness: Brightness.light,
                  child: child!,
                ),
              ),
              home: const SettingsPage(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final titleFinder = find.descendant(
          of: find.byType(ScaffoldBar),
          matching: find.text(_zh.settingsTitle),
        );
        expect(tester.getTopLeft(titleFinder).dy, greaterThanOrEqualTo(40.0));

        final firstHeaderText = find.descendant(
          of: find.byType(ListHeader).first,
          matching: find.text(_zh.settingsSectionCall),
        );
        final firstHeaderTop = tester.getTopLeft(firstHeaderText).dy;
        expect(firstHeaderTop, greaterThanOrEqualTo(40.0 + pageToolbarHeight));
        expect(
          firstHeaderTop,
          lessThanOrEqualTo(40.0 + pageToolbarHeight + 20),
        );

        final tile = find.byType(SettingsOptionsTile<String?>);
        expect(
          tester.getTopLeft(tile).dy,
          greaterThanOrEqualTo(40.0 + pageToolbarHeight),
        );

        if (wide) {
          final toggle = find.descendant(
            of: find.byType(AppNavigationSidebar),
            matching: find.byType(GlyphIcon),
          );
          expect(tester.getTopLeft(toggle).dy, greaterThanOrEqualTo(40.0));
        }
      }

      await verifyForSize(const Size(390, 844), wide: false);
      await verifyForSize(const Size(900, 800), wide: true);
    },
  );

  testWidgets(
    'voice settings shows noise suppression switch under push-to-talk hotkey and toggles preference',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(_Core()),
          sessionViewProvider.overrideWith(_Session.new),
          updateProvider.overrideWith(_Update.new),
          appVersionProvider.overrideWithValue('0.1.0'),
          storePathProvider.overrideWithValue(
            '/tmp/flspeak-test/preferences.json',
          ),
          preferencesStoreProvider.overrideWithValue(
            PreferencesStore.inMemory(
              preferences: const SessionPreferences(
                nickname: 'Test',
                locale: 'zh',
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildAppTheme(Brightness.light),
            locale: const Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) =>
                PrismRootScope(brightness: Brightness.light, child: child!),
            home: const SettingsPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('settings-voice')));
      await tester.pumpAndSettle();

      final pttHotkeyTile = find.byKey(
        const ValueKey('settings-hotkey-toggleMic'),
      );
      final noiseTile = find.byKey(
        const ValueKey('settings-voice-noise-suppression'),
      );
      await tester.ensureVisible(noiseTile);
      expect(noiseTile, findsOneWidget);
      expect(
        tester.getTopLeft(noiseTile).dy,
        greaterThan(tester.getTopLeft(pttHotkeyTile).dy),
      );
      expect(
        find.descendant(of: noiseTile, matching: find.byType(Switch)),
        findsOneWidget,
      );
      expect(container.read(preferencesProvider).noiseSuppression, isTrue);

      await tester.tap(noiseTile);
      await tester.pumpAndSettle();
      expect(container.read(preferencesProvider).noiseSuppression, isFalse);

      await tester.tap(
        find.descendant(of: noiseTile, matching: find.byType(Switch)),
      );
      await tester.pumpAndSettle();
      expect(container.read(preferencesProvider).noiseSuppression, isTrue);
      expect(find.byType(Tooltip), findsNothing);
    },
  );

  testWidgets(
    'voice settings shows saved audio device names from Rust and updates on fallback reset',
    (tester) async {
      const mic = AudioDeviceView(
        id: 'mic-saved',
        name: 'Studio Mic',
        isDefault: false,
      );
      const speaker = AudioDeviceView(
        id: 'out-saved',
        name: 'Monitor Speakers',
        isDefault: false,
      );
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(
            _Core(
              devices: const AudioDevicesView(
                inputs: [mic],
                outputs: [speaker],
                currentInputId: 'mic-saved',
                currentOutputId: 'out-saved',
              ),
            ),
          ),
          sessionViewProvider.overrideWith(_Session.new),
          updateProvider.overrideWith(_Update.new),
          appVersionProvider.overrideWithValue('0.1.0'),
          storePathProvider.overrideWithValue(
            '/tmp/flspeak-test/preferences.json',
          ),
          preferencesStoreProvider.overrideWithValue(
            PreferencesStore.inMemory(
              preferences: const SessionPreferences(
                nickname: 'Test',
                locale: 'zh',
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildAppTheme(Brightness.light),
            locale: const Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) =>
                PrismRootScope(brightness: Brightness.light, child: child!),
            home: const SettingsPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('settings-voice')));
      await tester.pumpAndSettle();

      expect(find.text('Studio Mic'), findsOneWidget);
      expect(find.text('Monitor Speakers'), findsOneWidget);

      container
          .read(audioDevicesProvider.notifier)
          .resetFallback(input: true, output: false);
      await tester.pumpAndSettle();

      expect(find.text('Studio Mic'), findsNothing);
      expect(find.text('Monitor Speakers'), findsOneWidget);
      expect(find.text(_zh.settingsDeviceDefault), findsOneWidget);
    },
  );

  testWidgets(
    'voice settings links the active mode action hotkey and follows mode changes',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(_Core()),
          sessionViewProvider.overrideWith(_ModeSession.new),
          updateProvider.overrideWith(_Update.new),
          appVersionProvider.overrideWithValue('0.1.0'),
          storePathProvider.overrideWithValue(
            '/tmp/flspeak-test/preferences.json',
          ),
          preferencesStoreProvider.overrideWithValue(
            PreferencesStore.inMemory(
              preferences: SessionPreferences(
                nickname: 'Test',
                locale: 'zh',
                hotkeys: <HotkeyAction, HotkeyBinding>{
                  HotkeyAction.pushToTalk: HotkeyBinding(
                    keyId: LogicalKeyboardKey.keyV.keyId,
                  ),
                  HotkeyAction.toggleMic: HotkeyBinding(
                    keyId: LogicalKeyboardKey.keyM.keyId,
                    modifiers: HotkeyModifiers.ctrl,
                  ),
                },
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildAppTheme(Brightness.light),
            locale: const Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) =>
                PrismRootScope(brightness: Brightness.light, child: child!),
            home: const SettingsPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('settings-voice')));
      await tester.pumpAndSettle();

      final pttTile = find.byKey(const ValueKey('settings-hotkey-pushToTalk'));
      expect(pttTile, findsOneWidget);
      expect(tester.widget<SettingsTile>(pttTile).subtitle, contains('V'));

      await tester.tap(find.byKey(const ValueKey('settings-voice-ptt-mode')));
      await tester.pumpAndSettle();

      final micTile = find.byKey(const ValueKey('settings-hotkey-toggleMic'));
      expect(micTile, findsOneWidget);
      expect(
        tester.widget<SettingsTile>(micTile).subtitle,
        contains('Ctrl + M'),
      );
      expect(
        find.byKey(const ValueKey('settings-hotkey-pushToTalk')),
        findsNothing,
      );
    },
  );

  testWidgets(
    'Android hides Hotkeys entry on overview and hides Voice hotkey row in both modes',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(_Core()),
          sessionViewProvider.overrideWith(_ModeSession.new),
          updateProvider.overrideWith(_Update.new),
          appVersionProvider.overrideWithValue('0.1.0'),
          storePathProvider.overrideWithValue(
            '/tmp/flspeak-test/preferences.json',
          ),
          preferencesStoreProvider.overrideWithValue(
            PreferencesStore.inMemory(
              preferences: SessionPreferences(
                nickname: 'Test',
                locale: 'zh',
                hotkeys: <HotkeyAction, HotkeyBinding>{
                  HotkeyAction.pushToTalk: HotkeyBinding(
                    keyId: LogicalKeyboardKey.keyV.keyId,
                  ),
                  HotkeyAction.toggleMic: HotkeyBinding(
                    keyId: LogicalKeyboardKey.keyM.keyId,
                    modifiers: HotkeyModifiers.ctrl,
                  ),
                },
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildAppTheme(Brightness.light),
            locale: const Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) =>
                PrismRootScope(brightness: Brightness.light, child: child!),
            home: const SettingsPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('settings-hotkeys')), findsNothing);
      expect(find.byKey(const ValueKey('settings-voice')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('settings-voice')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('settings-voice-ptt-mode')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('settings-hotkey-pushToTalk')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('settings-hotkey-toggleMic')),
        findsNothing,
      );

      await tester.tap(find.byKey(const ValueKey('settings-voice-ptt-mode')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('settings-hotkey-pushToTalk')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('settings-hotkey-toggleMic')),
        findsNothing,
      );
    },
  );

  testWidgets(
    'Windows permissionDenied hides Authorize button and avoids Portal copy; clearing binding hides Authorize on macOS',
    (tester) async {
      Future<ProviderContainer> mountHotkeysFor(
        TargetPlatform platform, {
        Map<HotkeyAction, HotkeyBinding> hotkeys =
            const <HotkeyAction, HotkeyBinding>{},
      }) async {
        debugDefaultTargetPlatformOverride = platform;
        final container = ProviderContainer(
          overrides: [
            coreSessionProvider.overrideWithValue(_Core()),
            sessionViewProvider.overrideWith(_Session.new),
            updateProvider.overrideWith(_Update.new),
            appVersionProvider.overrideWithValue('0.1.0'),
            storePathProvider.overrideWithValue(
              '/tmp/flspeak-test/preferences.json',
            ),
            preferencesStoreProvider.overrideWithValue(
              PreferencesStore.inMemory(
                preferences: SessionPreferences(
                  nickname: 'Test',
                  locale: 'zh',
                  hotkeys: hotkeys,
                ),
              ),
            ),
          ],
        );
        addTearDown(container.dispose);
        container.read(hotkeyStatusesProvider.notifier).setStatuses(
          <HotkeyAction, HotkeyActionStatus>{
            HotkeyAction.toggleMic: HotkeyActionStatus(
              state: HotkeyRegistrationState.permissionDenied,
              binding: hotkeys[HotkeyAction.toggleMic],
              errorCode: 5,
            ),
          },
        );
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: buildAppTheme(Brightness.light),
              locale: const Locale('zh'),
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              builder: (context, child) =>
                  PrismRootScope(brightness: Brightness.light, child: child!),
              home: const SettingsPage(
                initialCategory: SettingsCategory.hotkeys,
                asDetail: true,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        return container;
      }

      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final boundMic = <HotkeyAction, HotkeyBinding>{
        HotkeyAction.toggleMic: HotkeyBinding(
          keyId: LogicalKeyboardKey.keyM.keyId,
        ),
      };

      const micTileKey = ValueKey('settings-hotkey-toggleMic');
      const authorizeKey = ValueKey('settings-hotkey-toggleMic-authorize');
      await mountHotkeysFor(TargetPlatform.windows, hotkeys: boundMic);
      final windowsTile = tester.widget<SettingsTile>(find.byKey(micTileKey));
      expect(windowsTile.subtitle, contains('M'));
      expect(windowsTile.subtitle, contains(_zh.settingsPttHotkeyInAppOnly));
      expect(
        windowsTile.subtitle,
        isNot(contains(_zh.settingsPttHotkeyPortalPermissionRequired)),
      );
      expect(find.byKey(authorizeKey), findsNothing);

      final macContainer = await mountHotkeysFor(
        TargetPlatform.macOS,
        hotkeys: boundMic,
      );
      final macTile = tester.widget<SettingsTile>(find.byKey(micTileKey));
      expect(macTile.subtitle, contains('M'));
      expect(
        macTile.subtitle,
        contains(_zh.settingsPttHotkeyPermissionRequired),
      );
      expect(find.byKey(authorizeKey), findsOneWidget);

      // Clearing binding must immediately hide Authorize even while stale status remains.
      macContainer
          .read(preferencesProvider.notifier)
          .setHotkey(HotkeyAction.toggleMic, null);
      await tester.pumpAndSettle();
      expect(find.byKey(authorizeKey), findsNothing);
    },
  );

  testWidgets(
    'hotkey recorder does not flash modifier-only error while holding a modifier for a chord and reports it on bare modifier release',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(_Core()),
          sessionViewProvider.overrideWith(_Session.new),
          updateProvider.overrideWith(_Update.new),
          appVersionProvider.overrideWithValue('0.1.0'),
          storePathProvider.overrideWithValue(
            '/tmp/flspeak-test/preferences.json',
          ),
          preferencesStoreProvider.overrideWithValue(
            PreferencesStore.inMemory(
              preferences: const SessionPreferences(
                nickname: 'Test',
                locale: 'zh',
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildAppTheme(Brightness.light),
            locale: const Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) =>
                PrismRootScope(brightness: Brightness.light, child: child!),
            home: const SettingsPage(
              initialCategory: SettingsCategory.hotkeys,
              asDetail: true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('settings-hotkey-toggleMic')));
      await tester.pumpAndSettle();

      // Holding Ctrl down must not flash the modifier-only error.
      await tester.sendKeyDownEvent(
        LogicalKeyboardKey.controlLeft,
        platform: 'macos',
      );
      await tester.pump();
      expect(find.byKey(const ValueKey('hotkey-recorder-error')), findsNothing);

      // Releasing Ctrl without pressing any primary key displays modifier-only error.
      await tester.sendKeyUpEvent(
        LogicalKeyboardKey.controlLeft,
        platform: 'macos',
      );
      await tester.pump();
      _expectRecorderError(tester, _zh.settingsHotkeyRecordModifierOnly);

      // Recording Ctrl + M saves cleanly without errors.
      await tester.sendKeyDownEvent(
        LogicalKeyboardKey.controlLeft,
        platform: 'macos',
      );
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyM, platform: 'macos');
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyM, platform: 'macos');
      await tester.sendKeyUpEvent(
        LogicalKeyboardKey.controlLeft,
        platform: 'macos',
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('hotkey-recorder')), findsNothing);
      expect(
        container.read(preferencesProvider).hotkeyFor(HotkeyAction.toggleMic),
        HotkeyBinding(
          keyId: LogicalKeyboardKey.keyM.keyId,
          modifiers: HotkeyModifiers.ctrl,
        ),
      );
    },
  );

  testWidgets(
    'hotkey recorder records Mouse 4 and Ctrl+Mouse 5 without modifier flash, ignores primary/secondary/middle buttons, and rejects modifiers on push-to-talk',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(_Core()),
          sessionViewProvider.overrideWith(_Session.new),
          updateProvider.overrideWith(_Update.new),
          appVersionProvider.overrideWithValue('0.1.0'),
          storePathProvider.overrideWithValue(
            '/tmp/flspeak-test/preferences.json',
          ),
          preferencesStoreProvider.overrideWithValue(
            PreferencesStore.inMemory(
              preferences: const SessionPreferences(
                nickname: 'Test',
                locale: 'zh',
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildAppTheme(Brightness.light),
            locale: const Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) =>
                PrismRootScope(brightness: Brightness.light, child: child!),
            home: const SettingsPage(
              initialCategory: SettingsCategory.hotkeys,
              asDetail: true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1. Open recorder for push-to-talk.
      await tester.tap(
        find.byKey(const ValueKey('settings-hotkey-pushToTalk')),
      );
      await tester.pumpAndSettle();
      final recorderCenter = tester.getCenter(find.byType(HotkeyRecorder));

      // Primary, secondary, and middle mouse buttons must be ignored.
      for (final (pointerId, button) in const <(int, int)>[
        (10, kPrimaryMouseButton),
        (11, kSecondaryMouseButton),
        (12, kMiddleMouseButton),
      ]) {
        await tester.sendEventToBinding(
          PointerDownEvent(
            pointer: pointerId,
            kind: PointerDeviceKind.mouse,
            position: recorderCenter,
            buttons: button,
          ),
        );
        await tester.sendEventToBinding(
          PointerUpEvent(
            pointer: pointerId,
            kind: PointerDeviceKind.mouse,
            position: recorderCenter,
          ),
        );
        await tester.pump();
      }
      expect(find.byKey(const ValueKey('hotkey-recorder')), findsOneWidget);
      expect(
        container.read(preferencesProvider).hotkeyFor(HotkeyAction.pushToTalk),
        isNull,
      );

      // Holding Ctrl + clicking Mouse 4 for push-to-talk rejects modifiers and does not flash modifierOnly on Ctrl release.
      await tester.sendKeyDownEvent(
        LogicalKeyboardKey.controlLeft,
        platform: 'windows',
      );
      await tester.pump();
      await tester.sendEventToBinding(
        PointerDownEvent(
          pointer: 13,
          kind: PointerDeviceKind.mouse,
          position: recorderCenter,
          buttons: kBackMouseButton,
        ),
      );
      await tester.sendEventToBinding(
        PointerUpEvent(
          pointer: 13,
          kind: PointerDeviceKind.mouse,
          position: recorderCenter,
        ),
      );
      await tester.pump();
      _expectRecorderError(tester, _zh.settingsHotkeyRecordModifierNotAllowed);

      await tester.sendKeyUpEvent(
        LogicalKeyboardKey.controlLeft,
        platform: 'windows',
      );
      await tester.pump();
      _expectRecorderError(tester, _zh.settingsHotkeyRecordModifierNotAllowed);
      expect(
        find.byKey(const ValueKey('hotkey-recorder-error')),
        findsOneWidget,
      );
      expect(find.text(_zh.settingsHotkeyRecordModifierOnly), findsNothing);

      // Bare Mouse 4 saves push-to-talk and closes modal.
      await tester.sendEventToBinding(
        PointerDownEvent(
          pointer: 14,
          kind: PointerDeviceKind.mouse,
          position: recorderCenter,
          buttons: kBackMouseButton,
        ),
      );
      await tester.sendEventToBinding(
        PointerUpEvent(
          pointer: 14,
          kind: PointerDeviceKind.mouse,
          position: recorderCenter,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('hotkey-recorder')), findsNothing);
      expect(
        container.read(preferencesProvider).hotkeyFor(HotkeyAction.pushToTalk),
        const HotkeyBinding(keyId: HotkeyMouseButtons.mouse4KeyId),
      );
      expect(
        tester
            .widget<SettingsTile>(
              find.byKey(const ValueKey('settings-hotkey-pushToTalk')),
            )
            .subtitle,
        contains('Mouse 4'),
      );

      // 2. Record Ctrl + Mouse 5 for toggleMic without modifier-only flash.
      await tester.tap(find.byKey(const ValueKey('settings-hotkey-toggleMic')));
      await tester.pumpAndSettle();
      final micRecorderCenter = tester.getCenter(find.byType(HotkeyRecorder));

      await tester.sendKeyDownEvent(
        LogicalKeyboardKey.controlLeft,
        platform: 'windows',
      );
      await tester.pump();
      expect(find.byKey(const ValueKey('hotkey-recorder-error')), findsNothing);
      expect(find.text(_zh.settingsHotkeyRecordModifierOnly), findsNothing);

      await tester.sendEventToBinding(
        PointerDownEvent(
          pointer: 15,
          kind: PointerDeviceKind.mouse,
          position: micRecorderCenter,
          buttons: kForwardMouseButton,
        ),
      );
      await tester.sendEventToBinding(
        PointerUpEvent(
          pointer: 15,
          kind: PointerDeviceKind.mouse,
          position: micRecorderCenter,
        ),
      );
      await tester.sendKeyUpEvent(
        LogicalKeyboardKey.controlLeft,
        platform: 'windows',
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('hotkey-recorder')), findsNothing);
      expect(
        container.read(preferencesProvider).hotkeyFor(HotkeyAction.toggleMic),
        const HotkeyBinding(
          keyId: HotkeyMouseButtons.mouse5KeyId,
          modifiers: HotkeyModifiers.ctrl,
        ),
      );
      expect(
        tester
            .widget<SettingsTile>(
              find.byKey(const ValueKey('settings-hotkey-toggleMic')),
            )
            .subtitle,
        contains('Ctrl + Mouse 5'),
      );

      // 3. Left-clicking Clear still removes the Mouse 4 binding cleanly.
      await tester.tap(
        find.byKey(const ValueKey('settings-hotkey-pushToTalk')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('hotkey-recorder-clear')));
      await tester.pumpAndSettle();
      expect(
        container.read(preferencesProvider).hotkeyFor(HotkeyAction.pushToTalk),
        isNull,
      );
    },
  );

  testWidgets(
    'Linux Wayland mouse side-button unsupportedPlatform status renders in-app-only without Authorize button',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      const mouseBinding = HotkeyBinding(keyId: HotkeyMouseButtons.mouse4KeyId);
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(_Core()),
          sessionViewProvider.overrideWith(_Session.new),
          updateProvider.overrideWith(_Update.new),
          appVersionProvider.overrideWithValue('0.1.0'),
          storePathProvider.overrideWithValue(
            '/tmp/flspeak-test/preferences.json',
          ),
          preferencesStoreProvider.overrideWithValue(
            PreferencesStore.inMemory(
              preferences: const SessionPreferences(
                nickname: 'Test',
                locale: 'zh',
                hotkeys: <HotkeyAction, HotkeyBinding>{
                  HotkeyAction.pushToTalk: mouseBinding,
                },
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      container.read(hotkeyStatusesProvider.notifier).setStatuses(
        const <HotkeyAction, HotkeyActionStatus>{
          HotkeyAction.pushToTalk: HotkeyActionStatus(
            state: HotkeyRegistrationState.unsupportedPlatform,
            binding: mouseBinding,
            nativeCode: 0x10008,
          ),
        },
      );

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildAppTheme(Brightness.light),
            locale: const Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) =>
                PrismRootScope(brightness: Brightness.light, child: child!),
            home: const SettingsPage(
              initialCategory: SettingsCategory.hotkeys,
              asDetail: true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final pttTile = tester.widget<SettingsTile>(
        find.byKey(const ValueKey('settings-hotkey-pushToTalk')),
      );
      expect(pttTile.subtitle, contains('Mouse 4'));
      expect(pttTile.subtitle, contains(_zh.settingsPttHotkeyInAppOnly));
      expect(
        find.byKey(const ValueKey('settings-hotkey-pushToTalk-authorize')),
        findsNothing,
      );
    },
  );

  testWidgets(
    'hotkey recorder captures Mouse 4 outside modal bounds and ignores duplicate inputs during pop transition',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(_Core()),
          sessionViewProvider.overrideWith(_Session.new),
          updateProvider.overrideWith(_Update.new),
          appVersionProvider.overrideWithValue('0.1.0'),
          storePathProvider.overrideWithValue(
            '/tmp/flspeak-test/preferences.json',
          ),
          preferencesStoreProvider.overrideWithValue(
            PreferencesStore.inMemory(
              preferences: const SessionPreferences(
                nickname: 'Test',
                locale: 'zh',
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildAppTheme(Brightness.light),
            locale: const Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) =>
                PrismRootScope(brightness: Brightness.light, child: child!),
            home: const SettingsPage(
              initialCategory: SettingsCategory.hotkeys,
              asDetail: true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey('settings-hotkey-pushToTalk')),
      );
      await tester.pumpAndSettle();

      // Verify Offset(10, 10) is outside HotkeyRecorder's own box (on the modal scrim).
      final recorderRect = tester.getRect(find.byType(HotkeyRecorder));
      const outsidePoint = Offset(10, 10);
      expect(recorderRect.contains(outsidePoint), isFalse);

      // Press Mouse 4 outside the modal box, then send a duplicate Mouse 5 and Esc
      // before the pop animation settles: Mouse 4 must persist and SettingsPage must stay mounted.
      await tester.sendEventToBinding(
        const PointerDownEvent(
          pointer: 20,
          kind: PointerDeviceKind.mouse,
          position: outsidePoint,
          buttons: kBackMouseButton,
        ),
      );
      await tester.sendEventToBinding(
        const PointerUpEvent(
          pointer: 20,
          kind: PointerDeviceKind.mouse,
          position: outsidePoint,
        ),
      );
      await tester.sendEventToBinding(
        const PointerDownEvent(
          pointer: 21,
          kind: PointerDeviceKind.mouse,
          position: outsidePoint,
          buttons: kForwardMouseButton,
        ),
      );
      await tester.sendEventToBinding(
        const PointerUpEvent(
          pointer: 21,
          kind: PointerDeviceKind.mouse,
          position: outsidePoint,
        ),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.escape, platform: 'macos');
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('hotkey-recorder')), findsNothing);
      expect(find.byType(SettingsPage), findsOneWidget);
      expect(
        container.read(preferencesProvider).hotkeyFor(HotkeyAction.pushToTalk),
        const HotkeyBinding(keyId: HotkeyMouseButtons.mouse4KeyId),
      );

      // Reopen recorder for toggleMic, dismiss externally via barrier scrim tap,
      // and immediately send Mouse 4 before exit animation settles: must not bind
      // toggleMic or pop SettingsPage.
      await tester.tap(find.byKey(const ValueKey('settings-hotkey-toggleMic')));
      await tester.pumpAndSettle();
      await tester.tapAt(outsidePoint);
      await tester.pump();
      await tester.sendEventToBinding(
        const PointerDownEvent(
          pointer: 22,
          kind: PointerDeviceKind.mouse,
          position: outsidePoint,
          buttons: kBackMouseButton,
        ),
      );
      await tester.sendEventToBinding(
        const PointerUpEvent(
          pointer: 22,
          kind: PointerDeviceKind.mouse,
          position: outsidePoint,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('hotkey-recorder')), findsNothing);
      expect(find.byType(SettingsPage), findsOneWidget);
      expect(
        container.read(preferencesProvider).hotkeyFor(HotkeyAction.toggleMic),
        isNull,
      );
    },
  );

  testWidgets(
    'SettingsPage overview does not rebuild on unrelated sessionView or preference changes',
    (tester) async {
      final session = _Session();
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(_Core()),
          sessionViewProvider.overrideWith(() => session),
          updateProvider.overrideWith(_Update.new),
          appVersionProvider.overrideWithValue('0.1.0'),
          storePathProvider.overrideWithValue(
            '/tmp/flspeak-test/preferences.json',
          ),
          preferencesStoreProvider.overrideWithValue(
            PreferencesStore.inMemory(
              preferences: const SessionPreferences(
                nickname: 'Test',
                locale: 'zh',
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildAppTheme(Brightness.light),
            locale: const Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) =>
                PrismRootScope(brightness: Brightness.light, child: child!),
            home: const SettingsPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      var settingsRebuilds = 0;
      final prevRebuild = debugOnRebuildDirtyWidget;
      debugOnRebuildDirtyWidget = (element, _) {
        if (element.widget is SettingsPage) {
          settingsRebuilds++;
        }
      };
      try {
        session.setView(
          const SessionView(
            state: CoreSessionState.connected(clientId: 1, channelId: 2),
            speaking: {1, 2},
            network: NetworkTelemetry(
              roundTripMs: 25,
              jitterMs: 1,
              recentFailurePercent: 0,
              probesSent: 10,
              probesFailed: 0,
              connectedSeconds: 10,
              lossInPercent: 0,
              lossOutPercent: 0,
              sampledAt: 100,
            ),
          ),
        );
        container.read(preferencesProvider.notifier).setNoiseSuppression(false);
        await tester.pump();
        expect(settingsRebuilds, 0);
      } finally {
        debugOnRebuildDirtyWidget = prevRebuild;
      }
    },
  );

  testWidgets(
    'Level 1 overview links to Storage without exposing clear history directly',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(_Core()),
          sessionViewProvider.overrideWith(_Session.new),
          preferencesStoreProvider.overrideWithValue(
            PreferencesStore.inMemory(
              preferences: const SessionPreferences(
                nickname: 'Test',
                locale: 'zh',
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildAppTheme(Brightness.light),
            locale: const Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) =>
                PrismRootScope(brightness: Brightness.light, child: child!),
            home: const SettingsPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(ListHeader), findsNWidgets(4));
      expect(find.byType(Tooltip), findsNothing);
      expect(find.byKey(const ValueKey('settings-storage')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('settings-storage-clear-chat-history')),
        findsNothing,
      );
    },
  );

  for (final platform in const [TargetPlatform.macOS, TargetPlatform.android]) {
    testWidgets(
      'Level 2 Storage copies hidden directory paths and runs cache/history cleanup on ${platform.name}',
      (tester) async {
        debugDefaultTargetPlatformOverride = platform;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);

        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final copiedTexts = <String>[];
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async {
            if (call.method == 'Clipboard.setData') {
              final args = call.arguments as Map<Object?, Object?>;
              copiedTexts.add(args['text']! as String);
            }
            return null;
          },
        );
        addTearDown(
          () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.platform,
            null,
          ),
        );

        const storePath = '/tmp/flspeak-storage-test/data/preferences.json';
        const dataDir = '/tmp/flspeak-storage-test/data';
        const cacheDir = '/tmp/flspeak-storage-test/cache';
        final logDir = logDirectoryFor(storePath).path;

        final core = _Core();
        final session = _Session();
        LogExporter exportBehavior = (_, _) async => LogExportStatus.exported;
        final exportCalls = <(String, bool)>[];
        Future<bool> fakeFileExport(String path, String name) async => true;
        final container = ProviderContainer(
          overrides: [
            coreSessionProvider.overrideWithValue(core),
            storePathProvider.overrideWithValue(storePath),
            cacheDirProvider.overrideWithValue(cacheDir),
            fileExportProvider.overrideWithValue(fakeFileExport),
            logExportProvider.overrideWithValue((dir, exporter) {
              exportCalls.add((dir.path, identical(exporter, fakeFileExport)));
              return exportBehavior(dir, exporter);
            }),
            sessionViewProvider.overrideWith(() => session),
            preferencesStoreProvider.overrideWithValue(
              PreferencesStore.inMemory(
                preferences: const SessionPreferences(
                  nickname: 'Test',
                  locale: 'zh',
                ),
              ),
            ),
          ],
        );
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: buildAppTheme(Brightness.light),
              locale: const Locale('zh'),
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              builder: (context, child) =>
                  PrismRootScope(brightness: Brightness.light, child: child!),
              home: const SettingsPage(
                initialCategory: SettingsCategory.storage,
                asDetail: true,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        session.setView(
          SessionView(
            state: const CoreSessionState.connected(clientId: 1, channelId: 5),
            messages: [
              ChatMessage(
                from: 'Alice',
                fromUid: 'alice',
                text: 'saved line',
                at: DateTime(2026),
                scope: ChatScope.channel,
                targetId: 5,
              ),
            ],
          ),
        );
        await tester.pumpAndSettle();

        // Three ListHeader sections and zero Tooltip widgets.
        expect(
          find.widgetWithText(ListHeader, _zh.settingsStorageDirectories),
          findsOneWidget,
        );
        expect(
          find.widgetWithText(ListHeader, _zh.settingsStorageLogs),
          findsOneWidget,
        );
        expect(
          find.widgetWithText(ListHeader, _zh.settingsStorageCleanup),
          findsOneWidget,
        );
        expect(find.byType(Tooltip), findsNothing);

        // Raw absolute paths and byte sizes must not be displayed inline.
        expect(find.textContaining(dataDir), findsNothing);
        expect(find.textContaining(cacheDir), findsNothing);
        expect(find.textContaining(logDir), findsNothing);
        expect(find.textContaining(' MB'), findsNothing);
        expect(find.textContaining(' KB'), findsNothing);

        // All three directory rows expose copy icon buttons across desktop and Android.
        final dataTile = find.byKey(
          const ValueKey('settings-storage-data-dir'),
        );
        final cacheTile = find.byKey(
          const ValueKey('settings-storage-cache-dir'),
        );
        final logTile = find.byKey(const ValueKey('settings-storage-log-dir'));
        expect(dataTile, findsOneWidget);
        expect(cacheTile, findsOneWidget);
        expect(logTile, findsOneWidget);
        expect(find.text(_zh.settingsStorageCopyPath), findsNothing);
        expect(find.byIcon(Icons.copy_rounded), findsNWidgets(3));
        expect(
          find.bySemanticsLabel(_zh.settingsStorageCopyPath),
          findsNWidgets(3),
        );

        await tester.tap(
          find.byKey(const ValueKey('settings-storage-data-dir-copy')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('settings-storage-cache-dir-copy')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('settings-storage-log-dir-copy')),
        );
        await tester.pumpAndSettle();
        expect(copiedTexts, equals([dataDir, cacheDir, logDir]));
        expect(
          container.read(noticeCenterProvider).first.message,
          equals(_zh.commonCopied),
        );

        // Export logs delegates to logExportProvider + fileExportProvider across outcomes.
        final exportLogsTile = find.byKey(
          const ValueKey('settings-storage-export-logs'),
        );
        expect(exportLogsTile, findsOneWidget);
        await tester.tap(exportLogsTile);
        await tester.pumpAndSettle();
        expect(exportCalls, equals([(logDir, true)]));
        expect(
          container.read(noticeCenterProvider).first.message,
          equals(_zh.settingsLogsExported),
        );
        expect(
          container.read(noticeCenterProvider).first.tone,
          equals(NoticeTone.info),
        );

        exportBehavior = (_, _) async => LogExportStatus.empty;
        await tester.tap(exportLogsTile);
        await tester.pumpAndSettle();
        expect(
          container.read(noticeCenterProvider).first.message,
          equals(_zh.settingsExportLogsEmpty),
        );
        expect(
          container.read(noticeCenterProvider).first.tone,
          equals(NoticeTone.info),
        );

        final noticesBeforeCancel = container.read(noticeCenterProvider).length;
        exportBehavior = (_, _) async => LogExportStatus.cancelled;
        await tester.tap(exportLogsTile);
        await tester.pumpAndSettle();
        expect(
          container.read(noticeCenterProvider).length,
          equals(noticesBeforeCancel),
        );

        exportBehavior = (_, _) async => throw StateError('export failed');
        await tester.tap(exportLogsTile);
        await tester.pumpAndSettle();
        expect(
          container.read(noticeCenterProvider).first.message,
          equals(_zh.settingsExportLogsFailed),
        );
        expect(
          container.read(noticeCenterProvider).first.tone,
          equals(NoticeTone.error),
        );

        // Clear cache executes immediately without confirmation modal.
        await tester.tap(
          find.byKey(const ValueKey('settings-storage-clear-cache')),
        );
        await tester.pumpAndSettle();
        expect(core.clearMediaCacheCalls, equals(1));
        expect(
          container.read(noticeCenterProvider).first.message,
          equals(_zh.settingsCacheCleared),
        );

        // Clear chat history requires confirmation modal.
        await tester.tap(
          find.byKey(const ValueKey('settings-storage-clear-chat-history')),
        );
        await tester.pumpAndSettle();
        expect(find.text(_zh.settingsClearChatHistoryTitle), findsOneWidget);
        expect(find.text(_zh.settingsClearChatHistoryBody), findsOneWidget);
        await tester.tap(
          find.byKey(const ValueKey('settings-clear-chat-cancel')),
        );
        await tester.pumpAndSettle();
        expect(core.clearHistoryCalls, equals(0));
        expect(container.read(sessionViewProvider).messages, hasLength(1));

        await tester.tap(
          find.byKey(const ValueKey('settings-storage-clear-chat-history')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('settings-clear-chat-confirm')),
        );
        await tester.pumpAndSettle();
        expect(core.clearHistoryCalls, equals(1));
        expect(container.read(sessionViewProvider).messages, isEmpty);
      },
    );
  }

  testWidgets(
    'settings switches carry semantic labels and storage directory rows avoid nested buttons',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        for (final category in [
          null,
          SettingsCategory.voice,
          SettingsCategory.soundCues,
        ]) {
          final container = ProviderContainer(
            overrides: [
              coreSessionProvider.overrideWithValue(_Core()),
              storePathProvider.overrideWithValue(
                '/tmp/flspeak-a11y/prefs.json',
              ),
              cacheDirProvider.overrideWithValue('/tmp/flspeak-a11y/cache'),
              sessionViewProvider.overrideWith(_Session.new),
              preferencesStoreProvider.overrideWithValue(
                PreferencesStore.inMemory(
                  preferences: const SessionPreferences(
                    nickname: 'Test',
                    locale: 'zh',
                  ),
                ),
              ),
            ],
          );
          addTearDown(container.dispose);

          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: MaterialApp(
                theme: buildAppTheme(Brightness.light),
                locale: const Locale('zh'),
                localizationsDelegates: appLocalizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                builder: (context, child) =>
                    PrismRootScope(brightness: Brightness.light, child: child!),
                home: SettingsPage(
                  key: ValueKey('a11y-$category'),
                  initialCategory: category,
                  asDetail: category != null,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          final switches = tester.widgetList<Switch>(find.byType(Switch));
          expect(switches, isNotEmpty, reason: 'category=$category');
          for (final sw in switches) {
            expect(
              sw.semanticLabel,
              isNotNull,
              reason: 'Switch missing semanticLabel in $category',
            );
            expect(sw.semanticLabel!.trim(), isNotEmpty);
          }
        }

        final storageContainer = ProviderContainer(
          overrides: [
            coreSessionProvider.overrideWithValue(_Core()),
            storePathProvider.overrideWithValue('/tmp/flspeak-a11y/prefs.json'),
            cacheDirProvider.overrideWithValue('/tmp/flspeak-a11y/cache'),
            sessionViewProvider.overrideWith(_Session.new),
            preferencesStoreProvider.overrideWithValue(
              PreferencesStore.inMemory(
                preferences: const SessionPreferences(
                  nickname: 'Test',
                  locale: 'zh',
                ),
              ),
            ),
          ],
        );
        addTearDown(storageContainer.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: storageContainer,
            child: MaterialApp(
              theme: buildAppTheme(Brightness.light),
              locale: const Locale('zh'),
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              builder: (context, child) =>
                  PrismRootScope(brightness: Brightness.light, child: child!),
              home: const SettingsPage(
                key: ValueKey('a11y-storage'),
                initialCategory: SettingsCategory.storage,
                asDetail: true,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final dataRowNode = tester.getSemantics(
          find.text(_zh.settingsStorageDataDir),
        );
        expect(dataRowNode.getSemanticsData().flagsCollection.isButton, isTrue);
        expect(dataRowNode.label, contains(_zh.settingsStorageDataDir));
        var hasNestedButton = false;
        void inspect(SemanticsNode node) {
          node.visitChildren((child) {
            if (child.getSemanticsData().flagsCollection.isButton) {
              hasNestedButton = true;
            }
            inspect(child);
            return true;
          });
        }

        inspect(dataRowNode);
        expect(hasNestedButton, isFalse);
      } finally {
        semantics.dispose();
      }
    },
  );

  for (final size in [const Size(380, 600), const Size(360, 700)]) {
    testWidgets(
      'settings overview and detail categories render without overflow at ${size.width.toInt()}x${size.height.toInt()}',
      (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final container = ProviderContainer(
          overrides: [
            coreSessionProvider.overrideWithValue(_Core()),
            appVersionProvider.overrideWithValue('0.1.0'),
            storePathProvider.overrideWithValue('/tmp/flspeak-min/prefs.json'),
            cacheDirProvider.overrideWithValue('/tmp/flspeak-min/cache'),
            sessionViewProvider.overrideWith(_Session.new),
            preferencesStoreProvider.overrideWithValue(
              PreferencesStore.inMemory(
                preferences: const SessionPreferences(
                  nickname: 'Test',
                  locale: 'zh',
                ),
              ),
            ),
          ],
        );
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: buildAppTheme(Brightness.light),
              locale: const Locale('zh'),
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              builder: (context, child) =>
                  PrismRootScope(brightness: Brightness.light, child: child!),
              home: const SettingsPage(key: ValueKey('min-overview')),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        for (final category in SettingsCategory.values) {
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: MaterialApp(
                theme: buildAppTheme(Brightness.light),
                locale: const Locale('zh'),
                localizationsDelegates: appLocalizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                builder: (context, child) =>
                    PrismRootScope(brightness: Brightness.light, child: child!),
                home: SettingsPage(
                  key: ValueKey('min-detail-${category.name}'),
                  initialCategory: category,
                  asDetail: true,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(
            tester.takeException(),
            isNull,
            reason: 'Overflow in settings category ${category.name} at $size',
          );
        }
      },
    );
  }

  testWidgets(
    'show ServerQuery clients switch defaults off, toggles preference, has no subtitle, and exposes semanticLabel',
    (tester) async {
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(_Core()),
          sessionViewProvider.overrideWith(_Session.new),
          updateProvider.overrideWith(_Update.new),
          appVersionProvider.overrideWithValue('0.1.0'),
          storePathProvider.overrideWithValue(
            '/tmp/flspeak-sq/preferences.json',
          ),
          preferencesStoreProvider.overrideWithValue(
            PreferencesStore.inMemory(
              preferences: const SessionPreferences(
                nickname: 'Test',
                locale: 'zh',
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildAppTheme(Brightness.light),
            locale: const Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) =>
                PrismRootScope(brightness: Brightness.light, child: child!),
            home: const SettingsPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final tileFinder = find.byKey(
        const ValueKey('settings-show-server-query-clients'),
      );
      await tester.ensureVisible(tileFinder);
      expect(tileFinder, findsOneWidget);

      final tile = tester.widget<SettingsTile>(tileFinder);
      expect(tile.title, _zh.settingsShowServerQueryClients);
      expect(tile.subtitle, isNull);

      final switchFinder = find.descendant(
        of: tileFinder,
        matching: find.byType(Switch),
      );
      expect(switchFinder, findsOneWidget);
      final toggle = tester.widget<Switch>(switchFinder);
      expect(toggle.value, isFalse);
      expect(toggle.semanticLabel, _zh.settingsShowServerQueryClients);
      expect(
        container.read(preferencesProvider).showServerQueryClients,
        isFalse,
      );

      await tester.tap(tileFinder);
      await tester.pumpAndSettle();
      expect(
        container.read(preferencesProvider).showServerQueryClients,
        isTrue,
      );
      expect(tester.widget<Switch>(switchFinder).value, isTrue);

      await tester.tap(switchFinder);
      await tester.pumpAndSettle();
      expect(
        container.read(preferencesProvider).showServerQueryClients,
        isFalse,
      );
      expect(tester.widget<Switch>(switchFinder).value, isFalse);
    },
  );

  testWidgets(
    'audio device picker silently refreshes on open without showing loading when data is ready',
    (tester) async {
      final refreshCompleter = Completer<AudioDevicesView>();
      final core = _QueuedAudioCore([
        () async => const AudioDevicesView(
          inputs: [
            AudioDeviceView(id: 'mic-1', name: 'Built-in Mic', isDefault: true),
          ],
          outputs: [],
        ),
        () => refreshCompleter.future,
      ]);
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          sessionViewProvider.overrideWith(_Session.new),
          storePathProvider.overrideWithValue(
            '/tmp/flspeak-audio-picker/preferences.json',
          ),
          preferencesStoreProvider.overrideWithValue(
            PreferencesStore.inMemory(
              preferences: const SessionPreferences(
                nickname: 'Test',
                locale: 'zh',
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildAppTheme(Brightness.light),
            locale: const Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) =>
                PrismRootScope(brightness: Brightness.light, child: child!),
            home: const SettingsPage(
              initialCategory: SettingsCategory.voice,
              asDetail: true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(core.listCalls, 1);

      await tester.tap(
        find.byKey(const ValueKey('settings-voice-input-device')),
      );
      await tester.pumpAndSettle();

      // Silent refresh started while already-loaded device remains visible without loading indicator.
      expect(core.listCalls, 2);
      expect(find.text('Built-in Mic'), findsOneWidget);
      expect(find.text(_zh.settingsAudioLoading), findsNothing);

      refreshCompleter.complete(
        const AudioDevicesView(
          inputs: [
            AudioDeviceView(id: 'mic-1', name: 'Built-in Mic', isDefault: true),
            AudioDeviceView(id: 'mic-2', name: 'USB Headset', isDefault: false),
          ],
          outputs: [],
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Built-in Mic'), findsOneWidget);
      expect(find.text('USB Headset'), findsOneWidget);
    },
  );

  testWidgets(
    'audio device picker skips duplicate refresh when initial device load is still in progress',
    (tester) async {
      final initialCompleter = Completer<AudioDevicesView>();
      final core = _QueuedAudioCore([() => initialCompleter.future]);
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          sessionViewProvider.overrideWith(_Session.new),
          storePathProvider.overrideWithValue(
            '/tmp/flspeak-audio-picker-loading/preferences.json',
          ),
          preferencesStoreProvider.overrideWithValue(
            PreferencesStore.inMemory(
              preferences: const SessionPreferences(
                nickname: 'Test',
                locale: 'zh',
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildAppTheme(Brightness.light),
            locale: const Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) =>
                PrismRootScope(brightness: Brightness.light, child: child!),
            home: const SettingsPage(
              initialCategory: SettingsCategory.voice,
              asDetail: true,
            ),
          ),
        ),
      );
      await tester.pump();
      expect(core.listCalls, 1);

      await tester.tap(
        find.byKey(const ValueKey('settings-voice-input-device')),
      );
      await tester.pump();

      // Still loading from initial fetch: picker must not trigger a duplicate listAudioDevices call.
      expect(core.listCalls, 1);
      expect(find.text(_zh.settingsAudioLoading), findsOneWidget);

      initialCompleter.complete(
        const AudioDevicesView(
          inputs: [
            AudioDeviceView(id: 'mic-1', name: 'Built-in Mic', isDefault: true),
          ],
          outputs: [],
        ),
      );
      await tester.pumpAndSettle();

      expect(core.listCalls, 1);
      expect(find.text('Built-in Mic'), findsOneWidget);
    },
  );
}

class _QueuedAudioCore extends Fake implements CoreSession {
  _QueuedAudioCore(this._handlers);

  final List<Future<AudioDevicesView> Function()> _handlers;
  int listCalls = 0;

  @override
  Future<AudioDevicesView> listAudioDevices() {
    final index = listCalls++;
    return _handlers[index < _handlers.length ? index : _handlers.length - 1]();
  }
}
