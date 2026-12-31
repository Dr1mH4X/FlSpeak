import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart'
    hide AlertDialog, ButtonStyle, FilledButton, TextButton;

import '../core/notices.dart';
import '../l10n/app_localizations.dart';
import 'common.dart';
import 'prism.dart';

/// 共享的外部链接确认对话框：展示完整 URL（点击链接区域即复制且不关闭弹窗），
/// 底部使用双按钮 [ModalActionBar]（取消 / 主确认动作）。
Future<bool> showExternalUrlConfirmDialog(
  BuildContext context, {
  required String title,
  required String url,
  required String confirmLabel,
  String? subtitle,
  Key? urlKey,
  Key? cancelKey,
  Key? confirmKey,
}) async {
  final l10n = AppLocalizations.of(context);
  final scheme = Theme.of(context).colorScheme;
  final texts = Theme.of(context).textTheme;
  final cleanSubtitle = subtitle?.trim();

  final result = await showFloatingDialog<bool>(
    context: context,
    child: Consumer(
      builder: (dialogContext, ref, _) {
        final prismScheme = PrismTheme.of(dialogContext).colorScheme;
        final urlFill = SurfaceScope.of(dialogContext).next
            .colorOf(prismScheme);

        void copyUrl() {
          unawaited(Clipboard.setData(ClipboardData(text: url)));
          ref
              .read(noticeCenterProvider.notifier)
              .show(l10n.aboutCopySuccess, tone: NoticeTone.info);
        }

        return AlertDialog(
          title: title,
          padding: const EdgeInsets.fromLTRB(13, 6, 13, 13),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (cleanSubtitle != null && cleanSubtitle.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(17, 0, 17, 8),
                  child: Text(
                    cleanSubtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: texts.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 5),
                child: PressSurface(
                  key: urlKey,
                  fill: urlFill,
                  shape: AppShape.md,
                  clipsChild: true,
                  childFills: true,
                  onPressed: copyUrl,
                  child: Semantics(
                    label: l10n.chatExternalImageCopyLink,
                    value: url,
                    excludeSemantics: true,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 240),
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                        child: Text(
                          url,
                          style: texts.bodyMedium?.copyWith(
                            color: scheme.onSurface,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 17),
              Padding(
                padding: const EdgeInsets.all(3),
                child: ModalActionBar(
                  actions: [
                    ModalAction(
                      key: cancelKey,
                      label: l10n.commonCancel,
                      onPressed: () => Navigator.of(dialogContext).pop(false),
                    ),
                    ModalAction(
                      key: confirmKey,
                      label: confirmLabel,
                      tone: ModalActionTone.primary,
                      onPressed: () => Navigator.of(dialogContext).pop(true),
                    ),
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
