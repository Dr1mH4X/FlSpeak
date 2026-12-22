import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart'
    hide
        ButtonStyle,
        FilledButton,
        IconButton,
        OutlinedButton,
        PopupMenuItem,
        Slider,
        Switch,
        TextButton;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flspeak/core/models.dart';
import 'package:flspeak/core/platform/system_fonts.dart';
import 'package:flspeak/core/preferences.dart';
import 'package:flspeak/core/providers.dart';
import 'package:flspeak/core/update_check.dart';
import 'package:flspeak/features/settings/settings_page.dart';
import 'package:flspeak/features/settings/widgets/font_family_view.dart';
import 'package:flspeak/features/settings/widgets/palette.dart';
import 'package:flspeak/features/settings/widgets/settings_section.dart';
import 'package:flspeak/features/settings/widgets/theme_preview.dart';
import 'package:flspeak/features/settings/widgets/theme_settings_view.dart';
import 'package:flspeak/l10n/app_localizations.dart';
import 'package:flspeak/localization.dart';
import 'package:flspeak/theme/app_theme.dart';
import 'package:flspeak/widgets/prism.dart';
import 'package:flspeak_ffi/flspeak_ffi.dart';

class _Core extends Fake implements CoreSession {}

class _Session extends SessionController {
  @override
  SessionView build() => const SessionView();
}

class _Update extends UpdateController {
  @override
  UpdateStateView build() => const UpdateStateView(available: false);
}

Future<ProviderContainer> _mountSettings(
  WidgetTester tester, {
  SessionPreferences initialPreferences = const SessionPreferences(
    nickname: 'Test',
    locale: 'zh',
  ),
  Size size = const Size(1280, 900),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });

  final container = ProviderContainer(
    overrides: [
      coreSessionProvider.overrideWithValue(_Core()),
      sessionViewProvider.overrideWith(_Session.new),
      updateProvider.overrideWith(_Update.new),
      appVersionProvider.overrideWithValue('0.1.0'),
      storePathProvider.overrideWithValue('/tmp/flspeak-test/preferences.json'),
      preferencesStoreProvider.overrideWithValue(
        PreferencesStore.inMemory(preferences: initialPreferences),
      ),
    ],
  );
  addTearDown(container.dispose);

  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildAppTheme(
          Brightness.light,
          primaryColor: initialPreferences.primaryColor,
          colorStyle: initialPreferences.colorStyle,
          pureBlack: initialPreferences.pureBlack,
          fontFamily: initialPreferences.fontFamily,
        ),
        darkTheme: buildAppTheme(
          Brightness.dark,
          primaryColor: initialPreferences.primaryColor,
          colorStyle: initialPreferences.colorStyle,
          pureBlack: initialPreferences.pureBlack,
          fontFamily: initialPreferences.fontFamily,
        ),
        locale: const Locale('zh'),
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) {
          final theme = Theme.of(context);
          return PrismRootScope(
            brightness: theme.brightness,
            primaryColor: initialPreferences.primaryColor,
            colorStyle: initialPreferences.colorStyle,
            pureBlack: initialPreferences.pureBlack,
            fontFamily: initialPreferences.fontFamily,
            textScale: initialPreferences.textScaleEnabled
                ? initialPreferences.textScale
                : null,
            child: child!,
          );
        },
        home: const SettingsPage(),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

