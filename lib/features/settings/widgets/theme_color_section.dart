part of 'theme_settings_view.dart';

class _ThemeColorSection extends ConsumerWidget {
  const _ThemeColorSection();

  Future<bool> _confirmDestructive(
    BuildContext context, {
    required String title,
    required String message,
    required String confirmLabel,
  }) async {
    final l10n = AppLocalizations.of(context);
    final scheme = context.scheme;
    final confirmed = await showAppModal<bool>(
      context,
      title: title,
      builder: (modalContext) => Text(
        message,
        style: modalContext.texts.bodyMedium?.copyWith(
          color: scheme.onSurfaceVariant,
          height: 1.5,
        ),
      ),
      footer: (modalContext) => ModalActionBar(
        actions: [
          ModalAction(
            label: l10n.commonCancel,
            onPressed: () => Navigator.of(modalContext).pop(false),
          ),
          ModalAction(
            label: confirmLabel,
            tone: ModalActionTone.destructive,
            onPressed: () => Navigator.of(modalContext).pop(true),
          ),
        ],
      ),
    );
    return confirmed == true;
  }

  Future<void> _handleReset(BuildContext context, WidgetRef ref) async {
    final l10n = AppLocalizations.of(context);
    final ok = await _confirmDestructive(
      context,
      title: l10n.settingsReset,
      message: l10n.settingsResetThemeColorsTip,
      confirmLabel: l10n.settingsReset,
    );
    if (!ok || !context.mounted) {
      return;
    }
    ref
        .read(preferencesProvider.notifier)
        .updateThemePalette(
          primaryColors: defaultPrimaryColors,
          primaryColor: defaultPrimaryColor,
          colorStyle: AppColorStyle.vivid,
        );
  }

  Future<void> _handleDelete(
    BuildContext context,
    WidgetRef ref,
    int color,
  ) async {
    final l10n = AppLocalizations.of(context);
    final currentColors = ref.read(preferencesProvider).primaryColors;
    if (currentColors.length <= 1) {
      return;
    }
    final hex = Color(color).hex;
    final ok = await _confirmDestructive(
      context,
      title: l10n.settingsColorDelete,
      message: l10n.settingsDeleteColorTip(hex),
      confirmLabel: l10n.settingsColorDelete,
    );
    if (!ok || !context.mounted) {
      return;
    }
    final prefs = ref.read(preferencesProvider);
    final nextColors = List<int>.from(prefs.primaryColors)..remove(color);
    if (nextColors.isEmpty) {
      nextColors.add(defaultPrimaryColor);
    }
    var nextPrimary = prefs.primaryColor;
    if (nextPrimary == color) {
      nextPrimary = nextColors.contains(defaultPrimaryColor)
          ? defaultPrimaryColor
          : nextColors.first;
    }
    ref
        .read(preferencesProvider.notifier)
        .updateThemePalette(
          primaryColors: nextColors,
          primaryColor: nextPrimary,
        );
  }

  void _showColorSheet(
    BuildContext context,
    Color initialColor,
    ValueChanged<int> onConfirmed,
  ) {
    showSheet<void>(
      context: context,
      props: const SheetProps(detents: [0.9]),
      builder: (_) => _CustomColorSheet(
        initialColor: initialColor,
        onConfirmed: (color) {
          if (context.mounted) {
            onConfirmed(color);
          }
        },
      ),
    );
  }

  void _handleAdd(BuildContext context, WidgetRef ref) {
    final primaryColor = ref.read(preferencesProvider).primaryColor;
    _showColorSheet(context, Color(primaryColor), (color) {
      final prefs = ref.read(preferencesProvider);
      final nextColors = prefs.primaryColors.contains(color)
          ? prefs.primaryColors
          : [...prefs.primaryColors, color];
      ref
          .read(preferencesProvider.notifier)
          .updateThemePalette(primaryColors: nextColors, primaryColor: color);
    });
  }

  void _handleEdit(BuildContext context, WidgetRef ref, int color) {
    _showColorSheet(context, Color(color), (edited) {
      final prefs = ref.read(preferencesProvider);
      final index = prefs.primaryColors.indexOf(color);
      if (edited == color || index == -1) {
        return;
      }
      final nextColors = List<int>.from(prefs.primaryColors);
      if (nextColors.contains(edited)) {
        nextColors.removeAt(index);
      } else {
        nextColors[index] = edited;
      }
      ref
          .read(preferencesProvider.notifier)
          .updateThemePalette(
            primaryColors: nextColors,
            primaryColor: prefs.primaryColor == color
                ? edited
                : prefs.primaryColor,
          );
    });
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final (:primaryColor, :primaryColors, :colorStyle) = ref.watch(
      preferencesProvider.select(
        (prefs) => (
          primaryColor: prefs.primaryColor,
          primaryColors: prefs.primaryColors,
          colorStyle: prefs.colorStyle,
        ),
      ),
    );
    final isDefault =
        primaryColor == defaultPrimaryColor &&
        listEquals(primaryColors, defaultPrimaryColors) &&
        colorStyle == AppColorStyle.vivid;

    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ListHeader(
            key: const ValueKey('theme-color-header'),
            title: l10n.settingsThemeColor,
            trailing: isDefault
                ? null
                : _ResetButton(
                    key: const ValueKey('theme-color-reset'),
                    label: l10n.settingsReset,
                    onPressed: () => unawaited(_handleReset(context, ref)),
                  ),
          ),
          const SizedBox(height: 8),
          _ColorSwatches(
            colors: primaryColors,
            selected: primaryColor,
            canDelete: primaryColors.length > 1,
            onSelect: ref.read(preferencesProvider.notifier).setPrimaryColor,
            onEdit: (color) => _handleEdit(context, ref, color),
            onDelete: (color) => unawaited(_handleDelete(context, ref, color)),
            onAdd: () => _handleAdd(context, ref),
          ),
          const SizedBox(height: 8),
          generateGroup([
            ListItem<AppColorStyle>.options(
              key: const ValueKey('theme-color-style'),
              title: Text(l10n.settingsColorStyle),
              options: AppColorStyle.values,
              value: colorStyle,
              textBuilder: (style) => _colorStyleLabel(l10n, style),
              onChanged: ref.read(preferencesProvider.notifier).setColorStyle,
            ),
          ]),
        ],
      ),
    );
  }
}

