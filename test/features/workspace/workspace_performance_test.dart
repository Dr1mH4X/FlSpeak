import 'dart:async';

import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:material_ui/material_ui.dart'
    hide
        ButtonStyle,
        FilledButton,
        IconButton,
        OutlinedButton,
        Switch,
        TextButton;
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flspeak/core/models.dart';
import 'package:flspeak/core/preferences.dart';
import 'package:flspeak/core/providers.dart';
import 'package:flspeak/features/workspace/widgets/channel_pane.dart';
import 'package:flspeak/features/workspace/widgets/chat_pane.dart';
import 'package:flspeak/features/workspace/widgets/message_content.dart';
import 'package:flspeak/features/workspace/widgets/members_pane.dart';
import 'package:flspeak/features/workspace/widgets/stream_viewer_pane.dart';
import 'package:flspeak/features/workspace/workspace_page.dart';
import 'package:flspeak/features/workspace/workspace_shell.dart';
import 'package:flspeak/features/workspace/workspace_state.dart';
import 'package:flspeak/l10n/app_localizations.dart';
import 'package:flspeak/localization.dart';
import 'package:flspeak/theme/app_theme.dart';
import 'package:flspeak/widgets/channel_icon.dart';
import 'package:flspeak/widgets/prism.dart';
import 'package:flspeak/widgets/scaffold/scaffold.dart' as app_scaffold;

class _FakeCore extends Fake implements CoreSession {
  final _events = StreamController<CoreEvent>.broadcast();

  @override
  Stream<CoreEvent> events() => _events.stream;

  @override
  Future<List<ServerProfileView>> listServers() async => const [];

  @override
  Future<List<ServerIconView>> listServerIcons() async => const [];

  @override
  Future<IdentityListView> listIdentities() async =>
      const IdentityListView(activeIdentityId: '', identities: []);

  @override
  Future<AccessView> access() async => const AccessView();

  @override
  Future<Uint8List> fetchAvatar({required String uid}) async => Uint8List(0);

  @override
  Future<String> channelDescription({required int channelId}) async => '';

  Future<void> close() => _events.close();
}

class _PerfSession extends SessionController {
  _PerfSession(this._initial, this._levelStream);

  final SessionView _initial;
  final Stream<VoiceLevels> _levelStream;

  @override
  SessionView build() => _initial;

  @override
  Stream<VoiceLevels> get levels => _levelStream;

  void setView(SessionView next) {
    state = next;
  }
}

SessionView _seedView({
  int channelCount = 60,
  int clientCount = 150,
  int messageCount = 120,
}) {
  final channels = <ChannelView>[
    for (var i = 1; i <= channelCount; i++)
      ChannelView(
        id: i,
        parentId: i <= 5 ? 0 : ((i - 1) % 5) + 1,
        name: 'Channel $i',
        order: i == 1 ? 0 : i - 1,
        iconId: 0,
        description: '',
        passwordProtected: false,
      ),
  ];
  final clients = <ClientView>[
    for (var i = 1; i <= clientCount; i++)
      ClientView(
        id: i,
        channelId: i <= 8 ? 1 : ((i - 1) % channelCount) + 1,
        uid: 'uid-$i',
        nickname: 'User $i',
        away: false,
        awayMessage: '',
        inputMuted: false,
        outputMuted: false,
        clientType: ClientType.standard,
      ),
  ];
  final now = DateTime(2026, 1, 1, 12, 0);
  final messages = <ChatMessage>[
    for (var i = 0; i < messageCount; i++)
      ChatMessage(
        from: 'User ${(i % 10) + 1}',
        fromUid: 'uid-${(i % 10) + 1}',
        fromId: (i % 10) + 1,
        text: 'Message line $i with realistic chat content.',
        at: now.add(Duration(seconds: i)),
        scope: ChatScope.channel,
        targetId: 1,
      ),
  ];
  return SessionView(
    state: const CoreSessionState.connected(clientId: 1, channelId: 1),
    servers: const [
      ServerProfileView(
        id: 's1',
        label: 'Perf Server',
        host: '127.0.0.1',
        port: 9987,
      ),
    ],
    activeServerId: 's1',
    channels: channels,
    clients: clients,
    messages: messages,
    chatScope: ChatScope.channel,
    voiceInputReady: true,
    voiceOutputReady: true,
    connectionEpoch: 1,
    network: const NetworkTelemetry(
      roundTripMs: 24,
      jitterMs: 2,
      recentFailurePercent: 0,
      probesSent: 100,
      probesFailed: 0,
      connectedSeconds: 60,
      lossInPercent: 0,
      lossOutPercent: 0,
      sampledAt: 1000,
    ),
  );
}

