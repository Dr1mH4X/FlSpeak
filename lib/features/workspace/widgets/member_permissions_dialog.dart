import 'dart:math' as math;

import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:material_ui/material_ui.dart'
    hide
        ButtonStyle,
        Card,
        Divider,
        FilledButton,
        IconButton,
        OutlinedButton,
        Switch,
        TextButton;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/channel_display.dart';
import '../../../core/models.dart';
import '../../../core/providers.dart';
import '../../../l10n/app_localizations.dart';
import '../../../theme/app_theme.dart';
import '../../../widgets/common.dart';
import '../../../widgets/prism.dart';

Future<void> showMemberPermissions(BuildContext context, ClientView client) =>
    showAppModal<void>(
      context,
      title: AppLocalizations.of(context).memberPermissions,
      description: client.nickname,
      builder: (_) => _PermissionsForm(client: client),
    );

class _PermissionsForm extends ConsumerStatefulWidget {
  const _PermissionsForm({required this.client});

  final ClientView client;

  @override
  ConsumerState<_PermissionsForm> createState() => _PermissionsFormState();
}

class _PermissionsFormState extends ConsumerState<_PermissionsForm> {
  bool _busy = false;
  late final _target = ref.read(sessionViewProvider).connectionEpoch;

  MemberGroupTarget get _member =>
      (clientId: widget.client.id, uid: widget.client.uid);

