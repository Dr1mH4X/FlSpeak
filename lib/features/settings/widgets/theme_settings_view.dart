// Adapted from FlClash (be84736, GPL-3.0): lib/views/theme.dart. See assets/THIRD_PARTY_NOTICES.txt.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:material_ui/material_ui.dart'
    hide
        ButtonStyle,
        FilledButton,
        IconButton,
        PopupMenuItem,
        Slider,
        TextButton;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/preferences.dart';
import '../../../l10n/app_localizations.dart';
import '../../../theme/app_theme.dart';
import '../../../widgets/common.dart';
import '../../../widgets/prism.dart';
import '../../../widgets/window_header.dart';
import 'font_family_view.dart';
import 'palette.dart';
import 'settings_section.dart';
import 'theme_preview.dart';

part 'theme_color_section.dart';
part 'theme_custom_color_sheet.dart';

String _colorStyleLabel(AppLocalizations l10n, AppColorStyle style) {
  return switch (style) {
    AppColorStyle.vivid => l10n.settingsColorStyleVivid,
    AppColorStyle.tinted => l10n.settingsColorStyleTinted,
    AppColorStyle.soft => l10n.settingsColorStyleSoft,
    AppColorStyle.monochrome => l10n.settingsColorStyleMonochrome,
  };
}

String _liquidGlassLabel(AppLocalizations l10n, LiquidGlassMode mode) {
  return switch (mode) {
    LiquidGlassMode.none => l10n.settingsLiquidGlassNone,
    LiquidGlassMode.standard => l10n.settingsLiquidGlassStandard,
    LiquidGlassMode.ultra => l10n.settingsLiquidGlassUltra,
  };
}

/// 「外观与主题」终末页内容：顶部放唯一交互式实时预览，下方使用分组列表展示全套主题开关。
class ThemeSettingsView extends ConsumerWidget {
  const ThemeSettingsView({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return const Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ThemeLivePreview(),
        SizedBox(height: 20),
        _ThemeModeSection(),
        _PureBlackSection(),
        _ThemeColorSection(),
        _BottomBarSection(),
        _LiquidGlassSection(),
        _FontFamilySection(),
        _TextScaleSection(),
      ],
    );
  }
}

class _SelectionOption<T> {
  const _SelectionOption(this.value, this.label, {this.key});

  final T value;
  final String label;
  final Key? key;
}

class _ThemeChoiceSection<T> extends StatelessWidget {
  const _ThemeChoiceSection({
    required this.title,
    required this.value,
    required this.options,
    required this.onChanged,
  });

  final String title;
  final T value;
  final List<_SelectionOption<T>> options;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    return generateSection(
      title: title,
      items: [
        for (final option in options)
          DecorationListItem(
            key: option.key,
            title: Text(option.label),
            isSelected: option.value == value,
            radio: true,
            semanticLabel: option.label,
            trailing: option.value == value ? const SelectionCheck() : null,
            onPressed: () => onChanged(option.value),
          ),
      ],
    );
  }
}

class _ThemeModeSection extends ConsumerWidget {
  const _ThemeModeSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final theme = ref.watch(preferencesProvider.select((prefs) => prefs.theme));
    return _ThemeChoiceSection<AppThemePreference>(
      title: l10n.settingsThemeMode,
      value: theme,
      options: [
        _SelectionOption(
          AppThemePreference.system,
          l10n.settingsThemeSystem,
          key: const ValueKey('theme-mode-system'),
        ),
        _SelectionOption(
          AppThemePreference.light,
          l10n.settingsThemeLight,
          key: const ValueKey('theme-mode-light'),
        ),
        _SelectionOption(
          AppThemePreference.dark,
          l10n.settingsThemeDark,
          key: const ValueKey('theme-mode-dark'),
        ),
      ],
      onChanged: ref.read(preferencesProvider.notifier).setTheme,
    );
  }
}

