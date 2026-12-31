import 'dart:async';
import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:fake_async/fake_async.dart';
import 'package:flspeak/app.dart';
import 'package:flspeak/core/app_shutdown.dart';
import 'package:flspeak/core/headless_tray.dart';
import 'package:flspeak/core/hotkeys.dart';
import 'package:flspeak/core/image_host.dart';
import 'package:flspeak/core/logging/json_lines_file_observer.dart';
import 'package:flspeak/core/logging/logger.dart';
import 'package:flspeak/core/models.dart';
import 'package:flspeak/core/platform/desktop_tray.dart';
import 'package:flspeak/core/platform/desktop_window.dart';
import 'package:flspeak/core/platform/global_hotkey.dart';
import 'package:flspeak/core/power_mode.dart';
import 'package:flspeak/core/preferences.dart';
import 'package:flspeak/core/providers.dart';
import 'package:flspeak/core/stream_publisher.dart';
import 'package:flspeak/core/stream_viewer.dart';
import 'package:flspeak/features/workspace/workspace_state.dart';
import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:talker/talker.dart';

class _RecordingPreferencesStore extends PreferencesStore {
  _RecordingPreferencesStore([SessionPreferences? preferences, this.onFlush])
    : super.inMemory(preferences: preferences);

  final void Function()? onFlush;
  int flushCalls = 0;

  @override
  Future<void> flush() {
    flushCalls++;
    onFlush?.call();
    return super.flush();
  }
}

class _PendingImageUploadSettingsController
    extends ImageUploadSettingsController {
  _PendingImageUploadSettingsController(this._future);

  final Future<ImageUploadSettings> _future;

  @override
  Future<ImageUploadSettings> build() => _future;
}

class _FakeTrayGateway implements DesktopTrayGateway {
  _FakeTrayGateway({
    this.canUnloadResult = true,
    this.unloadResult = true,
    this.onCanUnload,
    this.canUnloadImpl,
    this.onUnload,
    this.unloadImpl,
  });

  @override
  bool get isSupported => true;

  bool initialAvailable = true;
  bool canUnloadResult;
  bool unloadResult;
  final void Function()? onCanUnload;
  final Future<bool> Function()? canUnloadImpl;
  final void Function()? onUnload;
  final Future<bool> Function()? unloadImpl;

  void Function(bool available)? _onAvailabilityChanged;
  void Function(bool hidden)? _onTrayHiddenChanged;
  void Function()? _onEngineUnloadCancelled;

  int canUnloadCalls = 0;
  int unloadCalls = 0;
  int quitCalls = 0;

  @override
  void setHandler({
    void Function(DesktopTrayAction action)? onAction,
    void Function(bool available)? onAvailabilityChanged,
    void Function(bool hidden)? onTrayHiddenChanged,
    void Function()? onEngineUnloadCancelled,
  }) {
    _onAvailabilityChanged = onAvailabilityChanged;
    _onTrayHiddenChanged = onTrayHiddenChanged;
    _onEngineUnloadCancelled = onEngineUnloadCancelled;
  }

  @override
  Future<bool> initialize({
    required bool closeToTray,
    required DesktopTrayMenuState menu,
  }) async => initialAvailable;

  @override
  Future<void> setCloseToTray(bool enabled) async {}

  @override
  Future<void> updateMenu(DesktopTrayMenuState menu) async {}

  @override
  Future<bool> isAvailable() async => initialAvailable;

  @override
  Future<bool> canUnloadEngine() async {
    canUnloadCalls++;
    onCanUnload?.call();
    if (canUnloadImpl != null) {
      return canUnloadImpl!();
    }
    return canUnloadResult;
  }

  @override
  Future<bool> unloadEngine() async {
    unloadCalls++;
    onUnload?.call();
    if (unloadImpl != null) {
      return unloadImpl!();
    }
    return unloadResult;
  }

  @override
  Future<void> showWindow() async {}

  @override
  Future<void> quit() async {
    quitCalls++;
  }

  void emitAvailability(bool available) =>
      _onAvailabilityChanged?.call(available);
  void emitTrayHidden(bool hidden) => _onTrayHiddenChanged?.call(hidden);
  void emitEngineUnloadCancelled() => _onEngineUnloadCancelled?.call();
}

class _FakeCoreSession extends Fake implements CoreSession {
  _FakeCoreSession({this.onSaveUiContext, this.onDetachView});

  // ignore: close_sinks
  final StreamController<CoreEvent> eventsController =
      StreamController<CoreEvent>.broadcast();
  final void Function(UiTransientContextView context)? onSaveUiContext;
  final void Function()? onDetachView;

  final List<UiTransientContextView> savedContexts = <UiTransientContextView>[];
  int detachViewCalls = 0;
  int pttActiveCount = 0;
  final List<bool> pttStates = <bool>[];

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
  void saveUiContext({required UiTransientContextView context}) {
    savedContexts.add(context);
    onSaveUiContext?.call(context);
  }

  @override
  void detachView() {
    detachViewCalls++;
    onDetachView?.call();
  }

  @override
  Future<void> setPowerMode({required CorePowerMode mode}) async {}

  @override
  Future<void> setPttActive({required bool active}) async {
    pttActiveCount++;
    pttStates.add(active);
  }
}

Stream<CoreEvent> _proxyStreamWithCancel(
  Stream<CoreEvent> source, {
  FutureOr<void> Function()? onBeforeCancel,
  FutureOr<void> Function()? onAfterCancel,
}) {
  late final StreamSubscription<CoreEvent> inner;
  late final StreamController<CoreEvent> proxy;
  proxy = StreamController<CoreEvent>(
    onListen: () {
      inner = source.listen(
        proxy.add,
        onError: proxy.addError,
        onDone: proxy.close,
      );
    },
    onCancel: () async {
      final before = onBeforeCancel?.call();
      if (before is Future<void>) {
        await before;
      }
      await inner.cancel();
      final after = onAfterCancel?.call();
      if (after is Future<void>) {
        await after;
      }
    },
  );
  return proxy.stream;
}

class _ResubscribingCoreSession extends Fake implements CoreSession {
  _ResubscribingCoreSession({
    required this.eventsController,
    required this.onEvents,
    required this.onDetach,
    required this.onSaveUiContext,
    this.onEventsCancel,
  });

  final StreamController<CoreEvent> eventsController;
  final void Function() onEvents;
  final void Function() onDetach;
  final void Function(UiTransientContextView context) onSaveUiContext;
  final void Function()? onEventsCancel;

  @override
  Stream<CoreEvent> events() {
    onEvents();
    if (onEventsCancel == null) {
      return eventsController.stream;
    }
    return _proxyStreamWithCancel(
      eventsController.stream,
      onBeforeCancel: onEventsCancel,
    );
  }

  @override
  Future<List<ServerProfileView>> listServers() async => const [];

  @override
  Future<List<ServerIconView>> listServerIcons() async => const [];

  @override
  Future<IdentityListView> listIdentities() async =>
      const IdentityListView(activeIdentityId: '', identities: []);

  @override
  void saveUiContext({required UiTransientContextView context}) {
    onSaveUiContext(context);
  }

  @override
  void detachView() {
    onDetach();
  }

  @override
  Future<void> setPowerMode({required CorePowerMode mode}) async {}
}

/// 复刻 `flutter_rust_bridge` `RustStreamSink` 行为：
/// `async*` 阻塞在底层 `StreamController` 的 `await for` 上，只有 `detachView()` 关闭底层流后
/// `subscription.cancel()` 才会返回。
class _FrbLikeCoreSession extends Fake implements CoreSession {
  _FrbLikeCoreSession({
    this.onDetachView,
    this.onEventsCancel,
    this.onCancel,
    this.closeBackingOnDetach = true,
    this.throwOnDetachOnce = false,
    this.throwOnCancelOnce = false,
    this.throwOnEventsOnce = false,
  });

  final void Function(int generation)? onDetachView;
  final void Function(int generation)? onEventsCancel;
  final Future<void>? Function(int generation)? onCancel;
  bool closeBackingOnDetach;
  bool throwOnDetachOnce;
  bool throwOnCancelOnce;
  bool throwOnEventsOnce;

  int _generation = 0;
  int cancelCalls = 0;
  StreamController<CoreEvent>? _activeController;
  final List<StreamController<CoreEvent>> _controllers =
      <StreamController<CoreEvent>>[];

  int get eventsCalls => _generation;

  void emitEvent(CoreEvent event) {
    final controller = _activeController;
    if (controller != null && !controller.isClosed) {
      controller.add(event);
    }
  }

  Future<void> closeActiveController() async {
    final controller = _activeController;
    if (controller != null && !controller.isClosed) {
      await controller.close();
    }
  }

  Future<void> closeAllControllers() async {
    for (final controller in _controllers) {
      if (!controller.isClosed) {
        await controller.close();
      }
    }
  }

