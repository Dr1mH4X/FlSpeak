import 'dart:async';
import 'dart:math' as math;

import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../features/workspace/workspace_state.dart';
import '../router.dart';
import 'logging/logger.dart';
import 'models.dart';
import 'providers.dart';

/// 桌面引擎重建前的单次水合上下文；由 `main()` 在 `runApp()` 之前注入 `ProviderScope`。
final sessionBootstrapProvider = Provider<SessionBootstrap?>((ref) => null);

/// 无头托盘驻留前允许保留的纯文本输入草稿条数上限。
const int maxRestoredChatDrafts = 32;

/// `SessionHydrationView` 经纯函数规约后的首帧引导快照。
@immutable
class HydratedBootstrapData {
  const HydratedBootstrapData({
    required this.initialRoute,
    required this.initialView,
    required this.lastSeenMessageSeq,
    required this.hydratedPowerMode,
    required this.initialVoiceMessage,
    required this.restoredSelectedChannel,
    required this.restoredSelectedMember,
    required this.restoredMainTab,
    required this.restoredChatDrafts,
  });

  final String initialRoute;
  final SessionView initialView;
  final int lastSeenMessageSeq;
  final CorePowerMode hydratedPowerMode;
  final String? initialVoiceMessage;
  final SelectedChannel? restoredSelectedChannel;
  final SelectedMember? restoredSelectedMember;
  final WorkspaceMainTab restoredMainTab;
  final Map<WorkspaceChatDraftKey, TextEditingValue> restoredChatDrafts;
}

WorkspaceMainTab _parseMainTab(String raw) => switch (raw) {
  'media' => WorkspaceMainTab.media,
  'files' => WorkspaceMainTab.files,
  'details' => WorkspaceMainTab.details,
  _ => WorkspaceMainTab.chat,
};

bool _isActiveSessionState(CoreSessionState state) =>
    state is CoreSessionState_Connected ||
    state is CoreSessionState_Reconnecting ||
    state is CoreSessionState_Connecting;

