import 'dart:async';

import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:material_ui/material_ui.dart'
    hide
        ButtonStyle,
        FilledButton,
        IconButton,
        OutlinedButton,
        Switch,
        TextButton,
        TextField;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flspeak/core/models.dart';
import 'package:flspeak/core/providers.dart';
import 'package:flspeak/features/workspace/widgets/chat_pane.dart';
import 'package:flspeak/features/workspace/widgets/member_details_pane.dart';
import 'package:flspeak/features/workspace/widgets/member_status_flags.dart';
import 'package:flspeak/l10n/app_localizations.dart';
import 'package:flspeak/localization.dart';
import 'package:flspeak/theme/app_theme.dart';
import 'package:flspeak/widgets/prism.dart';

final _zh = lookupAppLocalizations(const Locale('zh'));

class _EventsCore extends Fake implements CoreSession {
  // ignore: close_sinks
  final eventsController = StreamController<CoreEvent>.broadcast(sync: true);

  @override
  Stream<CoreEvent> events() => eventsController.stream;

  @override
  Future<List<ServerProfileView>> listServers() async => const [];

  @override
  Future<List<ServerIconView>> listServerIcons() async => const [];

  @override
  Future<IdentityListView> listIdentities() async =>
      const IdentityListView(activeIdentityId: '', identities: []);
}

class _TypingChatHarness extends StatefulWidget {
  const _TypingChatHarness({
    required this.now,
    required this.onComposing,
    required this.onClosed,
    this.initialDraft,
    super.key,
  });

  final DateTime Function() now;
  final ValueChanged<int> onComposing;
  final ValueChanged<int> onClosed;
  final TextEditingValue? initialDraft;

  @override
  State<_TypingChatHarness> createState() => _TypingChatHarnessState();
}

class _TypingChatHarnessState extends State<_TypingChatHarness> {
  ChatScope scope = ChatScope.direct;
  String channelName = 'Lobby';
  String? recipientUid = 'shared-uid';
  int? recipientId = 2;
  List<TypingPeerView> typingPeers = const [];
  bool mountedPane = true;

  void updateState(VoidCallback fn) => setState(fn);

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      theme: buildAppTheme(Brightness.light),
      locale: const Locale('zh'),
      localizationsDelegates: appLocalizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      builder: (context, child) =>
          PrismRootScope(brightness: Brightness.light, child: child!),
      home: Scaffold(
        body: mountedPane
            ? ChatPane(
                channelId: 5,
                channelName: channelName,
                messages: const [],
                scope: scope,
                canSendChannel: true,
                busy: false,
                selfClientId: 1,
                selfChannelId: 5,
                recipients: const [
                  ClientView(
                    id: 2,
                    nickname: 'Alice-Desktop',
                    uid: 'shared-uid',
                    channelId: 5,
                  ),
                  ClientView(
                    id: 3,
                    nickname: 'Alice-Phone',
                    uid: 'shared-uid',
                    channelId: 5,
                  ),
                ],
                recipientUid: recipientUid,
                recipientId: recipientId,
                typingPeers: typingPeers,
                initialDraft: widget.initialDraft,
                onScopeChanged: (next) => setState(() => scope = next),
                onRecipientChanged: (uid) => setState(() => recipientUid = uid),
                onSend: (_) async => true,
                onTypingComposing: widget.onComposing,
                onDirectChatClosed: widget.onClosed,
                now: widget.now,
              )
            : const SizedBox.shrink(),
      ),
    );
  }
}

