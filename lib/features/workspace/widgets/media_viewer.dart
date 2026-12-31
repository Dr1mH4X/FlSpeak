import 'dart:async' show unawaited;
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart'
    hide
        ButtonStyle,
        FilledButton,
        IconButton,
        OutlinedButton,
        PopupMenuItem,
        Switch,
        TextButton;

import '../../../core/image_host.dart';
import '../../../core/models.dart';
import '../../../core/power_mode.dart';
import '../../../l10n/app_localizations.dart';
import '../../../theme/app_motion.dart';
import '../../../theme/app_theme.dart';
import '../../../widgets/prism.dart';
import '../../../widgets/remote_image.dart';
import '../../../widgets/window_header.dart';
import 'media_save.dart';
import 'message_content.dart';

export 'media_save.dart'
    show mediaFileName, saveMediaImage, suggestedMediaExportFileName;

/// 暗幕中央加载态与错误提示前景，保证在半透明暗幕上清晰可读。
const Color _viewerScrimForeground = Colors.white;

const double _minViewerScale = 1.0;
const double _maxViewerScale = 5.0;
const double _doubleTapViewerScale = 2.5;
const double _zoomButtonStepFactor = 1.5;
const double _zoomedThreshold = 1.01;
const double _bottomDockClearance = 80.0;

/// 允许触屏、鼠标与触控板直接左右滑动翻页。
class _MediaViewerScrollBehavior extends ScrollBehavior {
  const _MediaViewerScrollBehavior();

  @override
  Set<PointerDeviceKind> get dragDevices => const <PointerDeviceKind>{
    PointerDeviceKind.touch,
    PointerDeviceKind.mouse,
    PointerDeviceKind.trackpad,
    PointerDeviceKind.stylus,
    PointerDeviceKind.invertedStylus,
  };
}

/// 从消息列表按行提取图片项（携带频道归属，保证 `tsfile://` 不越界）。
List<MediaImageItem> mediaItemsInMessages(Iterable<ChatMessage> messages) {
  final items = <MediaImageItem>[];
  for (final message in messages) {
    final pinnedChannelId =
        message.scope == ChatScope.channel && message.targetId > 0
        ? message.targetId
        : null;
    for (final line in message.text.split('\n')) {
      final url = parseImageUrl(line, pinnedChannelId: pinnedChannelId);
      if (url != null) {
        items.add(MediaImageItem(url: url, channelId: pinnedChannelId));
      }
    }
  }
  return items;
}

/// 从一条消息正文里按行提取图片地址；解析规则复用聊天正文的 [parseImageUrl]，
/// 保证媒体页和消息里看到的「哪些内容算图片」完全一致。
List<String> imageUrlsInMessages(Iterable<ChatMessage> messages) =>
    mediaItemsInMessages(messages).map((item) => item.url).toList();

/// 打开全屏媒体浏览层。没有任何图片时直接返回，避免打开一个空对话框。
Future<void> showMediaViewer(
  BuildContext context, {
  required List<String> urls,
  List<MediaImageItem>? items,
  int initialIndex = 0,
}) {
  final effectiveCount = items?.length ?? urls.length;
  if (effectiveCount == 0) {
    return Future<void>.value();
  }
  final reducedMotion = MediaQuery.disableAnimationsOf(context);
  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: false,
    barrierColor: Colors.transparent,
    barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    transitionDuration: reducedMotion ? Duration.zero : Motion.effectsDefault,
    pageBuilder: (context, animation, secondaryAnimation) => MediaViewer(
      urls: urls,
      items: items,
      initialIndex: initialIndex.clamp(0, effectiveCount - 1),
    ),
    transitionBuilder: (context, animation, secondaryAnimation, child) =>
        reducedMotion
        ? child
        : FadeTransition(
            opacity: CurvedAnimation(
              parent: animation,
              curve: Motion.effectsDefaultCurve,
            ),
            child: child,
          ),
  );
}

class _MediaZoomBridge {
  void Function(double factor)? onStepZoom;
  VoidCallback? onResetZoom;
}

/// 全屏媒体浏览：整窗半透明暗幕 + 顶部居中标题胶囊 + 底部居中操作胶囊（缩小/放大/保存/关闭）。
class MediaViewer extends ConsumerStatefulWidget {
  const MediaViewer({
    required this.urls,
    this.items,
    this.initialIndex = 0,
    super.key,
  });

