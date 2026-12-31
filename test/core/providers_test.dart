import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' show Locale;

import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flspeak/core/audio_selection.dart';
import 'package:flspeak/core/models.dart';
import 'package:flspeak/core/notices.dart';
import 'package:flspeak/core/platform/android_audio_permission.dart';
import 'package:flspeak/core/platform/android_audio_routing.dart';
import 'package:flspeak/core/platform/android_session_service.dart';
import 'package:flspeak/core/preferences.dart';
import 'package:flspeak/core/providers.dart';
import 'package:flspeak/core/session_bootstrap.dart';
import 'package:flspeak/core/stream_publisher.dart';
import 'package:flspeak/l10n/app_localizations.dart';

class _Core extends Fake implements CoreSession {
  _Core(this.eventsController);

  final StreamController<CoreEvent> eventsController;
  final sent = <({int mode, int target, String text})>[];
  bool fail = false;
  final kicks =
      <
        ({
          String uid,
          int clientId,
          int channelId,
          KickTarget target,
          String reason,
          int epoch,
        })
      >[];
  @override
  Future<void> kick({
    required String uid,
    required int clientId,
    required int channelId,
    required KickTarget target,
    required String reason,
    required int connectionEpoch,
  }) async {
    if (fail) throw const CoreError.connection(message: 'kick rejected');
    kicks.add((
      uid: uid,
      clientId: clientId,
      channelId: channelId,
      target: target,
      reason: reason,
      epoch: connectionEpoch,
    ));
  }

  final pokes = <({int id, String message})>[];
  final groupUpdates =
      <
        ({
          String uid,
          int clientId,
          int groupId,
          int channelId,
          GroupKind kind,
          bool enabled,
        })
      >[];
  @override
  Future<void> setMemberGroup({
    required String uid,
    required int clientId,
    required int groupId,
    required int channelId,
    required GroupKind kind,
    required bool enabled,
  }) async {
    if (fail) throw const CoreError.connection(message: 'group rejected');
    groupUpdates.add((
      uid: uid,
      clientId: clientId,
      groupId: groupId,
      channelId: channelId,
      kind: kind,
      enabled: enabled,
    ));
  }

  @override
  Future<int> downloadFile({
    required String remotePath,
    required String localPath,
    required int channelId,
    String? password,
  }) async {
    eventsController.add(const CoreEvent.transferFinished(id: 55));
    return 55;
  }

  @override
  Future<void> poke({required int clientId, required String message}) async {
    if (fail) throw const CoreError.connection(message: 'poke rejected');
    pokes.add((id: clientId, message: message));
  }

  int accessCalls = 0;
  int memberGroupsCalls = 0;
  int moveCalls = 0;
  int requestSnapshotCalls = 0;
  final subscribedChannels = <int>[];

  @override
  Future<void> subscribeChannel({required int channelId}) async {
    subscribedChannels.add(channelId);
  }

  @override
  Future<void> moveToChannel({
    required int clientId,
    required int channelId,
    String? password,
  }) async {
    if (fail) throw const CoreError.connection(message: 'move rejected');
    moveCalls++;
  }

  @override
  Future<void> requestSnapshot() async {
    if (fail) throw const CoreError.connection(message: 'snapshot rejected');
    requestSnapshotCalls++;
  }

  @override
  Future<AccessView> access() async {
    accessCalls++;
    return const AccessView(
      kickChannelPower: 10,
      kickServerPower: 10,
      canKickChannel: true,
      canKickServer: true,
    );
  }

  @override
  Future<List<MemberGroupView>> memberGroups({
    required String uid,
    int? clientId,
  }) async {
    memberGroupsCalls++;
    return const [];
  }

  final queriedPeers = <int>[];
  final fetchedBotCommands = <({int targetClid, String targetUid})>[];
  final fetchedWebPanels = <({int targetClid, String targetUid})>[];

  @override
  Future<void> queryPeerIdentity({required int targetClid}) async {
    if (fail) throw const CoreError.connection(message: 'query rejected');
    queriedPeers.add(targetClid);
  }

  @override
  Future<void> fetchBotCommands({
    required int targetClid,
    required String targetUid,
  }) async {
    if (fail) throw const CoreError.connection(message: 'commands rejected');
    fetchedBotCommands.add((targetClid: targetClid, targetUid: targetUid));
  }

  @override
  Future<void> fetchWebPanel({
    required int targetClid,
    required String targetUid,
  }) async {
    if (fail) throw const CoreError.connection(message: 'panel rejected');
    fetchedWebPanels.add((targetClid: targetClid, targetUid: targetUid));
  }

  @override
  Stream<CoreEvent> events() => eventsController.stream;
  @override
  Future<List<ServerProfileView>> listServers() async => [];
  @override
  Future<List<ServerIconView>> listServerIcons() async => const [];
  @override
  Future<IdentityListView> listIdentities() async =>
      const IdentityListView(activeIdentityId: '', identities: []);
  @override
  Future<void> sendText({
    required int targetMode,
    required int targetId,
    required String message,
  }) async {
    if (fail) throw const CoreError.connection(message: 'rejected');
    sent.add((mode: targetMode, target: targetId, text: message));
  }
}

class _ConcurrentCore extends _Core {
  _ConcurrentCore(super.eventsController);
  final disconnected = Completer<void>();
  final configured = Completer<void>();
  final muted = Completer<void>();
  @override
  Future<void> disconnect() => disconnected.future;
  @override
  Future<void> setAutoReconnect({required bool enabled}) => configured.future;
  @override
  Future<void> setMuted({required bool muted}) => this.muted.future;
}

class _SwitchCore extends _Core {
  _SwitchCore(super.eventsController) {
    disconnectReply.future.ignore();
  }
  final calls = <String>[];
  final disconnectReply = Completer<void>();
  final connectReply = Completer<void>();
  @override
  Future<void> disconnect() {
    calls.add('disconnect');
    return disconnectReply.future;
  }

  @override
  Future<void> connect({
    required String id,
    required String nickname,
    ConnectAuthOptionsView? options,
  }) {
    calls.add('connect:$id');
    if (calls.length == 1) {
      return Future.error(
        const CoreError.connection(message: 'already connected'),
      );
    }
    return connectReply.future;
  }
}

class _ConnectedSession extends SessionController {
  @override
  SessionView build() => super.build().copyWith(
    state: const CoreSessionState.connected(clientId: 1, channelId: 5),
    activeServerId: 'server-a',
    connectionEpoch: 1,
    channels: const [
      ChannelView(id: 5, parentId: 0, name: 'A', description: ''),
    ],
    clients: const [
      ClientView(id: 1, nickname: 'Alice', uid: 'me', channelId: 5),
    ],
  );
}

class _LateServersCore extends _Core {
  _LateServersCore(super.eventsController);
  final initialServers = Completer<List<ServerProfileView>>();
  @override
  Future<List<ServerProfileView>> listServers() => initialServers.future;
}

