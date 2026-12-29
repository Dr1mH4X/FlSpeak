import 'dart:async';

import 'package:material_ui/material_ui.dart'
    hide
        ButtonStyle,
        FilledButton,
        IconButton,
        OutlinedButton,
        PopupMenuItem,
        Switch,
        TextButton;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flspeak_ffi/flspeak_ffi.dart';

import '../../../core/models.dart';
import '../../../core/preferences.dart';
import '../../../core/providers.dart';
import '../../../core/server_icon.dart';
import '../../../l10n/app_localizations.dart';
import '../../../theme/app_motion.dart';
import '../../../theme/app_theme.dart';
import '../../../widgets/common.dart';
import '../../../widgets/monogram.dart';
import '../../../widgets/prism.dart';
import '../../../widgets/server_icon_picker.dart';
import '../../workspace/widgets/privilege_key_dialog.dart';
import 'add_server_dialog.dart';
import 'relative_time.dart';

/// 连接页的一行服务器：整行是主落点，右键弹统一的二级菜单放「从列表移除」。
///
/// 连接中整行变暗（除了正在连接的那行），避免用户连点两个目标。
class ServerRow extends ConsumerStatefulWidget {
  const ServerRow({
    required this.profile,
    required this.lastConnected,
    required this.connected,
    required this.connecting,
    required this.enabled,
    required this.onTap,
    required this.onRemove,
    super.key,
  });

  final ServerProfileView profile;
  final DateTime? lastConnected;
  final bool connected;
  final bool connecting;
  final bool enabled;
  final VoidCallback onTap;
  final VoidCallback onRemove;

  @override
  ConsumerState<ServerRow> createState() => _ServerRowState();
}

