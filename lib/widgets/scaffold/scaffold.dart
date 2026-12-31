// Adapted from FlClash (be84736, GPL-3.0): lib/ui/scaffold/scaffold.dart. See assets/THIRD_PARTY_NOTICES.txt.

import 'dart:math' as math;
import 'dart:ui' show ImageFilter, lerpDouble;

import 'package:flutter/foundation.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart' hide SearchField;

import '../prism.dart' show SearchField;

part 'scaffold_actions.dart';
part 'scaffold_search.dart';

class AppBarSearchState {
  const AppBarSearchState({
    required this.onSearch,
    this.query,
    this.hintText,
    this.semanticLabel,
    this.trailing,
    this.onSubmitted,
    this.onOpen,
    this.onClose,
    this.textFieldKey,
  });

  final ValueChanged<String> onSearch;
  final String? query;
  final String? hintText;
  final String? semanticLabel;
  final Widget? trailing;
  final VoidCallback? onSubmitted;
  final VoidCallback? onOpen;
  final VoidCallback? onClose;
  final Key? textFieldKey;

  AppBarSearchState withQuery(String? query) => AppBarSearchState(
    onSearch: onSearch,
    query: query,
    hintText: hintText,
    semanticLabel: semanticLabel,
    trailing: trailing,
    onSubmitted: onSubmitted,
    onOpen: onOpen,
    onClose: onClose,
    textFieldKey: textFieldKey,
  );
}

IconButtonData barActionData({
  required Glyph glyph,
  required String semanticLabel,
  VoidCallback? onPressed,
  bool? isSelected,
}) => IconButtonData(
  glyph: glyph,
  tooltip: semanticLabel,
  onPressed: onPressed,
  isSelected: isSelected,
);

class ScaffoldKeyword {
  const ScaffoldKeyword({
    required this.key,
    required this.label,
    this.onDeleted,
    this.onPressed,
    this.selected = false,
    this.startsSection = false,
  });

  final Object key;
  final String label;
  final VoidCallback? onDeleted;

  final VoidCallback? onPressed;
  final bool selected;

  final bool startsSection;
}

typedef AppBarSearchStateBuilder = AppBarSearchState? Function(
  AppBarSearchState? state,
);

class Scaffold extends StatefulWidget {
  final Widget body;
  final Color? backgroundColor;
  final String? title;
  final Widget? titleWidget;
  final List<PopupMenuItem> titleMenuItems;
  final bool isLoading;
  final List<Widget>? actions;

  final IconButtonData? primaryAction;

  /// Folded into the overflow menu once the bar would hold more than three
  /// buttons, as [primaryAction] and [menuItems] are; [actions] never fold.
  final List<IconButtonData> iconActions;
  final List<PopupMenuItem> menuItems;

  /// Answers a form: last in the bar, and in a form sheet the filled default
  /// at its foot beside cancel, where SwiftUI sets one on macOS.
  final IconButtonData? confirmationAction;
  final AppBarSearchState? searchState;
  final List<IconButtonData> searchActions;

  /// Keeps search a button in the bar on a phone page that would dock it at
  /// its foot, for one whose foot carries a bar of its own.
  final bool searchInBar;

  /// Shown searching or not and never folded; the first two share a button
  /// group and any after them stand alone.
  final List<IconButtonData> selectionActions;

  /// Removable chips under the bar, kept by the page that filters by them.
  final ValueListenable<List<ScaffoldKeyword>>? keywords;
  final bool? resizeToAvoidBottomInset;
  final VoidCallback? backAction;

  /// Draws the bar's back button; a page that is a navigation destination
  /// leaves the way out to its sidebar or tab bar and turns this off.
  final bool showBackButton;

  /// Puts the toggle of the sort mode in the bar.
  final bool canSort;
  final double? toolbarHeight;
  final bool floatingHeader;
  final BorderSide? bottomBorder;

  const Scaffold({
    super.key,
    required this.body,
    this.backgroundColor,
    this.title,
    this.titleWidget,
    this.titleMenuItems = const [],
    this.actions,
    this.backAction,
    this.showBackButton = true,
    this.isLoading = false,
    this.searchState,
    this.searchActions = const [],
    this.searchInBar = false,
    this.selectionActions = const [],
    this.primaryAction,
    this.iconActions = const [],
    this.menuItems = const [],
    this.confirmationAction,
    this.keywords,
    this.resizeToAvoidBottomInset,
    this.canSort = false,
    this.toolbarHeight,
    this.floatingHeader = true,
    this.bottomBorder,
  });

  @override
  State<Scaffold> createState() => ScaffoldState();
}