void main() {
  test('resolveDisplayVersion prefers non-empty override and falls back to baseVersion', () {
    expect(
      resolveDisplayVersion(
        overrideVersion: ' 0.2.15-nightly.20261231.abc1234 ',
        baseVersion: '0.2.15',
      ),
      '0.2.15-nightly.20261231.abc1234',
    );
    expect(
      resolveDisplayVersion(overrideVersion: '', baseVersion: '0.2.15'),
      '0.2.15',
    );
    expect(
      resolveDisplayVersion(overrideVersion: '   ', baseVersion: '0.2.15'),
      '0.2.15',
    );
  });

  test('network telemetry clears on reconnect and ignores samples while disconnected', () async {
    final events = StreamController<CoreEvent>.broadcast(sync: true);
    final container = ProviderContainer(
      overrides: [coreSessionProvider.overrideWithValue(_Core(events))],
    );
    addTearDown(() async {
      container.dispose();
      await events.close();
    });
    container.read(sessionViewProvider);
    const telemetry = NetworkTelemetry(
      roundTripMs: 25,
      recentFailurePercent: 0,
      probesSent: 1,
      probesFailed: 0,
      connectedSeconds: 5,
      sampledAt: 100,
    );
    events.add(
      const CoreEvent.state(
        state: CoreSessionState.connected(clientId: 1, channelId: 1),
      ),
    );
    events.add(const CoreEvent.network(telemetry: telemetry));
    expect(container.read(sessionViewProvider).network, telemetry);
    container.read(sessionViewProvider.notifier).setNetworkPanelPinned(true);
    expect(container.read(sessionViewProvider).networkPanelPinned, isTrue);
    events.add(
      const CoreEvent.state(
        state: CoreSessionState.reconnecting(attempt: 1, delayMs: 1000),
      ),
    );
    expect(container.read(sessionViewProvider).network, isNull);
    expect(container.read(sessionViewProvider).networkPanelPinned, isFalse);
    events.add(const CoreEvent.network(telemetry: telemetry));
    expect(container.read(sessionViewProvider).network, isNull);
  });
  test(
    'events queued before the reset cannot adopt the pending server profile',
    () async {
      final events = StreamController<CoreEvent>.broadcast(sync: true);
      final core = _SwitchCore(events);
      final container = ProviderContainer(
        overrides: [coreSessionProvider.overrideWithValue(core)],
      );
      addTearDown(() async {
        container.dispose();
        await events.close();
      });
      final attempt = container
          .read(sessionViewProvider.notifier)
          .connect(id: 'server-b', nickname: 'Alice');
      events.add(const CoreEvent.state(state: CoreSessionState.connecting()));
      events.add(
        const CoreEvent.state(
          state: CoreSessionState.reconnecting(attempt: 1, delayMs: 1000),
        ),
      );
      events.add(
        const CoreEvent.state(
          state: CoreSessionState.connected(clientId: 1, channelId: 5),
        ),
      );
      expect(container.read(sessionViewProvider).activeServerId, isNull);
      core.disconnectReply.complete();
      events.add(const CoreEvent.state(state: CoreSessionState.disconnected()));
      await Future<void>.value();
      events.add(const CoreEvent.state(state: CoreSessionState.connecting()));
      core.connectReply.complete();
      expect(await attempt, isTrue);
      events.add(
        const CoreEvent.state(
          state: CoreSessionState.connected(clientId: 2, channelId: 9),
        ),
      );
      expect(container.read(sessionViewProvider).activeServerId, 'server-b');
    },
  );

  test(
    'startup retries retain their requested server after the first API failure',
    () async {
      final events = StreamController<CoreEvent>.broadcast(sync: true);
      final core = _SwitchCore(events);
      final container = ProviderContainer(
        overrides: [coreSessionProvider.overrideWithValue(core)],
      );
      addTearDown(() async {
        container.dispose();
        await events.close();
      });
      final attempt = container
          .read(sessionViewProvider.notifier)
          .connect(id: 'server-b', nickname: 'Alice');
      expect(core.calls, ['disconnect']);
      core.disconnectReply.complete();
      events.add(const CoreEvent.state(state: CoreSessionState.disconnected()));
      await Future<void>.value();
      events.add(const CoreEvent.state(state: CoreSessionState.connecting()));
      events.add(const CoreEvent.state(state: CoreSessionState.disconnected()));
      core.connectReply.completeError(
        const CoreError.connection(message: 'first attempt timed out'),
      );
      expect(await attempt, isFalse);
      events.add(
        const CoreEvent.state(
          state: CoreSessionState.reconnecting(attempt: 1, delayMs: 1000),
        ),
      );
      expect(container.read(sessionViewProvider).activeServerId, 'server-b');
      events.add(
        const CoreEvent.state(
          state: CoreSessionState.connected(clientId: 1, channelId: 5),
        ),
      );
      expect(container.read(sessionViewProvider).activeServerId, 'server-b');
    },
  );

  test('identity notices follow the selected English locale', () async {
    final events = StreamController<CoreEvent>.broadcast(sync: true);
    final container = ProviderContainer(
      overrides: [
        coreSessionProvider.overrideWithValue(_Core(events)),
        preferencesStoreProvider.overrideWithValue(
          PreferencesStore.inMemory(
            preferences: const SessionPreferences(
              nickname: 'Test',
              locale: 'en',
            ),
          ),
        ),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await events.close();
    });
    final en = lookupAppLocalizations(const Locale('en'));
    container.read(sessionViewProvider);
    events.add(
      const CoreEvent.identityUpgrade(identityId: 'default', from: 8, to: 13),
    );
    expect(
      container.read(noticeCenterProvider).first.message,
      en.identityUpgrading(13),
    );
    events.add(
      const CoreEvent.identityUpgraded(identityId: 'default', level: 13),
    );
    expect(
      container.read(noticeCenterProvider).first.message,
      en.identityUpgraded(13),
    );
  });

  test(
    'choosing the live server preserves its snapshot and does not reconnect',
    () async {
      final events = StreamController<CoreEvent>.broadcast(sync: true);
      final core = _SwitchCore(events);
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          sessionViewProvider.overrideWith(_ConnectedSession.new),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await events.close();
      });
      expect(
        await container
            .read(sessionViewProvider.notifier)
            .connect(id: 'server-a', nickname: 'Alice'),
        isTrue,
      );
      expect(core.calls, isEmpty);
      expect(container.read(sessionViewProvider).channels, hasLength(1));
    },
  );

  test(
    'a failed replacement connection does not retain a live server label',
    () async {
      final events = StreamController<CoreEvent>.broadcast(sync: true);
      final core = _SwitchCore(events);
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          sessionViewProvider.overrideWith(_ConnectedSession.new),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await events.close();
      });
      final switching = container
          .read(sessionViewProvider.notifier)
          .connect(id: 'server-b', nickname: 'Alice');
      core.disconnectReply.complete();
      events.add(const CoreEvent.state(state: CoreSessionState.disconnected()));
      await Future<void>.value();
      core.connectReply.completeError(
        const CoreError.connection(message: 'replacement rejected'),
      );
      expect(await switching, isFalse);
      expect(container.read(sessionViewProvider).connected, isFalse);
      expect(container.read(sessionViewProvider).activeServerId, isNull);
    },
  );

  test('server switching disconnects first and uses ordered state events for the active profile', () async {
    final events = StreamController<CoreEvent>.broadcast(sync: true);
    final core = _SwitchCore(events);
    final container = ProviderContainer(
      overrides: [
        coreSessionProvider.overrideWithValue(core),
        sessionViewProvider.overrideWith(_ConnectedSession.new),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await events.close();
    });
    final controller = container.read(sessionViewProvider.notifier);
    final switching = controller.connect(id: 'server-b', nickname: 'Alice');
    expect(core.calls, ['disconnect']);
    expect(container.read(sessionViewProvider).activeServerId, 'server-a');
    expect(container.read(sessionViewProvider).channels, hasLength(1));
    expect(
      await controller.connect(id: 'server-c', nickname: 'Alice'),
      isFalse,
    );
    core.disconnectReply.complete();
    await Future<void>.value();
    expect(core.calls, ['disconnect', 'connect:server-b']);
    events.add(
      const CoreEvent.state(
        state: CoreSessionState.reconnecting(attempt: 1, delayMs: 1000),
      ),
    );
    events.add(
      const CoreEvent.state(
        state: CoreSessionState.connected(clientId: 1, channelId: 6),
      ),
    );
    expect(container.read(sessionViewProvider).activeServerId, 'server-a');
    events.add(const CoreEvent.state(state: CoreSessionState.disconnected()));
    expect(container.read(sessionViewProvider).activeServerId, isNull);
    expect(container.read(sessionViewProvider).busy, isTrue);
    events.add(const CoreEvent.state(state: CoreSessionState.connecting()));
    expect(container.read(sessionViewProvider).activeServerId, 'server-b');
    core.connectReply.complete();
    expect(await switching, isTrue);
    events.add(
      const CoreEvent.state(
        state: CoreSessionState.connected(clientId: 2, channelId: 9),
      ),
    );
    expect(container.read(sessionViewProvider).activeServerId, 'server-b');
    expect(container.read(sessionViewProvider).connectionEpoch, 3);
  });

  test('failed disconnect aborts a server switch without relabelling the live connection', () async {
    final events = StreamController<CoreEvent>.broadcast(sync: true);
    final core = _SwitchCore(events);
    final container = ProviderContainer(
      overrides: [
        coreSessionProvider.overrideWithValue(core),
        sessionViewProvider.overrideWith(_ConnectedSession.new),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await events.close();
    });
    final switching = container
        .read(sessionViewProvider.notifier)
        .connect(id: 'server-b', nickname: 'Alice');
    core.disconnectReply.completeError(
      const CoreError.connection(message: 'disconnect failed'),
    );
    expect(await switching, isFalse);
    expect(core.calls, ['disconnect']);
    expect(container.read(sessionViewProvider).activeServerId, 'server-a');
  });

  test(
    'connect failure records failureSeq and emits a single formatted notice',
    () async {
      final events = StreamController<CoreEvent>.broadcast(sync: true);
      final core = _SwitchCore(events);
      final container = ProviderContainer(
        overrides: [coreSessionProvider.overrideWithValue(core)],
      );
      addTearDown(() async {
        container.dispose();
        await events.close();
      });
      container.read(sessionViewProvider);
      final connecting = container
          .read(sessionViewProvider.notifier)
          .connect(id: 'server-b', nickname: 'Alice');
      core.disconnectReply.complete();
      await Future<void>.value();
      core.connectReply.completeError(
        const CoreError.connection(message: '连接超时'),
      );
      expect(await connecting, isFalse);
      expect(container.read(sessionViewProvider).failureSeq, 1);
      final notices = container.read(noticeCenterProvider);
      expect(notices, hasLength(1));
      expect(
        notices.single.message,
        lookupAppLocalizations(const Locale('en')).noticeConnectFailed,
      );
    },
  );

  test('an operation failure preserves a connected snapshot and does not report a connection failure', () async {
    final events = StreamController<CoreEvent>.broadcast(sync: true);
    final container = ProviderContainer(
      overrides: [
        coreSessionProvider.overrideWithValue(_Core(events)),
        sessionViewProvider.overrideWith(_ConnectedSession.new),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await events.close();
    });
    container.read(sessionViewProvider);
    events.add(const CoreEvent.failed(message: 'session.history_write_failed'));
    final view = container.read(sessionViewProvider);
    expect(view.connected, isTrue);
    expect(view.channels, hasLength(1));
    expect(view.clients, hasLength(1));
    expect(view.failureSeq, 0);
    expect(
      container.read(noticeCenterProvider).single.message,
      lookupAppLocalizations(const Locale('en')).noticeHistoryWriteFailed,
    );
  });

  test(
    'an old initial server list cannot overwrite a newer server event',
    () async {
      final events = StreamController<CoreEvent>.broadcast(sync: true);
      final core = _LateServersCore(events);
      final container = ProviderContainer(
        overrides: [coreSessionProvider.overrideWithValue(core)],
      );
      addTearDown(() async {
        container.dispose();
        await events.close();
      });
      container.read(sessionViewProvider);
      events.add(
        const CoreEvent.servers(
          profiles: [
            ServerProfileView(
              id: 'new',
              label: 'New',
              host: 'new.example.com',
              port: 9987,
            ),
          ],
        ),
      );
      core.initialServers.complete([]);
      await Future<void>.value();
      expect(container.read(sessionViewProvider).servers.single.id, 'new');
    },
  );

  test('reconnecting clears speaking indicators and levels without dropping the server target', () async {
    final events = StreamController<CoreEvent>.broadcast(sync: true);
    final container = ProviderContainer(
      overrides: [
        coreSessionProvider.overrideWithValue(_Core(events)),
        sessionViewProvider.overrideWith(_ConnectedSession.new),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await events.close();
    });
    final controller = container.read(sessionViewProvider.notifier);
    final levels = <VoiceLevels>[];
    final subscription = controller.levels.listen(levels.add);
    addTearDown(subscription.cancel);
    events.add(const CoreEvent.levels(mic: 1, received: 1));
    events.add(const CoreEvent.selfSpeaking(speaking: true));
    events.add(CoreEvent.speaking(clientIds: Int32List.fromList([1])));
    events.add(
      const CoreEvent.state(
        state: CoreSessionState.reconnecting(attempt: 1, delayMs: 1000),
      ),
    );
    await Future<void>.delayed(Duration.zero);
    final view = container.read(sessionViewProvider);
    expect(view.activeServerId, 'server-a');
    expect(view.selfSpeaking, isFalse);
    expect(view.speaking, isEmpty);
    expect(levels.last, VoiceLevels.silent);
  });

  test('late voice failures do not read a disposed provider', () async {
    final events = StreamController<CoreEvent>.broadcast(sync: true);
    final core = _ConcurrentCore(events);
    final container = ProviderContainer(
      overrides: [coreSessionProvider.overrideWithValue(core)],
    );
    final command = container.read(sessionViewProvider.notifier).setMuted(true);
    container.dispose();
    core.muted.completeError(
      const CoreError.connection(message: 'late failure'),
    );
    await command;
    await events.close();
  });

  test('busy stays set until all concurrent commands have finished', () async {
    final events = StreamController<CoreEvent>.broadcast(sync: true);
    final core = _ConcurrentCore(events);
    final container = ProviderContainer(
      overrides: [coreSessionProvider.overrideWithValue(core)],
    );
    addTearDown(() async {
      container.dispose();
      await events.close();
    });
    final controller = container.read(sessionViewProvider.notifier);
    final disconnect = controller.disconnect();
    final configure = controller.setAutoReconnect(false);
    core.configured.complete();
    await configure;
    expect(container.read(sessionViewProvider).busy, isTrue);
    core.disconnected.complete();
    await disconnect;
    expect(container.read(sessionViewProvider).busy, isFalse);
  });

  test('levels do not change the session snapshot; in-flight metrics are dropped after disconnect', () async {
    final events = StreamController<CoreEvent>.broadcast(sync: true);
    final container = ProviderContainer(
      overrides: [coreSessionProvider.overrideWithValue(_Core(events))],
    );
    addTearDown(() async {
      container.dispose();
      await events.close();
    });
    final controller = container.read(sessionViewProvider.notifier);
    final received = <VoiceLevels>[];
    final subscription = controller.levels.listen(received.add);
    addTearDown(subscription.cancel);
    events.add(
      const CoreEvent.state(
        state: CoreSessionState.connected(clientId: 1, channelId: 5),
      ),
    );
    final before = container.read(sessionViewProvider);
    events.add(const CoreEvent.levels(mic: 0.9, received: 0.6));
    expect(identical(container.read(sessionViewProvider), before), isTrue);
    await Future<void>.value();
    expect(received.last.mic, 0.9);
    events.add(const CoreEvent.state(state: CoreSessionState.disconnected()));
    await Future<void>.value();
    expect(received.last, VoiceLevels.silent);
    final count = received.length;
    events.add(const CoreEvent.levels(mic: 1, received: 1));
    await Future<void>.value();
    expect(received.length, count);
  });

  test('kick preserves UID and native epoch, rejects moved/offline/self targets and retains members on refusal', () async {
    const peer = ClientView(id: 2, nickname: 'Peer', uid: 'peer', channelId: 5);
    const myself = ClientView(
      id: 1,
      nickname: 'Alice',
      uid: 'self',
      channelId: 5,
    );
    final events = StreamController<CoreEvent>.broadcast(sync: true);
    final core = _Core(events);
    final container = ProviderContainer(
      overrides: [coreSessionProvider.overrideWithValue(core)],
    );
    addTearDown(() async {
      container.dispose();
      await events.close();
    });
    final controller = container.read(sessionViewProvider.notifier);
    events.add(
      const CoreEvent.state(
        state: CoreSessionState.connected(clientId: 1, channelId: 5),
      ),
    );
    events.add(
      const CoreEvent.snapshot(
        channels: [],
        clients: [
          ClientView(id: 1, nickname: 'Alice', uid: 'self', channelId: 5),
          ClientView(id: 2, nickname: 'Peer', uid: 'peer', channelId: 5),
        ],
      ),
    );
    expect(
      await controller.kickClient(myself, KickTarget.server, '', 42),
      isFalse,
    );
    expect(
      await controller.kickClient(
        peer,
        KickTarget.channel,
        '  reason | test  ',
        42,
      ),
      isTrue,
    );
    expect(core.kicks.single, (
      uid: 'peer',
      clientId: 2,
      channelId: 5,
      target: KickTarget.channel,
      reason: 'reason | test',
      epoch: 42,
    ));
    events.add(
      const CoreEvent.clientMoved(
        client: ClientView(id: 2, nickname: 'Peer', uid: 'peer', channelId: 9),
      ),
    );
    expect(
      await controller.kickClient(peer, KickTarget.channel, '', 42),
      isFalse,
    );
    core.fail = true;
    expect(
      await controller.kickClient(peer, KickTarget.server, '', 42),
      isFalse,
    );
    expect(
      container
          .read(sessionViewProvider)
          .clients
          .any((peer) => peer.uid == 'peer'),
      isTrue,
    );
    expect(
      container
          .read(noticeCenterProvider)
          .any(
            (notice) => notice.message.contains(
              lookupAppLocalizations(const Locale('en')).noticeConnectFailed,
            ),
          ),
      isTrue,
    );
    core.fail = false;
    expect(
      await controller.kickClient(peer, KickTarget.server, '', 42),
      isTrue,
    );
    expect(core.kicks.last.target, KickTarget.server);
    events.add(const CoreEvent.clientLeft(id: 2));
    expect(
      await controller.kickClient(peer, KickTarget.server, '', 42),
      isFalse,
    );
    expect(core.kicks, hasLength(2));
  });

  test(
    'kick selects the exact connection when an identity has multiple clients',
    () async {
      const first = ClientView(
        id: 2,
        nickname: 'First',
        uid: 'shared',
        channelId: 5,
      );
      const selected = ClientView(
        id: 3,
        nickname: 'Selected',
        uid: 'shared',
        channelId: 9,
      );
      final events = StreamController<CoreEvent>.broadcast(sync: true);
      final core = _Core(events);
      final container = ProviderContainer(
        overrides: [coreSessionProvider.overrideWithValue(core)],
      );
      addTearDown(() async {
        container.dispose();
        await events.close();
      });
      final controller = container.read(sessionViewProvider.notifier);
      events.add(
        const CoreEvent.state(
          state: CoreSessionState.connected(clientId: 1, channelId: 5),
        ),
      );
      events.add(
        const CoreEvent.snapshot(channels: [], clients: [first, selected]),
      );
      expect(
        await controller.kickClient(selected, KickTarget.server, '', 42),
        isTrue,
      );
      expect(core.kicks.single.clientId, 3);
      events.add(const CoreEvent.clientLeft(id: 3));
      events.add(
        const CoreEvent.clientJoined(
          client: ClientView(
            id: 3,
            nickname: 'Other',
            uid: 'other',
            channelId: 9,
            isStreaming: false,
          ),
        ),
      );
      expect(
        await controller.kickClient(selected, KickTarget.server, '', 42),
        isFalse,
      );
      expect(core.kicks, hasLength(1));
    },
  );

  test('download completion arriving before the API reply is retained even without a start event', () async {
    final events = StreamController<CoreEvent>.broadcast(sync: true);
    final container = ProviderContainer(
      overrides: [coreSessionProvider.overrideWithValue(_Core(events))],
    );
    addTearDown(() async {
      container.dispose();
      await events.close();
    });
    final result = await container
        .read(sessionViewProvider.notifier)
        .downloadChannelFile(5, '/fixture', '/tmp/fixture')
        .timeout(const Duration(seconds: 1));
    expect(result, isTrue);
    expect(container.read(sessionViewProvider).transfers[55]!.finished, isTrue);
  });

  test('private recipient uses current UID mapping and cannot fall back to another client', () async {
    final events = StreamController<CoreEvent>.broadcast(sync: true);
    final core = _Core(events);
    final container = ProviderContainer(
      overrides: [coreSessionProvider.overrideWithValue(core)],
    );
    addTearDown(() async {
      container.dispose();
      await events.close();
    });
    final controller = container.read(sessionViewProvider.notifier);
    core.eventsController.add(
      const CoreEvent.state(
        state: CoreSessionState.connected(clientId: 1, channelId: 7),
      ),
    );
    core.eventsController.add(
      const CoreEvent.snapshot(
        channels: [],
        clients: [
          ClientView(id: 1, nickname: 'Self', uid: 'self', channelId: 7),
          ClientView(id: 2, nickname: 'Peer', uid: 'peer', channelId: 7),
        ],
      ),
    );
    controller.selectDirectRecipient('peer');
    expect(container.read(sessionViewProvider).directRecipientUid, 'peer');
    expect(await controller.sendMessage('hello'), isTrue);
    expect(core.sent.single, (mode: 1, target: 2, text: 'hello'));
    expect(await controller.pokeClient('peer', 'poke body'), isTrue);
    expect(core.pokes.single, (id: 2, message: 'poke body'));
    events.add(const CoreEvent.poked(from: 'Peer', message: 'incoming poke'));
    expect(
      container
          .read(noticeCenterProvider)
          .any(
            (notice) =>
                notice.message.contains('incoming poke') &&
                notice.message.contains('Peer'),
          ),
      isTrue,
    );
    final oldSender = controller.prepareMessageSender();
    controller.selectChatScope(ChatScope.channel);
    expect(await oldSender('must not become a channel message'), isFalse);
    expect(core.sent, hasLength(1));
    controller.selectDirectRecipient('peer');
    core.eventsController.add(const CoreEvent.clientLeft(id: 2));
    core.eventsController.add(
      const CoreEvent.clientJoined(
        client: ClientView(
          id: 2,
          nickname: 'Other',
          uid: 'other',
          channelId: 7,
          isStreaming: false,
        ),
      ),
    );
    expect(await controller.sendMessage('must not reach Other'), isFalse);
    expect(await controller.pokeClient('peer', 'must not poke Other'), isFalse);
    expect(core.pokes, hasLength(1));
    expect(core.sent, hasLength(1));
    core.eventsController.add(
      const CoreEvent.clientJoined(
        client: ClientView(
          id: 3,
          nickname: 'Peer',
          uid: 'peer',
          channelId: 7,
          isStreaming: false,
        ),
      ),
    );
    expect(await controller.sendMessage('new client id'), isTrue);
    expect(core.sent.last.target, 3);
    core.fail = true;
    expect(await controller.pokeClient('peer', 'rejected'), isFalse);
    expect(core.pokes, hasLength(1));
    expect(await controller.sendMessage('rejected'), isFalse);
    core.eventsController.add(
      const CoreEvent.state(state: CoreSessionState.disconnected()),
    );
    final view = container.read(sessionViewProvider);
    expect(view.directRecipientUid, isNull);
    expect(view.chatScope, ChatScope.server);
    expect(await controller.sendMessage('offline'), isFalse);
  });

  test('shared-identity clones target the exact client id for direct messages, pokes, and group updates', () async {
    final events = StreamController<CoreEvent>.broadcast(sync: true);
    final core = _Core(events);
    final container = ProviderContainer(
      overrides: [coreSessionProvider.overrideWithValue(core)],
    );
    addTearDown(() async {
      container.dispose();
      await events.close();
    });
    final controller = container.read(sessionViewProvider.notifier);
    events.add(
      const CoreEvent.state(
        state: CoreSessionState.connected(clientId: 1, channelId: 7),
      ),
    );
    events.add(
      const CoreEvent.snapshot(
        channels: [],
        clients: [
          ClientView(id: 1, nickname: 'Self', uid: 'self', channelId: 7),
          ClientView(id: 2, nickname: 'CloneA', uid: 'shared', channelId: 7),
          ClientView(id: 3, nickname: 'CloneB', uid: 'shared', channelId: 7),
          ClientView(id: 4, nickname: 'SelfClone', uid: 'self', channelId: 7),
        ],
      ),
    );
    controller.selectDirectRecipient('shared', clientId: 3);
    expect(container.read(sessionViewProvider).directRecipient?.id, 3);
    expect(await controller.sendMessage('reply to B'), isTrue);
    expect(core.sent.last, (mode: 1, target: 3, text: 'reply to B'));

    controller.selectDirectRecipient('self', clientId: 4);
    expect(container.read(sessionViewProvider).directRecipient?.id, 4);
    expect(await controller.sendMessage('reply to self clone'), isTrue);
    expect(core.sent.last, (mode: 1, target: 4, text: 'reply to self clone'));

    expect(
      await controller.pokeClient('shared', 'poke B', clientId: 3),
      isTrue,
    );
    expect(core.pokes.single, (id: 3, message: 'poke B'));

    const group = MemberGroupView(
      channelId: 7,
      id: 9,
      name: 'Voice',
      kind: GroupKind.channel,
      member: false,
      canAdd: true,
      canRemove: true,
    );
    expect(
      await controller.setMemberGroup('shared', group, true, clientId: 3),
      isTrue,
    );
    expect(core.groupUpdates.single.clientId, 3);
  });

  test('empty poked event omits trailing colon while non-empty poke preserves message', () async {
    final events = StreamController<CoreEvent>.broadcast(sync: true);
    final core = _Core(events);
    final container = ProviderContainer(
      overrides: [
        coreSessionProvider.overrideWithValue(core),
        appLocalizationsProvider.overrideWithValue(
          lookupAppLocalizations(const Locale('en')),
        ),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await events.close();
    });
    container.read(sessionViewProvider);

    events.add(const CoreEvent.poked(from: 'Alice', message: '   '));
    final emptyPoke = container.read(noticeCenterProvider).first.message;
    expect(emptyPoke, contains('Alice'));
    expect(emptyPoke, isNot(endsWith(':')));

    events.add(const CoreEvent.poked(from: 'Alice', message: 'hi'));
    final pokeWithMessage = container.read(noticeCenterProvider).first.message;
    expect(pokeWithMessage, contains('Alice'));
    expect(pokeWithMessage, contains('hi'));
  });

  test('sessionAccessProvider and memberGroupsProvider update via accessRevision without circular dependency', () async {
    final events = StreamController<CoreEvent>.broadcast(sync: true);
    final core = _Core(events);
    final container = ProviderContainer(
      overrides: [coreSessionProvider.overrideWithValue(core)],
    );
    addTearDown(() async {
      container.dispose();
      await events.close();
    });

    final controller = container.read(sessionViewProvider.notifier);
    final accessSub = container.listen(sessionAccessProvider, (_, _) {});
    final groupsSub = container.listen(
      memberGroupsProvider((clientId: 2, uid: 'peer')),
      (_, _) {},
    );
    addTearDown(() {
      accessSub.close();
      groupsSub.close();
    });

    expect(container.read(sessionViewProvider).accessRevision, 0);

    events.add(
      const CoreEvent.state(
        state: CoreSessionState.connected(clientId: 1, channelId: 5),
      ),
    );
    await pumpEventQueue();

    events.add(
      const CoreEvent.snapshot(
        channels: [],
        clients: [
          ClientView(id: 1, nickname: 'Alice', uid: 'self', channelId: 5),
          ClientView(id: 2, nickname: 'Peer', uid: 'peer', channelId: 5),
        ],
      ),
    );
    await pumpEventQueue();
    expect(container.read(sessionViewProvider).accessRevision, 1);
    expect(core.accessCalls, greaterThanOrEqualTo(1));

    final previousAccessCalls = core.accessCalls;
    events.add(const CoreEvent.accessChanged());
    await pumpEventQueue();
    expect(container.read(sessionViewProvider).accessRevision, 2);
    expect(core.accessCalls, greaterThan(previousAccessCalls));

    const group = MemberGroupView(
      channelId: 5,
      id: 9,
      name: 'Voice',
      kind: GroupKind.channel,
      member: false,
      canAdd: true,
      canRemove: true,
    );
    expect(
      await controller.setMemberGroup('peer', group, true, clientId: 2),
      isTrue,
    );
    expect(container.read(sessionViewProvider).accessRevision, 3);

    events.add(const CoreEvent.state(state: CoreSessionState.disconnected()));
    await pumpEventQueue();
    expect(container.read(sessionViewProvider).accessRevision, 3);
  });

  test('memberGroupsProvider watches target member group state by value and ignores unrelated client updates', () async {
    final events = StreamController<CoreEvent>.broadcast(sync: true);
    final core = _Core(events);
    final container = ProviderContainer(
      overrides: [coreSessionProvider.overrideWithValue(core)],
    );
    addTearDown(() async {
      container.dispose();
      await events.close();
    });

    final controller = container.read(sessionViewProvider.notifier);
    events.add(
      const CoreEvent.state(
        state: CoreSessionState.connected(clientId: 1, channelId: 5),
      ),
    );
    events.add(
      const CoreEvent.snapshot(
        channels: [
          ChannelView(id: 5, parentId: 0, name: 'Parent', description: ''),
          ChannelView(id: 9, parentId: 5, name: 'Child', description: ''),
        ],
        clients: [
          ClientView(id: 1, nickname: 'Self', uid: 'self', channelId: 5),
          ClientView(
            id: 2,
            nickname: 'Peer',
            uid: 'peer',
            channelId: 5,
            channelGroupId: 8,
            channelGroupInheritedChannelId: null,
            serverGroups: [1, 6],
          ),
          ClientView(id: 3, nickname: 'Other', uid: 'other', channelId: 5),
        ],
      ),
    );

    final sub = container.listen(
      memberGroupsProvider((clientId: 2, uid: 'peer')),
      (_, _) {},
    );
    addTearDown(sub.close);
    await pumpEventQueue();
    expect(core.memberGroupsCalls, 1);

    // Unrelated client moving or changing groups must not re-fetch target member groups.
    events.add(
      const CoreEvent.clientMoved(
        client: ClientView(
          id: 3,
          nickname: 'Other',
          uid: 'other',
          channelId: 9,
          channelGroupId: 12,
          serverGroups: [99],
        ),
      ),
    );
    await pumpEventQueue();
    expect(core.memberGroupsCalls, 1);

    // New List instance with identical serverGroups elements must not re-fetch.
    events.add(
      CoreEvent.clientUpdated(
        client: ClientView(
          id: 2,
          nickname: 'Peer Renamed',
          uid: 'peer',
          channelId: 5,
          channelGroupId: 8,
          channelGroupInheritedChannelId: null,
          serverGroups: List<int>.from([6, 1]),
        ),
      ),
    );
    await pumpEventQueue();
    expect(core.memberGroupsCalls, 1);

    // Moving target member to another channel re-fetches.
    events.add(
      const CoreEvent.clientMoved(
        client: ClientView(
          id: 2,
          nickname: 'Peer Renamed',
          uid: 'peer',
          channelId: 9,
          channelGroupId: 8,
          channelGroupInheritedChannelId: 5,
          serverGroups: [1, 6],
        ),
      ),
    );
    await pumpEventQueue();
    expect(core.memberGroupsCalls, 2);

    // Changing target member serverGroups re-fetches.
    events.add(
      const CoreEvent.clientUpdated(
        client: ClientView(
          id: 2,
          nickname: 'Peer Renamed',
          uid: 'peer',
          channelId: 9,
          channelGroupId: 8,
          channelGroupInheritedChannelId: 5,
          serverGroups: [1, 6, 7],
        ),
      ),
    );
    await pumpEventQueue();
    expect(core.memberGroupsCalls, 3);

    // Changing target member channelGroupId re-fetches.
    events.add(
      const CoreEvent.clientUpdated(
        client: ClientView(
          id: 2,
          nickname: 'Peer Renamed',
          uid: 'peer',
          channelId: 9,
          channelGroupId: 10,
          channelGroupInheritedChannelId: 5,
          serverGroups: [1, 6, 7],
        ),
      ),
    );
    await pumpEventQueue();
    expect(core.memberGroupsCalls, 4);

    // Pinning inherited channel group (clearing channelGroupInheritedChannelId) re-fetches.
    events.add(
      const CoreEvent.clientUpdated(
        client: ClientView(
          id: 2,
          nickname: 'Peer Renamed',
          uid: 'peer',
          channelId: 9,
          channelGroupId: 10,
          channelGroupInheritedChannelId: null,
          serverGroups: [1, 6, 7],
        ),
      ),
    );
    await pumpEventQueue();
    expect(core.memberGroupsCalls, 5);

    // Target member going offline fails fast with MemberUnavailable without a redundant backend RPC.
    events.add(const CoreEvent.clientLeft(id: 2));
    await pumpEventQueue();
    expect(core.memberGroupsCalls, 5);
    final offlineState = container.read(
      memberGroupsProvider((clientId: 2, uid: 'peer')),
    );
    expect(offlineState.error, isA<CoreError_MemberUnavailable>());

    // setMemberGroup also works seamlessly for self.
    const selfGroup = MemberGroupView(
      channelId: 5,
      id: 6,
      name: 'Server Admin',
      kind: GroupKind.server,
      member: false,
      canAdd: true,
      canRemove: true,
    );
    expect(
      await controller.setMemberGroup('self', selfGroup, true, clientId: 1),
      isTrue,
    );
    expect(core.groupUpdates.single, (
      uid: 'self',
      clientId: 1,
      groupId: 6,
      channelId: 5,
      kind: GroupKind.server,
      enabled: true,
    ));

    // Disconnecting fails fast with CoreError_Connection without calling backend RPC.
    events.add(const CoreEvent.state(state: CoreSessionState.disconnected()));
    await pumpEventQueue();
    expect(core.memberGroupsCalls, 5);
    final disconnectedState = container.read(
      memberGroupsProvider((clientId: 2, uid: 'peer')),
    );
    expect(disconnectedState.error, isA<CoreError_Connection>());
  });

  test(
    'messages outside the active scope stay unread until their scope opens',
    () {
      final events = StreamController<CoreEvent>.broadcast(sync: true);
      final core = _Core(events);
      final container = ProviderContainer(
        overrides: [coreSessionProvider.overrideWithValue(core)],
      );
      addTearDown(() async {
        container.dispose();
        await events.close();
      });
      final controller = container.read(sessionViewProvider.notifier);
      events.add(
        const CoreEvent.state(
          state: CoreSessionState.connected(clientId: 1, channelId: 7),
        ),
      );
      controller.selectChatScope(ChatScope.channel);

      events.add(
        const CoreEvent.textMessage(
          from: 'Peer',
          fromUid: 'peer',
          fromId: 2,
          message: 'hi',
          targetMode: 1,
          targetId: 1,
          peerUid: 'peer',
          at: 10,
        ),
      );
      var view = container.read(sessionViewProvider);
      expect(view.unreadPeers, {'peer'});
      expect(view.hasUnreadChat, isTrue);
      expect(view.visibleMessages(channelId: 7), isEmpty);

      controller.selectDirectRecipient('peer');
      view = container.read(sessionViewProvider);
      expect(view.unreadPeers, isEmpty);
      expect(view.visibleMessages(channelId: 7).single.text, 'hi');

      // Own echo marked by Rust via fromSelf must not mark unread.
      events.add(
        const CoreEvent.textMessage(
          from: 'Self',
          fromUid: 'self',
          fromId: 1,
          message: 'hello',
          targetMode: 1,
          targetId: 2,
          peerUid: 'peer',
          fromSelf: true,
          at: 11,
        ),
      );
      events.add(
        const CoreEvent.textMessage(
          from: 'SelfElsewhere',
          fromUid: 'unknown-self',
          fromId: 0,
          message: 'channel echo',
          targetMode: 2,
          targetId: 8,
          peerUid: '',
          fromSelf: true,
          at: 11,
        ),
      );
      view = container.read(sessionViewProvider);
      expect(view.unreadScopes, isEmpty);
      expect(view.hasUnreadChat, isFalse);
      expect(view.visibleMessages(channelId: 7).map((item) => item.text), [
        'hi',
        'hello',
      ]);

      events.add(
        const CoreEvent.textMessage(
          from: 'Admin',
          fromUid: 'admin',
          fromId: 3,
          message: 'notice',
          targetMode: 3,
          targetId: 0,
          peerUid: '',
          at: 12,
        ),
      );
      view = container.read(sessionViewProvider);
      expect(view.unreadScopes, {ChatScope.server});
      controller.selectChatScope(ChatScope.server);
      view = container.read(sessionViewProvider);
      expect(view.unreadScopes, isEmpty);
      expect(view.visibleMessages(channelId: 7).map((item) => item.text), [
        'notice',
      ]);

      controller.selectChatScope(ChatScope.direct);
      events.add(
        const CoreEvent.textMessage(
          from: 'Peer',
          fromUid: 'peer',
          fromId: 2,
          message: 'channel talk',
          targetMode: 2,
          targetId: 7,
          peerUid: '',
          at: 13,
        ),
      );
      view = container.read(sessionViewProvider);
      expect(view.unreadScopes, {ChatScope.channel});
      expect(view.visibleMessages(channelId: 7).map((item) => item.text), [
        'hi',
        'hello',
      ]);
      controller.selectChatScope(ChatScope.channel);
      view = container.read(sessionViewProvider);
      expect(view.unreadScopes, isEmpty);
      expect(view.visibleMessages(channelId: 7).map((item) => item.text), [
        'channel talk',
      ]);
    },
  );

  test('direct recipient probes peer identity, fetches slash commands, and preserves metadata across move and update events', () async {
    final events = StreamController<CoreEvent>.broadcast(sync: true);
    final core = _Core(events);
    final container = ProviderContainer(
      overrides: [coreSessionProvider.overrideWithValue(core)],
    );
    addTearDown(() async {
      container.dispose();
      await events.close();
    });

    final controller = container.read(sessionViewProvider.notifier);
    events.add(
      const CoreEvent.state(
        state: CoreSessionState.connected(clientId: 1, channelId: 5),
      ),
    );
    events.add(
      const CoreEvent.snapshot(
        channels: [
          ChannelView(id: 5, parentId: 0, name: 'Lobby', description: ''),
        ],
        clients: [
          ClientView(id: 1, nickname: 'Self', uid: 'self', channelId: 5),
          ClientView(id: 9, nickname: 'MusicBot', uid: 'bot-uid', channelId: 5),
        ],
      ),
    );

    // 切换到私聊或频道作用域时，Dart 侧不再主动触发 OpenProtocol 探测。
    controller.selectDirectRecipient('bot-uid', clientId: 9);
    await Future<void>.delayed(Duration.zero);
    expect(core.queriedPeers, isEmpty);
    expect(core.fetchedBotCommands, isEmpty);

    // 收到包含 chat:slash_commands 能力的快照时，仍不从 UI 侧触发拉取。
    events.add(
      const CoreEvent.snapshot(
        channels: [
          ChannelView(id: 5, parentId: 0, name: 'Lobby', description: ''),
        ],
        clients: [
          ClientView(id: 1, nickname: 'Self', uid: 'self', channelId: 5),
          ClientView(
            id: 9,
            nickname: 'MusicBot',
            uid: 'bot-uid',
            channelId: 5,
            clientType: ClientType.bot,
            appName: 'MusicBot',
            appVersion: '1.2.0',
            capabilities: ['chat:slash_commands'],
          ),
        ],
      ),
    );
    await Future<void>.delayed(Duration.zero);
    expect(core.fetchedBotCommands, isEmpty);
    expect(
      container
          .read(sessionViewProvider)
          .clients
          .singleWhere((c) => c.id == 9)
          .botCommandsLoaded,
      isFalse,
    );

    // Rust 自动拉取命令就绪后，ClientMoved 与 ClientUpdated 保留命令与 loaded 标记。
    const playCmd = BotCommandView(
      name: 'play',
      args: '<song>',
      desc: 'Play song',
    );
    events.add(
      const CoreEvent.snapshot(
        channels: [
          ChannelView(id: 5, parentId: 0, name: 'Lobby', description: ''),
        ],
        clients: [
          ClientView(id: 1, nickname: 'Self', uid: 'self', channelId: 5),
          ClientView(
            id: 9,
            nickname: 'MusicBot',
            uid: 'bot-uid',
            channelId: 5,
            clientType: ClientType.bot,
            appName: 'MusicBot',
            appVersion: '1.2.0',
            capabilities: ['chat:slash_commands'],
            botCommands: [playCmd],
            botCommandsLoaded: true,
            botCommandPrefix: '!',
          ),
        ],
      ),
    );
    events.add(
      const CoreEvent.clientMoved(
        client: ClientView(
          id: 9,
          nickname: 'MusicBot',
          uid: 'bot-uid',
          channelId: 8,
          clientType: ClientType.bot,
          appName: 'MusicBot',
          appVersion: '1.2.0',
          capabilities: ['chat:slash_commands'],
          botCommands: [playCmd],
          botCommandsLoaded: true,
          botCommandPrefix: '!',
        ),
      ),
    );
    events.add(
      const CoreEvent.clientUpdated(
        client: ClientView(
          id: 9,
          nickname: 'MusicBot',
          uid: 'bot-uid',
          channelId: 8,
          inputMuted: true,
          clientType: ClientType.bot,
          appName: 'MusicBot',
          appVersion: '1.2.0',
          capabilities: ['chat:slash_commands'],
          botCommands: [playCmd],
          botCommandsLoaded: true,
          botCommandPrefix: '!',
        ),
      ),
    );

    final bot = container
        .read(sessionViewProvider)
        .clients
        .singleWhere((c) => c.id == 9);
    expect(bot.channelId, 8);
    expect(bot.inputMuted, isTrue);
    expect(bot.clientType, ClientType.bot);
    expect(bot.appName, 'MusicBot');
    expect(bot.appVersion, '1.2.0');
    expect(bot.capabilities, ['chat:slash_commands']);
    expect(bot.botCommands, [playCmd]);
    expect(bot.botCommandsLoaded, isTrue);
    expect(bot.botCommandPrefix, '!');
  });

  test(
    'channel scope renders Rust-synced botCommandsLoaded without UI probing',
    () async {
      final events = StreamController<CoreEvent>.broadcast(sync: true);
      final core = _Core(events);
      final container = ProviderContainer(
        overrides: [coreSessionProvider.overrideWithValue(core)],
      );
      addTearDown(() async {
        container.dispose();
        await events.close();
      });

      final controller = container.read(sessionViewProvider.notifier);
      events.add(
        const CoreEvent.state(
          state: CoreSessionState.connected(clientId: 1, channelId: 5),
        ),
      );
      events.add(
        const CoreEvent.snapshot(
          channels: [
            ChannelView(id: 5, parentId: 0, name: 'Lobby', description: ''),
            ChannelView(id: 8, parentId: 0, name: 'Other', description: ''),
          ],
          clients: [
            ClientView(id: 1, nickname: 'Self', uid: 'self', channelId: 5),
            ClientView(
              id: 9,
              nickname: 'MusicBot',
              uid: 'bot-uid',
              channelId: 5,
              clientType: ClientType.bot,
              capabilities: ['chat:slash_commands'],
              botCommandsLoaded: true,
            ),
            ClientView(
              id: 10,
              nickname: 'OtherBot',
              uid: 'other-bot-uid',
              channelId: 8,
              clientType: ClientType.bot,
              capabilities: ['chat:slash_commands'],
            ),
          ],
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(core.fetchedBotCommands, isEmpty);

      controller.selectChatScope(ChatScope.channel);
      await Future<void>.delayed(Duration.zero);
      expect(core.fetchedBotCommands, isEmpty);
      expect(
        container
            .read(sessionViewProvider)
            .clients
            .singleWhere((c) => c.id == 9)
            .botCommandsLoaded,
        isTrue,
      );

      await controller.fetchWebPanel(9, 'bot-uid');
      expect(core.fetchedWebPanels, [(targetClid: 9, targetUid: 'bot-uid')]);
    },
  );

  test(
    'joinChannel moves without triggering a redundant requestSnapshot',
    () async {
      final events = StreamController<CoreEvent>.broadcast(sync: true);
      final core = _Core(events);
      final container = ProviderContainer(
        overrides: [coreSessionProvider.overrideWithValue(core)],
      );
      addTearDown(() async {
        container.dispose();
        await events.close();
      });

      final controller = container.read(sessionViewProvider.notifier);
      events.add(
        const CoreEvent.state(
          state: CoreSessionState.connected(clientId: 1, channelId: 5),
        ),
      );

      expect(await controller.joinChannel(8), isTrue);
      expect(core.moveCalls, 1);
      expect(core.requestSnapshotCalls, 0);
    },
  );

  test('serverIconUpdated populates and clears serverIconBytes', () async {
    final events = StreamController<CoreEvent>.broadcast(sync: true);
    final core = _Core(events);
    final container = ProviderContainer(
      overrides: [coreSessionProvider.overrideWithValue(core)],
    );
    addTearDown(() async {
      container.dispose();
      await events.close();
    });

    container.read(sessionViewProvider);
    final bytes = Uint8List.fromList([137, 80, 78, 71]);
    events.add(CoreEvent.serverIconUpdated(serverId: 's1:9987', bytes: bytes));
    expect(
      container.read(sessionViewProvider).serverIconBytes['s1:9987'],
      bytes,
    );

    events.add(
      const CoreEvent.serverIconUpdated(serverId: 's1:9987', bytes: null),
    );
    expect(
      container
          .read(sessionViewProvider)
          .serverIconBytes
          .containsKey('s1:9987'),
      isFalse,
    );
  });

  test('connecting defaults to server chat scope and shows welcome message without marking unread', () async {
    final events = StreamController<CoreEvent>.broadcast(sync: true);
    final core = _Core(events);
    final container = ProviderContainer(
      overrides: [coreSessionProvider.overrideWithValue(core)],
    );
    addTearDown(() async {
      container.dispose();
      await events.close();
    });

    container.read(sessionViewProvider);
    events.add(
      const CoreEvent.state(
        state: CoreSessionState.connected(clientId: 1, channelId: 7),
      ),
    );
    events.add(
      const CoreEvent.textMessage(
        from: 'My Server',
        fromUid: '',
        fromId: 0,
        message: 'Welcome aboard',
        targetMode: 3,
        targetId: 0,
        peerUid: '',
        at: 100,
      ),
    );

    final view = container.read(sessionViewProvider);
    expect(view.chatScope, ChatScope.server);
    expect(view.unreadScopes, isEmpty);
    expect(view.visibleMessages(channelId: 7).single.text, 'Welcome aboard');
    expect(view.visibleMessages(channelId: 7).single.from, 'My Server');
  });

  test('session consumes Rust self and peer flags verbatim across snapshots and client updates', () async {
    final events = StreamController<CoreEvent>.broadcast(sync: true);
    final core = _Core(events);
    final container = ProviderContainer(
      overrides: [coreSessionProvider.overrideWithValue(core)],
    );
    addTearDown(() async {
      container.dispose();
      await events.close();
    });

    container.read(sessionViewProvider);
    events.add(
      const CoreEvent.state(
        state: CoreSessionState.connected(clientId: 1, channelId: 5),
      ),
    );
    events.add(
      const CoreEvent.snapshot(
        channels: [
          ChannelView(id: 5, parentId: 0, name: 'Lobby', description: ''),
        ],
        clients: [
          ClientView(
            id: 1,
            nickname: 'Self',
            uid: 'self-uid',
            channelId: 5,
            inputMuted: true,
            outputMuted: false,
            away: true,
            clientType: ClientType.flSpeak,
            capabilities: [],
          ),
          ClientView(
            id: 2,
            nickname: 'Peer',
            uid: 'peer-uid',
            channelId: 5,
            inputMuted: false,
            outputMuted: false,
            away: false,
            clientType: ClientType.standard,
            capabilities: [],
          ),
        ],
      ),
    );

    events.add(
      const CoreEvent.voice(
        state: CoreVoiceState(
          muted: false,
          deafened: false,
          away: false,
          pttMode: false,
          pttActive: false,
          inputReady: true,
          outputReady: true,
        ),
      ),
    );

    // Voice event no longer overwrites Rust-supplied client row flags in Dart.
    var view = container.read(sessionViewProvider);
    var self = view.clients.singleWhere((c) => c.id == 1);
    expect(view.muted, isFalse);
    expect(self.inputMuted, isTrue);
    expect(self.outputMuted, isFalse);
    expect(self.away, isTrue);

    events.add(
      const CoreEvent.clientUpdated(
        client: ClientView(
          id: 1,
          nickname: 'Self',
          uid: 'self-uid',
          channelId: 5,
          inputMuted: false,
          outputMuted: false,
          away: false,
          clientType: ClientType.flSpeak,
          capabilities: [],
        ),
      ),
    );
    events.add(
      const CoreEvent.clientUpdated(
        client: ClientView(
          id: 2,
          nickname: 'Peer',
          uid: 'peer-uid',
          channelId: 5,
          inputMuted: true,
          outputMuted: false,
          away: false,
          clientType: ClientType.standard,
          capabilities: [],
        ),
      ),
    );

    view = container.read(sessionViewProvider);
    self = view.clients.singleWhere((c) => c.id == 1);
    final peer = view.clients.singleWhere((c) => c.id == 2);
    expect(self.inputMuted, isFalse);
    expect(self.outputMuted, isFalse);
    expect(self.away, isFalse);
    expect(peer.inputMuted, isTrue);
  });

  test('Android mic permission denial falls back to muted listen-only and unmute handles permanent denial', () async {
    final events = StreamController<CoreEvent>.broadcast();
    final core = _PermissionCore(events);
    final gateway = _FakePermissionGateway();
    final container = ProviderContainer(
      overrides: [
        coreSessionProvider.overrideWithValue(core),
        microphonePermissionProvider.overrideWithValue(gateway),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await events.close();
    });

    final controller = container.read(sessionViewProvider.notifier);

    // 首次连接被拒：仍连入并自动静音，不跳系统设置。
    gateway.nextStatus = MicrophonePermissionStatus.denied;
    expect(await controller.connect(id: 'srv', nickname: 'Tester'), isTrue);
    expect(core.calls, [
      'disconnect',
      'micPermitted:false',
      'muted:true',
      'connect:srv',
    ]);
    expect(gateway.openSettingsCalls, 0);

    // 永久拒绝后主动取消静音：拦截 unmute 并打开系统设置。
    core.calls.clear();
    gateway.nextStatus = MicrophonePermissionStatus.permanentlyDenied;
    await controller.setMuted(false);
    expect(core.calls, isEmpty);
    expect(gateway.openSettingsCalls, 1);

    // 系统设置授权后再次取消静音：补报权限并解静音。
    gateway.nextStatus = MicrophonePermissionStatus.granted;
    await controller.setMuted(false);
    expect(core.calls, ['micPermitted:true', 'muted:false']);
  });

  test('audioDevicesReset event clears only the fallen-back device side in audioDevicesProvider', () async {
    final events = StreamController<CoreEvent>.broadcast();
    final core = _PermissionCore(events);
    final container = ProviderContainer(
      overrides: [coreSessionProvider.overrideWithValue(core)],
    );
    addTearDown(() async {
      container.dispose();
      await events.close();
    });

    container.read(sessionViewProvider);
    final sub = container.listen(audioDevicesProvider, (_, _) {});
    addTearDown(sub.close);
    await container.read(audioDevicesProvider.future);
    final selection = container.read(audioDevicesProvider.notifier);
    await selection.selectInput(
      const AudioDeviceView(id: 'mic-1', name: 'Mic 1', isDefault: false),
    );
    await selection.selectOutput(
      const AudioDeviceView(id: 'spk-1', name: 'Speaker 1', isDefault: false),
    );

    events.add(const CoreEvent.audioDevicesReset(input: false, output: true));
    await pumpEventQueue();

    final current = container.read(audioDevicesProvider).asData!.value;
    expect(current.currentInputId, 'mic-1');
    expect(current.currentInputName, 'Mic 1');
    expect(current.currentOutputId, isNull);
    expect(current.currentOutputName, isNull);
  });

  test('clientJoined consumes full ClientView payload from Rust', () async {
    final events = StreamController<CoreEvent>.broadcast(sync: true);
    final core = _Core(events);
    final container = ProviderContainer(
      overrides: [coreSessionProvider.overrideWithValue(core)],
    );
    addTearDown(() async {
      container.dispose();
      await events.close();
    });

    container.read(sessionViewProvider);
    events.add(
      const CoreEvent.state(
        state: CoreSessionState.connected(clientId: 1, channelId: 5),
      ),
    );

    events.add(
      const CoreEvent.clientJoined(
        client: ClientView(
          id: 9,
          nickname: 'Streamer',
          uid: 'uid-9',
          channelId: 5,
          isStreaming: true,
          inputMuted: true,
          outputMuted: false,
          away: true,
          awayMessage: 'BRB',
          clientType: ClientType.flSpeak,
          appName: 'FlSpeak',
          appVersion: '0.1.0',
          capabilities: ['stream:vp8'],
        ),
      ),
    );
    final joined = container
        .read(sessionViewProvider)
        .clients
        .singleWhere((c) => c.id == 9);
    expect(joined.isStreaming, isTrue);
    expect(joined.inputMuted, isTrue);
    expect(joined.awayMessage, 'BRB');
    expect(joined.clientType, ClientType.flSpeak);
    expect(joined.capabilities, ['stream:vp8']);

    events.add(
      const CoreEvent.clientJoined(
        client: ClientView(
          id: 9,
          nickname: 'Streamer',
          uid: 'uid-9',
          channelId: 6,
          isStreaming: false,
        ),
      ),
    );
    final updated = container
        .read(sessionViewProvider)
        .clients
        .singleWhere((c) => c.id == 9);
    expect(updated.channelId, 6);
    expect(updated.isStreaming, isFalse);
  });

  test('channelIconProvider shares ID within a connection; old transfer cannot replace new server data', () async {
    final core = _ChannelIconCore();
    final container = ProviderContainer(
      overrides: [
        coreSessionProvider.overrideWithValue(core),
        sessionViewProvider.overrideWith(_ChannelIconController.new),
      ],
    );
    addTearDown(container.dispose);
    final first = container.listen(
      channelIconProvider(42),
      (previous, next) {},
    );
    final second = container.listen(
      channelIconProvider(42),
      (previous, next) {},
    );
    addTearDown(first.close);
    addTearDown(second.close);
    await Future<void>.delayed(Duration.zero);
    expect(core.requests, hasLength(1));
    (container.read(sessionViewProvider.notifier) as _ChannelIconController)
        .switchServer();
    await Future<void>.delayed(Duration.zero);
    expect(core.requests, hasLength(2));
    core.requests[0].complete(Uint8List.fromList([1]));
    await Future<void>.delayed(Duration.zero);
    expect(container.read(channelIconProvider(42)).hasValue, isFalse);
    core.requests[1].complete(Uint8List.fromList([2]));
    expect(await container.read(channelIconProvider(42).future), [2]);
  });

  testWidgets(
    'channelIconProvider surfaces Rust failures directly without Dart retry timers and reloads on explicit invalidation',
    (tester) async {
      final core = _ChannelIconCore();
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          sessionViewProvider.overrideWith(_ChannelIconController.new),
        ],
      );
      addTearDown(container.dispose);
      final provider = channelIconProvider(42);
      final subscription = container.listen(provider, (_, _) {});
      addTearDown(subscription.close);

      expect(core.requests, hasLength(1));
      final failure = expectLater(
        container.read(provider.future),
        throwsA(isA<CoreError>()),
      );
      core.requests.single.completeError(
        const CoreError.connection(message: 'image request queue is full'),
      );
      await tester.pump();
      await failure;

      await tester.pump(const Duration(seconds: 5));
      expect(core.requests, hasLength(1));

      container.invalidate(provider);
      final reloaded = container.read(provider.future);
      expect(core.requests, hasLength(2));
      core.requests.last.complete(Uint8List.fromList([7, 8]));
      await tester.pump();
      expect(await reloaded, [7, 8]);
    },
  );

  test('Android session service starts on connect, deduplicates unrelated events, updates on state/locale changes, and stops on disconnect', () async {
    final events = StreamController<CoreEvent>.broadcast(sync: true);
    final core = _SessionServiceCore(events);
    final micGateway = _FakePermissionGateway();
    final serviceGateway = _FakeAndroidSessionServiceGateway(
      isSupported: true,
      notificationPermissionGranted: false,
    );
    final publisher = _FakeStreamPublisher();
    final prefsStore = PreferencesStore.inMemory(
      preferences: const SessionPreferences(nickname: 'Tester', locale: 'en'),
    );

    final container = ProviderContainer(
      overrides: [
        coreSessionProvider.overrideWithValue(core),
        microphonePermissionProvider.overrideWithValue(micGateway),
        androidSessionServiceProvider.overrideWithValue(serviceGateway),
        streamPublisherProvider.overrideWith(() => publisher),
        preferencesStoreProvider.overrideWithValue(prefsStore),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await serviceGateway.dispose();
      await events.close();
    });

    final sub = container.listen(sessionViewProvider, (_, _) {});
    addTearDown(sub.close);
    final controller = container.read(sessionViewProvider.notifier);

    // First connection requests notification permission even if denied, without blocking connect.
    expect(await controller.connect(id: 'srv-1', nickname: 'Tester'), isTrue);
    expect(serviceGateway.permissionRequests, 1);
    expect(core.calls, contains('connect:srv-1'));
    expect(serviceGateway.syncedStates, isEmpty);

    events.add(
      const CoreEvent.servers(
        profiles: [
          ServerProfileView(
            id: 'srv-1',
            label: 'Alpha',
            host: 'ts.example.com',
            port: 9987,
          ),
        ],
      ),
    );
    events.add(
      const CoreEvent.state(
        state: CoreSessionState.connected(clientId: 1, channelId: 10),
      ),
    );
    events.add(
      const CoreEvent.snapshot(
        channels: [
          ChannelView(id: 10, parentId: 0, name: 'Lobby', description: ''),
          ChannelView(id: 20, parentId: 0, name: 'Game', description: ''),
        ],
        clients: [
          ClientView(id: 1, nickname: 'Tester', uid: 'u1', channelId: 10),
        ],
      ),
    );
    await pumpEventQueue();

    final en = lookupAppLocalizations(const Locale('en'));
    final zh = lookupAppLocalizations(const Locale('zh'));
    expect(
      serviceGateway.syncedStates.last.title,
      en.sessionNotificationTitle('Alpha', 'Lobby'),
    );
    expect(
      serviceGateway.syncedStates.last.subtitle,
      en.sessionNotificationStatusInVoice,
    );
    expect(serviceGateway.syncedStates.last.muteActionLabel, en.voiceMute);
    expect(
      serviceGateway.syncedStates.last.disconnectActionLabel,
      en.sessionNotificationDisconnect,
    );
    expect(serviceGateway.syncedStates.last.isSharingScreen, isFalse);
    expect(serviceGateway.syncedStates.last.sessionEpoch, 1);

    final countAfterSnapshot = serviceGateway.syncedStates.length;

    // Unrelated high-frequency events should not cause duplicate service syncs.
    events.add(CoreEvent.speaking(clientIds: Int32List.fromList([1])));
    events.add(const CoreEvent.selfSpeaking(speaking: true));
    events.add(
      const CoreEvent.network(
        telemetry: NetworkTelemetry(
          roundTripMs: 18,
          recentFailurePercent: 0,
          probesSent: 2,
          probesFailed: 0,
          connectedSeconds: 5,
          sampledAt: 100,
        ),
      ),
    );
    await pumpEventQueue();
    expect(serviceGateway.syncedStates.length, countAfterSnapshot);

    // Voice mute/deafen and screen sharing update subtitle and actions.
    events.add(
      const CoreEvent.voice(
        state: CoreVoiceState(
          muted: true,
          deafened: false,
          away: false,
          pttMode: false,
          pttActive: false,
          inputReady: true,
          outputReady: true,
        ),
      ),
    );
    await pumpEventQueue();
    expect(
      serviceGateway.syncedStates.last.subtitle,
      en.sessionNotificationStatusMuted,
    );
    expect(serviceGateway.syncedStates.last.muteActionLabel, en.voiceUnmute);
    expect(serviceGateway.syncedStates.last.isMuted, isTrue);

    events.add(
      const CoreEvent.voice(
        state: CoreVoiceState(
          muted: true,
          deafened: true,
          away: false,
          pttMode: false,
          pttActive: false,
          inputReady: true,
          outputReady: true,
        ),
      ),
    );
    await pumpEventQueue();
    expect(
      serviceGateway.syncedStates.last.subtitle,
      en.sessionNotificationStatusDeafened,
    );

    publisher.setSharing(true);
    await pumpEventQueue();
    expect(
      serviceGateway.syncedStates.last.subtitle,
      en.sessionNotificationStatusCombined(
        en.sessionNotificationStatusSharingScreen,
        en.sessionNotificationStatusDeafened,
      ),
    );
    expect(serviceGateway.syncedStates.last.isSharingScreen, isTrue);

    // Locale update refreshes localized notification labels.
    container.read(preferencesProvider.notifier).setLocale('zh');
    await pumpEventQueue();
    expect(
      serviceGateway.syncedStates.last.channelName,
      zh.sessionNotificationChannelName,
    );
    expect(serviceGateway.syncedStates.last.muteActionLabel, zh.voiceUnmute);

    // Reconnecting keeps the foreground service alive in the same epoch.
    final stopsBeforeReconnect = serviceGateway.stopCalls;
    events.add(
      const CoreEvent.state(
        state: CoreSessionState.reconnecting(attempt: 1, delayMs: 1000),
      ),
    );
    await pumpEventQueue();
    expect(serviceGateway.stopCalls, stopsBeforeReconnect);
    expect(
      serviceGateway.syncedStates.last.subtitle,
      zh.sessionNotificationStatusReconnecting,
    );
    expect(serviceGateway.syncedStates.last.sessionEpoch, 1);

    // Disconnecting stops the foreground service cleanly.
    events.add(const CoreEvent.state(state: CoreSessionState.disconnected()));
    await pumpEventQueue();
    expect(serviceGateway.stopCalls, stopsBeforeReconnect + 1);

    // Second connect in the same session controller does not re-prompt notification permission.
    expect(await controller.connect(id: 'srv-1', nickname: 'Tester'), isTrue);
    expect(serviceGateway.permissionRequests, 1);
  });

  test('Android session notification actions trigger mute, stopScreenShare, and disconnect, and dispose stops service', () async {
    final events = StreamController<CoreEvent>.broadcast(sync: true);
    final core = _SessionServiceCore(events);
    final serviceGateway = _FakeAndroidSessionServiceGateway(isSupported: true);
    final publisher = _FakeStreamPublisher();

    final container = ProviderContainer(
      overrides: [
        coreSessionProvider.overrideWithValue(core),
        microphonePermissionProvider.overrideWithValue(
          _FakePermissionGateway(),
        ),
        androidSessionServiceProvider.overrideWithValue(serviceGateway),
        streamPublisherProvider.overrideWith(() => publisher),
        preferencesStoreProvider.overrideWithValue(
          PreferencesStore.inMemory(
            preferences: const SessionPreferences(
              nickname: 'Tester',
              locale: 'en',
            ),
          ),
        ),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await serviceGateway.dispose();
      await events.close();
    });

    final sub = container.listen(sessionViewProvider, (_, _) {});
    addTearDown(sub.close);
    events.add(
      const CoreEvent.state(
        state: CoreSessionState.connected(clientId: 1, channelId: 10),
      ),
    );
    await pumpEventQueue();

    serviceGateway.emitAction(AndroidSessionServiceAction.toggleMute);
    await pumpEventQueue();
    expect(core.calls, contains('muted:true'));

    events.add(
      const CoreEvent.voice(
        state: CoreVoiceState(
          muted: true,
          deafened: false,
          away: false,
          pttMode: false,
          pttActive: false,
          inputReady: true,
          outputReady: true,
        ),
      ),
    );
    await pumpEventQueue();
    core.calls.clear();
    serviceGateway.emitAction(AndroidSessionServiceAction.toggleMute);
    await pumpEventQueue();
    expect(core.calls, contains('muted:false'));

    serviceGateway.emitAction(AndroidSessionServiceAction.stopScreenShare);
    await pumpEventQueue();
    expect(publisher.stopCalls, [true]);

    core.calls.clear();
    serviceGateway.emitAction(AndroidSessionServiceAction.disconnect);
    await pumpEventQueue();
    expect(core.calls, contains('disconnect'));
    expect(serviceGateway.stopCalls, 1);

    events.add(
      const CoreEvent.state(
        state: CoreSessionState.connected(clientId: 2, channelId: 10),
      ),
    );
    await pumpEventQueue();
    expect(serviceGateway.syncedStates.last.sessionEpoch, 2);

    final stopsBeforeDispose = serviceGateway.stopCalls;
    container.dispose();
    await pumpEventQueue();
    expect(serviceGateway.stopCalls, stopsBeforeDispose + 1);
    expect(serviceGateway.hasListeners, isFalse);
  });

  test(
    'unsupported platform skips Android session service calls completely',
    () async {
      final events = StreamController<CoreEvent>.broadcast(sync: true);
      final core = _SessionServiceCore(events);
      final serviceGateway = _FakeAndroidSessionServiceGateway(
        isSupported: false,
      );

      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          microphonePermissionProvider.overrideWithValue(
            _FakePermissionGateway(),
          ),
          androidSessionServiceProvider.overrideWithValue(serviceGateway),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await serviceGateway.dispose();
        await events.close();
      });

      final controller = container.read(sessionViewProvider.notifier);
      await controller.connect(id: 'srv-1', nickname: 'Tester');
      events.add(
        const CoreEvent.state(
          state: CoreSessionState.connected(clientId: 1, channelId: 10),
        ),
      );
      events.add(const CoreEvent.state(state: CoreSessionState.disconnected()));
      await pumpEventQueue();

      expect(serviceGateway.permissionRequests, 0);
      expect(serviceGateway.syncedStates, isEmpty);
      expect(serviceGateway.stopCalls, 0);
      expect(serviceGateway.hasListeners, isFalse);
    },
  );

  test('Android audio routing syncs persisted devices on connect, tracks device switches, mute, reset events, reconnect, disconnect, and dispose', () async {
    final events = StreamController<CoreEvent>.broadcast(sync: true);
    final core = _AudioRoutingCore(
      events,
      currentInputId: 'aaudio:7',
      currentOutputId: 'aaudio:2',
    );
    final routingPlatform = _FakeAndroidAudioRoutingPlatform();
    final routingController = AndroidAudioRoutingController(
      platform: routingPlatform,
      isAndroidOverride: true,
    );

    final container = ProviderContainer(
      overrides: [
        coreSessionProvider.overrideWithValue(core),
        androidAudioRoutingProvider.overrideWithValue(routingController),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await events.close();
    });

    final sessionSub = container.listen(sessionViewProvider, (_, _) {});
    addTearDown(sessionSub.close);

    // Connect refreshes persisted device IDs from Rust and syncs active route.
    events.add(
      const CoreEvent.state(
        state: CoreSessionState.connected(clientId: 1, channelId: 10),
      ),
    );
    await pumpEventQueue();

    expect(core.listAudioDevicesCalls, 1);
    expect(routingPlatform.syncedStates, const [
      AndroidAudioRoutingState(
        sessionActive: true,
        outputDeviceId: 'aaudio:2',
        inputDeviceId: 'aaudio:7',
        micActive: true,
      ),
    ]);

    // High-frequency unrelated events do not re-list devices or spam routing syncs.
    events.add(CoreEvent.speaking(clientIds: Int32List.fromList([1])));
    events.add(const CoreEvent.selfSpeaking(speaking: true));
    await pumpEventQueue();
    expect(core.listAudioDevicesCalls, 1);
    expect(routingPlatform.syncedStates, hasLength(1));

    // Switching output/input in Settings updates Android routing immediately.
    final devicesSub = container.listen(audioDevicesProvider, (_, _) {});
    addTearDown(devicesSub.close);
    await container.read(audioDevicesProvider.future);
    final devicesController = container.read(audioDevicesProvider.notifier);

    await devicesController.selectOutput(
      const AudioDeviceView(
        id: 'aaudio:1',
        name: 'Phone (Earpiece)',
        isDefault: false,
      ),
    );
    await pumpEventQueue();
    expect(
      routingPlatform.syncedStates.last,
      const AndroidAudioRoutingState(
        sessionActive: true,
        outputDeviceId: 'aaudio:1',
        inputDeviceId: 'aaudio:7',
        micActive: true,
      ),
    );

    await devicesController.selectInput(
      const AudioDeviceView(
        id: 'aaudio:9',
        name: 'BT Headset (Headset)',
        isDefault: false,
      ),
    );
    await pumpEventQueue();
    expect(
      routingPlatform.syncedStates.last,
      const AndroidAudioRoutingState(
        sessionActive: true,
        outputDeviceId: 'aaudio:1',
        inputDeviceId: 'aaudio:9',
        micActive: true,
      ),
    );

    // Deafening while unmuted sets micActive to false; undeafening restores it.
    events.add(
      const CoreEvent.voice(
        state: CoreVoiceState(
          muted: false,
          deafened: true,
          away: false,
          pttMode: false,
          pttActive: false,
          inputReady: true,
          outputReady: true,
        ),
      ),
    );
    await pumpEventQueue();
    expect(
      routingPlatform.syncedStates.last,
      const AndroidAudioRoutingState(
        sessionActive: true,
        outputDeviceId: 'aaudio:1',
        inputDeviceId: 'aaudio:9',
        micActive: false,
      ),
    );

    events.add(
      const CoreEvent.voice(
        state: CoreVoiceState(
          muted: false,
          deafened: false,
          away: false,
          pttMode: false,
          pttActive: false,
          inputReady: true,
          outputReady: true,
        ),
      ),
    );
    await pumpEventQueue();
    expect(
      routingPlatform.syncedStates.last,
      const AndroidAudioRoutingState(
        sessionActive: true,
        outputDeviceId: 'aaudio:1',
        inputDeviceId: 'aaudio:9',
        micActive: true,
      ),
    );

    // Muting / unmuting updates micActive immediately.
    events.add(
      const CoreEvent.voice(
        state: CoreVoiceState(
          muted: true,
          deafened: false,
          away: false,
          pttMode: false,
          pttActive: false,
          inputReady: true,
          outputReady: true,
        ),
      ),
    );
    await pumpEventQueue();
    expect(
      routingPlatform.syncedStates.last,
      const AndroidAudioRoutingState(
        sessionActive: true,
        outputDeviceId: 'aaudio:1',
        inputDeviceId: 'aaudio:9',
        micActive: false,
      ),
    );

    // Backend fallback reset re-queries listAudioDevices and re-syncs updated IDs.
    core.currentOutputId = null;
    final listCallsBeforeReset = core.listAudioDevicesCalls;
    events.add(const CoreEvent.audioDevicesReset(input: false, output: true));
    await pumpEventQueue();
    expect(core.listAudioDevicesCalls, listCallsBeforeReset + 1);
    expect(
      routingPlatform.syncedStates.last,
      const AndroidAudioRoutingState(
        sessionActive: true,
        outputDeviceId: null,
        inputDeviceId: 'aaudio:9',
        micActive: false,
      ),
    );

    // Reconnecting keeps route active; disconnecting resets immediately.
    events.add(
      const CoreEvent.state(
        state: CoreSessionState.reconnecting(attempt: 1, delayMs: 1000),
      ),
    );
    await pumpEventQueue();
    expect(routingPlatform.resetCalls, 0);

    events.add(const CoreEvent.state(state: CoreSessionState.disconnected()));
    await pumpEventQueue();
    expect(routingPlatform.resetCalls, 1);

    // Offline mic test activates routing with micActive: true even if muted, and resets on stop.
    events.add(
      const CoreEvent.voice(
        state: CoreVoiceState(
          muted: true,
          deafened: false,
          away: false,
          pttMode: false,
          pttActive: false,
          testingMic: true,
          inputReady: true,
          outputReady: true,
        ),
      ),
    );
    await pumpEventQueue();
    expect(
      routingPlatform.syncedStates.last,
      const AndroidAudioRoutingState(
        sessionActive: true,
        outputDeviceId: null,
        inputDeviceId: 'aaudio:9',
        micActive: true,
      ),
    );

    events.add(
      const CoreEvent.voice(
        state: CoreVoiceState(
          muted: true,
          deafened: false,
          away: false,
          pttMode: false,
          pttActive: false,
          testingMic: false,
          inputReady: true,
          outputReady: true,
        ),
      ),
    );
    await pumpEventQueue();
    expect(routingPlatform.resetCalls, 2);

    // Reconnecting into active session and disposing container resets route immediately.
    events.add(
      const CoreEvent.state(
        state: CoreSessionState.connected(clientId: 2, channelId: 10),
      ),
    );
    await pumpEventQueue();
    container.dispose();
    await pumpEventQueue();
    expect(routingPlatform.resetCalls, 3);
  });

  test('stale listAudioDevices response cannot re-apply Android route after disconnect', () async {
    final events = StreamController<CoreEvent>.broadcast(sync: true);
    final pendingDevices = Completer<AudioDevicesView>();
    final core = _AudioRoutingCore(events, pendingListReply: pendingDevices);
    final routingPlatform = _FakeAndroidAudioRoutingPlatform();
    final routingController = AndroidAudioRoutingController(
      platform: routingPlatform,
      isAndroidOverride: true,
    );

    final container = ProviderContainer(
      overrides: [
        coreSessionProvider.overrideWithValue(core),
        androidAudioRoutingProvider.overrideWithValue(routingController),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await events.close();
    });

    final sub = container.listen(sessionViewProvider, (_, _) {});
    addTearDown(sub.close);

    events.add(
      const CoreEvent.state(
        state: CoreSessionState.connected(clientId: 1, channelId: 10),
      ),
    );
    await pumpEventQueue();
    expect(routingPlatform.syncedStates, isEmpty);

    // Disconnect before listAudioDevices completes.
    events.add(const CoreEvent.state(state: CoreSessionState.disconnected()));
    await pumpEventQueue();
    expect(routingPlatform.resetCalls, 1);

    // Late response must be discarded cleanly.
    pendingDevices.complete(
      const AudioDevicesView(
        inputs: [],
        outputs: [],
        currentInputId: 'aaudio:7',
        currentOutputId: 'aaudio:1',
      ),
    );
    await pumpEventQueue();
    expect(routingPlatform.syncedStates, isEmpty);
    expect(routingPlatform.resetCalls, 1);
  });

  test('non-routing SessionView updates do not invoke Android audio route syncRoute', () async {
    final events = StreamController<CoreEvent>.broadcast(sync: true);
    final core = _AudioRoutingCore(
      events,
      currentInputId: 'aaudio:7',
      currentOutputId: 'aaudio:2',
    );
    final routingPlatform = _FakeAndroidAudioRoutingPlatform();
    final routingController = _SpyAndroidAudioRoutingController(
      platform: routingPlatform,
    );

    final container = ProviderContainer(
      overrides: [
        coreSessionProvider.overrideWithValue(core),
        androidAudioRoutingProvider.overrideWithValue(routingController),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await events.close();
    });

    final sub = container.listen(sessionViewProvider, (_, _) {});
    addTearDown(sub.close);

    events.add(
      const CoreEvent.state(
        state: CoreSessionState.connected(clientId: 1, channelId: 10),
      ),
    );
    await pumpEventQueue();
    expect(routingController.syncRouteCalls, 1);

    // Changes to selfSpeaking, voiceInputReady, voiceOutputReady, and micGainDb
    // must be filtered out before calling routing.syncRoute.
    events.add(const CoreEvent.selfSpeaking(speaking: true));
    events.add(
      const CoreEvent.voice(
        state: CoreVoiceState(
          muted: false,
          deafened: false,
          away: false,
          pttMode: false,
          pttActive: false,
          inputReady: true,
          outputReady: false,
          micGainDb: 6,
        ),
      ),
    );
    events.add(
      const CoreEvent.voice(
        state: CoreVoiceState(
          muted: false,
          deafened: false,
          away: false,
          pttMode: false,
          pttActive: false,
          inputReady: false,
          outputReady: true,
          micGainDb: -3,
        ),
      ),
    );
    await pumpEventQueue();
    expect(routingController.syncRouteCalls, 1);

    // Changing a routing-relevant field (muted) still triggers syncRoute.
    events.add(
      const CoreEvent.voice(
        state: CoreVoiceState(
          muted: true,
          deafened: false,
          away: false,
          pttMode: false,
          pttActive: false,
          inputReady: false,
          outputReady: true,
          micGainDb: -3,
        ),
      ),
    );
    await pumpEventQueue();
    expect(routingController.syncRouteCalls, 2);
  });

  test('clients sort by talkPower desc then nickname ci then id across snapshot, join, and update', () {
    final events = StreamController<CoreEvent>.broadcast(sync: true);
    final core = _Core(events);
    final container = ProviderContainer(
      overrides: [coreSessionProvider.overrideWithValue(core)],
    );
    addTearDown(() async {
      container.dispose();
      await events.close();
    });

    container.read(sessionViewProvider);
    events.add(
      const CoreEvent.state(
        state: CoreSessionState.connected(clientId: 1, channelId: 5),
      ),
    );
    events.add(
      const CoreEvent.snapshot(
        channels: [
          ChannelView(id: 5, parentId: 0, name: 'Lobby', description: ''),
        ],
        clients: [
          ClientView(id: 3, nickname: 'charlie', uid: 'u3', channelId: 5),
          ClientView(
            id: 2,
            nickname: 'Bob',
            uid: 'u2',
            channelId: 5,
            talkPower: 50,
          ),
          ClientView(id: 1, nickname: 'alice', uid: 'u1', channelId: 5),
        ],
      ),
    );
    expect(
      container.read(sessionViewProvider).clients.map((c) => c.id).toList(),
      [2, 1, 3],
    );

    events.add(
      const CoreEvent.clientJoined(
        client: ClientView(
          id: 4,
          nickname: 'Aaron',
          uid: 'u4',
          channelId: 5,
          talkPower: 50,
        ),
      ),
    );
    expect(
      container.read(sessionViewProvider).clients.map((c) => c.id).toList(),
      [4, 2, 1, 3],
    );

    events.add(
      const CoreEvent.clientUpdated(
        client: ClientView(
          id: 3,
          nickname: 'charlie',
          uid: 'u3',
          channelId: 5,
          talkPower: 75,
          hasInputHardware: false,
          hasOutputHardware: false,
          outputOnlyMuted: true,
          serverGroups: [6, 8],
          country: 'DE',
        ),
      ),
    );
    final updated = container.read(sessionViewProvider);
    expect(updated.clients.map((c) => c.id).toList(), [3, 4, 2, 1]);
    final charlie = updated.clients.first;
    expect(charlie.hasInputHardware, isFalse);
    expect(charlie.hasOutputHardware, isFalse);
    expect(charlie.outputOnlyMuted, isTrue);
    expect(charlie.serverGroups, [6, 8]);
    expect(charlie.country, 'DE');
  });

  test('kicked event keeps session connected for channel kick and reports ban duration', () async {
    final events = StreamController<CoreEvent>.broadcast(sync: true);
    final core = _Core(events);
    final container = ProviderContainer(
      overrides: [coreSessionProvider.overrideWithValue(core)],
    );
    addTearDown(() async {
      container.dispose();
      await events.close();
    });

    final controller = container.read(sessionViewProvider.notifier);
    events.add(
      const CoreEvent.state(
        state: CoreSessionState.connected(clientId: 1, channelId: 5),
      ),
    );
    events.add(
      const CoreEvent.snapshot(
        channels: [
          ChannelView(id: 5, parentId: 0, name: 'Lobby', description: ''),
        ],
        clients: [ClientView(id: 1, nickname: 'Self', uid: 'u1', channelId: 5)],
      ),
    );

    // Channel kick preserves connection and channels/clients.
    events.add(
      const CoreEvent.kicked(
        kind: CoreKickKind.channel,
        invokerName: 'Admin',
        reason: 'moved',
        banDurationMs: null,
      ),
    );
    final afterChannelKick = container.read(sessionViewProvider);
    expect(afterChannelKick.connected, isTrue);
    expect(afterChannelKick.failureSeq, 0);
    expect(afterChannelKick.channels, hasLength(1));
    final channelNotice = container.read(noticeCenterProvider).first;
    expect(channelNotice.tone, NoticeTone.error);
    expect(channelNotice.message, contains('moved'));

    // Server ban emits a failure notice with duration and reason and increments failureSeq.
    events.add(
      const CoreEvent.kicked(
        kind: CoreKickKind.ban,
        invokerName: 'Mod',
        reason: 'spam',
        banDurationMs: 3600000,
      ),
    );
    expect(container.read(sessionViewProvider).failureSeq, 1);
    final banNotice = container.read(noticeCenterProvider).first;
    expect(banNotice.tone, NoticeTone.error);
    expect(banNotice.message, contains('spam'));

    // subscribeChannel forwards only when connected.
    await controller.subscribeChannel(12);
    expect(core.subscribedChannels, [12]);
    events.add(const CoreEvent.state(state: CoreSessionState.disconnected()));
    await controller.subscribeChannel(13);
    expect(core.subscribedChannels, [12]);
  });

  test('member audio and sound cues events update state, coalesce writes, and survive disconnect', () async {
    final events = StreamController<CoreEvent>.broadcast();
    final core = _AudioCueCore(events);
    final container = ProviderContainer(
      overrides: [coreSessionProvider.overrideWithValue(core)],
    );
    addTearDown(() async {
      container.dispose();
      await events.close();
    });

    final controller = container.read(sessionViewProvider.notifier);
    events.add(
      const CoreEvent.memberAudioChanged(
        overrides: [
          CoreMemberAudioOverride(
            uid: 'peer-a',
            volumeOffsetPercent: 30,
            muted: false,
          ),
        ],
      ),
    );
    await pumpEventQueue();
    expect(
      container.read(sessionViewProvider).memberVolumeOffsetFor('peer-a'),
      30,
    );

    const custom = CoreSoundCuesSettings(
      enabled: true,
      volumePercent: 55,
      events: CoreSoundCueEventToggles(
        connection: true,
        channel: false,
        poke: true,
        directMessage: true,
        microphone: true,
        speaker: true,
        screenShare: true,
      ),
      customFiles: [
        CoreSoundCueCustomFile(cueId: 'poke', filename: 'poke.ogg'),
      ],
    );
    events.add(const CoreEvent.soundCuesChanged(settings: custom));
    await pumpEventQueue();
    expect(container.read(sessionViewProvider).soundCues, custom);

    // Coalesced member audio calls OR persist across queued updates.
    final firstMemberDone = Completer<void>();
    core.memberAudioBlocker = firstMemberDone;
    final f1 = controller.setMemberAudio(
      'peer-a',
      volumeOffsetPercent: 10,
      muted: false,
      persist: false,
    );
    final f2 = controller.setMemberAudio(
      'peer-a',
      volumeOffsetPercent: 20,
      muted: true,
      persist: true,
    );
    final f3 = controller.setMemberAudio(
      'peer-a',
      volumeOffsetPercent: -40,
      muted: false,
      persist: false,
    );
    firstMemberDone.complete();
    await Future.wait([f1, f2, f3]);
    expect(core.memberAudioCalls.length, 2);
    expect(core.memberAudioCalls.last, (
      uid: 'peer-a',
      offset: -40,
      muted: false,
      persist: true,
    ));

    // Preserves current customFiles when updating sound cue config.
    await controller.setSoundCuesConfig(
      const CoreSoundCuesSettings(
        enabled: false,
        volumePercent: 80,
        events: CoreSoundCueEventToggles(
          connection: true,
          channel: false,
          poke: true,
          directMessage: true,
          microphone: true,
          speaker: true,
          screenShare: false,
        ),
        customFiles: [],
      ),
      persist: true,
    );
    expect(core.soundCuesCalls.single.config.customFiles, custom.customFiles);
    expect(core.soundCuesCalls.single.config.enabled, isFalse);

    // Disconnecting preserves member audio overrides and sound cue config.
    events.add(const CoreEvent.state(state: CoreSessionState.disconnected()));
    await pumpEventQueue();
    final afterDisconnect = container.read(sessionViewProvider);
    expect(afterDisconnect.memberVolumeOffsetFor('peer-a'), -40);
    expect(afterDisconnect.soundCues.volumePercent, 80);
    expect(afterDisconnect.soundCues.customFiles, custom.customFiles);
  });

  test('connect maps Timeout, silences ConnectCancelled/ConnectRejected/IdentityUpgradeStarted, and clears upgrade banner on cancel', () async {
    final events = StreamController<CoreEvent>.broadcast(sync: true);
    final core = _ConnectOutcomeCore(events);
    final container = ProviderContainer(
      overrides: [coreSessionProvider.overrideWithValue(core)],
    );
    addTearDown(() async {
      container.dispose();
      await events.close();
    });

    final l10n = container.read(appLocalizationsProvider);
    final notices = <AppNotice>[];
    final sub = container.listen(noticeCenterProvider, (_, next) {
      if (next.isNotEmpty) {
        notices.add(next.first);
      }
    });
    addTearDown(sub.close);

    // 1. Timeout shows noticeConnectTimeout rather than generic connect failed.
    core.onConnect = () async {
      throw const CoreError.timeout(message: 'connection timed out');
    };
    expect(
      await container
          .read(sessionViewProvider.notifier)
          .connect(id: 'srv1:9987', nickname: 'Alice'),
      isFalse,
    );
    expect(notices.length, 1);
    expect(notices.single.message, l10n.noticeConnectTimeout);
    expect(notices.single.tone, NoticeTone.error);

    // 2. ConnectCancelled ends silently with no notice.
    notices.clear();
    core.onConnect = () async {
      throw const CoreError.connectCancelled();
    };
    expect(
      await container
          .read(sessionViewProvider.notifier)
          .connect(id: 'srv1:9987', nickname: 'Alice'),
      isFalse,
    );
    expect(notices, isEmpty);

    // 3. Cold-connect ban emits Kicked and throws ConnectRejected -> single ban notice (no double red box).
    notices.clear();
    core.onConnect = () async {
      events.add(
        const CoreEvent.kicked(
          kind: CoreKickKind.ban,
          invokerName: 'Mod',
          reason: 'Flood',
          banDurationMs: 60000,
        ),
      );
      throw const CoreError.connectRejected();
    };
    expect(
      await container
          .read(sessionViewProvider.notifier)
          .connect(id: 'srv1:9987', nickname: 'Alice'),
      isFalse,
    );
    expect(notices.length, 1);
    expect(notices.single.tone, NoticeTone.error);
    expect(notices.single.message, contains('Flood'));

    // 4. Identity upgrade started emits info notice + sets target; cancelling clears target silently.
    notices.clear();
    core.onConnect = () async {
      events.add(const CoreEvent.state(state: CoreSessionState.disconnected()));
      events.add(
        const CoreEvent.identityUpgrade(identityId: 'default', from: 8, to: 13),
      );
      throw const CoreError.identityUpgradeStarted();
    };
    expect(
      await container
          .read(sessionViewProvider.notifier)
          .connect(id: 'srv1:9987', nickname: 'Alice'),
      isFalse,
    );
    expect(notices.length, 1);
    expect(notices.single.tone, NoticeTone.info);
    expect(notices.single.message, l10n.identityUpgrading(13));
    expect(container.read(sessionViewProvider).identityUpgradeTarget, 13);

    notices.clear();
    await container.read(sessionViewProvider.notifier).cancelIdentityUpgrade();
    expect(core.cancelIdentityUpgradeCalls, 1);
    expect(container.read(sessionViewProvider).identityUpgradeTarget, isNull);
    expect(notices, isEmpty);

    // 5. Local nickname bounds reject <3 chars (including 2-char CJK) and >30 chars before FFI,
    //    while allowing 30 Chinese characters (90 UTF-8 bytes) and surfacing CoreError.invalidParameterSize.
    notices.clear();
    var connectInvocations = 0;
    core.onConnect = () async {
      connectInvocations++;
    };
    for (final invalid in ['ab', '测试', '测' * 31]) {
      expect(
        await container
            .read(sessionViewProvider.notifier)
            .connect(id: 'srv1:9987', nickname: invalid),
        isFalse,
      );
      expect(
        await container
            .read(sessionViewProvider.notifier)
            .updateNickname(invalid),
        isFalse,
      );
    }
    expect(connectInvocations, 0);
    expect(notices.length, 6);
    expect(
      notices.every((n) => n.message == l10n.nicknameInvalidLength(3, 30)),
      isTrue,
    );

    notices.clear();
    final thirtyChinese = '测' * 30;
    expect(
      await container
          .read(sessionViewProvider.notifier)
          .connect(id: 'srv1:9987', nickname: thirtyChinese),
      isTrue,
    );
    expect(connectInvocations, 1);
    expect(notices, isEmpty);

    // 6. FloodBan event surfaces temporary rate-limit notice with duration, separate from manual ban.
    notices.clear();
    core.onConnect = () async {
      events.add(
        const CoreEvent.kicked(
          kind: CoreKickKind.floodBan,
          invokerName: '',
          reason: '',
          banDurationMs: 300000,
        ),
      );
      throw const CoreError.connectRejected();
    };
    expect(
      await container
          .read(sessionViewProvider.notifier)
          .connect(id: 'srv1:9987', nickname: 'Alice'),
      isFalse,
    );
    expect(notices.length, 1);
    expect(
      notices.single.message,
      l10n.noticeFloodBannedWithDuration(formatBanDuration(300000, l10n)),
    );

    // 7. Server-returned CoreError.invalidParameterSize maps to clear localized copy.
    notices.clear();
    core.onConnect = () async {
      throw const CoreError.invalidParameterSize();
    };
    expect(
      await container
          .read(sessionViewProvider.notifier)
          .connect(id: 'srv1:9987', nickname: 'Alice'),
      isFalse,
    );
    expect(notices.length, 1);
    expect(notices.single.message, l10n.noticeInvalidParameterSize);
  });

  test('describeCoreError maps all identity CoreError variants and notice code session.identity_store_locked', () {
    final en = lookupAppLocalizations(const Locale('en'));
    expect(
      describeCoreError(
        const CoreError.identityStoreLocked(message: 'locked'),
        en,
      ),
      en.errorIdentityStoreLocked,
    );
    expect(
      describeCoreError(const CoreError.identityNotFound(), en),
      en.errorIdentityNotFound,
    );
    expect(
      describeCoreError(const CoreError.identityCorrupted(), en),
      en.errorIdentityCorrupted,
    );
    expect(
      describeCoreError(
        const CoreError.identityAlreadyExists(existingId: 'id-1'),
        en,
      ),
      en.errorIdentityAlreadyExists,
    );
    expect(
      describeCoreError(const CoreError.identityInUse(), en),
      en.errorIdentityInUse,
    );
    expect(
      describeCoreError(const CoreError.identityIsLast(), en),
      en.errorIdentityIsLast,
    );
    expect(
      describeCoreError(const CoreError.identityUpgrading(), en),
      en.errorIdentityUpgrading,
    );
    expect(
      describeCoreError(
        const CoreError.identityImportTooLarge(maxBytes: 65536),
        en,
      ),
      en.errorIdentityImportTooLarge(formatByteSize(65536)),
    );
    expect(
      describeCoreError(const CoreError.identityImportInvalid(), en),
      en.errorIdentityImportInvalid,
    );
    expect(
      describeCoreError(const CoreError.identityImportReadFailed(), en),
      en.errorIdentityImportReadFailed,
    );
    expect(
      describeBackendNotice('session.identity_store_locked', en),
      en.noticeIdentityStoreLocked,
    );
  });

  test('SessionView derives effective identity, server counts, and SessionController orchestrates multi-identity commands', () async {
    final events = StreamController<CoreEvent>.broadcast(sync: true);
    final core = _MultiIdentityCore(events);
    var diskSaves = 0;
    final store = PreferencesStore.inMemory(
      preferences: const SessionPreferences(nickname: 'Initial', locale: 'en'),
      ffiSaver: ({required String uiJson, bool? noiseSuppression}) async {
        diskSaves++;
        return uiJson;
      },
    );
    final container = ProviderContainer(
      overrides: [
        coreSessionProvider.overrideWithValue(core),
        preferencesStoreProvider.overrideWithValue(store),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await events.close();
    });

    final controller = container.read(sessionViewProvider.notifier);
    await Future<void>.delayed(Duration.zero);

    // Initial listIdentities populates SessionView and mirrors nickname without disk write.
    expect(container.read(sessionViewProvider).identities, hasLength(3));
    expect(container.read(sessionViewProvider).activeIdentityId, 'id-main');
    expect(container.read(preferencesProvider).nickname, 'MainNick');
    expect(diskSaves, 0);

    // Effective identity & server counts (bound corrupted identity stays bound, only missing IDs fall back).
    events.add(
      const CoreEvent.servers(
        profiles: <ServerProfileView>[
          ServerProfileView(
            id: 's1',
            label: 'S1',
            host: 's1.example.com',
            port: 9987,
          ),
          ServerProfileView(
            id: 's2',
            label: 'S2',
            host: 's2.example.com',
            port: 9987,
            identityId: 'id-alt',
          ),
          ServerProfileView(
            id: 's3',
            label: 'S3',
            host: 's3.example.com',
            port: 9987,
            identityId: 'id-missing',
          ),
          ServerProfileView(
            id: 's4',
            label: 'S4',
            host: 's4.example.com',
            port: 9987,
            identityId: 'id-broken',
          ),
        ],
      ),
    );
    final view = container.read(sessionViewProvider);
    expect(view.effectiveIdentityForServer(view.servers[0])?.id, 'id-main');
    expect(view.effectiveIdentityForServer(view.servers[1])?.id, 'id-alt');
    expect(view.effectiveIdentityForServer(view.servers[2])?.id, 'id-main');
    expect(view.effectiveIdentityForServer(view.servers[3])?.id, 'id-broken');
    expect(view.serverCountForIdentity('id-main'), 2);
    expect(view.serverCountForIdentity('id-alt'), 1);
    expect(view.serverCountForIdentity('id-broken'), 1);
    expect(view.boundServerCountForIdentity('id-main'), 0);
    expect(view.boundServerCountForIdentity('id-alt'), 1);
    expect(view.boundServerCountForIdentity('id-broken'), 1);

    // createIdentity passes setActive atomically in a single FFI call.
    final created = await controller.createIdentity(
      nickname: 'CreatedNick',
      setActive: true,
    );
    expect(created?.id, 'id-created');
    expect(core.calls, ['create:CreatedNick:active=true']);
    expect(container.read(preferencesProvider).nickname, 'CreatedNick');
    expect(diskSaves, 0);

    // importTs3Identity passes setActive atomically and preserves '' vs null nickname contract.
    final preview = await controller.previewTs3IdentityImport('/tmp/id.ini');
    expect(preview?.securityLevel, 16);
    final imported = await controller.importTs3Identity(
      path: '/tmp/id.ini',
      nickname: 'ImportedNick',
      setActive: true,
    );
    expect(imported?.id, 'id-imported');
    expect(core.calls.sublist(1), [
      'preview:/tmp/id.ini',
      'import:/tmp/id.ini:ImportedNick:active=true',
    ]);

    final importedCleared = await controller.importTs3Identity(
      path: '/tmp/cleared.ini',
      nickname: '   ',
      setActive: false,
    );
    expect(importedCleared?.nickname, SessionPreferences.fallbackNickname);
    expect(core.calls.last, 'import:/tmp/cleared.ini::active=false');

    final importedSuggested = await controller.importTs3Identity(
      path: '/tmp/suggested.ini',
      nickname: null,
      setActive: false,
    );
    expect(importedSuggested?.nickname, 'Ts3Nick');
    expect(core.calls.last, 'import:/tmp/suggested.ini:null:active=false');

    // updateNickname while connected with bound identity routes to connectedIdentityId.
    events.add(
      const CoreEvent.state(
        state: CoreSessionState.connected(clientId: 1, channelId: 5),
        connectedIdentityId: 'id-alt',
      ),
    );
    expect(container.read(sessionViewProvider).connectedIdentityId, 'id-alt');
    expect(await controller.updateNickname('BoundRenamed'), isTrue);
    expect(core.calls.last, 'rename:id-alt:BoundRenamed');

    // updateNickname while disconnected routes to activeIdentityId.
    events.add(const CoreEvent.state(state: CoreSessionState.disconnected()));
    expect(container.read(sessionViewProvider).connectedIdentityId, isNull);
    expect(await controller.updateNickname('ActiveRenamed'), isTrue);
    expect(core.calls.last, 'rename:id-imported:ActiveRenamed');

    // identityUpgrade tracks identityUpgradeIdentityId and clears on upgraded.
    events.add(
      const CoreEvent.identityUpgrade(identityId: 'id-alt', from: 8, to: 14),
    );
    expect(
      container.read(sessionViewProvider).identityUpgradeIdentityId,
      'id-alt',
    );
    events.add(
      const CoreEvent.identityUpgraded(identityId: 'id-alt', level: 14),
    );
    expect(
      container.read(sessionViewProvider).identityUpgradeIdentityId,
      isNull,
    );

    // deleteIdentity calls FFI and clears snapshot revision.
    expect(await controller.deleteIdentity('id-created'), isTrue);
    expect(core.calls.last, 'delete:id-created');
  });

  test('audioDevicesChanged event emits on audioDeviceChangeBusProvider only when side effects are allowed', () async {
    final events = StreamController<CoreEvent>.broadcast(sync: true);
    final core = _Core(events);
    final hydration = SessionHydrationView(
      state: const CoreSessionState.disconnected(),
      connectionEpoch: 0,
      activeServerId: null,
      servers: const [],
      identities: const IdentityListView(activeIdentityId: '', identities: []),
      serverIcons: const [],
      channels: const [],
      clients: const [],
      messages: const [],
      latestMessageSeq: 0,
      voice: const CoreVoiceState(
        muted: false,
        deafened: false,
        away: false,
        pttMode: false,
        pttActive: false,
        inputReady: true,
        outputReady: true,
      ),
      speaking: Int32List(0),
      selfSpeaking: false,
      streams: const [],
      network: null,
      powerMode: CorePowerMode.foreground,
      activeTransferCount: 0,
      soundCues: const CoreSoundCuesSettings(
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
        customFiles: [],
      ),
    );
    final bootstrap = SessionBootstrap.fromHydration(
      hydration,
      reattached: true,
      bufferedEvents: const [CoreEvent.audioDevicesChanged()],
    );
    final container = ProviderContainer(
      overrides: [
        coreSessionProvider.overrideWithValue(core),
        sessionBootstrapProvider.overrideWithValue(bootstrap),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await events.close();
    });

    var busEvents = 0;
    final busSub = container
        .read(audioDeviceChangeBusProvider)
        .stream
        .listen((_) => busEvents++);
    addTearDown(busSub.cancel);

    // Hydration replay runs with allowSideEffects: false and must not emit on the bus.
    final sessionSub = container.listen(sessionViewProvider, (_, _) {});
    addTearDown(sessionSub.close);
    expect(busEvents, 0);

    // Live events run with allowSideEffects: true and forward to the bus.
    events.add(const CoreEvent.audioDevicesChanged());
    expect(busEvents, 1);
  });

  test('Android audio routing devicesChanged notifies CoreSession and unsubscribes on dispose', () async {
    final events = StreamController<CoreEvent>.broadcast(sync: true);
    final core = _AudioRoutingCore(events);
    final routingPlatform = _FakeAndroidAudioRoutingPlatform();
    final routingController = AndroidAudioRoutingController(
      platform: routingPlatform,
      isAndroidOverride: true,
    );

    final container = ProviderContainer(
      overrides: [
        coreSessionProvider.overrideWithValue(core),
        androidAudioRoutingProvider.overrideWithValue(routingController),
      ],
    );
    addTearDown(() async {
      await routingPlatform.dispose();
      await events.close();
    });

    final sessionSub = container.listen(sessionViewProvider, (_, _) {});
    addTearDown(sessionSub.close);

    expect(routingPlatform.hasDevicesChangedListeners, isTrue);

    routingPlatform.emitDevicesChanged();
    expect(core.notifyAudioDevicesChangedCalls, 1);

    routingPlatform.emitDevicesChanged();
    expect(core.notifyAudioDevicesChangedCalls, 2);

    container.dispose();
    expect(routingPlatform.hasDevicesChangedListeners, isFalse);

    routingPlatform.emitDevicesChanged();
    expect(core.notifyAudioDevicesChangedCalls, 2);
  });
}

