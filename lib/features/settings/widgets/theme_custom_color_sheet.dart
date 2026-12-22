part of 'theme_settings_view.dart';

class _CustomColorSheet extends StatefulWidget {
  const _CustomColorSheet({
    required this.initialColor,
    required this.onConfirmed,
  });

  final Color initialColor;
  final ValueChanged<int> onConfirmed;

  @override
  State<_CustomColorSheet> createState() => _CustomColorSheetState();
}

class _CustomColorSheetState extends State<_CustomColorSheet> {
  late final _controller = ValueNotifier<Color>(widget.initialColor);
  late final ScrollController _scrollController;

  @override
  void initState() {
    super.initState();
    _scrollController = sheetScrollController(context);
  }

  void _confirm() {
    final color = _controller.value.toARGB32();
    final onConfirmed = widget.onConfirmed;
    final route = ModalRoute.of(context);
    if (route != null) {
      unawaited(route.completed.whenComplete(() => onConfirmed(color)));
    } else {
      onConfirmed(color);
    }
    Navigator.of(context).pop();
  }

  @override
  void dispose() {
    _scrollController.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final gestureInsets = MediaQuery.systemGestureInsetsOf(context);
    final hasDragHandle =
        SheetProvider.of(context)?.type == SheetType.bottomSheet;

    return Material(
      type: MaterialType.transparency,
      child: Surface(
        color: context.pageColor,
        child: SafeArea(
          child: Column(
            children: [
              if (hasDragHandle) const SheetDragHandle(),
              ConstrainedBox(
                constraints: const BoxConstraints(minHeight: Sizes.header),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                  child: Row(
                    children: [
                      TonalButtonTheme(
                        glass: LiquidGlassScope.of(context),
                        child: ElasticPress(
                          child: IconButton(
                            key: const ValueKey('theme-color-sheet-close'),
                            onPressed: () => Navigator.of(context).maybePop(),
                            iconSize: IconSizes.toolbar,
                            icon: Semantics(
                              label: MaterialLocalizations.of(context)
                                  .closeButtonTooltip,
                              child: const GlyphIcon(Glyphs.close),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: WindowDragRegion(
                          child: Semantics(
                            header: true,
                            child: Text(
                              l10n.settingsCustomColor,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppTextStyle.pageTitle.of(context),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      TonalButtonTheme(
                        glass: LiquidGlassScope.of(context),
                        child: ElasticPress(
                          child: IconButton.filled(
                            key: const ValueKey('theme-color-sheet-done'),
                            onPressed: _confirm,
                            icon: Semantics(
                              label: l10n.commonDone,
                              child: const GlyphIcon(Glyphs.check),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              Expanded(
                child: ListView(
                  controller: _scrollController,
                  padding: EdgeInsets.fromLTRB(
                    math.max(16, gestureInsets.left),
                    8,
                    math.max(16, gestureInsets.right),
                    24,
                  ),
                  children: [
                    ValueListenableBuilder(
                      valueListenable: _controller,
                      builder: (_, color, _) => _CustomColorPreview(
                        color: color,
                        onChanged: (next) => _controller.value = next,
                      ),
                    ),
                    const SizedBox(height: 16),
                    Palette(controller: _controller),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CustomColorPreview extends ConsumerWidget {
  const _CustomColorPreview({required this.color, required this.onChanged});

  static const Size _screenSize = Size(96, 128);
  static const double _scale = 0.75;

  final Color color;
  final ValueChanged<Color> onChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (:colorStyle, :pureBlack, :floatingBar, :liquidGlass) = ref.watch(
      preferencesProvider.select(
        (prefs) => (
          colorStyle: prefs.colorStyle,
          pureBlack: prefs.pureBlack,
          floatingBar: prefs.floatingNavigationBar,
          liquidGlass: prefs.liquidGlass != LiquidGlassMode.none,
        ),
      ),
    );
    final level = context.raisedSurfaceLevel;

    Widget screen(Brightness brightness) => ExcludeSemantics(
      child: SizedBox.fromSize(
        size: _screenSize * _scale,
        child: ClipRSuperellipse(
          borderRadius: AppRadius.md,
          child: FittedBox(
            child: SizedBox.fromSize(
              size: _screenSize,
              child: MiniScreen(
                colorScheme: buildAppColorScheme(
                  brightness: brightness,
                  primaryColor: color.toARGB32(),
                  colorStyle: colorStyle,
                  pureBlack: pureBlack,
                ),
                floatingBar: floatingBar,
                liquidGlass: liquidGlass,
              ),
            ),
          ),
        ),
      ),
    );

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: ShapeDecoration(
        color: context.raisedSurfaceColor,
        shape: AppShape.xl,
      ),
      child: SurfaceScope(
        level: level,
        child: Row(
          spacing: 12,
          children: [
            screen(Brightness.light),
            screen(Brightness.dark),
            Expanded(
              child: HexColorField(color: color, onChanged: onChanged),
            ),
          ],
        ),
      ),
    );
  }
}
