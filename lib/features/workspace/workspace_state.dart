import 'dart:async';

import 'package:flutter/services.dart' show TextEditingValue;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flspeak_ffi/flspeak_ffi.dart';

import '../../core/channel_display.dart';
import '../../core/models.dart';
import '../../core/providers.dart';
import '../../core/session_bootstrap.dart';

/// 用户在频道树里点开的频道，连同当时的服务器，避免换服务器后误用同号频道。
final selectedChannelProvider =
    NotifierProvider<SelectedChannelController, SelectedChannel?>(
      SelectedChannelController.new,
    );

typedef SelectedChannel = ({String? serverId, int channelId});

class SelectedChannelController extends Notifier<SelectedChannel?> {
  bool _didRestoreBootstrap = false;

  @override
  SelectedChannel? build() {
    ref.listen<String?>(
      sessionViewProvider.select((view) => view.activeServerId),
      (previous, next) {
        if (previous != next) {
          state = null;
        }
      },
    );
    final activeServerId = ref.read(sessionViewProvider).activeServerId;
    if (!_didRestoreBootstrap) {
      _didRestoreBootstrap = true;
      final bootstrap = ref.read(sessionBootstrapProvider);
      final restored = bootstrap?.restoredSelectedChannel;
      if (bootstrap != null &&
          restored != null &&
          activeServerId == bootstrap.initialView.activeServerId &&
          restored.serverId == activeServerId) {
        return restored;
      }
    }
    return null;
  }

  void select(int channelId, {String? serverId}) {
    ref.read(selectedMemberProvider.notifier).clear();
    state = (serverId: serverId, channelId: channelId);
    unawaited(
      ref.read(sessionViewProvider.notifier).subscribeChannel(channelId),
    );
  }

  /// 双击频道：立刻把高亮移过去，再让 core 移动自己。移动被服务端拒（密码、
  /// 权限）时退回 [fallback]——双击的第一次点击已经选过目标频道，所以「原位置」
  /// 只能由调用方在点下去之前记下；不回退的话主区域会停在一个自己没进去的频道上。
  /// 选中与加入放在一起，是因为 [activeChannelIdProvider] 的优先规则在此定义。
  Future<void> join(
    int channelId, {
    required String? serverId,
    required SelectedChannel? fallback,
    Future<bool> Function()? requestPassword,
  }) async {
    final origin = ref.read(sessionViewProvider);
    if (!origin.connected || origin.activeServerId != serverId) return;
    bool current() {
      if (!ref.mounted) return false;
      final view = ref.read(sessionViewProvider);
      return view.connected &&
          view.activeServerId == origin.activeServerId &&
          view.connectionEpoch == origin.connectionEpoch;
    }

    select(channelId, serverId: serverId);
    bool moved;
    try {
      moved = await ref
          .read(sessionViewProvider.notifier)
          .joinChannel(channelId);
    } on CoreError_ChannelPasswordRequired {
      if (!current()) return;
      moved = await requestPassword?.call() ?? false;
    }
    // 期间用户又换了目标时以新的为准，不回滚。
    if (current() &&
        !moved &&
        state == (serverId: serverId, channelId: channelId)) {
      state = fallback;
    }
  }
}

/// 选中的用户，连同当时的服务器以及快照信息。
typedef SelectedMember = ({
  String? serverId,
  int clientId,
  String uid,
  ClientView snapshot,
  int selectionEpoch,
});

final selectedMemberProvider =
    NotifierProvider<SelectedMemberController, SelectedMember?>(
      SelectedMemberController.new,
    );

class SelectedMemberController extends Notifier<SelectedMember?> {
  int _epoch = 0;
  bool _didRestoreBootstrap = false;

