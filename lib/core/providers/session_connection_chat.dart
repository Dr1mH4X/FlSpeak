part of '../providers.dart';

/// 内存中同时保留分页历史缓存的会话数量上限；超出后按 LRU 淘汰，再次上滑时从磁盘分片按需重读。
const int maxCachedHistoryConversations = 8;

/// 将 `key -> value` 写入会话历史缓存并刷新到尾部（最近使用），超过 [maxEntries] 时从头部淘汰最久未活跃的非加载中会话；
/// 若其余会话均在加载中，则暂允许超出上限，待加载完成后自然收敛。
Map<ChatConversationKey, ConversationHistoryState> updateConversationHistoryLru(
  Map<ChatConversationKey, ConversationHistoryState> current, {
  required ChatConversationKey key,
  required ConversationHistoryState value,
  int maxEntries = maxCachedHistoryConversations,
}) {
  if (maxEntries < 1) {
    throw ArgumentError.value(maxEntries, 'maxEntries', 'must be positive');
  }
  final next = Map<ChatConversationKey, ConversationHistoryState>.of(current)
    ..remove(key);
  next[key] = value;
  if (next.length > maxEntries) {
    final evictable = <ChatConversationKey>[
      for (final entry in next.entries)
        if (!entry.value.loading && entry.key != key) entry.key,
    ];
    final overflow = next.length - maxEntries;
    for (var i = 0; i < evictable.length && i < overflow; i++) {
      next.remove(evictable[i]);
    }
  }
  return Map<ChatConversationKey, ConversationHistoryState>.unmodifiable(next);
}

