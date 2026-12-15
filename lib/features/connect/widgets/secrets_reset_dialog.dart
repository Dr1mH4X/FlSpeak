import 'package:material_ui/material_ui.dart'
    hide
        ButtonStyle,
        FilledButton,
        IconButton,
        OutlinedButton,
        Switch,
        TextButton;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/providers.dart';
import '../../../l10n/app_localizations.dart';
import '../../../theme/app_theme.dart';
import '../../../widgets/common.dart';
import '../../../widgets/prism.dart';

/// 确认后重置本地加密凭据库：先在后端归档受损文件为 `.bak`，再重建空库。
Future<bool> showResetSecretStoreDialog(
  BuildContext context,
  WidgetRef ref,
) async {
  final l10n = AppLocalizations.of(context);
  final confirmed =
      await showAppModal<bool>(
        context,
        title: l10n.secretsResetTitle,
        builder: (context) => _ResetSecretStoreBody(l10n: l10n),
      ) ??
      false;
  if (!confirmed || !context.mounted) {
    return false;
  }
  return ref.read(sessionViewProvider.notifier).resetSecretStore();
}

class _ResetSecretStoreBody extends StatelessWidget {
  const _ResetSecretStoreBody({required this.l10n});

  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          l10n.secretsResetWarning,
          style: context.texts.bodyMedium?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 16),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: Text(l10n.commonCancel),
            ),
            const SizedBox(width: 8),
            ElasticButton(
              child: FilledButton(
                style: ButtonStyle.from(
                  backgroundColor: scheme.error,
                  foregroundColor: scheme.onError,
                ),
                onPressed: () => Navigator.of(context).pop(true),
                child: Text(l10n.secretsResetConfirm),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// 本地凭据库锁定时展示的可恢复横幅：不阻塞连接，直接提供重置入口。
class SecretsLockedBanner extends ConsumerWidget {
  const SecretsLockedBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final scheme = context.scheme;
    final busy = ref.watch(sessionViewProvider.select((view) => view.busy));

    return Surface(
      color: scheme.errorContainer,
      shape: AppShape.all(12),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(
          children: [
            Icon(
              Icons.lock_outline_rounded,
              size: IconSizes.medium,
              color: scheme.onErrorContainer,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l10n.secretsLockedNotice,
                    style: context.texts.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                      color: scheme.onErrorContainer,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    l10n.secretsLockedHint,
                    style: context.texts.bodySmall?.copyWith(
                      color: scheme.onErrorContainer,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            TextButton(
              onPressed: busy
                  ? null
                  : () => showResetSecretStoreDialog(context, ref),
              child: Text(
                l10n.secretsResetAction,
                style: TextStyle(color: scheme.onErrorContainer),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
