import 'dart:async' show unawaited;
import 'dart:io';
import 'dart:math' as math;

import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart'
    hide
        ButtonStyle,
        FilledButton,
        IconButton,
        OutlinedButton,
        Switch,
        TextButton;
import 'package:path_provider/path_provider.dart';

import '../../../core/image_host.dart';
import '../../../core/models.dart';
import '../../../core/notices.dart';
import '../../../core/platform/file_export.dart';
import '../../../core/providers.dart';
import '../../../l10n/app_localizations.dart';
import '../../../theme/app_theme.dart';
import '../../../widgets/prism.dart';
import '../../../widgets/remote_image.dart';
import 'message_content.dart';

/// 全屏浏览层的底色。图片浏览固定用深色底：图片本身的亮暗不可控，只有深底能
/// 保证任何一张图都不会和界面融为一体，所以这里不跟随主题的明暗。
const Color _viewerBackground = Color(0xFF0B0F0E);
const Color _viewerForeground = Colors.white;
const Color _viewerMutedForeground = Color(0xB3FFFFFF);

const double _minViewerScale = 1.0;
const double _maxViewerScale = 5.0;
const double _doubleTapViewerScale = 2.5;
const double _zoomedThreshold = 1.01;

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

/// 图片地址末段文件名，作为浏览层的标题；地址没有文件名时退回空串。
String mediaFileName(String url) {
  final tsRef = parseTsFileImageRef(url);
  if (tsRef != null) {
    final segments = tsRef.remotePath
        .split('/')
        .where((segment) => segment.isNotEmpty)
        .toList();
    return segments.isEmpty ? '' : segments.last;
  }
  final uri = Uri.tryParse(url);
  final segments = uri == null
      ? const <String>[]
      : uri.pathSegments.where((segment) => segment.isNotEmpty).toList();
  if (segments.isEmpty) {
    return '';
  }
  return segments.last;
}

/// 根据图片 URL 与实际字节魔数推导导出时的建议文件名。
@visibleForTesting
String suggestedMediaExportFileName(String url, Uint8List bytes) {
  final raw = mediaFileName(url).replaceAll(RegExp(r'[/\\:\x00-\x1F\x7F]'), '');
  final base = raw.trim().isEmpty ? 'image' : raw.trim();
  if (RegExp(
    r'\.(?:png|jpe?g|gif|webp|avif)$',
    caseSensitive: false,
  ).hasMatch(base)) {
    return base;
  }
  final ext = _detectImageExtension(bytes);
  return ext == null ? base : '$base.$ext';
}

String? _detectImageExtension(Uint8List bytes) {
  if (bytes.length >= 8 &&
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4E &&
      bytes[3] == 0x47 &&
      bytes[4] == 0x0D &&
      bytes[5] == 0x0A &&
      bytes[6] == 0x1A &&
      bytes[7] == 0x0A) {
    return 'png';
  }
  if (bytes.length >= 3 &&
      bytes[0] == 0xFF &&
      bytes[1] == 0xD8 &&
      bytes[2] == 0xFF) {
    return 'jpg';
  }
  if (bytes.length >= 6 &&
      bytes[0] == 0x47 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x38 &&
      (bytes[4] == 0x37 || bytes[4] == 0x39) &&
      bytes[5] == 0x61) {
    return 'gif';
  }
  if (bytes.length >= 12 &&
      bytes[0] == 0x52 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x46 &&
      bytes[8] == 0x57 &&
      bytes[9] == 0x45 &&
      bytes[10] == 0x42 &&
      bytes[11] == 0x50) {
    return 'webp';
  }
  return null;
}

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
    barrierColor: Colors.black,
    barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    transitionDuration: reducedMotion
        ? Duration.zero
        : const Duration(milliseconds: 180),
    pageBuilder: (context, animation, secondaryAnimation) => MediaViewer(
      urls: urls,
      items: items,
      initialIndex: initialIndex.clamp(0, effectiveCount - 1),
    ),
    transitionBuilder: (context, animation, secondaryAnimation, child) =>
        reducedMotion
        ? child
        : FadeTransition(opacity: animation, child: child),
  );
}

