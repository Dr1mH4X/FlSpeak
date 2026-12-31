import 'package:material_ui/material_ui.dart'
    hide ButtonStyle, FilledButton, IconButton, PopupMenuItem, TextButton;

import '../theme/app_theme.dart';
import 'prism.dart';

/// 空状态是行动邀请：说清楚现在缺什么、下一步点哪里。
///
/// 标题可选——调用方已经有标题时不必再写一遍。
class EmptyState extends StatelessWidget {
  const EmptyState({
    required this.icon,
    required this.body,
    this.title,
    this.action,
    this.maxWidth = 360,
    super.key,
  });

  final IconData icon;
  final String? title;
  final String body;
  final Widget? action;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxWidth),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: IconSizes.display,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(height: 12),
              if (title != null) ...[
                Text(
                  title!,
                  textAlign: TextAlign.center,
                  style: context.texts.titleMedium,
                ),
                const SizedBox(height: 6),
              ],
              Text(
                body,
                textAlign: TextAlign.center,
                style: context.texts.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              if (action != null) ...[const SizedBox(height: 18), action!],
            ],
          ),
        ),
      ),
    );
  }
}

/// 列表分组标题，和设计稿的 `SectionLabel` 同规格（`px-3 pt-5 pb-2 text-xs`）。
class SectionLabel extends StatelessWidget {
  const SectionLabel({required this.label, this.padding, super.key});

  final String label;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) => Padding(
    padding: padding ?? const EdgeInsets.fromLTRB(12, 20, 12, 8),
    child: Text(
      label,
      style: context.texts.labelSmall?.copyWith(
        color: context.scheme.onSurfaceVariant,
        fontWeight: FontWeight.w500,
        letterSpacing: 0.6,
      ),
    ),
  );
}

/// 对话框 / 底部抽屉的统一外壳。
///
/// 设计稿里桌面端是居中卡片、手机端是贴底抽屉，两者共用同一套标题栏、
/// 内容区和操作栏，所以这里只实现一次。
Future<T?> showAppModal<T>(
  BuildContext context, {
  required String title,
  String? description,
  required WidgetBuilder builder,
  WidgetBuilder? footer,
}) {
  final compact = context.isCompact;
  final navigator = Navigator.of(context, rootNavigator: true);
  final capturedThemes = InheritedTheme.capture(
    from: context,
    to: navigator.context,
  );
  final barrierColor = context.scheme.scrim.withValues(alpha: 0.32);
  final barrierLabel = MaterialLocalizations.of(context)
      .modalBarrierDismissLabel;

  Widget panel(BuildContext context) => _ModalPanel(
    title: title,
    description: description,
    footer: footer,
    child: builder(context),
  );

  if (compact) {
    return navigator.push<T>(
      SnapSheetRoute<T>(
        fitsContent: true,
        sheetBarrierColor: barrierColor,
        barrierLabel: barrierLabel,
        builder: (context, _) => capturedThemes.wrap(
          SurfaceScope(
            level: SurfaceLevel.page,
            child: SafeArea(
              top: false,
              child: Material(
                type: MaterialType.transparency,
                child: panel(context),
              ),
            ),
          ),
        ),
      ),
    );
  }

  final floatingLevel = floatingSurfaceLevelFor(context.prismScheme);
  return navigator.push<T>(
    FormSheetRoute<T>(
      backgroundColor: surfaceColorFor(floatingLevel, context.prismScheme),
      barrierColor: barrierColor,
      barrierLabel: barrierLabel,
      builder: (context) => capturedThemes.wrap(
        SurfaceScope(
          level: floatingLevel,
          child: Material(
            type: MaterialType.transparency,
            child: panel(context),
          ),
        ),
      ),
    ),
  );
}

/// 统一的弹窗/抽屉右上角关闭按钮：与 `app_scaffold.Scaffold` 的圆形 tonal/glass 按钮保持同源。
class SheetCloseButton extends StatelessWidget {
  const SheetCloseButton({super.key, this.onPressed});

  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final label = MaterialLocalizations.of(context).closeButtonTooltip;
    return TonalButtonTheme(
      size: TonalButtonSize.section,
      glass: LiquidGlassScope.of(context),
      child: ElasticPress(
        child: IconButton(
          onPressed: onPressed ?? () => Navigator.of(context).maybePop(),
          iconSize: IconSizes.toolbar,
          icon: Semantics(label: label, child: const GlyphIcon(Glyphs.close)),
        ),
      ),
    );
  }
}

