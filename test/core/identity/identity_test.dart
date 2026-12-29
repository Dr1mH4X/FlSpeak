import 'dart:async';
import 'dart:io';

import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:talker/talker.dart' show LogLevel;

import 'package:flspeak/core/identity/avatars.dart';
import 'package:flspeak/core/identity/identity.dart';
import 'package:flspeak/core/logging/json_lines_file_observer.dart';
import 'package:flspeak/core/logging/logger.dart';
import 'package:flspeak/core/models.dart';
import 'package:flspeak/core/preferences.dart';
import 'package:flspeak/core/providers.dart';

final _preview = Uint8List.fromList([
  0x89,
  0x50,
  0x4E,
  0x47,
  0x0D,
  0x0A,
  0x1A,
  0x0A,
  0x00,
  0x00,
  0x00,
  0x0D,
  0x49,
  0x48,
  0x44,
  0x52,
]);

final _fresh = Uint8List.fromList([
  0x89,
  0x50,
  0x4E,
  0x47,
  0x0D,
  0x0A,
  0x1A,
  0x0A,
  0x00,
  0x00,
  0x00,
  0x0D,
  0x49,
  0x48,
  0x44,
  0x53,
]);

class _Core extends Fake implements CoreSession {
  _Core({this.avatar});

  final Future<Uint8List?>? avatar;
  final requests = <String>[];
  Uint8List? snapshot;

  @override
  Stream<CoreEvent> events() => const Stream<CoreEvent>.empty();

  @override
  Future<List<ServerProfileView>> listServers() async => const [];

  @override
  Future<List<ServerIconView>> listServerIcons() async => const [];

  @override
  Future<IdentityListView> listIdentities() async =>
      const IdentityListView(activeIdentityId: '', identities: []);

  @override
  Future<Uint8List?> fetchAvatar({required String uid}) {
    requests.add(uid);
    return (avatar ?? Future.value(null)).then((bytes) {
      if (bytes != null) {
        snapshot = bytes;
      }
      return bytes;
    });
  }

  @override
  Future<Uint8List?> loadSelfAvatarSnapshot({String? identityId}) async =>
      snapshot;

  @override
  Future<void> uploadAvatar({required List<int> bytes}) async {
    snapshot = Uint8List.fromList(bytes);
  }

  @override
  Future<void> deleteAvatar() async {
    snapshot = null;
  }
}

class _ConnectedSession extends SessionController {
  @override
  SessionView build() => super.build().copyWith(
    state: const CoreSessionState.connected(clientId: 1, channelId: 5),
    activeServerId: 'server-1',
    clients: const [
      ClientView(id: 1, nickname: 'Self', uid: 'self-uid', channelId: 5),
    ],
  );
}

class _RootListener extends ConsumerWidget {
  const _RootListener();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(selfAvatarBytesProvider);
    ref.listen<Uint8List?>(selfAvatarBytesProvider, (previous, next) {
      if (next != null && next != previous) {
        unawaited(ref.read(identityAvatarPreviewProvider.notifier).refresh());
      }
    });
    return const SizedBox.shrink();
  }
}

ProviderContainer _container({
  required SessionController Function() session,
  required CoreSession core,
  Uint8List? preview,
}) {
  return ProviderContainer(
    overrides: [
      coreSessionProvider.overrideWithValue(core),
      sessionViewProvider.overrideWith(session),
      identityAvatarInitialBytesProvider.overrideWithValue(preview),
    ],
  );
}

/// 与 `TsClientApp` 的根级监听保持一致。
ProviderSubscription<Uint8List?> _listenToSelfAvatar(
  ProviderContainer container,
) {
  return container.listen(selfAvatarBytesProvider, (_, bytes) {
    if (bytes != null) {
      unawaited(
        container.read(identityAvatarPreviewProvider.notifier).refresh(),
      );
    }
  }, fireImmediately: true);
}