class _MultiIdentityCore extends _Core {
  _MultiIdentityCore(super.eventsController);

  final calls = <String>[];
  String _activeId = 'id-main';
  final List<IdentityView> _identities = <IdentityView>[
    const IdentityView(
      id: 'id-main',
      nickname: 'MainNick',
      sha1Uid: 'sha1-main',
      sha256Uid: 'sha256-main',
      securityLevel: 8,
      createdAt: 1000,
    ),
    const IdentityView(
      id: 'id-alt',
      nickname: 'AltNick',
      sha1Uid: 'sha1-alt',
      sha256Uid: 'sha256-alt',
      securityLevel: 10,
      createdAt: 2000,
    ),
    const IdentityView(
      id: 'id-broken',
      nickname: 'BrokenNick',
      sha1Uid: '',
      sha256Uid: '',
      securityLevel: 0,
      createdAt: 2500,
      corrupted: true,
    ),
  ];

  void _emitIdentities() {
    eventsController.add(
      CoreEvent.identities(
        list: IdentityListView(
          activeIdentityId: _activeId,
          identities: List<IdentityView>.unmodifiable(_identities),
        ),
      ),
    );
  }

  @override
  Future<IdentityListView> listIdentities() async => IdentityListView(
    activeIdentityId: _activeId,
    identities: List<IdentityView>.unmodifiable(_identities),
  );