  final List<String> urls;
  final List<MediaImageItem>? items;
  final int initialIndex;

  @override
  ConsumerState<MediaViewer> createState() => _MediaViewerState();
}

class _MediaViewerState extends ConsumerState<MediaViewer> {
  final _zoomBridge = _MediaZoomBridge();
  final _focusNode = FocusNode(debugLabel: 'MediaViewer');
  PageController? _controller;
  late int _index = widget.initialIndex;
  final Set<String> _loadedUrls = <String>{};
  double _scale = _minViewerScale;
  bool _saving = false;
  bool _suspendedForDeepSleep = false;

  bool get _isZoomed => _scale > _zoomedThreshold;

  List<MediaImageItem> get _resolvedItems =>
      widget.items ??
      widget.urls
          .map((url) => MediaImageItem(url: url))
          .toList(growable: false);

  @override
  void dispose() {
    _focusNode.dispose();
    _controller?.dispose();
    _controller = null;
    _zoomBridge.onStepZoom = null;
    _zoomBridge.onResetZoom = null;
    super.dispose();
  }

  void _scheduleFocusRestore() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final isCurrent = ModalRoute.of(context)?.isCurrent ?? true;
      if (isCurrent && !_focusNode.hasFocus) {
        _focusNode.requestFocus();
      }
    });
  }

  void _close() {
    if (!mounted) return;
    Navigator.of(context).maybePop();
  }

  void _goTo(int index) {
    final controller = _controller;
    final total = _resolvedItems.length;
    if (controller == null ||
        !controller.hasClients ||
        index < 0 ||
        index >= total ||
        index == _index) {
      return;
    }
    if (MediaQuery.disableAnimationsOf(context)) {
      controller.jumpToPage(index);
      return;
    }
    controller.animateToPage(
      index,
      duration: Motion.effectsDefault,
      curve: Motion.effectsDefaultCurve,
    );
  }

  void _zoomIn() => _zoomBridge.onStepZoom?.call(_zoomButtonStepFactor);

  void _zoomOut() => _zoomBridge.onStepZoom?.call(1.0 / _zoomButtonStepFactor);

  void _resetZoom() => _zoomBridge.onResetZoom?.call();

  Future<void> _saveCurrentImage(MediaImageItem item) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await saveMediaImage(context, item);
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }

  String _title(AppLocalizations l10n, MediaImageItem item) {
    final name = mediaFileName(item.url);
    return name.isEmpty ? l10n.mediaViewerTitle : name;
  }

  Size _windowControlsOf(BuildContext context) {
    if (context.getInheritedWidgetOfExactType<ViewScope>() == null) {
      return Size.zero;
    }
    return ViewScope.windowControlsOf(context);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final items = _resolvedItems;
    final currentIndex = _index.clamp(0, items.length - 1);
    final currentItem = items[currentIndex];
    final scheme = Theme.of(context).colorScheme;
    if (ref.watch(isAppDeepSleepProvider)) {
      if (!_suspendedForDeepSleep) {
        _suspendedForDeepSleep = true;
        _controller?.dispose();
        _controller = null;
        _loadedUrls.clear();
        _scale = _minViewerScale;
        _scheduleFocusRestore();
      }
      return CallbackShortcuts(
        bindings: <ShortcutActivator, VoidCallback>{
          const SingleActivator(LogicalKeyboardKey.escape): _close,
        },
        child: Focus(
          focusNode: _focusNode,
          autofocus: true,
          child: Semantics(
            container: true,
            label: _title(l10n, currentItem),
            child: ColoredBox(
              key: const ValueKey('media-viewer-deep-sleep'),
              color: scheme.scrim,
            ),
          ),
        ),
      );
    }

    if (_suspendedForDeepSleep) {
      _suspendedForDeepSleep = false;
      _scheduleFocusRestore();
    }
    final controller = _controller ??= PageController(
      initialPage: currentIndex,
    );

    final currentLoaded = _loadedUrls.contains(currentItem.url);
    final hasPrevious = currentIndex > 0;
    final hasNext = currentIndex < items.length - 1;
    final canZoomOut = currentLoaded && _scale > _zoomedThreshold;
    final canZoomIn = currentLoaded && _scale < _maxViewerScale - 0.01;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final useGlass = LiquidGlassScope.of(context);
    final scrimColor = scheme.scrim.withValues(alpha: isDark ? 0.66 : 0.52);
    final windowControls = _windowControlsOf(context);
    final headerHorizontalInset = windowControls.isEmpty
        ? 16.0
        : math.max(16.0, windowControls.width + 8.0);
    final topBarHeight = math.max(Sizes.header, windowControls.height + 16.0);

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.escape): _close,
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
            _goTo(currentIndex - 1),
        const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
            _goTo(currentIndex + 1),
        const SingleActivator(LogicalKeyboardKey.equal): () {
          if (canZoomIn) _zoomIn();
        },
        const SingleActivator(LogicalKeyboardKey.add): () {
          if (canZoomIn) _zoomIn();
        },
        const SingleActivator(LogicalKeyboardKey.numpadAdd): () {
          if (canZoomIn) _zoomIn();
        },
        const SingleActivator(LogicalKeyboardKey.minus): () {
          if (canZoomOut) _zoomOut();
        },
        const SingleActivator(LogicalKeyboardKey.numpadSubtract): () {
          if (canZoomOut) _zoomOut();
        },
        const SingleActivator(LogicalKeyboardKey.digit0): () {
          if (canZoomOut) _resetZoom();
        },
      },
      child: Focus(
        focusNode: _focusNode,
        autofocus: true,
        child: Material(
          key: const ValueKey('media-viewer-backdrop'),
          color: scrimColor,
          child: Stack(
            children: [
              // 放大时锁定 PageView 翻页以便平移浏览；未放大时支持触屏/鼠标/触控板左右滑动翻页。
              Positioned.fill(
                child: SafeArea(
                  child: PageView.builder(
                    controller: controller,
                    scrollBehavior: const _MediaViewerScrollBehavior(),
                    physics: _isZoomed
                        ? const NeverScrollableScrollPhysics()
                        : null,
                    itemCount: items.length,
                    onPageChanged: (index) => setState(() {
                      _index = index;
                      _scale = _minViewerScale;
                    }),
                    itemBuilder: (context, index) {
                      final item = items[index];
                      return _ZoomableMediaPage(
                        key: ValueKey('media-page-$index'),
                        item: item,
                        topClearance: topBarHeight + 8,
                        bottomClearance: _bottomDockClearance,
                        isActive: index == currentIndex,
                        isLoaded: _loadedUrls.contains(item.url),
                        zoomBridge: index == currentIndex ? _zoomBridge : null,
                        onLoaded: () {
                          if (!mounted ||
                              _suspendedForDeepSleep ||
                              ref.read(isAppDeepSleepProvider)) {
                            return;
                          }
                          if (_loadedUrls.add(item.url)) {
                            setState(() {});
                          }
                        },
                        onSave: () => unawaited(_saveCurrentImage(item)),
                        onDismiss: _close,
                        onScaleChanged: (scale) {
                          if (index == _index &&
                              (scale - _scale).abs() > 0.005) {
                            setState(() => _scale = scale);
                          }
                        },
                      );
                    },
                  ),
                ),
              ),
              if (hasPrevious)
                Positioned(
                  left: 16,
                  top: 0,
                  bottom: 0,
                  child: SafeArea(
                    child: Center(
                      child: _ViewerNavButton(
                        glass: useGlass,
                        label: l10n.mediaPrevious,
                        icon: Icons.chevron_left_rounded,
                        onPressed: () => _goTo(currentIndex - 1),
                      ),
                    ),
                  ),
                ),
              if (hasNext)
                Positioned(
                  right: 16,
                  top: 0,
                  bottom: 0,
                  child: SafeArea(
                    child: Center(
                      child: _ViewerNavButton(
                        glass: useGlass,
                        label: l10n.mediaNext,
                        icon: Icons.chevron_right_rounded,
                        onPressed: () => _goTo(currentIndex + 1),
                      ),
                    ),
                  ),
                ),
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: SafeArea(
                  bottom: false,
                  child: SizedBox(
                    height: topBarHeight,
                    child: Stack(
                      children: [
                        // 顶栏空白区域承接窗口拖拽，处于标题胶囊下层以免遮挡交互控件。
                        const Positioned.fill(
                          child: WindowDragRegion(child: SizedBox.expand()),
                        ),
                        Positioned.fill(
                          child: ElevatedSurfaceTheme(
                            child: SurfaceScope(
                              level: SurfaceLevel.page,
                              child: Padding(
                                padding: EdgeInsets.fromLTRB(
                                  headerHorizontalInset,
                                  8,
                                  headerHorizontalInset,
                                  8,
                                ),
                                child: Center(
                                  child: _ViewerTitlePill(
                                    key: const ValueKey(
                                      'media-viewer-title-pill',
                                    ),
                                    title: _title(l10n, currentItem),
                                    counter:
                                        '${currentIndex + 1} / ${items.length}',
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              Positioned(
                left: 16,
                right: 16,
                bottom: 20,
                child: SafeArea(
                  top: false,
                  child: Center(
                    child: ElevatedSurfaceTheme(
                      child: SurfaceScope(
                        level: SurfaceLevel.page,
                        child: TonalButtonTheme(
                          glass: useGlass,
                          size: TonalButtonSize.bar,
                          child: TonalButtonGroup(
                            key: const ValueKey('media-viewer-actions-pill'),
                            size: TonalButtonSize.bar,
                            children: [
                              IconButton(
                                key: const ValueKey('media-viewer-zoom-out'),
                                onPressed: canZoomOut ? _zoomOut : null,
                                icon: Icon(
                                  Icons.zoom_out_rounded,
                                  semanticLabel: l10n.mediaZoomOut,
                                ),
                              ),
                              IconButton(
                                key: const ValueKey('media-viewer-zoom-in'),
                                onPressed: canZoomIn ? _zoomIn : null,
                                icon: Icon(
                                  Icons.zoom_in_rounded,
                                  semanticLabel: l10n.mediaZoomIn,
                                ),
                              ),
                              IconButton(
                                key: const ValueKey('media-viewer-save'),
                                onPressed: currentLoaded && !_saving
                                    ? () => unawaited(
                                        _saveCurrentImage(currentItem),
                                      )
                                    : null,
                                icon: _saving
                                    ? SizedBox.square(
                                        dimension: 18,
                                        child: ActivityIndicator(
                                          size: 18,
                                          color: scheme.onSurface,
                                        ),
                                      )
                                    : Icon(
                                        Icons.download_rounded,
                                        semanticLabel: l10n.mediaSaveImage,
                                      ),
                              ),
                              IconButton(
                                key: const ValueKey('media-viewer-close'),
                                onPressed: _close,
                                icon: Icon(
                                  Icons.close_rounded,
                                  semanticLabel: l10n.commonClose,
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
            ],
          ),
        ),
      ),
    );
  }
}

class _ViewerTitlePill extends StatelessWidget {
  const _ViewerTitlePill({
    required this.title,
    required this.counter,
    super.key,
  });

  final String title;
  final String counter;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final content = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: scheme.onSurface,
                fontSize: 13,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          const SizedBox(width: 10),
          Text(
            counter,
            key: const ValueKey('media-viewer-page-counter'),
            style: TextStyle(
              color: scheme.onSurfaceVariant,
              fontSize: 13,
              fontFeatures: tabularFigures,
            ),
          ),
        ],
      ),
    );

    if (LiquidGlassScope.of(context)) {
      return LiquidGlass(
        style: glassRegularStyleOf(context),
        borderRadius: AppRadius.full,
        shadows: menuShadowsOf(context),
        child: content,
      );
    }
    final fill = surfaceColorFor(
      floatingSurfaceLevelFor(context.prismScheme),
      context.prismScheme,
    );
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: fill,
        shape: AppShape.full,
        shadows: menuShadowsOf(context),
      ),
      child: content,
    );
  }
}

Matrix4 _zoomTransform(double scale, double tx, double ty) =>
    Matrix4(scale, 0, 0, 0, 0, scale, 0, 0, 0, 0, 1, 0, tx, ty, 0, 1);

class _ZoomableMediaPage extends StatefulWidget {
  const _ZoomableMediaPage({
    required this.item,
    required this.topClearance,
    required this.bottomClearance,
    required this.isActive,
    required this.isLoaded,
    required this.zoomBridge,
    required this.onLoaded,
    required this.onSave,
    required this.onDismiss,
    required this.onScaleChanged,
    super.key,
  });

  final MediaImageItem item;
  final double topClearance;
  final double bottomClearance;
  final bool isActive;
  final bool isLoaded;
  final _MediaZoomBridge? zoomBridge;
  final VoidCallback onLoaded;
  final VoidCallback onSave;
  final VoidCallback onDismiss;
  final ValueChanged<double> onScaleChanged;

  @override
  State<_ZoomableMediaPage> createState() => _ZoomableMediaPageState();
}

class _ZoomableMediaPageState extends State<_ZoomableMediaPage>
    with SingleTickerProviderStateMixin {
  final TransformationController _transform = TransformationController();
  final GlobalKey _imageKey = GlobalKey();
  late final AnimationController _zoomAnim = AnimationController(
    vsync: this,
    duration: Motion.effectsDefault,
  );
  Animation<Matrix4>? _matrixAnimation;
  Offset _doubleTapPosition = Offset.zero;
  double _lastReportedScale = _minViewerScale;
  bool _hasPlaceholder = false;

  // 在未放大状态下自行追踪双指捏合与触控板捏合，避免 InteractiveViewer 的
  // ScaleGestureRecognizer 抢占单指/鼠标/触控板的左右翻页滑动。
  final Map<int, Offset> _touchPointers = <int, Offset>{};
  double? _pinchStartDistance;
  double _pinchStartScale = _minViewerScale;
  double _trackpadStartScale = _minViewerScale;

  bool get _zoomed => _lastReportedScale > _zoomedThreshold;

  @override
  void initState() {
    super.initState();
    _transform.addListener(_onTransformChanged);
    _zoomAnim.addListener(() {
      final animation = _matrixAnimation;
      if (animation != null) {
        _transform.value = animation.value;
      }
    });
    _bindZoomBridge(widget.zoomBridge);
  }

  @override
  void didUpdateWidget(covariant _ZoomableMediaPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.zoomBridge != widget.zoomBridge) {
      _unbindZoomBridge(oldWidget.zoomBridge);
      _bindZoomBridge(widget.zoomBridge);
    }
    if (oldWidget.item.url != widget.item.url) {
      _hasPlaceholder = false;
    }
    if ((oldWidget.isActive && !widget.isActive) ||
        (oldWidget.isLoaded && !widget.isLoaded)) {
      _zoomAnim.stop();
      _touchPointers.clear();
      _pinchStartDistance = null;
      _transform.value = Matrix4.identity();
    }
  }

  @override
  void dispose() {
    _unbindZoomBridge(widget.zoomBridge);
    _zoomAnim.dispose();
    _transform.removeListener(_onTransformChanged);
    _transform.dispose();
    super.dispose();
  }

  void _bindZoomBridge(_MediaZoomBridge? bridge) {
    if (bridge == null) return;
    bridge.onStepZoom = _stepZoomByFactor;
    bridge.onResetZoom = _resetZoom;
  }

  void _unbindZoomBridge(_MediaZoomBridge? bridge) {
    if (bridge == null) return;
    if (bridge.onStepZoom == _stepZoomByFactor) {
      bridge.onStepZoom = null;
    }
    if (bridge.onResetZoom == _resetZoom) {
      bridge.onResetZoom = null;
    }
  }

  void _onTransformChanged() {
    final scale = _transform.value.getMaxScaleOnAxis().clamp(
      _minViewerScale,
      _maxViewerScale,
    );
    if ((scale - _lastReportedScale).abs() > 0.005) {
      _lastReportedScale = scale;
      widget.onScaleChanged(scale);
    }
  }

  Matrix4 _computeFocalZoomMatrix({
    required double targetScale,
    required Offset focalPoint,
    required Size viewportSize,
  }) {
    final clampedScale = targetScale.clamp(_minViewerScale, _maxViewerScale);
    if (clampedScale <= _zoomedThreshold) {
      return Matrix4.identity();
    }
    final current = _transform.value;
    final currentScale = current.getMaxScaleOnAxis().clamp(
      _minViewerScale,
      _maxViewerScale,
    );
    final currentTx = current.storage[12];
    final currentTy = current.storage[13];
    final ratio = clampedScale / currentScale;
    final rawTx = focalPoint.dx - ratio * (focalPoint.dx - currentTx);
    final rawTy = focalPoint.dy - ratio * (focalPoint.dy - currentTy);
    final minTx = math.min(0.0, viewportSize.width * (1.0 - clampedScale));
    final minTy = math.min(0.0, viewportSize.height * (1.0 - clampedScale));
    return _zoomTransform(
      clampedScale,
      rawTx.clamp(minTx, 0.0),
      rawTy.clamp(minTy, 0.0),
    );
  }

  void _applyMatrix(Matrix4 target, {required bool animate}) {
    _zoomAnim.stop();
    if (!animate || MediaQuery.disableAnimationsOf(context)) {
      _transform.value = target;
      return;
    }
    _matrixAnimation = Matrix4Tween(begin: _transform.value, end: target)
        .animate(
          CurvedAnimation(parent: _zoomAnim, curve: Motion.effectsDefaultCurve),
        );
    _zoomAnim.forward(from: 0);
  }

  void _stepZoomByFactor(double factor) {
    if (!widget.isLoaded) return;
    final renderBox = context.findRenderObject() as RenderBox?;
    final size = renderBox?.size ?? Size.zero;
    if (size.isEmpty) return;
    final currentScale = _transform.value.getMaxScaleOnAxis().clamp(
      _minViewerScale,
      _maxViewerScale,
    );
    var nextScale = (currentScale * factor).clamp(
      _minViewerScale,
      _maxViewerScale,
    );
    if (factor < 1.0 && nextScale <= 1.08) {
      nextScale = _minViewerScale;
    }
    final target = nextScale <= _zoomedThreshold
        ? Matrix4.identity()
        : _computeFocalZoomMatrix(
            targetScale: nextScale,
            focalPoint: Offset(size.width / 2.0, size.height / 2.0),
            viewportSize: size,
          );
    _applyMatrix(target, animate: true);
  }

  void _resetZoom() {
    if (!widget.isLoaded) return;
    _applyMatrix(Matrix4.identity(), animate: true);
  }

  void _handleDoubleTap() {
    final renderBox = context.findRenderObject() as RenderBox?;
    final size = renderBox?.size ?? Size.zero;
    if (size.isEmpty) return;
    final target = _zoomed
        ? Matrix4.identity()
        : _computeFocalZoomMatrix(
            targetScale: _doubleTapViewerScale,
            focalPoint: _doubleTapPosition,
            viewportSize: size,
          );
    _applyMatrix(target, animate: true);
  }

  void _handleTapUp(TapUpDetails details) {
    if (_zoomed) {
      return;
    }
    final imageBox = _imageKey.currentContext?.findRenderObject() as RenderBox?;
    if ((widget.isLoaded || _hasPlaceholder) &&
        imageBox != null &&
        imageBox.hasSize) {
      final local = imageBox.globalToLocal(details.globalPosition);
      if (imageBox.paintBounds.contains(local)) {
        return;
      }
    }
    widget.onDismiss();
  }

  void _handlePointerDown(PointerDownEvent event) {
    if (!widget.isLoaded || _zoomed || event.kind != PointerDeviceKind.touch) {
      return;
    }
    _touchPointers[event.pointer] = event.localPosition;
    if (_touchPointers.length == 2) {
      final points = _touchPointers.values.toList(growable: false);
      _pinchStartDistance = (points[0] - points[1]).distance;
      _pinchStartScale = _transform.value.getMaxScaleOnAxis().clamp(
        _minViewerScale,
        _maxViewerScale,
      );
    }
  }

  void _handlePointerMove(PointerMoveEvent event) {
    if (!widget.isLoaded || !_touchPointers.containsKey(event.pointer)) {
      return;
    }
    _touchPointers[event.pointer] = event.localPosition;
    final startDistance = _pinchStartDistance;
    if (_touchPointers.length < 2 ||
        startDistance == null ||
        startDistance <= 1.0) {
      return;
    }
    final renderBox = context.findRenderObject() as RenderBox?;
    final size = renderBox?.size ?? Size.zero;
    if (size.isEmpty) return;
    final points = _touchPointers.values.toList(growable: false);
    final distance = (points[0] - points[1]).distance;
    final targetScale = (_pinchStartScale * (distance / startDistance)).clamp(
      _minViewerScale,
      _maxViewerScale,
    );
    if (targetScale > _zoomedThreshold) {
      final focal = (points[0] + points[1]) / 2.0;
      _applyMatrix(
        _computeFocalZoomMatrix(
          targetScale: targetScale,
          focalPoint: focal,
          viewportSize: size,
        ),
        animate: false,
      );
    }
  }

  void _handlePointerEnd(PointerEvent event) {
    _touchPointers.remove(event.pointer);
    if (_touchPointers.length < 2) {
      _pinchStartDistance = null;
    }
  }

  void _handlePanZoomStart(PointerPanZoomStartEvent event) {
    _trackpadStartScale = _transform.value.getMaxScaleOnAxis().clamp(
      _minViewerScale,
      _maxViewerScale,
    );
  }

  void _handlePanZoomUpdate(PointerPanZoomUpdateEvent event) {
    if (!widget.isLoaded || _zoomed) {
      return;
    }
    if ((event.scale - 1.0).abs() <= 0.02) {
      return;
    }
    final renderBox = context.findRenderObject() as RenderBox?;
    final size = renderBox?.size ?? Size.zero;
    if (size.isEmpty) return;
    final targetScale = (_trackpadStartScale * event.scale).clamp(
      _minViewerScale,
      _maxViewerScale,
    );
    if (targetScale > _zoomedThreshold) {
      _applyMatrix(
        _computeFocalZoomMatrix(
          targetScale: targetScale,
          focalPoint: event.localPosition,
          viewportSize: size,
        ),
        animate: false,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final imageContent = Center(
      child: RemoteImage(
        key: _imageKey,
        url: widget.item.url,
        channelId: widget.item.channelId,
        foregroundColor: _viewerScrimForeground,
        progressiveThumbnail: true,
        onLoaded: widget.onLoaded,
        onPlaceholderChanged: (visible) {
          if (mounted && _hasPlaceholder != visible) {
            setState(() => _hasPlaceholder = visible);
          }
        },
      ),
    );
    final interactiveViewer = InteractiveViewer(
      key: ValueKey('media-interactive-${widget.item.url}'),
      transformationController: _transform,
      minScale: _minViewerScale,
      maxScale: _maxViewerScale,
      panEnabled: widget.isLoaded && _zoomed,
      scaleEnabled: widget.isLoaded,
      child: _zoomed ? imageContent : const SizedBox.expand(),
    );

    return Padding(
      padding: EdgeInsets.fromLTRB(
        16,
        widget.topClearance,
        16,
        widget.bottomClearance,
      ),
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: _handlePointerDown,
        onPointerMove: _handlePointerMove,
        onPointerUp: _handlePointerEnd,
        onPointerCancel: _handlePointerEnd,
        onPointerPanZoomStart: _handlePanZoomStart,
        onPointerPanZoomUpdate: _handlePanZoomUpdate,
        child: ContextMenuRegion(
          menuItems: widget.isLoaded
              ? [
                  PopupMenuItem(
                    label: l10n.commonSave,
                    onPressed: widget.onSave,
                  ),
                ]
              : null,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: _zoomed ? null : _handleTapUp,
            onDoubleTapDown: widget.isLoaded
                ? (details) => _doubleTapPosition = details.localPosition
                : null,
            onDoubleTap: widget.isLoaded ? _handleDoubleTap : null,
            child: _zoomed
                ? interactiveViewer
                : Stack(
                    fit: StackFit.expand,
                    children: [
                      IgnorePointer(child: interactiveViewer),
                      imageContent,
                    ],
                  ),
          ),
        ),
      ),
    );
  }
}

class _ViewerNavButton extends StatelessWidget {
  const _ViewerNavButton({
    required this.glass,
    required this.label,
    required this.icon,
    required this.onPressed,
  });

  final bool glass;
  final String label;
  final IconData icon;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return ElevatedSurfaceTheme(
      child: SurfaceScope(
        level: SurfaceLevel.page,
        child: TonalButtonTheme(
          glass: glass,
          size: TonalButtonSize.bar,
          child: ElasticButton(
            child: IconButton(
              onPressed: onPressed,
              icon: Icon(icon, size: IconSizes.standard, semanticLabel: label),
            ),
          ),
        ),
      ),
    );
  }
}
