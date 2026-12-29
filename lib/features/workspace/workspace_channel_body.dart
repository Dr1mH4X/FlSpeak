part of 'workspace_page.dart';

class _CompactChannelMembersStrip extends ConsumerWidget {
  const _CompactChannelMembersStrip({required this.channelId});

  final int channelId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final members = ref.watch(
      sessionViewProvider.select(
        (view) => view.clients
            .where((client) => client.channelId == channelId)
            .toList(growable: false),
      ),
    );
    if (members.isEmpty) {
      return const SizedBox.shrink();
    }
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: dividerColorOf(context))),
      ),
      child: SafeArea(
        top: false,
        bottom: false,
        child: SizedBox(
          height: 50,
          child: PrismListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            gap: 8,
            estimatedItemExtent: 120,
            itemCount: members.length,
            itemBuilder: (context, index) => _CompactMemberChip(
              key: ValueKey(members[index].id),
              member: members[index],
            ),
          ),
        ),
      ),
    );
  }
}

class _CompactMemberChip extends ConsumerWidget {
  const _CompactMemberChip({required this.member, super.key});

  final ClientView member;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final locallyMuted = ref.watch(
      sessionViewProvider.select(
        (view) => view.isClientLocallyMutedVisible(member),
      ),
    );
    final speaking = ref.watch(
      sessionViewProvider.select(
        (view) => view.isClientSpeakingVisible(member),
      ),
    );
    final sharingScreen = ref.watch(
      sessionViewProvider.select((view) => view.isClientSharingScreen(member)),
    );
    return Surface(
      color: context.cardColor,
      shape: AppShape.full,
      clipBehavior: Clip.antiAlias,
      child: ClientActionsButton(
        client: member,
        compactMenuOnTap: true,
        shape: AppShape.full,
        onShowDetails: () => unawaited(showMemberDetailsSheet(context, member)),
        onDirectChat: () {},
        onWatchStream: (_) {},
        child: Padding(
          padding: const EdgeInsets.fromLTRB(6, 4, 10, 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SessionMemberAvatar(
                uid: member.uid,
                nickname: member.nickname,
                size: 26,
                speaking: speaking,
                aiAura: isTsClawClient(member),
              ),
              const SizedBox(width: 6),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 112),
                child: Text(
                  member.nickname,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.texts.labelMedium,
                ),
              ),
              if (member.isServerQuery) ...[
                const SizedBox(width: 4),
                Semantics(
                  label: l10n.clientTypeServerQuery,
                  child: Icon(
                    Icons.terminal_rounded,
                    size: 13,
                    color: context.scheme.onSurfaceVariant,
                  ),
                ),
              ],
              MemberStatusFlags(
                client: member,
                sharingScreen: sharingScreen,
                locallyMuted: locallyMuted,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _WorkspaceStreamViewer extends ConsumerWidget {
  const _WorkspaceStreamViewer();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hasStreamContext = ref.watch(
      sessionViewProvider.select(
        (view) =>
            view.connected &&
            (view.streams.isNotEmpty || view.watchingStreamId != null),
      ),
    );
    final isPublishing = ref.watch(
      streamPublisherProvider.select((state) => state.isActive),
    );
    final isViewerActive = ref.watch(
      streamViewerProvider.select((state) => state.isActive),
    );
    if (!hasStreamContext && !isPublishing && !isViewerActive) {
      return const SizedBox.shrink();
    }
    return const RepaintBoundary(child: StreamViewerSection());
  }
}

class _ChannelMediaBody extends ConsumerWidget {
  const _ChannelMediaBody({required this.channelId});

  final int channelId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (
      :messages,
      :chatScope,
      :directRecipientUid,
      :directRecipientId,
      :selfClientId,
      :clients,
      :selfChannelId,
    ) = ref.watch(
      sessionViewProvider.select(
        (view) => (
          messages: view.messages,
          chatScope: view.chatScope,
          directRecipientUid: view.directRecipientUid,
          directRecipientId: view.directRecipientId,
          selfClientId: view.selfClientId,
          clients: view.clients,
          selfChannelId: view.selfChannelId,
        ),
      ),
    );
    final scopedView = SessionView(
      state: selfClientId != null
          ? CoreSessionState.connected(
              clientId: selfClientId,
              channelId: selfChannelId ?? 0,
            )
          : const CoreSessionState.disconnected(),
      messages: messages,
      clients: clients,
      chatScope: chatScope,
      directRecipientUid: directRecipientUid,
      directRecipientId: directRecipientId,
    );
    final items = mediaItemsInMessages(
      scopedView.visibleMessages(channelId: channelId),
    );
    final urls = items.map((item) => item.url).toList(growable: false);
    return MediaGrid(
      urls: urls,
      items: items,
      onOpen: (index) => showMediaViewer(
        context,
        urls: urls,
        items: items,
        initialIndex: index,
      ),
    );
  }
}

class _ChannelChatBody extends ConsumerStatefulWidget {
  const _ChannelChatBody({
    required this.channel,
    this.searchOpen = false,
    this.searchQuery = '',
    this.searchStep,
    this.onSearchOpenChanged,
    this.onSearchMatchStateChanged,
  });

  final ChannelView channel;
  final bool searchOpen;
  final String searchQuery;
  final ({int seq, bool previous})? searchStep;
  final ValueChanged<bool>? onSearchOpenChanged;
  final ValueChanged<({int current, int total})>? onSearchMatchStateChanged;

  @override
  ConsumerState<_ChannelChatBody> createState() => _ChannelChatBodyState();
}

class _ChannelChatBodyState extends ConsumerState<_ChannelChatBody> {
  late final SessionController _sessionController;
  List<ChatMessage>? _lastMessages;
  List<ChatMessage>? _lastOlderMessages;
  List<ClientView>? _lastClients;
  ChatScope? _lastScope;
  String? _lastRecipientUid;
  int? _lastSelfClientId;
  int _lastChannelId = -1;
  List<ChatMessage> _cachedVisible = const [];
  List<ClientView> _cachedRecipients = const [];

  @override
  void initState() {
    super.initState();
    _sessionController = ref.read(sessionViewProvider.notifier);
    _scheduleActiveChatUpdate(widget.channel.id);
  }

  @override
  void didUpdateWidget(covariant _ChannelChatBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.channel.id != oldWidget.channel.id) {
      _scheduleActiveChatUpdate(widget.channel.id);
    }
  }

  void _scheduleActiveChatUpdate(int channelId) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      _sessionController.setActiveChannelChatView(
        active: true,
        channelId: channelId,
      );
    });
  }

  @override
  void dispose() {
    _sessionController.setActiveChannelChatView(active: false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final channel = widget.channel;
    final (
      :activeServerId,
      :messages,
      :hasMoreServerHistory,
      :oldestServerHistoryCursor,
      :pagingEntry,
      :clients,
      :chatScope,
      :selfChannelId,
      :selfClientId,
      :busy,
      :directRecipientUid,
      :directRecipientId,
      :unreadScopes,
      :unreadPeers,
      :typingPeers,
    ) = ref.watch(
      sessionViewProvider.select(
        (view) => (
          activeServerId: view.activeServerId,
          messages: view.messages,
          hasMoreServerHistory: view.hasMoreServerHistory,
          oldestServerHistoryCursor: view.oldestServerHistoryCursor,
          pagingEntry:
              view.conversationHistory[view.conversationKeyFor(
                channelId: channel.id,
              )],
          clients: view.clients,
          chatScope: view.chatScope,
          selfChannelId: view.selfChannelId,
          selfClientId: view.selfClientId,
          busy: view.busy,
          directRecipientUid: view.directRecipientUid,
          directRecipientId: view.directRecipientId,
          unreadScopes: view.unreadScopes,
          unreadPeers: view.unreadPeers,
          typingPeers: view.chatScope == ChatScope.direct
              ? view.typingPeers
              : const <TypingPeerView>[],
        ),
      ),
    );
    final pagingState =
        pagingEntry ??
        ConversationHistoryState(
          hasMore: hasMoreServerHistory,
          oldestCursor: oldestServerHistoryCursor,
        );

    if (!identical(_lastClients, clients) ||
        _lastSelfClientId != selfClientId) {
      _lastClients = clients;
      _cachedRecipients = clients
          .where((peer) => peer.id != selfClientId && peer.uid.isNotEmpty)
          .toList(growable: false);
    }

    final scopedKey = (
      scope: chatScope,
      channelId: chatScope == ChatScope.channel ? channel.id : 0,
      peerUid: chatScope == ChatScope.direct ? (directRecipientUid ?? '') : '',
    );
    final scopedView = SessionView(
      state: selfClientId != null
          ? CoreSessionState.connected(
              clientId: selfClientId,
              channelId: selfChannelId ?? 0,
            )
          : const CoreSessionState.disconnected(),
      messages: messages,
      hasMoreServerHistory: hasMoreServerHistory,
      oldestServerHistoryCursor: oldestServerHistoryCursor,
      conversationHistory: {scopedKey: pagingState},
      clients: clients,
      chatScope: chatScope,
      directRecipientUid: directRecipientUid,
      directRecipientId: directRecipientId,
    );

    if (!identical(_lastMessages, messages) ||
        !identical(_lastOlderMessages, pagingState.olderMessages) ||
        _lastScope != chatScope ||
        _lastRecipientUid != directRecipientUid ||
        _lastSelfClientId != selfClientId ||
        _lastChannelId != channel.id) {
      _lastMessages = messages;
      _lastOlderMessages = pagingState.olderMessages;
      _lastScope = chatScope;
      _lastRecipientUid = directRecipientUid;
      _lastSelfClientId = selfClientId;
      _lastChannelId = channel.id;
      _cachedVisible = scopedView.conversationMessages(channelId: channel.id);
    }

    final controller = ref.read(sessionViewProvider.notifier);
    final draftKey = (
      serverId: activeServerId,
      channelId: channel.id,
      scope: chatScope,
      recipientUid: chatScope == ChatScope.direct ? directRecipientUid : null,
      recipientId: chatScope == ChatScope.direct ? directRecipientId : null,
    );
    final initialDraft = ref.read(workspaceChatDraftsProvider)[draftKey];
    return ChatPane(
      avatarBuilder: (message) =>
          message.scope == ChatScope.server &&
              message.fromId == 0 &&
              message.fromUid.isEmpty &&
              activeServerId != null
          ? ServerBadge(id: activeServerId, size: AvatarSize.medium)
          : SessionMemberAvatar(uid: message.fromUid, nickname: message.from),
      key: ValueKey(channel.id),
      channelId: channel.id,
      channelName: channelDisplayName(channel),
      messages: _cachedVisible,
      hasMoreHistory: pagingState.hasMore,
      loadingOlderHistory: pagingState.loading,
      onLoadOlderHistory: () =>
          unawaited(controller.loadOlderHistory(channelId: channel.id)),
      searchOpen: widget.searchOpen,
      searchQuery: widget.searchQuery,
      searchStep: widget.searchStep,
      onSearchOpenChanged: widget.onSearchOpenChanged,
      onSearchMatchStateChanged: widget.onSearchMatchStateChanged,
      scope: chatScope,
      canSendChannel: selfChannelId == channel.id,
      busy: busy,
      onScopeChanged: controller.selectChatScope,
      onSend: controller.prepareMessageSender(),
      initialDraft: initialDraft,
      onDraftChanged: (value) =>
          ref.read(workspaceChatDraftsProvider.notifier).save(draftKey, value),
      onPickImage: controller.pickChatImage,
      onPasteImage: controller.pasteChatImage,
      onUploadImage: controller.uploadChatImage,
      onMessagesCopied: () => ref
          .read(noticeCenterProvider.notifier)
          .show(
            AppLocalizations.of(context).commonCopied,
            tone: NoticeTone.info,
          ),
      description: channel.description,
      recipients: _cachedRecipients,
      recipientUid: directRecipientUid,
      recipientId: directRecipientId,
      unreadScopes: unreadScopes,
      unreadPeers: unreadPeers,
      typingPeers: typingPeers,
      onTypingComposing: controller.sendChatComposing,
      onDirectChatClosed: controller.closePrivateChat,
      selfClientId: selfClientId,
      selfChannelId: selfChannelId,
      onRecipientChanged: controller.selectDirectRecipient,
      onRecipientSelected: (peer) =>
          controller.selectDirectRecipient(peer.uid, clientId: peer.id),
    );
  }
}