class _ServerRowState extends ConsumerState<ServerRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = context.scheme;
    final texts = context.texts;
    final connected = widget.connected;
    final active = widget.enabled || connected || widget.connecting;
    // 640 以下把「上次连接」让位给服务器名，否则窄屏只剩省略号。
    final narrow = MediaQuery.sizeOf(context).width < 640;
    final showLastConnected = !narrow;
    final compact = context.isCompact;
    final showMoreButton = compact && !widget.connecting;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);

    return RepaintBoundary(
      child: MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: AnimatedContainer(
          duration: reduceMotion ? Duration.zero : Motion.effectsDefault,
          curve: Motion.effectsDefaultCurve,
          color: connected
              ? scheme.primaryContainer.withValues(alpha: 0.3)
              : Colors.transparent,
          child: SecondaryMenu(
            openOnSecondaryTap: true,
            enabled: !widget.connecting,
            moreSemanticLabel: widget.connecting
                ? null
                : MaterialLocalizations.of(context).showMenuTooltip,
            morePadding: const EdgeInsets.only(right: 8),
            items: [
              PopupMenuItem(
                glyph: AppGlyphs.edit,
                label: l10n.serverEdit,
                onPressed: () =>
                    showAddServerDialog(context, server: widget.profile),
              ),
              PopupMenuItem(
                glyph: AppGlyphs.palette,
                label: l10n.serverIconChange,
                onPressed: () async {
                  final current =
                      ref
                          .read(preferencesProvider)
                          .serverIcons[widget.profile.id] ??
                      ServerIconChoice.auto;
                  final iconBytes = ref
                      .read(sessionViewProvider)
                      .serverIconBytes[widget.profile.id];
                  final icon = await showServerIconPicker(
                    context,
                    current,
                    serverIconBytes: iconBytes,
                  );
                  if (mounted && icon != null) {
                    ref
                        .read(preferencesProvider.notifier)
                        .setServerIcon(widget.profile.id, icon);
                  }
                },
              ),
              if (connected)
                PopupMenuItem(
                  glyph: AppGlyphs.key,
                  label: l10n.privilegeKeyMenu,
                  onPressed: () =>
                      unawaited(showPrivilegeKeyDialog(context, ref)),
                ),
              PopupMenuItem(
                glyph: AppGlyphs.delete,
                label: l10n.serverRemoveFromList,
                danger: !connected,
                onPressed: connected ? null : widget.onRemove,
              ),
            ],
            builder: (context, _) {
              final position = ItemPositionProvider.of(context)?.position;
              final isStart =
                  position == ItemPosition.start ||
                  position == ItemPosition.startAndEnd;
              final isEnd =
                  position == ItemPosition.end ||
                  position == ItemPosition.startAndEnd;
              final rowBorder = position == null
                  ? AppShape.none
                  : AppShape.vertical(
                      top: isStart ? AppCorner.listGroup : AppCorner.none,
                      bottom: isEnd ? AppCorner.listGroup : AppCorner.none,
                    );
              return AnimatedInkWell(
                onTap: widget.enabled ? widget.onTap : null,
                customBorder: rowBorder,
                // 直接向叶级颜色与图像透明度插值，避免整行 OpacityLayer 触发离屏合成。
                child: TweenAnimationBuilder<double>(
                  tween: Tween<double>(end: active ? 1.0 : 0.5),
                  duration: reduceMotion
                      ? Duration.zero
                      : Motion.effectsDefault,
                  curve: Motion.effectsDefaultCurve,
                  builder: (context, opacity, _) {
                    Color fade(Color color) => opacity < 1.0
                        ? color.withValues(alpha: color.a * opacity)
                        : color;
                    final titleBaseColor =
                        texts.titleMedium?.color ??
                        DefaultTextStyle.of(context).style.color ??
                        scheme.onSurface;
                    final titleStyle = opacity < 1.0
                        ? (texts.titleMedium ?? const TextStyle()).copyWith(
                            color: fade(titleBaseColor),
                          )
                        : texts.titleMedium;
                    final secondaryColor = fade(scheme.onSurfaceVariant);
                    final primaryColor = fade(scheme.primary);
                    return Padding(
                      // 与身份卡的内容缩进（20）对齐，两卡头像才能落在同一条线上。
                      padding: EdgeInsets.fromLTRB(
                        narrow ? 16 : 20,
                        12,
                        showMoreButton ? 4 : 20,
                        12,
                      ),
                      child: Row(
                        children: [
                          ServerBadge(
                            id: widget.profile.id,
                            size: 44,
                            online: connected,
                            selected: connected,
                            loading: widget.connecting,
                            opacity: opacity,
                          ),
                          SizedBox(width: narrow ? 12 : 16),
                          Expanded(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  serverDisplayName(widget.profile),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: titleStyle,
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  '${widget.profile.host}:${widget.profile.port}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: texts.bodySmall?.copyWith(
                                    color: secondaryColor,
                                    fontFeatures: tabularFigures,
                                  ),
                                ),
                                if (narrow && (connected || widget.connecting))
                                  Padding(
                                    padding: const EdgeInsets.only(top: 4),
                                    child: Text(
                                      widget.connecting
                                          ? l10n.sessionConnecting
                                          : l10n.sessionConnected,
                                      style: texts.labelSmall?.copyWith(
                                        color: primaryColor,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          if (!narrow && widget.connecting)
                            Text(
                              l10n.sessionConnecting,
                              style: texts.labelMedium?.copyWith(
                                fontSize: 12,
                                color: primaryColor,
                              ),
                            )
                          else if (!narrow && connected)
                            _ConnectedChip(label: l10n.sessionConnected)
                          else if (showLastConnected)
                            ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 160),
                              child: Text(
                                lastConnectedLabel(
                                  context,
                                  widget.lastConnected,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: texts.bodySmall?.copyWith(
                                  color: secondaryColor,
                                  fontFeatures: tabularFigures,
                                ),
                              ),
                            ),
                          const SizedBox(width: 6),
                          // hover 反馈按 M3 归到 effects fast：nudge 只有 2px，
                          // 用 slow 的 spatial 档反而拖沓。
                          AnimatedContainer(
                            duration: reduceMotion
                                ? Duration.zero
                                : Motion.effectsFast,
                            curve: Motion.effectsFastCurve,
                            transform: Matrix4.translationValues(
                              _hovered && active ? 2 : 0,
                              0,
                              0,
                            ),
                            child: Icon(
                              Icons.arrow_forward_rounded,
                              size: IconSizes.medium,
                              color: connected ? primaryColor : secondaryColor,
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

class _ConnectedChip extends StatelessWidget {
  const _ConnectedChip({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: ShapeDecoration(
        color: context.cardColor,
        shape: AppShape.full,
        shadows: [
          BoxShadow(
            color: scheme.shadow.withValues(
              alpha: context.isDark ? 0.24 : 0.08,
            ),
            blurRadius: 2,
            offset: const Offset(0, 1),
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          StatusDot(
            color: context.status.live,
            ringColor: context.cardColor,
            size: 6,
          ),
          const SizedBox(width: 6),
          Text(
            label,
            style: context.texts.labelSmall?.copyWith(
              fontSize: 11,
              fontWeight: FontWeight.w500,
              color: scheme.primary,
            ),
          ),
        ],
      ),
    );
  }
}
