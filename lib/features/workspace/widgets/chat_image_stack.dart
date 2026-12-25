import 'dart:math' as math;

import 'package:material_ui/material_ui.dart'
    hide
        ButtonStyle,
        FilledButton,
        IconButton,
        OutlinedButton,
        Switch,
        TextButton;

import '../../../core/models.dart';
import '../../../l10n/app_localizations.dart';
import '../../../theme/app_motion.dart';
import '../../../theme/app_theme.dart';
import '../../../widgets/prism.dart';
import '../../../widgets/remote_image.dart';
import 'message_content.dart';

/// 返回频道消息绑定的频道 ID，用于限制 `tsfile://` 仅在所属频道加载。
int? pinnedChannelIdForMessage(ChatMessage message) =>
    message.scope == ChatScope.channel && message.targetId > 0
    ? message.targetId
    : null;

/// 若消息整条为单张纯图片，返回其合法图片 URL；否则返回 null。
String? standaloneImageUrlForMessage(ChatMessage message) => parseImageUrl(
  message.text,
  pinnedChannelId: pinnedChannelIdForMessage(message),
);

/// 判断两条消息是否属于同一会话内的同一发送者。
///
/// 优先比对 `fromUid`，仅在双方 `fromUid` 均为空时退回 `from` 昵称；
/// `fromSelf` 必须一致，避免历史缺失 UID 时误把双方消息合并。
bool isSameImageStackSender(ChatMessage a, ChatMessage b) {
  if (a.scope != b.scope || a.targetId != b.targetId) {
    return false;
  }
  if (a.fromSelf != b.fromSelf) {
    return false;
  }
  if (a.fromUid.isNotEmpty || b.fromUid.isNotEmpty) {
    return a.fromUid == b.fromUid;
  }
  return a.from == b.from;
}

/// 叠层中单张图片对应的消息与地址快照。
class ImageStackEntry {
  const ImageStackEntry({
    required this.messageIndex,
    required this.message,
    required this.url,
    required this.channelId,
  });

  final int messageIndex;
  final ChatMessage message;
  final String url;
  final int? channelId;
}

/// 聊天列表的视图投影项：单条消息或同一用户连续多图组成的折叠叠层。
sealed class ChatDisplayItem {
  const ChatDisplayItem();

  int get firstMessageIndex;
  int get lastMessageIndex;
}

final class SingleChatDisplayItem extends ChatDisplayItem {
  const SingleChatDisplayItem({
    required this.messageIndex,
    required this.message,
    this.collapseStackEntries,
  });

  final int messageIndex;
  final ChatMessage message;

  /// 非空表示该行是一个已展开多图组的最后一张，用于展示「收起」按钮。
  final List<ImageStackEntry>? collapseStackEntries;

  @override
  int get firstMessageIndex => messageIndex;

  @override
  int get lastMessageIndex => messageIndex;
}

final class ImageStackDisplayItem extends ChatDisplayItem {
  const ImageStackDisplayItem({
    required this.firstMessageIndex,
    required this.entries,
  });

  @override
  final int firstMessageIndex;

  /// 按时间顺序排列的连续图片消息（长度 ≥ 2）。
  final List<ImageStackEntry> entries;

  @override
  int get lastMessageIndex => entries.last.messageIndex;

  bool containsMessageIndex(int index) =>
      index >= firstMessageIndex && index <= lastMessageIndex;

  /// 解析当前前排展示的图片下标：默认展示最新一张；若用户翻到或搜索定位到某张，则停在该张。
  int resolveActiveIndex(Set<ChatMessage> pinnedCards) {
    if (pinnedCards.isNotEmpty) {
      for (var i = 0; i < entries.length; i++) {
        if (pinnedCards.contains(entries[i].message)) {
          return i;
        }
      }
    }
    return entries.length - 1;
  }
}

/// 线性视图投影结果，同时提供 `messageIndex -> displayIndex` 的 O(1) 映射。
class ChatDisplayProjection {
  const ChatDisplayProjection({
    required this.items,
    required this.messageToDisplayIndex,
  });

  const ChatDisplayProjection.empty()
    : items = const <ChatDisplayItem>[],
      messageToDisplayIndex = const <int>[];

  final List<ChatDisplayItem> items;
  final List<int> messageToDisplayIndex;
}