void main() {
  testWidgets('disconnected identity avatar uses the snapshot', (tester) async {
    final core = _Core();
    final container = _container(
      session: SessionController.new,
      core: core,
      preview: _preview,
    );
    final subscription = container.listen(identityAvatarProvider, (_, _) {});
    await tester.pump();

    expect(container.read(identityAvatarProvider), _preview);
    expect(core.requests, isEmpty);

    subscription.close();
    container.dispose();
  });

  testWidgets('loading self avatar falls back to the snapshot', (tester) async {
    final pending = Completer<Uint8List?>();
    final core = _Core(avatar: pending.future);
    final container = _container(
      session: _ConnectedSession.new,
      core: core,
      preview: _preview,
    );
    final subscription = container.listen(identityAvatarProvider, (_, _) {});
    await tester.pump();

    expect(container.read(identityAvatarProvider), _preview);
    expect(core.requests, ['self-uid']);

    pending.complete(_fresh);
    await tester.pump();
    expect(container.read(identityAvatarProvider), _fresh);

    subscription.close();
    container.dispose();
  });

  testWidgets('server-side null overrides the snapshot while connected', (
    tester,
  ) async {
    final core = _Core(avatar: Future.value(null));
    final container = _container(
      session: _ConnectedSession.new,
      core: core,
      preview: _preview,
    );
    final subscription = container.listen(identityAvatarProvider, (_, _) {});
    await tester.pump();

    expect(container.read(identityAvatarProvider), isNull);

    subscription.close();
    container.dispose();
  });

  testWidgets('fetch failure keeps the snapshot', (tester) async {
    final pending = Completer<Uint8List?>();
    final core = _Core(avatar: pending.future);
    final container = _container(
      session: _ConnectedSession.new,
      core: core,
      preview: _preview,
    );
    final subscription = container.listen(identityAvatarProvider, (_, _) {});
    final failure = expectLater(
      container.read(memberAvatarProvider('self-uid').future),
      throwsA(isA<StateError>()),
    );

    pending.completeError(StateError('avatar unavailable'));
    await tester.pump();
    await failure;

    expect(container.read(identityAvatarProvider), _preview);

    subscription.close();
    container.dispose();
  });

  testWidgets('app-root wrapper flushes self avatar updates without a read', (
    tester,
  ) async {
    final pending = Completer<Uint8List?>();
    final core = _Core(avatar: pending.future);
    final container = _container(session: _ConnectedSession.new, core: core);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const _RootListener(),
      ),
    );
    await tester.pump();
    expect(container.read(identityAvatarPreviewProvider), isNull);

    pending.complete(_fresh);
    await tester.pump();
    await tester.pump();
    expect(container.read(identityAvatarPreviewProvider), _fresh);

    await tester.pumpWidget(const SizedBox.shrink());
    container.dispose();
  });

  testWidgets(
    'root listener writes successful self avatar fetches to the snapshot',
    (tester) async {
      final pending = Completer<Uint8List?>();
      final core = _Core(avatar: pending.future);
      final container = _container(session: _ConnectedSession.new, core: core);
      final subscription = _listenToSelfAvatar(container);
      await tester.pump();

      expect(container.read(identityAvatarPreviewProvider), isNull);
      pending.complete(_fresh);
      await tester.pump();
      container.read(selfAvatarBytesProvider);
      await tester.pump();
      expect(container.read(identityAvatarPreviewProvider), _fresh);

      subscription.close();
      container.dispose();
    },
  );

  testWidgets('root listener records an already cached self avatar', (
    tester,
  ) async {
    final pending = Completer<Uint8List?>();
    final core = _Core(avatar: pending.future);
    final container = _container(session: _ConnectedSession.new, core: core);
    final memberSubscription = container.listen(
      memberAvatarProvider('self-uid'),
      (_, _) {},
    );
    pending.complete(_fresh);
    await tester.pump();
    expect(
      container.read(memberAvatarProvider('self-uid')),
      isA<AsyncData<Uint8List?>>(),
    );

    final subscription = _listenToSelfAvatar(container);
    await tester.pump();
    expect(container.read(identityAvatarPreviewProvider), _fresh);

    subscription.close();
    memberSubscription.close();
    container.dispose();
  });

  testWidgets('root listener keeps the snapshot when the server returns null', (
    tester,
  ) async {
    final core = _Core(avatar: Future.value(null));
    final container = _container(
      session: _ConnectedSession.new,
      core: core,
      preview: _preview,
    );
    final subscription = _listenToSelfAvatar(container);
    await tester.pump();

    expect(container.read(identityAvatarPreviewProvider), _preview);

    subscription.close();
    container.dispose();
  });

  testWidgets('disconnected root listener does not request an avatar', (
    tester,
  ) async {
    final core = _Core();
    final container = _container(session: SessionController.new, core: core);
    final subscription = _listenToSelfAvatar(container);
    await tester.pump();

    expect(core.requests, isEmpty);

    subscription.close();
    container.dispose();
  });

  testWidgets('upload records the bytes and delete clears the snapshot', (
    tester,
  ) async {
    final core = _Core();
    final container = _container(session: _ConnectedSession.new, core: core);
    final subscription = container.listen(
      identityAvatarPreviewProvider,
      (_, _) {},
    );
    await tester.pump();
    final controller = container.read(sessionViewProvider.notifier);

    expect(await controller.uploadAvatar(_fresh), isTrue);
    await tester.pump();
    expect(container.read(identityAvatarPreviewProvider), _fresh);

    expect(await controller.deleteAvatar(), isTrue);
    await tester.pump();
    expect(container.read(identityAvatarPreviewProvider), isNull);

    subscription.close();
    container.dispose();
  });

  testWidgets(
    'async initial self avatar load populates preview without blocking and yields to newer refresh',
    (tester) async {
      final initialLoad = Completer<Uint8List?>();
      final core = _Core();
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          sessionViewProvider.overrideWith(SessionController.new),
          identityAvatarInitialLoadProvider.overrideWithValue(
            initialLoad.future,
          ),
        ],
      );
      addTearDown(container.dispose);

      expect(container.read(identityAvatarPreviewProvider), isNull);
      initialLoad.complete(_preview);
      await tester.pump();
      await tester.pump();
      expect(container.read(identityAvatarPreviewProvider), _preview);

      // Newer refresh takes precedence over a slower initial load.
      final slowInitial = Completer<Uint8List?>();
      final core2 = _Core()..snapshot = _fresh;
      final container2 = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core2),
          sessionViewProvider.overrideWith(SessionController.new),
          identityAvatarInitialLoadProvider.overrideWithValue(
            slowInitial.future,
          ),
        ],
      );
      addTearDown(container2.dispose);

      expect(container2.read(identityAvatarPreviewProvider), isNull);
      await container2.read(identityAvatarPreviewProvider.notifier).refresh();
      expect(container2.read(identityAvatarPreviewProvider), _fresh);

      slowInitial.complete(_preview);
      await tester.pump();
      expect(container2.read(identityAvatarPreviewProvider), _fresh);
    },
  );

  test('activeIdentityProvider derives from sessionViewProvider and falls back to preferences when empty', () async {
    final events = StreamController<CoreEvent>.broadcast(sync: true);
    final core = _MultiIdentityAvatarCore(events);
    final container = ProviderContainer(
      overrides: [
        coreSessionProvider.overrideWithValue(core),
        preferencesStoreProvider.overrideWithValue(
          PreferencesStore.inMemory(
            preferences: const SessionPreferences(nickname: 'PrefNick'),
          ),
        ),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await events.close();
    });

    final fallback = container.read(activeIdentityProvider);
    expect(fallback.id, isNull);
    expect(fallback.nickname, 'PrefNick');
    expect(fallback.hasExplicitNickname, isTrue);

    events.add(
      const CoreEvent.identities(
        list: IdentityListView(
          activeIdentityId: 'work',
          identities: <IdentityView>[
            IdentityView(
              id: 'default',
              nickname: 'FlSpeakUser',
              sha1Uid: 'sha1-default',
              sha256Uid: 'sha256-default',
              securityLevel: 8,
              createdAt: 1000,
            ),
            IdentityView(
              id: 'work',
              nickname: 'WorkNick',
              sha1Uid: 'sha1-work',
              sha256Uid: 'sha256-work',
              securityLevel: 14,
              createdAt: 2000,
            ),
          ],
        ),
      ),
    );

    final active = container.read(activeIdentityProvider);
    expect(active.id, 'work');
    expect(active.nickname, 'WorkNick');
    expect(active.hasExplicitNickname, isTrue);
    expect(active.securityLevel, 14);
    expect(active.sha1Uid, 'sha1-work');
    expect(active.sha256Uid, 'sha256-work');
    expect(active.corrupted, isFalse);
  });

  testWidgets(
    'switching active identity reloads preview snapshot and connected bound identity avoids avatar cross-talk',
    (tester) async {
      final events = StreamController<CoreEvent>.broadcast(sync: true);
      final core = _MultiIdentityAvatarCore(events)
        ..snapshots['id-a'] = _preview
        ..snapshots['id-b'] = _fresh
        ..onlineAvatar = Uint8List.fromList([1, 2, 3, 4]);
      final container = ProviderContainer(
        overrides: [coreSessionProvider.overrideWithValue(core)],
      );
      addTearDown(() async {
        container.dispose();
        await events.close();
      });

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: Consumer(
            builder: (context, ref, _) {
              ref.watch(identityAvatarProvider);
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      await tester.pump();

      events.add(
        const CoreEvent.identities(
          list: IdentityListView(
            activeIdentityId: 'id-a',
            identities: <IdentityView>[
              IdentityView(
                id: 'id-a',
                nickname: 'Alpha',
                sha1Uid: 'sha1-a',
                sha256Uid: 'sha256-a',
                securityLevel: 8,
                createdAt: 1000,
              ),
              IdentityView(
                id: 'id-b',
                nickname: 'Bravo',
                sha1Uid: 'sha1-b',
                sha256Uid: 'sha256-b',
                securityLevel: 10,
                createdAt: 2000,
              ),
            ],
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(container.read(sessionViewProvider).activeIdentityId, 'id-a');
      expect(container.read(activeIdentityProvider).id, 'id-a');
      expect(core.snapshotCalls, ['id-a']);
      expect(container.read(identityAvatarPreviewProvider), _preview);
      expect(container.read(identityAvatarProvider), _preview);

      // Connect using bound identity id-b while id-a remains active:
      // identityAvatarProvider must stay on id-a's offline snapshot, not id-b's online avatar.
      await container
          .read(sessionViewProvider.notifier)
          .connect(id: 'srv-1', nickname: 'Bravo');
      events.add(
        const CoreEvent.state(
          state: CoreSessionState.connected(clientId: 1, channelId: 5),
          connectedIdentityId: 'id-b',
        ),
      );
      events.add(
        const CoreEvent.snapshot(
          channels: <ChannelView>[],
          clients: <ClientView>[
            ClientView(id: 1, nickname: 'Bravo', uid: 'uid-b', channelId: 5),
          ],
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(container.read(identityAvatarProvider), _preview);
      expect(core.fetchAvatarCalls, isEmpty);

      // Upload avatar while connected as id-b updates id-b snapshot without overwriting id-a preview.
      final uploaded = Uint8List.fromList([9, 8, 7, 6]);
      expect(
        await container
            .read(sessionViewProvider.notifier)
            .uploadAvatar(uploaded),
        isTrue,
      );
      expect(container.read(identityAvatarPreviewProvider), _preview);
      expect(
        await container.read(identityAvatarSnapshotProvider('id-b').future),
        uploaded,
      );

      // Switch active identity to id-b -> loads id-b's snapshot and now reads online avatar since connectedIdentityId == activeIdentityId.
      events.add(
        const CoreEvent.identities(
          list: IdentityListView(
            activeIdentityId: 'id-b',
            identities: <IdentityView>[
              IdentityView(
                id: 'id-a',
                nickname: 'Alpha',
                sha1Uid: 'sha1-a',
                sha256Uid: 'sha256-a',
                securityLevel: 8,
                createdAt: 1000,
              ),
              IdentityView(
                id: 'id-b',
                nickname: 'Bravo',
                sha1Uid: 'sha1-b',
                sha256Uid: 'sha256-b',
                securityLevel: 10,
                createdAt: 2000,
              ),
            ],
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(container.read(identityAvatarPreviewProvider), uploaded);
      expect(container.read(identityAvatarProvider), core.onlineAvatar);
    },
  );

  test('ts3IdentityTypeGroup omits mimeTypes and cleanupPickedImportTempFile only deletes inside Android temp dir', () async {
    expect(ts3IdentityTypeGroup.extensions, equals(['ini']));
    expect(ts3IdentityTypeGroup.mimeTypes, isNull);

    final sandbox = await Directory.systemTemp.createTemp(
      'flspeak_import_cleanup_test_',
    );
    addTearDown(() async {
      if (await sandbox.exists()) {
        await sandbox.delete(recursive: true);
      }
    });

    final tempRoot = await Directory(p.join(sandbox.path, 'app_cache'))
        .create(recursive: true);
    final uuidDir = await Directory(p.join(tempRoot.path, 'uuid-1234'))
        .create(recursive: true);
    final copiedIni = File(p.join(uuidDir.path, 'ts3.ini'));
    await copiedIni.writeAsString('[Identity]\n');

    final outsideFile = File(p.join(sandbox.path, 'user_original.ini'));
    await outsideFile.writeAsString('[Identity]\n');

    // Desktop platform must never delete user files even if located in tempRoot.
    await cleanupPickedImportTempFile(
      copiedIni.path,
      platformOverride: TargetPlatform.macOS,
      tempDirProvider: () async => tempRoot,
    );
    expect(await copiedIni.exists(), isTrue);

    // Android must never delete files outside tempRoot.
    await cleanupPickedImportTempFile(
      outsideFile.path,
      platformOverride: TargetPlatform.android,
      tempDirProvider: () async => tempRoot,
    );
    expect(await outsideFile.exists(), isTrue);

    // Android deletes the copied file and removes the now-empty UUID subdirectory.
    await cleanupPickedImportTempFile(
      copiedIni.path,
      platformOverride: TargetPlatform.android,
      tempDirProvider: () async => tempRoot,
    );
    expect(await copiedIni.exists(), isFalse);
    expect(await uuidDir.exists(), isFalse);
    expect(await tempRoot.exists(), isTrue);

    // Android preserves non-empty sibling directories.
    final sharedDir = await Directory(p.join(tempRoot.path, 'uuid-shared'))
        .create(recursive: true);
    final firstFile = File(p.join(sharedDir.path, 'a.ini'));
    final keepFile = File(p.join(sharedDir.path, 'keep.txt'));
    await firstFile.writeAsString('a');
    await keepFile.writeAsString('keep');
    await cleanupPickedImportTempFile(
      firstFile.path,
      platformOverride: TargetPlatform.android,
      tempDirProvider: () async => tempRoot,
    );
    expect(await firstFile.exists(), isFalse);
    expect(await keepFile.exists(), isTrue);
    expect(await sharedDir.exists(), isTrue);
  });

  testWidgets(
    'cold-start initialLoad bytes survive activeId null->default transition and reload on subsequent switch',
    (tester) async {
      // Case 1: activeId becomes 'default' BEFORE initialLoad completes.
      final events1 = StreamController<CoreEvent>.broadcast(sync: true);
      final initialLoad1 = Completer<Uint8List?>();
      final core1 = _MultiIdentityAvatarCore(events1)
        ..snapshots['default'] = _preview
        ..snapshots['work'] = _fresh;
      final container1 = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core1),
          identityAvatarInitialLoadProvider.overrideWithValue(
            initialLoad1.future,
          ),
        ],
      );
      addTearDown(() async {
        container1.dispose();
        await events1.close();
      });

      final sub1 = container1.listen(identityAvatarPreviewProvider, (_, _) {});
      addTearDown(sub1.close);
      expect(container1.read(activeIdentityProvider).id, isNull);
      expect(container1.read(identityAvatarPreviewProvider), isNull);

      events1.add(
        const CoreEvent.identities(
          list: IdentityListView(
            activeIdentityId: 'default',
            identities: <IdentityView>[
              IdentityView(
                id: 'default',
                nickname: 'DefaultNick',
                sha1Uid: 'sha1-default',
                sha256Uid: 'sha256-default',
                securityLevel: 8,
                createdAt: 1000,
              ),
              IdentityView(
                id: 'work',
                nickname: 'WorkNick',
                sha1Uid: 'sha1-work',
                sha256Uid: 'sha256-work',
                securityLevel: 12,
                createdAt: 2000,
              ),
            ],
          ),
        ),
      );
      await tester.pump();
      expect(container1.read(activeIdentityProvider).id, 'default');
      // Must NOT issue a redundant FFI fetch while waiting for initialLoad.
      expect(core1.snapshotCalls, isEmpty);

      // Now initialLoad completes: preloaded bytes must be retained for 'default'.
      initialLoad1.complete(_preview);
      await tester.pump();
      await tester.pump();
      expect(container1.read(identityAvatarPreviewProvider), _preview);
      expect(core1.snapshotCalls, isEmpty);

      // Switching to a second distinct non-null identity reloads from FFI.
      events1.add(
        const CoreEvent.identities(
          list: IdentityListView(
            activeIdentityId: 'work',
            identities: <IdentityView>[
              IdentityView(
                id: 'default',
                nickname: 'DefaultNick',
                sha1Uid: 'sha1-default',
                sha256Uid: 'sha256-default',
                securityLevel: 8,
                createdAt: 1000,
              ),
              IdentityView(
                id: 'work',
                nickname: 'WorkNick',
                sha1Uid: 'sha1-work',
                sha256Uid: 'sha256-work',
                securityLevel: 12,
                createdAt: 2000,
              ),
            ],
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(core1.snapshotCalls, ['work']);
      expect(container1.read(identityAvatarPreviewProvider), _fresh);

      // Case 2: initialLoad completes BEFORE activeId becomes 'default'.
      final events2 = StreamController<CoreEvent>.broadcast(sync: true);
      final initialLoad2 = Completer<Uint8List?>();
      final core2 = _MultiIdentityAvatarCore(events2)
        ..snapshots['default'] = _preview
        ..snapshots['work'] = _fresh;
      final container2 = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core2),
          identityAvatarInitialLoadProvider.overrideWithValue(
            initialLoad2.future,
          ),
        ],
      );
      addTearDown(() async {
        container2.dispose();
        await events2.close();
      });

      final sub2 = container2.listen(identityAvatarPreviewProvider, (_, _) {});
      addTearDown(sub2.close);
      initialLoad2.complete(_preview);
      await tester.pump();
      await tester.pump();
      expect(container2.read(identityAvatarPreviewProvider), _preview);

      events2.add(
        const CoreEvent.identities(
          list: IdentityListView(
            activeIdentityId: 'default',
            identities: <IdentityView>[
              IdentityView(
                id: 'default',
                nickname: 'DefaultNick',
                sha1Uid: 'sha1-default',
                sha256Uid: 'sha256-default',
                securityLevel: 8,
                createdAt: 1000,
              ),
              IdentityView(
                id: 'work',
                nickname: 'WorkNick',
                sha1Uid: 'sha1-work',
                sha256Uid: 'sha256-work',
                securityLevel: 12,
                createdAt: 2000,
              ),
            ],
          ),
        ),
      );
      await tester.pump();
      expect(container2.read(identityAvatarPreviewProvider), _preview);
      expect(core2.snapshotCalls, isEmpty);

      events2.add(
        const CoreEvent.identities(
          list: IdentityListView(
            activeIdentityId: 'work',
            identities: <IdentityView>[
              IdentityView(
                id: 'default',
                nickname: 'DefaultNick',
                sha1Uid: 'sha1-default',
                sha256Uid: 'sha256-default',
                securityLevel: 8,
                createdAt: 1000,
              ),
              IdentityView(
                id: 'work',
                nickname: 'WorkNick',
                sha1Uid: 'sha1-work',
                sha256Uid: 'sha256-work',
                securityLevel: 12,
                createdAt: 2000,
              ),
            ],
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(core2.snapshotCalls, ['work']);
      expect(container2.read(identityAvatarPreviewProvider), _fresh);
    },
  );

  test('pickTs3IdentityFileWith logs PlatformException warning without path and rethrows', () async {
    final before = talker.history.length;
    await expectLater(
      pickTs3IdentityFileWith(
        ({acceptedTypeGroups = const []}) => Future.error(
          PlatformException(
            code: 'picker_error',
            message: 'native dialog failed',
          ),
        ),
      ),
      throwsA(isA<PlatformException>()),
    );

    final logs = talker.history
        .skip(before)
        .whereType<StructuredTalkerLog>()
        .where((e) => e.logLevel == LogLevel.warning)
        .toList();
    expect(logs, hasLength(1));
    expect(logs.single.title, 'app');
    expect(logs.single.fields?['operation'], 'openFile');
    expect(logs.single.fields?['code'], 'picker_error');
    expect(logs.single.fields?['error_type'], 'PlatformException');
  });

  test('IdentityAvatarPreviewController.refresh logs warning on FFI failure without swallowing', () async {
    final events = StreamController<CoreEvent>.broadcast(sync: true);
    final core = _FailingSnapshotCore(events);
    final container = ProviderContainer(
      overrides: [coreSessionProvider.overrideWithValue(core)],
    );
    addTearDown(() async {
      container.dispose();
      await events.close();
    });

    final before = talker.history.length;
    await container
        .read(identityAvatarPreviewProvider.notifier)
        .refresh(identityId: 'id-a');
    final logs = talker.history
        .skip(before)
        .whereType<StructuredTalkerLog>()
        .where((e) => e.logLevel == LogLevel.warning && e.title == 'app')
        .toList();
    expect(logs, isNotEmpty);
  });
}

class _FailingSnapshotCore extends _MultiIdentityAvatarCore {
  _FailingSnapshotCore(super.eventsController);

  @override
  Future<Uint8List?> loadSelfAvatarSnapshot({String? identityId}) =>
      Future.error(StateError('snapshot io failed'));
}

class _MultiIdentityAvatarCore extends Fake implements CoreSession {
  _MultiIdentityAvatarCore(this.eventsController);

  final StreamController<CoreEvent> eventsController;
  final snapshots = <String, Uint8List?>{};
  final snapshotCalls = <String?>[];
  final fetchAvatarCalls = <String>[];
  Uint8List? onlineAvatar;
  String? lastUploadedIdentity;

  @override
  Stream<CoreEvent> events() => eventsController.stream;

  @override
  Future<List<ServerProfileView>> listServers() async => const [];

  @override
  Future<List<ServerIconView>> listServerIcons() async => const [];

  @override
  Future<IdentityListView> listIdentities() async =>
      const IdentityListView(activeIdentityId: '', identities: []);

  @override
  Future<Uint8List?> loadSelfAvatarSnapshot({String? identityId}) async {
    snapshotCalls.add(identityId);
    if (identityId == null) {
      return null;
    }
    return snapshots[identityId];
  }

  @override
  Future<void> disconnect() async {
    eventsController.add(
      const CoreEvent.state(state: CoreSessionState.disconnected()),
    );
  }

  @override
  Future<void> connect({
    required String id,
    required String nickname,
    ConnectAuthOptionsView? options,
  }) async {}

  @override
  Future<Uint8List?> fetchAvatar({required String uid}) async {
    fetchAvatarCalls.add(uid);
    return onlineAvatar;
  }

  @override
  Future<void> uploadAvatar({required List<int> bytes}) async {
    snapshots['id-b'] = Uint8List.fromList(bytes);
    lastUploadedIdentity = 'id-b';
  }

  @override
  Future<void> deleteAvatar() async {
    snapshots['id-b'] = null;
  }
}
