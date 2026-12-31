import 'dart:async';

import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../features/workspace/workspace_state.dart';
import 'logging/logger.dart';
import 'platform/desktop_tray.dart';
import 'platform/global_hotkey.dart';
import 'preferences.dart';
import 'providers.dart';
import 'session_bootstrap.dart';
import 'stream_publisher.dart';
import 'stream_viewer.dart';

/// 主窗口持续隐藏至系统托盘且无阻塞活动满该时长后，卸载 Flutter 引擎释放内存。
const Duration defaultHeadlessUnloadDelay = Duration(seconds: 30);

/// 无头托盘卸载延迟；测试可覆盖。
final headlessUnloadDelayProvider = Provider<Duration>(
  (ref) => defaultHeadlessUnloadDelay,
);

/// 是否允许触发托盘无头卸载门禁；仅桌面三端默认启用，测试可覆盖。
final headlessUnloadEnabledProvider = Provider<bool>(
  (ref) => isDesktopTrayPlatform(),
);

/// 正在进行中的聊天图片上传数量，用于阻止上传过程中卸载引擎。
final activeChatImageUploadsProvider =
    NotifierProvider<ActiveChatImageUploadsController, int>(
      ActiveChatImageUploadsController.new,
    );

class ActiveChatImageUploadsController extends Notifier<int> {
  @override
  int build() => 0;

  void increment() {
    if (!ref.mounted) return;
    state = state + 1;
  }

  void decrement() {
    if (!ref.mounted || state <= 0) return;
    state = state - 1;
  }
}

/// 当前物理按住说话键是否正被按住，避免按住说话期间卸载引擎造成卡键。
final heldPhysicalHotkeyProvider =
    NotifierProvider<HeldPhysicalHotkeyController, bool>(
      HeldPhysicalHotkeyController.new,
    );

class HeldPhysicalHotkeyController extends Notifier<bool> {
  @override
  bool build() => false;

  void setHeld(bool held) {
    if (!ref.mounted || state == held) return;
    state = held;
  }
}

/// 阻止无头引擎卸载的 6 类活跃前台/媒体/输入活动状态聚合。
@immutable
class HeadlessUnloadBlockers {
  const HeadlessUnloadBlockers({
    this.publishingScreenShare = false,
    this.watchingScreenShare = false,
    this.testingMic = false,
    this.activeFileTransfer = false,
    this.recordingHotkey = false,
    this.heldPhysicalHotkey = false,
  });

  final bool publishingScreenShare;
  final bool watchingScreenShare;
  final bool testingMic;
  final bool activeFileTransfer;
  final bool recordingHotkey;
  final bool heldPhysicalHotkey;

  bool get isBlocked =>
      publishingScreenShare ||
      watchingScreenShare ||
      testingMic ||
      activeFileTransfer ||
      recordingHotkey ||
      heldPhysicalHotkey;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is HeadlessUnloadBlockers &&
          other.publishingScreenShare == publishingScreenShare &&
          other.watchingScreenShare == watchingScreenShare &&
          other.testingMic == testingMic &&
          other.activeFileTransfer == activeFileTransfer &&
          other.recordingHotkey == recordingHotkey &&
          other.heldPhysicalHotkey == heldPhysicalHotkey;

  @override
  int get hashCode => Object.hash(
    publishingScreenShare,
    watchingScreenShare,
    testingMic,
    activeFileTransfer,
    recordingHotkey,
    heldPhysicalHotkey,
  );
}

final headlessUnloadBlockersProvider = Provider<HeadlessUnloadBlockers>((ref) {
  final publishingScreenShare = ref.watch(
    streamPublisherProvider.select((s) => s.isActive),
  );
  final watchingScreenShare =
      ref.watch(streamViewerProvider.select((s) => s.isActive)) ||
      ref.watch(sessionViewProvider.select((v) => v.watchingStreamId != null));
  final testingMic = ref.watch(sessionViewProvider.select((v) => v.testingMic));
  final activeFileTransfer =
      ref.watch(
        sessionViewProvider.select(
          (v) =>
              v.activeFileDownloads.isNotEmpty ||
              v.transfers.values.any((t) => !t.finished) ||
              v.hydratedActiveTransferCount > 0,
        ),
      ) ||
      ref.watch(activeChatImageUploadsProvider) > 0;
  final recordingHotkey = ref.watch(hotkeyRecordingProvider);
  final heldPhysicalHotkey = ref.watch(heldPhysicalHotkeyProvider);
  return HeadlessUnloadBlockers(
    publishingScreenShare: publishingScreenShare,
    watchingScreenShare: watchingScreenShare,
    testingMic: testingMic,
    activeFileTransfer: activeFileTransfer,
    recordingHotkey: recordingHotkey,
    heldPhysicalHotkey: heldPhysicalHotkey,
  );
});