/// 将原始聊天消息流在线性时间内投影为显示项：
/// 同一发送者不限时间间隔连续发送 ≥ 2 张纯图片消息时聚合为叠层；
/// 中间夹杂文字或图文混排即断开。
ChatDisplayProjection projectChatDisplayItems(
  List<ChatMessage> messages, {
  required bool expandAll,
  required Set<ChatMessage> expandedStackMessages,
}) {
  if (messages.isEmpty) {
    return const ChatDisplayProjection.empty();
  }
  final items = <ChatDisplayItem>[];
  final messageToDisplayIndex = List<int>.filled(messages.length, 0);

  var i = 0;
  while (i < messages.length) {
    final first = messages[i];
    final firstUrl = standaloneImageUrlForMessage(first);
    if (firstUrl == null) {
      final displayIndex = items.length;
      items.add(SingleChatDisplayItem(messageIndex: i, message: first));
      messageToDisplayIndex[i] = displayIndex;
      i++;
      continue;
    }

    final run = <ImageStackEntry>[
      ImageStackEntry(
        messageIndex: i,
        message: first,
        url: firstUrl,
        channelId: pinnedChannelIdForMessage(first),
      ),
    ];
    var j = i + 1;
    while (j < messages.length) {
      final next = messages[j];
      if (!isSameImageStackSender(first, next)) {
        break;
      }
      final nextUrl = standaloneImageUrlForMessage(next);
      if (nextUrl == null) {
        break;
      }
      run.add(
        ImageStackEntry(
          messageIndex: j,
          message: next,
          url: nextUrl,
          channelId: pinnedChannelIdForMessage(next),
        ),
      );
      j++;
    }

    if (run.length < 2) {
      final displayIndex = items.length;
      items.add(SingleChatDisplayItem(messageIndex: i, message: first));
      messageToDisplayIndex[i] = displayIndex;
      i = j;
      continue;
    }

    final isExpanded =
        expandAll ||
        (expandedStackMessages.isNotEmpty &&
            run.any((entry) => expandedStackMessages.contains(entry.message)));

    if (isExpanded) {
      for (var k = 0; k < run.length; k++) {
        final entry = run[k];
        final displayIndex = items.length;
        items.add(
          SingleChatDisplayItem(
            messageIndex: entry.messageIndex,
            message: entry.message,
            collapseStackEntries: (!expandAll && k == run.length - 1)
                ? run
                : null,
          ),
        );
        messageToDisplayIndex[entry.messageIndex] = displayIndex;
      }
    } else {
      final displayIndex = items.length;
      items.add(
        ImageStackDisplayItem(
          firstMessageIndex: i,
          entries: List.unmodifiable(run),
        ),
      );
      for (final entry in run) {
        messageToDisplayIndex[entry.messageIndex] = displayIndex;
      }
    }
    i = j;
  }

  return ChatDisplayProjection(
    items: items,
    messageToDisplayIndex: messageToDisplayIndex,
  );
}

/// 同用户连续多图的交互式叠层卡片堆：
/// 支持触屏/触控板左右滑动翻卡、桌面点击两侧露边卡片切换，以及右侧「展开 N」胶囊。
class ChatImageStackDeck extends StatefulWidget {
  const ChatImageStackDeck({
    required this.entries,
    required this.activeIndex,
    required this.onActiveIndexChanged,
    required this.onOpenImage,
    required this.onExpand,
    super.key,
  });

  final List<ImageStackEntry> entries;
  final int activeIndex;
  final ValueChanged<int> onActiveIndexChanged;
  final ValueChanged<ImageStackEntry> onOpenImage;
  final VoidCallback onExpand;

  @override
  State<ChatImageStackDeck> createState() => _ChatImageStackDeckState();
}

