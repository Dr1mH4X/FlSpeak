import 'dart:async';
import 'dart:ui' as ui;

import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter/foundation.dart'
    show
        DiagnosticsNode,
        DiagnosticsProperty,
        SynchronousFuture,
        Uint8List,
        immutable;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart'
    hide ButtonStyle, SelectableText, TextButton;

import '../core/image_host.dart';
import '../core/models.dart';
import '../core/providers.dart';
import '../l10n/app_localizations.dart';
import '../theme/app_theme.dart';
import 'external_url_confirm_dialog.dart';
import 'prism.dart';
import 'progress_ring.dart';

typedef ExternalImageApprovalScope = ({
  bool connected,
  String? serverId,
  int connectionEpoch,
  int? channelId,
  ChatScope chatScope,
  String? directRecipientUid,
});

/// 仅在当前会话视图内存中保存用户显式确认加载的外部图片 URL；
/// 切换频道、聊天范围、私聊对象或断线重连时由工作区更新作用域并立即清空。
final externalImageApprovalsProvider =
    NotifierProvider<ExternalImageApprovalsController, Set<String>>(
      ExternalImageApprovalsController.new,
    );

class ExternalImageApprovalsController extends Notifier<Set<String>> {
  ExternalImageApprovalScope? _activeScope;

  @override
  Set<String> build() => const <String>{};

  /// 更新当前活跃视图作用域；任一会话维度变化立即清空临时确认记录。
  void setActiveScope(ExternalImageApprovalScope scope) {
    if (_activeScope == scope) {
      return;
    }
    _activeScope = scope;
    if (state.isNotEmpty) {
      state = const <String>{};
    }
  }

  void approve(String url) {
    final normalized = url.trim();
    if (normalized.isEmpty || state.contains(normalized)) {
      return;
    }
    state = <String>{...state, normalized};
  }
}

/// 弹出外部图片加载确认对话框：展示完整 URL（点击链接即复制），提供取消与加载图片操作。
Future<bool> showExternalImageConfirmDialog(
  BuildContext context, {
  required String url,
}) {
  final l10n = AppLocalizations.of(context);
  return showExternalUrlConfirmDialog(
    context,
    title: l10n.chatExternalImageConfirmTitle,
    url: url,
    confirmLabel: l10n.chatExternalImageConfirmLoad,
    urlKey: const ValueKey('external-image-url'),
    cancelKey: const ValueKey('external-image-cancel'),
    confirmKey: const ValueKey('external-image-load'),
  );
}

class _SharedImageTransfer {
  _SharedImageTransfer(
    Stream<CoreImageTransferEvent> stream, {
    required this.onDone,
  }) {
    unawaited(_consume(stream));
  }

  final VoidCallback onDone;
  final Completer<Uint8List> _completer = Completer<Uint8List>();
  final List<void Function(ImageChunkEvent)> _progressListeners = [];
  ImageChunkEvent? _lastProgress;
  Uint8List? _downloaded;

  Future<void> _consume(Stream<CoreImageTransferEvent> stream) async {
    try {
      await for (final event in stream) {
        switch (event) {
          case CoreImageTransferEvent_Progress(
            :final transferred,
            :final total,
          ):
            final chunk = ImageChunkEvent(
              cumulativeBytesLoaded: transferred,
              expectedTotalBytes: total,
            );
            _lastProgress = chunk;
            for (final listener in List.of(_progressListeners)) {
              listener(chunk);
            }
          case CoreImageTransferEvent_Downloaded(:final bytes):
            _downloaded = bytes;
          case CoreImageTransferEvent_Uploaded():
            break;
          case CoreImageTransferEvent_Failed(:final error):
            if (!_completer.isCompleted) {
              _completer.completeError(error, StackTrace.current);
            }
            return;
        }
      }
      if (!_completer.isCompleted) {
        final bytes = _downloaded;
        if (bytes != null) {
          _completer.complete(bytes);
        } else {
          _completer.completeError(
            const CoreError.internal(
              message: 'Image download stream ended without bytes',
            ),
          );
        }
      }
    } on Object catch (error, stackTrace) {
      if (!_completer.isCompleted) {
        _completer.completeError(error, stackTrace);
      }
    } finally {
      onDone();
    }
  }

