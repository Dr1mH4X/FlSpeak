import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../logging/logger.dart';
import '../preferences.dart';
import '../providers.dart';
import 'avatars.dart';

/// TeamSpeak 客户端昵称允许的最短 Unicode 字符数（含）。
const int clientNicknameMinChars = 3;

/// TeamSpeak 客户端昵称允许的最长 Unicode 字符数（含）。
const int clientNicknameMaxChars = 30;

/// 将原始昵称归一化为展示/提交值（空白时回退默认昵称）。
String normalizeDisplayNickname(String raw) =>
    SessionPreferences.normalizeNickname(raw);

/// 校验客户端昵称长度（按 Unicode 标量字符数 `runes.length`，要求 trim 后在 `3..=30` 之间）。
bool isValidClientNicknameLength(String raw) {
  final len = raw.trim().runes.length;
  return len >= clientNicknameMinChars && len <= clientNicknameMaxChars;
}

/// 当前激活身份。优先由 Rust 多身份列表派生，空列表时回退持久化偏好。
@immutable
class ActiveIdentity {
  const ActiveIdentity({
    this.id,
    required this.nickname,
    required this.hasExplicitNickname,
    this.securityLevel,
    this.sha1Uid,
    this.sha256Uid,
    this.corrupted = false,
  });

  final String? id;

  /// 连接与身份卡使用的昵称。未设置时是持久化层的占位昵称。
  final String nickname;

  /// 问候语是否可以对昵称署名。
  final bool hasExplicitNickname;

  final int? securityLevel;
  final String? sha1Uid;
  final String? sha256Uid;
  final bool corrupted;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ActiveIdentity &&
          id == other.id &&
          nickname == other.nickname &&
          hasExplicitNickname == other.hasExplicitNickname &&
          securityLevel == other.securityLevel &&
          sha1Uid == other.sha1Uid &&
          sha256Uid == other.sha256Uid &&
          corrupted == other.corrupted;

  @override
  int get hashCode => Object.hash(
    id,
    nickname,
    hasExplicitNickname,
    securityLevel,
    sha1Uid,
    sha256Uid,
    corrupted,
  );
}

final activeIdentityProvider = Provider<ActiveIdentity>((ref) {
  final active = ref.watch(
    sessionViewProvider.select((view) => view.activeIdentity),
  );
  if (active != null) {
    final normalized = normalizeDisplayNickname(active.nickname);
    return ActiveIdentity(
      id: active.id,
      nickname: normalized,
      hasExplicitNickname: SessionPreferences.isExplicitNickname(normalized),
      securityLevel: active.securityLevel,
      sha1Uid: active.sha1Uid,
      sha256Uid: active.sha256Uid,
      corrupted: active.corrupted,
    );
  }
  final (:nickname, :hasExplicitNickname) = ref.watch(
    preferencesProvider.select(
      (prefs) => (
        nickname: prefs.nickname,
        hasExplicitNickname: prefs.hasExplicitNickname,
      ),
    ),
  );
  return ActiveIdentity(
    nickname: normalizeDisplayNickname(nickname),
    hasExplicitNickname: hasExplicitNickname,
  );
});

/// 解析连接指定服务器时使用的有效昵称：优先档案绑定身份（含已损坏身份），否则回退激活身份。
String resolveNicknameForServer(WidgetRef ref, ServerProfileView profile) {
  final effective = ref
      .read(sessionViewProvider)
      .effectiveIdentityForServer(profile);
  if (effective != null) {
    return normalizeDisplayNickname(effective.nickname);
  }
  return ref.read(activeIdentityProvider).nickname;
}

/// 启动时由 `main()` 通过 FFI 预加载的自头像快照。
final identityAvatarInitialBytesProvider = Provider<Uint8List?>((ref) => null);

/// 启动时异步发起的自头像快照加载任务，不阻塞 `runApp()` 首帧渲染。
final identityAvatarInitialLoadProvider = Provider<Future<Uint8List?>?>(
  (ref) => null,
);

/// 按身份 ID 加载离线自头像快照（供多身份列表展示各身份快照）。
final identityAvatarSnapshotProvider = FutureProvider.autoDispose
    .family<Uint8List?, String>((ref, identityId) async {
      if (identityId.isEmpty) {
        return null;
      }
      ref.watch(
        sessionViewProvider.select(
          (view) => view.selfAvatarSnapshotRevisions[identityId] ?? 0,
        ),
      );
      try {
        final bytes = await ref
            .read(coreSessionProvider)
            .loadSelfAvatarSnapshot(identityId: identityId);
        return (bytes == null || bytes.isEmpty) ? null : bytes;
      } on Object catch (error, stackTrace) {
        logWarn(
          'failed to load identity avatar snapshot over FFI',
          target: 'app',
          fields: <String, dynamic>{'identity_id': identityId},
          error: error,
          stackTrace: stackTrace,
        );
        return null;
      }
    });

/// 当前激活身份的离线自头像预览；切换激活身份或收到快照版本号递增后自动刷新。
class IdentityAvatarPreviewController extends Notifier<Uint8List?> {
  int _request = 0;
  String? _boundIdentityId;
  bool _hasPreloadedSource = false;