/// 把 Rust 返回的 `SessionHydrationView` 纯粹映射为前端首帧状态与工作区瞬态上下文。
HydratedBootstrapData buildHydratedBootstrapData(
  SessionHydrationView hydration,
) {
  final hasSession = _isActiveSessionState(hydration.state);
  final initialRoute = hasSession ? AppRoutes.workspace : AppRoutes.connect;
  final uiContext = hydration.uiContext;
  final mappedMessages = List<ChatMessage>.unmodifiable(
    hydration.messages.map(ChatMessage.fromCore),
  );

  final chatScope = (hasSession && uiContext != null)
      ? ChatScope.fromProtocol(uiContext.chatScope)
      : ChatScope.server;
  final directRecipientUid = (hasSession && uiContext != null)
      ? uiContext.directRecipientUid
      : null;
  final directRecipientId = (hasSession && uiContext != null)
      ? uiContext.directRecipientId
      : null;
  final networkPanelPinned =
      hasSession && (uiContext?.networkPanelPinned ?? false);

  var unreadScopes = const <ChatScope>{};
  var unreadPeers = const <String>{};
  var unreadChannelCounts = const <int, int>{};
  if (hasSession && uiContext != null) {
    final initialScopes = <ChatScope>{
      for (final mode in uiContext.unreadScopes)
        if (mode == ChatScope.channel.protocolMode ||
            mode == ChatScope.server.protocolMode)
          ChatScope.fromProtocol(mode),
    };
    final initialPeers = <String>{
      for (final peer in uiContext.unreadPeers)
        if (peer.isNotEmpty) peer,
    };
    var unreadView = SessionView(
      state: hydration.state,
      activeServerId: hydration.activeServerId,
      chatScope: chatScope,
      directRecipientUid: directRecipientUid,
      directRecipientId: directRecipientId,
      unreadScopes: initialScopes,
      unreadPeers: initialPeers,
    );
    final seenCutoff = uiContext.lastSeenMessageSeq;
    for (final message in mappedMessages) {
      if (message.seq > seenCutoff) {
        final nextUnread = SessionController.computeUnreadFor(
          unreadView,
          message,
        );
        unreadView = unreadView.copyWith(
          unreadScopes: nextUnread.scopes,
          unreadPeers: nextUnread.peers,
          unreadChannelCounts: nextUnread.channelCounts,
        );
      }
    }
    unreadScopes = Set<ChatScope>.unmodifiable(unreadView.unreadScopes);
    unreadPeers = Set<String>.unmodifiable(unreadView.unreadPeers);
    unreadChannelCounts = Map<int, int>.unmodifiable(
      unreadView.unreadChannelCounts,
    );
  }

  final lastSeenMessageSeq = math.max(
    hydration.latestMessageSeq,
    uiContext?.lastSeenMessageSeq ?? 0,
  );

  SelectedChannel? restoredSelectedChannel;
  if (hasSession &&
      uiContext != null &&
      uiContext.selectedChannelId != null &&
      uiContext.selectedChannelServerId == hydration.activeServerId) {
    restoredSelectedChannel = (
      serverId: uiContext.selectedChannelServerId,
      channelId: uiContext.selectedChannelId!,
    );
  }

  SelectedMember? restoredSelectedMember;
  if (hasSession &&
      uiContext != null &&
      uiContext.selectedMember != null &&
      uiContext.selectedMember!.serverId == hydration.activeServerId) {
    final member = uiContext.selectedMember!;
    restoredSelectedMember = (
      serverId: member.serverId,
      clientId: member.clientId,
      uid: member.uid,
      snapshot: member.snapshot,
      selectionEpoch: member.selectionEpoch,
    );
  }

  final restoredMainTab = (hasSession && uiContext != null)
      ? _parseMainTab(uiContext.mainTab)
      : WorkspaceMainTab.chat;

  var restoredChatDrafts = const <WorkspaceChatDraftKey, TextEditingValue>{};
  if (hasSession && uiContext != null) {
    final drafts = <WorkspaceChatDraftKey, TextEditingValue>{};
    for (final entry in uiContext.textDrafts) {
      if (entry.text.isEmpty || entry.serverId != hydration.activeServerId) {
        continue;
      }
      final scope = ChatScope.fromProtocol(entry.scope);
      final key = (
        serverId: entry.serverId,
        channelId: entry.channelId,
        scope: scope,
        recipientUid: scope == ChatScope.direct ? entry.recipientUid : null,
        recipientId: scope == ChatScope.direct ? entry.recipientId : null,
      );
      final length = entry.text.length;
      final TextSelection selection;
      if (entry.selectionBase == -1 && entry.selectionExtent == -1) {
        selection = const TextSelection.collapsed(offset: -1);
      } else {
        selection = TextSelection(
          baseOffset: entry.selectionBase.clamp(0, length),
          extentOffset: entry.selectionExtent.clamp(0, length),
        );
      }
      drafts.remove(key);
      drafts[key] = TextEditingValue(text: entry.text, selection: selection);
      while (drafts.length > maxRestoredChatDrafts) {
        drafts.remove(drafts.keys.first);
      }
    }
    restoredChatDrafts =
        Map<WorkspaceChatDraftKey, TextEditingValue>.unmodifiable(drafts);
  }

  final initialView = SessionView(
    state: hydration.state,
    servers: List<ServerProfileView>.unmodifiable(hydration.servers),
    identities: List<IdentityView>.unmodifiable(
      hydration.identities.identities,
    ),
    activeIdentityId: hydration.identities.activeIdentityId.isNotEmpty
        ? hydration.identities.activeIdentityId
        : null,
    connectedIdentityId: hasSession ? hydration.connectedIdentityId : null,
    identityStoreLocked: hydration.identities.locked,
    serverIconBytes: Map<String, Uint8List>.unmodifiable({
      for (final icon in hydration.serverIcons) icon.serverId: icon.bytes,
    }),
    channels: hasSession
        ? List<ChannelView>.unmodifiable(hydration.channels)
        : const <ChannelView>[],
    clients: hasSession
        ? List<ClientView>.unmodifiable(sortClients(hydration.clients))
        : const <ClientView>[],
    messages: mappedMessages,
    hasMoreServerHistory: hasSession && hydration.hasMoreHistory,
    oldestServerHistoryCursor: hasSession
        ? hydration.oldestHistoryCursor
        : null,
    activeServerId: hydration.activeServerId,
    chatScope: chatScope,
    directRecipientUid: directRecipientUid,
    directRecipientId: directRecipientId,
    unreadScopes: unreadScopes,
    unreadPeers: unreadPeers,
    unreadChannelCounts: unreadChannelCounts,
    connectionEpoch: hydration.connectionEpoch,
    muted: hydration.voice.muted,
    deafened: hydration.voice.deafened,
    away: hydration.voice.away,
    voiceInputReady: hydration.voice.inputReady,
    voiceOutputReady: hydration.voice.outputReady,
    speaking: hasSession
        ? Set<int>.unmodifiable(hydration.speaking)
        : const <int>{},
    selfSpeaking: hasSession && hydration.selfSpeaking,
    pttMode: hydration.voice.pttMode,
    testingMic: hydration.voice.testingMic,
    micGainDb: hydration.voice.micGainDb,
    memberAudioByUid: Map<String, CoreMemberAudioOverride>.unmodifiable({
      for (final entry in hydration.memberAudio) entry.uid: entry,
    }),
    soundCues: hydration.soundCues,
    identityUpgradeTarget: hydration.identityUpgradeTarget,
    identityUpgradeIdentityId: hydration.identityUpgradeIdentityId,
    hydratedActiveTransferCount: hydration.activeTransferCount,
    streams: hasSession
        ? List<StreamView>.unmodifiable(hydration.streams)
        : const <StreamView>[],
    watchingStreamId: hasSession ? hydration.watchingStreamId : null,
    network: hasSession ? hydration.network : null,
    networkPanelPinned: networkPanelPinned,
    secretsLocked: hydration.secretsLocked,
    typingPeers: hasSession
        ? List<TypingPeerView>.unmodifiable(hydration.typingPeers)
        : const <TypingPeerView>[],
  );

  return HydratedBootstrapData(
    initialRoute: initialRoute,
    initialView: initialView,
    lastSeenMessageSeq: lastSeenMessageSeq,
    hydratedPowerMode: hydration.powerMode,
    initialVoiceMessage: hydration.voice.message,
    restoredSelectedChannel: restoredSelectedChannel,
    restoredSelectedMember: restoredSelectedMember,
    restoredMainTab: restoredMainTab,
    restoredChatDrafts: restoredChatDrafts,
  );
}