void main() {
  test('CoreEvent_Channels updates channels without bumping accessRevision and invalidates targeted descriptions', () async {
    final core = _EventsCore();
    final container = ProviderContainer(
      overrides: [coreSessionProvider.overrideWithValue(core)],
    );
    addTearDown(() async {
      container.dispose();
      await core.eventsController.close();
    });

    final initial = container.read(sessionViewProvider);
    expect(initial.accessRevision, 0);

    core.eventsController.add(
      const CoreEvent.channels(
        channels: [
          ChannelView(id: 5, parentId: 0, name: 'Renamed', description: ''),
        ],
      ),
    );
    final afterChannels = container.read(sessionViewProvider);
    expect(afterChannels.channels.single.name, 'Renamed');
    expect(afterChannels.accessRevision, 0);

    core.eventsController.add(
      const CoreEvent.channelDescriptionsInvalidated(channelIds: [5, 8]),
    );
    final afterInvalidation = container.read(sessionViewProvider);
    expect(afterInvalidation.channelDescriptionRevisions[5], 1);
    expect(afterInvalidation.channelDescriptionRevisions[8], 1);
    expect(afterInvalidation.channelDescriptionRevisions[9], isNull);
  });

  testWidgets(
    'Priority Speaker badge renders in MemberStatusFlags and MemberDetailsPane',
    (tester) async {
      const priorityPeer = ClientView(
        id: 2,
        nickname: 'Lead',
        uid: 'uid-lead',
        channelId: 5,
        isPrioritySpeaker: true,
      );
      final core = _EventsCore();
      final container = ProviderContainer(
        overrides: [coreSessionProvider.overrideWithValue(core)],
      );
      addTearDown(() async {
        container.dispose();
        await core.eventsController.close();
      });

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
            home: const Scaffold(
              body: Column(
                children: [
                  MemberStatusFlags(client: priorityPeer, sharingScreen: false),
                  Expanded(child: MemberDetailsPane(client: priorityPeer)),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(
        find.descendant(
          of: find.byType(MemberStatusFlags),
          matching: find.bySemanticsLabel(_zh.memberStatusPrioritySpeaker),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byType(MemberDetailsPane),
          matching: find.text(_zh.memberStatusPrioritySpeaker),
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'ChatPane preserves draft across channel rename and enforces DM typing throttle, clone isolation, and 6s close gate',
    (tester) async {
      var now = DateTime(2026, 1, 1, 12, 0, 0);
      final composing = <int>[];
      final closed = <int>[];
      final key = GlobalKey<_TypingChatHarnessState>();

      await tester.pumpWidget(
        _TypingChatHarness(
          key: key,
          now: () => now,
          onComposing: composing.add,
          onClosed: closed.add,
          initialDraft: const TextEditingValue(text: 'restored draft'),
        ),
      );
      await tester.pumpAndSettle();

      // Draft restore does NOT emit clientchatcomposing.
      expect(composing, isEmpty);

      // Multi-clone typing isolation: clid=3 typing must NOT display under clid=2 chat.
      key.currentState!.updateState(() {
        key.currentState!.typingPeers = const [
          TypingPeerView(clientId: 3, uid: 'shared-uid'),
        ];
      });
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('typing-Alice-Desktop')), findsNothing);

      key.currentState!.updateState(() {
        key.currentState!.typingPeers = const [
          TypingPeerView(clientId: 2, uid: 'shared-uid'),
        ];
      });
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('typing-Alice-Desktop')),
        findsOneWidget,
      );

      // Real user typing emits composing with 4s throttle.
      final field = find.byType(TextField).last;
      await tester.enterText(field, 'h');
      await tester.pump();
      expect(composing, [2]);

      now = now.add(const Duration(seconds: 2));
      await tester.enterText(field, 'hi');
      await tester.pump();
      expect(composing, [2]);

      now = now.add(const Duration(seconds: 3));
      await tester.enterText(field, 'hi!');
      await tester.pump();
      expect(composing, [2, 2]);

      // Clearing text to empty must NOT emit clientchatcomposing or clientchatclosed.
      await tester.enterText(field, '');
      await tester.pump();
      expect(composing, [2, 2]);
      expect(closed, isEmpty);

      // Switching away within 6s of last composing emits clientchatclosed.
      now = now.add(const Duration(seconds: 2));
      key.currentState!.updateState(() {
        key.currentState!.scope = ChatScope.channel;
      });
      await tester.pumpAndSettle();
      expect(closed, [2]);

      // Channel rename preserves channel draft keyed by channelId.
      await tester.enterText(find.byType(TextField).last, 'unsent channel msg');
      await tester.pump();
      key.currentState!.updateState(() {
        key.currentState!.channelName = 'Lobby Renamed';
      });
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(find.byType(TextField).last).controller!.text,
        'unsent channel msg',
      );

      // Switch to DM without typing (passive view), then switch away: NO clientchatclosed.
      key.currentState!.updateState(() {
        key.currentState!.scope = ChatScope.direct;
      });
      await tester.pumpAndSettle();
      key.currentState!.updateState(() {
        key.currentState!.recipientId = 3;
      });
      await tester.pumpAndSettle();
      expect(closed, [2]);

      // Type in DM for clid=3, then unmount (compact mobile back) within 6s: emits clientchatclosed(3).
      now = now.add(const Duration(seconds: 1));
      await tester.enterText(find.byType(TextField).last, 'ping');
      await tester.pump();
      expect(composing, [2, 2, 3]);
      now = now.add(const Duration(seconds: 2));
      key.currentState!.updateState(() {
        key.currentState!.mountedPane = false;
      });
      await tester.pumpAndSettle();
      expect(closed, [2, 3]);
    },
  );
}
