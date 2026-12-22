import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flspeak/features/workspace/widgets/channel_tree_model.dart';

ChannelView _channel(int id, {int parentId = 0, String name = ''}) =>
    ChannelView(
      id: id,
      parentId: parentId,
      name: name.isEmpty ? 'Channel $id' : name,
      order: id - 1,
      description: '',
    );

ClientView _client(int id, int channelId, String name) => ClientView(
  id: id,
  channelId: channelId,
  uid: 'uid-$id',
  nickname: name,
  clientType: ClientType.standard,
);

void main() {
  test(
    'flattenChannelTree marks only parents with children and hides collapsed subtrees',
    () {
      final channels = [
        _channel(1, name: 'Root'),
        _channel(2, parentId: 1, name: 'Sub'),
        _channel(3, parentId: 2, name: 'Leaf'),
        _channel(4, name: 'Standalone'),
      ];
      final clients = [
        _client(10, 1, 'Alice'),
        _client(11, 2, 'Bob'),
        _client(12, 3, 'Carol'),
        _client(13, 4, 'Dave'),
      ];

      final expanded = flattenChannelTree(
        channels: channels,
        clients: clients,
        collapsedChannelIds: const <int>{},
      );
      expect(expanded.rows.length, 8);
      final rootRow = expanded.rows.first as ChannelTreeChannelRow;
      final standaloneRow = expanded.rows
          .whereType<ChannelTreeChannelRow>()
          .firstWhere((row) => row.channel.id == 4);
      expect(rootRow.hasChildren, isTrue);
      expect(rootRow.collapsed, isFalse);
      expect(standaloneRow.hasChildren, isFalse);
      expect(expanded.collapsedAncestorByChannelId, isEmpty);

      final collapsed = flattenChannelTree(
        channels: channels,
        clients: clients,
        collapsedChannelIds: const <int>{1},
      );
      final visibleChannelIds = collapsed.rows
          .whereType<ChannelTreeChannelRow>()
          .map((row) => row.channel.id)
          .toList();
      final visibleMemberIds = collapsed.rows
          .whereType<ChannelTreeMemberRow>()
          .map((row) => row.client.id)
          .toList();
      expect(visibleChannelIds, equals([1, 4]));
      expect(visibleMemberIds, equals([13]));
      expect(
        collapsed.collapsedAncestorByChannelId,
        equals({1: 1, 2: 1, 3: 1}),
      );
    },
  );

  test(
    'aggregateVisibleChannelUnread folds hidden subtree unreads onto the topmost collapsed ancestor',
    () {
      final aggregated = aggregateVisibleChannelUnread(
        unreadChannelCounts: const {1: 2, 2: 3, 3: 4, 4: 5},
        collapsedAncestorByChannelId: const {1: 1, 2: 1, 3: 1},
      );
      expect(aggregated, equals({1: 9, 4: 5}));
    },
  );
}
