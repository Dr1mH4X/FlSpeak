import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../logging/logger.dart';
import '../power_mode.dart';
import '../providers.dart';

/// 单会话内成员头像内存缓存条目上限。
const int defaultMemberAvatarCacheMaxEntries = 128;

/// 单会话内成员头像内存缓存字节上限（16 MiB）。
const int defaultMemberAvatarCacheMaxBytes = 16 * 1024 * 1024;

typedef MemberAvatarCacheBudget = ({int maxEntries, int maxBytes});

/// 会话内头像内存缓存预算；测试可覆盖以确定性验证 LRU 与字节上限淘汰。
final memberAvatarCacheBudgetProvider = Provider<MemberAvatarCacheBudget>(
  (ref) => const (
    maxEntries: defaultMemberAvatarCacheMaxEntries,
    maxBytes: defaultMemberAvatarCacheMaxBytes,
  ),
);

class _AvatarCacheEntry {
  _AvatarCacheEntry(this.future);

  final Future<Uint8List?> future;
  int bytes = 0;
}

class _AvatarCache {
  _AvatarCache({required this.maxEntries, required this.maxBytes});

  final int maxEntries;
  final int maxBytes;

  bool alive = true;
  final _entries = <String, _AvatarCacheEntry>{};
  final _revisions = <String, int>{};
  int _totalBytes = 0;

  Future<Uint8List?>? get(String uid) {
    final entry = _entries.remove(uid);
    if (entry == null) {
      return null;
    }
    _entries[uid] = entry;
    return entry.future;
  }

  void put(String uid, Future<Uint8List?> future) {
    final previous = _entries.remove(uid);
    if (previous != null) {
      _totalBytes -= previous.bytes;
    }
    _entries[uid] = _AvatarCacheEntry(future);
    _evictIfNeeded(protectUid: uid);
  }

  void recordResolvedBytes(String uid, Future<Uint8List?> future, int bytes) {
    if (!alive) return;
    final entry = _entries[uid];
    if (entry == null || !identical(entry.future, future)) {
      return;
    }
    _totalBytes += bytes - entry.bytes;
    entry.bytes = bytes;
    if (bytes > maxBytes) {
      _removeEntry(uid);
      return;
    }
    _evictIfNeeded(protectUid: uid);
  }

  void removeIfSame(String uid, Future<Uint8List?> future) {
    if (!alive) return;
    final entry = _entries[uid];
    if (entry != null && identical(entry.future, future)) {
      _removeEntry(uid);
    }
  }

  void invalidate(String uid, {int? revision}) {
    _removeEntry(uid);
    if (revision != null) {
      _revisions[uid] = revision;
    }
  }

  void syncRevision(String uid, int revision) {
    if ((_revisions[uid] ?? 0) != revision) {
      invalidate(uid, revision: revision);
    }
  }

  void clearRequests() {
    _entries.clear();
    _totalBytes = 0;
  }

  void dispose() {
    alive = false;
    _entries.clear();
    _revisions.clear();
    _totalBytes = 0;
  }

  void _removeEntry(String uid) {
    final removed = _entries.remove(uid);
    if (removed != null) {
      _totalBytes -= removed.bytes;
    }
  }

  void _evictIfNeeded({String? protectUid}) {
    while (_entries.length > maxEntries || _totalBytes > maxBytes) {
      String? victim;
      for (final key in _entries.keys) {
        if (key != protectUid) {
          victim = key;
          break;
        }
      }
      if (victim == null) {
        break;
      }
      _removeEntry(victim);
      _revisions.remove(victim);
    }
  }
}

final Provider<_AvatarCache?> _memberAvatarCacheProvider =
    Provider<_AvatarCache?>((ref) {
      final session = ref.watch(
        sessionViewProvider.select(
          (view) => (view.activeServerId, view.connectionEpoch, view.connected),
        ),
      );
      if (!session.$3 || session.$1 == null) return null;
      final budget = ref.watch(memberAvatarCacheBudgetProvider);
      final cache = _AvatarCache(
        maxEntries: budget.maxEntries,
        maxBytes: budget.maxBytes,
      );
      ref.listen<bool>(isAppDeepSleepProvider, (previous, deepSleep) {
        if (deepSleep && previous != true) {
          cache.clearRequests();
        }
      });
      final subscription = ref
          .read(sessionViewProvider.notifier)
          .avatarUpdates
          .listen((uid) {
            final currentRev =
                ref.read(memberAvatarRevisionsProvider)[uid] ?? 0;
            // 在通知订阅组件重建前先清掉缓存，避免重建瞬间命中旧 Future。
            cache.invalidate(uid, revision: currentRev + 1);
            ref.read(memberAvatarRevisionsProvider.notifier).bump(uid);
          });
      ref.onDispose(() {
        subscription.cancel();
        cache.dispose();
      });
      return cache;
    });

