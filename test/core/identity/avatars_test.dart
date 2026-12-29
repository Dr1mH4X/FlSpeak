import 'dart:async';
import 'dart:typed_data';

import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flspeak/core/identity/avatars.dart';
import 'package:flspeak/core/models.dart';
import 'package:flspeak/core/providers.dart';

class _Core extends Fake implements CoreSession {
  _Core([Stream<CoreEvent>? eventsStream])
    : _eventsStream = eventsStream ?? const Stream<CoreEvent>.empty();

  final Stream<CoreEvent> _eventsStream;
  final requests = <Completer<Uint8List?>>[];
  final requestedUids = <String>[];

  @override
  Stream<CoreEvent> events() => _eventsStream;

  @override
  Future<List<ServerProfileView>> listServers() async => const [];

  @override
  Future<List<ServerIconView>> listServerIcons() async => const [];

  @override
  Future<IdentityListView> listIdentities() async =>
      const IdentityListView(activeIdentityId: '', identities: []);

  @override
  Future<Uint8List?> fetchAvatar({required String uid}) {
    final reply = Completer<Uint8List?>();
    requests.add(reply);
    requestedUids.add(uid);
    return reply.future;
  }
}

class _Controller extends SessionController {
  @override
  SessionView build() => super.build().copyWith(
    activeServerId: 'a',
    connectionEpoch: 1,
    state: const CoreSessionState.connected(clientId: 1, channelId: 1),
  );
  void switchServer() =>
      state = state.copyWith(activeServerId: 'b', connectionEpoch: 2);
  void reconnect() =>
      state = state.copyWith(connectionEpoch: state.connectionEpoch + 1);
  void simulateDisconnect() => state = state.copyWith(
    state: const CoreSessionState.disconnected(),
    activeServerId: null,
  );
}