  @override
  Future<IdentityView> createIdentity({
    required String nickname,
    required bool setActive,
  }) async {
    calls.add('create:$nickname:active=$setActive');
    final created = IdentityView(
      id: 'id-created',
      nickname: nickname,
      sha1Uid: 'sha1-created',
      sha256Uid: 'sha256-created',
      securityLevel: 8,
      createdAt: 3000,
    );
    _identities.add(created);
    if (setActive) {
      _activeId = created.id;
    }
    _emitIdentities();
    return created;
  }

  @override
  Future<void> setActiveIdentity({required String id}) async {
    calls.add('setActive:$id');
    _activeId = id;
    _emitIdentities();
  }

  @override
  Future<IdentityView> renameIdentity({
    required String id,
    required String nickname,
  }) async {
    calls.add('rename:$id:$nickname');
    final index = _identities.indexWhere((e) => e.id == id);
    final old = _identities[index];
    final updated = IdentityView(
      id: old.id,
      nickname: nickname,
      sha1Uid: old.sha1Uid,
      sha256Uid: old.sha256Uid,
      securityLevel: old.securityLevel,
      createdAt: old.createdAt,
    );
    _identities[index] = updated;
    _emitIdentities();
    return updated;
  }

  @override
  Future<void> deleteIdentity({required String id}) async {
    calls.add('delete:$id');
    _identities.removeWhere((e) => e.id == id);
    _emitIdentities();
  }