  Future<Uint8List> get future => _completer.future;

  void Function() subscribeProgress(void Function(ImageChunkEvent) onProgress) {
    _progressListeners.add(onProgress);
    final last = _lastProgress;
    if (last != null) {
      onProgress(last);
    }
    return () => _progressListeners.remove(onProgress);
  }
}

/// 深色半透明渐进叠层前景，确保在明/暗主题及亮/暗缩略图上都保持高对比度。
const Color _progressiveOverlayForeground = Colors.white;

const int _maxTrackedPreviewUrls = 256;

typedef _HttpTransferKey = ({String url, bool allowUntrustedNetwork});

final Map<_HttpTransferKey, _SharedImageTransfer> _inFlightHttp = {};
final Map<_ChannelTransferKey, _SharedImageTransfer> _inFlightChannel = {};
final Map<String, Set<ImageProvider<Object>>> _thumbnailPreviewCacheKeys = {};

void _trackThumbnailPreviewProvider(
  String originalUrl,
  ImageProvider<Object> effectiveProvider,
) {
  final key = originalUrl.trim();
  final providers =
      _thumbnailPreviewCacheKeys.remove(key) ?? <ImageProvider<Object>>{};
  providers.add(effectiveProvider);
  _thumbnailPreviewCacheKeys[key] = providers;
  if (_thumbnailPreviewCacheKeys.length > _maxTrackedPreviewUrls) {
    _thumbnailPreviewCacheKeys.remove(_thumbnailPreviewCacheKeys.keys.first);
  }
}

/// 原图落盘后清退同 URL 预览位的 Flutter 内存缓存条（不主动刷新已挂载视图），
/// 使同会话内后续新挂载或重建直接命中本地 `p_` 缓存。
void markRemoteOriginalCached(String originalUrl) {
  final key = originalUrl.trim();
  final providers = _thumbnailPreviewCacheKeys.remove(key);
  if (providers == null) {
    return;
  }
  for (final provider in providers) {
    unawaited(provider.evict());
  }
}

_SharedImageTransfer? _findInFlightHttpTransfer(
  String url, {
  required bool allowUntrustedNetwork,
}) =>
    _inFlightHttp[(url: url, allowUntrustedNetwork: allowUntrustedNetwork)] ??
    (allowUntrustedNetwork
        ? _inFlightHttp[(url: url, allowUntrustedNetwork: false)]
        : null);

typedef _ChannelTransferKey = ({
  int coreId,
  String? serverId,
  int connectionEpoch,
  int channelId,
  String remotePath,
});

_SharedImageTransfer _sharedHttpTransfer(
  String url, {
  required bool allowUntrustedNetwork,
  required bool bypassNegativeCache,
  bool evictThumbnailPreviews = false,
}) {
  final transferKey = (url: url, allowUntrustedNetwork: allowUntrustedNetwork);
  final existing = _inFlightHttp[transferKey];
  if (existing != null) {
    if (evictThumbnailPreviews && deriveCloudThumbnailUrl(url) != null) {
      unawaited(
        existing.future.then(
          (_) => markRemoteOriginalCached(url),
          onError: (_, _) {},
        ),
      );
    }
    return existing;
  }
  late final _SharedImageTransfer transfer;
  transfer = _SharedImageTransfer(
    fetchImageStream(
      url: url,
      allowUntrustedNetwork: allowUntrustedNetwork,
      bypassNegativeCache: bypassNegativeCache,
    ),
    onDone: () {
      if (identical(_inFlightHttp[transferKey], transfer)) {
        _inFlightHttp.remove(transferKey);
      }
    },
  );
  _inFlightHttp[transferKey] = transfer;
  if (evictThumbnailPreviews && deriveCloudThumbnailUrl(url) != null) {
    unawaited(
      transfer.future.then(
        (_) => markRemoteOriginalCached(url),
        onError: (_, _) {},
      ),
    );
  }
  return transfer;
}