void main() {
  test('avatar input accepts the cap and rejects larger lengths', () {
    final limit = maxAvatarBytes();
    expect(() => ensureAvatarSize(limit), returnsNormally);
    expect(
      () => ensureAvatarSize(limit + 1),
      throwsA(
        isA<AvatarInputException>().having(
          (error) => error.failure,
          'failure',
          AvatarInputFailure.tooLarge,
        ),
      ),
    );
  });

  testWidgets(
    'failures surface directly without Dart timers and evict failed futures for reload',
    (tester) async {
      final core = _Core();
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          sessionViewProvider.overrideWith(_Controller.new),
        ],
      );
      final provider = memberAvatarProvider('uid');
      final subscription = container.listen(provider, (_, _) {});

      expect(core.requests, hasLength(1));
      final firstFailure = expectLater(
        container.read(provider.future),
        throwsA(isA<TimeoutException>()),
      );
      core.requests.last.completeError(TimeoutException('temporary'));
      await tester.pump();
      await firstFailure;

      // No Dart-side 500ms or 30s retry timer is scheduled.
      await tester.pump(const Duration(seconds: 35));
      expect(core.requests, hasLength(1));

      // Invalidating asks Rust again (even for transient-looking error text).
      container.invalidate(provider);
      final secondFailure = expectLater(
        container.read(provider.future),
        throwsA(isA<StateError>()),
      );
      expect(core.requests, hasLength(2));
      core.requests.last.completeError(
        StateError('image request queue is full'),
      );
      await tester.pump();
      await secondFailure;

      await tester.pump(const Duration(seconds: 5));
      expect(core.requests, hasLength(2));

      container.invalidate(provider);
      final refreshed = container.read(provider.future);
      expect(core.requests, hasLength(3));
      core.requests.last.complete(Uint8List.fromList([9]));
      await tester.pump();
      expect(await refreshed, [9]);
      subscription.close();
      container.dispose();
      await tester.pump();
    },
  );

  testWidgets(
    'missing avatar or negative cache resolves to null without automatic retry',
    (tester) async {
      final core = _Core();
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          sessionViewProvider.overrideWith(_Controller.new),
        ],
      );
      final providerNull = memberAvatarProvider('uid-null');
      final subNull = container.listen(providerNull, (_, _) {});
      expect(core.requests, hasLength(1));
      core.requests.last.complete(null);
      await tester.pump();
      expect(await container.read(providerNull.future), isNull);

      final providerEmpty = memberAvatarProvider('uid-empty');
      final subEmpty = container.listen(providerEmpty, (_, _) {});
      expect(core.requests, hasLength(2));
      core.requests.last.complete(Uint8List(0));
      await tester.pump();
      expect(await container.read(providerEmpty.future), isNull);

      await tester.pump(const Duration(minutes: 2));
      expect(core.requests, hasLength(2));

      subNull.close();
      subEmpty.close();
      await tester.pump();
      final remounted = container.listen(providerNull, (_, _) {});
      expect(await container.read(providerNull.future), isNull);
      expect(core.requests, hasLength(2));

      remounted.close();
      container.dispose();
      await tester.pump();
    },
  );

  testWidgets(
    'avatarUpdated event clears cache and refetches only mounted target uid',
    (tester) async {
      final events = StreamController<CoreEvent>.broadcast(sync: true);
      final core = _Core(events.stream);
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          sessionViewProvider.overrideWith(_Controller.new),
        ],
      );
      addTearDown(() async {
        await events.close();
      });

      final providerA = memberAvatarProvider('uid-a');
      final providerB = memberAvatarProvider('uid-b');
      final subA = container.listen(providerA, (_, _) {});
      final subB = container.listen(providerB, (_, _) {});

      expect(core.requestedUids, ['uid-a', 'uid-b']);
      core.requests[0].complete(null);
      core.requests[1].complete(Uint8List.fromList([2]));
      await tester.pump();
      expect(await container.read(providerA.future), isNull);
      expect(await container.read(providerB.future), [2]);

      // Unmounted uid records revision on avatarUpdated without eagerly fetching.
      events.add(const CoreEvent.avatarUpdated(uid: 'uid-unmounted'));
      await tester.pump();
      await tester.pump(Duration.zero);
      expect(core.requestedUids, ['uid-a', 'uid-b']);

      // uid-a clears cached null and refetches without affecting uid-b.
      events.add(const CoreEvent.avatarUpdated(uid: 'uid-a'));
      await tester.pump();
      await tester.pump(Duration.zero);
      expect(core.requestedUids, ['uid-a', 'uid-b', 'uid-a']);
      expect(await container.read(providerB.future), [2]);

      // Stale in-flight failure invalidated by avatarUpdated cannot overwrite newer fetch result.
      final staleRequest = core.requests.last;
      events.add(const CoreEvent.avatarUpdated(uid: 'uid-a'));
      await tester.pump();
      await tester.pump(Duration.zero);
      expect(core.requestedUids, ['uid-a', 'uid-b', 'uid-a', 'uid-a']);

      staleRequest.completeError(TimeoutException('stale'));
      core.requests.last.complete(Uint8List.fromList([7, 7]));
      await tester.pump();
      await tester.pump(Duration.zero);
      expect(await container.read(providerA.future), [7, 7]);

      // No extra background requests after any delay.
      await tester.pump(const Duration(seconds: 35));
      expect(core.requestedUids, hasLength(4));

      // Mounting uid-unmounted later fetches on demand.
      final subUnmounted = container.listen(
        memberAvatarProvider('uid-unmounted'),
        (_, _) {},
      );
      expect(core.requestedUids.last, 'uid-unmounted');
      core.requests.last.complete(Uint8List.fromList([8]));
      await tester.pump();
      await tester.pump(Duration.zero);
      expect(
        await container.read(memberAvatarProvider('uid-unmounted').future),
        [8],
      );

      subA.close();
      subB.close();
      subUnmounted.close();
      container.dispose();
      await tester.pump();
    },
  );

  for (final hasAvatar in [true, false]) {
    test(
      'recycled rows retain cached avatars and missing results, present=$hasAvatar',
      () async {
        final core = _Core();
        final container = ProviderContainer(
          overrides: [
            coreSessionProvider.overrideWithValue(core),
            sessionViewProvider.overrideWith(_Controller.new),
          ],
        );
        addTearDown(container.dispose);
        final provider = memberAvatarProvider('uid');
        final first = container.listen(provider, (_, _) {});
        final initial = container.read(provider.future);
        if (hasAvatar) {
          core.requests.single.complete(Uint8List.fromList([1]));
          expect(await initial, [1]);
        } else {
          core.requests.single.complete(null);
          expect(await initial, isNull);
        }
        first.close();
        await container.pump();
        final second = container.listen(provider, (_, _) {});
        if (hasAvatar) {
          expect(await container.read(provider.future), [1]);
        } else {
          expect(await container.read(provider.future), isNull);
        }
        expect(core.requests, hasLength(1));
        second.close();
        await container.pump();
        final controller =
            container.read(sessionViewProvider.notifier) as _Controller;
        controller.reconnect();
        await container.pump();
        expect(core.requests, hasLength(1));
        final third = container.listen(provider, (_, _) {});
        addTearDown(third.close);
        core.requests.last.complete(Uint8List.fromList([2]));
        expect(await container.read(provider.future), [2]);
        expect(core.requests, hasLength(2));
        controller.simulateDisconnect();
        await expectLater(container.read(provider.future), throwsStateError);
        expect(core.requests, hasLength(2));
      },
    );
  }
  test('avatar requests are shared and old-server bytes cannot replace a new avatar', () async {
    final core = _Core();
    final container = ProviderContainer(
      overrides: [
        coreSessionProvider.overrideWithValue(core),
        sessionViewProvider.overrideWith(_Controller.new),
      ],
    );
    addTearDown(container.dispose);
    final first = container.listen(memberAvatarProvider('uid'), (_, _) {});
    final second = container.listen(memberAvatarProvider('uid'), (_, _) {});
    addTearDown(first.close);
    addTearDown(second.close);
    await Future<void>.delayed(Duration.zero);
    expect(core.requests, hasLength(1));
    (container.read(sessionViewProvider.notifier) as _Controller)
        .switchServer();
    await Future<void>.delayed(Duration.zero);
    core.requests.first.complete(Uint8List.fromList([1]));
    await Future<void>.delayed(Duration.zero);
    expect(container.read(memberAvatarProvider('uid')).hasValue, isFalse);
    core.requests.last.complete(Uint8List.fromList([2]));
    expect(await container.read(memberAvatarProvider('uid').future), [2]);
  });

  test(
    'session avatar memory cache enforces LRU entry count and byte caps',
    () async {
      final core = _Core();
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          sessionViewProvider.overrideWith(_Controller.new),
          memberAvatarCacheBudgetProvider.overrideWithValue(const (
            maxEntries: 3,
            maxBytes: 100,
          )),
        ],
      );
      addTearDown(container.dispose);

      Future<Uint8List?> fetchAndDetach(String uid, int byteCount) async {
        final sub = container.listen(memberAvatarProvider(uid), (_, _) {});
        final future = container.read(memberAvatarProvider(uid).future);
        if (core.requests.isNotEmpty && !core.requests.last.isCompleted) {
          core.requests.last.complete(Uint8List(byteCount));
        }
        final result = await future;
        sub.close();
        await container.pump();
        return result;
      }

      // Fill cache to maxEntries = 3 (u1, u2, u3; 20 bytes each = 60 bytes).
      expect((await fetchAndDetach('u1', 20))?.length, 20);
      expect((await fetchAndDetach('u2', 20))?.length, 20);
      expect((await fetchAndDetach('u3', 20))?.length, 20);
      expect(core.requestedUids, ['u1', 'u2', 'u3']);

      // Touch u1 to promote it to MRU (LRU order becomes u2, u3, u1).
      expect((await fetchAndDetach('u1', 20))?.length, 20);
      expect(core.requestedUids, ['u1', 'u2', 'u3']);

      // Insert u4: exceeds maxEntries (3), evicting LRU u2.
      expect((await fetchAndDetach('u4', 20))?.length, 20);
      expect(core.requestedUids, ['u1', 'u2', 'u3', 'u4']);

      // u1, u3, u4 are still cached; u2 was evicted and must refetch.
      expect((await fetchAndDetach('u1', 20))?.length, 20);
      expect((await fetchAndDetach('u3', 20))?.length, 20);
      expect((await fetchAndDetach('u4', 20))?.length, 20);
      expect(core.requestedUids, ['u1', 'u2', 'u3', 'u4']);

      expect((await fetchAndDetach('u2', 20))?.length, 20);
      expect(core.requestedUids, ['u1', 'u2', 'u3', 'u4', 'u2']);

      // Now LRU order is u3 (20), u4 (20), u2 (20). Insert u5 (70 bytes):
      // total 130 > maxBytes (100), so u3 and u4 (oldest) are evicted until <= 100 (u2 + u5 = 90).
      expect((await fetchAndDetach('u5', 70))?.length, 70);
      expect(core.requestedUids, ['u1', 'u2', 'u3', 'u4', 'u2', 'u5']);

      // u2 and u5 remain cached; u3 was evicted by byte budget.
      expect((await fetchAndDetach('u2', 20))?.length, 20);
      expect((await fetchAndDetach('u5', 70))?.length, 70);
      expect(core.requestedUids, ['u1', 'u2', 'u3', 'u4', 'u2', 'u5']);

      expect((await fetchAndDetach('u3', 20))?.length, 20);
      expect(core.requestedUids, ['u1', 'u2', 'u3', 'u4', 'u2', 'u5', 'u3']);
    },
  );
}
