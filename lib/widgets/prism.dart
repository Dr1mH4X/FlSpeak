import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart'
    show SynchronousFuture, TargetPlatform, defaultTargetPlatform;
import 'package:flutter/rendering.dart' show PipelineOwner, RenderProxyBox;
import 'package:flutter/services.dart' show LengthLimitingTextInputFormatter;
import 'package:material_ui/material_ui.dart'
    as material
    show InputBorder, OutlineInputBorder;
import 'package:material_ui/material_ui.dart'
    hide
        AlertDialog,
        ButtonStyle,
        Card,
        Divider,
        FilledButton,
        IconButton,
        InputBorder,
        InputDecoration,
        InputDecorationTheme,
        InputDecorationThemeData,
        NavigationBar,
        NavigationDestination,
        OutlinedButton,
        SelectableText,
        SelectionArea,
        Slider,
        Switch,
        TextButton,
        TextField,
        TextFormField;
import 'package:prism_ui/icons/icons.dart' show Glyph, GlyphIcon, Glyphs;
import 'package:prism_ui/prism_ui.dart' as prism;

import '../core/preferences.dart';
import '../l10n/app_localizations.dart';
import '../theme/app_theme.dart';
import 'monogram.dart' show UnreadDotBadge;

export 'package:prism_ui/prism_ui.dart'
    show
        ActivityIndicator,
        AlertDialog,
        AnchoredPopupRoute,
        AnimatedVisibility,
        AppBarActionButton,
        AppBarClearance,
        AppCorner,
        AppRadius,
        AppShape,
        AppTextStyle,
        BannerHost,
        BannerHostState,
        BannerLevel,
        BarItemGlyph,
        BarItemPresence,
        BuildContextExtension,
        ButtonStyle,
        Card,
        CardPageRoute,
        CardSurface,
        Checkbox,
        Chip,
        ColorExtension,
        ColorSchemeExtension,
        ColorStyle,
        ContextMenuRegion,
        Divider,
        ElasticButton,
        ElasticHover,
        ElasticPress,
        ElevatedSurfaceExt,
        ElevatedSurfaceTheme,
        ExtendProps,
        FilledInputTheme,
        FloatingBarScope,
        FloatingHeader,
        FloatingHeaderBody,
        FocusRing,
        FormSheetRoute,
        GooPane,
        GooSurface,
        IconButtonData,
        Illustration,
        InputBorder,
        InputDecoration,
        InputDecorationTheme,
        InputDecorationThemeData,
        ItemPosition,
        ItemPositionProvider,
        LinearProgressIndicator,
        LiquidGlass,
        LiquidGlassGlow,
        LiquidGlassGroup,
        LiquidGlassHost,
        LiquidGlassQuality,
        LiquidGlassRim,
        LiquidGlassScope,
        LiquidGlassStyle,
        ListController,
        ListFooter,
        ListHeader,
        ListRow,
        ListRowAlignment,
        ListSectionGap,
        Measure,
        MeasureScope,
        MemoBuilder,
        NavigationBar,
        NavigationDestination,
        NavigationDock,
        NavigationDockDestination,
        NoInputBorder,
        NullStatus,
        NullStatusSwitcher,
        OpenContainer,
        OpenContainerTransition,
        PopupAnchor,
        PopupMenu,
        PopupMenuItem,
        PopupMenuSection,
        PopupOpen,
        PopupPlacement,
        PopupValueText,
        PressLook,
        PressSurface,
        PrismListView,
        PrismScaffold,
        ScaffoldBar,
        ScaffoldSurface,
        SectionColumn,
        SelectableText,
        SelectionArea,
        SelectionBadge,
        SelectionCheck,
        SheetProps,
        SheetProvider,
        SheetType,
        Slider,
        SliderShape,
        SliverPrismList,
        SpringCurve,
        Surface,
        SurfaceLevel,
        SurfaceScope,
        Switch,
        TapTargetSize,
        TextField,
        TextFormField,
        TextSelectionMenu,
        ThemeCrossFade,
        TonalButtonGroup,
        TonalButtonSize,
        TonalButtonTheme,
        TonalChip,
        UiLocalizations,
        ViewScope,
        WidthBuilder,
        dockShadows,
        dropletSpring,
        fadeTabCurve,
        fadeTabDuration,
        focusRingSide,
        formSheetShape,
        generateGroup,
        infoSectionContentGap,
        infoSectionSpacing,
        isRouteMoving,
        listBadgeTitleGap,
        listHeaderGap,
        listHeaderPaddingOf,
        listRowMinHeight,
        listRowVerticalPadding,
        menuShadows,
        pageToolbarHeight,
        riseAndFall,
        seededColorScheme,
        sheetAppBarHeight,
        sheetNavigatorOf,
        sheetScrollController,
        sheetToolbarHeight,
        showExtend,
        showFloatingDialog,
        showSheet,
        snapSheetDetents;

export 'package:prism_ui/hct/hct.dart' show Hct;

export 'package:prism_ui/icons/icons.dart'
    show
        AnimatedGlyph,
        Glyph,
        GlyphArc,
        GlyphBox,
        GlyphCircle,
        GlyphIcon,
        GlyphLink,
        GlyphOval,
        GlyphPath,
        GlyphPolyline,
        GlyphRole,
        GlyphShape,
        GlyphVertex,
        Glyphs;

export 'app_glyphs.dart' show AppGlyphs;

typedef PrismTheme = prism.Theme;
typedef PrismThemeData = prism.ThemeData;
typedef PrismColorScheme = prism.ColorScheme;
typedef PrismButtonTheme = prism.ButtonTheme;
typedef PrismButtonThemeData = prism.ButtonThemeData;

/// 将 `AppLocalizations` 映射到 `prism_ui` 内置组件所需的文案。
class PrismUiLocalizationsDelegate
    extends LocalizationsDelegate<prism.UiLocalizations> {
  const PrismUiLocalizationsDelegate();

  @override
  bool isSupported(Locale locale) => true;

  @override
  Future<prism.UiLocalizations> load(Locale locale) {
    final app = lookupAppLocalizations(
      locale.languageCode == 'zh' ? const Locale('zh') : const Locale('en'),
    );
    return SynchronousFuture<_AppPrismUiLocalizations>(
      _AppPrismUiLocalizations(app: app, isZh: locale.languageCode == 'zh'),
    );
  }

  @override
  bool shouldReload(PrismUiLocalizationsDelegate old) => false;
}