@immutable
class HeadlessTrayUnloadState {
  const HeadlessTrayUnloadState({
    this.armed = false,
    this.unloading = false,
    this.unloadAttempts = 0,
  });

  final bool armed;
  final bool unloading;
  final int unloadAttempts;

  HeadlessTrayUnloadState copyWith({
    bool? armed,
    bool? unloading,
    int? unloadAttempts,
  }) {
    return HeadlessTrayUnloadState(
      armed: armed ?? this.armed,
      unloading: unloading ?? this.unloading,
      unloadAttempts: unloadAttempts ?? this.unloadAttempts,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is HeadlessTrayUnloadState &&
          other.armed == armed &&
          other.unloading == unloading &&
          other.unloadAttempts == unloadAttempts;

  @override
  int get hashCode => Object.hash(armed, unloading, unloadAttempts);
}

final headlessTrayUnloadProvider =
    NotifierProvider<HeadlessTrayUnloadController, HeadlessTrayUnloadState>(
      HeadlessTrayUnloadController.new,
    );

/// 托盘无头卸载门禁控制器：仅在窗口显式隐藏至托盘且 6 类阻塞全清零后启动 30 秒倒计时。
class HeadlessTrayUnloadController extends Notifier<HeadlessTrayUnloadState> {
  Timer? _timer;
  int _unloadCycle = 0;
  int _nextAttemptId = 0;
  int? _activeAttemptId;
  Completer<void>? _activeAbort;
  bool _recovering = false;

  bool get _inFlight => _activeAttemptId != null;

  void _signalActiveAbort() {
    final abort = _activeAbort;
    if (abort != null && !abort.isCompleted) {
      abort.complete();
    }
  }

  @override
  HeadlessTrayUnloadState build() {
    _cancelTimer();
    _unloadCycle++;
    _signalActiveAbort();
    _activeAttemptId = null;
    _activeAbort = null;
    _recovering = false;

    ref.onDispose(() {
      _cancelTimer();
      _unloadCycle++;
      _signalActiveAbort();
    });

    final enabled = ref.watch(headlessUnloadEnabledProvider);
    if (!enabled) {
      return const HeadlessTrayUnloadState();
    }

    ref.listen<DesktopTrayState>(desktopTrayProvider, (previous, next) {
      if (previous?.unloadCancelledSeq != next.unloadCancelledSeq) {
        unawaited(_recoverFromCancelledUnload());
        return;
      }
      _reconcile();
    });
    ref.listen<HeadlessUnloadBlockers>(headlessUnloadBlockersProvider, (
      previous,
      next,
    ) {
      _reconcile();
    });

    final tray = ref.read(desktopTrayProvider);
    final blockers = ref.read(headlessUnloadBlockersProvider);
    if (_isEligible(enabled: enabled, tray: tray, blockers: blockers)) {
      _scheduleTimer();
      return const HeadlessTrayUnloadState(armed: true);
    }
    return const HeadlessTrayUnloadState();
  }

  static bool _isEligible({
    required bool enabled,
    required DesktopTrayState tray,
    required HeadlessUnloadBlockers blockers,
  }) {
    return enabled &&
        tray.trayHidden &&
        tray.available &&
        !tray.quitting &&
        !blockers.isBlocked;
  }

  bool _isCurrentEligible() {
    return _isEligible(
      enabled: ref.read(headlessUnloadEnabledProvider),
      tray: ref.read(desktopTrayProvider),
      blockers: ref.read(headlessUnloadBlockersProvider),
    );
  }

  void _reconcile() {
    if (!ref.mounted) return;
    final tray = ref.read(desktopTrayProvider);
    if (!tray.trayHidden && state.unloading && !_inFlight) {
      unawaited(_recoverFromCancelledUnload());
      return;
    }
    final eligible = _isCurrentEligible();
    if (!eligible) {
      _cancelTimer();
      _unloadCycle++;
      if (_inFlight) {
        _signalActiveAbort();
      }
      if (state.armed) {
        state = state.copyWith(armed: false);
      }
      return;
    }
    if (_inFlight || state.unloading) {
      return;
    }
    if (_timer == null || !_timer!.isActive) {
      _scheduleTimer();
      if (!state.armed) {
        state = state.copyWith(armed: true);
      }
    }
  }

  Future<bool> _rollbackUnload({
    required SessionController? sessionController,
    required bool detachStarted,
    required bool loggingClosed,
    bool clearArmed = false,
  }) async {
    Object? resumeError;
    StackTrace? resumeStackTrace;
    try {
      if (detachStarted && sessionController != null) {
        await sessionController.resumeEventsAfterEngineUnloadRejected();
      }
    } catch (e, st) {
      resumeError = e;
      resumeStackTrace = st;
    } finally {
      if (ref.mounted && (state.unloading || clearArmed)) {
        state = state.copyWith(
          unloading: false,
          armed: clearArmed ? false : null,
        );
      }
      if (loggingClosed) {
        await reopenFrontendLoggingObserver();
      }
    }
    if (resumeError != null) {
      logError(
        'failed to resume event stream after headless unload rollback',
        target: 'app',
        fields: <String, dynamic>{
          'operation': 'resumeEventsAfterEngineUnloadRejected',
        },
        error: resumeError,
        stackTrace: resumeStackTrace,
      );
      return false;
    }
    return true;
  }

  Future<void> _recoverFromCancelledUnload() async {
    if (_inFlight || _recovering) {
      _signalActiveAbort();
      return;
    }
    if (!ref.mounted || !state.unloading) {
      return;
    }
    _recovering = true;
    _cancelTimer();
    _unloadCycle++;
    try {
      final recovered = await _rollbackUnload(
        sessionController: ref.read(sessionViewProvider.notifier),
        detachStarted: true,
        loggingClosed: true,
        clearArmed: true,
      );
      if (recovered) {
        logInfo(
          'recovered from cancelled headless engine unload',
          target: 'app',
        );
      }
    } finally {
      _recovering = false;
    }
    _reconcile();
  }

  void _scheduleTimer() {
    _cancelTimer();
    final delay = ref.read(headlessUnloadDelayProvider);
    final cycle = _unloadCycle;
    _timer = Timer(
      delay <= Duration.zero ? Duration.zero : delay,
      () => unawaited(_attemptUnload(cycle)),
    );
  }

  void _cancelTimer() {
    _timer?.cancel();
    _timer = null;
  }

  Future<void> _attemptUnload(int cycle) async {
    _timer = null;
    if (!ref.mounted || cycle != _unloadCycle || _inFlight || state.unloading) {
      return;
    }
    if (!_isCurrentEligible()) {
      if (state.armed) {
        state = state.copyWith(armed: false);
      }
      return;
    }

    bool isStaleOrIneligible() =>
        !ref.mounted || cycle != _unloadCycle || !_isCurrentEligible();

    final attemptId = ++_nextAttemptId;
    final abortCompleter = Completer<void>();
    _activeAttemptId = attemptId;
    _activeAbort = abortCompleter;
    final startCancelSeq = ref.read(desktopTrayProvider).unloadCancelledSeq;
    state = state.copyWith(
      armed: false,
      unloadAttempts: state.unloadAttempts + 1,
    );

    var loggingClosed = false;
    var detachStarted = false;
    var accepted = false;
    var rejectedByNative = false;
    var suspendTimedOut = false;
    SessionController? sessionController;
    ({String message, String operation, Object error, StackTrace stackTrace})?
    failure;

    try {
      final trayGateway = ref.read(desktopTrayGatewayProvider);
      bool canUnload;
      try {
        canUnload = await trayGateway.canUnloadEngine();
      } catch (e, st) {
        canUnload = false;
        logWarn(
          'headless engine unload eligibility check failed',
          target: 'app',
          fields: <String, dynamic>{'operation': 'canUnloadEngine'},
          error: e,
          stackTrace: st,
        );
      }
      if (isStaleOrIneligible() || !canUnload) {
        return;
      }

      final uiContext = _snapshotUiContext();
      _clearFlutterImageCache();

      await ref.read(preferencesStoreProvider).flush();
      if (isStaleOrIneligible()) {
        return;
      }

      // The frontend log observer is closed next, so the milestone is logged first.
      logInfo(
        'unloading the headless engine after idle timeout',
        target: 'app',
        fields: <String, dynamic>{
          'attempt': state.unloadAttempts,
          'idle_seconds': ref.read(headlessUnloadDelayProvider).inSeconds,
        },
      );
      loggingClosed = true;
      await closeFrontendLoggingObserver();
      if (isStaleOrIneligible()) {
        return;
      }

      final coreSession = ref.read(coreSessionProvider);
      final controller = ref.read(sessionViewProvider.notifier);
      sessionController = controller;
      coreSession.saveUiContext(context: uiContext);
      state = state.copyWith(unloading: true);

      detachStarted = true;
      final EventSuspendOutcome suspendOutcome;
      try {
        suspendOutcome = await controller.suspendEventsForEngineUnload(
          abortSignal: abortCompleter.future,
        );
      } catch (e, st) {
        failure = (
          message:
              'failed to suspend event stream before headless engine unload',
          operation: 'suspendEventsForEngineUnload',
          error: e,
          stackTrace: st,
        );
        return;
      }
      if (suspendOutcome == EventSuspendOutcome.timedOut) {
        suspendTimedOut = true;
        return;
      }
      if (suspendOutcome == EventSuspendOutcome.aborted ||
          isStaleOrIneligible()) {
        return;
      }

      try {
        accepted = await trayGateway.unloadEngine();
      } catch (e, st) {
        accepted = false;
        failure = (
          message: 'headless engine unload failed',
          operation: 'unloadEngine',
          error: e,
          stackTrace: st,
        );
      }
      if (!accepted && failure == null) {
        rejectedByNative = true;
      }
    } catch (e, st) {
      failure = (
        message: 'headless engine unload aborted unexpectedly',
        operation: 'attemptUnload',
        error: e,
        stackTrace: st,
      );
    } finally {
      if (_activeAttemptId == attemptId) {
        try {
          if (!accepted &&
              (detachStarted ||
                  loggingClosed ||
                  (ref.mounted && state.unloading))) {
            await _rollbackUnload(
              sessionController: sessionController,
              detachStarted: detachStarted,
              loggingClosed: loggingClosed,
            );
          }
        } finally {
          if (_activeAttemptId == attemptId) {
            _activeAttemptId = null;
            _activeAbort = null;
          }
        }
        if (!accepted) {
          // Logged after the observer is reopened so the record reaches the file,
          // even if the provider disposed while rolling back.
          if (failure != null) {
            logError(
              failure.message,
              target: 'app',
              fields: <String, dynamic>{'operation': failure.operation},
              error: failure.error,
              stackTrace: failure.stackTrace,
            );
          } else if (suspendTimedOut) {
            logWarn(
              'timed out waiting for event stream cancel before headless unload',
              target: 'app',
              fields: <String, dynamic>{
                'operation': 'suspendEventsForEngineUnload',
              },
            );
          } else if (rejectedByNative) {
            logWarn('native rejected headless engine unload', target: 'app');
          }
        }
        if (ref.mounted) {
          if (accepted) {
            if (state.unloading &&
                (!ref.read(desktopTrayProvider).trayHidden ||
                    ref.read(desktopTrayProvider).unloadCancelledSeq !=
                        startCancelSeq)) {
              unawaited(_recoverFromCancelledUnload());
            }
          } else {
            _reconcile();
          }
        }
      }
    }
  }

  UiTransientContextView _snapshotUiContext() {
    final view = ref.read(sessionViewProvider);
    final sessionController = ref.read(sessionViewProvider.notifier);
    final selectedChannel = ref.read(selectedChannelProvider);
    final selectedMember = ref.read(selectedMemberProvider);
    final mainTab = ref.read(workspaceMainTabProvider);
    final drafts = ref.read(workspaceChatDraftsProvider);

    final rawDrafts = <ChatDraftEntryView>[
      for (final entry in drafts.entries)
        if (entry.value.text.isNotEmpty)
          ChatDraftEntryView(
            serverId: entry.key.serverId,
            channelId: entry.key.channelId,
            scope: entry.key.scope.protocolMode,
            recipientUid: entry.key.recipientUid,
            recipientId: entry.key.recipientId,
            text: entry.value.text,
            selectionBase: entry.value.selection.baseOffset,
            selectionExtent: entry.value.selection.extentOffset,
          ),
    ];
    final cappedDrafts = rawDrafts.length > maxRestoredChatDrafts
        ? rawDrafts.sublist(rawDrafts.length - maxRestoredChatDrafts)
        : rawDrafts;

    return UiTransientContextView(
      selectedChannelServerId: selectedChannel?.serverId,
      selectedChannelId: selectedChannel?.channelId,
      selectedMember: selectedMember == null
          ? null
          : SelectedMemberContextView(
              serverId: selectedMember.serverId,
              clientId: selectedMember.clientId,
              uid: selectedMember.uid,
              snapshot: selectedMember.snapshot,
              selectionEpoch: selectedMember.selectionEpoch,
            ),
      mainTab: mainTab.name,
      chatScope: view.chatScope.protocolMode,
      directRecipientUid: view.directRecipientUid,
      directRecipientId: view.directRecipientId,
      unreadScopes: Int32List.fromList([
        for (final scope in view.unreadScopes) scope.protocolMode,
      ]),
      unreadPeers: view.unreadPeers.toList(growable: false),
      lastSeenMessageSeq: sessionController.lastSeenMessageSeq,
      textDrafts: cappedDrafts,
      networkPanelPinned: view.networkPanelPinned,
    );
  }

  void _clearFlutterImageCache() {
    if (kDebugMode && BindingBase.debugBindingType() == null) {
      return;
    }
    final imageCache = PaintingBinding.instance.imageCache;
    imageCache.clear();
    imageCache.clearLiveImages();
  }
}