/// 全屏媒体浏览：顶部标题栏 + 保存图片 + 缩放平移 + 桌面键盘切换与 Esc 关闭。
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
  late final PageController _controller = PageController(
    initialPage: widget.initialIndex,
  );
  late int _index = widget.initialIndex;
  final Set<String> _loadedUrls = <String>{};
  bool _isZoomed = false;
  bool _saving = false;

  List<MediaImageItem> get _resolvedItems =>
      widget.items ??
      widget.urls
          .map((url) => MediaImageItem(url: url))
          .toList(growable: false);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _close() => Navigator.of(context).maybePop();

  void _goTo(int index) {
    final total = _resolvedItems.length;
    if (index < 0 || index >= total || index == _index) {
      return;
    }
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.jumpToPage(index);
      return;
    }
    _controller.animateToPage(
      index,
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOutCubic,
    );
  }

  Future<Uint8List> _readCurrentImageBytes(MediaImageItem item) async {
    final tsRef = parseTsFileImageRef(item.url);
    if (tsRef != null) {
      if (item.channelId == null || tsRef.channelId != item.channelId) {
        throw const CoreError.fileNotFound();
      }
      return ref
          .read(coreSessionProvider)
          .fetchChannelImage(
            channelId: item.channelId!,
            remotePath: tsRef.remotePath,
          );
    }
    final approved = ref
        .read(externalImageApprovalsProvider)
        .contains(item.url.trim());
    try {
      return await fetchImage(
        url: item.url,
        allowUntrustedNetwork: approved,
        bypassNegativeCache: false,
      );
    } on CoreError_ExternalImageConfirmationRequired {
      if (!mounted) rethrow;
      final confirmed = await showExternalImageConfirmDialog(
        context,
        url: item.url.trim(),
      );
      if (!confirmed || !mounted) {
        throw const CoreError.transferCancelled();
      }
      ref.read(externalImageApprovalsProvider.notifier).approve(item.url);
      return fetchImage(
        url: item.url,
        allowUntrustedNetwork: true,
        bypassNegativeCache: true,
      );
    }
  }

  Future<void> _saveCurrentImage(MediaImageItem item) async {
    if (_saving) return;
    final l10n = AppLocalizations.of(context);
    final export = ref.read(fileExportProvider);
    setState(() => _saving = true);
    Directory? tempDir;
    try {
      final bytes = await _readCurrentImageBytes(item);
      if (bytes.isEmpty) return;
      final suggestedName = suggestedMediaExportFileName(item.url, bytes);
      final root = await getTemporaryDirectory();
      tempDir = await Directory(root.path).createTemp('flspeak-media-');
      final tempFile = File('${tempDir.path}/image');
      await tempFile.writeAsBytes(bytes, flush: true);
      final saved = await export(tempFile.path, suggestedName);
      if (saved && mounted) {
        ref
            .read(noticeCenterProvider.notifier)
            .show(l10n.mediaSaveSuccess, tone: NoticeTone.info);
      }
    } on CoreError {
      if (mounted) {
        ref.read(noticeCenterProvider.notifier).show(l10n.mediaSaveFailed);
      }
    } on Exception {
      if (mounted) {
        ref.read(noticeCenterProvider.notifier).show(l10n.mediaSaveFailed);
      }
    } finally {
      if (tempDir != null) {
        try {
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        } on FileSystemException {
          // Best-effort temp cleanup.
        }
      }
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }

  String _title(AppLocalizations l10n, MediaImageItem item) {
    final name = mediaFileName(item.url);
    return name.isEmpty ? l10n.mediaViewerTitle : name;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final items = _resolvedItems;
    final currentIndex = _index.clamp(0, items.length - 1);
    final currentItem = items[currentIndex];
    final currentLoaded = _loadedUrls.contains(currentItem.url);
    final hasPrevious = currentIndex > 0;
    final hasNext = currentIndex < items.length - 1;

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.escape): _close,
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
            _goTo(currentIndex - 1),
        const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
            _goTo(currentIndex + 1),
      },
      child: Focus(
        autofocus: true,
        child: Material(
          color: _viewerBackground,
          child: SafeArea(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  height: Sizes.header,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: Row(
                      children: [
                        ElasticButton(
                          child: IconButton(
                            onPressed: _close,
                            style: ButtonStyle.from(
                              minimumSize: const Size(Sizes.touch, Sizes.touch),
                              foregroundColor: _viewerForeground,
                            ),
                            icon: Icon(
                              Icons.close_rounded,
                              size: IconSizes.standard,
                              semanticLabel: l10n.commonClose,
                            ),
                          ),
                        ),
                        const SizedBox(width: 4),
                        Expanded(
                          child: Text(
                            _title(l10n, currentItem),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: _viewerForeground,
                              fontSize: 14,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          '${currentIndex + 1} / ${items.length}',
                          key: const ValueKey('media-viewer-page-counter'),
                          style: const TextStyle(
                            color: _viewerMutedForeground,
                            fontSize: 14,
                            fontFeatures: tabularFigures,
                          ),
                        ),
                        const SizedBox(width: 4),
                        ElasticButton(
                          child: IconButton(
                            key: const ValueKey('media-viewer-save'),
                            onPressed: currentLoaded && !_saving
                                ? () =>
                                      unawaited(_saveCurrentImage(currentItem))
                                : null,
                            style: ButtonStyle.from(
                              minimumSize: const Size(Sizes.touch, Sizes.touch),
                              foregroundColor: _viewerForeground,
                            ),
                            icon: _saving
                                ? const SizedBox.square(
                                    dimension: 18,
                                    child: ActivityIndicator(
                                      size: 18,
                                      color: _viewerForeground,
                                    ),
                                  )
                                : Icon(
                                    Icons.download_rounded,
                                    size: IconSizes.standard,
                                    semanticLabel: l10n.mediaSaveImage,
                                  ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                Expanded(
                  child: Stack(
                    children: [
                      // 点按空白处关闭挂在 PageView 外层；放大时锁定 PageView 翻页以便平移浏览。
                      Positioned.fill(
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: _isZoomed ? null : _close,
                          child: PageView.builder(
                            controller: _controller,
                            physics: _isZoomed
                                ? const NeverScrollableScrollPhysics()
                                : null,
                            itemCount: items.length,
                            onPageChanged: (index) => setState(() {
                              _index = index;
                              _isZoomed = false;
                            }),
                            itemBuilder: (context, index) => _ZoomableMediaPage(
                              key: ValueKey('media-page-$index'),
                              item: items[index],
                              isActive: index == currentIndex,
                              isLoaded: _loadedUrls.contains(items[index].url),
                              onLoaded: () {
                                final url = items[index].url;
                                if (mounted && _loadedUrls.add(url)) {
                                  setState(() {});
                                }
                              },
                              onZoomChanged: (zoomed) {
                                if (index == _index && zoomed != _isZoomed) {
                                  setState(() => _isZoomed = zoomed);
                                }
                              },
                            ),
                          ),
                        ),
                      ),
                      if (hasPrevious)
                        Positioned(
                          left: 16,
                          top: 0,
                          bottom: 0,
                          child: Center(
                            child: _ViewerNavButton(
                              label: l10n.mediaPrevious,
                              icon: Icons.chevron_left_rounded,
                              onPressed: () => _goTo(currentIndex - 1),
                            ),
                          ),
                        ),
                      if (hasNext)
                        Positioned(
                          right: 16,
                          top: 0,
                          bottom: 0,
                          child: Center(
                            child: _ViewerNavButton(
                              label: l10n.mediaNext,
                              icon: Icons.chevron_right_rounded,
                              onPressed: () => _goTo(currentIndex + 1),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

Matrix4 _zoomTransform(double scale, double tx, double ty) =>
    Matrix4(scale, 0, 0, 0, 0, scale, 0, 0, 0, 0, 1, 0, tx, ty, 0, 1);

class _ZoomableMediaPage extends StatefulWidget {
  const _ZoomableMediaPage({
    required this.item,
    required this.isActive,
    required this.isLoaded,
    required this.onLoaded,
    required this.onZoomChanged,
    super.key,
  });

  final MediaImageItem item;
  final bool isActive;
  final bool isLoaded;
  final VoidCallback onLoaded;
  final ValueChanged<bool> onZoomChanged;

  @override
  State<_ZoomableMediaPage> createState() => _ZoomableMediaPageState();
}

class _ZoomableMediaPageState extends State<_ZoomableMediaPage>
    with SingleTickerProviderStateMixin {
  final TransformationController _transform = TransformationController();
  late final AnimationController _zoomAnim = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 180),
  );
  Animation<Matrix4>? _matrixAnimation;
  Offset _doubleTapPosition = Offset.zero;
  bool _zoomed = false;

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
  }

  @override
  void didUpdateWidget(covariant _ZoomableMediaPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if ((oldWidget.isActive && !widget.isActive) ||
        (oldWidget.isLoaded && !widget.isLoaded)) {
      _zoomAnim.stop();
      _transform.value = Matrix4.identity();
    }
  }

  @override
  void dispose() {
    _zoomAnim.dispose();
    _transform.removeListener(_onTransformChanged);
    _transform.dispose();
    super.dispose();
  }

  void _onTransformChanged() {
    final scale = _transform.value.getMaxScaleOnAxis();
    final nextZoomed = scale > _zoomedThreshold;
    if (nextZoomed != _zoomed) {
      _zoomed = nextZoomed;
      widget.onZoomChanged(_zoomed);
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
    _matrixAnimation = Matrix4Tween(
      begin: _transform.value,
      end: target,
    ).animate(CurvedAnimation(parent: _zoomAnim, curve: Curves.easeOutCubic));
    _zoomAnim.forward(from: 0);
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

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {},
        onDoubleTapDown: widget.isLoaded
            ? (details) => _doubleTapPosition = details.localPosition
            : null,
        onDoubleTap: widget.isLoaded ? _handleDoubleTap : null,
        child: InteractiveViewer(
          key: ValueKey('media-interactive-${widget.item.url}'),
          transformationController: _transform,
          minScale: _minViewerScale,
          maxScale: _maxViewerScale,
          panEnabled: widget.isLoaded && _zoomed,
          scaleEnabled: widget.isLoaded,
          child: Center(
            child: RemoteImage(
              url: widget.item.url,
              channelId: widget.item.channelId,
              foregroundColor: _viewerForeground,
              onLoaded: widget.onLoaded,
            ),
          ),
        ),
      ),
    );
  }
}

class _ViewerNavButton extends StatelessWidget {
  const _ViewerNavButton({
    required this.label,
    required this.icon,
    required this.onPressed,
  });

  final String label;
  final IconData icon;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: _viewerForeground.withValues(alpha: 0.16),
      shape: const CircleBorder(),
      clipBehavior: Clip.antiAlias,
      child: SizedBox.square(
        dimension: 48,
        child: ElasticButton(
          child: IconButton(
            onPressed: onPressed,
            padding: EdgeInsets.zero,
            style: ButtonStyle.from(
              foregroundColor: _viewerForeground,
              minimumSize: const Size(48, 48),
            ),
            icon: Icon(icon, size: IconSizes.standard, semanticLabel: label),
          ),
        ),
      ),
    );
  }
}