  @override
  Future<Ts3IdentityImportPreviewView> previewTs3IdentityImport({
    required String path,
  }) async {
    calls.add('preview:$path');
    return const Ts3IdentityImportPreviewView(
      sha1Uid: 'sha1-imported',
      sha256Uid: 'sha256-imported',
      securityLevel: 16,
      suggestedNickname: 'Ts3Nick',
    );
  }

  @override
  Future<IdentityView> importTs3Identity({
    required String path,
    String? nickname,
    required bool setActive,
  }) async {
    calls.add('import:$path:${nickname ?? 'null'}:active=$setActive');
    final resolvedNickname = nickname == null
        ? 'Ts3Nick'
        : (nickname.trim().isEmpty
              ? SessionPreferences.fallbackNickname
              : nickname.trim());
    final imported = IdentityView(
      id: 'id-imported',
      nickname: resolvedNickname,
      sha1Uid: 'sha1-imported',
      sha256Uid: 'sha256-imported',
      securityLevel: 16,
      createdAt: 4000,
    );
    _identities.add(imported);
    if (setActive) {
      _activeId = imported.id;
    }
    _emitIdentities();
    return imported;
  }
}

class _AudioCueCore extends _Core {
  _AudioCueCore(super.eventsController);

  Completer<void>? memberAudioBlocker;
  final memberAudioCalls =
      <({String uid, int offset, bool muted, bool persist})>[];
  final soundCuesCalls = <({CoreSoundCuesSettings config, bool persist})>[];

