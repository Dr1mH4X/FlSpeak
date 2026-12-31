import 'dart:typed_data';

import 'package:flspeak_ffi/flspeak_ffi.dart';

import '../l10n/app_localizations.dart';

/// 文字消息的投递范围，由协议里的 `targetMode` 归一化而来。
enum ChatScope {
  direct(1),
  channel(2),
  server(3);

  const ChatScope(this.protocolMode);

  /// TeamSpeak 的 TextMessageTargetMode。
  final int protocolMode;

  static ChatScope fromProtocol(int mode) => switch (mode) {
    2 => ChatScope.channel,
    3 => ChatScope.server,
    _ => ChatScope.direct,
  };
}

/// 聊天消息的界面模型：FFI 事件把同名字段内联在 `CoreEvent.textMessage` 上。
class ChatMessage {
  const ChatMessage({
    this.seq = 0,
    this.historyCursor = 0,
    required this.from,
    required this.fromUid,
    required this.text,
    required this.at,
    required this.scope,
    required this.targetId,
    this.fromId = 0,
    this.peerUid = '',
    this.fromSelf = false,
  });

  final int seq;

  /// 磁盘历史分片游标（未落盘或旧记录为 0）。
  final int historyCursor;
  final String from;
  final String fromUid;
  final int fromId;
  final String text;
  final DateTime at;
  final ChatScope scope;

  /// 频道消息是频道 id，私聊是收件客户端 id，服务器广播为 0。
  final int targetId;

  /// 私聊对话的另一方 UID；频道与服务器广播为空。
  ///
  /// 客户端 id 每次连接都会变，私聊列表与历史归类只认这个字段。
  final String peerUid;

  /// 是否为自己发出的消息；由 Rust 按发送方与历史记录计算。
  final bool fromSelf;

  factory ChatMessage.fromCore(CoreMessage message) => ChatMessage(
    seq: message.seq,
    historyCursor: message.historyCursor,
    from: message.from,
    fromUid: message.fromUid,
    fromId: message.fromId,
    text: message.message,
    at: DateTime.fromMillisecondsSinceEpoch(message.at),
    scope: ChatScope.fromProtocol(message.targetMode),
    targetId: message.targetId,
    peerUid: message.peerUid,
    fromSelf: message.fromSelf,
  );
}

/// 服务器展示名：优先用户备注（或建连后自动回填的虚拟服务器名），为空时回退主机名。
String serverDisplayName(ServerProfileView server) {
  final label = server.label.trim();
  if (label.isNotEmpty) {
    return label;
  }
  final host = server.host.trim();
  return host.isNotEmpty ? host : server.id;
}

/// 统一频道成员排序：`talkPower` 降序 → `nickname` 不区分大小写升序 → `id` 升序。
int compareClients(ClientView a, ClientView b) {
  final byPower = b.talkPower.compareTo(a.talkPower);
  if (byPower != 0) return byPower;
  final byName = a.nickname.toLowerCase().compareTo(b.nickname.toLowerCase());
  if (byName != 0) return byName;
  return a.id.compareTo(b.id);
}

List<ClientView> sortClients(Iterable<ClientView> clients) {
  final sorted = clients.toList();
  sorted.sort(compareClients);
  return sorted;
}

const CoreSoundCuesSettings defaultSoundCuesSettings = CoreSoundCuesSettings(
  enabled: true,
  volumePercent: 100,
  events: CoreSoundCueEventToggles(
    connection: true,
    channel: true,
    poke: true,
    directMessage: true,
    microphone: true,
    speaker: true,
    screenShare: true,
  ),
  customFiles: <CoreSoundCueCustomFile>[],
);

enum SoundCueGroup {
  connection,
  channel,
  poke,
  directMessage,
  microphone,
  speaker,
  screenShare,
}

enum SoundCueKind {
  connect('connect', SoundCueGroup.connection),
  disconnect('disconnect', SoundCueGroup.connection),
  channelJoin('channel_join', SoundCueGroup.channel),
  channelLeave('channel_leave', SoundCueGroup.channel),
  poke('poke', SoundCueGroup.poke),
  dmReceive('dm_receive', SoundCueGroup.directMessage),
  micUnmute('mic_unmute', SoundCueGroup.microphone),
  micMute('mic_mute', SoundCueGroup.microphone),
  speakerUnmute('speaker_unmute', SoundCueGroup.speaker),
  speakerMute('speaker_mute', SoundCueGroup.speaker),
  streamStart('stream_start', SoundCueGroup.screenShare),
  streamJoin('stream_join', SoundCueGroup.screenShare),
  streamStop('stream_stop', SoundCueGroup.screenShare);

  const SoundCueKind(this.id, this.group);

  final String id;
  final SoundCueGroup group;

  String get assetPath => 'assets/sounds/$id.ogg';
}

List<SoundCueKind> cuesForGroup(SoundCueGroup group) => SoundCueKind.values
    .where((cue) => cue.group == group)
    .toList(growable: false);

String formatSignedPercent(int offset) {
  final clamped = offset.clamp(-100, 100);
  return clamped >= 0 ? '+$clamped%' : '$clamped%';
}

/// 单段会话历史分页的隔离键。
typedef ChatConversationKey = ({
  ChatScope scope,
  int channelId,
  String peerUid,
});

