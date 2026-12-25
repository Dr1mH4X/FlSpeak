import 'dart:async' show unawaited;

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
import '../../../l10n/app_localizations.dart';
import '../../../theme/app_theme.dart';
import '../../../widgets/prism.dart';
import '../../../widgets/remote_image.dart';
import 'media_viewer.dart';

/// 频道媒体墙：把聊天里出现过的图片按顺序铺成方格，点击进入全屏浏览。
///
/// 展示已收到的 URL 图片；本地图片由聊天输入框上传。
class MediaGrid extends StatelessWidget {
  const MediaGrid({
    required this.urls,
    this.items,
    required this.onOpen,
    super.key,
  });

  final List<String> urls;
  final List<MediaImageItem>? items;
  final ValueChanged<int> onOpen;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final resolved =
        items ??
        urls.map((url) => MediaImageItem(url: url)).toList(growable: false);
    if (resolved.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.photo_library_rounded,
              size: IconSizes.display,
              color: context.scheme.onSurfaceVariant,
            ),
            const SizedBox(height: 12),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: Text(
                l10n.mediaEmpty,
                textAlign: TextAlign.center,
                style: context.texts.bodyMedium?.copyWith(
                  fontSize: 14,
                  color: context.scheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      );
    }

    final horizontal = context.isCompact ? 16.0 : 32.0;
    final columns = context.isCompact ? 3 : 4;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 896),
        child: GridView.builder(
          padding: EdgeInsets.fromLTRB(horizontal, 16, horizontal, 16),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            crossAxisSpacing: 8,
            mainAxisSpacing: 8,
          ),
          itemCount: resolved.length,
          itemBuilder: (context, index) =>
              _MediaTile(item: resolved[index], onTap: () => onOpen(index)),
        ),
      ),
    );
  }
}

class _MediaTile extends StatelessWidget {
  const _MediaTile({required this.item, required this.onTap});

  final MediaImageItem item;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final name = mediaFileName(item.url);
    return Semantics(
      button: true,
      label: name.isEmpty ? l10n.mediaViewerTitle : name,
      child: ContextMenuRegion(
        menuItems: [
          PopupMenuItem(
            label: l10n.commonSave,
            onPressed: () => unawaited(saveMediaImage(context, item)),
          ),
        ],
        child: Surface(
          color: context.cardColor,
          shape: AppShape.xl,
          clipBehavior: Clip.antiAlias,
          child: FocusRing(
            shape: AppShape.xl,
            child: PressSurface(
              fill: Colors.transparent,
              shape: AppShape.xl,
              look: PressLook.tint,
              onPressed: onTap,
              childFills: true,
              child: WidthBuilder(
                builder: (context, width) {
                  final maxDecodeWidth = width.isFinite && width > 0
                      ? (width * MediaQuery.devicePixelRatioOf(context))
                            .round()
                            .clamp(1, 512)
                      : 512;
                  return RemoteImage(
                    url: item.url,
                    channelId: item.channelId,
                    width: double.infinity,
                    height: double.infinity,
                    cacheWidth: maxDecodeWidth,
                    fit: BoxFit.cover,
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}
