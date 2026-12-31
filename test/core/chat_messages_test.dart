import 'dart:async';

import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flspeak_ffi/flspeak_ffi.dart';

import 'package:flspeak/core/models.dart';
import 'package:flspeak/core/notices.dart';
import 'package:flspeak/core/preferences.dart';
import 'package:flspeak/core/providers.dart';
import 'package:flspeak/l10n/app_localizations.dart';

class _FakeHistorySession extends Fake implements CoreSession {
  final List<
    ({
      int? targetMode,
      int? targetId,
      String? peerUid,
      int? beforeCursor,
      int limit,
    })
  >
  loadCalls = [];
  int clearCalls = 0;
  int clearMediaCacheCalls = 0;
  final List<String> renameCalls = [];
  CoreError? renameError;
  Future<CoreHistoryPage> Function({
    int? targetMode,
    int? targetId,
    String? peerUid,
    int? beforeCursor,
    required int limit,
  })?
  onLoadHistoryPage;

  @override
  Future<CoreHistoryPage> loadHistoryPage({
    int? targetMode,
    int? targetId,
    String? peerUid,
    int? beforeCursor,
    required int limit,
  }) async {
    loadCalls.add((
      targetMode: targetMode,
      targetId: targetId,
      peerUid: peerUid,
      beforeCursor: beforeCursor,
      limit: limit,
    ));
    final handler = onLoadHistoryPage;
    if (handler != null) {
      return handler(
        targetMode: targetMode,
        targetId: targetId,
        peerUid: peerUid,
        beforeCursor: beforeCursor,
        limit: limit,
      );
    }
    return const CoreHistoryPage(messages: [], hasMore: false);
  }

  @override
  Future<void> clearHistory() async {
    clearCalls++;
  }

  @override
  Future<void> clearMediaCache() async {
    clearMediaCacheCalls++;
  }

  @override
  Future<void> updateNickname({required String nickname}) async {
    renameCalls.add(nickname);
    final error = renameError;
    if (error != null) {
      throw error;
    }
  }
}

class _SeededSessionController extends SessionController {
  _SeededSessionController(this._initial);

  final SessionView _initial;

  @override
  SessionView build() => _initial;

  void setView(SessionView next) {
    state = next;
  }
}

ChatMessage message({
  required ChatScope scope,
  required int targetId,
  String fromUid = 'peer',
  String peerUid = '',
  bool fromSelf = false,
  String text = 'message',
  int historyCursor = 0,
}) => ChatMessage(
  from: fromSelf ? 'Self' : 'Peer',
  fromUid: fromUid,
  text: text,
  at: DateTime(2026),
  scope: scope,
  targetId: targetId,
  peerUid: peerUid,
  fromSelf: fromSelf,
  historyCursor: historyCursor,
);

