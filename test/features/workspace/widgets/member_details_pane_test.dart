import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart'
    hide
        ButtonStyle,
        FilledButton,
        IconButton,
        OutlinedButton,
        Switch,
        TextButton;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flspeak/core/models.dart';
import 'package:flspeak/core/notices.dart';
import 'package:flspeak/core/providers.dart';
import 'package:flspeak/core/web_panel.dart';
import 'package:flspeak/features/workspace/widgets/channel_pane.dart';
import 'package:flspeak/features/workspace/widgets/member_details_pane.dart';
import 'package:flspeak/features/workspace/widgets/channel_details_pane.dart';
import 'package:flspeak/features/workspace/widgets/members_pane.dart';
import 'package:flspeak/features/workspace/workspace_page.dart';
import 'package:flspeak/l10n/app_localizations.dart';
import 'package:flspeak/localization.dart';
import 'package:flspeak/theme/app_theme.dart';
import 'package:flspeak/widgets/ai_aura.dart';
import 'package:flspeak/widgets/glyph_segmented_control.dart';
import 'package:flspeak/widgets/prism.dart' hide Divider;

final _zh = lookupAppLocalizations(const Locale('zh'));

const _peer = ClientView(
  id: 2,
  nickname: 'Peer',
  uid: 'peer-uid',
  channelId: 1,
  inputMuted: true,
  outputMuted: true,
  away: true,
  awayMessage: 'Lunch',
);

class _Controller extends SessionController {
  @override
  SessionView build() => const SessionView(
    state: CoreSessionState.connected(clientId: 1, channelId: 1),
    activeServerId: 'server-1',
    clients: [_peer],
    channels: [
      ChannelView(id: 1, parentId: 0, name: 'Home', description: 'Home Topic'),
      ChannelView(id: 2, parentId: 0, name: 'Lobby', description: ''),
    ],
  );

  void updateClients(List<ClientView> clients) {
    state = state.copyWith(clients: clients);
  }

  void updateMemberAudio(Map<String, CoreMemberAudioOverride> overrides) {
    state = state.copyWith(memberAudioByUid: overrides);
  }

  void updateSpeaking(Set<int> speaking) {
    state = state.copyWith(speaking: speaking);
  }

  void reconnect() {
    state = state.copyWith(connectionEpoch: state.connectionEpoch + 1);
  }
}

class _FakeCore extends Fake implements CoreSession {
  @override
  Future<void> queryPeerIdentity({required int targetClid}) async {}
  @override
  Future<Uint8List> fetchAvatar({required String uid}) async => Uint8List(0);
  @override
  Future<String> channelDescription({required int channelId}) async => '';
}