class _AppPrismUiLocalizations extends prism.UiLocalizations {
  _AppPrismUiLocalizations({required this.app, required this.isZh});

  final AppLocalizations app;
  final bool isZh;

  @override
  String get back => isZh ? '返回' : 'Back';

  @override
  String get cancel => app.commonCancel;

  @override
  String get clearSearch => isZh ? '清空搜索' : 'Clear search';

  @override
  String get close => app.commonClose;

  @override
  String get copy => app.commonCopy;

  @override
  String get cut => isZh ? '剪切' : 'Cut';

  @override
  String get dialog => isZh ? '对话框' : 'Dialog';

  @override
  String get hidePassword => isZh ? '隐藏密码' : 'Hide password';

  @override
  String get more => isZh ? '更多' : 'More';

  @override
  String get noSearchResults => isZh ? '无搜索结果' : 'No search results';

  @override
  String get paste => isZh ? '粘贴' : 'Paste';

  @override
  String get reset => isZh ? '重置' : 'Reset';

  @override
  String get select => isZh ? '选择' : 'Select';

  @override
  String get search => isZh ? '搜索' : 'Search';

  @override
  String get selectAll => isZh ? '全选' : 'Select all';

  @override
  String get showLess => isZh ? '收起' : 'Show less';

  @override
  String get showMore => isZh ? '展开' : 'Show more';

  @override
  String get showPassword => isZh ? '显示密码' : 'Show password';

  @override
  String get sort => isZh ? '排序' : 'Sort';

  @override
  String get submit => app.commonDone;
}

/// 在 `MaterialApp` 子树内部挂载 `prism_ui` 所需的主题、文本度量、玻璃容器与表面上下文。
class PrismRootScope extends StatelessWidget {
  const PrismRootScope({
    super.key,
    required this.brightness,
    this.platform,
    this.primaryColor = defaultPrimaryColor,
    this.colorStyle = AppColorStyle.vivid,
    this.pureBlack = false,
    this.fontFamily,
    this.textScale,
    this.liquidGlass,
    this.crossFadeTheme = true,
    required this.child,
  });

  final Brightness brightness;
  final TargetPlatform? platform;
  final int primaryColor;
  final AppColorStyle colorStyle;
  final bool pureBlack;
  final String? fontFamily;
  final double? textScale;
  final prism.LiquidGlassQuality? liquidGlass;
  final bool crossFadeTheme;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final baseMediaQuery = MediaQuery.of(context);
    final customScale = textScale?.clamp(minTextScale, maxTextScale).toDouble();
    final effectiveTextScaler = customScale != null
        ? TextScaler.linear(customScale)
        : baseMediaQuery.textScaler;
    final textFactor = customScale ?? effectiveTextScaler.scale(1.0);
    final effectivePlatform = platform ?? defaultTargetPlatform;
    final prismTheme = buildPrismTheme(
      brightness,
      platform: effectivePlatform,
      primaryColor: primaryColor,
      colorStyle: colorStyle,
      pureBlack: pureBlack,
      fontFamily: fontFamily,
    );

    final size = baseMediaQuery.size;
    final prismScheme = prismTheme.colorScheme;
    const inputShape = prism.AppShape.input;
    final idleInputBorder = inputShape.copyWith(borderSide: BorderSide.none);
    Widget content = prism.InputDecorationTheme(
      data: prism.InputDecorationThemeData(
        filled: true,
        fillColor: inputFieldFillColor(prismScheme),
        hoverColor: prismScheme.onSurface.withValues(alpha: 0.04),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 16,
          vertical: 16,
        ),
        border: idleInputBorder,
        enabledBorder: idleInputBorder,
        disabledBorder: idleInputBorder,
        focusedBorder: inputShape.copyWith(
          borderSide: BorderSide(color: prismScheme.primary, width: 2),
        ),
        errorBorder: inputShape.copyWith(
          borderSide: BorderSide(color: prismScheme.error, width: 1.5),
        ),
        focusedErrorBorder: inputShape.copyWith(
          borderSide: BorderSide(color: prismScheme.error, width: 2),
        ),
      ),
      child: prism.SurfaceScope(level: prism.SurfaceLevel.page, child: child),
    );
    if (context.getInheritedWidgetOfExactType<prism.ViewScope>() == null) {
      content = prism.ViewScope(
        size: size,
        isMobile: size.width < Breakpoints.compact,
        child: content,
      );
    }

    final glassContent = prism.LiquidGlassScope(
      enabled: liquidGlass != null,
      quality: liquidGlass ?? prism.LiquidGlassQuality.standard,
      child: prism.LiquidGlassHost(
        enabled: liquidGlass != null,
        child: content,
      ),
    );

    Widget scopeTree = Builder(
      builder: (scopeContext) => prism.MeasureScope(
        measure: prism.Measure.of(scopeContext, textFactor),
        child: glassContent,
      ),
    );
    if (customScale != null) {
      scopeTree = MediaQuery(
        data: baseMediaQuery.copyWith(textScaler: effectiveTextScaler),
        child: scopeTree,
      );
    }

    if (crossFadeTheme) {
      scopeTree = prism.ThemeCrossFade(child: scopeTree);
    }

    return prism.Theme(
      data: prismTheme,
      child: IconTheme(data: prismTheme.iconTheme, child: scopeTree),
    );
  }
}

prism.LiquidGlassStyle glassPillStyleOf(BuildContext context) =>
    prism.LiquidGlassStyle.pill(prism.Theme.of(context).colorScheme);

prism.LiquidGlassStyle glassRegularStyleOf(BuildContext context) =>
    prism.LiquidGlassStyle.regular(prism.Theme.of(context).colorScheme);