  @override
  SelectedMember? build() {
    ref.listen<String?>(
      sessionViewProvider.select((view) => view.activeServerId),
      (previous, next) {
        if (previous != next) {
          state = null;
        }
      },
    );
    final activeServerId = ref.read(sessionViewProvider).activeServerId;
    if (!_didRestoreBootstrap) {
      _didRestoreBootstrap = true;
      final bootstrap = ref.read(sessionBootstrapProvider);
      final restored = bootstrap?.restoredSelectedMember;
      if (bootstrap != null &&
          restored != null &&
          activeServerId == bootstrap.initialView.activeServerId &&
          restored.serverId == activeServerId) {
        if (restored.selectionEpoch > _epoch) {
          _epoch = restored.selectionEpoch;
        }
        return restored;
      }
    }
    return null;
  }

  void select(ClientView client, {String? serverId}) {
    state = (
      serverId: serverId,
      clientId: client.id,
      uid: client.uid,
      snapshot: client,
      selectionEpoch: ++_epoch,
    );
  }

  void clear() {
    state = null;
  }
}

/// 详情面板要展示的目标类型：频道详情或用户详情。
sealed class DetailsTarget {
  const DetailsTarget();
}

class ChannelDetailsTarget extends DetailsTarget {
  const ChannelDetailsTarget(this.channel);
  final ChannelView channel;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ChannelDetailsTarget &&
          runtimeType == other.runtimeType &&
          channel.id == other.channel.id;

  @override
  int get hashCode => channel.id.hashCode;
}

class MemberDetailsTarget extends DetailsTarget {
  const MemberDetailsTarget({required this.client, this.isOffline = false});
  final ClientView client;
  final bool isOffline;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MemberDetailsTarget &&
          runtimeType == other.runtimeType &&
          client.id == other.client.id &&
          client.uid == other.client.uid &&
          isOffline == other.isOffline;

  @override
  int get hashCode => Object.hash(client.id, client.uid, isOffline);
}

/// 详情页签当前展示的目标：优先选中的用户，其次私聊对象，最后退回到活动频道。
final activeDetailsTargetProvider = Provider<DetailsTarget?>((ref) {
  final selectedMember = ref.watch(selectedMemberProvider);
  final activeServerId = ref.watch(
    sessionViewProvider.select((view) => view.activeServerId),
  );

  if (selectedMember != null && selectedMember.serverId == activeServerId) {
    final live = ref.watch(
      sessionViewProvider.select(
        (view) => view.clients
            .where(
              (peer) =>
                  peer.id == selectedMember.clientId &&
                  peer.uid == selectedMember.uid,
            )
            .firstOrNull,
      ),
    );
    if (live != null) {
      return MemberDetailsTarget(client: live, isOffline: false);
    }
    return MemberDetailsTarget(
      client: selectedMember.snapshot,
      isOffline: true,
    );
  }

  final directRecipient = ref.watch(
    sessionViewProvider.select(
      (view) =>
          view.chatScope == ChatScope.direct ? view.directRecipient : null,
    ),
  );
  if (directRecipient != null) {
    return MemberDetailsTarget(client: directRecipient, isOffline: false);
  }

  final channelId = ref.watch(activeChannelIdProvider);
  if (channelId == null) return null;
  final channel = ref.watch(
    sessionViewProvider.select((view) => view.channelById(channelId)),
  );
  return channel == null ? null : ChannelDetailsTarget(channel);
});

/// 主区域正在展示的频道：优先用户点开的那一个，其次自己所在的频道，
/// 最后退到根频道的第一项。频道被服务端删掉时也能自然回到一个有效值。
final activeChannelIdProvider = Provider<int?>((ref) {
  final selected = ref.watch(selectedChannelProvider);
  final (:activeServerId, :selfChannelId, :channels) = ref.watch(
    sessionViewProvider.select(
      (view) => (
        activeServerId: view.activeServerId,
        selfChannelId: view.selfChannelId,
        channels: view.channels,
      ),
    ),
  );

  ChannelView? channelById(int id) {
    for (final channel in channels) {
      if (channel.id == id) return channel;
    }
    return null;
  }

  if (selected != null &&
      selected.serverId == activeServerId &&
      channelById(selected.channelId) != null) {
    return selected.channelId;
  }
  if (selfChannelId != null && channelById(selfChannelId) != null) {
    return selfChannelId;
  }
  // 兜底频道要挑用户真能进入的：spacer 是装饰频道，不参与选中；
  // 用排序后的顺序，保证「第一个」和树里展示的第一个一致。
  final roots = SessionView(channels: channels)
      .orderedRootChannels()
      .where((channel) => parseChannelSpacer(channel.name) == null);
  return roots.isEmpty ? null : roots.first.id;
});

