import 'package:flspeak_ffi/flspeak_ffi.dart';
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

/// 聊天、媒体墙和浏览层的图片统一经过 Rust 的地址及传输限制。
///
/// 对 `tsfile://` 引用严格要求 `channelId` 与引用自身频道一致，禁止跨频道拉取，
/// 失败时在卡片内原位降级提示并提供重试，不主动弹出密码窗口打断滚动。
class RemoteImage extends ConsumerWidget {
  const RemoteImage({
    required this.url,
    this.channelId,
    this.fit = BoxFit.contain,
    this.width,
    this.height,
    this.cacheWidth,
    this.cacheHeight,
    this.foregroundColor,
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

  bool get _isTsFile => url.trim().toLowerCase().startsWith('tsfile://');

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final color =
        foregroundColor ?? Theme.of(context).colorScheme.onSurfaceVariant;

    Widget loading() => Center(
      child: Semantics(
        label: l10n.chatImageLoading,
        child: SizedBox.square(
          dimension: 24,
          child: ActivityIndicator(size: 24, color: color),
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
                url,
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

    if (_isTsFile) {
      final parsed = parseTsFileImageRef(url);
      if (parsed == null ||
          channelId == null ||
          parsed.channelId != channelId) {
        return failed(
          message: l10n.chatImageChannelUnavailable,
          showRawUrl: false,
        );
      }
      final (serverId, epoch) = ref.watch(
        sessionViewProvider.select(
          (view) => (view.activeServerId, view.connectionEpoch),
        ),
      );
      final key = (
        serverId: serverId,
        connectionEpoch: epoch,
        channelId: channelId!,
        remotePath: parsed.remotePath,
      );
      final image = ref.watch(channelImageProvider(key));
      return image.when(
        skipLoadingOnRefresh: false,
        data: (bytes) => Image.memory(
          bytes,
          fit: fit,
          width: width,
          height: height,
          cacheWidth: cacheWidth,
          cacheHeight: cacheHeight,
          frameBuilder: (context, child, frame, synchronous) =>
              frame == null ? loading() : child,
          errorBuilder: (context, error, stackTrace) => failed(
            showRawUrl: false,
            onRetry: () => ref.invalidate(channelImageProvider(key)),
          ),
        ),
        loading: loading,
        error: (error, stackTrace) {
          final reason = switch (error) {
            CoreError_ChannelPasswordRequired() => l10n.chatImageChannelLocked,
            CoreError() => describeCoreError(error, l10n),
            _ => l10n.chatImageLoadFailed,
          };
          return failed(
            message: reason,
            showRawUrl: false,
            onRetry: () => ref.invalidate(channelImageProvider(key)),
          );
        },
      );
    }

    final image = ref.watch(remoteImageProvider(url));
    return image.when(
      skipLoadingOnRefresh: false,
      data: (bytes) => Image.memory(
        bytes,
        fit: fit,
        width: width,
        height: height,
        cacheWidth: cacheWidth,
        cacheHeight: cacheHeight,
        frameBuilder: (context, child, frame, synchronous) =>
            frame == null ? loading() : child,
        errorBuilder: (context, error, stackTrace) =>
            failed(onRetry: () => ref.invalidate(remoteImageProvider(url))),
      ),
      loading: loading,
      error: (error, stackTrace) =>
          failed(onRetry: () => ref.invalidate(remoteImageProvider(url))),
    );
  }
}