/// 允许弹窗内的多步骤子视图动态更新外壳标题，生命周期由 [_ModalPanel] 托管。
class ModalTitleScope extends InheritedWidget {
  const ModalTitleScope._({required this.setTitle, required super.child});

  final ValueChanged<String> setTitle;

  static void set(BuildContext context, String title) {
    context.getInheritedWidgetOfExactType<ModalTitleScope>()?.setTitle(title);
  }

  @override
  bool updateShouldNotify(ModalTitleScope oldWidget) => false;
}

class _ModalPanel extends StatefulWidget {
  const _ModalPanel({
    required this.title,
    required this.description,
    required this.child,
    required this.footer,
  });

  final String title;
  final String? description;
  final Widget child;
  final WidgetBuilder? footer;

  @override
  State<_ModalPanel> createState() => _ModalPanelState();
}

class _ModalPanelState extends State<_ModalPanel> {
  late String _title = widget.title;

  @override
  void didUpdateWidget(covariant _ModalPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.title != widget.title) {
      _title = widget.title;
    }
  }

  void _setTitle(String title) {
    if (!mounted || _title == title) return;
    setState(() => _title = title);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    return ModalTitleScope._(
      setTitle: _setTitle,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (context.isCompact) const SheetDragHandle(),
          Padding(
            padding: EdgeInsets.fromLTRB(
              20,
              context.isCompact ? 14 : 20,
              20,
              12,
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Semantics(
                        header: true,
                        child: Text(_title, style: context.texts.titleLarge),
                      ),
                      if (widget.description != null) ...[
                        const SizedBox(height: 6),
                        Text(
                          widget.description!,
                          style: context.texts.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                            height: 1.55,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                const SheetCloseButton(),
              ],
            ),
          ),
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: widget.child,
            ),
          ),
          if (widget.footer != null)
            Container(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: dividerColorOf(context))),
              ),
              child: widget.footer!(context),
            ),
        ],
      ),
    );
  }
}

/// 弹窗底部操作按钮的语义色调。
enum ModalActionTone { secondary, primary, destructive }

/// 弹窗底部操作栏的单个动作描述。
class ModalAction {
  const ModalAction({
    this.key,
    required this.label,
    required this.onPressed,
    this.tone = ModalActionTone.secondary,
    this.child,
  });

  final Key? key;
  final String label;
  final VoidCallback? onPressed;
  final ModalActionTone tone;
  final Widget? child;
}

/// 与 Prism `AlertDialog` 一致的 48px 全宽药丸按钮样式；
/// 破坏性确认采用红字 + 抬升浅灰底，避免刺眼的实心红底。
ButtonStyle modalActionButtonStyle(
  BuildContext context, {
  required ModalActionTone tone,
}) {
  final prismScheme = PrismTheme.of(context).colorScheme;
  final plainFill = SurfaceScope.of(context).next.colorOf(prismScheme);
  final isDark = prismScheme.brightness == Brightness.dark;
  final isPrimary = tone == ModalActionTone.primary;
  final foreground = switch (tone) {
    ModalActionTone.primary => prismScheme.onPrimary,
    ModalActionTone.destructive => prismScheme.destructive,
    ModalActionTone.secondary => prismScheme.onSurface,
  };
  final background = isPrimary ? prismScheme.primary : plainFill;
  final pressedShare = isPrimary ? (isDark ? 0.5 : 0.4) : (isDark ? 1.0 : 0.4);
  return ButtonStyle(
    foregroundColor: WidgetStateProperty<Color?>.fromMap({
      WidgetState.disabled: prismScheme.onSurface.withValues(alpha: 0.38),
      WidgetState.any: foreground,
    }),
    backgroundColor: WidgetStateProperty<Color?>.fromMap({
      WidgetState.disabled: plainFill,
      WidgetState.pressed: background.withValues(
        alpha: background.a * pressedShare,
      ),
      WidgetState.any: background,
    }),
    overlayColor: WidgetStateProperty<Color?>.fromMap({
      WidgetState.focused: foreground.withValues(alpha: 0.1),
      WidgetState.pressed: Colors.transparent,
      WidgetState.hovered: foreground.withValues(alpha: 0.08),
    }),
    textStyle: isPrimary
        ? AppTextStyle.subheadline.of(context, emphasized: true)
        : AppTextStyle.subheadline
              .of(context)
              .copyWith(fontWeight: FontWeight.w500),
    minimumSize: const Size(0, 48),
    padding: const EdgeInsets.symmetric(horizontal: 12),
    tapTargetSize: TapTargetSize.shrinkWrap,
    pressLook: PressLook.none,
    ringStandsOff: isPrimary,
  );
}