  Future<void> _set(MemberGroupView group, bool enabled) async {
    if (_busy || ref.read(sessionViewProvider).connectionEpoch != _target) {
      return;
    }
    setState(() => _busy = true);
    try {
      await ref
          .read(sessionViewProvider.notifier)
          .setMemberGroup(
            widget.client.uid,
            group,
            enabled,
            clientId: widget.client.id,
          );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = context.scheme;
    final disabledColor = scheme.onSurface.withValues(alpha: 0.38);
    final groups = ref.watch(memberGroupsProvider(_member));
    final available = ref.watch(
      sessionViewProvider.select(
        (view) =>
            view.connected &&
            view.connectionEpoch == _target &&
            view.clients.any(
              (peer) =>
                  peer.id == widget.client.id && peer.uid == widget.client.uid,
            ),
      ),
    );

    return Padding(
      padding: const EdgeInsets.only(top: 4, bottom: 12),
      child: groups.when(
        skipLoadingOnReload: true,
        loading: () => const Padding(
          padding: EdgeInsets.symmetric(vertical: 28),
          child: Center(child: ActivityIndicator(size: 28)),
        ),
        error: (error, stack) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                key: const ValueKey('member-permissions-error'),
                error is CoreError
                    ? describeCoreError(error, l10n)
                    : l10n.permissionsUnavailable,
                textAlign: TextAlign.center,
                style: AppTextStyle.subheadline
                    .of(context)
                    .copyWith(color: scheme.onSurfaceVariant),
              ),
              const SizedBox(height: 12),
              TonalButton(
                key: const ValueKey('member-permissions-retry'),
                label: l10n.commonRetry,
                onPressed: () => ref.invalidate(memberGroupsProvider(_member)),
              ),
            ],
          ),
        ),
        data: (data) {
          final serverGroups = [
            for (final group in data)
              if (group.kind == GroupKind.server) group,
          ];
          final channelGroups = [
            for (final group in data)
              if (group.kind == GroupKind.channel) group,
          ];
          if (serverGroups.isEmpty && channelGroups.isEmpty) {
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 24),
              child: Text(
                l10n.permissionsUnavailable,
                textAlign: TextAlign.center,
                style: AppTextStyle.subheadline
                    .of(context)
                    .copyWith(color: scheme.onSurfaceVariant),
              ),
            );
          }

          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (serverGroups.isNotEmpty) ...[
                ListHeader(
                  title: l10n.serverGroups,
                  padding: listHeaderPaddingOf(context).copyWith(top: 0),
                ),
                generateGroup([
                  for (final group in serverGroups)
                    _buildServerGroupRow(
                      context,
                      group,
                      available: available,
                      disabledColor: disabledColor,
                    ),
                ]),
              ],
              if (channelGroups.isNotEmpty) ...[
                ListHeader(
                  title: l10n.channelGroups,
                  padding: serverGroups.isNotEmpty
                      ? null
                      : listHeaderPaddingOf(context).copyWith(top: 0),
                ),
                generateGroup([
                  for (final group in channelGroups)
                    _ChannelGroupRow(
                      group: group,
                      available: available,
                      busy: _busy,
                      disabledColor: disabledColor,
                      onSelect: () => _set(group, true),
                    ),
                ]),
              ],
            ],
          );
        },
      ),
    );
  }

  Widget _buildServerGroupRow(
    BuildContext context,
    MemberGroupView group, {
    required bool available,
    required Color disabledColor,
  }) {
    final scheme = context.scheme;
    final insets = context.listInsets;
    final canToggle =
        available && !_busy && (group.member ? group.canRemove : group.canAdd);
    final useReadOnly =
        !canToggle && defaultTargetPlatform == TargetPlatform.macOS;
    void handleToggle() => _set(group, !group.member);

    return Semantics(
      key: ValueKey('member-group-server-${group.id}'),
      container: true,
      toggled: group.member,
      enabled: useReadOnly ? null : canToggle,
      readOnly: useReadOnly ? true : null,
      label: group.name,
      onTap: canToggle ? handleToggle : null,
      child: ExcludeSemantics(
        child: DecorationListItem(
          contentPadding: EdgeInsetsDirectional.only(
            start: insets.leading,
            end: math.max(0.0, insets.trailing - Switch.edgeInset),
          ),
          onPressed: canToggle ? handleToggle : null,
          title: Text(
            group.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppTextStyle.subheadline
                .of(context)
                .copyWith(color: canToggle ? scheme.onSurface : disabledColor),
          ),
          trailing: IgnorePointer(
            child: ExcludeFocus(
              child: Switch(
                key: ValueKey('member-group-switch-${group.id}'),
                semanticLabel: group.name,
                value: group.member,
                onChanged: canToggle ? (enabled) => _set(group, enabled) : null,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ChannelGroupRow extends ConsumerWidget {
  const _ChannelGroupRow({
    required this.group,
    required this.available,
    required this.busy,
    required this.disabledColor,
    required this.onSelect,
  });

  final MemberGroupView group;
  final bool available;
  final bool busy;
  final Color disabledColor;
  final VoidCallback onSelect;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final scheme = context.scheme;
    final isInherited = group.member && group.inherited;
    final isDirectCurrent = group.member && !group.inherited;
    final canSelect =
        available &&
        !busy &&
        group.canAdd &&
        (!group.member || group.inherited);

    final id = group.inheritedChannelId;
    final inheritedChannelName = !isInherited || id == null || id <= 0
        ? null
        : ref.watch(
            sessionViewProvider.select((view) {
              final channel = view.channelById(id);
              return channel == null ? null : channelDisplayName(channel);
            }),
          );
    final inheritedText = !isInherited
        ? null
        : inheritedChannelName != null
        ? l10n.groupInheritedFrom(inheritedChannelName)
        : l10n.groupInherited;

    final Widget trailing;
    if (isDirectCurrent) {
      trailing = SizedBox(
        key: ValueKey('member-group-channel-trailing-${group.id}'),
        width: 20,
        height: 20,
        child: Center(
          child: GlyphIcon(
            Glyphs.check,
            key: ValueKey('member-group-channel-selected-${group.id}'),
            size: IconSizes.small,
            color: scheme.primary,
          ),
        ),
      );
    } else if (isInherited) {
      trailing = SizedBox(
        key: ValueKey('member-group-channel-trailing-${group.id}'),
        width: 20,
        height: 20,
        child: Center(
          child: GlyphIcon(
            Glyphs.check,
            key: ValueKey('member-group-channel-inherited-mark-${group.id}'),
            size: IconSizes.small,
            color: canSelect ? scheme.onSurfaceVariant : disabledColor,
          ),
        ),
      );
    } else {
      trailing = SizedBox(
        key: ValueKey('member-group-channel-trailing-${group.id}'),
        width: 20,
        height: 20,
      );
    }

    return DecorationListItem(
      key: ValueKey('member-group-channel-${group.id}'),
      radio: true,
      isSelected: isDirectCurrent,
      semanticLabel: group.name,
      semanticHint: inheritedText,
      onPressed: canSelect ? onSelect : null,
      title: Text(
        group.name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: AppTextStyle.subheadline
            .of(context)
            .copyWith(
              color: (isDirectCurrent || canSelect)
                  ? scheme.onSurface
                  : disabledColor,
            ),
      ),
      subtitle: inheritedText != null
          ? _InheritedChannelSubtitle(
              key: ValueKey('member-group-inherited-${group.id}'),
              text: inheritedText,
              color: canSelect ? scheme.onSurfaceVariant : disabledColor,
            )
          : null,
      trailing: trailing,
    );
  }
}

class _InheritedChannelSubtitle extends StatelessWidget {
  const _InheritedChannelSubtitle({
    required this.text,
    required this.color,
    super.key,
  });

  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: AppTextStyle.footnote.of(context).copyWith(color: color),
    );
  }
}