class ScaffoldState extends State<Scaffold>
    with SingleTickerProviderStateMixin {
  late final ValueNotifier<AppBarSearchState?> _appBarState;
  final ValueNotifier<bool> _loadingNotifier = ValueNotifier(false);
  final _textController = TextEditingController();
  final _searchFocusNode = FocusNode();
  late final _searchMotion = _SearchMotion(this);
  late final Animation<double> _titleUnderSearch = _searchMotion.drive(
    (frame) => frame.titleOpacity,
  );
  late final Animation<double> _actionsUnderSearch = _searchMotion.drive(
    (frame) => frame.actionsOpacity,
  );
  late final Animation<double> _searchOverBar = _searchMotion.drive(
    (frame) => frame.fieldOpacity,
  );
  late final Animation<double> _leadingUnderSearch = _searchMotion.drive(
    (frame) => frame.leadingOpacity,
  );
  late final Animation<double> _leadUnderSearch = _searchMotion.drive(
    (frame) => frame.leadOpacity,
  );
  final _searchOrigin = ValueNotifier<_SearchOrigin?>(null);
  final _searchCovered = ValueNotifier(false);
  final _searchAnimating = ValueNotifier(false);
  final _searchButtonKey = GlobalKey();
  final _searchLeadKey = GlobalKey();
  final _searchLeadingKey = GlobalKey();
  final _searchFieldKey = GlobalKey();
  final _barKey = GlobalKey();
  static const _searchSlotKey = ValueKey('scaffold-search-slot');
  static const _actionEdgeGapKey = ValueKey('scaffold-action-edge-gap');
  var _searchFillsBar = true;
  var _searchDocked = false;
  var _sorting = false;

  bool get _isSearch {
    return _appBarState.value?.query != null;
  }

  @override
  void initState() {
    super.initState();
    _appBarState = ValueNotifier(widget.searchState);
    _loadingNotifier.value = widget.isLoading;
    _searchFocusNode.addListener(_handleSearchFocusChange);
    _searchMotion.addStatusListener((status) {
      if (!status.isAnimating) {
        _searchCovered.value = _isSearch;
        _searchAnimating.value = false;
      }
    });
    HardwareKeyboard.instance.addHandler(_handleSearchShortcut);
  }

  Future<void> _updateSearchState(AppBarSearchStateBuilder builder) async {
    _appBarState.value = builder(_appBarState.value);
  }

  void _handleToSearch() {
    _searchOrigin.value = _measureSearchOrigin();
    _updateSearchState((state) => state?.withQuery(''));
    _appBarState.value?.onOpen?.call();
    _moveSearch(open: true);
  }

  Rect? _measureInBar(GlobalKey key) {
    final bar = _barKey.currentContext?.findRenderObject();
    final box = key.currentContext?.findRenderObject();
    if (box is! RenderBox || bar is! RenderBox || !box.hasSize) {
      return null;
    }
    return box.localToGlobal(Offset.zero, ancestor: bar) & box.size;
  }

  _SearchOrigin? _measureSearchOrigin() {
    final group = _measureInBar(_searchButtonKey);
    return group == null
        ? null
        : _SearchOrigin.of(
            group,
            lead: _measureInBar(_searchLeadKey),
            leading: _measureInBar(_searchLeadingKey),
          );
  }

  void _moveSearch({required bool open}) {
    _searchCovered.value = false;
    if (context.disableAnimations) {
      _searchAnimating.value = false;
      _searchMotion.jumpTo(open: open);
      _searchCovered.value = _isSearch;
      return;
    }
    _searchAnimating.value = true;
    final origin = _searchOrigin.value;
    _searchMotion.moveTo(
      open: open,
      returns: origin == null || !origin.lone
          ? _SearchReturn.group
          : !_searchFillsBar
          ? _SearchReturn.morph
          : origin.leading == null
          ? _SearchReturn.droplet
          : _SearchReturn.pinch,
    );
  }

  // A bar's field at its end folds back once left empty, as a toolbar search
  // field does on macOS; one across the bar waits for its cancel button.
  void _handleSearchFocusChange() {
    if (_searchFocusNode.hasFocus ||
        _searchFillsBar ||
        _textController.text.isNotEmpty) {
      return;
    }
    handleExitSearching();
  }

  void _toggleSorting() {
    setState(() {
      _sorting = !_sorting;
    });
  }

  bool _isSearchShortcut(KeyEvent event) {
    final keyboard = HardwareKeyboard.instance;
    final isApple =
        defaultTargetPlatform == TargetPlatform.macOS ||
        defaultTargetPlatform == TargetPlatform.iOS;
    return event.logicalKey == LogicalKeyboardKey.keyF &&
        !keyboard.isAltPressed &&
        !keyboard.isShiftPressed &&
        (isApple
            ? keyboard.isMetaPressed && !keyboard.isControlPressed
            : keyboard.isControlPressed && !keyboard.isMetaPressed);
  }

  bool _handleSearchShortcut(KeyEvent event) {
    if (event is! KeyDownEvent ||
        _appBarState.value == null ||
        _sorting ||
        !_isSearchShortcut(event) ||
        !_isFrontmost) {
      return false;
    }
    if (_isSearch || _searchDocked) {
      _searchFocusNode.requestFocus();
      _textController.selection = TextSelection(
        baseOffset: 0,
        extentOffset: _textController.text.length,
      );
    } else {
      _handleToSearch();
    }
    return true;
  }

  // Kept-alive pages and pages under another route stay mounted too.
  bool get _isFrontmost {
    if (!mounted ||
        context.getInheritedWidgetOfExactType<PageActivityScope>()?.isActive ==
            false) {
      return false;
    }
    BuildContext? current = context;
    while (current != null && current.mounted) {
      final route = ModalRoute.of(current);
      if (route == null) {
        return true;
      }
      if (!route.isCurrent) {
        return false;
      }
      current = route.navigator?.context;
    }
    return true;
  }

  @override
  void didUpdateWidget(Scaffold oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.searchState != widget.searchState) {
      final query = _appBarState.value?.query;
      _appBarState.value = widget.searchState?.withQuery(query);
      if (widget.searchState == null) {
        if (query != null) {
          _textController.text = '';
          _searchFocusNode.unfocus();
        }
        _searchMotion.jumpTo(open: false);
        _searchCovered.value = false;
        _searchAnimating.value = false;
      }
    }
    if (oldWidget.isLoading != widget.isLoading) {
      _loadingNotifier.value = widget.isLoading;
    }
    if (oldWidget.canSort && !widget.canSort) {
      _sorting = false;
    }
  }

  void _handleClearInput() {
    _textController.text = '';
    _appBarState.value?.onSearch('');
  }

  void handleExitSearching() {
    if (!_isSearch) {
      return;
    }
    final onClose = _appBarState.value?.onClose;
    final field = _measureInBar(_searchFieldKey);
    _searchOrigin.value = _searchOrigin.value?.withField(field);
    _handleClearInput();
    _searchFocusNode.unfocus();
    _updateSearchState((state) => state?.withQuery(null));
    _moveSearch(open: false);
    onClose?.call();
    // The covered bar, search button included, returns with the next frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _searchOrigin.value =
            _measureSearchOrigin()?.withField(field) ?? _searchOrigin.value;
      }
    });
  }

  KeyEventResult _handleSearchFieldKeyEvent(FocusNode node, KeyEvent event) {
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.escape &&
        _isSearch) {
      handleExitSearching();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _handleCancelDockedSearch() {
    _handleClearInput();
    _searchFocusNode.unfocus();
  }

  void _handleExitAppBarLayer() {
    handleExitSearching();
    if (_sorting) {
      _toggleSorting();
    }
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_handleSearchShortcut);
    _appBarState.dispose();
    _textController.dispose();
    _searchFocusNode.dispose();
    _searchMotion.dispose();
    _searchOrigin.dispose();
    _searchCovered.dispose();
    _searchAnimating.dispose();
    _loadingNotifier.dispose();
    super.dispose();
  }

  Widget _buildDockedSearch(AppBarSearchState searchState) {
    final colorScheme = context.colorScheme;
    final glass = LiquidGlassScope.of(context);
    const height = BottomInsetScope.dockedSearchHeight;
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final field = ElasticPress(
      child: GooPane(
        child: SearchField(
          height: height,
          controller: _textController,
          focusNode: _searchFocusNode,
          onChanged: searchState.onSearch,
        ),
      ),
    );
    final cancel = TextFieldTapRegion(
      child: TonalButtonTheme(
        size: TonalButtonSize.docked,
        child: _barButton(
          IconButtonData(
            glyph: Glyphs.close,
            tooltip: UiLocalizations.of(context).cancel,
            onPressed: _handleCancelDockedSearch,
          ),
        ),
      ),
    );
    return Padding(
      padding: const EdgeInsets.only(
        left: BottomInsetScope.dockedSearchMargin,
        right: BottomInsetScope.dockedSearchMargin,
        bottom: BottomInsetScope.dockedSearchMargin,
      ),
      // A surface of its own, so the list runs under it, not a sheet-wide band.
      child: SafeArea(
        left: false,
        top: false,
        right: false,
        child: GooSurface(
          glass: glass ? LiquidGlassStyle.pill(colorScheme) : null,
          color: SurfaceLevel.floatingOf(colorScheme).colorOf(colorScheme),
          shadows: glass ? const [] : dockShadows(colorScheme),
          child: ListenableBuilder(
            listenable: Listenable.merge([_searchFocusNode, _textController]),
            builder: (context, _) {
              final active =
                  _searchFocusNode.hasFocus || _textController.text.isNotEmpty;
              // iOS 27 offers the cancel button while its bottom field is in
              // use, drawn out of the field's end.
              return TweenAnimationBuilder<double>(
                tween: Tween(end: active ? 1 : 0),
                duration: context.motionDuration(_searchSettleDuration),
                curve: _searchCurve,
                builder: (_, t, _) {
                  final grown = math.max(t, 0.0);
                  return SizedBox(
                    height: height,
                    child: Stack(
                      children: [
                        PositionedDirectional(
                          top: 0,
                          end: 0,
                          width: height,
                          height: height,
                          child: ExcludeFocus(
                            excluding: !active,
                            child: ExcludeSemantics(
                              excluding: !active,
                              child: IgnorePointer(
                                ignoring: !active,
                                child: Transform(
                                  alignment: AlignmentDirectional.centerStart,
                                  transform: Matrix4.translationValues(
                                    (rtl ? -1 : 1) * height / 2 * (1 - t),
                                    0,
                                    0,
                                  )..scaleByDouble(grown, grown, 1, 1),
                                  child: Opacity(
                                    opacity: _shownAt(t),
                                    child: cancel,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                        PositionedDirectional(
                          top: 0,
                          bottom: 0,
                          start: 0,
                          end: (height + _searchFieldGap) * grown,
                          child: field,
                        ),
                      ],
                    ),
                  );
                },
              );
            },
          ),
        ),
      ),
    );
  }

  VoidCallback get _closeSheet =>
      SheetProvider.of(context)?.onClose ?? () => context.safeNestedPop();

  Widget _buildPopButton({
    required bool useCloseIcon,
    required VoidCallback onPressed,
  }) {
    final localizations = UiLocalizations.of(context);
    final label = useCloseIcon ? localizations.close : localizations.back;
    final glyph = useCloseIcon
        ? Glyphs.close
        : Glyphs.backFor(defaultTargetPlatform);
    return AppBarActionButton(
      data: IconButtonData(glyph: glyph, onPressed: onPressed, tooltip: label),
      icon: Semantics(label: label, child: GlyphIcon(glyph)),
    );
  }

  Widget? _buildLeading(VoidCallback? backAction, {required _SheetPop? pop}) {
    final button = _buildLeadingButton(backAction, pop: pop);
    if (button == null) {
      return null;
    }
    final hidden = _sorting;
    return Center(
      child: ExcludeFocus(
        excluding: hidden,
        child: ExcludeSemantics(
          excluding: hidden,
          child: IgnorePointer(
            ignoring: hidden,
            child: AnimatedOpacity(
              opacity: hidden ? 0 : 1,
              duration: context.motionDuration(kThemeAnimationDuration),
              child: BarItemPresence(child: ElasticPress(child: button)),
            ),
          ),
        ),
      ),
    );
  }

  Widget? _buildLeadingButton(
    VoidCallback? backAction, {
    required _SheetPop? pop,
  }) {
    if (pop != null) {
      if (pop.atFoot || pop.useCloseIcon) {
        return null;
      }
      return _buildPopButton(
        useCloseIcon: false,
        onPressed: backAction ?? () => Navigator.of(context).pop(),
      );
    }
    if (backAction != null) {
      return _buildPopButton(
        useCloseIcon: false,
        onPressed: () {
          if (!mounted) {
            return;
          }
          backAction();
        },
      );
    }
    final route = ModalRoute.of(context);
    if (route?.impliesAppBarDismissal != true) {
      return null;
    }
    return _buildPopButton(
      useCloseIcon: route is PageRoute && route.fullscreenDialog,
      onPressed: () => Navigator.maybePop(context),
    );
  }

  Widget _buildTitle({required bool compact}) {
    return BarItemPresence.title(
      child:
          widget.titleWidget ??
          (widget.titleMenuItems.isEmpty
              ? Text(widget.title!)
              : PopupAnchor(
                  placement: PopupPlacement.overAnchorStart,
                  bare: true,
                  targetBuilder: (open) => _TitleMenuButton(
                    title: widget.title!,
                    compact: compact,
                    onPressed: open,
                  ),
                  popupBuilder: (_) => PopupMenu(items: widget.titleMenuItems),
                )),
    );
  }

  List<Widget> _buildPresentedActions(
    bool hasSearch, {
    required bool barSearch,
    required IconButtonData? primaryAction,
    required _SheetForm form,
    required Animation<double> uncovered,
  }) {
    Widget wrapAction(Widget action, {Key? key, bool isLead = false}) {
      if (action is SizedBox || action is ActionEdgeGap) {
        return action;
      }
      return _presentAction(
        FadeTransition(
          opacity: uncovered,
          child: _UnderBarSearch(
            opacity: isLead ? _leadUnderSearch : _actionsUnderSearch,
            searching: barSearch && _isSearch,
            child: action,
          ),
        ),
        key: key,
        gap: false,
      );
    }

    if (_sorting) {
      return [
        for (final action in genActions([
          if (widget.canSort)
            ElasticPress(
              child: AppBarActionButton(
                data: sortModeAction(
                  context,
                  sorting: true,
                  onPressed: _toggleSorting,
                ),
              ),
            ),
        ], edge: AppBarActionEdge.container))
          wrapAction(action),
      ];
    }
    final lead = hasSearch && !form.hasDockedSearch
        ? IconButtonData(
            glyph: Glyphs.search,
            tooltip:
                _appBarState.value?.semanticLabel ??
                UiLocalizations.of(context).search,
            onPressed: _handleToSearch,
          )
        : null;
    final widgets = widget.actions ?? const <Widget>[];
    final selection = _SelectionButtons(widget.selectionActions);
    final atFoot = form.pop?.atFoot == true;
    final fold = _foldBarActions(
      hasLead: lead != null,
      primary: primaryAction,
      icons: [
        if (widget.canSort)
          sortModeAction(context, sorting: false, onPressed: _toggleSorting),
        ...widget.iconActions,
      ],
      confirmation: atFoot ? null : widget.confirmationAction,
      widgetCount: widgets.length + selection.slots,
      menuItems: widget.menuItems,
    );
    final shown = [?lead, ...fold.shown];
    final grouped = shown.length > 1 ? shown.take(_maxGroupedActions) : null;
    final closeSheet =
        form.pop != null && form.pop!.useCloseIcon && !form.pop!.atFoot
        ? ElasticPress(
            child: _buildPopButton(useCloseIcon: true, onPressed: _closeSheet),
          )
        : null;
    final tailActions = [
      ...selection.build(),
      for (final action in widgets)
        action is TonalButtonGroup || action is ElasticPress
            ? action
            : ElasticPress(child: action),
      if (fold.overflow.isNotEmpty)
        ElasticPress(child: _OverflowMenuButton(items: fold.overflow)),
      ?closeSheet,
    ];
    if (grouped == null) {
      final ungroupedShown = shown.isEmpty
          ? const <IconButtonData>[]
          : shown.where((data) => !identical(data, lead));
      final restActions = [
        for (final data in ungroupedShown) _barButton(data),
        ...tailActions,
      ];
      final searchAction = lead == null
          ? null
          : KeyedSubtree(
              key: _searchButtonKey,
              child: _SearchSwell(
                motion: _searchMotion,
                width: TonalButtonSize.bar.button,
                droplet: _searchOrigin,
                liftOf: (frame) => frame.glassLift + frame.groupSwell,
                child: _barButton(
                  lead,
                  icon: _SearchGlyph(
                    motion: _searchMotion,
                    child: GlyphIcon(lead.glyph),
                  ),
                ),
              ),
            );
      return [
        _SearchSlot(
          key: _searchSlotKey,
          visible: searchAction != null,
          gap: restActions.isEmpty ? 0 : AppBarActionEdge.container.gap,
          child: searchAction == null
              ? null
              : wrapAction(searchAction, isLead: true),
        ),
        for (var i = 0; i < restActions.length; i++) ...[
          if (i > 0)
            SizedBox(
              key: ValueKey(('scaffold-action-gap', i)),
              width: AppBarActionEdge.container.gap,
            ),
          wrapAction(restActions[i], key: ValueKey(('scaffold-action', i))),
        ],
        const ActionEdgeGap(AppBarActionEdge.container, key: _actionEdgeGapKey),
      ];
    }
    final actions = [
      TonalButtonGroup(
        children: [
          for (final data in grouped)
            identical(data, lead)
                ? _SearchLead(
                    key: _searchLeadKey,
                    motion: _searchMotion,
                    child: AppBarActionButton(
                      data: IconButtonData(
                        glyph: data.glyph,
                        isSelected: data.isSelected,
                        isLoading: data.isLoading,
                        onPressed: data.onPressed,
                        menuItems: data.menuItems,
                      ),
                      icon: data.tooltip == null
                          ? null
                          : Semantics(
                              label: data.tooltip,
                              child: GlyphIcon(data.glyph),
                            ),
                    ),
                  )
                : AppBarActionButton(data: data),
        ],
      ),
      for (final data in shown.skip(grouped.length))
        _barButton(
          data,
          icon: identical(data, lead)
              ? _SearchGlyph(
                  motion: _searchMotion,
                  child: GlyphIcon(data.glyph),
                )
              : null,
        ),
      ...tailActions,
    ];
    if (lead != null) {
      actions.first = KeyedSubtree(
        key: _searchButtonKey,
        child: _SearchSwell(
          motion: _searchMotion,
          width: grouped.length * TonalButtonSize.bar.button,
          slotWidth: TonalButtonSize.bar.button,
          liftOf: (frame) => frame.glassLift + frame.groupSwell,
          child: actions.first,
        ),
      );
    }
    return [
      for (final action in genActions(
        actions,
        edge: AppBarActionEdge.container,
      ))
        wrapAction(action, isLead: action.key == _searchButtonKey),
    ];
  }

  ({
    TonalButtonSize actionSize,
    double fieldHeight,
    double actionsWidth,
    ({List<IconButtonData> shown, List<PopupMenuItem> overflow}) fold,
    _SelectionButtons selection,
  })
  _barSearchMetrics({required bool fills, double? toolbarHeight}) {
    final selection = _SelectionButtons(widget.selectionActions);
    final fold = _foldBarActions(
      hasLead: fills,
      icons: widget.searchActions,
      widgetCount: selection.slots,
    );
    final compactHeight =
        toolbarHeight != null && toolbarHeight <= sheetToolbarHeight;
    final actionSize = compactHeight
        ? TonalButtonSize.section
        : TonalButtonSize.bar;
    final overflowCount = fold.overflow.isEmpty ? 0 : 1;
    final actionItemCount = selection.slots + fold.shown.length + overflowCount;
    final buttonCount = selection.buttons + fold.shown.length + overflowCount;
    return (
      actionSize: actionSize,
      fieldHeight: actionSize.button,
      actionsWidth:
          buttonCount * actionSize.button +
          math.max(0, actionItemCount - 1) * barButtonGap,
      fold: fold,
      selection: selection,
    );
  }

  Widget _buildBarSearch({required bool fills, double? toolbarHeight}) {
    final metrics = _barSearchMetrics(
      fills: fills,
      toolbarHeight: toolbarHeight,
    );
    final colorScheme = context.colorScheme;
    final searchState = _appBarState.value;
    final actions = [
      ...metrics.selection.build(),
      for (final data in metrics.fold.shown) _barButton(data),
      if (metrics.fold.overflow.isNotEmpty)
        ElasticPress(child: _OverflowMenuButton(items: metrics.fold.overflow)),
    ];
    return _BarSearch(
      motion: _searchMotion,
      opacity: _searchOverBar,
      origin: _searchOrigin,
      fieldKey: _searchFieldKey,
      searching: _isSearch,
      toolbarHeight: toolbarHeight,
      fieldHeight: metrics.fieldHeight,
      actionsSize: metrics.actionSize,
      actions: actions,
      actionsWidth: metrics.actionsWidth,
      cancel: fills
          ? _barButton(
              IconButtonData(
                glyph: Glyphs.close,
                tooltip: UiLocalizations.of(context).cancel,
                // Not a navigator pop: before BackLayerScope's entry lands,
                // that would pop the page itself.
                onPressed: _handleExitAppBarLayer,
              ),
            )
          : null,
      glass: LiquidGlassScope.of(context)
          ? LiquidGlassStyle.regular(colorScheme)
          : null,
      color: context.raisedSurfaceLevel.colorOf(colorScheme),
      // The field's own buttons stay off the bar's button fills and glass.
      field: ButtonTheme(
        data: ButtonTheme.of(context),
        child: Focus(
          canRequestFocus: false,
          skipTraversal: true,
          onKeyEvent: _handleSearchFieldKeyEvent,
          child: SearchField(
            key: searchState?.textFieldKey,
            autofocus: true,
            height: metrics.fieldHeight,
            controller: _textController,
            focusNode: _searchFocusNode,
            hintText: searchState?.hintText,
            trailing: searchState?.trailing,
            onChanged: (value) => _appBarState.value?.onSearch(value),
            onSubmitted: () => _appBarState.value?.onSubmitted?.call(),
          ),
        ),
      ),
    );
  }

  Widget _buildFootActions(IconButtonData confirmation) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
      child: AlertActions(
        actions: [
          TextButton(
            onPressed: _closeSheet,
            child: Text(UiLocalizations.of(context).cancel),
          ),
          TextButton(
            onPressed: confirmation.isLoading ? null : confirmation.onPressed,
            child: confirmation.isLoading
                ? ActivityIndicator(size: TonalButtonSize.bar.icon)
                : Text(confirmation.tooltip!),
          ),
        ],
      ),
    );
  }

  Widget _buildAppBarWrap(
    Widget appBar, {
    required bool barSearch,
    double? toolbarHeight,
  }) {
    final compactHeight =
        toolbarHeight != null && toolbarHeight <= sheetToolbarHeight;
    return TonalButtonTheme(
      size: compactHeight ? TonalButtonSize.section : TonalButtonSize.bar,
      glass: LiquidGlassScope.of(context),
      child: Stack(
        key: _barKey,
        fit: StackFit.passthrough,
        children: [
          appBar,
          if (barSearch)
            Positioned.fill(
              child: _buildBarSearch(
                fills: _searchFillsBar,
                toolbarHeight: toolbarHeight,
              ),
            ),
          if (_isSearch || _sorting)
            BackLayerScope(
              onBack: _handleExitAppBarLayer,
              child: const SizedBox.shrink(),
            ),
        ],
      ),
    );
  }

  PreferredSizeWidget _buildAppBar(VoidCallback? backAction, _SheetForm form) {
    final isCompact = form.isCompact;
    final isMobileView = ViewScope.isMobileOf(context);
    final pushed =
        form.pop == null &&
        isMobileView &&
        ModalRoute.of(context)?.impliesAppBarDismissal == true;
    final compactTitle = isCompact || pushed;
    final effectiveToolbarHeight =
        widget.toolbarHeight ?? (isCompact ? sheetToolbarHeight : null);
    final titleEndInset = appBarActionInset(
      context,
      isCompactBar(context, isMobileView),
    );
    // Under a sheet the bar drops its actions, so none reads as the sheet's.
    final uncovered = ReverseAnimation(sheetCoverOf(context));
    final listenable = Listenable.merge([
      _appBarState,
      _searchCovered,
      _searchAnimating,
    ]);
    Widget buildBar(BuildContext context) {
      final searchState = _appBarState.value;
      final leading = widget.showBackButton || form.pop != null
          ? _buildLeading(backAction, pop: form.pop)
          : null;
      final barSearch = searchState != null && !form.hasDockedSearch;
      final covered = barSearch && _searchCovered.value;
      final searchActive =
          barSearch &&
          (_isSearch || _searchCovered.value || _searchAnimating.value);
      final hidesBar = covered && _searchFillsBar;
      // 保持 _UnderBarSearch 包装恒定，避免 searchState 显隐导致标题与右侧操作控件卸载重建。
      Widget underSearch(Widget child, Animation<double> opacity) =>
          _UnderBarSearch(
            opacity: opacity,
            searching: barSearch && _isSearch,
            child: child,
          );
      Widget buildScaffoldBar({double? searchTitleMaxWidth}) {
        final hidesTitleForSearch =
            barSearch &&
            !_searchFillsBar &&
            searchTitleMaxWidth != null &&
            searchTitleMaxWidth < _minSearchTitleWidth;
        final hidesTitle = hidesBar || (covered && hidesTitleForSearch);
        final fadesTitle = _searchFillsBar || hidesTitleForSearch;
        final searchLeading = barSearch && _searchFillsBar && leading != null
            ? KeyedSubtree(
                key: _searchLeadingKey,
                child: _SearchSwell(
                  motion: _searchMotion,
                  width: TonalButtonSize.bar.button,
                  liftOf: (frame) => frame.glassLift,
                  child: leading,
                ),
              )
            : leading;
        Widget? titleContent;
        if (!hidesTitle) {
          final rawTitle = leading == null || isCompact
              ? _buildTitle(compact: compactTitle)
              : Padding(
                  padding: EdgeInsetsDirectional.only(end: titleEndInset),
                  child: _buildTitle(compact: compactTitle),
                );
          final constrained = _searchFillsBar
              ? rawTitle
              : ConstrainedBox(
                  constraints:
                      !fadesTitle && searchActive && searchTitleMaxWidth != null
                      ? BoxConstraints(maxWidth: searchTitleMaxWidth)
                      : const BoxConstraints(),
                  child: rawTitle,
                );
          titleContent = underSearch(constrained, _titleUnderSearch);
        }
        final appBar = AppBar(
          clipBehavior: Clip.none,
          toolbarHeight: effectiveToolbarHeight,
          centerTitle: isCompact,
          titleTextStyle: compactTitle
              ? AppTextStyle.headline.of(context)
              : AppTextStyle.pageTitle.of(context),
          leading: hidesBar
              ? null
              : _searchFillsBar && searchLeading != null
              ? underSearch(searchLeading, _leadingUnderSearch)
              : searchLeading,
          // The leading slot already trails its button by a margin.
          titleSpacing: leading == null ? null : 0,
          title: titleContent,
          actions: [
            if (!covered)
              ..._buildPresentedActions(
                searchState != null,
                barSearch: barSearch,
                primaryAction: widget.primaryAction,
                form: form,
                uncovered: uncovered,
              ),
          ],
        );
        return _buildAppBarWrap(
          appBar,
          barSearch: barSearch,
          toolbarHeight: effectiveToolbarHeight,
        );
      }

      if (!_searchFillsBar) {
        return LayoutBuilder(
          builder: (context, constraints) {
            if (!barSearch) {
              return buildScaffoldBar();
            }
            final metrics = _barSearchMetrics(
              fills: false,
              toolbarHeight: effectiveToolbarHeight,
            );
            final barHeight = effectiveToolbarHeight ?? pageToolbarHeight;
            final inset = appBarActionInset(context, false);
            final padding = MediaQuery.paddingOf(context);
            final rtl = Directionality.of(context) == TextDirection.rtl;
            final paddingStart = rtl ? padding.right : padding.left;
            final paddingEnd = rtl ? padding.left : padding.right;
            final titleStartInToolbar = leading == null
                ? NavigationToolbar.kMiddleSpacing
                : appBarLeadingWidth(
                    context,
                    isCompactBar(context, isMobileView),
                  );
            final searchLayout = _computeBarSearchLayout(
              barWidth: constraints.maxWidth,
              barHeight: barHeight,
              containerHeight: barHeight,
              paddingStart: paddingStart,
              paddingEnd: paddingEnd,
              inset: inset,
              height: metrics.fieldHeight,
              actionsWidth: metrics.actionsWidth,
              fills: false,
            );
            final searchStartInToolbar =
                searchLayout.actionsStart - paddingStart;
            final remainingTitleWidth = math.max(
              0.0,
              searchStartInToolbar -
                  NavigationToolbar.kMiddleSpacing -
                  titleStartInToolbar,
            );
            return buildScaffoldBar(searchTitleMaxWidth: remainingTitleWidth);
          },
        );
      }
      return buildScaffoldBar();
    }

    if (!widget.floatingHeader && !isCompact) {
      return _FixedHeaderBar(
        height: effectiveToolbarHeight ?? pageToolbarHeight,
        backgroundColor: widget.backgroundColor,
        bottomBorder: widget.bottomBorder,
        listenable: listenable,
        builder: buildBar,
      );
    }

    return ScaffoldBar(
      isCompact: isCompact,
      backgroundColor: widget.backgroundColor,
      loading: _loadingNotifier,
      listenable: listenable,
      builder: buildBar,
    );
  }

  @override
  Widget build(BuildContext context) {
    assert(widget.title != null || widget.titleWidget != null);
    final backAction = widget.backAction;
    final form = _SheetForm.of(
      context,
      searchState: widget.searchState,
      searchInBar: widget.searchInBar,
      hasConfirmationAction: widget.confirmationAction != null,
    );
    _searchFillsBar = isCompactBar(context, ViewScope.isMobileOf(context));
    _searchDocked = form.hasDockedSearch;
    final keywords = widget.keywords;
    final docked = form.dockedSearch;
    return PrismScaffold(
      bar: _buildAppBar(backAction, form),
      body: SortModeScope(sorting: _sorting, child: widget.body),
      headerListenable: keywords,
      headerBuilder: keywords == null
          ? null
          : (_) => keywords.value.isEmpty
                ? null
                : Padding(
                    padding: const EdgeInsets.only(top: 4, bottom: 16),
                    child: _KeywordStrip(keywords: keywords.value),
                  ),
      foot: docked == null ? null : _buildDockedSearch(docked),
      footHidden: _sorting,
      footInset: BottomInsetScope.dockedSearchInset,
      footActions: form.pop?.atFoot == true
          ? _buildFootActions(widget.confirmationAction!)
          : null,
      backgroundColor: widget.backgroundColor,
      resizeToAvoidBottomInset: widget.resizeToAvoidBottomInset,
    );
  }
}

class _SearchSlot extends StatefulWidget {
  const _SearchSlot({
    super.key,
    required this.visible,
    required this.gap,
    required this.child,
  });

  final bool visible;
  final double gap;
  final Widget? child;

  @override
  State<_SearchSlot> createState() => _SearchSlotState();
}

class _SearchSlotState extends State<_SearchSlot>
    with SingleTickerProviderStateMixin {
  static const _duration = Duration(milliseconds: 250);

  late final _controller = AnimationController(
    vsync: this,
    duration: _duration,
    value: widget.visible ? 1 : 0,
  )..addStatusListener(_handleStatus);
  late final _progress = CurvedAnimation(
    parent: _controller,
    curve: Curves.easeOutCubic,
    reverseCurve: Curves.easeOutCubic,
  );
  Widget? _lastChild;

  @override
  void initState() {
    super.initState();
    _lastChild = widget.child;
  }

  @override
  void didUpdateWidget(_SearchSlot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.child != null) {
      _lastChild = widget.child;
    }
    if (oldWidget.visible == widget.visible) {
      return;
    }
    if (context.disableAnimations) {
      _controller.value = widget.visible ? 1 : 0;
      if (!widget.visible) {
        _lastChild = null;
      }
    } else if (widget.visible) {
      _controller.forward();
    } else {
      _controller.reverse();
    }
  }

  void _handleStatus(AnimationStatus status) {
    if (status == AnimationStatus.dismissed &&
        !widget.visible &&
        _lastChild != null &&
        mounted) {
      setState(() => _lastChild = null);
    }
  }

  @override
  void dispose() {
    _progress.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final content = widget.child ?? _lastChild;
    if (content == null) {
      return const SizedBox.shrink();
    }
    return AnimatedBuilder(
      animation: _progress,
      child: ExcludeFocus(
        excluding: !widget.visible,
        child: ExcludeSemantics(
          excluding: !widget.visible,
          child: IgnorePointer(
            ignoring: !widget.visible,
            child: Padding(
              padding: EdgeInsetsDirectional.only(end: widget.gap),
              child: content,
            ),
          ),
        ),
      ),
      builder: (_, child) {
        final t = _progress.value.clamp(0.0, 1.0);
        if (t == 0 && !widget.visible) {
          return const SizedBox.shrink();
        }
        return Align(
          alignment: AlignmentDirectional.centerEnd,
          widthFactor: t,
          child: LiquidGlassFade(
            opacity: _progress,
            child: Transform.scale(
              scale: t,
              alignment: AlignmentDirectional.centerEnd,
              child: child,
            ),
          ),
        );
      },
    );
  }
}

class _FixedHeaderBar extends StatelessWidget implements PreferredSizeWidget {
  const _FixedHeaderBar({
    required this.height,
    required this.listenable,
    required this.builder,
    this.backgroundColor,
    this.bottomBorder,
  });

  final double height;
  final Listenable listenable;
  final WidgetBuilder builder;
  final Color? backgroundColor;
  final BorderSide? bottomBorder;

  @override
  Size get preferredSize => Size.fromHeight(height);

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color:
            backgroundColor ?? SurfaceLevel.page.colorOf(context.colorScheme),
        border: bottomBorder == null ? null : Border(bottom: bottomBorder!),
      ),
      child: SafeArea(
        bottom: false,
        left: false,
        child: ListenableBuilder(
          listenable: listenable,
          builder: (context, _) => builder(context),
        ),
      ),
    );
  }
}