prism.LiquidGlassStyle glassMenuStyleOf(BuildContext context) =>
    prism.LiquidGlassStyle.menu(prism.Theme.of(context).colorScheme);

prism.LiquidGlassRim glassMenuRimOf(BuildContext context) =>
    prism.LiquidGlassRim.menu(prism.Theme.of(context).colorScheme);

List<BoxShadow> dockShadowsOf(BuildContext context) =>
    prism.dockShadows(prism.Theme.of(context).colorScheme);

List<BoxShadow> menuShadowsOf(BuildContext context) =>
    prism.menuShadows(prism.Theme.of(context).colorScheme);

/// 无边框超椭圆表面卡片：按上下文表面层级自动步进底色并向下传递作用域。
class SurfaceCard extends StatelessWidget {
  const SurfaceCard({
    super.key,
    required this.child,
    this.shape,
    this.color,
    this.clip = false,
  });

  final Widget child;
  final OutlinedBorder? shape;
  final Color? color;
  final bool clip;

  @override
  Widget build(BuildContext context) {
    final level = prism.SurfaceScope.of(context).next;
    final resolvedShape = shape ?? prism.AppShape.xl;
    final fill = color ?? level.colorOf(prism.Theme.of(context).colorScheme);
    final Widget body = prism.SurfaceScope(level: level, child: child);
    return DecoratedBox(
      decoration: ShapeDecoration(color: fill, shape: resolvedShape),
      child: clip
          ? ClipRSuperellipse(
              borderRadius: switch (resolvedShape) {
                RoundedSuperellipseBorder(:final borderRadius) => borderRadius,
                RoundedRectangleBorder(:final borderRadius) => borderRadius,
                _ => prism.AppRadius.xl,
              },
              child: body,
            )
          : body,
    );
  }
}

/// 在浮层（对话框、弹出菜单等）同时将 `prism_ui` 与 Material 暗色表面层级上提一档。
class ElevatedSurfaceTheme extends StatelessWidget {
  const ElevatedSurfaceTheme({super.key, required this.child});

  final Widget child;

  static bool isIn(BuildContext context) =>
      context.getInheritedWidgetOfExactType<_ElevatedMaterialScope>() != null;

  @override
  Widget build(BuildContext context) {
    final alreadyIn = isIn(context);
    final materialTheme = Theme.of(context);
    final prismChild = prism.ElevatedSurfaceTheme(child: child);
    final Widget scoped = _ElevatedMaterialScope(child: prismChild);
    if (alreadyIn || materialTheme.brightness != Brightness.dark) {
      return scoped;
    }
    return Theme(
      data: materialTheme.copyWith(
        colorScheme: elevatedColorScheme(materialTheme.colorScheme),
      ),
      child: scoped,
    );
  }
}

class _ElevatedMaterialScope extends InheritedWidget {
  const _ElevatedMaterialScope({required super.child});

  @override
  bool updateShouldNotify(_ElevatedMaterialScope oldWidget) => false;
}

/// 基于 `prism_ui` `PressSurface` 的通用列表行/卡片交互区域。
class AnimatedInkWell extends StatelessWidget {
  const AnimatedInkWell({
    required this.child,
    this.onTap,
    this.onLongPress,
    this.borderRadius,
    this.customBorder,
    this.inkColor,
    this.statesController,
    this.selected = false,
    super.key,
  });

  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final BorderRadius? borderRadius;
  final ShapeBorder? customBorder;
  final Color? inkColor;
  final WidgetStatesController? statesController;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final OutlinedBorder shape = switch (customBorder) {
      final OutlinedBorder border => border,
      _ =>
        borderRadius != null
            ? prism.AppShape.of(borderRadius!)
            : prism.AppShape.none,
    };

    Widget body = child;
    if (onLongPress != null) {
      body = GestureDetector(
        behavior: HitTestBehavior.translucent,
        onLongPress: onLongPress,
        child: body,
      );
    }

    return prism.PressSurface(
      fill: Colors.transparent,
      shape: shape,
      look: prism.PressLook.tint,
      inkColor: inkColor,
      statesController: statesController,
      selected: selected,
      onPressed: onTap,
      childFills: true,
      child: body,
    );
  }
}

/// 防止上游 `prism_ui` `SheetDragHandle` 在 `CrossAxisAlignment.stretch` 等紧约束列中被横拉成通栏横条。
class SheetDragHandle extends StatelessWidget {
  const SheetDragHandle({super.key});

  static const double height = prism.SheetDragHandle.height;

  @override
  Widget build(BuildContext context) {
    return const Center(
      widthFactor: 1,
      heightFactor: 1,
      child: prism.SheetDragHandle(),
    );
  }
}

/// 补齐上游 `prism_ui` `SnapSheetRoute` 缺失的路由语义边界与入场动画语义变换同步。
class SnapSheetRoute<T> extends prism.SnapSheetRoute<T> {
  SnapSheetRoute({
    required super.builder,
    required super.sheetBarrierColor,
    required super.barrierLabel,
    super.detents = prism.snapSheetDetents,
    super.fitsContent = false,
  });

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    return Semantics(
      scopesRoute: true,
      explicitChildNodes: true,
      child: _SheetSemanticsSync(
        animation: animation,
        secondaryAnimation: secondaryAnimation,
        child: super.buildPage(context, animation, secondaryAnimation),
      ),
    );
  }
}

class _SheetSemanticsSync extends SingleChildRenderObjectWidget {
  const _SheetSemanticsSync({
    required this.animation,
    required this.secondaryAnimation,
    required super.child,
  });

  final Animation<double> animation;
  final Animation<double> secondaryAnimation;

  @override
  _RenderSheetSemanticsSync createRenderObject(BuildContext context) =>
      _RenderSheetSemanticsSync(animation, secondaryAnimation);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderSheetSemanticsSync renderObject,
  ) {
    renderObject
      ..animation = animation
      ..secondaryAnimation = secondaryAnimation;
  }
}

class _RenderSheetSemanticsSync extends RenderProxyBox {
  _RenderSheetSemanticsSync(this._animation, this._secondaryAnimation);