class MemberAvatarRevisionsController extends Notifier<Map<String, int>> {
  @override
  Map<String, int> build() {
    ref.listen<(String?, int, bool)>(
      sessionViewProvider.select(
        (view) => (view.activeServerId, view.connectionEpoch, view.connected),
      ),
      (previous, next) {
        if (previous != next && state.isNotEmpty) {
          state = const <String, int>{};
        }
      },
    );
    return const <String, int>{};
  }

  void bump(String uid) {
    if (uid.isEmpty) return;
    final next = (state[uid] ?? 0) + 1;
    state = Map.unmodifiable({...state, uid: next});
  }
}

final memberAvatarRevisionsProvider =
    NotifierProvider<MemberAvatarRevisionsController, Map<String, int>>(
      MemberAvatarRevisionsController.new,
    );

/// 清理成员头像内存缓存并失效版本号，供「清理缓存」调用。
void clearMemberAvatarCache(Ref ref) {
  ref.invalidate(_memberAvatarCacheProvider);
  ref.invalidate(memberAvatarRevisionsProvider);
}

final memberAvatarProvider = FutureProvider.autoDispose
    .family<Uint8List?, String>((ref, uid) {
      final cache = ref.watch(_memberAvatarCacheProvider);
      if (cache == null) {
        throw StateError('Member avatar requires an active connection');
      }
      final revision = ref.watch(
        memberAvatarRevisionsProvider.select((revs) => revs[uid] ?? 0),
      );
      cache.syncRevision(uid, revision);

      final cached = cache.get(uid);
      if (cached != null) {
        return cached;
      }

      late final Future<Uint8List?> request;
      request =
          Future.sync(
            () => ref.read(coreSessionProvider).fetchAvatar(uid: uid),
          ).then(
            (bytes) {
              final resolved = (bytes == null || bytes.isEmpty) ? null : bytes;
              cache.recordResolvedBytes(
                uid,
                request,
                resolved?.lengthInBytes ?? 0,
              );
              return resolved;
            },
            onError: (Object error, StackTrace stack) {
              // 失败后释放本地占位，下次挂载或失效时重新向 Rust 询问（冷却由 Rust 裁决）。
              cache.removeIfSame(uid, request);
              Error.throwWithStackTrace(error, stack);
            },
          );
      cache.put(uid, request);
      return request;
    }, retry: (retryCount, error) => null);

const _avatarTypeGroup = XTypeGroup(
  extensions: ['png', 'jpg', 'jpeg', 'gif', 'webp'],
  mimeTypes: ['image/png', 'image/jpeg', 'image/gif', 'image/webp'],
  uniformTypeIdentifiers: [
    'public.png',
    'public.jpeg',
    'com.compuserve.gif',
    'org.webmproject.webp',
  ],
);

enum AvatarInputFailure { tooLarge }

class AvatarInputException implements Exception {
  const AvatarInputException(this.failure);

  final AvatarInputFailure failure;
}

final avatarInputProvider = Provider<AvatarInput>((ref) => const AvatarInput());

void ensureAvatarSize(int length) {
  if (length > maxAvatarBytes()) {
    throw const AvatarInputException(AvatarInputFailure.tooLarge);
  }
}

class AvatarInput {
  const AvatarInput();

  /// 先读文件长度，超过上限的文件不会进入内存。
  Future<Uint8List?> pick() async {
    final XFile? file;
    try {
      file = await openFile(acceptedTypeGroups: const [_avatarTypeGroup]);
    } on Object catch (e, st) {
      _logAvatarInputFailure('openFile', e, st);
      rethrow;
    }
    if (file == null) return null;
    try {
      ensureAvatarSize(await file.length());
      final bytes = await file.readAsBytes();
      ensureAvatarSize(bytes.length);
      return bytes;
    } on AvatarInputException {
      rethrow;
    } on Object catch (e, st) {
      _logAvatarInputFailure('readPickedAvatar', e, st);
      rethrow;
    }
  }

  static void _logAvatarInputFailure(
    String operation,
    Object error,
    StackTrace stackTrace,
  ) {
    logWarn(
      'avatar input failed',
      target: 'app',
      fields: <String, dynamic>{
        'operation': operation,
        'error_type': error.runtimeType.toString(),
        if (error is PlatformException) 'code': error.code,
      },
      error: error is PlatformException ? error : null,
      stackTrace: stackTrace,
    );
  }
}