void main() {
  testWidgets(
    'workspace isolates high-frequency voice, network, speaking, and chat scroll rebuilds/repaints',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final fakeCore = _FakeCore();
      addTearDown(fakeCore.close);
      final levelController = StreamController<VoiceLevels>.broadcast();
      addTearDown(levelController.close);

      final initialView = _seedView();
      final session = _PerfSession(initialView, levelController.stream);

      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(fakeCore),
          storePathProvider.overrideWithValue('/tmp/perf/prefs.json'),
          preferencesStoreProvider.overrideWithValue(
            PreferencesStore.inMemory(
              preferences: const SessionPreferences(
                nickname: 'Perf',
                locale: 'zh',
              ),
            ),
          ),
          sessionViewProvider.overrideWith(() => session),
        ],
      );
      addTearDown(container.dispose);

      const shellBoundaryKey = Key('perf-shell');

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildAppTheme(Brightness.dark),
            locale: const Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) =>
                PrismRootScope(brightness: Brightness.dark, child: child!),
            home: const RepaintBoundary(
              key: shellBoundaryKey,
              child: WorkspaceShell(
                location: '/workspace',
                child: WorkspacePage(),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 默认关闭液态玻璃。
      expect(
        LiquidGlassScope.of(tester.element(find.byType(WorkspacePage))),
        isFalse,
      );

      final shellBoundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(shellBoundaryKey),
      );
      final channelBoundary = tester
          .renderObjectList<RenderRepaintBoundary>(
            find.ancestor(
              of: find.byType(ChannelPanel),
              matching: find.byType(RepaintBoundary),
            ),
          )
          .first;
      final pageBoundary = tester
          .renderObjectList<RenderRepaintBoundary>(
            find.ancestor(
              of: find.byType(WorkspacePage),
              matching: find.byType(RepaintBoundary),
            ),
          )
          .first;
      final membersBoundary = tester
          .renderObjectList<RenderRepaintBoundary>(
            find.ancestor(
              of: find.byType(MembersPane),
              matching: find.byType(RepaintBoundary),
            ),
          )
          .first;

      Future<({int rebuilds, int paintedBoundaries, int paintedObjects})>
      measure(Future<void> Function() action) async {
        var rebuilds = 0;
        var paintedObjects = 0;
        final boundaries = <RenderObject>{};
        shellBoundary.debugResetMetrics();
        channelBoundary.debugResetMetrics();
        pageBoundary.debugResetMetrics();
        membersBoundary.debugResetMetrics();
        final prevRebuild = debugOnRebuildDirtyWidget;
        final prevPaintFlag = debugProfilePaintsEnabled;
        final prevPaintCb = debugOnProfilePaint;
        debugOnRebuildDirtyWidget = (_, _) => rebuilds++;
        debugProfilePaintsEnabled = true;
        debugOnProfilePaint = (ro) {
          if (ro.isRepaintBoundary && !ro.debugNeedsPaint) return;
          paintedObjects++;
          RenderObject? b = ro;
          while (b != null && !b.isRepaintBoundary) {
            b = b.parent;
          }
          if (b != null) boundaries.add(b);
        };
        try {
          await action();
        } finally {
          debugOnRebuildDirtyWidget = prevRebuild;
          debugProfilePaintsEnabled = prevPaintFlag;
          debugOnProfilePaint = prevPaintCb;
        }
        return (
          rebuilds: rebuilds,
          paintedBoundaries: boundaries.length,
          paintedObjects: paintedObjects,
        );
      }

      int totalPaints(RenderRepaintBoundary boundary) =>
          boundary.debugSymmetricPaintCount +
          boundary.debugAsymmetricPaintCount;

      // 1. 50Hz 语音电平帧只重绘 SignalRibbon 内部边界，Widget 树零重建。
      final voiceStats = await measure(() async {
        levelController.add(const VoiceLevels(mic: 0.8, received: 0.4));
        await tester.pump();
        await tester.pump();
      });
      expect(voiceStats.rebuilds, 0);
      expect(voiceStats.paintedBoundaries, lessThanOrEqualTo(2));
      expect(totalPaints(shellBoundary), 0);
      expect(totalPaints(channelBoundary), 0);
      expect(totalPaints(pageBoundary), 0);
      expect(totalPaints(membersBoundary), 0);

      // 2. 1Hz 网络遥测更新在面板关闭时不触发大面积重建与重绘。
      session.setView(
        initialView.copyWith(
          network: const NetworkTelemetry(
            roundTripMs: 31,
            jitterMs: 3,
            recentFailurePercent: 0,
            probesSent: 110,
            probesFailed: 0,
            connectedSeconds: 61,
            lossInPercent: 0,
            lossOutPercent: 0,
            sampledAt: 1001,
          ),
        ),
      );
      await measure(() => tester.pump());
      expect(totalPaints(shellBoundary), 0);
      expect(totalPaints(channelBoundary), 0);
      expect(totalPaints(pageBoundary), 0);
      expect(totalPaints(membersBoundary), 0);

      // 3. 成员说话状态变化与稳态光环动画不连带祖先面板重建/重绘。
      session.setView(initialView.copyWith(speaking: const {2}));
      await measure(() => tester.pump());
      expect(totalPaints(shellBoundary), 0);
      expect(totalPaints(channelBoundary), 0);
      expect(totalPaints(pageBoundary), 0);

      await tester.pump(const Duration(milliseconds: 16));
      final steadyStats = await measure(
        () => tester.pump(const Duration(milliseconds: 16)),
      );
      expect(steadyStats.rebuilds, 0);
      expect(steadyStats.paintedBoundaries, lessThanOrEqualTo(2));
      expect(totalPaints(shellBoundary), 0);
      expect(totalPaints(channelBoundary), 0);
      expect(totalPaints(pageBoundary), 0);
      expect(totalPaints(membersBoundary), 0);

      // 清理说话状态。
      session.setView(initialView.copyWith(speaking: const {}));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      // 4. 聊天列表按需虚拟化渲染，历史消息回滚不创建每行入场动画控制器。
      final mountedMessages = find.descendant(
        of: find.byType(ChatPane),
        matching: find.textContaining('Message line '),
      );
      expect(mountedMessages.evaluate().length, lessThan(30));

      final chatScroll = find
          .descendant(
            of: find.byType(ChatPane),
            matching: find.byType(Scrollable),
          )
          .first;
      tester.state<ScrollableState>(chatScroll).position.jumpTo(2000);
      await tester.pump();

      expect(
        find.descendant(
          of: find.descendant(
            of: find.byType(ChatPane),
            matching: find.byType(CustomScrollView),
          ),
          matching: find.byType(FadeTransition),
        ),
        findsNothing,
      );
    },
  );

  testWidgets(
    'workspace network and speaking rebuild work scales O(1) with directory and chat size',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      Future<({int network, int speaking})> measureFor(int itemCount) async {
        final fakeCore = _FakeCore();
        final levels = StreamController<VoiceLevels>.broadcast();
        final base = _seedView(
          channelCount: itemCount,
          clientCount: itemCount,
          messageCount: itemCount,
        );
        final session = _PerfSession(base, levels.stream);
        final container = ProviderContainer(
          overrides: [
            coreSessionProvider.overrideWithValue(fakeCore),
            storePathProvider.overrideWithValue('/tmp/perf/prefs.json'),
            preferencesStoreProvider.overrideWithValue(
              PreferencesStore.inMemory(
                preferences: const SessionPreferences(
                  nickname: 'Perf',
                  locale: 'zh',
                ),
              ),
            ),
            sessionViewProvider.overrideWith(() => session),
          ],
        );

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: buildAppTheme(Brightness.dark),
              locale: const Locale('zh'),
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              builder: (context, child) =>
                  PrismRootScope(brightness: Brightness.dark, child: child!),
              home: const WorkspacePage(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        Future<int> countRebuilds(Future<void> Function() action) async {
          var rebuilds = 0;
          final prevRebuild = debugOnRebuildDirtyWidget;
          debugOnRebuildDirtyWidget = (_, _) => rebuilds++;
          try {
            await action();
          } finally {
            debugOnRebuildDirtyWidget = prevRebuild;
          }
          return rebuilds;
        }

        session.setView(
          base.copyWith(
            network: const NetworkTelemetry(
              roundTripMs: 31,
              jitterMs: 3,
              recentFailurePercent: 0,
              probesSent: 110,
              probesFailed: 0,
              connectedSeconds: 61,
              lossInPercent: 0,
              lossOutPercent: 0,
              sampledAt: 1001,
            ),
          ),
        );
        final network = await countRebuilds(() => tester.pump());

        session.setView(base.copyWith(speaking: const {2}));
        final speaking = await countRebuilds(() => tester.pump());

        await tester.pumpWidget(const SizedBox.shrink());
        container.dispose();
        await levels.close();
        await fakeCore.close();
        return (network: network, speaking: speaking);
      }

      final small = await measureFor(20);
      final large = await measureFor(200);

      // Rebuilding on telemetry or presence updates must not grow with the
      // number of channels, clients, or messages (fixed wrapper delta only).
      expect(large.network - small.network, lessThanOrEqualTo(4));
      expect(large.speaking - small.speaking, lessThanOrEqualTo(4));
    },
  );

  test('appLocalizationsProvider, activeChannelIdProvider, and activeDetailsTargetProvider ignore unrelated state changes', () async {
    final fakeCore = _FakeCore();
    addTearDown(fakeCore.close);
    final levels = StreamController<VoiceLevels>.broadcast();
    addTearDown(levels.close);
    final initialView = _seedView(
      channelCount: 5,
      clientCount: 10,
      messageCount: 5,
    );
    final session = _PerfSession(initialView, levels.stream);
    final container = ProviderContainer(
      overrides: [
        coreSessionProvider.overrideWithValue(fakeCore),
        preferencesStoreProvider.overrideWithValue(
          PreferencesStore.inMemory(
            preferences: const SessionPreferences(
              nickname: 'Perf',
              locale: 'zh',
            ),
          ),
        ),
        sessionViewProvider.overrideWith(() => session),
      ],
    );
    addTearDown(container.dispose);

    var l10nChanges = 0;
    var channelIdChanges = 0;
    var detailsTargetChanges = 0;
    container.listen(
      appLocalizationsProvider,
      (_, _) => l10nChanges++,
      fireImmediately: false,
    );
    container.listen(
      activeChannelIdProvider,
      (_, _) => channelIdChanges++,
      fireImmediately: false,
    );
    container.listen(
      activeDetailsTargetProvider,
      (_, _) => detailsTargetChanges++,
      fireImmediately: false,
    );

    // Unrelated preference updates must NOT recompute appLocalizationsProvider.
    final prefs = container.read(preferencesProvider.notifier);
    prefs.setTheme(AppThemePreference.dark);
    prefs.setNoiseSuppression(false);
    prefs.setStreamViewerHeight(280);
    await container.pump();
    expect(l10nChanges, 0);

    // Locale change triggers exactly 1 localization update.
    prefs.setLocale('en');
    await container.pump();
    expect(l10nChanges, 1);

    // High-frequency session telemetry/speaking/message updates must NOT recompute channel/details targets.
    session.setView(
      initialView.copyWith(
        speaking: const {2, 3},
        network: const NetworkTelemetry(
          roundTripMs: 42,
          jitterMs: 5,
          recentFailurePercent: 0,
          probesSent: 200,
          probesFailed: 0,
          connectedSeconds: 90,
          lossInPercent: 0,
          lossOutPercent: 0,
          sampledAt: 2000,
        ),
        messages: [
          ...initialView.messages,
          ChatMessage(
            from: 'User 2',
            fromUid: 'uid-2',
            fromId: 2,
            text: 'hello',
            at: DateTime(2026, 1, 1, 13, 0),
            scope: ChatScope.channel,
            targetId: 1,
          ),
        ],
      ),
    );
    await container.pump();
    expect(channelIdChanges, 0);
    expect(detailsTargetChanges, 0);
  });

  testWidgets(
    'StreamViewerSection ignores unrelated sessionView updates and compact WorkspacePage skips desktop mainPane/tabs',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final fakeCore = _FakeCore();
      addTearDown(fakeCore.close);
      final levels = StreamController<VoiceLevels>.broadcast();
      addTearDown(levels.close);

      final initialView =
          _seedView(channelCount: 5, clientCount: 8, messageCount: 10).copyWith(
            streams: const [
              StreamView(
                id: 'stream-1',
                clientId: 2,
                name: 'Demo Stream',
                hasAudio: true,
              ),
            ],
          );
      final session = _PerfSession(initialView, levels.stream);
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(fakeCore),
          storePathProvider.overrideWithValue('/tmp/perf/prefs.json'),
          preferencesStoreProvider.overrideWithValue(
            PreferencesStore.inMemory(
              preferences: const SessionPreferences(
                nickname: 'Perf',
                locale: 'zh',
              ),
            ),
          ),
          sessionViewProvider.overrideWith(() => session),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildAppTheme(Brightness.dark),
            locale: const Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) =>
                PrismRootScope(brightness: Brightness.dark, child: child!),
            home: const WorkspacePage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Compact mobile layout never mounts desktop MembersPane.
      expect(find.byType(MembersPane), findsNothing);
      expect(find.byType(StreamViewerSection), findsOneWidget);

      var workspacePageRebuilds = 0;
      var streamViewerRebuilds = 0;
      final prevRebuild = debugOnRebuildDirtyWidget;
      debugOnRebuildDirtyWidget = (element, _) {
        if (element.widget is WorkspacePage) workspacePageRebuilds++;
        if (element.widget is StreamViewerSection) streamViewerRebuilds++;
      };
      try {
        // Switching desktop-only main tab must NOT rebuild compact WorkspacePage.
        container
            .read(workspaceMainTabProvider.notifier)
            .select(WorkspaceMainTab.details);
        await tester.pump();
        expect(workspacePageRebuilds, 0);

        // Unrelated network/speaking/chat changes must NOT rebuild StreamViewerSection.
        session.setView(
          initialView.copyWith(
            speaking: const {3},
            network: const NetworkTelemetry(
              roundTripMs: 55,
              jitterMs: 4,
              recentFailurePercent: 0,
              probesSent: 300,
              probesFailed: 0,
              connectedSeconds: 120,
              lossInPercent: 0,
              lossOutPercent: 0,
              sampledAt: 3000,
            ),
          ),
        );
        await tester.pump();
        expect(streamViewerRebuilds, 0);
      } finally {
        debugOnRebuildDirtyWidget = prevRebuild;
      }
    },
  );

  testWidgets(
    'large channel tree (240 channels, 300 clients) virtualizes rows and isolates collapse and single-channel unread rebuilds',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final fakeCore = _FakeCore();
      addTearDown(fakeCore.close);
      final levels = StreamController<VoiceLevels>.broadcast();
      addTearDown(levels.close);

      final base = _seedView(
        channelCount: 240,
        clientCount: 300,
        messageCount: 10,
      );
      final session = _PerfSession(base, levels.stream);
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(fakeCore),
          storePathProvider.overrideWithValue('/tmp/perf/prefs.json'),
          preferencesStoreProvider.overrideWithValue(
            PreferencesStore.inMemory(
              preferences: const SessionPreferences(
                nickname: 'Perf',
                locale: 'zh',
              ),
            ),
          ),
          sessionViewProvider.overrideWith(() => session),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildAppTheme(Brightness.dark),
            locale: const Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) =>
                PrismRootScope(brightness: Brightness.dark, child: child!),
            home: const Scaffold(
              body: SizedBox(width: 288, height: 800, child: ChannelPanel()),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final mountedChannels = find.descendant(
        of: find.byType(PrismListView),
        matching: find.textContaining('Channel '),
      );
      expect(mountedChannels.evaluate().length, lessThan(30));

      Future<int> countIconRebuilds(Future<void> Function() action) async {
        var iconRebuilds = 0;
        final prev = debugOnRebuildDirtyWidget;
        debugOnRebuildDirtyWidget = (element, _) {
          if (element.widget is ChannelIcon) {
            iconRebuilds++;
          }
        };
        try {
          await action();
        } finally {
          debugOnRebuildDirtyWidget = prev;
        }
        return iconRebuilds;
      }

      // Single-channel unread update on a visible channel rebuilds only that row.
      session.setView(base.copyWith(unreadChannelCounts: const {1: 5}));
      final singleUnreadIconRebuilds = await countIconRebuilds(
        () => tester.pump(),
      );
      expect(singleUnreadIconRebuilds, lessThanOrEqualTo(2));

      // Collapsing a parent channel stays viewport-bounded.
      container
          .read(preferencesProvider.notifier)
          .toggleCollapsedChannel('s1', 1);
      await tester.pumpAndSettle();
      expect(mountedChannels.evaluate().length, lessThan(30));
    },
  );

  testWidgets(
    'long chat (500 messages) isolates scroll pill, search step, autocomplete nav rebuilds, and head-prepend anchor',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final now = DateTime(2026, 1, 1, 12, 0);
      List<ChatMessage> makeMessages(int start, int count) => [
        for (var i = start; i < start + count; i++)
          ChatMessage(
            from: 'User ${(i % 5) + 1}',
            fromUid: 'uid-${(i % 5) + 1}',
            fromId: (i % 5) + 1,
            text: (i == 494 || i == 495)
                ? 'Needle match line $i'
                : 'Message line $i with steady body.',
            at: now.add(Duration(seconds: i)),
            scope: ChatScope.channel,
            targetId: 1,
            historyCursor: i + 1,
          ),
      ];

      final recipients = [
        for (var i = 1; i <= 20; i++)
          ClientView(
            id: i,
            channelId: i <= 5 ? 1 : 2,
            uid: 'uid-$i',
            nickname: i == 1 ? 'Alice' : (i == 2 ? 'Alan' : 'Member $i'),
          ),
      ];

      final initial = makeMessages(50, 500);
      var searchOpen = false;
      var searchQuery = '';
      var matches = (current: 0, total: 0);
      var step = (seq: 0, previous: false);
      late StateSetter updateSearch;
      final zh = lookupAppLocalizations(const Locale('zh'));

      Widget buildPane(List<ChatMessage> msgs) => MaterialApp(
        theme: buildAppTheme(Brightness.dark),
        locale: const Locale('zh'),
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) =>
            PrismRootScope(brightness: Brightness.dark, child: child!),
        home: StatefulBuilder(
          builder: (context, setState) {
            updateSearch = setState;
            return app_scaffold.Scaffold(
              showBackButton: false,
              floatingHeader: false,
              toolbarHeight: Sizes.header,
              title: 'Perf Channel',
              searchState: app_scaffold.AppBarSearchState(
                semanticLabel: zh.chatSearchMessages,
                textFieldKey: const ValueKey('chat-search-field'),
                onOpen: () => updateSearch(() => searchOpen = true),
                onClose: () => updateSearch(() {
                  searchOpen = false;
                  searchQuery = '';
                  matches = (current: 0, total: 0);
                }),
                onSearch: (q) => updateSearch(() {
                  searchOpen = true;
                  searchQuery = q;
                }),
                trailing: searchQuery.trim().isEmpty
                    ? null
                    : Text(
                        zh.chatSearchMatchCount(
                          matches.total == 0 ? 0 : matches.current,
                          matches.total,
                        ),
                        key: const ValueKey('chat-search-match-count'),
                      ),
              ),
              searchActions: [
                app_scaffold.barActionData(
                  glyph: AppGlyphs.chevronUp,
                  semanticLabel: zh.chatSearchPrevious,
                  onPressed: matches.total == 0
                      ? null
                      : () => updateSearch(() {
                          step = (seq: step.seq + 1, previous: true);
                        }),
                ),
                app_scaffold.barActionData(
                  glyph: Glyphs.chevronDown,
                  semanticLabel: zh.chatSearchNext,
                  onPressed: matches.total == 0
                      ? null
                      : () => updateSearch(() {
                          step = (seq: step.seq + 1, previous: false);
                        }),
                ),
              ],
              body: Builder(
                builder: (context) => Padding(
                  padding: EdgeInsets.only(top: context.appBarInset),
                  child: ChatPane(
                    channelId: 1,
                    channelName: 'Perf Channel',
                    messages: msgs,
                    scope: ChatScope.channel,
                    canSendChannel: true,
                    busy: false,
                    hasMoreHistory: true,
                    searchOpen: searchOpen,
                    searchQuery: searchQuery,
                    searchStep: step,
                    onSearchMatchStateChanged: (next) {
                      if (matches != next) {
                        updateSearch(() => matches = next);
                      }
                    },
                    recipients: recipients,
                    recipientUid: null,
                    onRecipientChanged: (_) {},
                    onScopeChanged: (_) {},
                    onSend: (_) async => true,
                  ),
                ),
              ),
            );
          },
        ),
      );

      Future<int> countMessageRebuilds(Future<void> Function() action) async {
        var rebuilds = 0;
        final prev = debugOnRebuildDirtyWidget;
        debugOnRebuildDirtyWidget = (element, _) {
          if (element.widget is MessageContent) {
            rebuilds++;
          }
        };
        try {
          await action();
        } finally {
          debugOnRebuildDirtyWidget = prev;
        }
        return rebuilds;
      }

      await tester.pumpWidget(buildPane(initial));
      await tester.pumpAndSettle();
      expect(find.byType(MessageContent).evaluate().length, lessThan(25));

      // Scroll up to show pill, then append 1 incoming message -> 0 MessageContent rebuilds.
      final scrollable = tester.state<ScrollableState>(
        find.descendant(
          of: find.byType(CustomScrollView),
          matching: find.byType(Scrollable),
        ),
      );
      await tester.drag(find.byType(CustomScrollView), const Offset(0, 600));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('chat-scroll-pill')), findsOneWidget);

      final appended = [
        ...initial,
        ChatMessage(
          from: 'Alice',
          fromUid: 'uid-1',
          fromId: 1,
          text: 'Incoming while scrolled up',
          at: now.add(const Duration(seconds: 999)),
          scope: ChatScope.channel,
          targetId: 1,
          historyCursor: 999,
        ),
      ];
      final unreadRebuilds = await countMessageRebuilds(() async {
        await tester.pumpWidget(buildPane(appended));
        await tester.pump();
      });
      expect(unreadRebuilds, 0);
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('chat-scroll-pill-label')))
            .data,
        contains('1'),
      );

      // Open search, query adjacent visible matches, and step Next -> <= 2 MessageContent rebuilds.
      final modifier =
          defaultTargetPlatform == TargetPlatform.macOS ||
              defaultTargetPlatform == TargetPlatform.iOS
          ? LogicalKeyboardKey.metaLeft
          : LogicalKeyboardKey.controlLeft;
      await tester.tap(
        find.byType(SearchField).evaluate().isEmpty
            ? find.byType(EditableText).first
            : find.byType(SearchField),
      );
      await tester.sendKeyDownEvent(modifier);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tester.sendKeyUpEvent(modifier);
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(SearchField), 'Needle');
      await tester.pumpAndSettle();
      final matchCount = tester.widget<Text>(
        find.byKey(const ValueKey('chat-search-match-count')),
      );
      expect(matchCount.data, allOf(contains('1'), contains('2')));
      final firstMatchText = matchCount.data;

      final stepRebuilds = await countMessageRebuilds(() async {
        await tester.tap(find.bySemanticsLabel(zh.chatSearchNext));
        await tester.pump();
      });
      await tester.pump();
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('chat-search-match-count')))
            .data,
        isNot(firstMatchText),
      );
      expect(stepRebuilds, lessThanOrEqualTo(2));

      // Close search, open @ mention autocomplete, ArrowDown -> 0 MessageContent rebuilds.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      await tester.tap(find.byType(EditableText).first);
      await tester.enterText(find.byType(EditableText).first, '@a');
      await tester.pumpAndSettle();
      expect(find.text('@Alice'), findsOneWidget);

      final navRebuilds = await countMessageRebuilds(() async {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump();
      });
      expect(navRebuilds, 0);

      // Head-prepend of 50 older messages stays anchored and viewport-bounded.
      scrollable.position.jumpTo(120);
      await tester.pumpAndSettle();
      final prepended = [...makeMessages(0, 50), ...appended];
      await tester.pumpWidget(buildPane(prepended));
      await tester.pumpAndSettle();
      expect(scrollable.position.pixels, greaterThan(400));
      expect(scrollable.position.extentAfter, greaterThan(400));
      expect(find.byType(MessageContent).evaluate().length, lessThan(25));
    },
  );
}