/// 单个会话按需向上分页加载出的更早历史状态。
class ConversationHistoryState {
  const ConversationHistoryState({
    this.olderMessages = const <ChatMessage>[],
    this.hasMore = false,
    this.oldestCursor,
    this.loading = false,
    this.initialProbeDone = false,
  });

  final List<ChatMessage> olderMessages;
  final bool hasMore;
  final int? oldestCursor;
  final bool loading;
  final bool initialProbeDone;

  ConversationHistoryState copyWith({
    List<ChatMessage>? olderMessages,
    bool? hasMore,
    Object? oldestCursor = _unset,
    bool? loading,
    bool? initialProbeDone,
  }) => ConversationHistoryState(
    olderMessages: olderMessages ?? this.olderMessages,
    hasMore: hasMore ?? this.hasMore,
    oldestCursor: identical(oldestCursor, _unset)
        ? this.oldestCursor
        : oldestCursor as int?,
    loading: loading ?? this.loading,
    initialProbeDone: initialProbeDone ?? this.initialProbeDone,
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ConversationHistoryState &&
          identical(other.olderMessages, olderMessages) &&
          other.hasMore == hasMore &&
          other.oldestCursor == oldestCursor &&
          other.loading == loading &&
          other.initialProbeDone == initialProbeDone;

  @override
  int get hashCode => Object.hash(
    identityHashCode(olderMessages),
    hasMore,
    oldestCursor,
    loading,
    initialProbeDone,
  );
}

const Object _unset = Object();

/// `CoreEvent` 流收敛出的界面状态。页面只读这个快照。
class SessionView {
  const SessionView({
    this.state = const CoreSessionState.disconnected(),
    this.servers = const <ServerProfileView>[],
    this.identities = const <IdentityView>[],
    this.activeIdentityId,
    this.connectedIdentityId,
    this.identityStoreLocked = false,
    this.serverIconBytes = const <String, Uint8List>{},
    this.channels = const <ChannelView>[],
    this.clients = const <ClientView>[],
    this.messages = const <ChatMessage>[],
    this.hasMoreServerHistory = false,
    this.oldestServerHistoryCursor,
    this.conversationHistory =
        const <ChatConversationKey, ConversationHistoryState>{},
    this.activeServerId,
    this.chatScope = ChatScope.server,
    this.directRecipientUid,
    this.directRecipientId,
    this.unreadScopes = const <ChatScope>{},
    this.unreadPeers = const <String>{},
    this.unreadChannelCounts = const <int, int>{},
    this.busy = false,
    this.failureSeq = 0,
    this.connectionEpoch = 0,
    this.accessRevision = 0,
    this.muted = false,
    this.deafened = false,
    this.away = false,
    this.voiceInputReady = false,
    this.voiceOutputReady = false,
    this.speaking = const <int>{},
    this.selfSpeaking = false,
    this.pttMode = false,
    this.testingMic = false,
    this.micGainDb = 0,
    this.memberAudioByUid = const <String, CoreMemberAudioOverride>{},
    this.soundCues = defaultSoundCuesSettings,
    this.identityUpgradeTarget,
    this.identityUpgradeIdentityId,
    this.transfers = const {},
    this.activeFileDownloads = const {},
    this.channelTransferIds = const {},
    this.hydratedActiveTransferCount = 0,
    this.streams = const <StreamView>[],
    this.watchingStreamId,
    this.network,
    this.networkPanelPinned = false,
    this.secretsLocked = false,
    this.typingPeers = const <TypingPeerView>[],
    this.channelDescriptionRevisions = const <int, int>{},
    this.selfAvatarSnapshotRevisions = const <String, int>{},
    this.pendingConnectPassword,
  });

  final Map<int, FileTransfer> transfers;
  final Map<(int, int), int?> activeFileDownloads;

  /// 按 `(connectionEpoch, channelId)` 记录当前频道仍在进行中的文件传输 ID（含上传、下载与批量操作）。
  final Map<(int, int), List<int>> channelTransferIds;

  /// 水合快照携带的进行中文件传输数量；在新传输事件抵达前继续阻止无头卸载。
  final int hydratedActiveTransferCount;
  final List<StreamView> streams;
  final String? watchingStreamId;
  final CoreSessionState state;
  final NetworkTelemetry? network;

  /// 网络遥测面板是否固定为常开；只在当前连接内有效。
  final bool networkPanelPinned;
  final List<ServerProfileView> servers;

  /// 本地多身份列表快照。
  final List<IdentityView> identities;

  /// 全局默认激活身份 ID；未加载时为 `null`。
  final String? activeIdentityId;

  /// 当前连接、连接中或重连中会话钉死的身份 ID。
  final String? connectedIdentityId;

  /// 本地身份目录或旧文件损坏锁定写入时为 `true`。
  final bool identityStoreLocked;

  final Map<String, Uint8List> serverIconBytes;
  final List<ChannelView> channels;
  final List<ClientView> clients;
  final List<ChatMessage> messages;

  /// 磁盘上是否仍存在比当前热窗口更早的历史分片记录。
  final bool hasMoreServerHistory;

  /// 当前热窗口中最早一条已落盘记录的分片游标。
  final int? oldestServerHistoryCursor;

  /// 按会话范围缓存的向上分页历史状态。
  final Map<ChatConversationKey, ConversationHistoryState> conversationHistory;

  /// 本次连接使用的档案 id。协议层一次只维持一个连接，界面用它标记哪台服务器在线。
  final String? activeServerId;

  /// 输入框当前投递范围。
  final ChatScope chatScope;
  final String? directRecipientUid;
  final int? directRecipientId;