  @override
  Uint8List? build() {
    final initial = ref.watch(identityAvatarInitialBytesProvider);
    final initialLoad = ref.watch(identityAvatarInitialLoadProvider);
    final session = ref.read(sessionViewProvider);
    final currentActiveId = session.activeIdentity?.id;
    final currentRevision =
        session.selfAvatarSnapshotRevisions[currentActiveId ?? ''] ?? 0;

    _request = 0;
    _boundIdentityId = currentActiveId;
    _hasPreloadedSource = initial != null || initialLoad != null;

    // 直接监听根 NotifierProvider `sessionViewProvider`，避免中间派生 `Provider`
    // 延迟到后续 Widget build 阶段 flush 时才触发回调。
    ref.listen<String?>(
      sessionViewProvider.select((view) => view.activeIdentity?.id),
      _onActiveIdentityChanged,
    );
    ref.listen<Map<String, int>>(
      sessionViewProvider.select((view) => view.selfAvatarSnapshotRevisions),
      _onSnapshotRevisionsChanged,
    );

    if (initial == null && initialLoad != null) {
      final request = ++_request;
      unawaited(
        _consumeInitialLoad(
          initialLoad,
          startedWithId: currentActiveId,
          request: request,
        ),
      );
    } else if (initial == null &&
        ((currentActiveId != null && currentActiveId.isNotEmpty) ||
            currentRevision > 0)) {
      unawaited(_refreshAfterBuild(identityId: currentActiveId));
    }

    return initial;
  }

  Future<void> _consumeInitialLoad(
    Future<Uint8List?> initialLoad, {
    required String? startedWithId,
    required int request,
  }) async {
    Uint8List? bytes;
    try {
      bytes = await Future<Uint8List?>.value(initialLoad);
    } on Object catch (error, stackTrace) {
      logWarn(
        'failed to load initial self avatar snapshot',
        target: 'app',
        error: error,
        stackTrace: stackTrace,
      );
      return;
    }
    if (!ref.mounted || request != _request) {
      return;
    }
    final liveActiveId = ref.read(sessionViewProvider).activeIdentity?.id;
    if (startedWithId != null && liveActiveId != startedWithId) {
      return;
    }
    if (startedWithId == null &&
        _boundIdentityId != null &&
        liveActiveId != _boundIdentityId) {
      return;
    }
    if (liveActiveId != null && _boundIdentityId == null) {
      _boundIdentityId = liveActiveId;
    }
    final normalized = (bytes == null || bytes.isEmpty) ? null : bytes;
    if (normalized == null) {
      return;
    }
    if (state != null && listEquals(state, normalized)) {
      return;
    }
    state = normalized;
  }

  Future<void> _refreshAfterBuild({String? identityId}) async {
    final requestAtSchedule = _request;
    await Future<void>.value();
    if (!ref.mounted || requestAtSchedule != _request) {
      return;
    }
    await refresh(identityId: identityId);
  }

  void _onActiveIdentityChanged(String? previous, String? next) {
    if (previous == next) {
      return;
    }
    if (_boundIdentityId == null && next != null && _hasPreloadedSource) {
      // 冷启动预加载本就是当前激活身份的快照，首次从 null 就绪为该激活身份时承接并保留预加载字节。
      _boundIdentityId = next;
      return;
    }
    _boundIdentityId = next;
    _hasPreloadedSource = false;
    state = null;
    if (next != null && next.isNotEmpty) {
      unawaited(refresh(identityId: next));
    }
  }

  void _onSnapshotRevisionsChanged(
    Map<String, int>? previous,
    Map<String, int> next,
  ) {
    final activeId = ref.read(sessionViewProvider).activeIdentity?.id;
    final key = activeId ?? '';
    final prevRev = previous?[key] ?? 0;
    final nextRev = next[key] ?? 0;
    if (nextRev > prevRev) {
      _hasPreloadedSource = false;
      unawaited(refresh(identityId: activeId));
    }
  }

  /// 通过 FFI 重新读取 Rust 侧快照；并发调用时只有最后一次且仍匹配激活身份的结果生效。
  Future<void> refresh({String? identityId}) async {
    final targetId =
        identityId ?? ref.read(sessionViewProvider).activeIdentity?.id;
    final request = ++_request;
    _hasPreloadedSource = false;
    Uint8List? bytes;
    try {
      bytes = await ref
          .read(coreSessionProvider)
          .loadSelfAvatarSnapshot(identityId: targetId);
    } on Object catch (error, stackTrace) {
      logWarn(
        'failed to load the self avatar snapshot over FFI',
        target: 'app',
        fields: <String, dynamic>{
          if (targetId != null && targetId.isNotEmpty) 'identity_id': targetId,
        },
        error: error,
        stackTrace: stackTrace,
      );
      return;
    }
    if (!ref.mounted || request != _request) {
      return;
    }
    if (ref.read(sessionViewProvider).activeIdentity?.id != targetId) {
      return;
    }
    final normalized = (bytes == null || bytes.isEmpty) ? null : bytes;
    if (state == null && normalized == null) {
      return;
    }
    if (state != null && normalized != null && listEquals(state, normalized)) {
      return;
    }
    state = normalized;
  }
}

