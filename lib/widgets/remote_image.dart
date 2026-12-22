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
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart'
    hide AlertDialog, ButtonStyle, SelectableText, TextButton;
import 'package:prism_ui/prism_ui.dart' as prism_ui show SelectableText;

import '../core/image_host.dart';
import '../core/models.dart';
import '../core/notices.dart';
import '../core/providers.dart';
import '../l10n/app_localizations.dart';
import '../theme/app_theme.dart';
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

/// 弹出外部图片加载确认对话框：展示完整可选择 URL，提供取消、复制链接与加载图片操作。
Future<bool> showExternalImageConfirmDialog(
  BuildContext context, {
  required String url,
}) async {
  final l10n = AppLocalizations.of(context);
  final scheme = Theme.of(context).colorScheme;
  final texts = Theme.of(context).textTheme;
  final result = await showFloatingDialog<bool>(
    context: context,
    child: Consumer(
      builder: (dialogContext, ref, _) {
        final prismScheme = PrismTheme.of(dialogContext).colorScheme;
        final plainFill = SurfaceScope.of(dialogContext).next
            .colorOf(prismScheme);
        final isDark = prismScheme.brightness == Brightness.dark;
        ButtonStyle actionStyle({required bool isDefault}) {
          final foreground = isDefault
              ? prismScheme.onPrimary
              : prismScheme.onSurface;
          final background = isDefault ? prismScheme.primary : plainFill;
          final pressedShare = isDefault
              ? (isDark ? 0.5 : 0.4)
              : (isDark ? 1.0 : 0.4);
          return ButtonStyle(
            foregroundColor: WidgetStateProperty<Color?>.fromMap({
              WidgetState.disabled: prismScheme.onSurface.withValues(
                alpha: 0.38,
              ),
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
            textStyle: isDefault
                ? AppTextStyle.subheadline.of(dialogContext, emphasized: true)
                : AppTextStyle.subheadline
                      .of(dialogContext)
                      .copyWith(fontWeight: FontWeight.w500),
            minimumSize: const Size(0, 48),
            padding: const EdgeInsets.symmetric(horizontal: 8),
            tapTargetSize: TapTargetSize.shrinkWrap,
            pressLook: PressLook.none,
            ringStandsOff: isDefault,
          );
        }

        Widget actionLabel(String text) => FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(text, maxLines: 1, softWrap: false),
        );

        final isCompact = dialogContext.isCompact;
        final cancelButton = TextButton(
          style: actionStyle(isDefault: false),
          onPressed: () => Navigator.of(dialogContext).pop(false),
          child: actionLabel(l10n.commonCancel),
        );
        final copyButton = TextButton(
          style: actionStyle(isDefault: false),
          onPressed: () {
            unawaited(Clipboard.setData(ClipboardData(text: url)));
            ref
                .read(noticeCenterProvider.notifier)
                .show(l10n.aboutCopySuccess, tone: NoticeTone.info);
          },
          child: actionLabel(l10n.chatExternalImageCopyLink),
        );
        final loadButton = TextButton(
          style: actionStyle(isDefault: true),
          onPressed: () => Navigator.of(dialogContext).pop(true),
          child: actionLabel(l10n.chatExternalImageConfirmLoad),
        );

        return AlertDialog(
          title: l10n.chatExternalImageConfirmTitle,
          padding: const EdgeInsets.fromLTRB(13, 6, 13, 13),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 17),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 240),
                  child: SingleChildScrollView(
                    child: prism_ui.SelectableText(
                      url,
                      style: texts.bodyMedium?.copyWith(
                        color: scheme.onSurface,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 17),
              Padding(
                padding: const EdgeInsets.all(3),
                child: isCompact
                    ? Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        spacing: 8,
                        children: [loadButton, copyButton, cancelButton],
                      )
                    : Row(
                        spacing: 8,
                        children: [
                          Expanded(child: cancelButton),
                          Expanded(child: copyButton),
                          Expanded(child: loadButton),
                        ],
                      ),
              ),
            ],
          ),
        );
      },
    ),
  );
  return result ?? false;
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

typedef _HttpTransferKey = ({String url, bool allowUntrustedNetwork});

final Map<_HttpTransferKey, _SharedImageTransfer> _inFlightHttp = {};
final Map<_ChannelTransferKey, _SharedImageTransfer> _inFlightChannel = {};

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
}) {
  final transferKey = (url: url, allowUntrustedNetwork: allowUntrustedNetwork);
  final existing = _inFlightHttp[transferKey];
  if (existing != null) {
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
  const RemoteUrlImageProvider(
    this.url, {
    this.scale = 1.0,
    this.allowUntrustedNetwork = false,
    this.bypassNegativeCache = false,
  });

  final String url;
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
    Future<ui.Codec> load() async {
      final transfer = _sharedHttpTransfer(
        key.url,
        allowUntrustedNetwork: key.allowUntrustedNetwork,
        bypassNegativeCache: key.bypassNegativeCache,
      );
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
          other.scale == scale &&
          other.allowUntrustedNetwork == allowUntrustedNetwork;

  @override
  int get hashCode => Object.hash(url, scale, allowUntrustedNetwork);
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
  bool _bypassNegativeCache = false;
  Object? _notifiedLoadedKey;

  bool get _isTsFile => widget.url.trim().toLowerCase().startsWith('tsfile://');

  @override
  void didUpdateWidget(covariant RemoteImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url ||
        oldWidget.channelId != widget.channelId) {
      _retryNonce = 0;
      _bypassNegativeCache = false;
      _notifiedLoadedKey = null;
    }
  }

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
    unawaited(effectiveProvider.evict());
    if (!identical(rawProvider, effectiveProvider)) {
      unawaited(rawProvider.evict());
    }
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

    Widget confirmationRequired({required VoidCallback onTap}) => Semantics(
      button: true,
      label: l10n.chatExternalImageTapToLoad,
      child: PressSurface(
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
          if (error is CoreError_ExternalImageConfirmationRequired) {
            return confirmationRequired(
              onTap: () =>
                  unawaited(_confirmAndLoad(rawProvider, effectiveProvider)),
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

    final approved = ref.watch(
      externalImageApprovalsProvider.select(
        (urls) => urls.contains(widget.url.trim()),
      ),
    );
    return buildImage(
      rawProvider: RemoteUrlImageProvider(
        widget.url,
        allowUntrustedNetwork: approved,
        bypassNegativeCache: _bypassNegativeCache,
      ),
      isTsFile: false,
    );
  }
}