_SharedImageTransfer _sharedChannelTransfer(ChannelFileImageProvider key) {
  final transferKey = (
    coreId: identityHashCode(key.core),
    serverId: key.serverId,
    connectionEpoch: key.connectionEpoch,
    channelId: key.channelId,
    remotePath: key.remotePath,
  );
  final existing = _inFlightChannel[transferKey];
  if (existing != null) {
    return existing;
  }
  late final _SharedImageTransfer transfer;
  transfer = _SharedImageTransfer(
    key.core.fetchChannelImageStream(
      channelId: key.channelId,
      remotePath: key.remotePath,
    ),
    onDone: () {
      if (identical(_inFlightChannel[transferKey], transfer)) {
        _inFlightChannel.remove(transferKey);
      }
    },
  );
  _inFlightChannel[transferKey] = transfer;
  return transfer;
}

/// 基于 URL 值键的远端图片 Provider：经 Rust 受控抓取流输出进度，并与同 URL 并发视图共享单飞请求；
/// 可选指定 `preferCachedUrl`（先读本地磁盘缓存，零外连）与 `fallbackUrl`（主地址失败时回退）。
@immutable
class RemoteUrlImageProvider extends ImageProvider<RemoteUrlImageProvider> {
  const RemoteUrlImageProvider(
    this.url, {
    this.fallbackUrl,
    this.preferCachedUrl,
    this.scale = 1.0,
    this.allowUntrustedNetwork = false,
    this.bypassNegativeCache = false,
  });

  final String url;
  final String? fallbackUrl;
  final String? preferCachedUrl;
  final double scale;
  final bool allowUntrustedNetwork;
  final bool bypassNegativeCache;

  @override
  Future<RemoteUrlImageProvider> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<RemoteUrlImageProvider>(this);