class _PureBlackSection extends ConsumerWidget {
  const _PureBlackSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final pureBlack = ref.watch(
      preferencesProvider.select((prefs) => prefs.pureBlack),
    );
    return _ThemeChoiceSection<bool>(
      title: l10n.settingsPureBlackMode,
      value: pureBlack,
      options: [
        _SelectionOption(
          false,
          l10n.settingsPureBlackStandard,
          key: const ValueKey('pure-black-standard'),
        ),
        _SelectionOption(
          true,
          l10n.settingsPureBlackOn,
          key: const ValueKey('pure-black-on'),
        ),
      ],
      onChanged: ref.read(preferencesProvider.notifier).setPureBlack,
    );
  }
}

class _BottomBarSection extends ConsumerWidget {
  const _BottomBarSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final floating = ref.watch(
      preferencesProvider.select((prefs) => prefs.floatingNavigationBar),
    );
    return _ThemeChoiceSection<bool>(
      title: l10n.settingsBottomBar,
      value: floating,
      options: [
        _SelectionOption(
          true,
          l10n.settingsBottomBarFloating,
          key: const ValueKey('bottom-bar-floating'),
        ),
        _SelectionOption(
          false,
          l10n.settingsBottomBarDocked,
          key: const ValueKey('bottom-bar-docked'),
        ),
      ],
      onChanged: ref
          .read(preferencesProvider.notifier)
          .setFloatingNavigationBar,
    );
  }
}

class _LiquidGlassSection extends ConsumerWidget {
  const _LiquidGlassSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final liquidGlass = ref.watch(
      preferencesProvider.select((prefs) => prefs.liquidGlass),
    );
    return _ThemeChoiceSection<LiquidGlassMode>(
      title: l10n.settingsLiquidGlass,
      value: liquidGlass,
      options: [
        for (final mode in LiquidGlassMode.values)
          _SelectionOption(
            mode,
            _liquidGlassLabel(l10n, mode),
            key: ValueKey('liquid-glass-${mode.name}'),
          ),
      ],
      onChanged: ref.read(preferencesProvider.notifier).setLiquidGlass,
    );
  }
}

class _FontFamilySection extends ConsumerWidget {
  const _FontFamilySection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final scheme = context.scheme;
    final fontFamily = ref.watch(
      preferencesProvider.select((prefs) => prefs.fontFamily),
    );
    final preview = Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 12, 14),
      child: Row(
        spacing: 12,
        children: [
          Text(
            'Aa',
            style: AppTextStyle.headline
                .of(context)
                .copyWith(fontFamily: fontFamily),
          ),
          Expanded(
            child: Text(
              fontFamily ?? l10n.settingsFontDefault,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTextStyle.subheadline
                  .of(context)
                  .copyWith(
                    fontFamily: fontFamily,
                    color: scheme.onSurfaceVariant,
                  ),
            ),
          ),
          GlyphIcon(
            Glyphs.chevronForward,
            size: 20,
            color: scheme.onSurfaceVariant,
          ),
        ],
      ),
    );
    final cardColor = context.raisedSurfaceColor;
    Widget card(VoidCallback onTap) => PressSurface(
      key: const ValueKey('settings-font-family-card'),
      fill: cardColor,
      shape: AppShape.lg,
      childFills: true,
      clipsChild: true,
      onPressed: onTap,
      child: preview,
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ListHeader(
            key: const ValueKey('settings-font-family-header'),
            title: l10n.settingsFontFamily,
          ),
          const SizedBox(height: 8),
          context.isCompact
              ? OpenContainer<void>(
                  closedShape: AppShape.lg,
                  closedBuilder: (_, open) => card(open),
                  openBuilder: (_, _) => const FontFamilyView(),
                )
              : card(
                  () => showSheet<void>(
                    context: context,
                    builder: (_) => const FontFamilyView(),
                  ),
                ),
        ],
      ),
    );
  }
}

class _TextScaleSection extends ConsumerStatefulWidget {
  const _TextScaleSection();

  static const _step = 0.05;

  @override
  ConsumerState<_TextScaleSection> createState() => _TextScaleSectionState();
}

class _TextScaleSectionState extends ConsumerState<_TextScaleSection> {
  double? _draft;