mixin _SessionConnectionChatMixin on _SessionControllerBase {
  Future<void> _loadServers(CoreSession session) async {
    final revision = _serversRevision;
    try {
      final servers = await session.listServers();
      if (ref.mounted && revision == _serversRevision) {
        state = state.copyWith(servers: servers);
      }
    } on CoreError catch (error) {
      if (ref.mounted && revision == _serversRevision) {
        _notifyCoreError(error);
      }
    }
  }

  @override
  void _syncMirroredNicknameFrom(IdentityListView list) {
    if (!ref.mounted) {
      return;
    }
    final active = SessionView.resolveActiveIdentity(
      list.identities,
      list.activeIdentityId,
    );
    if (active == null) {
      return;
    }
    ref
        .read(preferencesProvider.notifier)
        .syncMirroredNickname(active.nickname);
  }

  void _syncMirroredNicknameFromView(SessionView view) {
    if (!ref.mounted) {
      return;
    }
    final active = view.activeIdentity;
    if (active == null) {
      return;
    }
    ref
        .read(preferencesProvider.notifier)
        .syncMirroredNickname(active.nickname);
  }

  Future<void> _syncMirroredNicknameAfterBuild() async {
    await Future<void>.value();
    if (!ref.mounted) {
      return;
    }
    _syncMirroredNicknameFromView(state);
  }

  Future<void> _loadIdentities(CoreSession session) async {
    final revision = _identitiesRevision;
    try {
      final list = await session.listIdentities();
      if (ref.mounted && revision == _identitiesRevision) {
        state = state.copyWith(
          identities: List<IdentityView>.unmodifiable(list.identities),
          activeIdentityId: list.activeIdentityId.isNotEmpty
              ? list.activeIdentityId
              : null,
          identityStoreLocked: list.locked,
        );
        _syncMirroredNicknameFrom(list);
      }
    } on CoreError catch (error) {
      if (ref.mounted && revision == _identitiesRevision) {
        _notifyCoreError(error);
      }
    }
  }

  Future<void> _loadServerIcons(CoreSession session) async {
    final revision = _serverIconsRevision;
    try {
      final icons = await session.listServerIcons();
      if (ref.mounted && revision == _serverIconsRevision) {
        state = state.copyWith(
          serverIconBytes: Map.unmodifiable({
            for (final icon in icons) icon.serverId: icon.bytes,
          }),
        );
      }
    } on CoreError catch (error) {
      if (ref.mounted && revision == _serverIconsRevision) {
        _notifyCoreError(error);
      }
    }
  }

  /// 录入服务器。地址被策略拒绝时把 `CoreError` 抛给调用方，由表单就地显示。
  Future<ServerProfileView> addServer({
    required String label,
    required String address,
    ServerProfileOptionsView? options,
  }) {
    return ref
        .read(coreSessionProvider)
        .registerServer(label: label, address: address, options: options);
  }

  Future<void> removeServer(String id) async {
    await _run(() => ref.read(coreSessionProvider).removeServer(id: id));
  }

  Future<ServerProfileView> updateServer({
    required String id,
    required String label,
    required String address,
    ServerProfileOptionsView? options,
  }) async {
    final profile = await ref
        .read(coreSessionProvider)
        .updateServer(id: id, label: label, address: address, options: options);
    if (ref.mounted && profile.id != id) {
      if (state.activeServerId == id) {
        state = state.copyWith(activeServerId: profile.id);
      }
      ref
          .read(preferencesProvider.notifier)
          .moveServerPreferences(id, profile.id);
    }
    return profile;
  }

  /// 重置受损的本地加密凭据库（归档旧文件并重建空凭据库）。
  Future<bool> resetSecretStore() async {
    final ok = await _run(
      () => ref.read(coreSessionProvider).resetSecretStore(),
    );
    if (ok && ref.mounted) {
      state = state.copyWith(secretsLocked: false);
      ref.invalidate(imageUploadSettingsProvider);
      _notify(
        ref.read(appLocalizationsProvider).secretsResetSuccess,
        tone: NoticeTone.info,
      );
    }
    return ok;
  }

  void clearPendingConnectPassword() {
    if (state.pendingConnectPassword != null) {
      state = state.copyWith(pendingConnectPassword: null);
    }
  }

  Future<bool> connect({
    required String id,
    required String nickname,
    ConnectAuthOptionsView? options,
    bool passwordPrompt = false,
  }) async {
    if (!ref.mounted || state.busy || state.connecting) return false;
    if (state.connected && state.activeServerId == id) return true;
    final effectiveNickname = normalizeDisplayNickname(nickname);
    if (!isValidClientNicknameLength(effectiveNickname)) {
      _notify(
        ref
            .read(appLocalizationsProvider)
            .nicknameInvalidLength(
              clientNicknameMinChars,
              clientNicknameMaxChars,
            ),
      );
      return false;
    }
    clearPendingConnectPassword();
    _connectingServerId = id;
    _awaitingDisconnect = true;
    var attempted = false;
    final connected = await _run(
      () async {
        final session = ref.read(coreSessionProvider);
        // 核心可能已进入界面尚未收到的重连流程，显式重置句柄再连接。
        await session.disconnect();
        if (!ref.mounted || _connectingServerId != id) return;
        final permission = ref.read(microphonePermissionProvider);
        if (permission.enforcesRuntimePermission) {
          final status = await permission.request();
          if (!ref.mounted || _connectingServerId != id) return;
          final granted = status == MicrophonePermissionStatus.granted;
          await session.setMicrophonePermission(granted: granted);
          if (!granted) {
            await session.setMuted(muted: true);
            if (ref.mounted) {
              _notify(
                ref.read(appLocalizationsProvider).voiceMicPermissionDenied,
                tone: NoticeTone.info,
              );
            }
          }
        }
        if (!ref.mounted || _connectingServerId != id) return;
        final sessionService = ref.read(androidSessionServiceProvider);
        if (sessionService.isSupported && !_notificationPermissionRequested) {
          _notificationPermissionRequested = true;
          await sessionService.requestNotificationPermission();
          if (!ref.mounted || _connectingServerId != id) return;
        }
        attempted = true;
        await session.connect(
          id: id,
          nickname: effectiveNickname,
          options: options,
        );
      },
      passwordPrompt: passwordPrompt,
      recordFailure: true,
    );
    return connected && attempted;
  }

  /// 在已连接状态下兑换权限密钥；无效密钥或权限不足直接抛出给表单就地校验。
  Future<void> usePrivilegeKey(String token) async {
    await ref.read(coreSessionProvider).usePrivilegeKey(token: token);
  }

  /// 私聊输入中状态（尽力而为，忽略未连接或协议拒绝）。
  void sendChatComposing(int clientId) {
    final session = _session;
    if (session == null || !state.connected || clientId <= 0) return;
    try {
      session.sendChatComposing(clientId: clientId);
    } on CoreError {
      // 忽略瞬态或协议拒绝错误。
    }
  }

  /// 私聊关闭状态（尽力而为，忽略未连接或协议拒绝）。
  void closePrivateChat(int clientId) {
    final session = _session;
    if (session == null || !state.connected || clientId <= 0) return;
    try {
      session.closePrivateChat(clientId: clientId);
    } on CoreError {
      // 忽略瞬态或协议拒绝错误。
    }
  }

  @override
  Future<bool> disconnect() {
    _connectingServerId = null;
    return _run(() => ref.read(coreSessionProvider).disconnect());
  }

  /// 返回是否真的换了频道：调用方要按结果决定要不要把界面停在目标频道。
  Future<bool> joinChannel(int channelId, {String? password}) async {
    final clientId = state.selfClientId;
    if (clientId == null) {
      return false;
    }
    return _run(() async {
      await ref
          .read(coreSessionProvider)
          .moveToChannel(
            clientId: clientId,
            channelId: channelId,
            password: password,
          );
    }, passwordPrompt: true);
  }

  /// 按需订阅模式下聚焦频道时触发单频道订阅；全服订阅生效时后端为空操作。
  Future<void> subscribeChannel(int channelId) async {
    final session = _session;
    if (session == null || !state.connected || channelId <= 0) return;
    try {
      await session.subscribeChannel(channelId: channelId);
    } on CoreError {
      // 按需订阅尽力而为，权限不足或超限由后端日志与 LRU 状态机处理。
    }
  }

  static const int _maxOlderMessagesPerConversation = 2000;

  void setActiveChannelChatView({required bool active, int? channelId}) {
    _viewingChatActive = active;
    if (channelId != null) {
      _viewingChannelId = channelId;
    } else if (!active && _viewingChannelId != null) {
      _viewingChannelId = -1;
    }
    if (active &&
        channelId != null &&
        channelId > 0 &&
        state.chatScope == ChatScope.channel) {
      markChannelRead(channelId);
    }
  }

  void markChannelRead(int channelId) {
    if (channelId <= 0 || !state.unreadChannelCounts.containsKey(channelId)) {
      return;
    }
    final nextCounts = Map<int, int>.of(state.unreadChannelCounts)
      ..remove(channelId);
    final nextScopes = nextCounts.isEmpty
        ? ({...state.unreadScopes}..remove(ChatScope.channel))
        : state.unreadScopes;
    state = state.copyWith(
      unreadChannelCounts: nextCounts.isEmpty
          ? const <int, int>{}
          : Map<int, int>.unmodifiable(nextCounts),
      unreadScopes: Set<ChatScope>.unmodifiable(nextScopes),
    );
  }

  void selectChatScope(ChatScope scope) {
    final activeChannel = _viewingChannelId;
    final clearAllChannels =
        scope == ChatScope.channel &&
        activeChannel == null &&
        state.unreadChannelCounts.isNotEmpty;
    final clearChannel =
        scope == ChatScope.channel &&
        activeChannel != null &&
        activeChannel > 0 &&
        state.unreadChannelCounts.containsKey(activeChannel);
    final nextCounts = clearAllChannels
        ? const <int, int>{}
        : (clearChannel
              ? (Map<int, int>.of(state.unreadChannelCounts)
                  ..remove(activeChannel))
              : state.unreadChannelCounts);
    final nextScopes = scope == ChatScope.direct
        ? state.unreadScopes
        : (scope == ChatScope.channel && nextCounts.isNotEmpty
              ? state.unreadScopes
              : ({...state.unreadScopes}..remove(scope)));
    state = state.copyWith(
      chatScope: scope,
      unreadScopes: Set<ChatScope>.unmodifiable(nextScopes),
      unreadChannelCounts: (clearAllChannels || clearChannel)
          ? (nextCounts.isEmpty
                ? const <int, int>{}
                : Map<int, int>.unmodifiable(nextCounts))
          : state.unreadChannelCounts,
      unreadPeers: scope == ChatScope.direct
          ? _clearPeerUnread(state.unreadPeers, state.directRecipientUid)
          : state.unreadPeers,
    );
  }

  /// 按需向上分页加载指定会话的更早磁盘分片历史。
  Future<void> loadOlderHistory({
    required int channelId,
    int limit = 50,
  }) async {
    if (!ref.mounted || !state.connected) {
      return;
    }
    final CoreSession session =
        _session ?? ref.read<CoreSession>(coreSessionProvider);
    final key = state.conversationKeyFor(channelId: channelId);
    final current = state.historyPagingState(channelId: channelId);
    if (current.loading ||
        !current.hasMore ||
        current.olderMessages.length >= _maxOlderMessagesPerConversation) {
      return;
    }
    final originServerId = state.activeServerId;
    final originEpoch = state.connectionEpoch;
    final beforeCursor = current.oldestCursor;

    final nextMap = updateConversationHistoryLru(
      state.conversationHistory,
      key: key,
      value: current.copyWith(loading: true),
    );
    state = state.copyWith(conversationHistory: nextMap);

    try {
      final page = await session.loadHistoryPage(
        targetMode: key.scope.protocolMode,
        targetId: key.scope == ChatScope.channel ? key.channelId : null,
        peerUid: key.scope == ChatScope.direct ? key.peerUid : null,
        beforeCursor: beforeCursor,
        limit: limit,
      );
      if (!ref.mounted ||
          state.activeServerId != originServerId ||
          state.connectionEpoch != originEpoch) {
        return;
      }
      final existing = state.historyPagingState(channelId: channelId);
      final incoming = page.messages.map(ChatMessage.fromCore).toList();
      final seenCursors = <int>{
        for (final msg in existing.olderMessages)
          if (msg.historyCursor > 0) msg.historyCursor,
      };
      final prepended = <ChatMessage>[];
      for (final msg in incoming) {
        if (msg.historyCursor > 0 && !seenCursors.add(msg.historyCursor)) {
          continue;
        }
        prepended.add(msg);
      }
      final combined = <ChatMessage>[...prepended, ...existing.olderMessages];
      final trimmed = combined.length > _maxOlderMessagesPerConversation
          ? combined.sublist(combined.length - _maxOlderMessagesPerConversation)
          : combined;
      final updatedMap = updateConversationHistoryLru(
        state.conversationHistory,
        key: key,
        value: ConversationHistoryState(
          olderMessages: List<ChatMessage>.unmodifiable(trimmed),
          hasMore:
              page.hasMore && trimmed.length < _maxOlderMessagesPerConversation,
          oldestCursor: page.oldestCursor ?? existing.oldestCursor,
          loading: false,
          initialProbeDone: true,
        ),
      );
      state = state.copyWith(conversationHistory: updatedMap);
    } on CoreError {
      if (!ref.mounted ||
          state.activeServerId != originServerId ||
          state.connectionEpoch != originEpoch) {
        return;
      }
      final existing = state.conversationHistory[key];
      if (existing == null) {
        return;
      }
      final failedMap = updateConversationHistoryLru(
        state.conversationHistory,
        key: key,
        value: existing.copyWith(loading: false, initialProbeDone: true),
      );
      state = state.copyWith(conversationHistory: failedMap);
    }
  }

  /// 清除本地全部服务器的聊天历史并即时重置当前界面消息与未读计数。
  Future<bool> clearChatHistory() async {
    final ok = await _run(() => ref.read(coreSessionProvider).clearHistory());
    if (ok && ref.mounted) {
      state = state.copyWith(
        messages: const <ChatMessage>[],
        hasMoreServerHistory: false,
        oldestServerHistoryCursor: null,
        conversationHistory:
            const <ChatConversationKey, ConversationHistoryState>{},
        unreadScopes: const <ChatScope>{},
        unreadPeers: const <String>{},
        unreadChannelCounts: const <int, int>{},
      );
      _notify(
        ref.read(appLocalizationsProvider).settingsChatHistoryCleared,
        tone: NoticeTone.info,
      );
    }
    return ok;
  }

  /// 清理可重建的媒体磁盘缓存与内存图像/头像/频道图标缓存，不影响日志与持久数据。
  Future<bool> clearMediaCache() async {
    final ok = await _run(
      () => ref.read(coreSessionProvider).clearMediaCache(),
    );
    if (ok && ref.mounted) {
      if (!kDebugMode || BindingBase.debugBindingType() != null) {
        final imageCache = PaintingBinding.instance.imageCache;
        imageCache.clear();
        imageCache.clearLiveImages();
      }
      clearMemberAvatarCache(ref);
      ref.invalidate(channelIconProvider);
      _notify(
        ref.read(appLocalizationsProvider).settingsCacheCleared,
        tone: NoticeTone.info,
      );
    }
    return ok;
  }

  /// 新建本地身份；勾选「设为激活身份」时经单次原子 FFI 同时切换激活身份。
  Future<IdentityView?> createIdentity({
    required String nickname,
    bool setActive = false,
  }) async {
    final effective = normalizeDisplayNickname(nickname);
    if (!isValidClientNicknameLength(effective)) {
      _notify(
        ref
            .read(appLocalizationsProvider)
            .nicknameInvalidLength(
              clientNicknameMinChars,
              clientNicknameMaxChars,
            ),
      );
      return null;
    }
    IdentityView? created;
    final ok = await _run(() async {
      created = await ref
          .read(coreSessionProvider)
          .createIdentity(nickname: effective, setActive: setActive);
    });
    if (ok && ref.mounted && created != null) {
      _notify(
        ref.read(appLocalizationsProvider).identityCreated,
        tone: NoticeTone.info,
      );
    }
    return created;
  }

  /// 切换全局默认激活身份（不影响既有在线会话）。
  Future<bool> setActiveIdentity(String id) async {
    if (id.isEmpty) {
      return false;
    }
    if (state.activeIdentityId == id) {
      return true;
    }
    return _run(() => ref.read(coreSessionProvider).setActiveIdentity(id: id));
  }

  /// 修改指定身份的昵称；若该身份正被活跃连接使用，Rust 侧会先向服务器发送 `clientupdate`。
  Future<bool> renameIdentity({
    required String id,
    required String nickname,
  }) async {
    if (id.isEmpty) {
      return false;
    }
    final effective = normalizeDisplayNickname(nickname);
    if (!isValidClientNicknameLength(effective)) {
      _notify(
        ref
            .read(appLocalizationsProvider)
            .nicknameInvalidLength(
              clientNicknameMinChars,
              clientNicknameMaxChars,
            ),
      );
      return false;
    }
    final existing = state.identityById(id);
    final isOnlineTarget = state.connected && state.connectedIdentityId == id;
    if (existing != null &&
        existing.nickname == effective &&
        (!isOnlineTarget || state.selfClient?.nickname == effective)) {
      return true;
    }
    final ok = await _run(
      () => ref
          .read(coreSessionProvider)
          .renameIdentity(id: id, nickname: effective),
    );
    if (ok && ref.mounted && id == state.activeIdentityId) {
      ref.read(preferencesProvider.notifier).syncMirroredNickname(effective);
    }
    return ok;
  }

  /// 删除指定身份并失效其离线自头像快照缓存。
  Future<bool> deleteIdentity(String id) async {
    if (id.isEmpty) {
      return false;
    }
    final ok = await _run(
      () => ref.read(coreSessionProvider).deleteIdentity(id: id),
    );
    if (ok && ref.mounted) {
      final nextRevisions = Map<String, int>.unmodifiable({
        ...state.selfAvatarSnapshotRevisions,
        id: (state.selfAvatarSnapshotRevisions[id] ?? 0) + 1,
      });
      state = state.copyWith(selfAvatarSnapshotRevisions: nextRevisions);
      _notify(
        ref.read(appLocalizationsProvider).identityDeleted,
        tone: NoticeTone.info,
      );
    }
    return ok;
  }

  /// 只读预览本地 TS3 `.ini` 身份文件，不写入磁盘。
  Future<Ts3IdentityImportPreviewView?> previewTs3IdentityImport(
    String path,
  ) async {
    Ts3IdentityImportPreviewView? preview;
    final ok = await _run(() async {
      preview = await ref
          .read(coreSessionProvider)
          .previewTs3IdentityImport(path: path);
    });
    return ok ? preview : null;
  }

  /// 确认导入 TS3 `.ini` 身份文件；勾选「设为激活身份」时经单次原子 FFI 同时切换激活身份。
  ///
  /// `nickname` 为 `null` 时沿用 `.ini` 建议昵称；为空串/空白时透传 `''`，由 Rust 显式回退默认昵称。
  Future<IdentityView?> importTs3Identity({
    required String path,
    String? nickname,
    bool setActive = false,
  }) async {
    final String? effective;
    if (nickname == null) {
      effective = null;
    } else {
      final trimmed = nickname.trim();
      if (trimmed.isEmpty) {
        effective = '';
      } else {
        if (!isValidClientNicknameLength(trimmed)) {
          _notify(
            ref
                .read(appLocalizationsProvider)
                .nicknameInvalidLength(
                  clientNicknameMinChars,
                  clientNicknameMaxChars,
                ),
          );
          return null;
        }
        effective = trimmed;
      }
    }
    IdentityView? imported;
    final ok = await _run(() async {
      imported = await ref
          .read(coreSessionProvider)
          .importTs3Identity(
            path: path,
            nickname: effective,
            setActive: setActive,
          );
    });
    if (ok && ref.mounted && imported != null) {
      _notify(
        ref.read(appLocalizationsProvider).identityImported,
        tone: NoticeTone.info,
      );
    }
    return imported;
  }

  /// 更新身份昵称：多身份已加载时路由至 `renameIdentity`（在线改当前会话身份，离线改激活身份）；
  /// 无身份列表时保留旧单身份回退路径。
  Future<bool> updateNickname(String rawNickname) async {
    if (state.identities.isNotEmpty) {
      final targetId = state.connected
          ? (state.connectedIdentityId ?? state.activeIdentityId)
          : state.activeIdentityId;
      if (targetId != null && targetId.isNotEmpty) {
        return renameIdentity(id: targetId, nickname: rawNickname);
      }
    }
    final effective = normalizeDisplayNickname(rawNickname);
    if (!isValidClientNicknameLength(effective)) {
      _notify(
        ref
            .read(appLocalizationsProvider)
            .nicknameInvalidLength(
              clientNicknameMinChars,
              clientNicknameMaxChars,
            ),
      );
      return false;
    }
    if (!state.connected) {
      ref.read(preferencesProvider.notifier).setNickname(rawNickname);
      return true;
    }
    if (state.selfClient?.nickname == effective) {
      ref.read(preferencesProvider.notifier).setNickname(rawNickname);
      return true;
    }
    final ok = await _run(
      () => ref.read(coreSessionProvider).updateNickname(nickname: effective),
    );
    if (ok && ref.mounted) {
      ref.read(preferencesProvider.notifier).setNickname(rawNickname);
    }
    return ok;
  }

  void selectDirectRecipient(String uid, {int? clientId}) {
    state = state.copyWith(
      chatScope: ChatScope.direct,
      directRecipientUid: uid,
      directRecipientId: clientId,
      unreadPeers: _clearPeerUnread(state.unreadPeers, uid),
    );
  }

  Future<bool> pokeClient(String uid, String message, {int? clientId}) async {
    if (!state.connected || state.busy) return false;
    final matches = state.clients
        .where(
          (client) =>
              client.uid == uid &&
              client.id != state.selfClientId &&
              (clientId == null || client.id == clientId),
        )
        .toList();
    final peer = matches.length == 1 ? matches.first : null;
    final l10n = ref.read(appLocalizationsProvider);
    if (peer == null) {
      _notify(l10n.chatRecipientUnavailable);
      return false;
    }
    final sent = await _run(
      () => ref
          .read(coreSessionProvider)
          .poke(clientId: peer.id, message: message),
    );
    if (sent && ref.mounted) {
      _notify(l10n.pokeSent(peer.nickname), tone: NoticeTone.info);
    }
    return sent;
  }

  Future<bool> kickClient(
    ClientView recipient,
    KickTarget target,
    String reason,
    int connectionEpoch,
  ) async {
    if (!state.connected || state.busy) return false;
    final peer = state.findKickablePeer(recipient, target);
    final l10n = ref.read(appLocalizationsProvider);
    if (peer == null) {
      _notify(l10n.kickTargetUnavailable);
      return false;
    }
    final sent = await _run(
      () => ref
          .read(coreSessionProvider)
          .kick(
            uid: recipient.uid,
            clientId: recipient.id,
            channelId: recipient.channelId,
            target: target,
            reason: reason.trim(),
            connectionEpoch: connectionEpoch,
          ),
    );
    if (sent && ref.mounted) {
      _notify(l10n.kickSent(peer.nickname), tone: NoticeTone.info);
    }
    return sent;
  }

  Future<bool> setMemberGroup(
    String uid,
    MemberGroupView group,
    bool enabled, {
    int? clientId,
  }) async {
    final matches = state.clients
        .where(
          (client) =>
              client.uid == uid && (clientId == null || client.id == clientId),
        )
        .toList();
    if (matches.length != 1) {
      _notify(ref.read(appLocalizationsProvider).kickTargetUnavailable);
      return false;
    }
    final target = (clientId: matches.single.id, uid: uid);
    final sent = await _run(
      () => ref
          .read(coreSessionProvider)
          .setMemberGroup(
            uid: uid,
            clientId: target.clientId,
            groupId: group.id,
            channelId: group.channelId,
            kind: group.kind,
            enabled: enabled,
          ),
    );
    if (sent && ref.mounted) {
      state = state.copyWith(accessRevision: state.accessRevision + 1);
    }
    return sent;
  }

  @override
  Future<bool> sendMessage(String text) async {
    final message = text.trim();
    if (message.isEmpty) {
      return false;
    }

    if (!state.connected || state.busy) return false;

    final scope = state.chatScope;
    final targetId = switch (scope) {
      ChatScope.channel => state.selfChannelId,
      ChatScope.server => 0,
      ChatScope.direct => state.directRecipient?.id,
    };
    if (targetId == null) {
      final l10n = ref.read(appLocalizationsProvider);
      _notify(
        scope == ChatScope.direct
            ? l10n.chatRecipientUnavailable
            : l10n.chatChannelUnavailable,
      );
      return false;
    }

    return _run(
      () => ref
          .read(coreSessionProvider)
          .sendText(
            targetMode: scope.protocolMode,
            targetId: targetId,
            message: message,
          ),
    );
  }

  /// 让 Rust 重新协调频道与成员；两路数据可独立降级，由 CoreEvent 统一更新界面。
  Future<void> refresh() async {
    try {
      await ref.read(coreSessionProvider).requestSnapshot();
    } on CoreError catch (error) {
      _notifyCoreError(error);
    }
  }

  /// 遥测面板打开期间的按需采样。失败时保留现有探测数据，不打断连接。
  Future<void> sampleNetwork() async {
    if (!state.connected || _samplingNetwork) return;
    _samplingNetwork = true;
    try {
      await ref.read(coreSessionProvider).sampleNetwork();
    } on CoreError {
      // 服务器不允许查询连接信息时，面板继续显示已有的探测统计。
    } finally {
      _samplingNetwork = false;
    }
  }

  void setNetworkPanelPinned(bool pinned) {
    state = state.copyWith(networkPanelPinned: pinned);
  }

  /// 对未识别身份的私聊节点发起单播身份查询。
  Future<void> queryPeerIdentity(int targetClid) async {
    if (!state.connected) return;
    try {
      await ref
          .read(coreSessionProvider)
          .queryPeerIdentity(targetClid: targetClid);
    } on CoreError {
      // 对端不支持或服务器禁用 plugincmd 时静默降级为普通客户端。
    }
  }

  /// 按需向声明支持 `chat:slash_commands` 的节点拉取命令清单。
  Future<void> fetchBotCommands(int targetClid, String targetUid) async {
    if (!state.connected || targetUid.isEmpty) return;
    try {
      await ref
          .read(coreSessionProvider)
          .fetchBotCommands(targetClid: targetClid, targetUid: targetUid);
    } on CoreError {
      // 拉取失败不阻塞输入框。
    }
  }

  /// 按需向声明支持 `ui:web_panel` 的节点拉取外部面板信息。
  Future<void> fetchWebPanel(int targetClid, String targetUid) async {
    if (!state.connected || targetUid.isEmpty) return;
    try {
      await ref
          .read(coreSessionProvider)
          .fetchWebPanel(targetClid: targetClid, targetUid: targetUid);
    } on CoreError {
      // 拉取失败由上层提示，不打断当前会话。
    }
  }
}