Future<void> _openAppearance(WidgetTester tester) async {
  final appearance = find.byKey(const ValueKey('settings-theme'));
  await tester.ensureVisible(appearance);
  await tester.tap(appearance);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'appearance page shows single top ThemeLivePreview without Tooltips or VoiceMeterSource',
    (tester) async {
      await _mountSettings(tester);
      await _openAppearance(tester);

      expect(find.byType(ThemeSettingsView), findsOneWidget);
      expect(find.byType(ThemeLivePreview), findsOneWidget);
      expect(find.byType(MiniScreen), findsOneWidget);
      expect(find.byType(Tooltip), findsNothing);
      expect(find.byType(SettingsOptionsTile<VoiceMeterSource>), findsNothing);

      // 点击预览底栏第二个标签触发实时淡入淡出。
      final previewRect = tester.getRect(find.byType(ThemeLivePreview));
      await tester.tapAt(
        Offset(previewRect.center.dx + 32, previewRect.bottom - 38),
      );
      await tester.pumpAndSettle();

      // 返回后验证 VoiceMeterSource 已迁入「通用 -> 语音」。
      await tester.tap(
        find.bySemanticsLabel(
          MaterialLocalizations.of(tester.element(find.byType(SettingsPage)))
              .backButtonTooltip,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('settings-general')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('settings-general-voice')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('settings-voice-meter')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'theme mode, pure black, bottom bar, and liquid glass update preferences',
    (tester) async {
      final container = await _mountSettings(tester);
      await _openAppearance(tester);

      expect(
        container.read(preferencesProvider).theme,
        AppThemePreference.system,
      );

      await tester.tap(find.byKey(const ValueKey('theme-mode-light')));
      await tester.pumpAndSettle();
      expect(
        container.read(preferencesProvider).theme,
        AppThemePreference.light,
      );

      await tester.tap(find.byKey(const ValueKey('pure-black-on')));
      await tester.pumpAndSettle();
      expect(container.read(preferencesProvider).pureBlack, isTrue);

      final docked = find.byKey(const ValueKey('bottom-bar-docked'));
      await tester.ensureVisible(docked);
      await tester.tap(docked);
      await tester.pumpAndSettle();
      expect(
        container.read(preferencesProvider).floatingNavigationBar,
        isFalse,
      );

      final ultra = find.byKey(const ValueKey('liquid-glass-ultra'));
      await tester.ensureVisible(ultra);
      await tester.tap(ultra);
      await tester.pumpAndSettle();
      expect(
        container.read(preferencesProvider).liquidGlass,
        LiquidGlassMode.ultra,
      );
    },
  );

  testWidgets(
    'theme color defaults to #C44D78, supports custom Hex/Palette add, context menu delete, ColorStyle, and reset',
    (tester) async {
      final zh = lookupAppLocalizations(const Locale('zh'));
      final container = await _mountSettings(tester);
      await _openAppearance(tester);

      expect(
        container.read(preferencesProvider).primaryColor,
        defaultPrimaryColor,
      );
      expect(find.bySemanticsLabel('#C44D78'), findsOneWidget);
      expect(find.byKey(const ValueKey('theme-color-reset')), findsNothing);

      // 更改配色风格。
      final styleTile = find.byKey(const ValueKey('theme-color-style'));
      await tester.ensureVisible(styleTile);
      await tester.tap(styleTile);
      await tester.pumpAndSettle();
      await tester.tap(find.text(zh.settingsColorStyleMonochrome).last);
      await tester.pumpAndSettle();
      expect(
        container.read(preferencesProvider).colorStyle,
        AppColorStyle.monochrome,
      );

      // 出现重置按钮，点击添色打开 Palette 与 HexColorField。
      expect(find.byKey(const ValueKey('theme-color-reset')), findsWidgets);
      final addButton = find.byKey(const ValueKey('theme-color-add'));
      await tester.ensureVisible(addButton);
      await tester.tap(addButton);
      await tester.pumpAndSettle();

      expect(find.byType(Palette), findsOneWidget);
      expect(find.byType(HexColorField), findsOneWidget);
      // 确认滑块模式渲染三组滑块。
      await tester.tap(find.text(zh.settingsColorSliders));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(Palette),
          matching: find.byType(Slider),
        ),
        findsNWidgets(3),
      );

      await tester.enterText(
        find.byKey(const ValueKey('palette-hex-field')),
        '2F6F5E',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('theme-color-sheet-done')));
      await tester.pumpAndSettle();

      expect(container.read(preferencesProvider).primaryColor, 0xFF2F6F5E);
      expect(find.bySemanticsLabel('#2F6F5E'), findsOneWidget);

      // 右键菜单删除自定义颜色并二次确认。
      final customSwatch = find.bySemanticsLabel('#2F6F5E');
      await tester.ensureVisible(customSwatch);
      await tester.tapAt(
        tester.getCenter(customSwatch),
        buttons: kSecondaryMouseButton,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(zh.settingsColorDelete).last);
      await tester.pumpAndSettle();
      await tester.tap(find.text(zh.settingsColorDelete).last);
      await tester.pumpAndSettle();
      expect(
        container.read(preferencesProvider).primaryColors.contains(0xFF2F6F5E),
        isFalse,
      );

      // 重置主题色回到 #C44D78 与 vivid。
      final resetBtn = find.byKey(const ValueKey('theme-color-reset'));
      await tester.ensureVisible(resetBtn);
      await tester.tap(resetBtn);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, zh.settingsReset));
      await tester.pumpAndSettle();
      expect(
        container.read(preferencesProvider).primaryColor,
        defaultPrimaryColor,
      );
      expect(
        container.read(preferencesProvider).colorStyle,
        AppColorStyle.vivid,
      );
    },
  );

  testWidgets(
    'font family sheet filters fonts, shows empty NullStatus, and selects system font',
    (tester) async {
      final originalReader = systemFontFamiliesReader;
      addTearDown(() => systemFontFamiliesReader = originalReader);
      systemFontFamiliesReader = () async => ['Inter', 'Noto Sans SC'];

      final container = await _mountSettings(tester);
      await _openAppearance(tester);

      final zh = lookupAppLocalizations(const Locale('zh'));
      final fontCard = find.byKey(const ValueKey('settings-font-family-card'));
      await tester.ensureVisible(fontCard);
      await tester.tap(fontCard);
      await tester.pumpAndSettle();

      expect(find.byType(FontFamilyView), findsOneWidget);
      expect(find.byKey(const ValueKey('font-search-field')), findsOneWidget);
      expect(find.text('Inter'), findsOneWidget);

      await tester.enterText(
        find.byKey(const ValueKey('font-search-field')),
        'NoSuchFont',
      );
      await tester.pumpAndSettle();
      expect(find.text(zh.settingsFontNoResults), findsOneWidget);

      await tester.enterText(
        find.byKey(const ValueKey('font-search-field')),
        'Inter',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('font-option-Inter')));
      await tester.pumpAndSettle();
      expect(container.read(preferencesProvider).fontFamily, 'Inter');
    },
  );

  testWidgets(
    'compact appearance uses OpenContainer to push FontFamilyView full-screen and selects font',
    (tester) async {
      final originalReader = systemFontFamiliesReader;
      addTearDown(() => systemFontFamiliesReader = originalReader);
      systemFontFamiliesReader = () async => ['Roboto Mono'];

      final container = await _mountSettings(
        tester,
        size: const Size(390, 844),
      );
      await _openAppearance(tester);

      final fontCard = find.byKey(const ValueKey('settings-font-family-card'));
      await tester.ensureVisible(fontCard);
      await tester.tap(fontCard);
      await tester.pumpAndSettle();

      expect(find.byType(FontFamilyView), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('font-option-Roboto Mono')));
      await tester.pumpAndSettle();
      expect(container.read(preferencesProvider).fontFamily, 'Roboto Mono');
    },
  );

  testWidgets(
    'text scale SegmentedControl and Slider update scale factor and reset restores 1.0',
    (tester) async {
      final container = await _mountSettings(tester);
      await _openAppearance(tester);

      final zh = lookupAppLocalizations(const Locale('zh'));
      final customSegment = find.text(zh.settingsTextScaleCustom);
      await tester.ensureVisible(customSegment);
      await tester.tap(customSegment);
      await tester.pumpAndSettle();
      expect(container.read(preferencesProvider).textScaleEnabled, isTrue);

      final slider = find.byKey(const ValueKey('settings-text-scale-slider'));
      await tester.ensureVisible(slider);
      await tester.drag(slider, const Offset(180, 0));
      await tester.pumpAndSettle();
      expect(container.read(preferencesProvider).textScale, greaterThan(1.0));

      final resetBtn = find.byKey(const ValueKey('settings-text-scale-reset'));
      await tester.ensureVisible(resetBtn);
      await tester.tap(resetBtn);
      await tester.pumpAndSettle();
      expect(container.read(preferencesProvider).textScale, 1.0);
    },
  );
}
