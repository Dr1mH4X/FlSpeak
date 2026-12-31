import 'dart:async';

import 'package:flspeak/app.dart';
import 'package:flspeak/core/models.dart';
import 'package:flspeak/core/platform/desktop_tray.dart';
import 'package:flspeak/core/platform/desktop_window.dart';
import 'package:flspeak/core/power_mode.dart';
import 'package:flspeak/core/preferences.dart';
import 'package:flspeak/core/providers.dart';
import 'package:flspeak/core/session_bootstrap.dart';
import 'package:flspeak/core/update_check.dart';
import 'package:flspeak/features/connect/connect_page.dart';
import 'package:flspeak/features/workspace/widgets/chat_pane.dart';
import 'package:flspeak/features/workspace/workspace_page.dart';
import 'package:flspeak/features/workspace/workspace_shell.dart';
import 'package:flspeak/features/workspace/workspace_state.dart';
import 'package:flspeak/router.dart';
import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeCoreSession extends Fake implements CoreSession {
  _FakeCoreSession({
    required this.hydrationResult,
    StreamController<CoreEvent>? eventsController,
    this.onHydrate,
  }) : eventsController =
           eventsController ?? StreamController<CoreEvent>.broadcast();

  final SessionHydrationView hydrationResult;
  final StreamController<CoreEvent> eventsController;
  final Future<void> Function(StreamController<CoreEvent> controller)?
  onHydrate;

  int listServersCalls = 0;
  int listServerIconsCalls = 0;
  int subscribeChannelCalls = 0;
  final List<CorePowerMode> powerModeCalls = <CorePowerMode>[];

  @override
  Stream<CoreEvent> events() => eventsController.stream;

  @override
  Future<SessionHydrationView> hydrate() async {
    if (onHydrate != null) {
      await onHydrate!(eventsController);
    }
    return hydrationResult;
  }

  @override
  Future<List<ServerProfileView>> listServers() async {
    listServersCalls++;
    return hydrationResult.servers;
  }

  @override
  Future<List<ServerIconView>> listServerIcons() async {
    listServerIconsCalls++;
    return hydrationResult.serverIcons;
  }

  @override
  Future<IdentityListView> listIdentities() async => hydrationResult.identities;

  @override
  Future<void> setPowerMode({required CorePowerMode mode}) async {
    powerModeCalls.add(mode);
  }

  @override
  Future<AccessView> access() async => const AccessView();

  @override
  void detachView() {}

  @override
  Future<void> subscribeChannel({required int channelId}) async {
    subscribeChannelCalls++;
  }
}

class _FakeTrayGateway implements DesktopTrayGateway {
  @override
  bool get isSupported => true;

  @override
  void setHandler({
    void Function(DesktopTrayAction action)? onAction,
    void Function(bool available)? onAvailabilityChanged,
    void Function(bool hidden)? onTrayHiddenChanged,
    void Function()? onEngineUnloadCancelled,
  }) {}

  @override
  Future<bool> initialize({
    required bool closeToTray,
    required DesktopTrayMenuState menu,
  }) async => true;

  @override
  Future<void> setCloseToTray(bool enabled) async {}

  @override
  Future<void> updateMenu(DesktopTrayMenuState menu) async {}

  @override
  Future<bool> isAvailable() async => true;

  @override
  Future<bool> canUnloadEngine() async => true;

  @override
  Future<bool> unloadEngine() async => true;

  @override
  Future<void> showWindow() async {}

  @override
  Future<void> quit() async {}
}

CoreVoiceState _defaultVoice({
  bool muted = false,
  bool deafened = false,
  bool away = false,
  bool pttMode = false,
  bool testingMic = false,
  String? message,
}) => CoreVoiceState(
  muted: muted,
  deafened: deafened,
  away: away,
  pttMode: pttMode,
  pttActive: false,
  inputReady: true,
  outputReady: true,
  testingMic: testingMic,
  message: message,
);