/// 持有预水合快照与水合期间缓冲的事件流订阅，确保首帧直达目标页且不丢事件。
class SessionBootstrap {
  SessionBootstrap._(
    this.reattached,
    this._data,
    this._bufferedEvents,
    this._liveSubscription,
  );

  factory SessionBootstrap.fromHydration(
    SessionHydrationView hydration, {
    required bool reattached,
    List<CoreEvent> bufferedEvents = const <CoreEvent>[],
    StreamSubscription<CoreEvent>? liveSubscription,
  }) {
    return SessionBootstrap._(
      reattached,
      buildHydratedBootstrapData(hydration),
      List<CoreEvent>.of(bufferedEvents),
      liveSubscription,
    );
  }

  /// 在调用 `hydrate()` 前先订阅 `session.events()` 缓冲期间事件，防止水合与建树之间漏事件。
  static Future<SessionBootstrap> capture(
    CoreSession session, {
    required bool reattached,
  }) async {
    final buffered = <CoreEvent>[];
    final subscription = session.events().listen(buffered.add);
    final SessionHydrationView hydration;
    try {
      hydration = await session.hydrate();
    } catch (e, st) {
      logError(
        'failed to hydrate the reattached session',
        target: 'app',
        error: e,
        stackTrace: st,
      );
      await subscription.cancel();
      rethrow;
    }
    final data = buildHydratedBootstrapData(hydration);
    logInfo(
      reattached
          ? 'reattached to the headless session'
          : 'captured session bootstrap',
      target: 'app',
      fields: <String, dynamic>{
        'reattached': reattached,
        'initial_route': data.initialRoute,
        'replayed_event_count': buffered.length,
      },
    );
    return SessionBootstrap._(reattached, data, buffered, subscription);
  }

  final bool reattached;
  final HydratedBootstrapData _data;
  final List<CoreEvent> _bufferedEvents;
  StreamSubscription<CoreEvent>? _liveSubscription;

  String get initialRoute => _data.initialRoute;
  SessionView get initialView => _data.initialView;
  int get lastSeenMessageSeq => _data.lastSeenMessageSeq;
  CorePowerMode get hydratedPowerMode => _data.hydratedPowerMode;
  String? get initialVoiceMessage => _data.initialVoiceMessage;
  SelectedChannel? get restoredSelectedChannel => _data.restoredSelectedChannel;
  SelectedMember? get restoredSelectedMember => _data.restoredSelectedMember;
  WorkspaceMainTab get restoredMainTab => _data.restoredMainTab;
  Map<WorkspaceChatDraftKey, TextEditingValue> get restoredChatDrafts =>
      _data.restoredChatDrafts;

  /// 取出并清空预水合阶段缓冲的增量事件；仅首次调用返回非空列表。
  List<CoreEvent> takeBufferedEvents() {
    if (_bufferedEvents.isEmpty) {
      return const <CoreEvent>[];
    }
    final events = List<CoreEvent>.unmodifiable(_bufferedEvents);
    _bufferedEvents.clear();
    return events;
  }

  /// 移交预水合阶段建立的唯一实时事件订阅，供 `SessionController` 原地接管 `onData`。
  StreamSubscription<CoreEvent>? takeLiveSubscription() {
    final subscription = _liveSubscription;
    _liveSubscription = null;
    return subscription;
  }

  Future<void> dispose() async {
    _bufferedEvents.clear();
    final subscription = _liveSubscription;
    _liveSubscription = null;
    if (subscription != null) {
      await subscription.cancel();
    }
  }
}