  Animation<double> _animation;
  Animation<double> _secondaryAnimation;
  double _lastAnimationValue = -1;
  double _lastSecondaryValue = -1;

  set animation(Animation<double> value) {
    if (identical(value, _animation)) return;
    if (attached) {
      _animation
        ..removeListener(_handleAnimation)
        ..removeStatusListener(_handleStatus);
      value
        ..addListener(_handleAnimation)
        ..addStatusListener(_handleStatus);
    }
    _animation = value;
    _markViewportSemantics();
  }

  set secondaryAnimation(Animation<double> value) {
    if (identical(value, _secondaryAnimation)) return;
    if (attached) {
      _secondaryAnimation
        ..removeListener(_handleSecondary)
        ..removeStatusListener(_handleStatus);
      value
        ..addListener(_handleSecondary)
        ..addStatusListener(_handleStatus);
    }
    _secondaryAnimation = value;
    _markViewportSemantics();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _animation
      ..addListener(_handleAnimation)
      ..addStatusListener(_handleStatus);
    _secondaryAnimation
      ..addListener(_handleSecondary)
      ..addStatusListener(_handleStatus);
  }

  @override
  void detach() {
    _animation
      ..removeListener(_handleAnimation)
      ..removeStatusListener(_handleStatus);
    _secondaryAnimation
      ..removeListener(_handleSecondary)
      ..removeStatusListener(_handleStatus);
    super.detach();
  }

  void _handleAnimation() {
    final v = _animation.value;
    if ((v - _lastAnimationValue).abs() >= 0.05 || v == 1.0 || v == 0.0) {
      _lastAnimationValue = v;
      _markViewportSemantics();
    }
  }

  void _handleSecondary() {
    final v = _secondaryAnimation.value;
    if ((v - _lastSecondaryValue).abs() >= 0.05 || v == 1.0 || v == 0.0) {
      _lastSecondaryValue = v;
      _markViewportSemantics();
    }
  }

  void _handleStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed ||
        status == AnimationStatus.dismissed) {
      _markViewportSemantics();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _markViewportSemantics();
      });
    }
  }

  void _markViewportSemantics() {
    if (!attached || owner?.semanticsOwner == null) return;
    void markDepth(RenderObject node, int depth) {
      node.markNeedsSemanticsUpdate();
      if (depth <= 0) return;
      node.visitChildren((child) => markDepth(child, depth - 1));
    }

    markDepth(this, 6);
  }
}

BorderRadius _groupedRowRadiusOf(prism.ItemPosition? position) {
  final isStart =
      position == prism.ItemPosition.start ||
      position == prism.ItemPosition.startAndEnd;
  final isEnd =
      position == prism.ItemPosition.end ||
      position == prism.ItemPosition.startAndEnd;
  return prism.AppRadius.vertical(
    top: isStart ? prism.AppCorner.listGroup : prism.AppCorner.none,
    bottom: isEnd ? prism.AppCorner.listGroup : prism.AppCorner.none,
  );
}

/// 分组列表行：
/// - `onPressed == null && !invalid` 时渲染静态表面容器，避免 `RenderCardSurface`
///   将整行标为禁用按钮而在 macOS 无障碍树中吞掉内部的滑块与按钮；
/// - `radio == true` 时暴露互斥单选语义，使选中态在读屏与 macOS AX 中可读。
class DecorationListItem extends StatelessWidget {
  const DecorationListItem({
    super.key,
    this.contentPadding,
    required this.title,
    this.leading,
    this.trailing,
    this.subtitle,
    this.isSelected,
    this.onPressed,
    this.horizontalTitleGap,
    this.minVerticalPadding,
    this.invalid = false,
    this.radio = false,
    this.semanticLabel,
    this.semanticHint,
  });

  final Widget title;
  final Widget? subtitle;
  final Widget? leading;
  final Widget? trailing;
  final bool? isSelected;
  final double? horizontalTitleGap;
  final EdgeInsetsGeometry? contentPadding;
  final VoidCallback? onPressed;
  final double? minVerticalPadding;
  final bool invalid;
  final bool radio;
  final String? semanticLabel;
  final String? semanticHint;

  Widget _wrapRadioSemantics(Widget child) {
    final label = semanticLabel ?? _extractSemanticLabel(title);
    if (label == null || label.isEmpty) {
      return child;
    }
    if (onPressed != null) {
      return Semantics(
        container: true,
        inMutuallyExclusiveGroup: true,
        checked: isSelected == true,
        selected: isSelected == true,
        enabled: true,
        label: label,
        hint: semanticHint,
        onTap: onPressed,
        child: ExcludeSemantics(child: child),
      );
    }
    final useReadOnly = defaultTargetPlatform == TargetPlatform.macOS;
    return Semantics(
      container: true,
      inMutuallyExclusiveGroup: true,
      checked: isSelected == true,
      selected: isSelected == true,
      enabled: useReadOnly ? null : false,
      readOnly: useReadOnly ? true : null,
      label: label,
      hint: semanticHint,
      child: ExcludeSemantics(child: child),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (onPressed == null && !invalid) {
      final position = prism.ItemPositionProvider.of(context)?.position;
      final isEnd =
          position == prism.ItemPosition.end ||
          position == prism.ItemPosition.startAndEnd;
      final prismScheme = prism.Theme.of(context).colorScheme;
      final level = prism.SurfaceScope.of(context).next;
      final fill = level.colorOf(prismScheme);
      final shape = prism.AppShape.of(_groupedRowRadiusOf(position));
      final insets = prism.ListInsets.of(context);
      final effectivePadding =
          contentPadding ??
          EdgeInsetsDirectional.only(
            start: insets.leading,
            end: trailing == null ? insets.leading : insets.trailing,
          );
      final resolvedPadding = effectivePadding.resolve(
        Directionality.of(context),
      );
      final leadingIndent = leading == null
          ? resolvedPadding.left
          : resolvedPadding.left + 24 + (horizontalTitleGap ?? 16);
      final minHeight = math.max(
        prism.MeasureScope.of(context)
            .listRowHeight(prism.ListTextScope.of(context)),
        prism.Card.tapTargetOf(context).height,
      );
      final row = DecoratedBox(
        decoration: ShapeDecoration(color: fill, shape: shape),
        child: prism.SurfaceScope(
          level: level,
          child: prism.ListRow(
            leading: leading,
            padding: effectivePadding,
            title: title,
            subtitle: subtitle,
            minVerticalPadding: minVerticalPadding,
            minHeight: minHeight,
            horizontalTitleGap: horizontalTitleGap,
            trailing: trailing,
          ),
        ),
      );
      final painted = isEnd
          ? row
          : CustomPaint(
              foregroundPainter: _StaticRowSeparatorPainter(
                color: prism.Divider.colorOf(context),
                startIndent: leadingIndent,
                endIndent: insets.leading,
                textDirection: Directionality.of(context),
                devicePixelRatio: MediaQuery.devicePixelRatioOf(context),
              ),
              child: row,
            );
      return radio ? _wrapRadioSemantics(painted) : painted;
    }

    final item = prism.DecorationListItem(
      contentPadding: contentPadding,
      title: title,
      leading: leading,
      trailing: trailing,
      subtitle: subtitle,
      isSelected: isSelected,
      onPressed: onPressed,
      horizontalTitleGap: horizontalTitleGap,
      minVerticalPadding: minVerticalPadding,
      invalid: invalid,
    );

    return radio ? _wrapRadioSemantics(item) : item;
  }
}

class _StaticRowSeparatorPainter extends CustomPainter {
  const _StaticRowSeparatorPainter({
    required this.color,
    required this.startIndent,
    required this.endIndent,
    required this.textDirection,
    required this.devicePixelRatio,
  });