  @override
  ImageStreamCompleter loadImage(
    RemoteUrlImageProvider key,
    ImageDecoderCallback decode,
  ) {
    final chunkEvents = StreamController<ImageChunkEvent>();
    Future<ui.Codec> decodeBytes(Uint8List bytes) async {
      final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      return decode(buffer);
    }

    Future<ui.Codec> loadUrl(
      String targetUrl, {
      required bool evictThumbnailPreviews,
    }) async {
      final transfer = _sharedHttpTransfer(
        targetUrl,
        allowUntrustedNetwork: key.allowUntrustedNetwork,
        bypassNegativeCache: key.bypassNegativeCache,
        evictThumbnailPreviews: evictThumbnailPreviews,
      );
      final unsubscribe = transfer.subscribeProgress((event) {
        if (!chunkEvents.isClosed) {
          chunkEvents.add(event);
        }
      });
      try {
        final bytes = await transfer.future;
        return await decodeBytes(bytes);
      } finally {
        unsubscribe();
      }
    }

    Future<ui.Codec> load() async {
      try {
        final preferCached = key.preferCachedUrl;
        if (preferCached != null) {
          final cachedBytes = await loadCachedImage(url: preferCached);
          if (cachedBytes != null && cachedBytes.isNotEmpty) {
            try {
              return await decodeBytes(cachedBytes);
            } on Object {
              // 仅在本地缓存字节解码失败时回落常规加载链。
            }
          }
        }
        try {
          return await loadUrl(
            key.url,
            evictThumbnailPreviews: key.preferCachedUrl == null,
          );
        } on Object catch (error) {
          final fallback = key.fallbackUrl;
          if (error is CoreError_ExternalImageConfirmationRequired ||
              fallback == null ||
              fallback == key.url) {
            rethrow;
          }
          return await loadUrl(fallback, evictThumbnailPreviews: false);
        }
      } finally {
        await chunkEvents.close();
      }
    }

    return MultiFrameImageStreamCompleter(
      codec: load(),
      chunkEvents: chunkEvents.stream,
      scale: key.scale,
      debugLabel: key.url,
      informationCollector: () => <DiagnosticsNode>[
        DiagnosticsProperty<ImageProvider>('Image provider', this),
        DiagnosticsProperty<RemoteUrlImageProvider>('Image key', key),
      ],
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is RemoteUrlImageProvider &&
          other.url == url &&
          other.fallbackUrl == fallbackUrl &&
          other.preferCachedUrl == preferCachedUrl &&
          other.scale == scale &&
          other.allowUntrustedNetwork == allowUntrustedNetwork;

  @override
  int get hashCode => Object.hash(
    url,
    fallbackUrl,
    preferCachedUrl,
    scale,
    allowUntrustedNetwork,
  );
}

/// 绑定连接周期与频道 ID 的 `tsfile://` 图片 Provider。
@immutable
class ChannelFileImageProvider extends ImageProvider<ChannelFileImageProvider> {
  const ChannelFileImageProvider({
    required this.core,
    required this.serverId,
    required this.connectionEpoch,
    required this.channelId,
    required this.remotePath,
    this.scale = 1.0,
  });

  final CoreSession core;
  final String? serverId;
  final int connectionEpoch;
  final int channelId;
  final String remotePath;
  final double scale;

  @override
  Future<ChannelFileImageProvider> obtainKey(
    ImageConfiguration configuration,
  ) => SynchronousFuture<ChannelFileImageProvider>(this);

  @override
  ImageStreamCompleter loadImage(
    ChannelFileImageProvider key,
    ImageDecoderCallback decode,
  ) {
    final chunkEvents = StreamController<ImageChunkEvent>();
    Future<ui.Codec> load() async {
      final transfer = _sharedChannelTransfer(key);
      final unsubscribe = transfer.subscribeProgress((event) {
        if (!chunkEvents.isClosed) {
          chunkEvents.add(event);
        }
      });
      try {
        final bytes = await transfer.future;
        final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
        return await decode(buffer);
      } finally {
        unsubscribe();
        await chunkEvents.close();
      }
    }

    return MultiFrameImageStreamCompleter(
      codec: load(),
      chunkEvents: chunkEvents.stream,
      scale: key.scale,
      debugLabel: 'tsfile://${key.channelId}${key.remotePath}',
      informationCollector: () => <DiagnosticsNode>[
        DiagnosticsProperty<ImageProvider>('Image provider', this),
        DiagnosticsProperty<ChannelFileImageProvider>('Image key', key),
      ],
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ChannelFileImageProvider &&
          identical(other.core, core) &&
          other.serverId == serverId &&
          other.connectionEpoch == connectionEpoch &&
          other.channelId == channelId &&
          other.remotePath == remotePath &&
          other.scale == scale;

  @override
  int get hashCode => Object.hash(
    identityHashCode(core),
    serverId,
    connectionEpoch,
    channelId,
    remotePath,
    scale,
  );
}

/// 聊天、媒体墙和浏览层的图片统一经过 Rust 的地址及传输限制。
///
/// 对 `tsfile://` 引用严格要求 `channelId` 与引用自身频道一致，禁止跨频道拉取，
/// 失败时在卡片内原位降级提示并提供重试，不主动弹出密码窗口打断滚动。
class RemoteImage extends ConsumerStatefulWidget {
  const RemoteImage({
    required this.url,
    this.channelId,
    this.fit = BoxFit.contain,
    this.width,
    this.height,
    this.cacheWidth,
    this.cacheHeight,
    this.foregroundColor,
    this.preferThumbnail = false,
    this.progressiveThumbnail = false,
    this.onLoaded,
    this.onPlaceholderChanged,
    super.key,
  }) : assert(
         !(preferThumbnail && progressiveThumbnail),
         'preferThumbnail and progressiveThumbnail are mutually exclusive',
       );

  final String url;
  final int? channelId;
  final BoxFit fit;
  final double? width;
  final double? height;
  final int? cacheWidth;
  final int? cacheHeight;
  final Color? foregroundColor;
  final bool preferThumbnail;
  final bool progressiveThumbnail;
  final VoidCallback? onLoaded;
  final ValueChanged<bool>? onPlaceholderChanged;

  @override
  ConsumerState<RemoteImage> createState() => _RemoteImageState();
}

class _RemoteImageState extends ConsumerState<RemoteImage> {
  int _retryNonce = 0;
  bool _bypassNegativeCache = false;
  Object? _notifiedLoadedKey;
  ui.Image? _placeholderImage;
  bool _placeholderRequested = false;
  int _placeholderGeneration = 0;
  bool _reportedPlaceholderVisible = false;

  bool get _isTsFile => widget.url.trim().toLowerCase().startsWith('tsfile://');

  @override
  void didUpdateWidget(covariant RemoteImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url ||
        oldWidget.channelId != widget.channelId ||
        oldWidget.preferThumbnail != widget.preferThumbnail ||
        oldWidget.progressiveThumbnail != widget.progressiveThumbnail) {
      _retryNonce = 0;
      _bypassNegativeCache = false;
      _notifiedLoadedKey = null;
      _disposePlaceholder();
    }
  }

  @override
  void dispose() {
    _placeholderGeneration++;
    final image = _placeholderImage;
    _placeholderImage = null;
    image?.dispose();
    super.dispose();
  }

  void _notifyPlaceholderVisible(bool visible, {bool immediate = false}) {
    if (_reportedPlaceholderVisible == visible) {
      return;
    }
    _reportedPlaceholderVisible = visible;
    if (widget.onPlaceholderChanged == null) {
      return;
    }
    if (immediate) {
      widget.onPlaceholderChanged?.call(visible);
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _reportedPlaceholderVisible == visible) {
        widget.onPlaceholderChanged?.call(visible);
      }
    });
  }

  void _disposePlaceholder({
    bool resetRequest = true,
    bool immediateNotify = false,
  }) {
    _placeholderGeneration++;
    if (resetRequest) {
      _placeholderRequested = false;
    }
    final image = _placeholderImage;
    _placeholderImage = null;
    image?.dispose();
    _notifyPlaceholderVisible(false, immediate: immediateNotify);
  }

  void _requestProgressivePlaceholder(
    String thumbnailUrl, {
    required bool allowUntrustedNetwork,
  }) {
    if (_placeholderRequested || _notifiedLoadedKey != null) {
      return;
    }
    _placeholderRequested = true;
    final generation = ++_placeholderGeneration;
    unawaited(
      _loadProgressivePlaceholder(
        thumbnailUrl,
        allowUntrustedNetwork: allowUntrustedNetwork,
        generation: generation,
      ),
    );
  }

  Future<void> _loadProgressivePlaceholder(
    String thumbnailUrl, {
    required bool allowUntrustedNetwork,
    required int generation,
  }) async {
    Uint8List? bytes;
    final inFlight = _findInFlightHttpTransfer(
      thumbnailUrl,
      allowUntrustedNetwork: allowUntrustedNetwork,
    );
    if (inFlight != null) {
      try {
        bytes = await inFlight.future;
      } on Object {
        bytes = null;
      }
    } else {
      try {
        bytes = await loadCachedImage(url: thumbnailUrl);
      } on Object {
        bytes = null;
      }
    }
    if (bytes == null ||
        bytes.isEmpty ||
        !mounted ||
        generation != _placeholderGeneration ||
        _notifiedLoadedKey != null ||
        _placeholderImage != null) {
      return;
    }
    ui.Codec? codec;
    ui.Image? decoded;
    try {
      final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      codec = await PaintingBinding.instance.instantiateImageCodecWithSize(
        buffer,
      );
      final frame = await codec.getNextFrame();
      decoded = frame.image;
    } on Object {
      decoded?.dispose();
      return;
    } finally {
      codec?.dispose();
    }
    if (!mounted ||
        generation != _placeholderGeneration ||
        _notifiedLoadedKey != null ||
        _placeholderImage != null) {
      decoded.dispose();
      return;
    }
    setState(() {
      _placeholderImage = decoded;
    });
    _notifyPlaceholderVisible(true, immediate: true);
  }

  void _evictProviders(
    ImageProvider<Object> rawProvider,
    ImageProvider<Object> effectiveProvider,
  ) {
    unawaited(effectiveProvider.evict());
    if (!identical(rawProvider, effectiveProvider)) {
      unawaited(rawProvider.evict());
    }
  }

  void _notifyLoadedOnce(Object key) {
    if (_notifiedLoadedKey == key) {
      return;
    }
    _notifiedLoadedKey = key;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _notifiedLoadedKey != key) {
        return;
      }
      if (_placeholderImage != null || _placeholderRequested) {
        _disposePlaceholder(resetRequest: false, immediateNotify: true);
      }
      widget.onLoaded?.call();
    });
  }

  void _retry(
    ImageProvider<Object> rawProvider,
    ImageProvider<Object> effectiveProvider,
  ) {
    _evictProviders(rawProvider, effectiveProvider);
    _notifiedLoadedKey = null;
    if (_placeholderImage == null) {
      _placeholderRequested = false;
    }
    _bypassNegativeCache = true;
    setState(() => _retryNonce++);
  }

  Future<void> _confirmAndLoad(
    ImageProvider<Object> rawProvider,
    ImageProvider<Object> effectiveProvider,
  ) async {
    final confirmed = await showExternalImageConfirmDialog(
      context,
      url: widget.url.trim(),
    );
    if (!confirmed || !mounted) {
      return;
    }
    _evictProviders(rawProvider, effectiveProvider);
    _notifiedLoadedKey = null;
    _bypassNegativeCache = true;
    ref.read(externalImageApprovalsProvider.notifier).approve(widget.url);
    setState(() => _retryNonce++);
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<bool>(
      externalImageApprovalsProvider.select(
        (urls) => urls.contains(widget.url.trim()),
      ),
      (previous, next) {
        if (previous == true && !next && _bypassNegativeCache) {
          setState(() => _bypassNegativeCache = false);
        }
      },
    );
    final l10n = AppLocalizations.of(context);
    final color =
        widget.foregroundColor ??
        Theme.of(context).colorScheme.onSurfaceVariant;

    Widget loading(double? progress) => Center(
      child: ProgressRing(
        progress: progress,
        size: 32,
        strokeWidth: 2.5,
        color: color,
        semanticLabel: l10n.chatImageLoading,
      ),
    );

    Widget confirmationRequired({required VoidCallback onTap}) => PressSurface(
      key: const ValueKey('remote-image-placeholder'),
      fill: Colors.transparent,
      shape: AppShape.md,
      look: PressLook.tint,
      onPressed: onTap,
      childFills: true,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.image_outlined,
                color: color,
                size: IconSizes.standard,
              ),
              const SizedBox(height: 6),
              Flexible(
                child: Text(
                  l10n.chatExternalImageTapToLoad,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: color),
                ),
              ),
            ],
          ),
        ),
      ),
    );

    Widget failedBody({
      required Color foreground,
      String? message,
      bool showRawUrl = true,
      VoidCallback? onRetry,
      double iconGap = 8,
    }) => Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.broken_image_rounded, color: foreground),
        SizedBox(height: iconGap),
        Text(
          message ?? l10n.chatImageLoadFailed,
          key: const ValueKey('remote-image-failed-message'),
          textAlign: TextAlign.center,
          style: TextStyle(color: foreground),
        ),
        if (showRawUrl) ...[
          const SizedBox(height: 4),
          SelectableText(
            widget.url,
            maxLines: 2,
            style: TextStyle(color: foreground, fontSize: 12),
          ),
        ],
        if (onRetry != null)
          TextButton.icon(
            key: const ValueKey('remote-image-retry'),
            onPressed: onRetry,
            style: ButtonStyle.from(foregroundColor: foreground),
            icon: const Icon(Icons.refresh_rounded, size: IconSizes.medium),
            label: Text(l10n.commonRetry),
          ),
      ],
    );

    Widget failed({
      String? message,
      bool showRawUrl = true,
      VoidCallback? onRetry,
    }) => Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(8),
        child: failedBody(
          foreground: color,
          message: message,
          showRawUrl: showRawUrl,
          onRetry: onRetry,
        ),
      ),
    );

    double placeholderAspectRatio(ui.Image placeholder) =>
        placeholder.width > 0 && placeholder.height > 0
        ? placeholder.width / placeholder.height
        : 1.0;

    Widget buildProgressiveLoading(ui.Image placeholder, double? progress) =>
        AspectRatio(
          aspectRatio: placeholderAspectRatio(placeholder),
          child: Stack(
            fit: StackFit.expand,
            children: [
              RawImage(
                key: const ValueKey('remote-image-progressive-placeholder'),
                image: placeholder,
                fit: BoxFit.contain,
              ),
              Align(
                alignment: Alignment.bottomRight,
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: RepaintBoundary(
                      child: DecoratedBox(
                        key: const ValueKey(
                          'remote-image-progressive-indicator',
                        ),
                        decoration: ShapeDecoration(
                          color: Colors.black.withValues(alpha: 0.56),
                          shape: AppShape.full,
                        ),
                        child: Padding(
                          padding: const EdgeInsets.all(8),
                          child: ProgressRing(
                            progress: progress,
                            size: 22,
                            strokeWidth: 2.2,
                            color: _progressiveOverlayForeground,
                            semanticLabel: l10n.chatImageLoading,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        );

    Widget buildProgressiveFailed(
      ui.Image placeholder, {
      required VoidCallback onRetry,
    }) => Stack(
      alignment: Alignment.center,
      children: [
        AspectRatio(
          aspectRatio: placeholderAspectRatio(placeholder),
          child: RawImage(
            key: const ValueKey('remote-image-progressive-placeholder'),
            image: placeholder,
            fit: BoxFit.contain,
          ),
        ),
        Padding(
          padding: const EdgeInsets.all(16),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 280),
            child: DecoratedBox(
              key: const ValueKey('remote-image-progressive-error'),
              decoration: ShapeDecoration(
                color: Colors.black.withValues(alpha: 0.68),
                shape: AppShape.md,
              ),
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 12,
                ),
                child: failedBody(
                  foreground: _progressiveOverlayForeground,
                  showRawUrl: false,
                  onRetry: onRetry,
                  iconGap: 6,
                ),
              ),
            ),
          ),
        ),
      ],
    );

    Widget buildImage({
      required ImageProvider<Object> rawProvider,
      required bool isTsFile,
      String? progressiveThumbnailUrl,
      bool allowUntrustedNetwork = false,
      String? trackedOriginalUrl,
    }) {
      final effectiveProvider = ResizeImage.resizeIfNeeded(
        widget.cacheWidth,
        widget.cacheHeight,
        rawProvider,
      );
      if (trackedOriginalUrl != null) {
        _trackThumbnailPreviewProvider(trackedOriginalUrl, effectiveProvider);
      }
      final imageKey = (effectiveProvider, _retryNonce);
      return Image(
        key: ValueKey(imageKey),
        image: effectiveProvider,
        fit: widget.fit,
        width: widget.width,
        height: widget.height,
        loadingBuilder: (context, child, loadingProgress) {
          if (loadingProgress == null) {
            return child;
          }
          if (progressiveThumbnailUrl != null) {
            _requestProgressivePlaceholder(
              progressiveThumbnailUrl,
              allowUntrustedNetwork: allowUntrustedNetwork,
            );
          }
          final total = loadingProgress.expectedTotalBytes;
          final fraction = (total != null && total > 0)
              ? (loadingProgress.cumulativeBytesLoaded / total).clamp(0.0, 1.0)
              : null;
          final placeholder = _placeholderImage;
          if (placeholder != null) {
            return buildProgressiveLoading(placeholder, fraction);
          }
          return loading(fraction);
        },
        frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
          if (wasSynchronouslyLoaded || frame != null) {
            _notifyLoadedOnce(imageKey);
            return child;
          }
          final placeholder = _placeholderImage;
          if (placeholder != null) {
            return buildProgressiveLoading(placeholder, null);
          }
          return loading(null);
        },
        errorBuilder: (context, error, stackTrace) {
          if (isTsFile) {
            final reason = switch (error) {
              CoreError_ChannelPasswordRequired() =>
                l10n.chatImageChannelLocked,
              CoreError() => describeCoreError(error, l10n),
              _ => l10n.chatImageLoadFailed,
            };
            return failed(
              message: reason,
              showRawUrl: false,
              onRetry: () => _retry(rawProvider, effectiveProvider),
            );
          }
          if (error is CoreError_ExternalImageConfirmationRequired) {
            return confirmationRequired(
              onTap: () =>
                  unawaited(_confirmAndLoad(rawProvider, effectiveProvider)),
            );
          }
          if (progressiveThumbnailUrl != null) {
            _requestProgressivePlaceholder(
              progressiveThumbnailUrl,
              allowUntrustedNetwork: allowUntrustedNetwork,
            );
            final placeholder = _placeholderImage;
            if (placeholder != null) {
              return buildProgressiveFailed(
                placeholder,
                onRetry: () => _retry(rawProvider, effectiveProvider),
              );
            }
          }
          return failed(onRetry: () => _retry(rawProvider, effectiveProvider));
        },
      );
    }

    if (_isTsFile) {
      final parsed = parseTsFileImageRef(widget.url);
      if (parsed == null ||
          widget.channelId == null ||
          parsed.channelId != widget.channelId) {
        return failed(
          message: l10n.chatImageChannelUnavailable,
          showRawUrl: false,
        );
      }
      final (:connected, :serverId, :epoch) = ref.watch(
        sessionViewProvider.select(
          (view) => (
            connected: view.connected,
            serverId: view.activeServerId,
            epoch: view.connectionEpoch,
          ),
        ),
      );
      if (!connected) {
        return failed(
          message: describeCoreError(
            const CoreError.connection(
              message: 'Channel image requires an active connection',
            ),
            l10n,
          ),
          showRawUrl: false,
          onRetry: () => setState(() => _retryNonce++),
        );
      }
      return buildImage(
        rawProvider: ChannelFileImageProvider(
          core: ref.read(coreSessionProvider),
          serverId: serverId,
          connectionEpoch: epoch,
          channelId: widget.channelId!,
          remotePath: parsed.remotePath,
        ),
        isTsFile: true,
      );
    }

    final approved = ref.watch(
      externalImageApprovalsProvider.select(
        (urls) => urls.contains(widget.url.trim()),
      ),
    );
    final pairedThumbnailUrl =
        (widget.preferThumbnail || widget.progressiveThumbnail)
        ? deriveCloudThumbnailUrl(widget.url)
        : null;
    final thumbnailUrl = widget.preferThumbnail ? pairedThumbnailUrl : null;
    final progressiveThumbnailUrl = widget.progressiveThumbnail
        ? pairedThumbnailUrl
        : null;
    return buildImage(
      rawProvider: RemoteUrlImageProvider(
        thumbnailUrl ?? widget.url,
        fallbackUrl: thumbnailUrl != null ? widget.url : null,
        preferCachedUrl: thumbnailUrl != null ? widget.url : null,
        allowUntrustedNetwork: approved,
        bypassNegativeCache: _bypassNegativeCache,
      ),
      isTsFile: false,
      progressiveThumbnailUrl: progressiveThumbnailUrl,
      allowUntrustedNetwork: approved,
      trackedOriginalUrl: thumbnailUrl != null ? widget.url : null,
    );
  }
}