class _ChatImageStackDeckState extends State<ChatImageStackDeck>
    with SingleTickerProviderStateMixin {
  late final AnimationController _settleController = AnimationController(
    vsync: this,
    duration: Motion.spatialFast,
  );
  late final CurvedAnimation _settleCurve = CurvedAnimation(
    parent: _settleController,
    curve: Motion.spatialCurve,
  );

  double _dragFraction = 0.0;
  double _animFromFraction = 0.0;
  double _currentCardWidth = 224.0;
  bool _dragging = false;
  bool _disableAnimations = false;

  @override
  void initState() {
    super.initState();
    _settleController.addListener(_handleSettleTick);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _disableAnimations = MediaQuery.disableAnimationsOf(context);
  }

  @override
  void didUpdateWidget(covariant ChatImageStackDeck oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.activeIndex != widget.activeIndex && !_dragging) {
      if (_disableAnimations) {
        _settleController.stop();
        _dragFraction = 0.0;
      } else {
        // 新前排卡片从对应方向滑入，保持切换过渡顺滑。
        final direction = widget.activeIndex > oldWidget.activeIndex
            ? 1.0
            : -1.0;
        _animFromFraction = direction * 0.28;
        _dragFraction = _animFromFraction;
        _settleController.forward(from: 0);
      }
    }
  }

  @override
  void dispose() {
    _settleController.removeListener(_handleSettleTick);
    _settleCurve.dispose();
    _settleController.dispose();
    super.dispose();
  }

  void _handleSettleTick() {
    if (!mounted) return;
    setState(() {
      _dragFraction = _animFromFraction * (1.0 - _settleCurve.value);
    });
  }

  void _animateBackToRest() {
    if (_disableAnimations) {
      setState(() => _dragFraction = 0.0);
      return;
    }
    _animFromFraction = _dragFraction;
    _settleController.forward(from: 0);
  }

  void _selectIndex(int target) {
    final clamped = target.clamp(0, widget.entries.length - 1);
    if (clamped == widget.activeIndex) {
      return;
    }
    widget.onActiveIndexChanged(clamped);
  }

  void _handleDragStart(DragStartDetails details) {
    _settleController.stop();
    _dragging = true;
  }

  void _handleDragUpdate(DragUpdateDetails details) {
    final count = widget.entries.length;
    final active = widget.activeIndex;
    final delta = details.delta.dx / math.max(120.0, _currentCardWidth);
    var next = _dragFraction + delta;
    // 在首尾边界施加阻尼，避免无目标卡片方向过度拖离。
    if ((next > 0 && active == 0) || (next < 0 && active >= count - 1)) {
      next = _dragFraction + delta * 0.25;
    }
    setState(() {
      _dragFraction = next.clamp(-1.0, 1.0);
    });
  }

  void _handleDragEnd(DragEndDetails details) {
    _dragging = false;
    final velocity = details.primaryVelocity ?? 0.0;
    final active = widget.activeIndex;
    final count = widget.entries.length;

    int? target;
    if ((_dragFraction <= -0.22 || velocity <= -280) && active < count - 1) {
      target = active + 1;
    } else if ((_dragFraction >= 0.22 || velocity >= 280) && active > 0) {
      target = active - 1;
    }

    if (target != null) {
      if (_disableAnimations) {
        setState(() => _dragFraction = 0.0);
      } else {
        final incomingSign = target > active ? 1.0 : -1.0;
        _animFromFraction = incomingSign * 0.25;
        _dragFraction = _animFromFraction;
        _settleController.forward(from: 0);
      }
      widget.onActiveIndexChanged(target);
      return;
    }
    _animateBackToRest();
  }

  void _handleDragCancel() {
    _dragging = false;
    _animateBackToRest();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = context.scheme;
    final texts = context.texts;
    final entries = widget.entries;
    final count = entries.length;
    final activeIndex = widget.activeIndex.clamp(0, count - 1);
    final activeEntry = entries[activeIndex];
    final firstIndex = entries.first.messageIndex;

    return RepaintBoundary(
      child: WidthBuilder(
        builder: (context, maxWidth) {
          final available = maxWidth.isFinite && maxWidth > 0
              ? maxWidth
              : 360.0;
          final roomy = available >= 360;
          const scale1 = 0.93;
          const scale2 = 0.86;
          const angle1 = 0.073; // ~4.2°
          const angle2 = 0.140; // ~8.0°
          final peek1 = roomy ? 16.0 : 12.0;
          final peek2 = roomy ? 28.0 : 21.0;

          final maxSideBudget = count >= 3
              ? (roomy ? 48.0 : 36.0)
              : (roomy ? 28.0 : 20.0);
          const pillReserve = 96.0;
          final cardWidth = available >= 280
              ? math
                    .min(224.0, available - maxSideBudget - pillReserve)
                    .clamp(132.0, 224.0)
              : math.min(204.0, available - maxSideBudget).clamp(124.0, 204.0);
          final cardHeight = (cardWidth * 1.12).roundToDouble();
          _currentCardWidth = cardWidth;

          final decodeWidth =
              (cardWidth * MediaQuery.devicePixelRatioOf(context))
                  .round()
                  .clamp(1, 768);
          final drag = _dragFraction;

          final hasPrev1 = activeIndex >= 1;
          final hasPrev2 = activeIndex >= 2;
          final hasNext1 = activeIndex + 1 < count;
          final hasNext2 = activeIndex + 2 < count;

          // 按中心缩放与旋转后的几何投影计算水平位移与外沿留白，
          // 保证斜露出的上角清晰可见且不越出叠层边界。
          final hw1 = cardWidth * scale1 / 2.0;
          final hh1 = cardHeight * scale1 / 2.0;
          final hw2 = cardWidth * scale2 / 2.0;
          final hh2 = cardHeight * scale2 / 2.0;

          final baseDx1 = cardWidth / 2.0 - hw1 * math.cos(angle1) + peek1;
          final baseDx2 = cardWidth / 2.0 - hw2 * math.cos(angle2) + peek2;

          final peekExtent1 =
              (peek1 + hh1 * math.sin(angle1)).ceilToDouble() + 2.0;
          final peekExtent2 =
              (peek2 + hh2 * math.sin(angle2)).ceilToDouble() + 2.0;

          final leftInset = hasPrev2
              ? peekExtent2
              : (hasPrev1 ? peekExtent1 : 0.0);
          final rightInset = hasNext2
              ? peekExtent2
              : (hasNext1 ? peekExtent1 : 0.0);
          final deckWidth = leftInset + cardWidth + rightInset;

          Widget buildSideCardVisual({
            required ImageStackEntry entry,
            required double dx,
            required double scale,
            required double angle,
            required double dimAlpha,
          }) {
            return Positioned(
              left: leftInset,
              top: 0,
              width: cardWidth,
              height: cardHeight,
              child: IgnorePointer(
                child: Transform.translate(
                  offset: Offset(dx, 0),
                  child: Transform.rotate(
                    angle: angle,
                    child: Transform.scale(
                      scale: scale,
                      child: DecoratedBox(
                        decoration: ShapeDecoration(
                          shape: AppShape.xl,
                          shadows: [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.10),
                              blurRadius: 8,
                              offset: const Offset(0, 2),
                            ),
                          ],
                        ),
                        child: Surface(
                          color: scheme.surfaceContainerHigh,
                          shape: AppShape.xl,
                          clipBehavior: Clip.antiAlias,
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              RemoteImage(
                                url: entry.url,
                                channelId: entry.channelId,
                                width: cardWidth,
                                height: cardHeight,
                                cacheWidth: decodeWidth,
                                fit: BoxFit.cover,
                              ),
                              if (dimAlpha > 0.005)
                                ColoredBox(
                                  color: Colors.black.withValues(
                                    alpha: dimAlpha,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            );
          }

          Widget buildPeekHitZone({
            required Key zoneKey,
            required bool isLeft,
            required double width,
            required String semanticLabel,
            required VoidCallback onTap,
          }) {
            return Positioned(
              left: isLeft ? 0 : null,
              right: isLeft ? null : 0,
              top: 0,
              bottom: 0,
              width: width,
              child: Semantics(
                button: true,
                label: semanticLabel,
                child: MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: GestureDetector(
                    key: zoneKey,
                    behavior: HitTestBehavior.opaque,
                    onTap: onTap,
                  ),
                ),
              ),
            );
          }

          final pullPrev = drag > 0 ? drag.clamp(0.0, 1.0) : 0.0;
          final pullNext = drag < 0 ? (-drag).clamp(0.0, 1.0) : 0.0;

          final frontDx = drag * cardWidth * 0.42;
          final frontScale = 1.0 - drag.abs() * 0.04;
          final frontAngle = drag * 0.08;

          final deck = GestureDetector(
            key: ValueKey('image-stack-deck-$firstIndex'),
            behavior: HitTestBehavior.translucent,
            onHorizontalDragStart: _handleDragStart,
            onHorizontalDragUpdate: _handleDragUpdate,
            onHorizontalDragEnd: _handleDragEnd,
            onHorizontalDragCancel: _handleDragCancel,
            child: SizedBox(
              width: deckWidth,
              height: cardHeight,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  if (hasPrev2)
                    buildSideCardVisual(
                      entry: entries[activeIndex - 2],
                      dx: -baseDx2 + (baseDx2 - baseDx1) * pullPrev,
                      scale: scale2 + (scale1 - scale2) * pullPrev,
                      angle: -(angle2 - (angle2 - angle1) * pullPrev),
                      dimAlpha: 0.22 - 0.10 * pullPrev,
                    ),
                  if (hasNext2)
                    buildSideCardVisual(
                      entry: entries[activeIndex + 2],
                      dx: baseDx2 - (baseDx2 - baseDx1) * pullNext,
                      scale: scale2 + (scale1 - scale2) * pullNext,
                      angle: angle2 - (angle2 - angle1) * pullNext,
                      dimAlpha: 0.22 - 0.10 * pullNext,
                    ),
                  if (hasPrev1)
                    buildSideCardVisual(
                      entry: entries[activeIndex - 1],
                      dx: -baseDx1 * (1.0 - pullPrev),
                      scale: scale1 + (1.0 - scale1) * pullPrev,
                      angle: -angle1 * (1.0 - pullPrev),
                      dimAlpha: 0.12 * (1.0 - pullPrev),
                    ),
                  if (hasNext1)
                    buildSideCardVisual(
                      entry: entries[activeIndex + 1],
                      dx: baseDx1 * (1.0 - pullNext),
                      scale: scale1 + (1.0 - scale1) * pullNext,
                      angle: angle1 * (1.0 - pullNext),
                      dimAlpha: 0.12 * (1.0 - pullNext),
                    ),
                  Positioned(
                    left: leftInset,
                    top: 0,
                    width: cardWidth,
                    height: cardHeight,
                    child: Transform.translate(
                      offset: Offset(frontDx, 0),
                      child: Transform.rotate(
                        angle: frontAngle,
                        child: Transform.scale(
                          scale: frontScale,
                          child: DecoratedBox(
                            decoration: ShapeDecoration(
                              shape: AppShape.xl,
                              shadows: [
                                BoxShadow(
                                  color: Colors.black.withValues(alpha: 0.16),
                                  blurRadius: 14,
                                  offset: const Offset(0, 4),
                                ),
                              ],
                            ),
                            child: MouseRegion(
                              cursor: SystemMouseCursors.click,
                              child: GestureDetector(
                                key: ValueKey('image-stack-front-$firstIndex'),
                                behavior: HitTestBehavior.opaque,
                                onTap: () => widget.onOpenImage(activeEntry),
                                child: Surface(
                                  color: scheme.surfaceContainerHigh,
                                  shape: AppShape.xl,
                                  clipBehavior: Clip.antiAlias,
                                  child: RemoteImage(
                                    url: activeEntry.url,
                                    channelId: activeEntry.channelId,
                                    width: cardWidth,
                                    height: cardHeight,
                                    cacheWidth: decodeWidth,
                                    fit: BoxFit.cover,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (hasPrev1)
                    buildPeekHitZone(
                      zoneKey: ValueKey('image-stack-peek-prev-$firstIndex'),
                      isLeft: true,
                      width: leftInset,
                      semanticLabel: l10n.mediaPrevious,
                      onTap: () => _selectIndex(activeIndex - 1),
                    ),
                  if (hasNext1)
                    buildPeekHitZone(
                      zoneKey: ValueKey('image-stack-peek-next-$firstIndex'),
                      isLeft: false,
                      width: rightInset,
                      semanticLabel: l10n.mediaNext,
                      onTap: () => _selectIndex(activeIndex + 1),
                    ),
                ],
              ),
            ),
          );

          final controls = Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TonalButton(
                key: ValueKey('image-stack-expand-$firstIndex'),
                size: TonalButtonSize.compact,
                label: l10n.chatImageStackExpand(count),
                onPressed: widget.onExpand,
              ),
              const SizedBox(height: 6),
              Padding(
                padding: const EdgeInsets.only(left: 8),
                child: Text(
                  '${activeIndex + 1} / $count',
                  key: ValueKey('image-stack-counter-$firstIndex'),
                  style: texts.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                    fontFeatures: tabularFigures,
                  ),
                ),
              ),
            ],
          );

          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 12,
              runSpacing: 8,
              children: [deck, controls],
            ),
          );
        },
      ),
    );
  }
}
