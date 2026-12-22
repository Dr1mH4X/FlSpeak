import 'package:flspeak_ffi/flspeak_ffi.dart';

import '../../../core/channel_display.dart';
import '../../../core/models.dart';

sealed class ChannelTreeRow {
  const ChannelTreeRow();
}

class ChannelTreeChannelRow extends ChannelTreeRow {
  const ChannelTreeChannelRow({
    required this.channel,
    required this.depth,
    required this.hasChildren,
    required this.collapsed,
    this.spacer,
  });

  final ChannelView channel;
  final int depth;
  final bool hasChildren;
  final bool collapsed;
  final ChannelSpacer? spacer;
}

class ChannelTreeMemberRow extends ChannelTreeRow {
  const ChannelTreeMemberRow({required this.client, required this.depth});

  final ClientView client;
  final int depth;
}

/// 线性 O(N) 展开频道树并记录被折叠节点到最顶层折叠祖先的映射，用于未读数聚合。
({List<ChannelTreeRow> rows, Map<int, int> collapsedAncestorByChannelId})
flattenChannelTree({
  required List<ChannelView> channels,
  required List<ClientView> clients,
  required Set<int> collapsedChannelIds,
}) {
  final channelIds = <int>{for (final channel in channels) channel.id};
  final roots = <ChannelView>[];
  final childrenByParent = <int, List<ChannelView>>{};
  for (final channel in channels) {
    if (!channelIds.contains(channel.parentId)) {
      roots.add(channel);
    } else {
      (childrenByParent[channel.parentId] ??= <ChannelView>[]).add(channel);
    }
  }
  final clientsByChannel = <int, List<ClientView>>{};
  for (final client in sortClients(clients)) {
    (clientsByChannel[client.channelId] ??= <ClientView>[]).add(client);
  }

  final rows = <ChannelTreeRow>[];
  final collapsedAncestorByChannelId = <int, int>{};

  void markHiddenSubtree(ChannelView channel, int ancestorId) {
    collapsedAncestorByChannelId[channel.id] = ancestorId;
    final children = childrenByParent[channel.id];
    if (children == null) {
      return;
    }
    for (final child in children) {
      markHiddenSubtree(child, ancestorId);
    }
  }

  void walk(ChannelView channel, int depth) {
    final children = childrenByParent[channel.id];
    final hasChildren = children != null && children.isNotEmpty;
    final collapsed = hasChildren && collapsedChannelIds.contains(channel.id);
    // spacer 只改变名字的画法：行高、选中、加入与折叠语义与普通频道一致。
    final spacer = parseChannelSpacer(channel.name);
    rows.add(
      ChannelTreeChannelRow(
        channel: channel,
        depth: depth,
        hasChildren: hasChildren,
        collapsed: collapsed,
        spacer: spacer,
      ),
    );
    if (collapsed) {
      markHiddenSubtree(channel, channel.id);
      return;
    }
    final members = clientsByChannel[channel.id];
    if (members != null) {
      for (final member in members) {
        rows.add(ChannelTreeMemberRow(client: member, depth: depth + 1));
      }
    }
    if (children != null) {
      for (final child in children) {
        walk(child, depth + 1);
      }
    }
  }

  for (final root in roots) {
    walk(root, 0);
  }
  return (
    rows: rows,
    collapsedAncestorByChannelId: collapsedAncestorByChannelId,
  );
}

/// 将各频道未读数按可见树节点聚合；被折叠隐藏的后代未读累加到最顶层折叠祖先上。
Map<int, int> aggregateVisibleChannelUnread({
  required Map<int, int> unreadChannelCounts,
  required Map<int, int> collapsedAncestorByChannelId,
}) {
  if (unreadChannelCounts.isEmpty) {
    return const <int, int>{};
  }
  final result = <int, int>{};
  for (final entry in unreadChannelCounts.entries) {
    final count = entry.value;
    if (count <= 0) {
      continue;
    }
    final visibleId = collapsedAncestorByChannelId[entry.key] ?? entry.key;
    result[visibleId] = (result[visibleId] ?? 0) + count;
  }
  return result.isEmpty
      ? const <int, int>{}
      : Map<int, int>.unmodifiable(result);
}