  final Color color;
  final double startIndent;
  final double endIndent;
  final TextDirection textDirection;
  final double devicePixelRatio;

  @override
  void paint(Canvas canvas, Size size) {
    final pixels = (devicePixelRatio * 0.75).round();
    final thickness = (pixels < 1 ? 1 : pixels) / devicePixelRatio;
    final (left, right) = switch (textDirection) {
      TextDirection.ltr => (startIndent, size.width - endIndent),
      TextDirection.rtl => (endIndent, size.width - startIndent),
    };
    if (right <= left) return;
    canvas.drawRect(
      Rect.fromLTRB(left, size.height - thickness, right, size.height),
      Paint()..color = color,
    );
  }

  @override
  bool shouldRepaint(_StaticRowSeparatorPainter oldDelegate) =>
      oldDelegate.color != color ||
      oldDelegate.startIndent != startIndent ||
      oldDelegate.endIndent != endIndent ||
      oldDelegate.textDirection != textDirection ||
      oldDelegate.devicePixelRatio != devicePixelRatio;
}

/// 分段单选控件：保留 `prism_ui` 视觉与动效，将每段语义改为互斥单选以便暴露选中态。
class SegmentedControl<T> extends StatelessWidget {
  const SegmentedControl({
    super.key,
    required this.segments,
    required this.value,
    required this.onChanged,
  });

  static const double _height = 44;
  static const double _inset = 4;