  /// 当前范围之外收到、尚未打开的消息来源；频道与服务器广播按范围合并。
  final Set<ChatScope> unreadScopes;

  /// 有未读私聊的对方 UID。
  final Set<String> unreadPeers;

  /// 按频道 ID 记录的未读消息数（供频道树徽标与父级聚合）。
  final Map<int, int> unreadChannelCounts;

  bool get hasUnreadChat =>
      unreadScopes.isNotEmpty ||
      unreadPeers.isNotEmpty ||
      unreadChannelCounts.isNotEmpty;

  ClientView? get directRecipient {
    if (directRecipientId != null) {
      for (final client in clients) {
        if (client.id == directRecipientId &&
            client.uid == directRecipientUid &&
            client.id != selfClientId) {
          return client;
        }
      }
      return null;
    }
    final matches = clients
        .where(
          (client) =>
              client.uid == directRecipientUid && client.id != selfClientId,
        )
        .toList();
    return matches.length == 1 ? matches.first : null;
  }

  /// 查找可作为踢人目标的同连接在线成员；自身与频道内已切换频道的成员返回 `null`。
  ClientView? findKickablePeer(ClientView recipient, KickTarget target) {
    for (final client in clients) {
      if (client.id == recipient.id &&
          client.uid == recipient.uid &&
          client.id != selfClientId) {
        if (target == KickTarget.server ||
            client.channelId == recipient.channelId) {
          return client;
        }
        return null;
      }
    }
    return null;
  }

  final bool busy;

  /// 连接失败或被拒事件的序号。只给连接页判断等待状态，不渲染。
  final int failureSeq;

  final int connectionEpoch;

  /// 权限与成员组快照的单调递增版本号；用于通知下游衍生 Provider 触发重查。
  final int accessRevision;

  /// 自己是否处于静音/聋听状态；由 Rust 的 Voice 事件确认。
  final bool muted;
  final bool deafened;

  /// 自己是否标记了离开；只是服务器上的标志，不影响音频。
  final bool away;
  final bool voiceInputReady;
  final bool voiceOutputReady;

  /// 当前正在说话的客户端 id。只在集合变化时由 Rust 推送。
  final Set<int> speaking;

  /// 本端 VAD/PTT 是否正在发送。
  final bool selfSpeaking;

  final bool pttMode;

  /// 是否正在测试麦克风；未连接时也据此放行电平。
  final bool testingMic;

  /// 当前生效输入设备的麦克风增益（dB，范围 -20..=20）。
  final int micGainDb;

  /// 按远端成员 UID 记录的本地音量偏移与本地静音覆盖。
  final Map<String, CoreMemberAudioOverride> memberAudioByUid;

  /// 本地提示音总开关、音量、分组开关与自定义文件映射。
  final CoreSoundCuesSettings soundCues;

  /// 非空表示正在提升身份等级，值为目标等级。
  final int? identityUpgradeTarget;

  /// 正在提升安全等级的身份 ID。
  final String? identityUpgradeIdentityId;

  /// 本地加密凭据库锁定状态（读取或解密失败时阻断写入，需用户确认重置后恢复）。
  final bool secretsLocked;

  /// 私聊正在输入中的活跃对端列表（按 `clientId` 排序）。
  final List<TypingPeerView> typingPeers;

  /// 按频道 ID 记录的描述缓存失效版本号，收到编辑或删子树通知后仅使受影响频道重查。
  final Map<int, int> channelDescriptionRevisions;

  /// 按身份 ID 记录的离线自头像快照失效版本号，上传/删除头像或删除身份时递增。
  final Map<String, int> selfAvatarSnapshotRevisions;

  /// 自动重连触发建连密码弹窗的待处理请求；由根视图消费并清空。
  final ({String serverId, ConnectPasswordKindView kind, int seq})?
  pendingConnectPassword;

  bool get connected => state is CoreSessionState_Connected;
  bool get connecting => state is CoreSessionState_Connecting;
  bool get reconnecting => state is CoreSessionState_Reconnecting;

  int? get reconnectAttempt => switch (state) {
    CoreSessionState_Reconnecting(:final attempt) => attempt,
    _ => null,
  };

  int? get reconnectDelayMs => switch (state) {
    CoreSessionState_Reconnecting(:final delayMs) => delayMs,
    _ => null,
  };

  int? get selfClientId => switch (state) {
    CoreSessionState_Connected(:final clientId) => clientId,
    _ => null,
  };

  /// 当前频道。协议里频道 id 0 表示还没落到任何频道，这种情况按「不在频道里」处理。
  int? get selfChannelId => switch (state) {
    CoreSessionState_Connected(:final channelId) when channelId != 0 =>
      channelId,
    _ => null,
  };

  bool get screenShareSupported => switch (state) {
    CoreSessionState_Connected(:final screenShareSupported) =>
      screenShareSupported,
    _ => false,
  };

  ServerProfileView? get activeServer {
    final id = activeServerId;
    if (id == null) {
      return null;
    }
    for (final server in servers) {
      if (server.id == id) {
        return server;
      }
    }
    return null;
  }

  static IdentityView? findIdentityById(
    List<IdentityView> identities,
    String? id,
  ) {
    if (id == null || id.isEmpty) {
      return null;
    }
    for (final identity in identities) {
      if (identity.id == id) {
        return identity;
      }
    }
    return null;
  }

