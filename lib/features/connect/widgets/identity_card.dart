import 'dart:typed_data';

import 'package:material_ui/material_ui.dart'
    hide
        ButtonStyle,
        FilledButton,
        IconButton,
        OutlinedButton,
        Switch,
        TextButton;

import '../../../l10n/app_localizations.dart';
import '../../../theme/app_theme.dart';
import '../../../widgets/monogram.dart';
import '../../../widgets/prism.dart';

/// 桌面端身份卡：连接页左侧展示当前激活身份与管理入口。
class IdentityCard extends StatelessWidget {
  const IdentityCard({
    required this.nickname,
    required this.onManage,
    this.avatarBytes,
    this.onAvatarTap,
    super.key,
  });

  final String nickname;
  final VoidCallback onManage;
  final Uint8List? avatarBytes;
  final VoidCallback? onAvatarTap;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = context.scheme;

    return SurfaceCard(
      clip: true,
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: onAvatarTap == null
                  ? IdentityAvatar(
                      nickname: nickname,
                      size: 56,
                      image: avatarBytes,
                    )
                  : AnimatedInkWell(
                      key: const ValueKey('identity-avatar'),
                      customBorder: AppShape.circle,
                      onTap: onAvatarTap,
                      child: Semantics(
                        label: l10n.avatarManage,
                        child: IdentityAvatar(
                          nickname: nickname,
                          size: 56,
                          image: avatarBytes,
                        ),
                      ),
                    ),
            ),
            const SizedBox(height: 20),
            Text(
              l10n.identityCurrent,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: context.texts.labelMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              nickname,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: context.texts.titleLarge,
            ),
            const SizedBox(height: 20),
            OutlinedButton.icon(
              key: const ValueKey('identity-manage'),
              onPressed: onManage,
              style: ButtonStyle.from(
                minimumSize: const Size.fromHeight(Sizes.touch),
              ),
              icon: const Icon(Icons.badge_outlined, size: IconSizes.medium),
              label: Text(l10n.identityManage),
            ),
          ],
        ),
      ),
    );
  }
}

/// 窄屏身份条：整条都是管理身份的入口，不占首屏。
class IdentityStrip extends StatelessWidget {
  const IdentityStrip({
    required this.nickname,
    required this.onManage,
    this.avatarBytes,
    this.onAvatarTap,
    super.key,
  });

  final String nickname;
  final VoidCallback onManage;
  final Uint8List? avatarBytes;
  final VoidCallback? onAvatarTap;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = context.scheme;
    final avatar = IdentityAvatar(
      nickname: nickname,
      size: 40,
      image: avatarBytes,
    );
    final avatarSlot = onAvatarTap == null
        ? avatar
        : AnimatedInkWell(
            key: const ValueKey('identity-avatar'),
            customBorder: AppShape.circle,
            onTap: onAvatarTap,
            child: Semantics(label: l10n.avatarManage, child: avatar),
          );

    return SurfaceCard(
      clip: true,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            avatarSlot,
            const SizedBox(width: 12),
            Expanded(
              child: AnimatedInkWell(
                key: const ValueKey('identity-manage'),
                onTap: onManage,
                customBorder: AppShape.all(Radii.inner(AppCorner.xl, 12)),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 40),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            nickname,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: context.texts.bodyLarge?.copyWith(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        GlyphIcon(
                          Glyphs.chevronForward,
                          size: IconSizes.medium,
                          color: scheme.onSurfaceVariant,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