SessionHydrationView _sampleHydration({
  CoreSessionState state = const CoreSessionState.connected(
    clientId: 1,
    channelId: 10,
  ),
  String? activeServerId = 'srv-1',
  int connectionEpoch = 3,
  List<CoreMessage> messages = const <CoreMessage>[],
  int latestMessageSeq = 0,
  CorePowerMode powerMode = CorePowerMode.deepSleep,
  int activeTransferCount = 0,
  UiTransientContextView? uiContext,
}) {
  const server = ServerProfileView(
    id: 'srv-1',
    label: 'Guild',
    host: 'ts.example.com',
    port: 9987,
  );
  const channels = <ChannelView>[
    ChannelView(id: 10, parentId: 0, order: 0, name: 'Lobby', description: ''),
    ChannelView(
      id: 20,
      parentId: 0,
      order: 1,
      name: 'Raid Room',
      description: 'Raiding channel',
    ),
  ];
  const clients = <ClientView>[
    ClientView(
      id: 2,
      nickname: 'Bravo',
      uid: 'uid-bravo',
      channelId: 10,
      talkPower: 10,
    ),
    ClientView(
      id: 1,
      nickname: 'Alpha',
      uid: 'uid-self',
      channelId: 10,
      talkPower: 50,
    ),
    ClientView(
      id: 3,
      nickname: 'Charlie',
      uid: 'uid-charlie',
      channelId: 20,
      talkPower: 10,
    ),
  ];
  return SessionHydrationView(
    state: state,
    connectionEpoch: connectionEpoch,
    activeServerId: activeServerId,
    servers: const <ServerProfileView>[server],
    identities: const IdentityListView(
      activeIdentityId: 'default',
      identities: <IdentityView>[
        IdentityView(
          id: 'default',
          nickname: 'Alpha',
          sha1Uid: 'sha1-default',
          sha256Uid: 'sha256-default',
          securityLevel: 8,
          createdAt: 1000,
        ),
      ],
    ),
    connectedIdentityId: state is CoreSessionState_Disconnected
        ? null
        : 'default',
    serverIcons: <ServerIconView>[
      ServerIconView(serverId: 'srv-1', bytes: Uint8List.fromList([1, 2, 3])),
    ],
    channels: channels,
    clients: clients,
    messages: messages,
    latestMessageSeq: latestMessageSeq,
    voice: _defaultVoice(muted: true, pttMode: true),
    speaking: Int32List.fromList([2]),
    selfSpeaking: false,
    streams: const <StreamView>[],
    watchingStreamId: null,
    network: const NetworkTelemetry(
      roundTripMs: 18,
      jitterMs: 2,
      recentFailurePercent: 0,
      probesSent: 5,
      probesFailed: 0,
      connectedSeconds: 60,
      sampledAt: 1700000000000,
    ),
    identityUpgradeTarget: null,
    powerMode: powerMode,
    activeTransferCount: activeTransferCount,
    uiContext: uiContext,
    soundCues: defaultSoundCuesSettings,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    WindowChrome.resetStateForTest();
    debugDefaultTargetPlatformOverride = null;
  });

  group('buildHydratedBootstrapData', () {
    test('computes unread scopes and peers from lastSeenMessageSeq cursor and headless messages', () {
      final hydration = _sampleHydration(
        latestMessageSeq: 15,
        messages: const <CoreMessage>[
          // Already seen before unload -> ignored for unread badges.
          CoreMessage(
            seq: 9,
            from: 'Bravo',
            fromUid: 'uid-bravo',
            fromId: 2,
            message: 'old channel message',
            targetMode: 2,
            targetId: 10,
            peerUid: '',
            at: 1000,
          ),
          CoreMessage(
            seq: 10,
            from: 'Charlie',
            fromUid: 'uid-charlie',
            fromId: 3,
            message: 'seen boundary dm',
            targetMode: 1,
            targetId: 1,
            peerUid: 'uid-charlie',
            at: 2000,
          ),
          // Arrived while headless in server scope (currently active -> not marked unread).
          CoreMessage(
            seq: 11,
            from: 'Bravo',
            fromUid: 'uid-bravo',
            fromId: 2,
            message: 'headless server broadcast',
            targetMode: 3,
            targetId: 0,
            peerUid: '',
            at: 3000,
          ),
          // Arrived while headless in channel scope -> marks ChatScope.channel unread.
          CoreMessage(
            seq: 12,
            from: 'Bravo',
            fromUid: 'uid-bravo',
            fromId: 2,
            message: 'headless channel msg',
            targetMode: 2,
            targetId: 10,
            peerUid: '',
            at: 4000,
          ),
          // Arrived while headless as DM from Charlie -> marks uid-charlie unread.
          CoreMessage(
            seq: 13,
            from: 'Charlie',
            fromUid: 'uid-charlie',
            fromId: 3,
            message: 'headless dm',
            targetMode: 1,
            targetId: 1,
            peerUid: 'uid-charlie',
            at: 5000,
          ),
          // Self message while headless -> never marks unread.
          CoreMessage(
            seq: 14,
            from: 'Alpha',
            fromUid: 'uid-self',
            fromId: 1,
            message: 'self dm',
            targetMode: 1,
            targetId: 2,
            peerUid: 'uid-bravo',
            fromSelf: true,
            at: 6000,
          ),
        ],
        uiContext: UiTransientContextView(
          selectedChannelServerId: 'srv-1',
          selectedChannelId: 20,
          mainTab: 'details',
          chatScope: 3,
          unreadScopes: Int32List(0),
          unreadPeers: const <String>['uid-existing'],
          lastSeenMessageSeq: 10,
          textDrafts: const <ChatDraftEntryView>[],
          networkPanelPinned: true,
        ),
      );

      final data = buildHydratedBootstrapData(hydration);

      expect(data.initialRoute, AppRoutes.workspace);
      expect(data.lastSeenMessageSeq, 15);
      expect(
        data.initialView.unreadScopes,
        equals(<ChatScope>{ChatScope.channel}),
      );
      expect(
        data.initialView.unreadPeers,
        equals(<String>{'uid-existing', 'uid-charlie'}),
      );
      expect(data.initialView.networkPanelPinned, isTrue);
      expect(data.initialView.clients.first.id, 1);
      expect(data.initialView.messages.last.seq, 14);
      expect(data.restoredMainTab, WorkspaceMainTab.details);
      expect(data.restoredSelectedChannel, (serverId: 'srv-1', channelId: 20));
    });

    test('starts unread sets empty when uiContext is null and falls back cleanly on disconnected', () {
      final connectedNoContext = buildHydratedBootstrapData(
        _sampleHydration(
          latestMessageSeq: 5,
          messages: const <CoreMessage>[
            CoreMessage(
              seq: 5,
              from: 'Bravo',
              fromUid: 'uid-bravo',
              fromId: 2,
              message: 'history',
              targetMode: 2,
              targetId: 10,
              peerUid: '',
              at: 1000,
            ),
          ],
          uiContext: null,
        ),
      );
      expect(connectedNoContext.initialRoute, AppRoutes.workspace);
      expect(connectedNoContext.initialView.unreadScopes, isEmpty);
      expect(connectedNoContext.initialView.unreadPeers, isEmpty);
      expect(connectedNoContext.lastSeenMessageSeq, 5);

      final disconnected = buildHydratedBootstrapData(
        _sampleHydration(
          state: const CoreSessionState.disconnected(),
          activeServerId: null,
          uiContext: UiTransientContextView(
            selectedChannelServerId: 'srv-1',
            selectedChannelId: 20,
            mainTab: 'files',
            chatScope: 1,
            directRecipientUid: 'uid-bravo',
            directRecipientId: 2,
            unreadScopes: Int32List.fromList([2]),
            unreadPeers: const ['uid-bravo'],
            lastSeenMessageSeq: 12,
            textDrafts: const [
              ChatDraftEntryView(
                serverId: 'srv-1',
                channelId: 20,
                scope: 2,
                text: 'stale draft',
              ),
            ],
            networkPanelPinned: true,
          ),
        ),
      );
      expect(disconnected.initialRoute, AppRoutes.connect);
      expect(disconnected.initialView.chatScope, ChatScope.server);
      expect(disconnected.initialView.directRecipientUid, isNull);
      expect(disconnected.initialView.unreadScopes, isEmpty);
      expect(disconnected.initialView.unreadPeers, isEmpty);
      expect(disconnected.initialView.networkPanelPinned, isFalse);
      expect(disconnected.restoredSelectedChannel, isNull);
      expect(disconnected.restoredSelectedMember, isNull);
      expect(disconnected.restoredMainTab, WorkspaceMainTab.chat);
      expect(disconnected.restoredChatDrafts, isEmpty);
      expect(disconnected.lastSeenMessageSeq, 12);
    });

    test('restores plain-text drafts capped at 32 with clamped selection offsets and filters mismatched servers', () {
      final drafts = <ChatDraftEntryView>[
        const ChatDraftEntryView(
          serverId: 'srv-other',
          channelId: 99,
          scope: 2,
          text: 'wrong server',
        ),
        const ChatDraftEntryView(
          serverId: 'srv-1',
          channelId: 10,
          scope: 2,
          text: '',
        ),
        for (var i = 0; i < 40; i++)
          ChatDraftEntryView(
            serverId: 'srv-1',
            channelId: 100 + i,
            scope: 2,
            text: 'draft-$i',
            selectionBase: i == 39 ? -5 : -1,
            selectionExtent: i == 39 ? 999 : -1,
          ),
      ];
      final data = buildHydratedBootstrapData(
        _sampleHydration(
          uiContext: UiTransientContextView(
            mainTab: 'chat',
            chatScope: 2,
            unreadScopes: Int32List(0),
            unreadPeers: const <String>[],
            lastSeenMessageSeq: 0,
            textDrafts: drafts,
          ),
        ),
      );

      expect(data.restoredChatDrafts.length, 32);
      expect(
        data.restoredChatDrafts.keys.any((k) => k.serverId == 'srv-other'),
        isFalse,
      );
      expect(
        data.restoredChatDrafts.keys.any((k) => k.channelId == 107),
        isFalse,
      );
      final keptFirst =
          data.restoredChatDrafts[(
            serverId: 'srv-1',
            channelId: 108,
            scope: ChatScope.channel,
            recipientUid: null,
            recipientId: null,
          )];
      expect(keptFirst?.text, 'draft-8');
      expect(keptFirst?.selection, const TextSelection.collapsed(offset: -1));

      final keptLast =
          data.restoredChatDrafts[(
            serverId: 'srv-1',
            channelId: 139,
            scope: ChatScope.channel,
            recipientUid: null,
            recipientId: null,
          )];
      expect(keptLast?.text, 'draft-39');
      expect(keptLast?.selection.baseOffset, 0);
      expect(keptLast?.selection.extentOffset, 'draft-39'.length);
    });
  });

  group('SessionBootstrap capture and SessionController integration', () {
    test('buffers events during hydrate, deduplicates by seq, skips redundant loads, and wakes power mode to foreground', () async {
      final controller = StreamController<CoreEvent>.broadcast();
      addTearDown(controller.close);

      final hydration = _sampleHydration(
        latestMessageSeq: 20,
        powerMode: CorePowerMode.deepSleep,
        messages: const <CoreMessage>[
          CoreMessage(
            seq: 20,
            from: 'Bravo',
            fromUid: 'uid-bravo',
            fromId: 2,
            message: 'already in hydration',
            targetMode: 2,
            targetId: 10,
            peerUid: '',
            at: 1000,
          ),
        ],
        uiContext: UiTransientContextView(
          selectedChannelServerId: 'srv-1',
          selectedChannelId: 20,
          selectedMember: const SelectedMemberContextView(
            serverId: 'srv-1',
            clientId: 2,
            uid: 'uid-bravo',
            snapshot: ClientView(
              id: 2,
              nickname: 'Bravo',
              uid: 'uid-bravo',
              channelId: 10,
            ),
            selectionEpoch: 7,
          ),
          mainTab: 'media',
          chatScope: 3,
          unreadScopes: Int32List(0),
          unreadPeers: const <String>[],
          lastSeenMessageSeq: 19,
          textDrafts: const <ChatDraftEntryView>[
            ChatDraftEntryView(
              serverId: 'srv-1',
              channelId: 20,
              scope: 3,
              text: 'hello after wake',
              selectionBase: 5,
              selectionExtent: 5,
            ),
          ],
        ),
      );

      final core = _FakeCoreSession(
        hydrationResult: hydration,
        eventsController: controller,
        onHydrate: (events) async {
          // Emit duplicate seq=20 and a new seq=21 while hydrate() is in flight.
          events.add(
            const CoreEvent.textMessage(
              seq: 20,
              from: 'Bravo',
              fromUid: 'uid-bravo',
              fromId: 2,
              message: 'already in hydration',
              targetMode: 2,
              targetId: 10,
              peerUid: '',
              at: 1000,
            ),
          );
          events.add(
            const CoreEvent.textMessage(
              seq: 21,
              from: 'Charlie',
              fromUid: 'uid-charlie',
              fromId: 3,
              message: 'buffered during hydrate',
              targetMode: 1,
              targetId: 1,
              peerUid: 'uid-charlie',
              at: 2000,
            ),
          );
          await Future<void>.delayed(Duration.zero);
        },
      );

      final bootstrap = await SessionBootstrap.capture(core, reattached: true);
      addTearDown(bootstrap.dispose);

      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          sessionBootstrapProvider.overrideWithValue(bootstrap),
          initialAppLifecycleStateProvider.overrideWithValue(
            AppLifecycleState.resumed,
          ),
        ],
      );
      addTearDown(container.dispose);

      final view = container.read(sessionViewProvider);
      expect(view.connected, isTrue);
      expect(view.messages.map((m) => m.seq).toList(), equals([20, 21]));
      expect(view.unreadScopes, equals(<ChatScope>{ChatScope.channel}));
      expect(view.unreadPeers, equals(<String>{'uid-charlie'}));
      expect(
        container.read(sessionViewProvider.notifier).lastSeenMessageSeq,
        21,
      );
      expect(core.listServersCalls, 0);
      expect(core.listServerIconsCalls, 0);

      await Future<void>.delayed(Duration.zero);
      expect(
        core.powerModeCalls,
        equals(<CorePowerMode>[CorePowerMode.foreground]),
      );

      // Live duplicate seq=21 is ignored; live seq=22 is appended.
      controller.add(
        const CoreEvent.textMessage(
          seq: 21,
          from: 'Charlie',
          fromUid: 'uid-charlie',
          fromId: 3,
          message: 'duplicate live',
          targetMode: 1,
          targetId: 1,
          peerUid: 'uid-charlie',
          at: 2000,
        ),
      );
      controller.add(
        const CoreEvent.textMessage(
          seq: 22,
          from: 'Bravo',
          fromUid: 'uid-bravo',
          fromId: 2,
          message: 'live after attach',
          targetMode: 3,
          targetId: 0,
          peerUid: '',
          at: 3000,
        ),
      );
      await Future<void>.delayed(Duration.zero);

      final updatedView = container.read(sessionViewProvider);
      expect(
        updatedView.messages.map((m) => m.seq).toList(),
        equals([20, 21, 22]),
      );
      expect(
        container.read(sessionViewProvider.notifier).lastSeenMessageSeq,
        22,
      );

      // Workspace state restores on initial build and resets on subsequent server/epoch changes.
      expect(container.read(selectedChannelProvider), (
        serverId: 'srv-1',
        channelId: 20,
      ));
      expect(container.read(selectedMemberProvider)?.uid, 'uid-bravo');
      expect(container.read(selectedMemberProvider)?.selectionEpoch, 7);
      container
          .read(selectedMemberProvider.notifier)
          .select(
            const ClientView(
              id: 3,
              nickname: 'Charlie',
              uid: 'uid-charlie',
              channelId: 20,
            ),
            serverId: 'srv-1',
          );
      expect(container.read(selectedMemberProvider)?.selectionEpoch, 8);
      expect(container.read(workspaceMainTabProvider), WorkspaceMainTab.media);
      final restoredDraft =
          container.read(workspaceChatDraftsProvider)[(
            serverId: 'srv-1',
            channelId: 20,
            scope: ChatScope.server,
            recipientUid: null,
            recipientId: null,
          )];
      expect(restoredDraft?.text, 'hello after wake');

      // Disconnecting changes activeServerId -> workspace transient state resets cleanly.
      controller.add(
        const CoreEvent.state(state: CoreSessionState.disconnected()),
      );
      await Future<void>.delayed(Duration.zero);

      expect(container.read(selectedChannelProvider), isNull);
      expect(container.read(selectedMemberProvider), isNull);
      expect(container.read(workspaceMainTabProvider), WorkspaceMainTab.chat);
      expect(container.read(workspaceChatDraftsProvider), isEmpty);
    });
  });

  group('Zero-flicker first frame startup', () {
    for (final state in <CoreSessionState>[
      const CoreSessionState.connected(clientId: 1, channelId: 10),
      const CoreSessionState.reconnecting(attempt: 2, delayMs: 2000),
    ]) {
      testWidgets(
        'renders WorkspacePage directly on frame 1 without flashing ConnectPage for $state',
        (tester) async {
          debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
          addTearDown(() => debugDefaultTargetPlatformOverride = null);
          tester.view.physicalSize = const Size(1280, 800);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          var updateCheckCalls = 0;
          final core = _FakeCoreSession(
            hydrationResult: _sampleHydration(
              state: state,
              powerMode: CorePowerMode.deepSleep,
              uiContext: UiTransientContextView(
                selectedChannelServerId: 'srv-1',
                selectedChannelId: 20,
                mainTab: 'chat',
                chatScope: 3,
                unreadScopes: Int32List.fromList([2]),
                unreadPeers: const <String>[],
                lastSeenMessageSeq: 4,
                textDrafts: const <ChatDraftEntryView>[
                  ChatDraftEntryView(
                    serverId: 'srv-1',
                    channelId: 20,
                    scope: 3,
                    text: 'restored plain text draft',
                    selectionBase: 4,
                    selectionExtent: 4,
                  ),
                ],
              ),
            ),
          );
          final bootstrap = await SessionBootstrap.capture(
            core,
            reattached: true,
          );
          addTearDown(bootstrap.dispose);

          final container = ProviderContainer(
            overrides: [
              coreSessionProvider.overrideWithValue(core),
              sessionBootstrapProvider.overrideWithValue(bootstrap),
              desktopTrayGatewayProvider.overrideWithValue(_FakeTrayGateway()),
              preferencesStoreProvider.overrideWithValue(
                PreferencesStore.inMemory(
                  preferences: const SessionPreferences(
                    nickname: 'Alpha',
                    locale: 'en',
                    autoCheckUpdate: true,
                  ),
                ),
              ),
              storePathProvider.overrideWithValue(
                '/tmp/flspeak-bootstrap-test/preferences.json',
              ),
              startupUpdateCheckEnabledProvider.overrideWithValue(true),
              updateCheckClientProvider.overrideWithValue(({
                bool force = false,
              }) async {
                updateCheckCalls++;
                return const UpdateStateView(available: false);
              }),
              initialAppLifecycleStateProvider.overrideWithValue(
                AppLifecycleState.resumed,
              ),
            ],
          );
          addTearDown(container.dispose);

          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: const TsClientApp(),
            ),
          );
          await tester.pump();

          expect(find.byType(ConnectPage), findsNothing);
          expect(find.byType(WorkspaceShell), findsOneWidget);
          expect(find.byType(WorkspacePage), findsOneWidget);
          expect(updateCheckCalls, 0);

          if (state is CoreSessionState_Connected) {
            expect(find.byType(ChatPane), findsOneWidget);
            final chatField = tester.widget<EditableText>(
              find.descendant(
                of: find.byType(ChatPane),
                matching: find.byType(EditableText),
              ),
            );
            expect(chatField.controller.text, 'restored plain text draft');
          }
        },
      );
    }

    testWidgets(
      'renders ConnectPage on frame 1 when reattached session is disconnected',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final core = _FakeCoreSession(
          hydrationResult: _sampleHydration(
            state: const CoreSessionState.disconnected(),
            activeServerId: null,
          ),
        );
        final bootstrap = await SessionBootstrap.capture(
          core,
          reattached: true,
        );
        addTearDown(bootstrap.dispose);

        final container = ProviderContainer(
          overrides: [
            coreSessionProvider.overrideWithValue(core),
            sessionBootstrapProvider.overrideWithValue(bootstrap),
            desktopTrayGatewayProvider.overrideWithValue(_FakeTrayGateway()),
            preferencesStoreProvider.overrideWithValue(
              PreferencesStore.inMemory(
                preferences: const SessionPreferences(
                  nickname: 'Alpha',
                  locale: 'en',
                ),
              ),
            ),
            storePathProvider.overrideWithValue(
              '/tmp/flspeak-bootstrap-test/preferences.json',
            ),
            startupUpdateCheckEnabledProvider.overrideWithValue(false),
            initialAppLifecycleStateProvider.overrideWithValue(
              AppLifecycleState.resumed,
            ),
          ],
        );
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const TsClientApp(),
          ),
        );
        await tester.pump();

        expect(find.byType(ConnectPage), findsOneWidget);
        expect(find.byType(WorkspacePage), findsNothing);
      },
    );

    test('hydrates memberAudio and soundCues into SessionView', () {
      const customCue = CoreSoundCuesSettings(
        enabled: false,
        volumePercent: 45,
        events: CoreSoundCueEventToggles(
          connection: true,
          channel: false,
          poke: true,
          directMessage: true,
          microphone: false,
          speaker: true,
          screenShare: false,
        ),
        customFiles: <CoreSoundCueCustomFile>[
          CoreSoundCueCustomFile(cueId: 'poke', filename: 'poke.wav'),
        ],
      );
      final base = _sampleHydration();
      final hydration = SessionHydrationView(
        state: base.state,
        connectionEpoch: base.connectionEpoch,
        activeServerId: base.activeServerId,
        servers: base.servers,
        identities: base.identities,
        connectedIdentityId: base.connectedIdentityId,
        serverIcons: base.serverIcons,
        channels: base.channels,
        clients: base.clients,
        messages: base.messages,
        latestMessageSeq: base.latestMessageSeq,
        voice: base.voice,
        speaking: base.speaking,
        selfSpeaking: base.selfSpeaking,
        streams: base.streams,
        network: base.network,
        powerMode: base.powerMode,
        activeTransferCount: base.activeTransferCount,
        memberAudio: const <CoreMemberAudioOverride>[
          CoreMemberAudioOverride(
            uid: 'uid-bravo',
            volumeOffsetPercent: 35,
            muted: true,
          ),
        ],
        soundCues: customCue,
      );
      final data = buildHydratedBootstrapData(hydration);
      expect(data.initialView.memberVolumeOffsetFor('uid-bravo'), 35);
      expect(data.initialView.isLocallyMuted('uid-bravo'), isTrue);
      expect(data.initialView.soundCues, customCue);
    });

    test('hydrates screenShareSupported from connected snapshot and resets on disconnect or unsupported reconnect', () async {
      final supportedData = buildHydratedBootstrapData(
        _sampleHydration(
          state: const CoreSessionState.connected(
            clientId: 1,
            channelId: 10,
            screenShareSupported: true,
          ),
        ),
      );
      expect(supportedData.initialView.screenShareSupported, isTrue);

      final unsupportedData = buildHydratedBootstrapData(
        _sampleHydration(
          state: const CoreSessionState.connected(
            clientId: 1,
            channelId: 10,
            screenShareSupported: false,
          ),
        ),
      );
      expect(unsupportedData.initialView.screenShareSupported, isFalse);

      final disconnectedData = buildHydratedBootstrapData(
        _sampleHydration(
          state: const CoreSessionState.disconnected(),
          activeServerId: null,
        ),
      );
      expect(disconnectedData.initialView.screenShareSupported, isFalse);

      final events = StreamController<CoreEvent>.broadcast();
      addTearDown(events.close);
      final core = _FakeCoreSession(
        hydrationResult: _sampleHydration(
          state: const CoreSessionState.connected(
            clientId: 1,
            channelId: 10,
            screenShareSupported: true,
          ),
        ),
        eventsController: events,
      );
      final bootstrap = await SessionBootstrap.capture(core, reattached: true);
      addTearDown(bootstrap.dispose);

      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          sessionBootstrapProvider.overrideWithValue(bootstrap),
          initialAppLifecycleStateProvider.overrideWithValue(
            AppLifecycleState.resumed,
          ),
        ],
      );
      addTearDown(container.dispose);

      expect(container.read(sessionViewProvider).screenShareSupported, isTrue);

      events.add(const CoreEvent.state(state: CoreSessionState.disconnected()));
      await Future<void>.delayed(Duration.zero);
      expect(container.read(sessionViewProvider).screenShareSupported, isFalse);

      events.add(
        const CoreEvent.state(
          state: CoreSessionState.connected(
            clientId: 1,
            channelId: 10,
            screenShareSupported: false,
          ),
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(container.read(sessionViewProvider).screenShareSupported, isFalse);
    });

    test('hydrates multi-identity list, active/connected/upgrading identity IDs, and locked flag', () {
      final base = _sampleHydration(
        state: const CoreSessionState.connected(clientId: 1, channelId: 10),
      );
      final hydrated = buildHydratedBootstrapData(
        SessionHydrationView(
          state: base.state,
          connectionEpoch: base.connectionEpoch,
          activeServerId: base.activeServerId,
          servers: base.servers,
          identities: const IdentityListView(
            activeIdentityId: 'id-main',
            locked: true,
            identities: <IdentityView>[
              IdentityView(
                id: 'id-main',
                nickname: 'Main',
                sha1Uid: 'sha1-main',
                sha256Uid: 'sha256-main',
                securityLevel: 10,
                createdAt: 1000,
              ),
              IdentityView(
                id: 'id-alt',
                nickname: 'Alt',
                sha1Uid: 'sha1-alt',
                sha256Uid: 'sha256-alt',
                securityLevel: 12,
                createdAt: 2000,
              ),
            ],
          ),
          connectedIdentityId: 'id-alt',
          serverIcons: base.serverIcons,
          channels: base.channels,
          clients: base.clients,
          messages: base.messages,
          latestMessageSeq: base.latestMessageSeq,
          voice: base.voice,
          speaking: base.speaking,
          selfSpeaking: base.selfSpeaking,
          streams: base.streams,
          network: base.network,
          identityUpgradeTarget: 15,
          identityUpgradeIdentityId: 'id-alt',
          powerMode: base.powerMode,
          activeTransferCount: base.activeTransferCount,
          soundCues: base.soundCues,
        ),
      );

      expect(hydrated.initialView.identities, hasLength(2));
      expect(hydrated.initialView.activeIdentityId, 'id-main');
      expect(hydrated.initialView.activeIdentity?.nickname, 'Main');
      expect(hydrated.initialView.connectedIdentityId, 'id-alt');
      expect(hydrated.initialView.connectedIdentity?.nickname, 'Alt');
      expect(hydrated.initialView.identityUpgradeTarget, 15);
      expect(hydrated.initialView.identityUpgradeIdentityId, 'id-alt');
      expect(hydrated.initialView.identityStoreLocked, isTrue);

      final disconnected = buildHydratedBootstrapData(
        SessionHydrationView(
          state: const CoreSessionState.disconnected(),
          connectionEpoch: 0,
          activeServerId: null,
          servers: base.servers,
          identities: const IdentityListView(
            activeIdentityId: 'id-main',
            identities: <IdentityView>[
              IdentityView(
                id: 'id-main',
                nickname: 'Main',
                sha1Uid: 'sha1-main',
                sha256Uid: 'sha256-main',
                securityLevel: 10,
                createdAt: 1000,
              ),
            ],
          ),
          connectedIdentityId: 'stale-id',
          serverIcons: base.serverIcons,
          channels: base.channels,
          clients: base.clients,
          messages: base.messages,
          latestMessageSeq: 0,
          voice: base.voice,
          speaking: Int32List(0),
          selfSpeaking: false,
          streams: const [],
          network: null,
          powerMode: CorePowerMode.foreground,
          activeTransferCount: 0,
          soundCues: base.soundCues,
        ),
      );
      expect(disconnected.initialView.connectedIdentityId, isNull);
      expect(disconnected.initialView.activeIdentityId, 'id-main');
    });

    test('SessionBootstrap hydration and resumeEventsAfterEngineUnloadRejected mirror active nickname without disk write', () async {
      final events = StreamController<CoreEvent>.broadcast(sync: true);
      final base = _sampleHydration(
        state: const CoreSessionState.disconnected(),
      );
      final initialHydration = SessionHydrationView(
        state: const CoreSessionState.disconnected(),
        connectionEpoch: 0,
        activeServerId: null,
        servers: base.servers,
        identities: const IdentityListView(
          activeIdentityId: 'id-alt',
          identities: <IdentityView>[
            IdentityView(
              id: 'id-main',
              nickname: 'MainNick',
              sha1Uid: 'sha1-main',
              sha256Uid: 'sha256-main',
              securityLevel: 8,
              createdAt: 1000,
            ),
            IdentityView(
              id: 'id-alt',
              nickname: 'HydratedNick',
              sha1Uid: 'sha1-alt',
              sha256Uid: 'sha256-alt',
              securityLevel: 12,
              createdAt: 2000,
            ),
          ],
        ),
        serverIcons: base.serverIcons,
        channels: const [],
        clients: const [],
        messages: const [],
        latestMessageSeq: 0,
        voice: base.voice,
        speaking: Int32List(0),
        selfSpeaking: false,
        streams: const [],
        network: null,
        powerMode: CorePowerMode.foreground,
        activeTransferCount: 0,
        soundCues: base.soundCues,
      );
      final resumedHydration = SessionHydrationView(
        state: const CoreSessionState.disconnected(),
        connectionEpoch: 0,
        activeServerId: null,
        servers: base.servers,
        identities: const IdentityListView(
          activeIdentityId: 'id-main',
          identities: <IdentityView>[
            IdentityView(
              id: 'id-main',
              nickname: 'ResumedNick',
              sha1Uid: 'sha1-main',
              sha256Uid: 'sha256-main',
              securityLevel: 8,
              createdAt: 1000,
            ),
          ],
        ),
        serverIcons: base.serverIcons,
        channels: const [],
        clients: const [],
        messages: const [],
        latestMessageSeq: 0,
        voice: base.voice,
        speaking: Int32List(0),
        selfSpeaking: false,
        streams: const [],
        network: null,
        powerMode: CorePowerMode.foreground,
        activeTransferCount: 0,
        soundCues: base.soundCues,
      );

      var diskSaves = 0;
      final store = PreferencesStore.inMemory(
        preferences: const SessionPreferences(nickname: 'StaleNick'),
        ffiSaver: ({required String uiJson, bool? noiseSuppression}) async {
          diskSaves++;
          return uiJson;
        },
      );
      final core = _FakeCoreSession(
        hydrationResult: resumedHydration,
        eventsController: events,
      );
      final bootstrap = SessionBootstrap.fromHydration(
        initialHydration,
        reattached: true,
      );
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          preferencesStoreProvider.overrideWithValue(store),
          sessionBootstrapProvider.overrideWithValue(bootstrap),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await events.close();
      });

      // Pre-read preferencesProvider before sessionViewProvider initializes.
      expect(container.read(preferencesProvider).nickname, 'StaleNick');
      container.read(sessionViewProvider);
      await Future<void>.delayed(Duration.zero);

      expect(container.read(preferencesProvider).nickname, 'HydratedNick');
      expect(diskSaves, 0);

      // Suspend and resume after rejected engine unload: mirrors resumed active nickname.
      final controller = container.read(sessionViewProvider.notifier);
      await controller.suspendEventsForEngineUnload();
      await controller.resumeEventsAfterEngineUnloadRejected();
      expect(container.read(preferencesProvider).nickname, 'ResumedNick');
      expect(diskSaves, 0);
    });
  });
}