  @override
  Future<void> setMemberAudio({
    required String uid,
    required int volumeOffsetPercent,
    required bool muted,
    required bool persist,
  }) async {
    memberAudioCalls.add((
      uid: uid,
      offset: volumeOffsetPercent,
      muted: muted,
      persist: persist,
    ));
    final blocker = memberAudioBlocker;
    if (blocker != null && memberAudioCalls.length == 1) {
      await blocker.future;
    }
  }

  @override
  Future<void> setSoundCuesConfig({
    required CoreSoundCuesSettings config,
    required bool persist,
  }) async {
    soundCuesCalls.add((config: config, persist: persist));
  }
}

class _ChannelIconCore extends Fake implements CoreSession {
  final requests = <Completer<Uint8List>>[];

  @override
  Future<Uint8List> fetchIcon({required int iconId}) {
    final response = Completer<Uint8List>();
    requests.add(response);
    return response.future;
  }
}

class _ChannelIconController extends SessionController {
  @override
  SessionView build() => const SessionView(
    activeServerId: 'a',
    connectionEpoch: 1,
    state: CoreSessionState.connected(clientId: 1, channelId: 1),
  );

  void switchServer() =>
      state = state.copyWith(activeServerId: 'b', connectionEpoch: 2);
}

class _PermissionCore extends _Core {
  _PermissionCore(super.eventsController);