  static IdentityView? resolveActiveIdentity(
    List<IdentityView> identities,
    String? activeIdentityId,
  ) {
    final direct = findIdentityById(identities, activeIdentityId);
    if (direct != null) {
      return direct;
    }
    return identities.isNotEmpty ? identities.first : null;
  }

  /// 解析服务器档案生效的身份：当绑定的 `identityId` 在本地身份列表中存在（含已损坏身份）时
  /// 直接归属该绑定身份，仅在未绑定或绑定 ID 已不存在时回退激活身份（与 Rust `Actor::connect` 一致）。
  static IdentityView? resolveEffectiveIdentityForServer(
    List<IdentityView> identities,
    String? activeIdentityId,
    ServerProfileView profile,
  ) =>
      findIdentityById(identities, profile.identityId) ??
      resolveActiveIdentity(identities, activeIdentityId);

  static int countServersForIdentity(
    List<ServerProfileView> servers,
    List<IdentityView> identities,
    String? activeIdentityId,
    String identityId,
  ) {
    if (identityId.isEmpty) {
      return 0;
    }
    var count = 0;
    for (final server in servers) {
      if (resolveEffectiveIdentityForServer(
            identities,
            activeIdentityId,
            server,
          )?.id ==
          identityId) {
        count++;
      }
    }
    return count;
  }

  static int countBoundServersForIdentity(
    List<ServerProfileView> servers,
    String identityId,
  ) {
    if (identityId.isEmpty) {
      return 0;
    }
    var count = 0;
    for (final server in servers) {
      if (server.identityId == identityId) {
        count++;
      }
    }
    return count;
  }

  IdentityView? identityById(String? id) => findIdentityById(identities, id);

  IdentityView? get activeIdentity =>
      resolveActiveIdentity(identities, activeIdentityId);

  IdentityView? get connectedIdentity => identityById(connectedIdentityId);

  /// 解析服务器档案生效的身份：绑定身份存在（含损坏身份）即归属该身份，否则回退激活身份。
  IdentityView? effectiveIdentityForServer(ServerProfileView profile) =>
      resolveEffectiveIdentityForServer(identities, activeIdentityId, profile);

  /// 当前实际使用指定身份连接的服务器数量（含显式绑定与跟随激活身份的服务器）。
  int serverCountForIdentity(String identityId) => countServersForIdentity(
    servers,
    identities,
    activeIdentityId,
    identityId,
  );

  /// 显式绑定到指定身份的服务器数量（删除身份时将自动解除绑定）。
  int boundServerCountForIdentity(String identityId) =>
      countBoundServersForIdentity(servers, identityId);

  ChannelView? channelById(int id) {
    for (final channel in channels) {
      if (channel.id == id) {
        return channel;
      }
    }
    return null;
  }

