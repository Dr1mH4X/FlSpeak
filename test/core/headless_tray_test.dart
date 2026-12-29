import 'dart:async';
import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:fake_async/fake_async.dart';
import 'package:flspeak/app.dart';
import 'package:flspeak/core/app_shutdown.dart';
import 'package:flspeak/core/headless_tray.dart';
import 'package:flspeak/core/hotkeys.dart';
import 'package:flspeak/core/image_host.dart';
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
    this.onUnload,
    this.unloadImpl,
  });

  @override
  bool get isSupported => true;

  bool initialAvailable = true;
  bool canUnloadResult;
  bool unloadResult;
  final void Function()? onCanUnload;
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

class _ResubscribingCoreSession extends Fake implements CoreSession {
  _ResubscribingCoreSession({
    required this.eventsController,
    required this.onEvents,
    required this.onDetach,
    required this.onSaveUiContext,
  });

  final StreamController<CoreEvent> eventsController;
  final void Function() onEvents;
  final void Function() onDetach;
  final void Function(UiTransientContextView context) onSaveUiContext;

  @override
  Stream<CoreEvent> events() {
    onEvents();
    return eventsController.stream;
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
    expect(
      order.indexOf('detachView'),
      lessThan(order.indexOf('unloadEngine')),
    );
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
}