/// 宽屏工作区主区域当前激活的页签；跨深休眠卸载与重建保持不变。
enum WorkspaceMainTab { chat, media, files, details }

final workspaceMainTabProvider =
    NotifierProvider<WorkspaceMainTabController, WorkspaceMainTab>(
      WorkspaceMainTabController.new,
    );

class WorkspaceMainTabController extends Notifier<WorkspaceMainTab> {
  bool _didRestoreBootstrap = false;

  @override
  WorkspaceMainTab build() {
    final key = ref.watch(
      sessionViewProvider.select(
        (view) => (view.activeServerId, view.connectionEpoch),
      ),
    );
    if (!_didRestoreBootstrap) {
      _didRestoreBootstrap = true;
      final bootstrap = ref.read(sessionBootstrapProvider);
      if (bootstrap != null &&
          key ==
              (
                bootstrap.initialView.activeServerId,
                bootstrap.initialView.connectionEpoch,
              )) {
        return bootstrap.restoredMainTab;
      }
    }
    return WorkspaceMainTab.chat;
  }

  void select(WorkspaceMainTab tab) {
    state = tab;
  }
}

/// 聊天草稿索引键：按服务器、频道、发送范围与私聊对象隔离，避免串稿。
typedef WorkspaceChatDraftKey = ({
  String? serverId,
  int channelId,
  ChatScope scope,
  String? recipientUid,
  int? recipientId,
});

/// 轻量聊天文本草稿仓库：深休眠卸载工作区子树期间保留未发送的文字输入。
final workspaceChatDraftsProvider =
    NotifierProvider<
      WorkspaceChatDraftsController,
      Map<WorkspaceChatDraftKey, TextEditingValue>
    >(WorkspaceChatDraftsController.new);

class WorkspaceChatDraftsController
    extends Notifier<Map<WorkspaceChatDraftKey, TextEditingValue>> {
  static const _maxEntries = 32;
  bool _didRestoreBootstrap = false;

  @override
  Map<WorkspaceChatDraftKey, TextEditingValue> build() {
    final activeServerId = ref.watch(
      sessionViewProvider.select((view) => view.activeServerId),
    );
    if (!_didRestoreBootstrap) {
      _didRestoreBootstrap = true;
      final bootstrap = ref.read(sessionBootstrapProvider);
      if (bootstrap != null &&
          activeServerId == bootstrap.initialView.activeServerId &&
          bootstrap.restoredChatDrafts.isNotEmpty) {
        return bootstrap.restoredChatDrafts;
      }
    }
    return const <WorkspaceChatDraftKey, TextEditingValue>{};
  }

  void save(WorkspaceChatDraftKey key, TextEditingValue value) {
    if (value.text.isEmpty) {
      if (!state.containsKey(key)) return;
      final next = Map<WorkspaceChatDraftKey, TextEditingValue>.of(state)
        ..remove(key);
      state = Map.unmodifiable(next);
      return;
    }
    if (state[key] == value) return;
    final next = Map<WorkspaceChatDraftKey, TextEditingValue>.of(state);
    next.remove(key);
    next[key] = value;
    while (next.length > _maxEntries) {
      next.remove(next.keys.first);
    }
    state = Map.unmodifiable(next);
  }
}