  final List<(T, String)> segments;
  final T value;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    final colorScheme = prism.Theme.of(context).colorScheme;
    final count = segments.length;
    final index = segments.indexWhere((segment) => segment.$1 == value);
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    return Container(
      height: _height,
      padding: const EdgeInsets.all(_inset),
      decoration: ShapeDecoration(
        color: prism.SurfaceScope.of(context).next.colorOf(colorScheme),
        shape: prism.AppShape.full,
      ),
      child: Stack(
        children: [
          if (index >= 0)
            AnimatedAlign(
              duration: reduceMotion
                  ? Duration.zero
                  : const Duration(milliseconds: 250),
              curve: Curves.easeOutCubic,
              alignment: AlignmentDirectional(
                count == 1 ? 0 : index * 2 / (count - 1) - 1,
                0,
              ),
              child: FractionallySizedBox(
                widthFactor: 1 / count,
                heightFactor: 1,
                child: DecoratedBox(
                  decoration: ShapeDecoration(
                    color: colorScheme.primary,
                    shape: prism.AppShape.full,
                  ),
                ),
              ),
            ),
          Row(
            children: [
              for (final (option, label) in segments)
                Expanded(
                  child: Semantics(
                    container: true,
                    inMutuallyExclusiveGroup: true,
                    checked: option == value,
                    selected: option == value,
                    enabled: true,
                    label: label,
                    onTap: option == value ? () {} : () => onChanged(option),
                    child: ExcludeSemantics(
                      child: prism.PressSurface(
                        fill: const Color(0x00000000),
                        shape: prism.AppShape.full,
                        look: option == value
                            ? prism.PressLook.none
                            : prism.PressLook.ink,
                        ringStandsOff: option == value,
                        selected: option == value,
                        childFills: true,
                        onPressed: option == value
                            ? () {}
                            : () => onChanged(option),
                        child: Center(
                          child: AnimatedDefaultTextStyle(
                            duration: reduceMotion
                                ? Duration.zero
                                : const Duration(milliseconds: 200),
                            style: prism.AppTextStyle.subheadline
                                .of(context, emphasized: option == value)
                                .copyWith(
                                  color: option == value
                                      ? colorScheme.onPrimary
                                      : colorScheme.onSurfaceVariant,
                                ),
                            child: Text(
                              label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 搜索框：将清空与尾部按钮置于 `TextField` 语义兄弟位，避免被 macOS `FlutterTextField` 吞掉。
class SearchField extends StatefulWidget {
  const SearchField({
    super.key,
    this.onChanged,
    this.controller,
    this.focusNode,
    this.autofocus = false,
    this.height,
    this.fill,
    this.glyph = Glyphs.search,
    this.hintText,
    this.onSubmitted,
    this.trailing,
  });

  static const int _maxLength = 256;
  static const double _glyphInset = 12;
  static const double _textInset = 41;
  static const double _clearReach = 49;
  static const double _clearSize = 24;

  final ValueChanged<String>? onChanged;
  final TextEditingController? controller;
  final FocusNode? focusNode;
  final bool autofocus;
  final double? height;
  final Color? fill;
  final Glyph glyph;
  final String? hintText;
  final VoidCallback? onSubmitted;
  final Widget? trailing;

  @override
  State<SearchField> createState() => _SearchFieldState();
}

class _SearchFieldState extends State<SearchField> {
  TextEditingController? _ownedController;
  FocusNode? _ownedFocusNode;

  TextEditingController get _controller =>
      widget.controller ?? (_ownedController ??= TextEditingController());

  FocusNode get _focusNode =>
      widget.focusNode ?? (_ownedFocusNode ??= FocusNode());

  @override
  void dispose() {
    _ownedController?.dispose();
    _ownedFocusNode?.dispose();
    super.dispose();
  }

  void _handleClear() {
    _controller.clear();
    widget.onChanged?.call('');
  }

  @override
  Widget build(BuildContext context) {
    final localizations = prism.UiLocalizations.of(context);
    final colorScheme = prism.Theme.of(context).colorScheme;
    final effectiveHint = widget.hintText ?? localizations.search;
    final trailing = widget.trailing;
    final height = widget.height ?? prism.TonalButtonSize.bar.button;

    return ListenableBuilder(
      listenable: Listenable.merge([_controller, _focusNode]),
      builder: (_, _) {
        final empty = _controller.text.isEmpty;
        final showFocusRing =
            _focusNode.hasFocus &&
            FocusManager.instance.highlightMode ==
                FocusHighlightMode.traditional;
        return DecoratedBox(
          decoration: ShapeDecoration(
            color: widget.fill ?? Colors.transparent,
            shape: prism.AppShape.full.copyWith(
              side: showFocusRing
                  ? prism.focusRingSide(colorScheme)
                  : BorderSide.none,
            ),
          ),
          child: SizedBox(
            height: height,
            child: Row(
              children: [
                SizedBox(
                  width: SearchField._textInset,
                  child: Padding(
                    padding: const EdgeInsetsDirectional.only(
                      start: SearchField._glyphInset,
                    ),
                    child: Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: ExcludeSemantics(
                        child: GlyphIcon(
                          widget.glyph,
                          size: 20,
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ),
                ),
                Expanded(
                  child: Semantics(
                    label: effectiveHint,
                    child: prism.TextField(
                      controller: _controller,
                      focusNode: _focusNode,
                      autofocus: widget.autofocus,
                      maxLines: 1,
                      textAlignVertical: TextAlignVertical.center,
                      textInputAction: TextInputAction.search,
                      style: prism.AppTextStyle.body.of(context),
                      inputFormatters: [
                        LengthLimitingTextInputFormatter(
                          SearchField._maxLength,
                        ),
                      ],
                      onChanged: widget.onChanged,
                      onSubmitted: (_) => widget.onSubmitted?.call(),
                      decoration: prism.InputDecoration(
                        filled: false,
                        hoverColor: Colors.transparent,
                        hintText: effectiveHint,
                        border: const prism.NoInputBorder(),
                        enabledBorder: const prism.NoInputBorder(),
                        focusedBorder: const prism.NoInputBorder(),
                        disabledBorder: const prism.NoInputBorder(),
                        errorBorder: const prism.NoInputBorder(),
                        focusedErrorBorder: const prism.NoInputBorder(),
                        contentPadding: EdgeInsetsDirectional.only(
                          end: empty && trailing == null ? 12 : 0,
                        ),
                      ),
                    ),
                  ),
                ),
                ?trailing,
                if (!empty)
                  SizedBox(
                    width: SearchField._clearReach,
                    child: IconButton(
                      semanticLabel: localizations.clearSearch,
                      onPressed: _handleClear,
                      style: prism.ButtonStyle.from(
                        foregroundColor: colorScheme.onSurface,
                      ),
                      icon: const GlyphIcon(
                        Glyphs.clearField,
                        size: SearchField._clearSize,
                        fill: 1,
                      ),
                    ),
                  )
                else if (trailing != null)
                  const SizedBox(width: 8),
              ],
            ),
          ),
        );
      },
    );
  }
}

const double _optionsValueMaxWidth = 160.0;

class OptionsValueButton extends StatelessWidget {
  const OptionsValueButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.embedded = false,
  });

  final String label;
  final VoidCallback onPressed;

  /// 当位于整行已可点击的设置行尾部时设为 true，避免在语义树中嵌套第二层按钮。
  final bool embedded;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final content = Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 4,
      children: [
        Flexible(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: _optionsValueMaxWidth),
            child: prism.PopupValueText(
              label,
              alignment: AlignmentDirectional.centerEnd,
            ),
          ),
        ),
        GlyphIcon(
          Glyphs.picker,
          size: IconSizes.medium,
          color: scheme.onSurfaceVariant,
        ),
      ],
    );
    if (embedded) {
      return Semantics(
        label: label,
        child: ExcludeSemantics(
          child: IgnorePointer(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              child: DefaultTextStyle(
                style: prism.AppTextStyle.subheadline
                    .of(context)
                    .copyWith(color: scheme.onSurfaceVariant),
                child: content,
              ),
            ),
          ),
        ),
      );
    }
    return prism.TextButton(
      onPressed: onPressed,
      style: prism.ButtonStyle.from(
        foregroundColor: scheme.onSurfaceVariant,
        textStyle: prism.AppTextStyle.subheadline.of(context),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        minimumSize: Size.zero,
        tapTargetSize: prism.TapTargetSize.shrinkWrap,
      ),
      child: content,
    );
  }
}

/// 与表单 `TextField` 共享 `InputDecorationTheme` 的下拉选择触发控件。
class FormSelectField extends StatefulWidget {
  const FormSelectField({
    super.key,
    required this.value,
    required this.items,
    this.semanticLabel,
    this.enabled = true,
    this.placement = prism.PopupPlacement.overAnchorEnd,
  });

  final String value;
  final List<prism.PopupMenuItem> items;
  final String? semanticLabel;
  final bool enabled;
  final prism.PopupPlacement placement;

  @override
  State<FormSelectField> createState() => _FormSelectFieldState();
}

class _FormSelectFieldState extends State<FormSelectField> {
  bool _focused = false;

  void _handleFocusChange(bool focused) {
    if (focused != _focused) {
      setState(() => _focused = focused);
    }
  }

  @override
  void didUpdateWidget(FormSelectField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if ((!widget.enabled || widget.items.isEmpty) && _focused) {
      _focused = false;
    }
  }

  static BorderRadius _radiusOf(
    prism.InputBorder? prismBorder,
    material.InputBorder? materialBorder,
  ) {
    if (prismBorder is prism.AppInputBorder) {
      return prismBorder.borderRadius;
    }
    if (materialBorder is AppInputBorder) {
      return materialBorder.borderRadius;
    }
    if (materialBorder is material.OutlineInputBorder) {
      return materialBorder.borderRadius;
    }
    return prism.AppRadius.md;
  }

  @override
  Widget build(BuildContext context) {
    final prismScheme = prism.Theme.of(context).colorScheme;
    final prismInput = context
        .dependOnInheritedWidgetOfExactType<prism.InputDecorationTheme>()
        ?.data;
    final materialInput = Theme.of(context).inputDecorationTheme;
    final direction = Directionality.of(context);
    final canOpen = widget.enabled && widget.items.isNotEmpty;

    final fillColor =
        prismInput?.fillColor ??
        materialInput.fillColor ??
        inputFieldFillColor(prismScheme);
    final contentPadding =
        (prismInput?.contentPadding ??
                materialInput.contentPadding ??
                const EdgeInsets.symmetric(horizontal: 16, vertical: 16))
            .resolve(direction);
    final idlePrismBorder = canOpen
        ? (prismInput?.enabledBorder ?? prismInput?.border)
        : (prismInput?.disabledBorder ?? prismInput?.border);
    final idleMaterialBorder = canOpen
        ? (materialInput.enabledBorder ?? materialInput.border)
        : (materialInput.disabledBorder ?? materialInput.border);
    final shape = prism.AppShape.of(
      _radiusOf(idlePrismBorder, idleMaterialBorder),
    );
    final idleSide =
        idlePrismBorder?.borderSide ??
        idleMaterialBorder?.borderSide ??
        BorderSide.none;
    final focusedSide =
        prismInput?.focusedBorder?.borderSide ??
        materialInput.focusedBorder?.borderSide ??
        BorderSide(color: prismScheme.primary, width: 2);
    final textColor = canOpen
        ? prismScheme.onSurface
        : prismScheme.onSurface.withValues(alpha: 0.38);
    final iconColor = canOpen
        ? prismScheme.onSurfaceVariant
        : prismScheme.onSurface.withValues(alpha: 0.38);

    Widget buildTrigger(prism.PopupOpen? open) {
      final content = Row(
        children: [
          Expanded(
            child: Text(
              widget.value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: prism.AppTextStyle.body
                  .of(context)
                  .copyWith(color: textColor),
            ),
          ),
          const SizedBox(width: 8),
          ExcludeSemantics(
            child: GlyphIcon(
              Glyphs.picker,
              size: IconSizes.medium,
              color: iconColor,
            ),
          ),
        ],
      );
      final label = widget.semanticLabel;
      final surface = prism.PressSurface(
        fill: fillColor,
        shape: shape,
        side: open != null && _focused ? focusedSide : idleSide,
        ringColor: focusedSide.color,
        look: prism.PressLook.tint,
        padding: contentPadding,
        minimum: const BoxConstraints(minHeight: Sizes.touch),
        onPressed: open,
        child: label == null
            ? content
            : Semantics(label: label, child: content),
      );
      if (open == null) {
        final combinedLabel = label == null
            ? widget.value
            : '$label, ${widget.value}';
        return _wrapDisabledButtonForMacOS(
          button: surface,
          content: content,
          semanticLabel: combinedLabel,
        );
      }
      return Focus(
        canRequestFocus: false,
        skipTraversal: true,
        includeSemantics: false,
        onFocusChange: _handleFocusChange,
        child: surface,
      );
    }

    if (!canOpen) {
      return buildTrigger(null);
    }

    return prism.PopupAnchor(
      placement: widget.placement,
      targetBuilder: buildTrigger,
      popupBuilder: (_) => prism.PopupMenu(items: widget.items),
    );
  }
}

String? _extractSemanticLabel(Widget widget) {
  switch (widget) {
    case Semantics(:final properties, :final child):
      final label = properties.label;
      if (label != null && label.isNotEmpty) return label;
      return child == null ? null : _extractSemanticLabel(child);
    case Icon(:final semanticLabel):
      if (semanticLabel != null && semanticLabel.isNotEmpty) {
        return semanticLabel;
      }
      return null;
    case Text(:final data, :final semanticsLabel):
      final value = semanticsLabel ?? data;
      return value != null && value.isNotEmpty ? value : null;
    case Badge(:final child):
      return child == null ? null : _extractSemanticLabel(child);
    case UnreadDotBadge(:final child):
      return _extractSemanticLabel(child);
    case AnimatedSwitcher(:final child):
      return child == null ? null : _extractSemanticLabel(child);
    case FittedBox(:final child):
      return child == null ? null : _extractSemanticLabel(child);
    case Padding(:final child):
      return child == null ? null : _extractSemanticLabel(child);
    case Center(:final child):
      return child == null ? null : _extractSemanticLabel(child);
    case Flexible(:final child):
      return _extractSemanticLabel(child);
    case Row(:final children):
      final parts = <String>[
        for (final child in children) ?_extractSemanticLabel(child),
      ];
      return parts.isEmpty ? null : parts.join(' ');
    default:
      return null;
  }
}

/// 规避 Flutter macOS `AXPlatformNodeCocoa.isAccessibilitySelectorAllowed:` 在
/// `Restriction::kDisabled` 下对所有选择器返回 `NO` 导致禁用按钮退化为 `AXUnknown` 的问题。
Widget _wrapDisabledButtonForMacOS({
  required Widget button,
  required Widget content,
  String? semanticLabel,
}) {
  if (defaultTargetPlatform != TargetPlatform.macOS) {
    return button;
  }
  final label = semanticLabel ?? _extractSemanticLabel(content);
  if (label == null || label.isEmpty) {
    return button;
  }
  return Semantics(
    container: true,
    button: true,
    readOnly: true,
    label: label,
    child: ExcludeSemantics(child: button),
  );
}

/// 隔离上游 `prism_ui` `_StyledButtonState.didUpdateWidget` 在启用/选中态切换时同步触发 `setState` 的问题。
class IconButton extends StatelessWidget {
  const IconButton({
    super.key,
    required this.onPressed,
    required this.icon,
    this.selectedIcon,
    this.isSelected,
    this.iconSize,
    this.padding,
    this.style,
    this.semanticLabel,
  }) : _filled = false;

  const IconButton.filled({
    super.key,
    required this.onPressed,
    required this.icon,
    this.iconSize,
    this.padding,
    this.style,
    this.semanticLabel,
  }) : selectedIcon = null,
       isSelected = null,
       _filled = true;

  final VoidCallback? onPressed;
  final Widget icon;
  final Widget? selectedIcon;
  final bool? isSelected;
  final double? iconSize;
  final EdgeInsetsGeometry? padding;
  final prism.ButtonStyle? style;
  final String? semanticLabel;
  final bool _filled;

  @override
  Widget build(BuildContext context) {
    final key = ValueKey((onPressed != null, isSelected ?? false));
    final activeIcon = isSelected == true && selectedIcon != null
        ? selectedIcon!
        : icon;
    Widget wrapIcon(Widget target) => semanticLabel == null
        ? target
        : Semantics(label: semanticLabel, child: target);
    final Widget button = _filled
        ? prism.IconButton.filled(
            key: key,
            onPressed: onPressed,
            icon: wrapIcon(icon),
            iconSize: iconSize,
            padding: padding,
            style: style,
          )
        : prism.IconButton(
            key: key,
            onPressed: onPressed,
            icon: wrapIcon(icon),
            selectedIcon: selectedIcon == null ? null : wrapIcon(selectedIcon!),
            isSelected: isSelected,
            iconSize: iconSize,
            padding: padding,
            style: style,
          );
    if (onPressed == null) {
      return _wrapDisabledButtonForMacOS(
        button: button,
        content: activeIcon,
        semanticLabel: semanticLabel,
      );
    }
    return button;
  }
}

abstract class _PrismLabelButton extends StatelessWidget {
  const _PrismLabelButton({
    super.key,
    required this.onPressed,
    this.style,
    required this.child,
  }) : icon = null;

  const _PrismLabelButton.icon({
    super.key,
    required this.onPressed,
    this.style,
    required Widget this.icon,
    required Widget label,
  }) : child = label;

  final VoidCallback? onPressed;
  final prism.ButtonStyle? style;
  final Widget? icon;
  final Widget child;
}

class TextButton extends _PrismLabelButton {
  const TextButton({
    super.key,
    required super.onPressed,
    super.style,
    required super.child,
  });

  const TextButton.icon({
    super.key,
    required super.onPressed,
    super.style,
    required super.icon,
    required super.label,
  }) : super.icon();

  @override
  Widget build(BuildContext context) {
    final key = ValueKey(onPressed != null);
    final Widget button = switch (icon) {
      final icon? => prism.TextButton.icon(
        key: key,
        onPressed: onPressed,
        style: style,
        icon: icon,
        label: child,
      ),
      null => prism.TextButton(
        key: key,
        onPressed: onPressed,
        style: style,
        child: child,
      ),
    };
    if (onPressed == null) {
      return _wrapDisabledButtonForMacOS(button: button, content: child);
    }
    return button;
  }
}

class FilledButton extends _PrismLabelButton {
  const FilledButton({
    super.key,
    required super.onPressed,
    super.style,
    required super.child,
  });

  const FilledButton.icon({
    super.key,
    required super.onPressed,
    super.style,
    required super.icon,
    required super.label,
  }) : super.icon();

  @override
  Widget build(BuildContext context) {
    final key = ValueKey(onPressed != null);
    final Widget button = switch (icon) {
      final icon? => prism.FilledButton.icon(
        key: key,
        onPressed: onPressed,
        style: style,
        icon: icon,
        label: child,
      ),
      null => prism.FilledButton(
        key: key,
        onPressed: onPressed,
        style: style,
        child: child,
      ),
    };
    if (onPressed == null) {
      return _wrapDisabledButtonForMacOS(button: button, content: child);
    }
    return button;
  }
}

class OutlinedButton extends _PrismLabelButton {
  const OutlinedButton({
    super.key,
    required super.onPressed,
    super.style,
    required super.child,
  });

  const OutlinedButton.icon({
    super.key,
    required super.onPressed,
    super.style,
    required super.icon,
    required super.label,
  }) : super.icon();

  @override
  Widget build(BuildContext context) {
    final key = ValueKey(onPressed != null);
    final Widget button = switch (icon) {
      final icon? => prism.OutlinedButton.icon(
        key: key,
        onPressed: onPressed,
        style: style,
        icon: icon,
        label: child,
      ),
      null => prism.OutlinedButton(
        key: key,
        onPressed: onPressed,
        style: style,
        child: child,
      ),
    };
    if (onPressed == null) {
      return _wrapDisabledButtonForMacOS(button: button, content: child);
    }
    return button;
  }
}

class TonalButton extends StatelessWidget {
  const TonalButton({
    super.key,
    this.size = prism.TonalButtonSize.section,
    this.glyph,
    required this.label,
    required this.onPressed,
  });

  final prism.TonalButtonSize size;
  final Glyph? glyph;
  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final button = prism.TonalButton(
      size: size,
      glyph: glyph,
      label: label,
      onPressed: onPressed,
    );
    if (onPressed == null) {
      return _wrapDisabledButtonForMacOS(
        button: button,
        content: Text(label),
        semanticLabel: label,
      );
    }
    return button;
  }
}