  @override
  Stream<CoreEvent> events() {
    if (throwOnEventsOnce) {
      throwOnEventsOnce = false;
      throw StateError('resubscribe failed');
    }
    final generation = ++_generation;
    final controller = StreamController<CoreEvent>();
    _controllers.add(controller);
    _activeController = controller;
    final innerStream = _wrapLikeFrb(controller, generation);
    final customCancel = onCancel;
    if (!throwOnCancelOnce && customCancel == null) {
      return innerStream;
    }
    return _proxyStreamWithCancel(
      innerStream,
      onBeforeCancel: customCancel == null
          ? null
          : () {
              cancelCalls++;
              return customCancel(generation);
            },
      onAfterCancel: !throwOnCancelOnce
          ? null
          : () {
              if (throwOnCancelOnce) {
                throwOnCancelOnce = false;
                throw StateError('cancel failed');
              }
            },
    );
  }

  Stream<CoreEvent> _wrapLikeFrb(
    StreamController<CoreEvent> controller,
    int generation,
  ) async* {
    try {
      await for (final event in controller.stream) {
        yield event;
      }
    } finally {
      cancelCalls++;
      onEventsCancel?.call(generation);
    }
  }

  @override
  void detachView() {
    final generation = _generation;
    onDetachView?.call(generation);
    if (throwOnDetachOnce) {
      throwOnDetachOnce = false;
      throw StateError('detach failed');
    }
    if (closeBackingOnDetach) {
      final controller = _activeController;
      if (controller != null && !controller.isClosed) {
        unawaited(controller.close());
      }
    }
  }

  @override
  Future<SessionHydrationView> hydrate() async {
    return SessionHydrationView(
      state: const CoreSessionState.disconnected(),
      connectionEpoch: 0,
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
      soundCues: defaultSoundCuesSettings,
    );
  }

  @override
  Future<List<ServerProfileView>> listServers() async => const [];

  @override
  Future<List<ServerIconView>> listServerIcons() async => const [];

  @override
  Future<IdentityListView> listIdentities() async =>
      const IdentityListView(activeIdentityId: '', identities: []);

  @override
  void saveUiContext({required UiTransientContextView context}) {}

  @override
  Future<void> setPowerMode({required CorePowerMode mode}) async {}
}

class _MutableSessionController extends SessionController {
  _MutableSessionController(this._initial, {this.initialLastSeenSeq = 0});

  final SessionView _initial;
  final int initialLastSeenSeq;

  @override
  int get lastSeenMessageSeq => initialLastSeenSeq;

  @override
  SessionView build() => _initial;

  void updateView(SessionView next) {
    state = next;
  }
}

class _FakeStreamPublisherController extends StreamPublisherController {
  @override
  StreamPublisherState build() => const StreamPublisherState();

  void setPublisherState(StreamPublisherState next) {
    state = next;
  }
}

class _FakeStreamViewerController extends StreamViewerController {
  @override
  StreamViewerState build() => const StreamViewerState();

  void setViewerState(StreamViewerState next) {
    state = next;
  }
}

SessionView _connectedView({
  bool testingMic = false,
  String? watchingStreamId,
  Map<(int, int), int?> activeFileDownloads = const {},
  Map<int, FileTransfer> transfers = const {},
  int hydratedActiveTransferCount = 0,
}) {
  return SessionView(
    state: const CoreSessionState.connected(clientId: 1, channelId: 10),
    activeServerId: 'srv-1',
    connectionEpoch: 1,
    chatScope: ChatScope.direct,
    directRecipientUid: 'uid-peer',
    directRecipientId: 7,
    unreadScopes: const <ChatScope>{ChatScope.channel},
    unreadPeers: const <String>{'uid-other'},
    testingMic: testingMic,
    watchingStreamId: watchingStreamId,
    activeFileDownloads: activeFileDownloads,
    transfers: transfers,
    hydratedActiveTransferCount: hydratedActiveTransferCount,
    networkPanelPinned: true,
  );
}