  final calls = <String>[];

  @override
  Future<AudioDevicesView> listAudioDevices() async => const AudioDevicesView(
    inputs: [AudioDeviceView(id: 'mic-1', name: 'Mic 1', isDefault: false)],
    outputs: [
      AudioDeviceView(id: 'spk-1', name: 'Speaker 1', isDefault: false),
    ],
  );

  @override
  Future<void> setMicrophonePermission({required bool granted}) async {
    calls.add('micPermitted:$granted');
  }

  @override
  Future<void> setMuted({required bool muted}) async {
    calls.add('muted:$muted');
  }

  @override
  Future<void> disconnect() async {
    calls.add('disconnect');
  }

  @override
  Future<void> connect({
    required String id,
    required String nickname,
    ConnectAuthOptionsView? options,
  }) async {
    calls.add('connect:$id');
  }

  @override
  Future<void> setAudioDevices({String? input, String? output}) async {
    calls.add('devices:$input,$output');
  }
}

class _FakePermissionGateway implements MicrophonePermissionGateway {
  MicrophonePermissionStatus nextStatus = MicrophonePermissionStatus.granted;
  int openSettingsCalls = 0;

  @override
  bool get enforcesRuntimePermission => true;

  @override
  Future<MicrophonePermissionStatus> request() async => nextStatus;