final identityAvatarPreviewProvider =
    NotifierProvider<IdentityAvatarPreviewController, Uint8List?>(
      IdentityAvatarPreviewController.new,
    );

/// 连接页身份卡共用的激活身份头像来源。
///
/// 仅当已连接且当前会话使用的身份与激活身份一致时读取在线头像；否则展示激活身份离线快照，
/// 避免服务器绑定其他身份建连时头像串线。
final identityAvatarProvider = Provider<Uint8List?>((ref) {
  final preview = ref.watch(identityAvatarPreviewProvider);
  final (:connected, :matchesActive, :uid) = ref.watch(
    sessionViewProvider.select(
      (view) => (
        connected: view.connected,
        matchesActive: view.connectedIdentityId == view.activeIdentityId,
        uid: view.selfClient?.uid ?? '',
      ),
    ),
  );
  if (!connected || !matchesActive || uid.isEmpty) {
    return preview;
  }
  final avatar = ref.watch(memberAvatarProvider(uid));
  if (avatar is AsyncData<Uint8List?>) {
    return avatar.value;
  }
  return preview;
});

/// 当前连接下自头像拉取到的字节；加载中、失败或服务器无头像时为 `null`。
final selfAvatarBytesProvider = Provider<Uint8List?>((ref) {
  final uid = ref.watch(
    sessionViewProvider.select(
      (view) => view.connected ? view.selfClient?.uid ?? '' : '',
    ),
  );
  if (uid.isEmpty) {
    return null;
  }
  final avatar = ref.watch(memberAvatarProvider(uid));
  return avatar is AsyncData<Uint8List?> ? avatar.value : null;
});

/// TS3 `.ini` 身份文件选择器类型过滤：不限定 `mimeTypes`，避免 Android 系统选择器灰置 `.ini`。
const XTypeGroup ts3IdentityTypeGroup = XTypeGroup(
  label: 'TeamSpeak 3 Identity',
  extensions: <String>['ini'],
);

typedef Ts3IdentityFilePicker = Future<String?> Function();

@visibleForTesting
Future<String?> pickTs3IdentityFileWith(
  Future<XFile?> Function({List<XTypeGroup> acceptedTypeGroups}) openFileFn,
) async {
  try {
    final file = await openFileFn(
      acceptedTypeGroups: const <XTypeGroup>[ts3IdentityTypeGroup],
    );
    if (file == null) {
      return null;
    }
    final path = file.path.trim();
    return path.isEmpty ? null : path;
  } on Object catch (error, stackTrace) {
    logWarn(
      'TS3 identity file picker failed',
      target: 'app',
      fields: <String, dynamic>{
        'operation': 'openFile',
        'error_type': error.runtimeType.toString(),
        if (error is PlatformException) 'code': error.code,
      },
      error: error is PlatformException ? error : null,
      stackTrace: stackTrace,
    );
    rethrow;
  }
}

/// 挑选本地 TS3 `.ini` 身份文件，仅提取路径并立即释放 `XFile` 引用。
Future<String?> defaultPickTs3IdentityFile() =>
    pickTs3IdentityFileWith(openFile);

final ts3IdentityFilePickerProvider = Provider<Ts3IdentityFilePicker>(
  (ref) => defaultPickTs3IdentityFile,
);

/// 仅在 Android 平台且目标位于应用临时目录内时清理 `file_selector` 复制的 `.ini` 临时副本及空子目录。
Future<void> cleanupPickedImportTempFile(
  String path, {
  TargetPlatform? platformOverride,
  Future<Directory> Function()? tempDirProvider,
}) async {
  final platform = platformOverride ?? defaultTargetPlatform;
  if (platform != TargetPlatform.android) {
    return;
  }
  final trimmed = path.trim();
  if (trimmed.isEmpty) {
    return;
  }
  try {
    final tempRoot = await (tempDirProvider ?? getTemporaryDirectory)();
    final rootPath = p.canonicalize(await tempRoot.resolveSymbolicLinks());
    final file = File(trimmed);
    if (!await file.exists()) {
      return;
    }
    final resolvedFilePath = p.canonicalize(await file.resolveSymbolicLinks());
    if (!p.isWithin(rootPath, resolvedFilePath)) {
      return;
    }
    await file.delete();
    final parent = file.parent;
    final resolvedParentPath = p.canonicalize(
      await parent.resolveSymbolicLinks(),
    );
    if (p.isWithin(rootPath, resolvedParentPath) &&
        resolvedParentPath != rootPath) {
      final remaining = await parent.list(followLinks: false).take(1).toList();
      if (remaining.isEmpty) {
        await parent.delete();
      }
    }
  } on Object catch (error) {
    logWarn(
      'failed to clean up temporary TS3 identity import file',
      target: 'app',
      fields: <String, dynamic>{'error_type': error.runtimeType.toString()},
    );
  }
}