/// 统一的弹窗底部药丸操作栏：等宽横排，窄屏 3 个及以上动作时反序纵向堆叠。
class ModalActionBar extends StatelessWidget {
  const ModalActionBar({super.key, required this.actions});

  final List<ModalAction> actions;

  @override
  Widget build(BuildContext context) {
    Widget buildButton(ModalAction action) {
      final style = modalActionButtonStyle(context, tone: action.tone);
      final content = FittedBox(
        fit: BoxFit.scaleDown,
        child: action.child ?? Text(action.label, maxLines: 1, softWrap: false),
      );
      return switch (action.tone) {
        ModalActionTone.primary || ModalActionTone.destructive => FilledButton(
          key: action.key,
          style: style,
          onPressed: action.onPressed,
          child: content,
        ),
        ModalActionTone.secondary => TextButton(
          key: action.key,
          style: style,
          onPressed: action.onPressed,
          child: content,
        ),
      };
    }

    if (context.isCompact && actions.length >= 3) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 8,
        children: [for (final action in actions.reversed) buildButton(action)],
      );
    }

    return Row(
      spacing: 8,
      children: [
        for (final action in actions) Expanded(child: buildButton(action)),
      ],
    );
  }
}

/// 全应用唯一的二级（弹出）菜单实现，所有弹出菜单都走这里，保证行为一致。
///
/// - 右键与长按菜单：[openOnSecondaryTap] 为 true 时由 [ContextMenuRegion]
///   在触发点呼出 [PopupMenu]；[enabled] 为 false 不响应。
/// - 小屏「更多」按钮：传入 [moreSemanticLabel] 时，仅在窄屏（`< 768`）行尾
///   渲染竖向三点按钮，并经 [PopupAnchor] 锚定在按钮自身位置打开菜单；
///   桌面宽屏不渲染三点按钮，直接由整行右键呼出。
/// - 按钮打开：[openOnSecondaryTap] 保持 false 时通过 [PopupAnchor] 注入打开回调，
///   由子组件决定打开时机。
class SecondaryMenu extends StatelessWidget {
  const SecondaryMenu({
    required this.items,
    required this.builder,
    this.openOnSecondaryTap = false,
    this.enabled = true,
    this.moreSemanticLabel,
    this.morePadding = EdgeInsets.zero,
    super.key,
  });

  /// 菜单项，使用 `prism_ui` [PopupMenuItem]。
  final List<PopupMenuItem> items;

  /// 菜单锚定的内容；[openOnSecondaryTap] 为 false 时注入打开回调。
  final Widget Function(BuildContext context, PopupOpen? openMenu) builder;

  final bool openOnSecondaryTap;
  final bool enabled;

  /// 非空时在窄屏（[AppSchemeOf.isCompact]）行尾追加竖向三点按钮。
  final String? moreSemanticLabel;

  /// 窄屏三点按钮的外边距。
  final EdgeInsetsGeometry morePadding;

  @override
  Widget build(BuildContext context) {
    if (!openOnSecondaryTap) {
      return PopupAnchor(
        bare: true,
        placement: PopupPlacement.overAnchorStart,
        targetBuilder: (open) => builder(context, enabled ? open : null),
        popupBuilder: (_) => PopupMenu(items: items),
      );
    }

    final showMore = moreSemanticLabel != null && context.isCompact;
    Widget content = builder(context, null);
    if (showMore) {
      content = Row(
        children: [
          Expanded(child: content),
          Padding(
            padding: morePadding,
            child: PopupAnchor(
              bare: true,
              targetBuilder: (open) => IconButton(
                onPressed: enabled ? open : null,
                iconSize: IconSizes.toolbar,
                style: ButtonStyle.from(
                  minimumSize: const Size(Sizes.touch, Sizes.touch),
                  maximumSize: const Size(Sizes.touch, Sizes.touch),
                  padding: EdgeInsets.zero,
                ),
                icon: Semantics(
                  label: moreSemanticLabel,
                  child: const GlyphIcon(Glyphs.more, size: IconSizes.toolbar),
                ),
              ),
              popupBuilder: (_) => PopupMenu(items: items),
            ),
          ),
        ],
      );
    }
    return ContextMenuRegion(menuItems: enabled ? items : null, child: content);
  }
}