  @override
  Future<bool> openSettings() async {
    openSettingsCalls++;
    return true;
  }
}

class _SessionServiceCore extends _PermissionCore {
  _SessionServiceCore(super.eventsController);

  @override
  Future<void> disconnect() async {
    await super.disconnect();
    eventsController.add(
      const CoreEvent.state(state: CoreSessionState.disconnected()),
    );
  }

  @override
  Future<void> stopScreenShare() async {
    calls.add('stopScreenShare');
  }
}

class _FakeStreamPublisher extends StreamPublisherController {
  final stopCalls = <bool>[];

  @override
  StreamPublisherState build() => const StreamPublisherState();

  void setSharing(bool isSharing) {
    state = state.copyWith(isSharing: isSharing);
  }

  @override
  Future<void> stopScreenShare({bool notifyServer = true}) async {
    stopCalls.add(notifyServer);
    state = state.copyWith(isSharing: false, isStarting: false);
  }
}

class _FakeAndroidSessionServiceGateway
    implements AndroidSessionServiceGateway {
  _FakeAndroidSessionServiceGateway({
    required this.isSupported,
    this.notificationPermissionGranted = true,
  });

  @override
  final bool isSupported;

  final bool notificationPermissionGranted;
  final syncedStates = <AndroidSessionNotificationState>[];
  final _actions = StreamController<AndroidSessionServiceAction>.broadcast(
    sync: true,
  );
  int permissionRequests = 0;
  int stopCalls = 0;

  bool get hasListeners => _actions.hasListener;

  void emitAction(AndroidSessionServiceAction action) {
    _actions.add(action);
  }

  @override
  Future<bool> requestNotificationPermission() async {
    permissionRequests++;
    return notificationPermissionGranted;
  }

  @override
  Future<bool> syncSession(AndroidSessionNotificationState state) async {
    syncedStates.add(state);
    return true;
  }

  @override
  Future<void> stopSession() async {
    stopCalls++;
  }

  @override
  Stream<AndroidSessionServiceAction> get actions =>
      isSupported ? _actions.stream : const Stream.empty();

  Future<void> dispose() => _actions.close();
}

class _SpyAndroidAudioRoutingController extends AndroidAudioRoutingController {
  _SpyAndroidAudioRoutingController({super.platform})
    : super(isAndroidOverride: true);

  int syncRouteCalls = 0;

  @override
  Future<void> syncRoute({
    required bool sessionActive,
    String? outputDeviceId,
    String? inputDeviceId,
    required bool micActive,
  }) {
    syncRouteCalls++;
    return super.syncRoute(
      sessionActive: sessionActive,
      outputDeviceId: outputDeviceId,
      inputDeviceId: inputDeviceId,
      micActive: micActive,
    );
  }
}

class _FakeAndroidAudioRoutingPlatform implements AndroidAudioRoutingPlatform {
  final syncedStates = <AndroidAudioRoutingState>[];
  final _devicesChanged = StreamController<void>.broadcast(sync: true);
  int resetCalls = 0;

  bool get hasDevicesChangedListeners => _devicesChanged.hasListener;

  void emitDevicesChanged() {
    _devicesChanged.add(null);
  }

  @override
  Stream<void> get devicesChanged => _devicesChanged.stream;

  @override
  Future<void> syncAudioRoute(AndroidAudioRoutingState state) async {
    syncedStates.add(state);
  }

  @override
  Future<void> resetAudioRoute() async {
    resetCalls++;
  }

  @override
  Future<void> dispose() => _devicesChanged.close();
}

class _AudioRoutingCore extends _PermissionCore {
  _AudioRoutingCore(
    super.eventsController, {
    this.currentInputId,
    this.currentOutputId,
    this.pendingListReply,
  });

  String? currentInputId;
  String? currentOutputId;
  final Completer<AudioDevicesView>? pendingListReply;
  int listAudioDevicesCalls = 0;
  int notifyAudioDevicesChangedCalls = 0;

  @override
  void notifyAudioDevicesChanged() {
    notifyAudioDevicesChangedCalls++;
  }

  @override
  Future<AudioDevicesView> listAudioDevices() {
    listAudioDevicesCalls++;
    final pending = pendingListReply;
    if (pending != null && listAudioDevicesCalls == 1) {
      return pending.future;
    }
    return Future<AudioDevicesView>.value(
      AudioDevicesView(
        inputs: const [
          AudioDeviceView(
            id: 'aaudio:7',
            name: 'Built-in Mic (Microphone)',
            isDefault: false,
          ),
          AudioDeviceView(
            id: 'aaudio:9',
            name: 'BT Headset (Headset)',
            isDefault: false,
          ),
        ],
        outputs: const [
          AudioDeviceView(
            id: 'aaudio:1',
            name: 'Phone (Earpiece)',
            isDefault: false,
          ),
          AudioDeviceView(
            id: 'aaudio:2',
            name: 'Phone (Speaker)',
            isDefault: false,
          ),
        ],
        currentInputId: currentInputId,
        currentOutputId: currentOutputId,
      ),
    );
  }

  @override
  Future<void> setAudioDevices({String? input, String? output}) async {
    currentInputId = input;
    currentOutputId = output;
    await super.setAudioDevices(input: input, output: output);
  }
}

class _ConnectOutcomeCore extends _Core {
  _ConnectOutcomeCore(super.eventsController);

  Future<void> Function()? onConnect;
  int cancelIdentityUpgradeCalls = 0;

  @override
  Future<void> disconnect() async {}

  @override
  Future<void> connect({
    required String id,
    required String nickname,
    ConnectAuthOptionsView? options,
  }) async {
    final handler = onConnect;
    if (handler != null) {
      await handler();
    }
  }

  @override
  Future<void> cancelIdentityUpgrade() async {
    cancelIdentityUpgradeCalls++;
  }
}