Future<ProviderContainer> _mountWorkspace(
  WidgetTester tester, {
  Widget? sidePanel,
}) async {
  final container = ProviderContainer(
    overrides: [
      coreSessionProvider.overrideWithValue(_FakeCore()),
      sessionViewProvider.overrideWith(_Controller.new),
      sessionAccessProvider.overrideWith((ref) async => const AccessView()),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildAppTheme(Brightness.light),
        locale: const Locale('zh'),
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) =>
            PrismRootScope(brightness: Brightness.light, child: child!),
        home: Scaffold(
          body: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ?sidePanel,
              const Expanded(child: WorkspacePage()),
            ],
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

void main() {
  for (final channelTree in [true, false]) {
    testWidgets(
      '${channelTree ? 'channel tree' : 'members pane'} member highlights on hover and opens details in workspace pane without modal dialog',
      (tester) async {
        await _mountWorkspace(
          tester,
          sidePanel: SizedBox(
            width: 320,
            child: channelTree
                ? const ChannelPanel()
                : Consumer(
                    builder: (context, ref, child) => MembersPane(
                      view: ref.watch(sessionViewProvider),
                      channelId: 1,
                    ),
                  ),
          ),
        );

        final row = find.ancestor(
          of: find.text('Peer'),
          matching: find.byType(PressSurface),
        );
        final card = find.descendant(
          of: row,
          matching: find.byType(CardSurface),
        );
        final hoverColor = tester.widget<CardSurface>(card).hover;
        expect(hoverColor.a, greaterThan(0));
        final paintsHoverSurface = paints
          ..something(
            (method, args) =>
                method == #drawRSuperellipse &&
                args.whereType<Paint>().any((paint) => paint.color.a > 0),
          );
        expect(tester.renderObject(card), isNot(paintsHoverSurface));
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: Offset.zero);
        await mouse.moveTo(tester.getCenter(row));
        await tester.pumpAndSettle();
        expect(tester.renderObject(card), paintsHoverSurface);
        await mouse.removePointer();

        // Primary click on member
        await tester.tap(find.text('Peer'));
        await tester.pumpAndSettle();

        // No modal sheet should pop up
        expect(
          find.byWidgetPredicate(
            (w) => w is Surface && w.shape == formSheetShape,
          ),
          findsNothing,
        );

        // Details pane should be rendered in the main workspace
        expect(find.byType(MemberDetailsPane), findsOneWidget);
        expect(find.text('peer-uid'), findsOneWidget);
        expect(find.text('Home'), findsWidgets);
        expect(find.text(_zh.memberMicMuted), findsOneWidget);
        expect(find.text(_zh.memberSpeakerMuted), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('member-details-away-chip')),
            matching: find.textContaining('Lunch'),
          ),
          findsOneWidget,
        );

        // Clicking a channel should clear member details and switch to channel details
        if (channelTree) {
          // Verify that ONLY the selected member is highlighted and no channel is highlighted
          final homeContainer = tester.widget<AnimatedContainer>(
            find
                .ancestor(
                  of: find.descendant(
                    of: find.byType(ChannelPanel),
                    matching: find.text('Home'),
                  ),
                  matching: find.byType(AnimatedContainer),
                )
                .first,
          );
          expect(
            (homeContainer.decoration as ShapeDecoration).color,
            Colors.transparent,
          );
          expect(
            (homeContainer.decoration as ShapeDecoration).shape,
            AppShape.md,
          );

          await tester.tap(find.text('Lobby'));
          await tester.pumpAndSettle();
          expect(find.byType(MemberDetailsPane), findsNothing);
          expect(find.byType(ChannelDetailsPane), findsOneWidget);

          // Now Lobby channel is highlighted, and Peer is not
          final lobbyContainer = tester.widget<AnimatedContainer>(
            find
                .ancestor(
                  of: find.descendant(
                    of: find.byType(ChannelPanel),
                    matching: find.text('Lobby'),
                  ),
                  matching: find.byType(AnimatedContainer),
                )
                .first,
          );
          expect(
            (lobbyContainer.decoration as ShapeDecoration).color,
            isNot(Colors.transparent),
          );
          expect(
            (lobbyContainer.decoration as ShapeDecoration).shape,
            AppShape.md,
          );
        }
      },
    );
  }

  testWidgets(
    'self details expose the avatar action and other members do not',
    (tester) async {
      final container = await _mountWorkspace(
        tester,
        sidePanel: const SizedBox(width: 320, child: ChannelPanel()),
      );
      (container.read(sessionViewProvider.notifier) as _Controller)
          .updateClients([
            const ClientView(
              id: 1,
              nickname: 'Self',
              uid: 'self-uid',
              channelId: 1,
            ),
            const ClientView(
              id: 2,
              nickname: 'Peer',
              uid: 'peer-uid',
              channelId: 1,
            ),
          ]);
      await tester.pumpAndSettle();

      await tester.tap(find.text('Peer'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('member-details-avatar')), findsNothing);

      await tester.tap(find.text('Self'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('member-details-avatar')),
        findsOneWidget,
      );
      expect(find.byIcon(Icons.photo_camera_rounded), findsNothing);

      await tester.tap(find.byKey(const ValueKey('member-details-avatar')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('avatar-choose')), findsOneWidget);
      expect(find.byKey(const ValueKey('avatar-delete')), findsOneWidget);
    },
  );

  testWidgets(
    'clicking messages tab after selecting member switches to direct chat with that member',
    (tester) async {
      final container = await _mountWorkspace(
        tester,
        sidePanel: const SizedBox(width: 320, child: ChannelPanel()),
      );

      // Tap member Peer
      await tester.tap(find.text('Peer'));
      await tester.pumpAndSettle();

      expect(find.byType(MemberDetailsPane), findsOneWidget);

      // Tap the messages segment.
      final messagesTab = find.descendant(
        of: find.byWidgetPredicate((widget) => widget is GlyphSegmentedControl),
        matching: find.bySemanticsLabel(_zh.chatTabMessages),
      );
      await tester.tap(messagesTab);
      await tester.pumpAndSettle();

      final session = container.read(sessionViewProvider);
      expect(session.chatScope, ChatScope.direct);
      expect(session.directRecipientUid, 'peer-uid');
      expect(session.directRecipientId, 2);
    },
  );

  testWidgets('details follow live member updates and show offline banner', (
    tester,
  ) async {
    final container = await _mountWorkspace(
      tester,
      sidePanel: const SizedBox(width: 320, child: ChannelPanel()),
    );

    await tester.tap(find.text('Peer'));
    await tester.pumpAndSettle();

    final controller =
        container.read(sessionViewProvider.notifier) as _Controller;
    controller.updateClients([
      const ClientView(
        id: 2,
        nickname: 'Renamed',
        uid: 'peer-uid',
        channelId: 1,
      ),
    ]);
    await tester.pumpAndSettle();

    expect(find.text('Renamed'), findsWidgets);
    expect(find.text(_zh.memberMicMuted), findsNothing);

    // Remove client from server
    controller.updateClients([]);
    await tester.pumpAndSettle();

    // Stays on member details pane with offline badge
    expect(find.byType(MemberDetailsPane), findsOneWidget);
    expect(find.text(_zh.memberUnavailable), findsOneWidget);
  });

  for (final client in [
    const ClientView(id: 1, nickname: 'Self', uid: 'self-uid', channelId: 1),
    const ClientView(id: 3, nickname: 'No UID', uid: '', channelId: 1),
  ]) {
    testWidgets('${client.nickname} can open details without a context menu', (
      tester,
    ) async {
      final container = await _mountWorkspace(
        tester,
        sidePanel: const SizedBox(width: 320, child: ChannelPanel()),
      );
      (container.read(sessionViewProvider.notifier) as _Controller)
          .updateClients([client]);
      await tester.pumpAndSettle();

      await tester.tap(find.text(client.nickname));
      await tester.pumpAndSettle();

      expect(
        find.byWidgetPredicate(
          (w) => w is Surface && w.shape == formSheetShape,
        ),
        findsNothing,
      );
      expect(find.byType(MemberDetailsPane), findsOneWidget);
      expect(find.text(client.nickname), findsWidgets);
    });
  }

  testWidgets(
    'channel tree badges bot and FlSpeak clients with semantics and member details shows software and capabilities',
    (tester) async {
      const bot = ClientView(
        id: 10,
        nickname: 'MusicBot',
        uid: 'bot-uid',
        channelId: 1,
        clientType: ClientType.bot,
        appName: 'TsMusicBot',
        appVersion: '2.1.0',
        capabilities: ['chat:slash_commands', 'audio:stereo'],
      );
      const flspeakPeer = ClientView(
        id: 11,
        nickname: 'Alice',
        uid: 'alice-uid',
        channelId: 1,
        clientType: ClientType.flSpeak,
        appName: 'FlSpeak',
        appVersion: '0.1.12',
        capabilities: ['audio:stereo', 'stream:view'],
      );
      final container = await _mountWorkspace(
        tester,
        sidePanel: const SizedBox(width: 320, child: ChannelPanel()),
      );
      (container.read(sessionViewProvider.notifier) as _Controller)
          .updateClients([bot, flspeakPeer]);
      await tester.pumpAndSettle();

      expect(find.byIcon(Icons.smart_toy_rounded), findsOneWidget);
      expect(find.byIcon(Icons.electric_bolt_rounded), findsOneWidget);
      expect(
        find.bySemanticsLabel(RegExp(RegExp.escape(_zh.clientTypeBot))),
        findsOneWidget,
      );
      expect(
        find.bySemanticsLabel(RegExp(RegExp.escape(_zh.clientTypeFlSpeak))),
        findsOneWidget,
      );
      expect(find.byType(Tooltip), findsNothing);

      await tester.tap(find.text('MusicBot'));
      await tester.pumpAndSettle();
      expect(find.text(_zh.memberClientSoftware), findsOneWidget);
      expect(find.text('TsMusicBot v2.1.0'), findsOneWidget);
      expect(find.text('chat:slash_commands'), findsOneWidget);
      expect(find.text('audio:stereo'), findsOneWidget);

      // FlSpeak client does not show extension capabilities
      await tester.tap(find.text('Alice'));
      await tester.pumpAndSettle();
      expect(find.text('FlSpeak v0.1.12'), findsOneWidget);
      expect(find.text('stream:view'), findsNothing);
    },
  );

  testWidgets(
    'light mode MembersPane uses SurfaceCard and MemberDetailsPane divider uses dividerColorOf',
    (tester) async {
      final prismScheme = buildPrismColorScheme(brightness: Brightness.light);
      final expectedCardColor = surfaceColorFor(SurfaceLevel.card, prismScheme);
      final expectedPageColor = surfaceColorFor(SurfaceLevel.page, prismScheme);
      expect(expectedCardColor, isNot(expectedPageColor));

      await _mountWorkspace(
        tester,
        sidePanel: Builder(
          builder: (context) =>
              MembersPane(view: _Controller().build(), channelId: 1),
        ),
      );

      final membersCardBox = tester.widget<DecoratedBox>(
        find
            .descendant(
              of: find.descendant(
                of: find.byType(MembersPane),
                matching: find.byType(SurfaceCard),
              ),
              matching: find.byType(DecoratedBox),
            )
            .first,
      );
      final membersDecoration = membersCardBox.decoration as ShapeDecoration;
      expect(membersDecoration.color, expectedCardColor);
      expect(membersDecoration.shape, AppShape.lg);

      await tester.tap(find.text('Peer'));
      await tester.pumpAndSettle();

      final divider = tester.widget<Divider>(
        find.descendant(
          of: find.byType(MemberDetailsPane),
          matching: find.byType(Divider),
        ),
      );
      final detailsContext = tester.element(find.byType(MemberDetailsPane));
      expect(divider.color, dividerColorOf(detailsContext));
    },
  );

  testWidgets(
    'member details pane shows hardware missing and output-only muted status pills',
    (tester) async {
      final l10n = lookupAppLocalizations(const Locale('zh'));
      final container = await _mountWorkspace(
        tester,
        sidePanel: const SizedBox(width: 320, child: ChannelPanel()),
      );
      (container.read(sessionViewProvider.notifier) as _Controller)
          .updateClients([
            const ClientView(
              id: 2,
              nickname: 'HardwarePeer',
              uid: 'hw-uid',
              channelId: 1,
              hasInputHardware: false,
              hasOutputHardware: false,
              outputOnlyMuted: true,
            ),
          ]);
      await tester.pumpAndSettle();

      await tester.tap(find.text('HardwarePeer'));
      await tester.pumpAndSettle();

      expect(find.byType(MemberDetailsPane), findsOneWidget);
      expect(find.text(l10n.memberNoMicHardware), findsOneWidget);
      expect(find.text(l10n.memberNoSpeakerHardware), findsOneWidget);

      // Output hardware restored with output-only muted switches pill to output-only muted.
      (container.read(sessionViewProvider.notifier) as _Controller)
          .updateClients([
            const ClientView(
              id: 2,
              nickname: 'HardwarePeer',
              uid: 'hw-uid',
              channelId: 1,
              hasInputHardware: true,
              hasOutputHardware: true,
              outputOnlyMuted: true,
              outputMuted: true,
            ),
          ]);
      await tester.pumpAndSettle();
      expect(find.text(l10n.memberNoMicHardware), findsNothing);
      expect(find.text(l10n.memberNoSpeakerHardware), findsNothing);
      expect(find.text(l10n.memberOutputOnlyMuted), findsOneWidget);
    },
  );

  testWidgets(
    'tsclaw client displays sparkle badge in channel tree and details and uses AiSpeakingHalo while speaking',
    (tester) async {
      const tsclaw = ClientView(
        id: 20,
        nickname: 'TSClaw',
        uid: 'tsclaw-uid',
        channelId: 1,
        clientType: ClientType.bot,
        appName: 'TeamSpeakClaw',
        appVersion: '0.3.0',
        capabilities: ['chat:slash_commands'],
        botCommandPrefix: '!claw',
      );
      const regularBot = ClientView(
        id: 21,
        nickname: 'MusicBot',
        uid: 'music-uid',
        channelId: 1,
        clientType: ClientType.bot,
        appName: 'TsMusicBot',
        appVersion: '1.0.0',
      );

      final container = await _mountWorkspace(
        tester,
        sidePanel: const SizedBox(width: 320, child: ChannelPanel()),
      );
      final controller =
          container.read(sessionViewProvider.notifier) as _Controller;
      controller.updateClients([tsclaw, regularBot]);
      await tester.pumpAndSettle();

      // Channel tree renders AiClientBadge for tsclaw and smart_toy for regular bot.
      expect(find.byType(AiClientBadge), findsOneWidget);
      expect(find.byIcon(Icons.smart_toy_rounded), findsOneWidget);
      expect(
        find.bySemanticsLabel(RegExp(RegExp.escape(_zh.clientTypeAiAssistant))),
        findsOneWidget,
      );
      expect(find.byType(AiSpeakingHalo), findsNothing);

      // Opening tsclaw details displays sparkle badge in client software row.
      await tester.tap(find.text('TSClaw'));
      await tester.pumpAndSettle();
      expect(find.byType(MemberDetailsPane), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(MemberDetailsPane),
          matching: find.byType(AiClientBadge),
        ),
        findsOneWidget,
      );
      expect(find.text('TeamSpeakClaw v0.3.0'), findsOneWidget);

      // Speaking activates AiSpeakingHalo for tsclaw (in both channel tree and details),
      // while speaking MusicBot keeps standard green halo.
      controller.updateSpeaking({20, 21});
      await tester.pump(const Duration(milliseconds: 32));
      expect(find.byType(AiSpeakingHalo), findsNWidgets(2));

      controller.updateSpeaking(const {});
      await tester.pumpAndSettle();
      expect(find.byType(AiSpeakingHalo), findsNothing);
    },
  );

  testWidgets(
    'member details UID row copies on tap without trailing copy button',
    (tester) async {
      String? copiedText;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copiedText =
              (call.arguments as Map<dynamic, dynamic>)['text'] as String?;
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );

      final semantics = tester.ensureSemantics();
      try {
        final container = await _mountWorkspace(
          tester,
          sidePanel: const SizedBox(width: 320, child: ChannelPanel()),
        );
        await tester.tap(find.text(_peer.nickname));
        await tester.pumpAndSettle();

        expect(
          find.descendant(
            of: find.byType(MemberDetailsPane),
            matching: find.byIcon(Icons.copy_rounded),
          ),
          findsNothing,
        );

        final uidRow = find.byKey(const ValueKey('member-details-uid'));
        expect(uidRow, findsOneWidget);
        final data = tester.getSemantics(uidRow).getSemanticsData();
        expect(data.label, _zh.memberUid);
        expect(data.value, _peer.uid);
        expect(data.hint, _zh.commonCopy);
        expect(data.flagsCollection.isButton, isTrue);
        expect(data.hasAction(SemanticsAction.tap), isTrue);

        await tester.tap(find.text(_peer.uid));
        await tester.pumpAndSettle();

        expect(copiedText, _peer.uid);
        expect(
          container.read(noticeCenterProvider).single.message,
          _zh.commonCopied,
        );
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets(
    'member details pane shows web panel row for ui:web_panel bot, keeps single divider, and confirms before launch',
    (tester) async {
      const bot = ClientView(
        id: 10,
        nickname: 'MusicBot',
        uid: 'bot-uid',
        channelId: 1,
        clientType: ClientType.bot,
        appName: 'NeteaseTSBot',
        appVersion: '1.4.7',
        capabilities: [kWebPanelCapability],
        webPanel: WebPanelView(
          url: 'https://panel.example.com/tsbot',
          title: 'TSBot Music',
        ),
      );
      final openedUrls = <String>[];
      final container = await _mountWorkspace(
        tester,
        sidePanel: const SizedBox(width: 320, child: ChannelPanel()),
      );
      (container.read(sessionViewProvider.notifier) as _Controller)
          .updateClients([bot]);
      await tester.pumpAndSettle();

      await tester.tap(find.text('MusicBot'));
      await tester.pumpAndSettle();

      expect(
        find.descendant(
          of: find.byType(MemberDetailsPane),
          matching: find.byType(Divider),
        ),
        findsOneWidget,
      );
      final panelRow = find.byKey(const ValueKey('member-details-web-panel'));
      expect(panelRow, findsOneWidget);
      expect(find.text('TSBot Music'), findsOneWidget);

      await tester.tap(panelRow);
      await tester.pumpAndSettle();
      expect(find.text(_zh.webPanelConfirmTitle), findsOneWidget);
      expect(find.text('https://panel.example.com/tsbot'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('web-panel-cancel')));
      await tester.pumpAndSettle();
      expect(openedUrls, isEmpty);
    },
  );

  testWidgets(
    'ServerQuery client displays terminal badge in channel tree and members pane and shows type without local volume in details',
    (tester) async {
      const queryPeer = ClientView(
        id: 30,
        nickname: 'serveradmin',
        uid: 'serveradmin',
        channelId: 1,
        isServerQuery: true,
      );
      final container = await _mountWorkspace(
        tester,
        sidePanel: const SizedBox(
          width: 320,
          child: Column(
            children: [
              Expanded(child: ChannelPanel()),
              Expanded(child: MembersPane(channelId: 1)),
            ],
          ),
        ),
      );
      (container.read(sessionViewProvider.notifier) as _Controller)
          .updateClients([queryPeer]);
      await tester.pumpAndSettle();

      expect(
        find.descendant(
          of: find.byType(ChannelPanel),
          matching: find.byIcon(Icons.terminal_rounded),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byType(ChannelPanel),
          matching: find.bySemanticsLabel(
            RegExp(RegExp.escape(_zh.clientTypeServerQuery)),
          ),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byType(MembersPane),
          matching: find.byIcon(Icons.terminal_rounded),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byType(MembersPane),
          matching: find.text(_zh.clientTypeServerQuery),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byType(MembersPane),
          matching: find.text(_zh.memberListening),
        ),
        findsNothing,
      );

      await tester.tap(
        find.descendant(
          of: find.byType(ChannelPanel),
          matching: find.text('serveradmin'),
        ),
      );
      await tester.pumpAndSettle();

      final softwareRow = find.byKey(
        const ValueKey('member-details-client-software'),
      );
      expect(softwareRow, findsOneWidget);
      expect(
        find.descendant(
          of: softwareRow,
          matching: find.text(_zh.clientTypeServerQuery),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byType(MemberDetailsPane),
          matching: find.text(_zh.memberLocalVolume),
        ),
        findsNothing,
      );
    },
  );

  testWidgets(
    'ServerQuery details pane hides voice hardware, priority speaker, and local mute chips while keeping away chip',
    (tester) async {
      const queryPeer = ClientView(
        id: 31,
        nickname: 'query-probe',
        uid: 'query-probe-uid',
        channelId: 1,
        isServerQuery: true,
        hasInputHardware: false,
        hasOutputHardware: false,
        inputMuted: true,
        outputMuted: true,
        outputOnlyMuted: true,
        isPrioritySpeaker: true,
        away: true,
        awayMessage: 'Bot',
      );
      final container = await _mountWorkspace(
        tester,
        sidePanel: const SizedBox(width: 320, child: ChannelPanel()),
      );
      final controller =
          container.read(sessionViewProvider.notifier) as _Controller;
      controller.updateMemberAudio({
        queryPeer.uid: const CoreMemberAudioOverride(
          uid: 'query-probe-uid',
          volumeOffsetPercent: -50,
          muted: true,
        ),
      });
      controller.updateClients([queryPeer]);
      await tester.pumpAndSettle();

      await tester.tap(
        find.descendant(
          of: find.byType(ChannelPanel),
          matching: find.text('query-probe'),
        ),
      );
      await tester.pumpAndSettle();

      final details = find.byType(MemberDetailsPane);
      expect(
        find.descendant(
          of: details,
          matching: find.byKey(const ValueKey('member-details-away-chip')),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: details,
          matching: find.byKey(
            const ValueKey('member-details-client-software'),
          ),
        ),
        findsOneWidget,
      );
      for (final forbiddenLabel in [
        _zh.memberLocallyMuted,
        _zh.memberStatusPrioritySpeaker,
        _zh.memberNoMicHardware,
        _zh.memberMicMuted,
        _zh.memberNoSpeakerHardware,
        _zh.memberOutputOnlyMuted,
        _zh.memberSpeakerMuted,
        _zh.memberLocalVolume,
      ]) {
        expect(
          find.descendant(of: details, matching: find.text(forbiddenLabel)),
          findsNothing,
        );
      }
    },
  );
}