  void _update({bool? enabled, double? scale}) {
    setState(() => _draft = null);
    ref
        .read(preferencesProvider.notifier)
        .setTextScale(enabled: enabled, scale: scale);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = context.scheme;
    final (:enabled, :scaleValue) = ref.watch(
      preferencesProvider.select(
        (prefs) =>
            (enabled: prefs.textScaleEnabled, scaleValue: prefs.textScale),
      ),
    );
    final systemScale = WidgetsBinding
        .instance
        .platformDispatcher
        .textScaleFactor
        .clamp(minTextScale, maxTextScale)
        .toDouble();
    final scale = _draft ?? (enabled ? scaleValue : systemScale);
    final percent = '${(scale * 100).round()}%';
    final level = context.raisedSurfaceLevel;
    final divisions = ((maxTextScale - minTextScale) / _TextScaleSection._step)
        .round();

    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ListHeader(
            key: const ValueKey('settings-text-scale-header'),
            title: l10n.settingsTextScale,
            trailing: enabled && scaleValue != 1.0
                ? _ResetButton(
                    key: const ValueKey('settings-text-scale-reset'),
                    label: l10n.settingsReset,
                    onPressed: () => _update(scale: 1.0),
                  )
                : null,
          ),
          const SizedBox(height: 8),
          SegmentedControl<bool>(
            key: const ValueKey('settings-text-scale-mode'),
            segments: [
              (false, l10n.settingsTextScaleSystem),
              (true, l10n.settingsTextScaleCustom),
            ],
            value: enabled,
            onChanged: (value) => _update(enabled: value),
          ),
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            decoration: ShapeDecoration(
              color: context.raisedSurfaceColor,
              shape: AppShape.lg,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 12,
                  children: [
                    Expanded(
                      child: AnimatedSize(
                        duration: const Duration(milliseconds: 200),
                        curve: Curves.easeOutCubic,
                        alignment: Alignment.topLeft,
                        child: MediaQuery(
                          data: MediaQuery.of(context)
                              .copyWith(textScaler: TextScaler.linear(scale)),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            spacing: 4,
                            children: [
                              Text(
                                'Aa',
                                style: AppTextStyle.title3.of(context),
                              ),
                              Text(
                                l10n.settingsTextScalePreview,
                                style: AppTextStyle.subheadline
                                    .of(context)
                                    .copyWith(color: scheme.onSurfaceVariant),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 4,
                      ),
                      decoration: ShapeDecoration(
                        color: surfaceColorFor(level.next, scheme),
                        shape: AppShape.full,
                      ),
                      child: Text(
                        percent,
                        style: AppTextStyle.subheadline
                            .of(context, emphasized: true)
                            .copyWith(
                              color: scheme.onSurfaceVariant,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                MediaQuery.withNoTextScaling(
                  child: Row(
                    spacing: 12,
                    children: [
                      ExcludeSemantics(
                        child: Text(
                          'A',
                          style: AppTextStyle.footnote
                              .of(context)
                              .copyWith(color: scheme.onSurfaceVariant),
                        ),
                      ),
                      Expanded(
                        child: MergeSemantics(
                          child: Semantics(
                            label: l10n.settingsTextScale,
                            child: Slider(
                              key: const ValueKey('settings-text-scale-slider'),
                              min: minTextScale,
                              max: maxTextScale,
                              divisions: divisions,
                              value: scale,
                              label: percent,
                              onChanged: enabled
                                  ? (value) => setState(() => _draft = value)
                                  : null,
                              onChangeEnd: (value) => _update(scale: value),
                            ),
                          ),
                        ),
                      ),
                      ExcludeSemantics(
                        child: Text(
                          'A',
                          style: AppTextStyle.title2
                              .of(context)
                              .copyWith(color: scheme.onSurfaceVariant),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ResetButton extends StatelessWidget {
  const _ResetButton({super.key, required this.label, required this.onPressed});

  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return TonalButtonTheme(
      size: TonalButtonSize.section,
      child: ElasticPress(
        child: IconButton(
          onPressed: onPressed,
          icon: Semantics(
            label: label,
            child: const GlyphIcon(AppGlyphs.reset),
          ),
        ),
      ),
    );
  }
}
