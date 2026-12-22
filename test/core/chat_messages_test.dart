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
}
