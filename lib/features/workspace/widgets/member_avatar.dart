import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/identity/avatars.dart';
import '../../../theme/app_theme.dart';
import '../../../widgets/monogram.dart';

class SessionMemberAvatar extends ConsumerWidget {
  const SessionMemberAvatar({
    required this.uid,
    required this.nickname,
    this.size = AvatarSize.medium,
    this.speaking = false,
    this.aiAura = false,
    this.onSurface = false,
    super.key,
  });

  final String uid;
  final String nickname;
  final double size;
  final bool speaking;
  final bool aiAura;
  final bool onSurface;

  @override
  Widget build(BuildContext context, WidgetRef ref) => MemberAvatar(
    label: initialsOf(nickname),
    image: uid.isEmpty
        ? null
        : ref.watch(memberAvatarProvider(uid)).asData?.value,
    size: size,
    speaking: speaking,
    aiAura: aiAura,
    onSurface: onSurface,
  );
}
