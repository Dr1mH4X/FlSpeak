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
import 'package:prism_ui/prism_ui.dart' as prism_ui show SelectableText;

import '../core/image_host.dart';
import '../core/models.dart';
import '../core/providers.dart';
import '../l10n/app_localizations.dart';
import '../theme/app_theme.dart';
import 'prism.dart';
import 'progress_ring.dart';

class _SharedImageTransfer {
  _SharedImageTransfer(
    Stream<CoreImageTransferEvent> stream, {
    required this.onDone,
  }) {
    stream.listen(
      (event) {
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
        }
      },
      onError: (Object error, StackTrace stackTrace) {
        if (!_completer.isCompleted) {
          _completer.completeError(error, stackTrace);
        }
        onDone();
      },
      onDone: () {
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
        onDone();
      },
      cancelOnError: true,
    );
  }

  final VoidCallback onDone;
  final Completer<Uint8List> _completer = Completer<Uint8List>();
  final List<void Function(ImageChunkEvent)> _progressListeners = [];
  ImageChunkEvent? _lastProgress;
  Uint8List? _downloaded;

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

final Map<String, _SharedImageTransfer> _inFlightHttp = {};
final Map<_ChannelTransferKey, _SharedImageTransfer> _inFlightChannel = {};

typedef _ChannelTransferKey = ({
  int coreId,
  String? serverId,
  int connectionEpoch,
  int channelId,
  String remotePath,
});

_SharedImageTransfer _sharedHttpTransfer(String url) {
  final existing = _inFlightHttp[url];
  if (existing != null) {
    return existing;
  }
  late final _SharedImageTransfer transfer;
  transfer = _SharedImageTransfer(
    fetchImageStream(url: url),
    onDone: () {
      if (identical(_inFlightHttp[url], transfer)) {
        _inFlightHttp.remove(url);
      }
    },
  );
  _inFlightHttp[url] = transfer;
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

/// 基于 URL 值键的远端图片 Provider：经 Rust 受控抓取流输出进度，并与同 URL 并发视图共享单飞请求。
@immutable
class RemoteUrlImageProvider extends ImageProvider<RemoteUrlImageProvider> {
  const RemoteUrlImageProvider(this.url, {this.scale = 1.0});

  final String url;
  final double scale;

  @override
  Future<RemoteUrlImageProvider> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<RemoteUrlImageProvider>(this);

  @override
  ImageStreamCompleter loadImage(
    RemoteUrlImageProvider key,
    ImageDecoderCallback decode,
  ) {
    final chunkEvents = StreamController<ImageChunkEvent>();
    Future<ui.Codec> load() async {
      final transfer = _sharedHttpTransfer(key.url);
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
          other.scale == scale;

  @override
  int get hashCode => Object.hash(url, scale);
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
    this.onLoaded,
    super.key,
  });

  final String url;
  final int? channelId;
  final BoxFit fit;
  final double? width;
  final double? height;
  final int? cacheWidth;
  final int? cacheHeight;
  final Color? foregroundColor;
  final VoidCallback? onLoaded;

  @override
  ConsumerState<RemoteImage> createState() => _RemoteImageState();
}

class _RemoteImageState extends ConsumerState<RemoteImage> {
  int _retryNonce = 0;
  Object? _notifiedLoadedKey;

  bool get _isTsFile => widget.url.trim().toLowerCase().startsWith('tsfile://');

  void _notifyLoadedOnce(Object key) {
    final onLoaded = widget.onLoaded;
    if (onLoaded == null || _notifiedLoadedKey == key) {
      return;
    }
    _notifiedLoadedKey = key;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _notifiedLoadedKey == key) {
        onLoaded();
      }
    });
  }

  void _retry(
    ImageProvider<Object> rawProvider,
    ImageProvider<Object> effectiveProvider,
  ) {
    unawaited(effectiveProvider.evict());
    if (!identical(rawProvider, effectiveProvider)) {
      unawaited(rawProvider.evict());
    }
    _notifiedLoadedKey = null;
    setState(() => _retryNonce++);
  }

  @override
  Widget build(BuildContext context) {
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

    Widget failed({
      String? message,
      bool showRawUrl = true,
      VoidCallback? onRetry,
    }) => Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.broken_image_rounded, color: color),
            const SizedBox(height: 8),
            Text(
              message ?? l10n.chatImageLoadFailed,
              textAlign: TextAlign.center,
              style: TextStyle(color: color),
            ),
            if (showRawUrl) ...[
              const SizedBox(height: 4),
              prism_ui.SelectableText(
                widget.url,
                maxLines: 2,
                style: TextStyle(color: color, fontSize: 12),
              ),
            ],
            if (onRetry != null)
              TextButton.icon(
                onPressed: onRetry,
                style: ButtonStyle.from(foregroundColor: color),
                icon: const Icon(Icons.refresh_rounded, size: IconSizes.medium),
                label: Text(l10n.commonRetry),
              ),
          ],
        ),
      ),
    );

    Widget buildImage({
      required ImageProvider<Object> rawProvider,
      required bool isTsFile,
    }) {
      final effectiveProvider = ResizeImage.resizeIfNeeded(
        widget.cacheWidth,
        widget.cacheHeight,
        rawProvider,
      );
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
          final total = loadingProgress.expectedTotalBytes;
          final fraction = (total != null && total > 0)
              ? (loadingProgress.cumulativeBytesLoaded / total).clamp(0.0, 1.0)
              : null;
          return loading(fraction);
        },
        frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
          if (wasSynchronouslyLoaded || frame != null) {
            _notifyLoadedOnce(imageKey);
            return child;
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

    return buildImage(
      rawProvider: RemoteUrlImageProvider(widget.url),
      isTsFile: false,
    );
  }
}