class _ColorSwatches extends StatelessWidget {
  const _ColorSwatches({
    required this.colors,
    required this.selected,
    required this.canDelete,
    required this.onSelect,
    required this.onEdit,
    required this.onDelete,
    required this.onAdd,
  });

  static const double _minGap = 6;
  static const double _inset = 16 - (_ColorSwatch.size - _ColorSwatch.dot) / 2;

  final List<int> colors;
  final int selected;
  final bool canDelete;
  final ValueChanged<int> onSelect;
  final ValueChanged<int> onEdit;
  final ValueChanged<int> onDelete;
  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final level = context.raisedSurfaceLevel;
    return Container(
      padding: const EdgeInsets.all(_inset),
      decoration: ShapeDecoration(
        color: context.raisedSurfaceColor,
        shape: AppShape.xl,
      ),
      child: SurfaceScope(
        level: level,
        child: LayoutBuilder(
          builder: (_, constraints) {
            const cell = _ColorSwatch.size;
            final width = constraints.maxWidth;
            final columns = math.max(
              1,
              ((width + _minGap) / (cell + _minGap)).floor(),
            );
            final gap = columns > 1
                ? ((width - columns * cell) / (columns - 1)).floorToDouble()
                : 0.0;
            return Wrap(
              spacing: gap,
              runSpacing: gap,
              children: [
                for (final colorValue in colors)
                  _ColorSwatch(
                    color: Color(colorValue),
                    isSelected: colorValue == selected,
                    label: Color(colorValue).hex,
                    onPressed: () => onSelect(colorValue),
                    menuItems: [
                      PopupMenuItem(
                        glyph: AppGlyphs.edit,
                        label: l10n.settingsColorEdit,
                        onPressed: () => onEdit(colorValue),
                      ),
                      if (canDelete)
                        PopupMenuItem(
                          danger: true,
                          glyph: AppGlyphs.delete,
                          label: l10n.settingsColorDelete,
                          onPressed: () => onDelete(colorValue),
                        ),
                    ],
                  ),
                _AddColorButton(
                  key: const ValueKey('theme-color-add'),
                  label: l10n.settingsAddColor,
                  onPressed: onAdd,
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _ColorSwatch extends StatelessWidget {
  const _ColorSwatch({
    required this.color,
    required this.isSelected,
    required this.label,
    required this.onPressed,
    required this.menuItems,
  });

  static const double size = 44;
  static const double dot = 32;
  static const double _ring = 2.5;
  static const _duration = Duration(milliseconds: 200);

  final Color color;
  final bool isSelected;
  final String label;
  final VoidCallback onPressed;
  final List<PopupMenuItem> menuItems;

  @override
  Widget build(BuildContext context) {
    final check = ThemeData.estimateBrightnessForColor(color) == Brightness.dark
        ? Colors.white
        : Colors.black;
    final swatch = SizedBox.square(
      dimension: size,
      child: Semantics(
        container: true,
        inMutuallyExclusiveGroup: true,
        checked: isSelected,
        selected: isSelected,
        enabled: true,
        label: label,
        onTap: onPressed,
        child: ExcludeSemantics(
          child: PressSurface(
            fill: Colors.transparent,
            shape: AppShape.circle,
            ringStandsOff: isSelected,
            selected: isSelected,
            childFills: true,
            onPressed: onPressed,
            child: Stack(
              alignment: Alignment.center,
              children: [
                AnimatedOpacity(
                  opacity: isSelected ? 1 : 0,
                  duration: _duration,
                  child: DecoratedBox(
                    decoration: ShapeDecoration(
                      shape: AppShape.circle.copyWith(
                        side: BorderSide(color: color, width: _ring),
                      ),
                    ),
                    child: const SizedBox.expand(),
                  ),
                ),
                SizedBox.square(
                  dimension: dot,
                  child: DecoratedBox(
                    decoration: ShapeDecoration(
                      color: color,
                      shape: AppShape.circle,
                    ),
                  ),
                ),
                AnimatedScale(
                  scale: isSelected ? 1 : 0,
                  duration: _duration,
                  curve: Curves.easeOutBack,
                  child: GlyphIcon(
                    Glyphs.check,
                    size: 18,
                    fill: 1,
                    color: check,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    return ContextMenuRegion(menuItems: menuItems, child: swatch);
  }
}

class _AddColorButton extends StatelessWidget {
  const _AddColorButton({
    super.key,
    required this.label,
    required this.onPressed,
  });

  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return SizedBox.square(
      dimension: _ColorSwatch.size,
      child: PressSurface(
        fill: Colors.transparent,
        shape: AppShape.circle,
        childFills: true,
        onPressed: onPressed,
        child: Semantics(
          label: label,
          child: Center(
            child: Container(
              width: _ColorSwatch.dot,
              height: _ColorSwatch.dot,
              decoration: ShapeDecoration(
                color: context.raisedSurfaceColor,
                shape: AppShape.circle,
              ),
              child: GlyphIcon(
                AppGlyphs.add,
                size: 20,
                color: context.scheme.onSurfaceVariant,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