List<File> _frontendLogFiles(Directory dir) {
  if (!dir.existsSync()) return const <File>[];
  return dir
      .listSync()
      .whereType<File>()
      .where((file) => p.basename(file.path).startsWith('frontend.'))
      .toList();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() async {
    await shutdownLoggingPipeline();
    WindowChrome.resetStateForTest();
    debugDefaultTargetPlatformOverride = null;
  });

  test('default headless unload delay is 30 seconds', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);

    expect(
      container.read(headlessUnloadDelayProvider),
      const Duration(seconds: 30),
    );
  });

  test(
    '30s timer triggers only on trayHidden and never on windowMinimized',
    () {
      fakeAsync((async) {
        final trayGateway = _FakeTrayGateway();
        final coreSession = _FakeCoreSession();
        final store = _RecordingPreferencesStore();
        final sessionController = _MutableSessionController(_connectedView());

        final container = ProviderContainer(
          overrides: [
            coreSessionProvider.overrideWithValue(coreSession),
            desktopTrayGatewayProvider.overrideWithValue(trayGateway),
            preferencesStoreProvider.overrideWithValue(store),
            sessionViewProvider.overrideWith(() => sessionController),
            headlessUnloadEnabledProvider.overrideWithValue(true),
            initialAppLifecycleStateProvider.overrideWithValue(
              AppLifecycleState.resumed,
            ),
            deepSleepDelayProvider.overrideWithValue(
              const Duration(seconds: 10),
            ),
          ],
        );
        addTearDown(container.dispose);

        container.read(appPowerModeProvider);
        container.read(desktopTrayProvider);
        final initialUnloadState = container.read(headlessTrayUnloadProvider);
        expect(initialUnloadState.armed, isFalse);
        async.flushMicrotasks();

        // Minimizing the window transitions through shallowSleep -> deepSleep
        // but must never arm or trigger headless engine unload.
        WindowChrome.isMinimized.value = true;
        expect(container.read(appPowerModeProvider), AppPowerMode.shallowSleep);
        async.elapse(const Duration(seconds: 10));
        expect(container.read(appPowerModeProvider), AppPowerMode.deepSleep);
        async.elapse(const Duration(seconds: 60));

        expect(container.read(headlessTrayUnloadProvider).armed, isFalse);
        expect(container.read(headlessTrayUnloadProvider).unloadAttempts, 0);
        expect(trayGateway.canUnloadCalls, 0);
        expect(trayGateway.unloadCalls, 0);
        expect(coreSession.detachViewCalls, 0);

        // Restoring from minimize and hiding to tray arms the 30s gate.
        WindowChrome.isMinimized.value = false;
        trayGateway.emitTrayHidden(true);
        expect(container.read(headlessTrayUnloadProvider).armed, isTrue);

        // Restoring at 25s cancels the timer; hiding again restarts full 30s.
        async.elapse(const Duration(seconds: 25));
        expect(trayGateway.unloadCalls, 0);
        trayGateway.emitTrayHidden(false);
        expect(container.read(headlessTrayUnloadProvider).armed, isFalse);

        trayGateway.emitTrayHidden(true);
        expect(container.read(headlessTrayUnloadProvider).armed, isTrue);
        async.elapse(const Duration(seconds: 29));
        expect(trayGateway.unloadCalls, 0);

        async.elapse(const Duration(seconds: 1));
        async.flushMicrotasks();

        expect(trayGateway.canUnloadCalls, 1);
        expect(trayGateway.unloadCalls, 1);
        expect(coreSession.savedContexts, hasLength(1));
        expect(coreSession.detachViewCalls, 1);
        expect(container.read(headlessTrayUnloadProvider).unloading, isTrue);
      });
    },
  );

  test('all 6 blockers defer headless unload and re-arm full 30s timer once cleared', () {
    for (final blockerName in const <String>[
      'publishingScreenShare',
      'watchingScreenShare',
      'testingMic',
      'activeFileDownload',
      'activeTransferMap',
      'hydratedActiveTransferCount',
      'activeChatImageUpload',
      'recordingHotkey',
      'heldPhysicalHotkey',
    ]) {
      fakeAsync((async) {
        final trayGateway = _FakeTrayGateway();
        final coreSession = _FakeCoreSession();
        final store = _RecordingPreferencesStore();
        final sessionController = _MutableSessionController(_connectedView());
        final publisher = _FakeStreamPublisherController();
        final viewer = _FakeStreamViewerController();

        final container = ProviderContainer(
          overrides: [
            coreSessionProvider.overrideWithValue(coreSession),
            desktopTrayGatewayProvider.overrideWithValue(trayGateway),
            preferencesStoreProvider.overrideWithValue(store),
            sessionViewProvider.overrideWith(() => sessionController),
            streamPublisherProvider.overrideWith(() => publisher),
            streamViewerProvider.overrideWith(() => viewer),
            headlessUnloadEnabledProvider.overrideWithValue(true),
            initialAppLifecycleStateProvider.overrideWithValue(
              AppLifecycleState.resumed,
            ),
          ],
        );
        addTearDown(container.dispose);

        container.read(desktopTrayProvider);
        container.read(headlessTrayUnloadProvider);
        async.flushMicrotasks();

        void setBlocked(bool blocked) {
          switch (blockerName) {
            case 'publishingScreenShare':
              publisher.setPublisherState(
                StreamPublisherState(isSharing: blocked),
              );
            case 'watchingScreenShare':
              viewer.setViewerState(
                StreamViewerState(
                  streamId: blocked ? 'stream-1' : null,
                  isConnecting: blocked,
                ),
              );
              sessionController.updateView(
                _connectedView(watchingStreamId: blocked ? 'stream-1' : null),
              );
            case 'testingMic':
              sessionController.updateView(_connectedView(testingMic: blocked));
            case 'activeFileDownload':
              sessionController.updateView(
                _connectedView(
                  activeFileDownloads: blocked
                      ? const <(int, int), int?>{(1, 10): 9}
                      : const {},
                ),
              );
            case 'activeTransferMap':
              sessionController.updateView(
                _connectedView(
                  transfers: blocked
                      ? const <int, FileTransfer>{
                          5: FileTransfer(remotePath: '/a', total: 100),
                        }
                      : const <int, FileTransfer>{
                          5: FileTransfer(
                            remotePath: '/a',
                            total: 100,
                            transferred: 100,
                            finished: true,
                          ),
                        },
                ),
              );
            case 'hydratedActiveTransferCount':
              sessionController.updateView(
                _connectedView(hydratedActiveTransferCount: blocked ? 1 : 0),
              );
            case 'activeChatImageUpload':
              final uploads = container.read(
                activeChatImageUploadsProvider.notifier,
              );
              if (blocked) {
                uploads.increment();
              } else {
                uploads.decrement();
              }
            case 'recordingHotkey':
              container
                  .read(hotkeyRecordingProvider.notifier)
                  .setRecording(blocked);
            case 'heldPhysicalHotkey':
              container
                  .read(heldPhysicalHotkeyProvider.notifier)
                  .setHeld(blocked);
          }
        }

        setBlocked(true);
        trayGateway.emitTrayHidden(true);
        expect(
          container.read(headlessTrayUnloadProvider).armed,
          isFalse,
          reason: '$blockerName must prevent arming unload timer',
        );
        expect(
          container.read(headlessUnloadBlockersProvider).isBlocked,
          isTrue,
          reason: '$blockerName must report blocked',
        );

        async.elapse(const Duration(seconds: 45));
        expect(trayGateway.unloadCalls, 0);

        // Clearing blocker while still hidden re-arms a full 30s countdown.
        setBlocked(false);
        expect(
          container.read(headlessUnloadBlockersProvider).isBlocked,
          isFalse,
        );
        expect(container.read(headlessTrayUnloadProvider).armed, isTrue);

        async.elapse(const Duration(seconds: 29));
        expect(trayGateway.unloadCalls, 0);

        async.elapse(const Duration(seconds: 1));
        async.flushMicrotasks();
        expect(
          trayGateway.unloadCalls,
          1,
          reason: 'Clearing $blockerName must allow unload after 30s',
        );
      });
    }
  });

  test('snapshots plain-text UI context, flushes prefs, closes frontend logging only, and detaches view on unload', () async {
    final tempDir = await Directory.systemTemp.createTemp(
      'flspeak_headless_unload_log_',
    );
    addTearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    var rustLogInitCalls = 0;
    await initLoggingPipeline(
      overrideLogDir: tempDir,
      minimumLevel: LogLevel.info,
      initRust: (_) async {
        rustLogInitCalls++;
      },
    );
    expect(rustLogInitCalls, 1);

    final order = <String>[];
    final trayGateway = _FakeTrayGateway(
      onCanUnload: () => order.add('canUnloadEngine'),
      onUnload: () => order.add('unloadEngine'),
    );
    final coreSession = _FakeCoreSession(
      onSaveUiContext: (_) => order.add('saveUiContext'),
      onDetachView: () => order.add('detachView'),
    );
    final store = _RecordingPreferencesStore(
      const SessionPreferences(nickname: 'Tester'),
      () => order.add('flushPreferences'),
    );
    final sessionController = _MutableSessionController(
      _connectedView(),
      initialLastSeenSeq: 42,
    );

    final container = ProviderContainer(
      overrides: [
        coreSessionProvider.overrideWithValue(coreSession),
        desktopTrayGatewayProvider.overrideWithValue(trayGateway),
        preferencesStoreProvider.overrideWithValue(store),
        sessionViewProvider.overrideWith(() => sessionController),
        headlessUnloadEnabledProvider.overrideWithValue(true),
        headlessUnloadDelayProvider.overrideWithValue(Duration.zero),
        initialAppLifecycleStateProvider.overrideWithValue(
          AppLifecycleState.resumed,
        ),
      ],
    );
    addTearDown(container.dispose);

    container.read(desktopTrayProvider);
    container
        .read(selectedChannelProvider.notifier)
        .select(20, serverId: 'srv-1');
    container
        .read(selectedMemberProvider.notifier)
        .select(
          const ClientView(
            id: 7,
            nickname: 'Peer',
            uid: 'uid-peer',
            channelId: 20,
          ),
          serverId: 'srv-1',
        );
    container
        .read(workspaceMainTabProvider.notifier)
        .select(WorkspaceMainTab.details);
    container.read(workspaceChatDraftsProvider.notifier).save(
      (
        serverId: 'srv-1',
        channelId: 20,
        scope: ChatScope.direct,
        recipientUid: 'uid-peer',
        recipientId: 7,
      ),
      const TextEditingValue(
        text: 'unsent note',
        selection: TextSelection.collapsed(offset: 6),
      ),
    );

    container.read(headlessTrayUnloadProvider);
    await Future<void>.delayed(Duration.zero);

    logInfo('before-unload', target: 'test');
    trayGateway.emitTrayHidden(true);
    await Future<void>.delayed(const Duration(milliseconds: 20));

    final unloadIndex = order.indexOf('unloadEngine');
    expect(unloadIndex, greaterThanOrEqualTo(0));
    expect(order, contains('canUnloadEngine'));
    for (final requiredBeforeUnload in const [
      'flushPreferences',
      'saveUiContext',
      'detachView',
    ]) {
      final index = order.indexOf(requiredBeforeUnload);
      expect(index, greaterThanOrEqualTo(0));
      expect(index, lessThan(unloadIndex));
    }
    expect(container.read(headlessTrayUnloadProvider).unloading, isTrue);

    final saved = coreSession.savedContexts.single;
    expect(saved.selectedChannelServerId, 'srv-1');
    expect(saved.selectedChannelId, 20);
    expect(saved.selectedMember?.uid, 'uid-peer');
    expect(saved.mainTab, 'details');
    expect(saved.chatScope, ChatScope.direct.protocolMode);
    expect(saved.directRecipientUid, 'uid-peer');
    expect(saved.directRecipientId, 7);
    expect(saved.unreadScopes, equals([ChatScope.channel.protocolMode]));
    expect(saved.unreadPeers, equals(['uid-other']));
    expect(saved.lastSeenMessageSeq, 42);
    expect(saved.networkPanelPinned, isTrue);
    expect(saved.textDrafts.single.text, 'unsent note');
    expect(saved.textDrafts.single.selectionBase, 6);

    // Frontend file observer was closed so new logs no longer hit frontend.*.log.
    logInfo('after-unload-should-not-hit-file', target: 'test');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    final files = _frontendLogFiles(tempDir);
    expect(files, hasLength(1));
    final logContent = files.single.readAsStringSync();
    expect(logContent, contains('before-unload'));
    expect(logContent, isNot(contains('after-unload-should-not-hit-file')));
  });

  test('rolls back unloading state, reopens frontend logging observer, and re-arms timer when unloadEngine returns false', () async {
    final tempDir = await Directory.systemTemp.createTemp(
      'flspeak_headless_rollback_log_',
    );
    addTearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    await initLoggingPipeline(
      overrideLogDir: tempDir,
      minimumLevel: LogLevel.info,
      initRust: (_) async {},
    );

    final trayGateway = _FakeTrayGateway(
      canUnloadResult: true,
      unloadResult: false,
    );
    final coreSession = _FakeCoreSession();
    final store = _RecordingPreferencesStore();
    final sessionController = _MutableSessionController(_connectedView());

    final container = ProviderContainer(
      overrides: [
        coreSessionProvider.overrideWithValue(coreSession),
        desktopTrayGatewayProvider.overrideWithValue(trayGateway),
        preferencesStoreProvider.overrideWithValue(store),
        sessionViewProvider.overrideWith(() => sessionController),
        headlessUnloadEnabledProvider.overrideWithValue(true),
        headlessUnloadDelayProvider.overrideWithValue(
          const Duration(milliseconds: 30),
        ),
        initialAppLifecycleStateProvider.overrideWithValue(
          AppLifecycleState.resumed,
        ),
      ],
    );
    addTearDown(container.dispose);

    container.read(desktopTrayProvider);
    container.read(headlessTrayUnloadProvider);
    await Future<void>.delayed(Duration.zero);

    trayGateway.emitTrayHidden(true);
    await Future<void>.delayed(const Duration(milliseconds: 50));

    expect(trayGateway.unloadCalls, greaterThanOrEqualTo(1));
    expect(coreSession.detachViewCalls, greaterThanOrEqualTo(1));
    expect(container.read(headlessTrayUnloadProvider).unloading, isFalse);
    expect(container.read(headlessTrayUnloadProvider).armed, isTrue);

    logInfo('after-rollback-reopened', target: 'test');
    await shutdownLoggingPipeline(shutdownRust: false);

    final files = _frontendLogFiles(tempDir);
    expect(files, isNotEmpty);
    expect(
      files.single.readAsStringSync(),
      contains('after-rollback-reopened'),
    );
  });

  test('detaches live event subscription before unloadEngine and re-attaches cleanly on rejection', () async {
    final order = <String>[];
    var detachCount = 0;
    var eventsCalls = 0;
    final trayGateway = _FakeTrayGateway(
      canUnloadResult: true,
      unloadResult: false,
      onUnload: () => order.add('unloadEngine'),
    );
    final events = StreamController<CoreEvent>.broadcast();
    addTearDown(events.close);
    final coreSession = _FakeCoreSession(
      onDetachView: () {
        detachCount++;
        order.add('detachView');
      },
    );
    final liveSession = _ResubscribingCoreSession(
      eventsController: events,
      onEvents: () => eventsCalls++,
      onDetach: () {
        detachCount++;
        order.add('detachView');
      },
      onEventsCancel: () => order.add('eventsCancel'),
      onSaveUiContext: (_) => order.add('saveUiContext'),
    );
    final store = _RecordingPreferencesStore();

    final container = ProviderContainer(
      overrides: [
        coreSessionProvider.overrideWithValue(liveSession),
        desktopTrayGatewayProvider.overrideWithValue(trayGateway),
        preferencesStoreProvider.overrideWithValue(store),
        headlessUnloadEnabledProvider.overrideWithValue(true),
        headlessUnloadDelayProvider.overrideWithValue(
          const Duration(milliseconds: 20),
        ),
        initialAppLifecycleStateProvider.overrideWithValue(
          AppLifecycleState.resumed,
        ),
      ],
    );
    addTearDown(() {
      coreSession.eventsController.close();
      container.dispose();
    });

    container.read(desktopTrayProvider);
    container.read(sessionViewProvider);
    container.read(headlessTrayUnloadProvider);
    await Future<void>.delayed(Duration.zero);

    expect(eventsCalls, 1);
    events.add(
      const CoreEvent.state(
        state: CoreSessionState.connected(clientId: 1, channelId: 10),
      ),
    );
    await Future<void>.delayed(Duration.zero);

    trayGateway.emitTrayHidden(true);
    await Future<void>.delayed(const Duration(milliseconds: 50));

    expect(detachCount, greaterThanOrEqualTo(1));
    final detachIndex = order.indexOf('detachView');
    final cancelIndex = order.indexOf('eventsCancel');
    final unloadIndex = order.indexOf('unloadEngine');
    expect(detachIndex, greaterThanOrEqualTo(0));
    expect(cancelIndex, greaterThan(detachIndex));
    expect(unloadIndex, greaterThan(cancelIndex));
    expect(eventsCalls, greaterThanOrEqualTo(2));

    // Stream remains live after rollback when unloadEngine returned false.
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
    await Future<void>.delayed(Duration.zero);
    expect(container.read(sessionViewProvider).muted, isTrue);
  });

  test('recovers event stream, frontend logging, and unloading state when native emits onEngineUnloadCancelled', () async {
    final tempDir = await Directory.systemTemp.createTemp(
      'flspeak_headless_cancelled_log_',
    );
    addTearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    await initLoggingPipeline(
      overrideLogDir: tempDir,
      minimumLevel: LogLevel.info,
      initRust: (_) async {},
    );

    var detachCount = 0;
    var eventsCalls = 0;
    final trayGateway = _FakeTrayGateway(
      canUnloadResult: true,
      unloadResult: true,
    );
    final events = StreamController<CoreEvent>.broadcast();
    addTearDown(events.close);
    final liveSession = _ResubscribingCoreSession(
      eventsController: events,
      onEvents: () => eventsCalls++,
      onDetach: () => detachCount++,
      onSaveUiContext: (_) {},
    );
    final store = _RecordingPreferencesStore();

    final container = ProviderContainer(
      overrides: [
        coreSessionProvider.overrideWithValue(liveSession),
        desktopTrayGatewayProvider.overrideWithValue(trayGateway),
        preferencesStoreProvider.overrideWithValue(store),
        headlessUnloadEnabledProvider.overrideWithValue(true),
        headlessUnloadDelayProvider.overrideWithValue(Duration.zero),
        initialAppLifecycleStateProvider.overrideWithValue(
          AppLifecycleState.resumed,
        ),
      ],
    );
    addTearDown(container.dispose);

    container.read(desktopTrayProvider);
    container.read(sessionViewProvider);
    container.read(headlessTrayUnloadProvider);
    await Future<void>.delayed(Duration.zero);

    expect(eventsCalls, 1);
    trayGateway.emitTrayHidden(true);
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(trayGateway.unloadCalls, 1);
    expect(detachCount, 1);
    expect(container.read(headlessTrayUnloadProvider).unloading, isTrue);

    // Simulate user restoring window before the deferred native teardown ran.
    trayGateway.emitEngineUnloadCancelled();
    trayGateway.emitTrayHidden(false);
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(container.read(headlessTrayUnloadProvider).unloading, isFalse);
    expect(eventsCalls, 2);

    // Event stream is live again and processes backend events normally.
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
    await Future<void>.delayed(Duration.zero);
    expect(container.read(sessionViewProvider).muted, isTrue);

    // Frontend logging observer was reopened and writes subsequent logs.
    logInfo('after-cancelled-unload-reopened', target: 'test');
    await shutdownLoggingPipeline(shutdownRust: false);
    final files = _frontendLogFiles(tempDir);
    expect(files, isNotEmpty);
    expect(
      files.single.readAsStringSync(),
      contains('after-cancelled-unload-reopened'),
    );
  });

  test('separates closeFrontendLoggingObserver and shutdownAppPipelines(shutdownBackend: false) from real exit', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final tempDir = await Directory.systemTemp.createTemp(
      'flspeak_shutdown_sep_',
    );
    addTearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    await initLoggingPipeline(
      overrideLogDir: tempDir,
      minimumLevel: LogLevel.info,
      initRust: (_) async {},
    );
    final store = _RecordingPreferencesStore();
    final events = <String>[];

    // Headless unload shutdown does NOT invoke persistent session or Rust logging shutdown.
    await shutdownAppPipelines(
      store,
      shutdownBackend: false,
      shutdownSession: () async => events.add('shutdownSession'),
      shutdownRustLogging: () async => events.add('shutdownRustLogging'),
    );
    expect(store.flushCalls, 1);
    expect(events, isEmpty);

    // Reopen observer and test real exit ordering: session shutdown happens BEFORE Rust logging shutdown.
    await initLoggingPipeline(
      overrideLogDir: tempDir,
      minimumLevel: LogLevel.info,
      initRust: (_) async {},
    );
    await shutdownAppPipelines(
      store,
      shutdownBackend: true,
      shutdownSession: () async => events.add('shutdownSession'),
      shutdownRustLogging: () async => events.add('shutdownRustLogging'),
    );
    expect(store.flushCalls, 2);
    expect(events, equals(['shutdownSession', 'shutdownRustLogging']));
  });

  test(
    'uploadChatImage tracks activeChatImageUploadsProvider in try/finally',
    () async {
      final core = _FakeCoreSession();
      final completer = Completer<ImageUploadSettings>();
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          imageUploadSettingsProvider.overrideWith(
            () => _PendingImageUploadSettingsController(completer.future),
          ),
        ],
      );
      addTearDown(container.dispose);

      expect(container.read(activeChatImageUploadsProvider), 0);
      final future = container
          .read(sessionViewProvider.notifier)
          .uploadChatImage(Uint8List.fromList([1, 2, 3]));
      expect(container.read(activeChatImageUploadsProvider), 1);
      expect(
        container.read(headlessUnloadBlockersProvider).activeFileTransfer,
        isTrue,
      );
      completer.complete(const ImageUploadSettings());
      await future;
      expect(container.read(activeChatImageUploadsProvider), 0);
      expect(
        container.read(headlessUnloadBlockersProvider).activeFileTransfer,
        isFalse,
      );
    },
  );

  test('hydratedActiveTransferCount blocks unload until cleared by TransferFinished or Disconnected', () async {
    final core = _FakeCoreSession();
    final controller = _MutableSessionController(
      _connectedView(hydratedActiveTransferCount: 1),
    );
    final container = ProviderContainer(
      overrides: [
        coreSessionProvider.overrideWithValue(core),
        sessionViewProvider.overrideWith(() => controller),
      ],
    );
    addTearDown(container.dispose);

    expect(
      container.read(headlessUnloadBlockersProvider).activeFileTransfer,
      isTrue,
    );

    controller.updateView(_connectedView(hydratedActiveTransferCount: 0));
    expect(
      container.read(headlessUnloadBlockersProvider).activeFileTransfer,
      isFalse,
    );
  });

  group('TsClientApp headless unload vs real exit lifecycle', () {
    testWidgets(
      'keeps PTT active and skips unregisterAll during headless tray unload detach/dispose, while real exit tears down both',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        const hotkeyChannel = MethodChannel('flspeak/global_hotkey');
        final hotkeyMethods = <String>[];
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          hotkeyChannel,
          (call) async {
            hotkeyMethods.add(call.method);
            if (call.method == 'syncBindings') {
              final bindings = (call.arguments as List<dynamic>)
                  .cast<Map<dynamic, dynamic>>();
              return <String, Object?>{
                for (final item in bindings)
                  item['id'] as String: <String, Object?>{
                    'ok': true,
                    'reason': 'registered',
                    'code': null,
                  },
              };
            }
            return true;
          },
        );
        addTearDown(() {
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            hotkeyChannel,
            null,
          );
        });

        final trayGateway = _FakeTrayGateway();
        final coreSession = _FakeCoreSession();
        final sessionController = _MutableSessionController(
          const SessionView(
            state: CoreSessionState.connected(clientId: 1, channelId: 10),
            activeServerId: 'srv-1',
            pttMode: true,
          ),
        );
        final store = _RecordingPreferencesStore(
          SessionPreferences(
            nickname: 'Tester',
            locale: 'en',
            hotkeys: {
              HotkeyAction.pushToTalk: HotkeyBinding(
                keyId: LogicalKeyboardKey.keyV.keyId,
              ),
            },
          ),
        );

        final container = ProviderContainer(
          overrides: [
            coreSessionProvider.overrideWithValue(coreSession),
            desktopTrayGatewayProvider.overrideWithValue(trayGateway),
            preferencesStoreProvider.overrideWithValue(store),
            sessionViewProvider.overrideWith(() => sessionController),
            headlessUnloadEnabledProvider.overrideWithValue(true),
            headlessUnloadDelayProvider.overrideWithValue(Duration.zero),
            storePathProvider.overrideWithValue(
              '/tmp/flspeak-headless-app-test/preferences.json',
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

        // Trigger PTT down -> heldPhysicalHotkeyProvider flips to true and blocks unload.
        final keyDownBytes = const StandardMethodCodec().encodeMethodCall(
          const MethodCall('onKeyDown', {'id': 'pushToTalk'}),
        );
        await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          hotkeyChannel.name,
          keyDownBytes,
          (_) {},
        );
        expect(container.read(heldPhysicalHotkeyProvider), isTrue);
        expect(
          container.read(headlessUnloadBlockersProvider).heldPhysicalHotkey,
          isTrue,
        );
        expect(coreSession.pttStates, equals([true]));

        // Release PTT -> unblocks and allows unload.
        final keyUpBytes = const StandardMethodCodec().encodeMethodCall(
          const MethodCall('onKeyUp', {'id': 'pushToTalk'}),
        );
        await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          hotkeyChannel.name,
          keyUpBytes,
          (_) {},
        );
        expect(container.read(heldPhysicalHotkeyProvider), isFalse);
        expect(coreSession.pttStates, equals([true, false]));

        trayGateway.emitTrayHidden(true);
        await tester.pump(const Duration(milliseconds: 20));
        expect(container.read(headlessTrayUnloadProvider).unloading, isTrue);

        hotkeyMethods.clear();
        coreSession.pttStates.clear();

        // Simulate engine detach & widget tree disposal during headless unload.
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.detached,
        );
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();

        expect(hotkeyMethods, isNot(contains('unregisterAll')));
        expect(coreSession.pttStates, isEmpty);
      },
    );

    testWidgets(
      'didRequestAppExit releases PTT and unregisters global hotkeys on real exit',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        const hotkeyChannel = MethodChannel('flspeak/global_hotkey');
        final hotkeyMethods = <String>[];
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          hotkeyChannel,
          (call) async {
            hotkeyMethods.add(call.method);
            if (call.method == 'syncBindings') {
              final bindings = (call.arguments as List<dynamic>)
                  .cast<Map<dynamic, dynamic>>();
              return <String, Object?>{
                for (final item in bindings)
                  item['id'] as String: <String, Object?>{
                    'ok': true,
                    'reason': 'registered',
                    'code': null,
                  },
              };
            }
            return true;
          },
        );
        addTearDown(() {
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            hotkeyChannel,
            null,
          );
        });

        final trayGateway = _FakeTrayGateway();
        final coreSession = _FakeCoreSession();
        final sessionController = _MutableSessionController(
          const SessionView(
            state: CoreSessionState.connected(clientId: 1, channelId: 10),
            activeServerId: 'srv-1',
            pttMode: true,
          ),
        );
        final store = _RecordingPreferencesStore(
          SessionPreferences(
            nickname: 'Tester',
            locale: 'en',
            hotkeys: {
              HotkeyAction.pushToTalk: HotkeyBinding(
                keyId: LogicalKeyboardKey.keyV.keyId,
              ),
            },
          ),
        );

        final container = ProviderContainer(
          overrides: [
            coreSessionProvider.overrideWithValue(coreSession),
            desktopTrayGatewayProvider.overrideWithValue(trayGateway),
            preferencesStoreProvider.overrideWithValue(store),
            sessionViewProvider.overrideWith(() => sessionController),
            headlessUnloadEnabledProvider.overrideWithValue(true),
            storePathProvider.overrideWithValue(
              '/tmp/flspeak-real-exit-test/preferences.json',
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

        final keyDownBytes = const StandardMethodCodec().encodeMethodCall(
          const MethodCall('onKeyDown', {'id': 'pushToTalk'}),
        );
        await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          hotkeyChannel.name,
          keyDownBytes,
          (_) {},
        );
        expect(coreSession.pttStates, equals([true]));

        hotkeyMethods.clear();
        final exitResponse = await tester.binding.handleRequestAppExit();
        expect(exitResponse, AppExitResponse.exit);
        expect(coreSession.pttStates, equals([true, false]));
        expect(hotkeyMethods, contains('unregisterAll'));
        expect(store.flushCalls, 1);
      },
    );

    test('recovers when trayHidden becomes false while unloadEngine is still in flight', () async {
      final unloadCompleter = Completer<bool>();
      var eventsCalls = 0;
      var detachCalls = 0;
      final events = StreamController<CoreEvent>.broadcast();
      addTearDown(events.close);

      final trayGateway = _FakeTrayGateway(
        canUnloadResult: true,
        unloadImpl: () => unloadCompleter.future,
      );
      final liveSession = _ResubscribingCoreSession(
        eventsController: events,
        onEvents: () => eventsCalls++,
        onDetach: () => detachCalls++,
        onSaveUiContext: (_) {},
      );
      final store = _RecordingPreferencesStore();

      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(liveSession),
          desktopTrayGatewayProvider.overrideWithValue(trayGateway),
          preferencesStoreProvider.overrideWithValue(store),
          headlessUnloadEnabledProvider.overrideWithValue(true),
          headlessUnloadDelayProvider.overrideWithValue(Duration.zero),
          initialAppLifecycleStateProvider.overrideWithValue(
            AppLifecycleState.resumed,
          ),
        ],
      );
      addTearDown(container.dispose);

      container.read(desktopTrayProvider);
      container.read(sessionViewProvider);
      container.read(headlessTrayUnloadProvider);
      await Future<void>.delayed(Duration.zero);
      expect(eventsCalls, 1);

      // Hide to tray -> starts unloadEngine() which stays pending on unloadCompleter.
      trayGateway.emitTrayHidden(true);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(trayGateway.unloadCalls, 1);
      expect(detachCalls, 1);
      expect(container.read(headlessTrayUnloadProvider).unloading, isTrue);

      // User reopens window before unloadEngine() resolves.
      trayGateway.emitTrayHidden(false);
      await Future<void>.delayed(Duration.zero);
      expect(container.read(desktopTrayProvider).trayHidden, isFalse);

      // Now unloadEngine() returns true from native.
      unloadCompleter.complete(true);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(container.read(headlessTrayUnloadProvider).unloading, isFalse);
      expect(eventsCalls, greaterThanOrEqualTo(2));
    });
  });

  group('FRB async* event stream unload deadlock and recovery', () {
    test('30s headless unload advances to unloadEngine without deadlocking on async* await-for stream', () {
      fakeAsync((async) {
        final order = <String>[];
        final trayGateway = _FakeTrayGateway(
          canUnloadResult: true,
          unloadResult: true,
          onUnload: () => order.add('unloadEngine'),
        );
        final liveSession = _FrbLikeCoreSession(
          onDetachView: (_) => order.add('detachView'),
          onEventsCancel: (_) => order.add('eventsCancel'),
        );
        final store = _RecordingPreferencesStore();

        final container = ProviderContainer(
          overrides: [
            coreSessionProvider.overrideWithValue(liveSession),
            desktopTrayGatewayProvider.overrideWithValue(trayGateway),
            preferencesStoreProvider.overrideWithValue(store),
            headlessUnloadEnabledProvider.overrideWithValue(true),
            initialAppLifecycleStateProvider.overrideWithValue(
              AppLifecycleState.resumed,
            ),
            deepSleepDelayProvider.overrideWithValue(
              const Duration(seconds: 10),
            ),
          ],
        );
        addTearDown(() {
          unawaited(liveSession.closeAllControllers());
          container.dispose();
        });

        container.read(appPowerModeProvider);
        container.read(desktopTrayProvider);
        container.read(sessionViewProvider);
        container.read(headlessTrayUnloadProvider);
        async.flushMicrotasks();

        // Hide to tray -> enters DeepSleep at 10s, then unloads at 30s with no incoming events.
        trayGateway.emitTrayHidden(true);
        async.elapse(const Duration(seconds: 10));
        expect(container.read(appPowerModeProvider), AppPowerMode.deepSleep);
        expect(trayGateway.unloadCalls, 0);

        async.elapse(const Duration(seconds: 20));
        async.flushMicrotasks();

        expect(order, equals(['detachView', 'eventsCancel', 'unloadEngine']));
        expect(trayGateway.unloadCalls, 1);
        expect(container.read(headlessTrayUnloadProvider).unloading, isTrue);
      });
    });

    test('rolls back, logs warn, skips unloadEngine on cancel timeout, and swallows late cancel errors', () {
      final uncaughtErrors = <Object>[];
      runZonedGuarded(
        () {
          fakeAsync((async) {
            final order = <String>[];
            final lateCancel = Completer<void>();
            final trayGateway = _FakeTrayGateway(
              canUnloadResult: true,
              unloadResult: true,
              onUnload: () => order.add('unloadEngine'),
            );
            final liveSession = _FrbLikeCoreSession(
              closeBackingOnDetach: false,
              onDetachView: (_) => order.add('detachView'),
              onCancel: (_) => lateCancel.future,
            );
            final store = _RecordingPreferencesStore();

            final container = ProviderContainer(
              overrides: [
                coreSessionProvider.overrideWithValue(liveSession),
                desktopTrayGatewayProvider.overrideWithValue(trayGateway),
                preferencesStoreProvider.overrideWithValue(store),
                headlessUnloadEnabledProvider.overrideWithValue(true),
                initialAppLifecycleStateProvider.overrideWithValue(
                  AppLifecycleState.resumed,
                ),
              ],
            );
            addTearDown(() {
              unawaited(liveSession.closeAllControllers());
              container.dispose();
            });

            container.read(desktopTrayProvider);
            container.read(sessionViewProvider);
            container.read(headlessTrayUnloadProvider);
            async.flushMicrotasks();

            trayGateway.emitTrayHidden(true);
            async.elapse(const Duration(seconds: 30));
            async.flushMicrotasks();

            // detachView ran immediately, while cancel is still stalled.
            expect(order, equals(['detachView']));
            expect(trayGateway.unloadCalls, 0);
            expect(
              container.read(headlessTrayUnloadProvider).unloading,
              isTrue,
            );

            // At 2s timeout, unload is aborted, rolled back, and warned (no unloadEngine call).
            async.elapse(const Duration(seconds: 2));
            async.flushMicrotasks();

            expect(order, equals(['detachView']));
            expect(trayGateway.unloadCalls, 0);
            expect(
              container.read(headlessTrayUnloadProvider).unloading,
              isFalse,
            );
            expect(container.read(headlessTrayUnloadProvider).armed, isTrue);
            expect(liveSession.eventsCalls, 2);

            final warningLogs = talker.history
                .whereType<StructuredTalkerLog>()
                .where((entry) => entry.logLevel == LogLevel.warning)
                .toList();
            expect(
              warningLogs.any(
                (entry) =>
                    entry.message ==
                        'timed out waiting for event stream cancel before headless unload' &&
                    entry.fields?['operation'] ==
                        'suspendEventsForEngineUnload',
              ),
              isTrue,
            );

            // Resubscribed stream delivers events normally.
            liveSession.emitEvent(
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
            async.flushMicrotasks();
            expect(container.read(sessionViewProvider).muted, isTrue);

            // Late error from the timed-out cancel future must not become an uncaught Zone error.
            lateCancel.completeError(StateError('late cancel boom'));
            async.flushMicrotasks();
          });
        },
        (error, _) {
          uncaughtErrors.add(error);
        },
      );
      expect(uncaughtErrors, isEmpty);
    });

    test('aborts hung cancel immediately (0 ms) and recovers events, logging, and _inFlight when window reopens', () {
      final uncaughtErrors = <Object>[];
      runZonedGuarded(
        () {
          fakeAsync((async) {
            final hungCancel = Completer<void>();
            final trayGateway = _FakeTrayGateway(
              canUnloadResult: true,
              unloadResult: true,
            );
            final liveSession = _FrbLikeCoreSession(
              closeBackingOnDetach: false,
              onCancel: (generation) =>
                  generation == 1 ? hungCancel.future : null,
            );
            final store = _RecordingPreferencesStore();

            final container = ProviderContainer(
              overrides: [
                coreSessionProvider.overrideWithValue(liveSession),
                desktopTrayGatewayProvider.overrideWithValue(trayGateway),
                preferencesStoreProvider.overrideWithValue(store),
                headlessUnloadEnabledProvider.overrideWithValue(true),
                initialAppLifecycleStateProvider.overrideWithValue(
                  AppLifecycleState.resumed,
                ),
              ],
            );
            addTearDown(() {
              unawaited(liveSession.closeAllControllers());
              container.dispose();
            });

            container.read(desktopTrayProvider);
            container.read(sessionViewProvider);
            container.read(headlessTrayUnloadProvider);
            async.flushMicrotasks();

            trayGateway.emitTrayHidden(true);
            async.elapse(const Duration(seconds: 30));
            async.flushMicrotasks();
            expect(
              container.read(headlessTrayUnloadProvider).unloading,
              isTrue,
            );
            expect(trayGateway.unloadCalls, 0);

            // Reopen window while cancel() hangs forever: must recover at 0 ms elapsed.
            trayGateway.emitTrayHidden(false);
            async.flushMicrotasks();

            expect(trayGateway.unloadCalls, 0);
            expect(
              container.read(headlessTrayUnloadProvider).unloading,
              isFalse,
            );
            expect(container.read(headlessTrayUnloadProvider).armed, isFalse);
            expect(liveSession.eventsCalls, 2);

            // Resubscribed stream is live immediately.
            liveSession.emitEvent(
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
            async.flushMicrotasks();
            expect(container.read(sessionViewProvider).muted, isTrue);

            // No timeout warning was emitted since abort won at 0 ms.
            expect(
              talker.history.whereType<StructuredTalkerLog>().where(
                (entry) => entry.message == 'timed out waiting for event stream cancel before headless unload',
              ),
              isEmpty,
            );

            // Late error from the aborted cancel future must not leak out of the Zone.
            hungCancel.completeError(StateError('aborted cancel failed later'));
            async.flushMicrotasks();

            // Hiding again unloads cleanly (proves _inFlight was reset).
            liveSession.closeBackingOnDetach = true;
            trayGateway.emitTrayHidden(true);
            async.elapse(const Duration(seconds: 30));
            async.flushMicrotasks();
            expect(trayGateway.unloadCalls, 1);
            expect(
              container.read(headlessTrayUnloadProvider).unloading,
              isTrue,
            );
          });
        },
        (error, _) {
          uncaughtErrors.add(error);
        },
      );
      expect(uncaughtErrors, isEmpty);
    });

    test('reopens frontend log file after immediate abort during hung suspendEventsForEngineUnload', () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'flspeak_headless_interrupt_suspend_',
      );
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      await initLoggingPipeline(
        overrideLogDir: tempDir,
        minimumLevel: LogLevel.info,
        initRust: (_) async {},
      );

      final detachReached = Completer<void>();
      final secondCanUnloadStarted = Completer<void>();
      final allowSecondUnload = Completer<bool>();
      final secondUnloadReached = Completer<void>();
      final mutedReceived = Completer<void>();
      final hungCancel = Completer<void>();
      final trayGateway = _FakeTrayGateway(
        canUnloadResult: true,
        unloadResult: true,
        canUnloadImpl: () {
          if (!secondCanUnloadStarted.isCompleted &&
              detachReached.isCompleted) {
            secondCanUnloadStarted.complete();
            return allowSecondUnload.future;
          }
          return Future<bool>.value(true);
        },
        onUnload: () {
          if (!secondUnloadReached.isCompleted) {
            secondUnloadReached.complete();
          }
        },
      );
      final liveSession = _FrbLikeCoreSession(
        closeBackingOnDetach: false,
        onDetachView: (generation) {
          if (generation == 1 && !detachReached.isCompleted) {
            detachReached.complete();
          }
        },
        onCancel: (generation) => generation == 1 ? hungCancel.future : null,
      );
      final store = _RecordingPreferencesStore();

      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(liveSession),
          desktopTrayGatewayProvider.overrideWithValue(trayGateway),
          preferencesStoreProvider.overrideWithValue(store),
          headlessUnloadEnabledProvider.overrideWithValue(true),
          headlessUnloadDelayProvider.overrideWithValue(Duration.zero),
          initialAppLifecycleStateProvider.overrideWithValue(
            AppLifecycleState.resumed,
          ),
        ],
      );
      addTearDown(() async {
        await liveSession.closeAllControllers();
        container.dispose();
      });

      container.read(desktopTrayProvider);
      container.read(sessionViewProvider);
      container.read(headlessTrayUnloadProvider);
      container.listen<SessionView>(sessionViewProvider, (_, next) {
        if (next.muted && !mutedReceived.isCompleted) {
          mutedReceived.complete();
        }
      });

      expect(liveSession.eventsCalls, 1);

      trayGateway.emitTrayHidden(true);
      await detachReached.future;
      expect(container.read(headlessTrayUnloadProvider).unloading, isTrue);
      expect(trayGateway.unloadCalls, 0);

      // Reopen and immediately re-hide while cancel() stays hung:
      // Attempt 1 aborts without closing stream #1, reopens logging, then Attempt 2 pauses at canUnloadEngine.
      trayGateway.emitTrayHidden(false);
      trayGateway.emitTrayHidden(true);
      await secondCanUnloadStarted.future;

      expect(trayGateway.unloadCalls, 0);
      expect(container.read(headlessTrayUnloadProvider).unloading, isFalse);
      expect(liveSession.eventsCalls, 2);

      liveSession.emitEvent(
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
      await mutedReceived.future;
      expect(container.read(sessionViewProvider).muted, isTrue);

      // Frontend logging observer was reopened and captures new logs.
      logInfo('after-interrupt-suspend-reopened', target: 'app');
      await shutdownLoggingPipeline(shutdownRust: false);
      final files = _frontendLogFiles(tempDir);
      expect(files, isNotEmpty);
      expect(
        files.single.readAsStringSync(),
        contains('after-interrupt-suspend-reopened'),
      );

      // Attempt 2 proceeds cleanly, proving _inFlight was reset.
      liveSession.closeBackingOnDetach = true;
      allowSecondUnload.complete(true);
      await secondUnloadReached.future;
      expect(trayGateway.unloadCalls, 1);
      expect(container.read(headlessTrayUnloadProvider).unloading, isTrue);
    });

    test('re-arms timer after reopen-and-rehide during suspendEventsForEngineUnload', () {
      fakeAsync((async) {
        final trayGateway = _FakeTrayGateway(
          canUnloadResult: true,
          unloadResult: true,
        );
        final liveSession = _FrbLikeCoreSession(closeBackingOnDetach: false);
        final store = _RecordingPreferencesStore();

        final container = ProviderContainer(
          overrides: [
            coreSessionProvider.overrideWithValue(liveSession),
            desktopTrayGatewayProvider.overrideWithValue(trayGateway),
            preferencesStoreProvider.overrideWithValue(store),
            headlessUnloadEnabledProvider.overrideWithValue(true),
            initialAppLifecycleStateProvider.overrideWithValue(
              AppLifecycleState.resumed,
            ),
          ],
        );
        addTearDown(() {
          unawaited(liveSession.closeAllControllers());
          container.dispose();
        });

        container.read(desktopTrayProvider);
        container.read(sessionViewProvider);
        container.read(headlessTrayUnloadProvider);
        async.flushMicrotasks();

        trayGateway.emitTrayHidden(true);
        async.elapse(const Duration(seconds: 30));
        async.flushMicrotasks();
        expect(container.read(headlessTrayUnloadProvider).unloading, isTrue);
        expect(trayGateway.unloadCalls, 0);

        // User briefly restores and immediately hides again while suspend is still in flight.
        // Aborts at 0 ms without closing the old stream and re-arms a fresh 30s cycle.
        liveSession.closeBackingOnDetach = true;
        trayGateway.emitTrayHidden(false);
        trayGateway.emitTrayHidden(true);
        async.flushMicrotasks();

        expect(trayGateway.unloadCalls, 0);
        expect(container.read(headlessTrayUnloadProvider).unloading, isFalse);
        expect(container.read(headlessTrayUnloadProvider).armed, isTrue);
        expect(liveSession.eventsCalls, 2);

        async.elapse(const Duration(seconds: 30));
        async.flushMicrotasks();
        expect(trayGateway.unloadCalls, 1);
        expect(container.read(headlessTrayUnloadProvider).unloading, isTrue);
      });
    });

    test('rolls back events, logging, unloading, and _inFlight when suspendEventsForEngineUnload throws', () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'flspeak_headless_suspend_throw_',
      );
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      await initLoggingPipeline(
        overrideLogDir: tempDir,
        minimumLevel: LogLevel.info,
        initRust: (_) async {},
      );

      final secondCanUnloadStarted = Completer<void>();
      final allowSecondUnload = Completer<bool>();
      final secondUnloadReached = Completer<void>();
      final mutedReceived = Completer<void>();
      var canUnloadCalls = 0;
      final trayGateway = _FakeTrayGateway(
        canUnloadResult: true,
        unloadResult: true,
        canUnloadImpl: () {
          canUnloadCalls++;
          if (canUnloadCalls == 2) {
            secondCanUnloadStarted.complete();
            return allowSecondUnload.future;
          }
          return Future<bool>.value(true);
        },
        onUnload: () {
          if (!secondUnloadReached.isCompleted) {
            secondUnloadReached.complete();
          }
        },
      );
      final liveSession = _FrbLikeCoreSession(throwOnCancelOnce: true);
      final store = _RecordingPreferencesStore();

      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(liveSession),
          desktopTrayGatewayProvider.overrideWithValue(trayGateway),
          preferencesStoreProvider.overrideWithValue(store),
          headlessUnloadEnabledProvider.overrideWithValue(true),
          headlessUnloadDelayProvider.overrideWithValue(Duration.zero),
          initialAppLifecycleStateProvider.overrideWithValue(
            AppLifecycleState.resumed,
          ),
        ],
      );
      addTearDown(() async {
        await liveSession.closeAllControllers();
        container.dispose();
      });

      container.read(desktopTrayProvider);
      container.read(sessionViewProvider);
      container.read(headlessTrayUnloadProvider);
      container.listen<SessionView>(sessionViewProvider, (_, next) {
        if (next.muted && !mutedReceived.isCompleted) {
          mutedReceived.complete();
        }
      });

      trayGateway.emitTrayHidden(true);
      await secondCanUnloadStarted.future;

      expect(trayGateway.unloadCalls, 0);
      expect(container.read(headlessTrayUnloadProvider).unloading, isFalse);
      expect(liveSession.eventsCalls, 2);

      // Resumed event stream receives subsequent events.
      liveSession.emitEvent(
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
      await mutedReceived.future;
      expect(container.read(sessionViewProvider).muted, isTrue);

      // Frontend logging observer was reopened and captured both the suspend failure and new logs.
      logInfo('after-suspend-throw-reopened', target: 'app');
      await shutdownLoggingPipeline(shutdownRust: false);
      final files = _frontendLogFiles(tempDir);
      expect(files, isNotEmpty);
      final logContent = files.single.readAsStringSync();
      expect(
        logContent,
        contains(
          'failed to suspend event stream before headless engine unload',
        ),
      );
      expect(logContent, contains('after-suspend-throw-reopened'));

      // Allowing attempt 2 succeeds, proving _inFlight was reset in finally.
      allowSecondUnload.complete(true);
      await secondUnloadReached.future;
      expect(trayGateway.unloadCalls, 1);
      expect(container.read(headlessTrayUnloadProvider).unloading, isTrue);
    });

    test('rolls back without resubscribing or leaking subscription when detachView throws synchronously', () {
      fakeAsync((async) {
        final trayGateway = _FakeTrayGateway(
          canUnloadResult: true,
          unloadResult: true,
        );
        final liveSession = _FrbLikeCoreSession(throwOnDetachOnce: true);
        final store = _RecordingPreferencesStore();

        final container = ProviderContainer(
          overrides: [
            coreSessionProvider.overrideWithValue(liveSession),
            desktopTrayGatewayProvider.overrideWithValue(trayGateway),
            preferencesStoreProvider.overrideWithValue(store),
            headlessUnloadEnabledProvider.overrideWithValue(true),
            initialAppLifecycleStateProvider.overrideWithValue(
              AppLifecycleState.resumed,
            ),
          ],
        );
        addTearDown(() {
          unawaited(liveSession.closeAllControllers());
          container.dispose();
        });

        container.read(desktopTrayProvider);
        container.read(sessionViewProvider);
        container.read(headlessTrayUnloadProvider);
        async.flushMicrotasks();

        trayGateway.emitTrayHidden(true);
        async.elapse(const Duration(seconds: 30));
        async.flushMicrotasks();

        expect(trayGateway.unloadCalls, 0);
        expect(container.read(headlessTrayUnloadProvider).unloading, isFalse);
        expect(container.read(headlessTrayUnloadProvider).armed, isTrue);
        // Existing subscription stays intact: no resubscribe and no cancel.
        expect(liveSession.eventsCalls, 1);
        expect(liveSession.cancelCalls, 0);

        liveSession.emitEvent(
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
        async.flushMicrotasks();
        expect(container.read(sessionViewProvider).muted, isTrue);

        expect(
          talker.history.whereType<StructuredTalkerLog>().any(
            (entry) =>
                entry.logLevel == LogLevel.error &&
                entry.message ==
                    'failed to suspend event stream before headless engine unload' &&
                entry.fields?['operation'] == 'suspendEventsForEngineUnload',
          ),
          isTrue,
        );

        // Next cycle succeeds cleanly.
        async.elapse(const Duration(seconds: 30));
        async.flushMicrotasks();
        expect(trayGateway.unloadCalls, 1);
        expect(container.read(headlessTrayUnloadProvider).unloading, isTrue);
      });
    });

    test(
      'ignores concurrent onEngineUnloadCancelled while attempt is in flight',
      () {
        fakeAsync((async) {
          final hungCancel = Completer<void>();
          final trayGateway = _FakeTrayGateway(
            canUnloadResult: true,
            unloadResult: true,
          );
          final liveSession = _FrbLikeCoreSession(
            closeBackingOnDetach: false,
            onCancel: (generation) =>
                generation == 1 ? hungCancel.future : Future<void>.value(),
          );
          final store = _RecordingPreferencesStore();

          final container = ProviderContainer(
            overrides: [
              coreSessionProvider.overrideWithValue(liveSession),
              desktopTrayGatewayProvider.overrideWithValue(trayGateway),
              preferencesStoreProvider.overrideWithValue(store),
              headlessUnloadEnabledProvider.overrideWithValue(true),
              initialAppLifecycleStateProvider.overrideWithValue(
                AppLifecycleState.resumed,
              ),
            ],
          );
          addTearDown(() {
            unawaited(liveSession.closeAllControllers());
            container.dispose();
          });

          container.read(desktopTrayProvider);
          container.read(sessionViewProvider);
          container.read(headlessTrayUnloadProvider);
          async.flushMicrotasks();

          trayGateway.emitTrayHidden(true);
          async.elapse(const Duration(seconds: 30));
          async.flushMicrotasks();
          expect(container.read(headlessTrayUnloadProvider).unloading, isTrue);
          expect(liveSession.eventsCalls, 1);

          // Multiple cancellation callbacks during in-flight suspend wake the active attempt
          // once and never trigger a concurrent rollback/resubscription.
          trayGateway.emitEngineUnloadCancelled();
          trayGateway.emitEngineUnloadCancelled();
          async.flushMicrotasks();

          expect(trayGateway.unloadCalls, 0);
          expect(liveSession.eventsCalls, 2);
          expect(container.read(headlessTrayUnloadProvider).unloading, isFalse);
          expect(container.read(headlessTrayUnloadProvider).armed, isTrue);

          // Now verify cancellation arriving while unloadEngine() is in flight waits for
          // the active attempt to exit before running recovery once.
          final unloadCompleter = Completer<bool>();
          final secondGateway = _FakeTrayGateway(
            canUnloadResult: true,
            unloadImpl: () => unloadCompleter.future,
          );
          final secondSession = _FrbLikeCoreSession();
          final secondContainer = ProviderContainer(
            overrides: [
              coreSessionProvider.overrideWithValue(secondSession),
              desktopTrayGatewayProvider.overrideWithValue(secondGateway),
              preferencesStoreProvider.overrideWithValue(store),
              headlessUnloadEnabledProvider.overrideWithValue(true),
              initialAppLifecycleStateProvider.overrideWithValue(
                AppLifecycleState.resumed,
              ),
            ],
          );
          addTearDown(() {
            unawaited(secondSession.closeAllControllers());
            secondContainer.dispose();
          });

          secondContainer.read(desktopTrayProvider);
          secondContainer.read(sessionViewProvider);
          secondContainer.read(headlessTrayUnloadProvider);
          async.flushMicrotasks();

          secondGateway.emitTrayHidden(true);
          async.elapse(const Duration(seconds: 30));
          async.flushMicrotasks();
          expect(secondGateway.unloadCalls, 1);
          expect(secondSession.eventsCalls, 1);

          secondGateway.emitEngineUnloadCancelled();
          async.flushMicrotasks();
          expect(secondSession.eventsCalls, 1);
          expect(
            secondContainer.read(headlessTrayUnloadProvider).unloading,
            isTrue,
          );

          unloadCompleter.complete(true);
          async.flushMicrotasks();
          expect(secondSession.eventsCalls, 2);
          expect(
            secondContainer.read(headlessTrayUnloadProvider).unloading,
            isFalse,
          );
          expect(
            talker.history.whereType<StructuredTalkerLog>().any(
              (entry) =>
                  entry.message ==
                  'recovered from cancelled headless engine unload',
            ),
            isTrue,
          );
        });
      },
    );

    test('rolls back, reopens log file, records error, and allows subsequent unload after resumeEvents throws', () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'flspeak_headless_resume_throw_',
      );
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      await initLoggingPipeline(
        overrideLogDir: tempDir,
        minimumLevel: LogLevel.info,
        initRust: (_) async {},
      );

      final secondCanUnloadStarted = Completer<void>();
      final allowSecondUnload = Completer<bool>();
      final secondUnloadReached = Completer<void>();
      var canUnloadCalls = 0;
      final liveSession = _FrbLikeCoreSession(throwOnEventsOnce: false);
      final trayGateway = _FakeTrayGateway(
        canUnloadResult: true,
        unloadResult: false,
        canUnloadImpl: () {
          canUnloadCalls++;
          if (canUnloadCalls == 2) {
            secondCanUnloadStarted.complete();
            return allowSecondUnload.future;
          }
          return Future<bool>.value(true);
        },
        onUnload: () {
          if (canUnloadCalls == 1) {
            liveSession.throwOnEventsOnce = true;
          } else if (!secondUnloadReached.isCompleted) {
            secondUnloadReached.complete();
          }
        },
      );
      final store = _RecordingPreferencesStore();

      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(liveSession),
          desktopTrayGatewayProvider.overrideWithValue(trayGateway),
          preferencesStoreProvider.overrideWithValue(store),
          headlessUnloadEnabledProvider.overrideWithValue(true),
          headlessUnloadDelayProvider.overrideWithValue(Duration.zero),
          initialAppLifecycleStateProvider.overrideWithValue(
            AppLifecycleState.resumed,
          ),
        ],
      );
      addTearDown(() async {
        await liveSession.closeAllControllers();
        container.dispose();
      });

      container.read(desktopTrayProvider);
      container.read(sessionViewProvider);
      container.read(headlessTrayUnloadProvider);

      trayGateway.emitTrayHidden(true);
      await secondCanUnloadStarted.future;

      expect(trayGateway.unloadCalls, 1);
      expect(container.read(headlessTrayUnloadProvider).unloading, isFalse);

      // Logging observer was reopened and recorded the resume error with the real method name.
      logInfo('after-resume-throw-reopened', target: 'app');
      await shutdownLoggingPipeline(shutdownRust: false);
      final files = _frontendLogFiles(tempDir);
      expect(files, isNotEmpty);
      final logContent = files.single.readAsStringSync();
      expect(
        logContent,
        contains(
          'failed to resume event stream after headless unload rollback',
        ),
      );
      expect(logContent, contains('resumeEventsAfterEngineUnloadRejected'));
      expect(logContent, contains('after-resume-throw-reopened'));

      // Next attempt succeeds once native accepts unload.
      trayGateway.unloadResult = true;
      allowSecondUnload.complete(true);
      await secondUnloadReached.future;

      expect(trayGateway.unloadCalls, 2);
      expect(container.read(headlessTrayUnloadProvider).unloading, isTrue);
    });
  });
}