void main() {
  final messages = [
    message(scope: ChatScope.channel, targetId: 7, text: 'lobby'),
    message(scope: ChatScope.channel, targetId: 8, text: 'elsewhere'),
    message(scope: ChatScope.server, targetId: 0, text: 'broadcast'),
    message(scope: ChatScope.direct, targetId: 1, peerUid: 'alice', text: 'hi'),
    message(
      scope: ChatScope.direct,
      targetId: 2,
      fromUid: 'self',
      peerUid: 'alice',
      fromSelf: true,
      text: 'hello',
    ),
    message(scope: ChatScope.direct, targetId: 1, peerUid: 'bob', text: 'psst'),
  ];

  SessionView view(ChatScope scope, {String? recipient = 'alice'}) =>
      SessionView(
        messages: messages,
        chatScope: scope,
        directRecipientUid: recipient,
      );

  test('channel scope shows the viewed channel only', () {
    final visible = view(ChatScope.channel).visibleMessages(channelId: 7);
    expect(visible.map((item) => item.text), ['lobby']);
  });

  test('server scope shows broadcasts only', () {
    final visible = view(ChatScope.server).visibleMessages(channelId: 7);
    expect(visible.map((item) => item.text), ['broadcast']);
  });

  test('direct scope shows one conversation in both directions', () {
    final visible = view(ChatScope.direct).visibleMessages(channelId: 7);
    expect(visible.map((item) => item.text), ['hi', 'hello']);
  });

  test('legacy direct records without peer_uid stay with the sender and exclude fromSelf', () {
    final legacy = ChatMessage(
      from: 'Alice',
      fromUid: 'alice',
      fromId: 3,
      text: 'old hello',
      at: DateTime(2025),
      scope: ChatScope.direct,
      targetId: 1,
    );
    final ownLegacy = ChatMessage(
      from: 'Self',
      fromUid: 'alice',
      fromId: 1,
      text: 'own record',
      at: DateTime(2025),
      scope: ChatScope.direct,
      targetId: 2,
      fromSelf: true,
    );
    final view = SessionView(
      messages: [legacy, ownLegacy],
      chatScope: ChatScope.direct,
      directRecipientUid: 'alice',
    );
    expect(view.visibleMessages(channelId: 7).single.text, 'old hello');
  });

  test('direct scope without a recipient shows nothing', () {
    final visible = view(
      ChatScope.direct,
      recipient: null,
    ).visibleMessages(channelId: 7);
    expect(visible, isEmpty);
  });

  test('computeUnreadFor tracks per-channel counts unless actively viewing that channel chat', () {
    const base = SessionView(chatScope: ChatScope.channel);
    final ch7 = message(scope: ChatScope.channel, targetId: 7, text: 'hi 7');
    final ch8 = message(scope: ChatScope.channel, targetId: 8, text: 'hi 8');

    final viewingSame = SessionController.computeUnreadFor(
      base,
      ch7,
      viewingChannelId: 7,
    );
    expect(viewingSame.channelCounts, isEmpty);
    expect(viewingSame.scopes, isEmpty);

    final viewingOther = SessionController.computeUnreadFor(
      base,
      ch8,
      viewingChannelId: 7,
    );
    expect(viewingOther.channelCounts, equals({8: 1}));
    expect(viewingOther.scopes, equals({ChatScope.channel}));

    final viewingNonChat = SessionController.computeUnreadFor(
      base,
      ch7,
      viewingChannelId: -1,
    );
    expect(viewingNonChat.channelCounts, equals({7: 1}));
    expect(viewingNonChat.scopes, equals({ChatScope.channel}));

    final selfMsg = message(
      scope: ChatScope.channel,
      targetId: 8,
      fromSelf: true,
      text: 'own',
    );
    final own = SessionController.computeUnreadFor(
      base,
      selfMsg,
      viewingChannelId: 7,
    );
    expect(own.channelCounts, isEmpty);
  });

  test('conversationMessages merges older paged history with live window without duplicates', () {
    final older1 = message(
      scope: ChatScope.channel,
      targetId: 7,
      text: 'older-1',
      historyCursor: 10,
    );
    final overlap = message(
      scope: ChatScope.channel,
      targetId: 7,
      text: 'overlap-20',
      historyCursor: 20,
    );
    final liveNew = message(
      scope: ChatScope.channel,
      targetId: 7,
      text: 'live-30',
      historyCursor: 30,
    );
    const key = (scope: ChatScope.channel, channelId: 7, peerUid: '');
    final sessionView = SessionView(
      chatScope: ChatScope.channel,
      messages: [overlap, liveNew],
      conversationHistory: {
        key: ConversationHistoryState(
          olderMessages: [older1, overlap],
          hasMore: true,
          oldestCursor: 10,
        ),
      },
    );

    final merged = sessionView.conversationMessages(channelId: 7);
    expect(
      merged.map((m) => m.text).toList(),
      equals(['older-1', 'overlap-20', 'live-30']),
    );
  });

  group('SessionController history paging and clearing', () {
    CoreMessage coreMsg({
      required int cursor,
      required String text,
      int targetMode = 2,
      int targetId = 7,
    }) => CoreMessage(
      seq: cursor,
      historyCursor: cursor,
      from: 'Alice',
      fromUid: 'alice',
      fromId: 2,
      message: text,
      targetMode: targetMode,
      targetId: targetId,
      peerUid: '',
      fromSelf: false,
      at: 1700000000 + cursor,
    );

    test(
      'loadOlderHistory is a no-op when hasMoreServerHistory is false',
      () async {
        final fake = _FakeHistorySession();
        final controller = _SeededSessionController(
          const SessionView(
            state: CoreSessionState.connected(clientId: 1, channelId: 7),
            activeServerId: 'srv-1',
            connectionEpoch: 1,
            chatScope: ChatScope.channel,
            hasMoreServerHistory: false,
          ),
        );
        final container = ProviderContainer(
          overrides: [
            coreSessionProvider.overrideWithValue(fake),
            appLocalizationsProvider.overrideWithValue(
              lookupAppLocalizations(const Locale('en')),
            ),
            sessionViewProvider.overrideWith(() => controller),
          ],
        );
        addTearDown(container.dispose);

        await container
            .read(sessionViewProvider.notifier)
            .loadOlderHistory(channelId: 7);
        expect(fake.loadCalls, isEmpty);
      },
    );

    test('loadOlderHistory prepends older shards, deduplicates cursors, and passes oldestCursor', () async {
      final fake = _FakeHistorySession()
        ..onLoadHistoryPage =
            ({
              targetMode,
              targetId,
              peerUid,
              beforeCursor,
              required limit,
            }) async {
              if (beforeCursor == 50) {
                return CoreHistoryPage(
                  messages: [
                    coreMsg(cursor: 30, text: 'older-30'),
                    coreMsg(cursor: 40, text: 'older-40'),
                  ],
                  hasMore: true,
                  oldestCursor: 30,
                );
              }
              return CoreHistoryPage(
                messages: [
                  coreMsg(cursor: 10, text: 'oldest-10'),
                  coreMsg(cursor: 30, text: 'dup-30'),
                ],
                hasMore: false,
                oldestCursor: 10,
              );
            };
      final controller = _SeededSessionController(
        SessionView(
          state: const CoreSessionState.connected(clientId: 1, channelId: 7),
          activeServerId: 'srv-1',
          connectionEpoch: 1,
          chatScope: ChatScope.channel,
          hasMoreServerHistory: true,
          oldestServerHistoryCursor: 50,
          messages: [
            message(
              scope: ChatScope.channel,
              targetId: 7,
              text: 'live-50',
              historyCursor: 50,
            ),
          ],
        ),
      );
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(fake),
          appLocalizationsProvider.overrideWithValue(
            lookupAppLocalizations(const Locale('en')),
          ),
          sessionViewProvider.overrideWith(() => controller),
        ],
      );
      addTearDown(container.dispose);

      await container
          .read(sessionViewProvider.notifier)
          .loadOlderHistory(channelId: 7);
      expect(fake.loadCalls.single.beforeCursor, equals(50));
      expect(fake.loadCalls.single.targetMode, equals(2));
      expect(fake.loadCalls.single.targetId, equals(7));

      await container
          .read(sessionViewProvider.notifier)
          .loadOlderHistory(channelId: 7);
      expect(fake.loadCalls.last.beforeCursor, equals(30));

      final state = container.read(sessionViewProvider);
      final paging = state.historyPagingState(channelId: 7);
      expect(paging.hasMore, isFalse);
      expect(paging.oldestCursor, equals(10));
      expect(
        state.conversationMessages(channelId: 7).map((m) => m.text).toList(),
        equals(['oldest-10', 'older-30', 'older-40', 'live-50']),
      );
    });

    test(
      'loadOlderHistory ignores stale page after connection epoch changes',
      () async {
        final completer = Completer<CoreHistoryPage>();
        final fake = _FakeHistorySession()
          ..onLoadHistoryPage = ({
            targetMode,
            targetId,
            peerUid,
            beforeCursor,
            required limit,
          }) => completer.future;
        final controller = _SeededSessionController(
          const SessionView(
            state: CoreSessionState.connected(clientId: 1, channelId: 7),
            activeServerId: 'srv-1',
            connectionEpoch: 1,
            chatScope: ChatScope.channel,
            hasMoreServerHistory: true,
            oldestServerHistoryCursor: 50,
          ),
        );
        final container = ProviderContainer(
          overrides: [
            coreSessionProvider.overrideWithValue(fake),
            appLocalizationsProvider.overrideWithValue(
              lookupAppLocalizations(const Locale('en')),
            ),
            sessionViewProvider.overrideWith(() => controller),
          ],
        );
        addTearDown(container.dispose);

        final pending = container
            .read(sessionViewProvider.notifier)
            .loadOlderHistory(channelId: 7);

        controller.setView(
          container.read(sessionViewProvider).copyWith(connectionEpoch: 2),
        );
        completer.complete(
          CoreHistoryPage(
            messages: [coreMsg(cursor: 10, text: 'stale')],
            hasMore: false,
            oldestCursor: 10,
          ),
        );
        await pending;

        expect(
          container
              .read(sessionViewProvider)
              .conversationMessages(channelId: 7),
          isEmpty,
        );
      },
    );

    test('clearChatHistory calls CoreSession.clearHistory, resets all chat state, and emits info notice', () async {
      final fake = _FakeHistorySession();
      const key = (scope: ChatScope.channel, channelId: 7, peerUid: '');
      final controller = _SeededSessionController(
        SessionView(
          state: const CoreSessionState.connected(clientId: 1, channelId: 7),
          activeServerId: 'srv-1',
          connectionEpoch: 1,
          chatScope: ChatScope.channel,
          hasMoreServerHistory: true,
          oldestServerHistoryCursor: 20,
          messages: [
            message(scope: ChatScope.channel, targetId: 7, text: 'hello'),
          ],
          conversationHistory: {
            key: ConversationHistoryState(
              olderMessages: [
                message(
                  scope: ChatScope.channel,
                  targetId: 7,
                  text: 'old',
                  historyCursor: 10,
                ),
              ],
              hasMore: true,
              oldestCursor: 10,
            ),
          },
          unreadScopes: const {ChatScope.channel, ChatScope.server},
          unreadPeers: const {'alice'},
          unreadChannelCounts: const {8: 3},
        ),
      );
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(fake),
          appLocalizationsProvider.overrideWithValue(
            lookupAppLocalizations(const Locale('en')),
          ),
          sessionViewProvider.overrideWith(() => controller),
        ],
      );
      addTearDown(container.dispose);

      final ok = await container
          .read(sessionViewProvider.notifier)
          .clearChatHistory();
      expect(ok, isTrue);
      expect(fake.clearCalls, equals(1));

      final state = container.read(sessionViewProvider);
      expect(state.messages, isEmpty);
      expect(state.hasMoreServerHistory, isFalse);
      expect(state.oldestServerHistoryCursor, isNull);
      expect(state.conversationHistory, isEmpty);
      expect(state.unreadScopes, isEmpty);
      expect(state.unreadPeers, isEmpty);
      expect(state.unreadChannelCounts, isEmpty);
      final notices = container.read(noticeCenterProvider);
      expect(notices, isNotEmpty);
      expect(notices.last.tone, equals(NoticeTone.info));
    });

    test(
      'clearMediaCache calls CoreSession.clearMediaCache and emits info notice',
      () async {
        final fake = _FakeHistorySession();
        final controller = _SeededSessionController(
          const SessionView(
            state: CoreSessionState.connected(clientId: 1, channelId: 7),
            activeServerId: 'srv-1',
            connectionEpoch: 1,
          ),
        );
        final container = ProviderContainer(
          overrides: [
            coreSessionProvider.overrideWithValue(fake),
            appLocalizationsProvider.overrideWithValue(
              lookupAppLocalizations(const Locale('en')),
            ),
            sessionViewProvider.overrideWith(() => controller),
          ],
        );
        addTearDown(container.dispose);

        final ok = await container
            .read(sessionViewProvider.notifier)
            .clearMediaCache();
        expect(ok, isTrue);
        expect(fake.clearMediaCacheCalls, equals(1));
        final notices = container.read(noticeCenterProvider);
        expect(notices, isNotEmpty);
        expect(notices.first.tone, equals(NoticeTone.info));
        expect(
          notices.first.message,
          lookupAppLocalizations(const Locale('en')).settingsCacheCleared,
        );
      },
    );

    test(
      'updateNickname updates prefs directly when disconnected without FFI',
      () async {
        final fake = _FakeHistorySession();
        final prefsStore = PreferencesStore.inMemory(
          preferences: const SessionPreferences(nickname: 'Old'),
        );
        final container = ProviderContainer(
          overrides: [
            coreSessionProvider.overrideWithValue(fake),
            preferencesStoreProvider.overrideWithValue(prefsStore),
            appLocalizationsProvider.overrideWithValue(
              lookupAppLocalizations(const Locale('en')),
            ),
            sessionViewProvider.overrideWith(
              () => _SeededSessionController(const SessionView()),
            ),
          ],
        );
        addTearDown(container.dispose);

        final ok = await container
            .read(sessionViewProvider.notifier)
            .updateNickname('OfflineName');
        expect(ok, isTrue);
        expect(fake.renameCalls, isEmpty);
        expect(container.read(preferencesProvider).nickname, 'OfflineName');
      },
    );

    test('updateNickname calls FFI when connected, falls back for blank, and preserves prefs on failure', () async {
      final fake = _FakeHistorySession();
      final prefsStore = PreferencesStore.inMemory(
        preferences: const SessionPreferences(nickname: 'Old'),
      );
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(fake),
          preferencesStoreProvider.overrideWithValue(prefsStore),
          appLocalizationsProvider.overrideWithValue(
            lookupAppLocalizations(const Locale('en')),
          ),
          sessionViewProvider.overrideWith(
            () => _SeededSessionController(
              const SessionView(
                state: CoreSessionState.connected(clientId: 1, channelId: 7),
                clients: [
                  ClientView(
                    id: 1,
                    nickname: 'Old',
                    uid: 'self-uid',
                    channelId: 7,
                  ),
                ],
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      // Connected success.
      final ok = await container
          .read(sessionViewProvider.notifier)
          .updateNickname('NewNick');
      expect(ok, isTrue);
      expect(fake.renameCalls, equals(['NewNick']));
      expect(container.read(preferencesProvider).nickname, 'NewNick');

      // Failure preserves previous preference and emits error notice.
      fake.renameError = const CoreError.connection(message: 'denied');
      final failed = await container
          .read(sessionViewProvider.notifier)
          .updateNickname('DeniedNick');
      expect(failed, isFalse);
      expect(container.read(preferencesProvider).nickname, 'NewNick');
      expect(
        container.read(noticeCenterProvider).first.tone,
        equals(NoticeTone.error),
      );

      // Blank nickname falls back to SessionPreferences.fallbackNickname.
      fake.renameError = null;
      final blankOk = await container
          .read(sessionViewProvider.notifier)
          .updateNickname('   ');
      expect(blankOk, isTrue);
      expect(
        fake.renameCalls.last,
        equals(SessionPreferences.fallbackNickname),
      );
    });
  });

  group('conversationHistory LRU budget', () {
    ChatConversationKey channelKey(int channelId) =>
        (scope: ChatScope.channel, channelId: channelId, peerUid: '');

    CoreMessage coreMsg({required int cursor, required int channelId}) =>
        CoreMessage(
          seq: cursor,
          historyCursor: cursor,
          from: 'Alice',
          fromUid: 'alice',
          fromId: 2,
          message: 'msg-$cursor',
          targetMode: 2,
          targetId: channelId,
          peerUid: '',
          fromSelf: false,
          at: 1700000000 + cursor,
        );

    test('updateConversationHistoryLru rejects non-positive maxEntries', () {
      expect(
        () => updateConversationHistoryLru(
          const {},
          key: channelKey(1),
          value: const ConversationHistoryState(),
          maxEntries: 0,
        ),
        throwsArgumentError,
      );
    });

    test('updateConversationHistoryLru refreshes accessed keys and evicts oldest idle entry', () {
      var cache = <ChatConversationKey, ConversationHistoryState>{};
      for (var id = 1; id <= maxCachedHistoryConversations; id++) {
        cache = updateConversationHistoryLru(
          cache,
          key: channelKey(id),
          value: ConversationHistoryState(oldestCursor: id),
        );
      }
      expect(cache.length, maxCachedHistoryConversations);

      // Refresh key 1 so key 2 becomes the least recently used entry.
      cache = updateConversationHistoryLru(
        cache,
        key: channelKey(1),
        value: const ConversationHistoryState(oldestCursor: 101),
      );
      cache = updateConversationHistoryLru(
        cache,
        key: channelKey(maxCachedHistoryConversations + 1),
        value: const ConversationHistoryState(oldestCursor: 999),
      );

      expect(cache.length, maxCachedHistoryConversations);
      expect(cache.containsKey(channelKey(1)), isTrue);
      expect(cache.containsKey(channelKey(2)), isFalse);
      expect(
        cache.containsKey(channelKey(maxCachedHistoryConversations + 1)),
        isTrue,
      );
    });

    test('updateConversationHistoryLru skips loading entries when idle entries exist', () {
      var cache = <ChatConversationKey, ConversationHistoryState>{};
      for (var id = 1; id <= maxCachedHistoryConversations; id++) {
        cache = updateConversationHistoryLru(
          cache,
          key: channelKey(id),
          value: ConversationHistoryState(oldestCursor: id, loading: id == 1),
        );
      }

      cache = updateConversationHistoryLru(
        cache,
        key: channelKey(maxCachedHistoryConversations + 1),
        value: const ConversationHistoryState(oldestCursor: 999),
      );

      expect(cache.length, maxCachedHistoryConversations);
      expect(cache.containsKey(channelKey(1)), isTrue);
      expect(cache.containsKey(channelKey(2)), isFalse);
    });

    test('updateConversationHistoryLru keeps all loading entries over cap and converges once idle', () {
      var cache = <ChatConversationKey, ConversationHistoryState>{};
      for (var id = 1; id <= maxCachedHistoryConversations; id++) {
        cache = updateConversationHistoryLru(
          cache,
          key: channelKey(id),
          value: ConversationHistoryState(oldestCursor: id, loading: true),
        );
      }

      final newest = channelKey(maxCachedHistoryConversations + 1);
      cache = updateConversationHistoryLru(
        cache,
        key: newest,
        value: const ConversationHistoryState(loading: true),
      );

      expect(cache.length, maxCachedHistoryConversations + 1);
      expect(cache.containsKey(channelKey(1)), isTrue);
      expect(cache.containsKey(newest), isTrue);

      // Finishing entry 1 marks it idle but leaves no other evictable entry yet.
      cache = updateConversationHistoryLru(
        cache,
        key: channelKey(1),
        value: const ConversationHistoryState(oldestCursor: 1, loading: false),
      );
      expect(cache.length, maxCachedHistoryConversations + 1);

      // Finishing entry 2 evicts idle entry 1 and converges back to maxEntries.
      cache = updateConversationHistoryLru(
        cache,
        key: channelKey(2),
        value: const ConversationHistoryState(oldestCursor: 2, loading: false),
      );
      expect(cache.length, maxCachedHistoryConversations);
      expect(cache.containsKey(channelKey(1)), isFalse);
      expect(cache.containsKey(channelKey(2)), isTrue);
      expect(cache.containsKey(newest), isTrue);
    });

    test('loadOlderHistory enforces LRU cap, protects in-flight requests, and reloads evicted channels from initial cursor', () async {
      final stalledCompleter = Completer<CoreHistoryPage>();
      final fake = _FakeHistorySession()
        ..onLoadHistoryPage =
            ({targetMode, targetId, peerUid, beforeCursor, required limit}) {
              if (targetId == 3) {
                return stalledCompleter.future;
              }
              final channelId = targetId ?? 0;
              return Future<CoreHistoryPage>.value(
                CoreHistoryPage(
                  messages: [
                    coreMsg(
                      cursor: beforeCursor == 1000
                          ? channelId * 10
                          : channelId * 10 - 1,
                      channelId: channelId,
                    ),
                  ],
                  hasMore: true,
                  oldestCursor: beforeCursor == 1000
                      ? channelId * 10
                      : channelId * 10 - 1,
                ),
              );
            };
      final controller = _SeededSessionController(
        const SessionView(
          state: CoreSessionState.connected(clientId: 1, channelId: 1),
          activeServerId: 'srv-1',
          connectionEpoch: 1,
          chatScope: ChatScope.channel,
          hasMoreServerHistory: true,
          oldestServerHistoryCursor: 1000,
        ),
      );
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(fake),
          appLocalizationsProvider.overrideWithValue(
            lookupAppLocalizations(const Locale('en')),
          ),
          sessionViewProvider.overrideWith(() => controller),
        ],
      );
      addTearDown(container.dispose);

      final notifier = container.read(sessionViewProvider.notifier);

      await notifier.loadOlderHistory(channelId: 1);
      await notifier.loadOlderHistory(channelId: 2);
      final stalledRequest = notifier.loadOlderHistory(channelId: 3);
      for (
        var channelId = 4;
        channelId <= maxCachedHistoryConversations + 2;
        channelId++
      ) {
        await notifier.loadOlderHistory(channelId: channelId);
      }

      var history = container.read(sessionViewProvider).conversationHistory;
      expect(history.length, maxCachedHistoryConversations);
      expect(history.containsKey(channelKey(1)), isFalse);
      expect(history.containsKey(channelKey(2)), isFalse);
      expect(history.containsKey(channelKey(3)), isTrue);
      expect(history[channelKey(3)]?.loading, isTrue);

      // Refresh channel 4 (oldest idle entry), then load channel 11 -> channel 5 is evicted.
      await notifier.loadOlderHistory(channelId: 4);
      await notifier.loadOlderHistory(
        channelId: maxCachedHistoryConversations + 3,
      );

      history = container.read(sessionViewProvider).conversationHistory;
      expect(history.length, maxCachedHistoryConversations);
      expect(history.containsKey(channelKey(3)), isTrue);
      expect(history.containsKey(channelKey(4)), isTrue);
      expect(history.containsKey(channelKey(5)), isFalse);

      // Reloading evicted channel 1 starts again from oldestServerHistoryCursor (1000).
      await notifier.loadOlderHistory(channelId: 1);
      expect(fake.loadCalls.last.targetId, 1);
      expect(fake.loadCalls.last.beforeCursor, 1000);
      history = container.read(sessionViewProvider).conversationHistory;
      expect(history.length, maxCachedHistoryConversations);
      expect(history.containsKey(channelKey(1)), isTrue);
      expect(history[channelKey(1)]?.oldestCursor, 10);
      expect(history[channelKey(1)]?.olderMessages.single.text, 'msg-10');
      expect(history.containsKey(channelKey(3)), isTrue);

      // Finish the in-flight request for channel 3 and verify cap still holds.
      stalledCompleter.complete(
        CoreHistoryPage(
          messages: [coreMsg(cursor: 30, channelId: 3)],
          hasMore: false,
          oldestCursor: 30,
        ),
      );
      await stalledRequest;

      history = container.read(sessionViewProvider).conversationHistory;
      expect(history.length, maxCachedHistoryConversations);
      expect(history[channelKey(3)]?.loading, isFalse);
      expect(history[channelKey(3)]?.hasMore, isFalse);
    });

    test('loadOlderHistory never evicts concurrent loading entries and converges on completion and error', () async {
      const totalConcurrent = maxCachedHistoryConversations + 1;
      final completers = <int, Completer<CoreHistoryPage>>{
        for (var id = 1; id <= totalConcurrent; id++)
          id: Completer<CoreHistoryPage>(),
      };
      final fake = _FakeHistorySession()
        ..onLoadHistoryPage = ({
          targetMode,
          targetId,
          peerUid,
          beforeCursor,
          required limit,
        }) => completers[targetId!]!.future;
      final controller = _SeededSessionController(
        const SessionView(
          state: CoreSessionState.connected(clientId: 1, channelId: 1),
          activeServerId: 'srv-1',
          connectionEpoch: 1,
          chatScope: ChatScope.channel,
          hasMoreServerHistory: true,
          oldestServerHistoryCursor: 1000,
        ),
      );
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(fake),
          appLocalizationsProvider.overrideWithValue(
            lookupAppLocalizations(const Locale('en')),
          ),
          sessionViewProvider.overrideWith(() => controller),
        ],
      );
      addTearDown(container.dispose);

      final notifier = container.read(sessionViewProvider.notifier);
      final futures = <int, Future<void>>{
        for (var id = 1; id <= totalConcurrent; id++)
          id: notifier.loadOlderHistory(channelId: id),
      };

      var history = container.read(sessionViewProvider).conversationHistory;
      expect(history.length, totalConcurrent);
      for (var id = 1; id <= totalConcurrent; id++) {
        expect(history[channelKey(id)]?.loading, isTrue);
      }

      // First completion transitions channel 1 to idle; no other idle entry exists yet.
      completers[1]!.complete(
        CoreHistoryPage(
          messages: [coreMsg(cursor: 10, channelId: 1)],
          hasMore: true,
          oldestCursor: 10,
        ),
      );
      await futures[1];
      expect(
        container.read(sessionViewProvider).conversationHistory.length,
        totalConcurrent,
      );

      // Second completion (with CoreError) marks channel 2 idle+probed and evicts idle channel 1.
      completers[2]!.completeError(const CoreError.connection(message: 'boom'));
      await futures[2];
      history = container.read(sessionViewProvider).conversationHistory;
      expect(history.length, maxCachedHistoryConversations);
      expect(history.containsKey(channelKey(1)), isFalse);
      expect(history[channelKey(2)]?.loading, isFalse);
      expect(history[channelKey(2)]?.initialProbeDone, isTrue);

      for (var id = 3; id <= totalConcurrent; id++) {
        completers[id]!.complete(
          CoreHistoryPage(
            messages: [coreMsg(cursor: id * 10, channelId: id)],
            hasMore: true,
            oldestCursor: id * 10,
          ),
        );
        await futures[id];
      }
      history = container.read(sessionViewProvider).conversationHistory;
      expect(history.length, maxCachedHistoryConversations);
      expect(history.containsKey(channelKey(1)), isFalse);
      expect(history.containsKey(channelKey(2)), isTrue);
      expect(history.containsKey(channelKey(totalConcurrent)), isTrue);
    });
  });
}