  /// 生成当前频道在树中的 `/` 分隔路径（按 TeamSpeak 默认频道格式转义 `\` 与 `/`）。
  String? channelPathOf(int channelId) {
    final segments = <String>[];
    final visited = <int>{};
    var current = channelById(channelId);
    while (current != null && visited.add(current.id)) {
      segments.add(current.name.replaceAll(r'\', r'\\').replaceAll('/', r'\/'));
      if (current.parentId == 0) {
        break;
      }
      current = channelById(current.parentId);
    }
    if (segments.isEmpty) {
      return null;
    }
    return segments.reversed.join('/');
  }

  /// 父频道指向不存在的频道时（例如被权限过滤掉）也算根，避免整棵子树消失。
  List<ChannelView> rootChannels() => channels
      .where((channel) => channelById(channel.parentId) == null)
      .toList();

  List<ChannelView> childrenOf(int parentId) =>
      channels.where((channel) => channel.parentId == parentId).toList();

  /// 由 Rust 快照阶段按 `channel_order` 链表排序后的根频道列表。
  List<ChannelView> orderedRootChannels() => rootChannels();

  List<ChannelView> orderedChildrenOf(int parentId) => childrenOf(parentId);

  List<ClientView> clientsIn(int channelId) =>
      sortClients(clients.where((client) => client.channelId == channelId));

  int totalIn(int channelId) {
    var count = clientsIn(channelId).length;
    for (final child in childrenOf(channelId)) {
      count += totalIn(child.id);
    }
    return count;
  }

  ClientView? get selfClient {
    final id = selfClientId;
    if (id == null) {
      return null;
    }
    for (final client in clients) {
      if (client.id == id) {
        return client;
      }
    }
    return null;
  }

  StreamView? get watchingStream {
    final id = watchingStreamId;
    if (id == null) {
      return null;
    }
    for (final stream in streams) {
      if (stream.id == id) {
        return stream;
      }
    }
    return null;
  }

  StreamView? streamForClient(int clientId) {
    if (!screenShareSupported) return null;
    for (final stream in streams) {
      if (stream.clientId == clientId) {
        return stream;
      }
    }
    return null;
  }

  CoreMemberAudioOverride? memberAudioFor(String uid) =>
      uid.isEmpty ? null : memberAudioByUid[uid];

  bool isLocallyMuted(String uid) =>
      uid.isNotEmpty && (memberAudioByUid[uid]?.muted ?? false);

  bool isClientLocallyMutedVisible(ClientView client) =>
      client.isServerQuery || client.id == selfClientId
      ? false
      : isLocallyMuted(client.uid);

  int memberVolumeOffsetFor(String uid) =>
      memberAudioByUid[uid]?.volumeOffsetPercent ?? 0;

  bool isClientSpeakingVisible(ClientView client) => client.isServerQuery
      ? false
      : client.id == selfClientId
      ? selfSpeaking
      : (speaking.contains(client.id) && !isLocallyMuted(client.uid));

  /// 该成员当前是否应在界面上展示屏幕共享徽标：本频道以可观看流清单为准，
  /// 其他频道在尚未切换前以服务端回显的 `isStreaming` 补齐。
  bool isClientSharingScreen(ClientView client) {
    if (!screenShareSupported || client.isServerQuery) return false;
    if (streamForClient(client.id) != null) {
      return true;
    }
    return client.id != selfClientId &&
        client.channelId != selfChannelId &&
        client.isStreaming;
  }

  /// 当前范围下要显示的消息。默认看自己所在的频道。
  ///
  /// 一个范围只显示一类消息；别处收到的消息由输入框范围按钮的红点提示。
  List<ChatMessage> visibleMessages({int? channelId}) {
    final scopeChannel = channelId ?? selfChannelId;
    return messages.where((message) {
      return switch (chatScope) {
        ChatScope.server => message.scope == ChatScope.server,
        ChatScope.channel =>
          message.scope == ChatScope.channel &&
              message.targetId == scopeChannel,
        ChatScope.direct =>
          message.scope == ChatScope.direct &&
              directRecipientUid != null &&
              (message.peerUid.isNotEmpty
                  // 加字段前的历史记录没有 peer_uid，对方的发言仍能按 UID 认领。
                  ? message.peerUid == directRecipientUid
                  : !message.fromSelf && message.fromUid == directRecipientUid),
      };
    }).toList();
  }

  ChatConversationKey conversationKeyFor({int? channelId}) => (
    scope: chatScope,
    channelId: chatScope == ChatScope.channel
        ? (channelId ?? selfChannelId ?? 0)
        : 0,
    peerUid: chatScope == ChatScope.direct ? (directRecipientUid ?? '') : '',
  );

  ConversationHistoryState historyPagingState({int? channelId}) {
    final key = conversationKeyFor(channelId: channelId);
    final existing = conversationHistory[key];
    if (existing != null) {
      return existing;
    }
    return ConversationHistoryState(
      hasMore: hasMoreServerHistory,
      oldestCursor: oldestServerHistoryCursor,
    );
  }

  /// 合并某会话已分页加载的更早历史与实时热窗口消息，按非零 `historyCursor` 去重。
  List<ChatMessage> conversationMessages({int? channelId}) {
    final visible = visibleMessages(channelId: channelId);
    final key = conversationKeyFor(channelId: channelId);
    final older = conversationHistory[key]?.olderMessages;
    if (older == null || older.isEmpty) {
      return visible;
    }
    final seenCursors = <int>{};
    final merged = <ChatMessage>[];
    for (final msg in older) {
      if (msg.historyCursor > 0 && !seenCursors.add(msg.historyCursor)) {
        continue;
      }
      merged.add(msg);
    }
    for (final msg in visible) {
      if (msg.historyCursor > 0 && !seenCursors.add(msg.historyCursor)) {
        continue;
      }
      merged.add(msg);
    }
    return merged;
  }

  SessionView copyWith({
    Object? network = _unset,
    Map<int, FileTransfer>? transfers,
    Map<(int, int), int?>? activeFileDownloads,
    Map<(int, int), List<int>>? channelTransferIds,
    int? hydratedActiveTransferCount,
    List<StreamView>? streams,
    Object? watchingStreamId = _unset,
    CoreSessionState? state,
    List<ServerProfileView>? servers,
    List<IdentityView>? identities,
    Object? activeIdentityId = _unset,
    Object? connectedIdentityId = _unset,
    bool? identityStoreLocked,
    Map<String, Uint8List>? serverIconBytes,
    List<ChannelView>? channels,
    List<ClientView>? clients,
    List<ChatMessage>? messages,
    bool? hasMoreServerHistory,
    Object? oldestServerHistoryCursor = _unset,
    Map<ChatConversationKey, ConversationHistoryState>? conversationHistory,
    Object? activeServerId = _unset,
    ChatScope? chatScope,
    Object? directRecipientUid = _unset,
    Object? directRecipientId = _unset,
    Set<ChatScope>? unreadScopes,
    Set<String>? unreadPeers,
    Map<int, int>? unreadChannelCounts,
    bool? busy,
    int? failureSeq,
    int? connectionEpoch,
    int? accessRevision,
    bool? muted,
    bool? deafened,
    bool? away,
    bool? voiceInputReady,
    bool? voiceOutputReady,
    Set<int>? speaking,
    bool? selfSpeaking,
    bool? pttMode,
    bool? testingMic,
    int? micGainDb,
    Map<String, CoreMemberAudioOverride>? memberAudioByUid,
    CoreSoundCuesSettings? soundCues,
    Object? identityUpgradeTarget = _unset,
    Object? identityUpgradeIdentityId = _unset,
    bool? networkPanelPinned,
    bool? secretsLocked,
    List<TypingPeerView>? typingPeers,
    Map<int, int>? channelDescriptionRevisions,
    Map<String, int>? selfAvatarSnapshotRevisions,
    Object? pendingConnectPassword = _unset,
  }) => SessionView(
    network: identical(network, _unset)
        ? this.network
        : network as NetworkTelemetry?,
    networkPanelPinned: networkPanelPinned ?? this.networkPanelPinned,
    secretsLocked: secretsLocked ?? this.secretsLocked,
    typingPeers: typingPeers ?? this.typingPeers,
    channelDescriptionRevisions:
        channelDescriptionRevisions ?? this.channelDescriptionRevisions,
    selfAvatarSnapshotRevisions:
        selfAvatarSnapshotRevisions ?? this.selfAvatarSnapshotRevisions,
    pendingConnectPassword: identical(pendingConnectPassword, _unset)
        ? this.pendingConnectPassword
        : pendingConnectPassword
              as ({String serverId, ConnectPasswordKindView kind, int seq})?,
    transfers: transfers ?? this.transfers,
    activeFileDownloads: activeFileDownloads ?? this.activeFileDownloads,
    channelTransferIds: channelTransferIds ?? this.channelTransferIds,
    hydratedActiveTransferCount:
        hydratedActiveTransferCount ?? this.hydratedActiveTransferCount,
    streams: streams ?? this.streams,
    watchingStreamId: identical(watchingStreamId, _unset)
        ? this.watchingStreamId
        : watchingStreamId as String?,
    state: state ?? this.state,
    servers: servers ?? this.servers,
    identities: identities ?? this.identities,
    activeIdentityId: identical(activeIdentityId, _unset)
        ? this.activeIdentityId
        : activeIdentityId as String?,
    connectedIdentityId: identical(connectedIdentityId, _unset)
        ? this.connectedIdentityId
        : connectedIdentityId as String?,
    identityStoreLocked: identityStoreLocked ?? this.identityStoreLocked,
    serverIconBytes: serverIconBytes ?? this.serverIconBytes,
    channels: channels ?? this.channels,
    clients: clients ?? this.clients,
    messages: messages ?? this.messages,
    hasMoreServerHistory: hasMoreServerHistory ?? this.hasMoreServerHistory,
    oldestServerHistoryCursor: identical(oldestServerHistoryCursor, _unset)
        ? this.oldestServerHistoryCursor
        : oldestServerHistoryCursor as int?,
    conversationHistory: conversationHistory ?? this.conversationHistory,
    activeServerId: identical(activeServerId, _unset)
        ? this.activeServerId
        : activeServerId as String?,
    chatScope: chatScope ?? this.chatScope,
    directRecipientUid: identical(directRecipientUid, _unset)
        ? this.directRecipientUid
        : directRecipientUid as String?,
    directRecipientId: identical(directRecipientId, _unset)
        ? this.directRecipientId
        : directRecipientId as int?,
    unreadScopes: unreadScopes ?? this.unreadScopes,
    unreadPeers: unreadPeers ?? this.unreadPeers,
    unreadChannelCounts: unreadChannelCounts ?? this.unreadChannelCounts,
    busy: busy ?? this.busy,
    failureSeq: failureSeq ?? this.failureSeq,
    connectionEpoch: connectionEpoch ?? this.connectionEpoch,
    accessRevision: accessRevision ?? this.accessRevision,
    muted: muted ?? this.muted,
    deafened: deafened ?? this.deafened,
    away: away ?? this.away,
    voiceInputReady: voiceInputReady ?? this.voiceInputReady,
    voiceOutputReady: voiceOutputReady ?? this.voiceOutputReady,
    speaking: speaking ?? this.speaking,
    selfSpeaking: selfSpeaking ?? this.selfSpeaking,
    pttMode: pttMode ?? this.pttMode,
    testingMic: testingMic ?? this.testingMic,
    micGainDb: micGainDb ?? this.micGainDb,
    memberAudioByUid: memberAudioByUid ?? this.memberAudioByUid,
    soundCues: soundCues ?? this.soundCues,
    identityUpgradeTarget: identical(identityUpgradeTarget, _unset)
        ? this.identityUpgradeTarget
        : identityUpgradeTarget as int?,
    identityUpgradeIdentityId: identical(identityUpgradeIdentityId, _unset)
        ? this.identityUpgradeIdentityId
        : identityUpgradeIdentityId as String?,
  );
}

/// 将字节数格式化为界面可读的短文本。
String formatByteSize(int bytes) {
  if (bytes >= 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GiB';
  }
  if (bytes >= 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MiB';
  }
  if (bytes >= 1024) {
    return '${(bytes / 1024).toStringAsFixed(1)} KiB';
  }
  return '$bytes B';
}

/// 把 FFI 错误映射为当前 locale 的文案。
/// 将 UTC Unix 秒时间戳转为本地时区 `YYYY-MM-DD`。
String formatLocalEpochDate(int epochSeconds) {
  final date = DateTime.fromMillisecondsSinceEpoch(
    epochSeconds * 1000,
    isUtc: true,
  ).toLocal();
  final year = date.year.toString().padLeft(4, '0');
  final month = date.month.toString().padLeft(2, '0');
  final day = date.day.toString().padLeft(2, '0');
  return '$year-$month-$day';
}

/// 将 UTC Unix 秒时间戳转为本地时区 `YYYY-MM-DD HH:mm`。
String formatLocalEpochDateTime(int epochSeconds) {
  final date = DateTime.fromMillisecondsSinceEpoch(
    epochSeconds * 1000,
    isUtc: true,
  ).toLocal();
  final year = date.year.toString().padLeft(4, '0');
  final month = date.month.toString().padLeft(2, '0');
  final day = date.day.toString().padLeft(2, '0');
  final hour = date.hour.toString().padLeft(2, '0');
  final minute = date.minute.toString().padLeft(2, '0');
  return '$year-$month-$day $hour:$minute';
}

String describeCoreError(
  CoreError error,
  AppLocalizations l10n,
) => switch (error) {
  CoreError_InvalidAddress() => l10n.errorInvalidAddress,
  CoreError_BlockedAddress() => l10n.errorBlockedAddress,
  CoreError_Connection() => l10n.errorConnectionFailed,
  CoreError_Timeout() => l10n.noticeConnectTimeout,
  CoreError_ConnectCancelled() => l10n.errorConnectionFailed,
  CoreError_ConnectRejected() => l10n.noticeConnectDenied,
  CoreError_IdentityUpgradeStarted() => l10n.errorConnectionFailed,
  CoreError_InvalidParameterSize() => l10n.noticeInvalidParameterSize,
  CoreError_ServerPasswordRequired() => l10n.serverPasswordWrong,
  CoreError_ChannelPasswordRequired() => l10n.channelPasswordWrong,
  CoreError_PrivilegeKeyInvalid() => l10n.privilegeKeyInvalid,
  CoreError_PrivilegeKeyPermissionDenied() => l10n.privilegeKeyPermissionDenied,
  CoreError_SecretsLocked() => l10n.secretsLockedHint,
  CoreError_IdentityStoreLocked() => l10n.errorIdentityStoreLocked,
  CoreError_IdentityNotFound() => l10n.errorIdentityNotFound,
  CoreError_IdentityCorrupted() => l10n.errorIdentityCorrupted,
  CoreError_IdentityAlreadyExists() => l10n.errorIdentityAlreadyExists,
  CoreError_IdentityInUse() => l10n.errorIdentityInUse,
  CoreError_IdentityIsLast() => l10n.errorIdentityIsLast,
  CoreError_IdentityUpgrading() => l10n.errorIdentityUpgrading,
  CoreError_IdentityImportTooLarge(:final maxBytes) =>
    l10n.errorIdentityImportTooLarge(formatByteSize(maxBytes)),
  CoreError_IdentityImportInvalid() => l10n.errorIdentityImportInvalid,
  CoreError_IdentityImportReadFailed() => l10n.errorIdentityImportReadFailed,
  CoreError_AvatarTooLarge(:final maxBytes) =>
    maxBytes == null
        ? l10n.avatarTooLarge
        : l10n.avatarTooLargeWithLimit(formatByteSize(maxBytes)),
  CoreError_AvatarPermissionDenied() => l10n.avatarPermissionDenied,
  CoreError_AvatarUnsupportedFormat() => l10n.avatarUnsupportedFormat,
  CoreError_AvatarUnavailable() => l10n.avatarUnavailable,
  CoreError_ImageTooLarge(:final maxBytes) => l10n.chatImageTooLargeWithLimit(
    formatByteSize(maxBytes),
  ),
  CoreError_ImageUnsupportedFormat() => l10n.chatImageUnsupportedFormat,
  CoreError_ExternalImageConfirmationRequired() =>
    l10n.chatExternalImageTapToLoad,
  CoreError_CloudCdkInvalid() => l10n.cloudImageErrorInvalid,
  CoreError_CloudCdkExpired() => l10n.cloudImageErrorExpired,
  CoreError_CloudCdkBlocked() => l10n.cloudImageErrorBlocked,
  CoreError_CloudQuotaExceeded(:final resetsAt) =>
    (resetsAt != null && resetsAt > 0)
        ? l10n.cloudImageErrorQuotaExceededWithReset(
            formatLocalEpochDate(resetsAt),
          )
        : l10n.cloudImageErrorQuotaExceeded,
  CoreError_CloudDailyIpLimit() => l10n.cloudImageErrorDailyIpLimit,
  CoreError_CloudContentBlocked() => l10n.cloudImageErrorContentBlocked,
  CoreError_FileAlreadyExists() => l10n.fileAlreadyExists,
  CoreError_FileNotFound() => l10n.fileNotFound,
  CoreError_FilePermissionDenied() => l10n.filePermissionDenied,
  CoreError_FileQuotaExceeded() => l10n.fileQuotaExceeded,
  CoreError_FileInvalidPath() => l10n.fileInvalidPath,
  CoreError_OperationUnsupported() => l10n.fileOperationUnsupported,
  CoreError_ScreenShareUnsupported() => l10n.noticeScreenShareUnsupported,
  CoreError_PermissionDenied() => l10n.errorPermissionDenied,
  CoreError_MemberUnavailable() => l10n.kickTargetUnavailable,
  CoreError_GroupUnavailable() => l10n.groupActionUnavailable,
  CoreError_OperationFailed() => l10n.noticeUnknown,
  CoreError_TransferCancelled() => l10n.fileTransferCancelled,
  CoreError_SoundCueTooLarge(:final maxBytes) => l10n.soundCueTooLarge(
    formatByteSize(maxBytes),
  ),
  CoreError_SoundCueTooLong(:final maxSecs) => l10n.soundCueTooLong(maxSecs),
  CoreError_SoundCueUnsupportedFormat() => l10n.soundCueUnsupportedFormat,
  CoreError_Internal() => l10n.errorInternal,
};

/// 把后端稳定提示码映射为当前 locale 的文案。
String describeBackendNotice(String code, AppLocalizations l10n) =>
    switch (code) {
      'voice.input_unavailable' => l10n.noticeVoiceInputUnavailable,
      'voice.output_unavailable' => l10n.noticeVoiceOutputUnavailable,
      'voice.codec_unavailable' => l10n.noticeVoiceCodecUnavailable,
      'voice.codec_unsupported' => l10n.noticeVoiceCodecUnsupported,
      'voice.capture_failed' => l10n.noticeVoiceCaptureFailed,
      'voice.playback_failed' => l10n.noticeVoicePlaybackFailed,
      'voice.codec_failed' => l10n.noticeVoiceCodecFailed,
      'voice.sync_failed' => l10n.noticeVoiceSyncFailed,
      'session.connection_lost' => l10n.noticeConnectionLost,
      'session.kicked' => l10n.noticeKicked,
      'session.connect_failed' => l10n.noticeConnectFailed,
      'session.connect_timeout' => l10n.noticeConnectTimeout,
      'session.connect_denied' => l10n.noticeConnectDenied,
      'session.invalid_parameter_size' => l10n.noticeInvalidParameterSize,
      'session.reconnect_exhausted' => l10n.noticeReconnectExhausted,
      'session.identity_read_failed' => l10n.noticeIdentityReadFailed,
      'session.identity_store_locked' => l10n.noticeIdentityStoreLocked,
      'session.identity_upgrade_failed' => l10n.noticeIdentityUpgradeFailed,
      'session.identity_thread_failed' => l10n.noticeIdentityThreadFailed,
      'session.history_write_failed' => l10n.noticeHistoryWriteFailed,
      'session.history_compact_failed' => l10n.noticeHistoryCompactFailed,
      'session.settings_load_failed' => l10n.noticeSettingsLoadFailed,
      'session.secrets_locked' => l10n.secretsLockedNotice,
      'session.actor_start_failed' => l10n.noticeActorStartFailed,
      _ => l10n.noticeUnknown,
    };

/// 格式化封禁时长为简洁的本地化文本（0 表示永久封禁）。
String formatBanDuration(int banDurationMs, AppLocalizations l10n) {
  if (banDurationMs <= 0) {
    return l10n.noticeBanPermanent;
  }
  final totalSeconds = (banDurationMs / 1000).ceil();
  if (totalSeconds >= 86400 && totalSeconds % 86400 == 0) {
    return l10n.noticeBanDurationDays(totalSeconds ~/ 86400);
  }
  if (totalSeconds >= 3600 && totalSeconds % 3600 == 0) {
    return l10n.noticeBanDurationHours(totalSeconds ~/ 3600);
  }
  if (totalSeconds >= 60 && totalSeconds % 60 == 0) {
    return l10n.noticeBanDurationMinutes(totalSeconds ~/ 60);
  }
  return l10n.noticeBanDurationSeconds(totalSeconds);
}

/// 把结构化的频道踢/服务器踢/封禁事件映射为当前 locale 的提示文案。
String describeKickedNotice({
  required CoreKickKind kind,
  required String invokerName,
  required String reason,
  required int? banDurationMs,
  required AppLocalizations l10n,
}) {
  final parts = <String>[
    if (kind == CoreKickKind.ban && banDurationMs != null)
      formatBanDuration(banDurationMs, l10n),
    if (invokerName.trim().isNotEmpty) invokerName.trim(),
    if (reason.trim().isNotEmpty) reason.trim(),
  ];
  final detail = parts.join(' · ');
  return switch (kind) {
    CoreKickKind.channel =>
      detail.isEmpty
          ? l10n.noticeKickedChannel
          : l10n.noticeKickedChannelWithReason(detail),
    CoreKickKind.server =>
      detail.isEmpty
          ? l10n.noticeKicked
          : l10n.noticeKickedServerWithReason(detail),
    CoreKickKind.ban =>
      detail.isEmpty ? l10n.noticeBanned : l10n.noticeBannedWithReason(detail),
    CoreKickKind.floodBan =>
      (banDurationMs != null && banDurationMs > 0)
          ? l10n.noticeFloodBannedWithDuration(
              formatBanDuration(banDurationMs, l10n),
            )
          : l10n.noticeFloodBanned,
  };
}

class FileTransfer {
  const FileTransfer({
    required this.remotePath,
    required this.total,
    this.direction = CoreTransferDirection.download,
    this.transferred = 0,
    this.finished = false,
    this.cancelled = false,
    this.error,
  });

  final CoreTransferDirection direction;
  final String remotePath;
  final int total;
  final int transferred;
  final bool finished;
  final bool cancelled;
  final String? error;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FileTransfer &&
          direction == other.direction &&
          remotePath == other.remotePath &&
          total == other.total &&
          transferred == other.transferred &&
          finished == other.finished &&
          cancelled == other.cancelled &&
          error == other.error;

  @override
  int get hashCode => Object.hash(
    direction,
    remotePath,
    total,
    transferred,
    finished,
    cancelled,
    error,
  );
}

/// 两路音频的聚合电平，取值 0–1。
///
/// 由 Rust 侧每 20ms 推送一次；这里只保存响度，不携带音频样本。
class VoiceLevels {
  const VoiceLevels({this.mic = 0, this.received = 0});

  static const silent = VoiceLevels();

  /// 本端麦克风。
  final double mic;

  /// 远端语音混音。
  final double received;

  VoiceLevels copyWith({double? mic, double? received}) =>
      VoiceLevels(mic: mic ?? this.mic, received: received ?? this.received);
}
