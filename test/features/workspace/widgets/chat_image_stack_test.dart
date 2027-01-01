import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide Checkbox;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import 'package:flspeak/core/models.dart';
import 'package:flspeak/core/notices.dart';
import 'package:flspeak/core/platform/file_export.dart';
import 'package:flspeak/features/workspace/widgets/chat_image_stack.dart';
import 'package:flspeak/features/workspace/widgets/chat_pane.dart';
import 'package:flspeak/features/workspace/widgets/media_grid.dart';
import 'package:flspeak/features/workspace/widgets/media_viewer.dart';
import 'package:flspeak/l10n/app_localizations.dart';
import 'package:flspeak/localization.dart';
import 'package:flspeak/theme/app_theme.dart';
import 'package:flspeak/widgets/prism.dart' show Checkbox, PrismRootScope;
import 'package:flspeak/widgets/remote_image.dart';

import '../../../support/fake_rust_lib_api.dart';

final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGNIcznzHwAFAAJ2x7r4FgAAAABJRU5ErkJggg==',
);

class _MockImageApi extends FakeRustLibApi {
  final fetchedUrls = <String>[];

  @override
  Future<Uint8List> crateApiSessionFetchImage({
    required String url,
    required bool allowUntrustedNetwork,
    required bool bypassNegativeCache,
  }) async {
    fetchedUrls.add(url);
    return _png;
  }
}

class _FakePathProvider extends PathProviderPlatform {
  _FakePathProvider(this.root);
  final String root;
  @override
  Future<String?> getTemporaryPath() async => root;
}

ChatMessage _msg({
  required String from,
  String fromUid = 'uid-alice',
  required String text,
  required DateTime at,
  ChatScope scope = ChatScope.channel,
  int targetId = 1,
  bool fromSelf = false,
}) => ChatMessage(
  from: from,
  fromUid: fromUid,
  text: text,
  at: at,
  scope: scope,
  targetId: targetId,
  fromSelf: fromSelf,
);

void main() {
  final api = _MockImageApi();
  setUpAll(() => overrideRustLibApi(api));

  group('projectChatDisplayItems', () {
    test('aggregates >= 2 consecutive standalone images from same sender regardless of time gap', () {
      final messages = [
        _msg(
          from: 'Alice',
          text: 'https://example.com/a.png',
          at: DateTime(2026, 1, 1, 9, 0),
        ),
        _msg(
          from: 'Alice',
          text: '![](<https://example.com/b.png>)',
          at: DateTime(2026, 1, 2, 18, 30),
        ),
        _msg(
          from: 'Alice',
          text: '[img]https://example.com/c.webp[/img]',
          at: DateTime(2026, 1, 5, 22, 15),
        ),
      ];

      final projection = projectChatDisplayItems(
        messages,
        expandAll: false,
        expandedStackMessages: const <ChatMessage>{},
      );

      expect(projection.items, hasLength(1));
      final stack = projection.items.single as ImageStackDisplayItem;
      expect(stack.entries.map((e) => e.url).toList(), [
        'https://example.com/a.png',
        'https://example.com/b.png',
        'https://example.com/c.webp',
      ]);
      expect(projection.messageToDisplayIndex, [0, 0, 0]);
      expect(stack.resolveActiveIndex(const <ChatMessage>{}), 2);
    });

    test('breaks runs on text, mixed text+image, TS6 attachment, or different sender', () {
      final messages = [
        _msg(
          from: 'Alice',
          fromUid: 'uid-a',
          text: 'https://example.com/1.png',
          at: DateTime(2026, 1, 1, 10, 0),
        ),
        _msg(
          from: 'Alice',
          fromUid: 'uid-a',
          text: 'caption\nhttps://example.com/mixed.png',
          at: DateTime(2026, 1, 1, 10, 1),
        ),
        _msg(
          from: 'Alice',
          fromUid: 'uid-a',
          text: 'https://example.com/2.png',
          at: DateTime(2026, 1, 1, 10, 2),
        ),
        _msg(
          from: 'Alice',
          fromUid: 'uid-a',
          text: '{"msg_type":"ts.file.myts","file_id":"f1","file_name":"x.png","file_size":10,"body":""}',
          at: DateTime(2026, 1, 1, 10, 3),
        ),
        _msg(
          from: 'Alice',
          fromUid: 'uid-a',
          text: 'https://example.com/3.png',
          at: DateTime(2026, 1, 1, 10, 4),
        ),
        _msg(
          from: 'Bob',
          fromUid: 'uid-b',
          text: 'https://example.com/4.png',
          at: DateTime(2026, 1, 1, 10, 5),
        ),
      ];

      final projection = projectChatDisplayItems(
        messages,
        expandAll: false,
        expandedStackMessages: const <ChatMessage>{},
      );

      expect(projection.items, hasLength(6));
      expect(projection.items.every((i) => i is SingleChatDisplayItem), true);
      expect(projection.messageToDisplayIndex, [0, 1, 2, 3, 4, 5]);
    });

    test('expanded stack emits individual rows with collapse marker only on last entry; expandAll omits collapse marker', () {
      final m1 = _msg(
        from: 'Alice',
        text: 'https://example.com/1.png',
        at: DateTime(2026, 1, 1, 10, 0),
      );
      final m2 = _msg(
        from: 'Alice',
        text: 'https://example.com/2.png',
        at: DateTime(2026, 1, 1, 10, 1),
      );
      final messages = [m1, m2];

      final expanded = projectChatDisplayItems(
        messages,
        expandAll: false,
        expandedStackMessages: {m1},
      );
      expect(expanded.items, hasLength(2));
      expect(
        (expanded.items[0] as SingleChatDisplayItem).collapseStackEntries,
        isNull,
      );
      expect(
        (expanded.items[1] as SingleChatDisplayItem)
            .collapseStackEntries
            ?.length,
        2,
      );

      final selecting = projectChatDisplayItems(
        messages,
        expandAll: true,
        expandedStackMessages: const <ChatMessage>{},
      );
      expect(selecting.items, hasLength(2));
      expect(
        (selecting.items[1] as SingleChatDisplayItem).collapseStackEntries,
        isNull,
      );
    });

    test('matches sender by fromUid even after rename, and falls back to fromSelf + from when UID is empty', () {
      final messages = [
        _msg(
          from: 'OldNick',
          fromUid: 'uid-same',
          text: 'https://example.com/1.png',
          at: DateTime(2026, 1, 1, 10, 0),
        ),
        _msg(
          from: 'NewNick',
          fromUid: 'uid-same',
          text: 'https://example.com/2.png',
          at: DateTime(2026, 1, 1, 10, 1),
        ),
        _msg(
          from: 'Legacy',
          fromUid: '',
          fromSelf: false,
          text: 'https://example.com/3.png',
          at: DateTime(2026, 1, 1, 10, 2),
        ),
        _msg(
          from: 'Legacy',
          fromUid: '',
          fromSelf: true,
          text: 'https://example.com/4.png',
          at: DateTime(2026, 1, 1, 10, 3),
        ),
      ];

      final projection = projectChatDisplayItems(
        messages,
        expandAll: false,
        expandedStackMessages: const <ChatMessage>{},
      );

      expect(projection.items, hasLength(3));
      expect(projection.items[0], isA<ImageStackDisplayItem>());
      expect(projection.items[1], isA<SingleChatDisplayItem>());
      expect(projection.items[2], isA<SingleChatDisplayItem>());
    });
  });

  group('ChatPane image stack interactions', () {
    Future<void> pumpChat(
      WidgetTester tester, {
      required List<ChatMessage> messages,
      ProviderContainer? container,
      bool searchOpen = false,
      String searchQuery = '',
      ValueChanged<bool>? onSearchOpenChanged,
    }) async {
      final child = MaterialApp(
        theme: buildAppTheme(Brightness.light),
        locale: const Locale('en'),
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: PrismRootScope(brightness: Brightness.light, child: child!),
        ),
        home: Scaffold(
          body: ChatPane(
            channelId: 1,
            channelName: 'Lobby',
            messages: messages,
            scope: ChatScope.channel,
            canSendChannel: true,
            busy: false,
            recipients: const [],
            recipientUid: null,
            onRecipientChanged: (_) {},
            onScopeChanged: (_) {},
            onSend: (_) async => true,
            searchOpen: searchOpen,
            searchQuery: searchQuery,
            onSearchOpenChanged: onSearchOpenChanged,
          ),
        ),
      );
      await tester.pumpWidget(
        container == null
            ? ProviderScope(child: child)
            : UncontrolledProviderScope(container: container, child: child),
      );
      await tester.pump();
      await tester.pump();
    }

    testWidgets(
      'defaults to latest card, flips via peek tap and swipe, opens viewer at active index, and expands/collapses',
      (tester) async {
        final messages = [
          _msg(
            from: 'Alice',
            text: 'https://example.com/first.png',
            at: DateTime(2026, 1, 1, 9, 5),
          ),
          _msg(
            from: 'Alice',
            text: 'https://example.com/second.png',
            at: DateTime(2026, 1, 1, 11, 20),
          ),
          _msg(
            from: 'Alice',
            text: 'https://example.com/third.png',
            at: DateTime(2026, 1, 1, 14, 45),
          ),
        ];

        await pumpChat(tester, messages: messages);

        expect(find.byType(ChatImageStackDeck), findsOneWidget);
        expect(
          tester
              .widget<Text>(find.byKey(const ValueKey('image-stack-counter-0')))
              .data,
          '3 / 3',
        );
        expect(find.text('14:45'), findsOneWidget);

        // Tap left peeking strip to flip back to 2 / 3.
        await tester.tap(find.byKey(const ValueKey('image-stack-peek-prev-0')));
        await tester.pump();
        expect(
          tester
              .widget<Text>(find.byKey(const ValueKey('image-stack-counter-0')))
              .data,
          '2 / 3',
        );
        expect(find.text('11:20'), findsOneWidget);

        // Drag right across deck to flip back to 1 / 3.
        await tester.drag(
          find.byKey(const ValueKey('image-stack-deck-0')),
          const Offset(140, 0),
        );
        await tester.pump();
        expect(
          tester
              .widget<Text>(find.byKey(const ValueKey('image-stack-counter-0')))
              .data,
          '1 / 3',
        );
        expect(find.text('09:05'), findsOneWidget);

        // Tap right peeking strip to flip forward to 2 / 3.
        await tester.tap(find.byKey(const ValueKey('image-stack-peek-next-0')));
        await tester.pump();
        expect(
          tester
              .widget<Text>(find.byKey(const ValueKey('image-stack-counter-0')))
              .data,
          '2 / 3',
        );

        // Tap front card opens MediaViewer at 2 / 3.
        await tester.tap(find.byKey(const ValueKey('image-stack-front-0')));
        await tester.pump();
        await tester.pump();
        expect(find.byType(MediaViewer), findsOneWidget);
        expect(
          tester
              .widget<Text>(
                find.byKey(const ValueKey('media-viewer-page-counter')),
              )
              .data,
          '2 / 3',
        );
        await tester.tap(find.byKey(const ValueKey('media-viewer-close')));
        await tester.pump();
        await tester.pump();
        expect(find.byType(MediaViewer), findsNothing);

        // Expand restores 3 individual rows and shows Collapse button.
        await tester.tap(find.byKey(const ValueKey('image-stack-expand-0')));
        await tester.pump();
        await tester.pump();
        expect(find.byType(ChatImageStackDeck), findsNothing);
        final collapseFinder = find.byKey(
          const ValueKey('image-stack-collapse-0'),
        );
        await tester.scrollUntilVisible(
          collapseFinder,
          240,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.ensureVisible(collapseFinder);
        await tester.pump();
        expect(collapseFinder, findsOneWidget);

        // Collapse folds back into stack.
        await tester.tap(collapseFinder);
        await tester.pump();
        await tester.pump();
        expect(find.byType(ChatImageStackDeck), findsOneWidget);
      },
    );

    testWidgets(
      'bounds mounted RemoteImage instances inside large collapsed stacks',
      (tester) async {
        final messages = List.generate(
          8,
          (i) => _msg(
            from: 'Alice',
            text: 'https://example.com/pic-$i.png',
            at: DateTime(2026, 1, 1, 10, i),
          ),
        );

        await pumpChat(tester, messages: messages);

        expect(find.byType(ChatImageStackDeck), findsOneWidget);
        // At index 7 (latest), only active (7) + prev (6, 5) mount RemoteImage.
        expect(find.byType(RemoteImage), findsNWidgets(3));

        await tester.tap(find.byKey(const ValueKey('image-stack-peek-prev-0')));
        await tester.pump();
        // At index 6, active (6) + prev (5, 4) + next (7) = 4 RemoteImage widgets (capped at <= 5).
        expect(find.byType(RemoteImage), findsNWidgets(4));
      },
    );

    testWidgets(
      'multi-select auto-expands stack and restores collapsed state on exit',
      (tester) async {
        final messages = [
          _msg(
            from: 'Alice',
            text: 'https://example.com/1.png',
            at: DateTime(2026, 1, 1, 10, 0),
          ),
          _msg(
            from: 'Alice',
            text: 'https://example.com/2.png',
            at: DateTime(2026, 1, 1, 10, 1),
          ),
        ];

        await pumpChat(tester, messages: messages);
        final l10n = lookupAppLocalizations(const Locale('en'));

        final deckCenter = tester.getCenter(
          find.byKey(const ValueKey('image-stack-front-0')),
        );
        final secondary = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
          buttons: kSecondaryMouseButton,
        );
        await secondary.down(deckCenter);
        await secondary.up();
        await tester.pump();

        await tester.tap(find.text(l10n.chatSelectMessages));
        await tester.pump();

        expect(find.byType(ChatImageStackDeck), findsNothing);
        expect(find.byType(Checkbox), findsNWidgets(2));

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pump();

        expect(find.byType(ChatImageStackDeck), findsOneWidget);
      },
    );

    testWidgets(
      'chat search matching an earlier image flips the collapsed stack to that card',
      (tester) async {
        final messages = [
          _msg(
            from: 'Alice',
            text: 'https://example.com/alpha-cat.png',
            at: DateTime(2026, 1, 1, 10, 0),
          ),
          _msg(
            from: 'Alice',
            text: 'https://example.com/beta-dog.png',
            at: DateTime(2026, 1, 1, 10, 1),
          ),
          _msg(
            from: 'Alice',
            text: 'https://example.com/gamma-bird.png',
            at: DateTime(2026, 1, 1, 10, 2),
          ),
        ];

        await pumpChat(
          tester,
          messages: messages,
          searchOpen: true,
          searchQuery: 'alpha-cat',
        );
        await tester.pump();

        expect(find.byType(ChatImageStackDeck), findsOneWidget);
        expect(
          tester
              .widget<Text>(find.byKey(const ValueKey('image-stack-counter-0')))
              .data,
          '1 / 3',
        );
      },
    );

    testWidgets(
      'right-click Save image works on collapsed stack, standalone image, inline image, and MediaGrid',
      (tester) async {
        final tempRoot = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('fls-ctx-save-'),
        ))!;
        addTearDown(
          () => tester.runAsync(() => tempRoot.delete(recursive: true)),
        );
        final previous = PathProviderPlatform.instance;
        PathProviderPlatform.instance = _FakePathProvider(tempRoot.path);
        addTearDown(() => PathProviderPlatform.instance = previous);

        final exported = <String>[];
        final container = ProviderContainer(
          overrides: [
            fileExportProvider.overrideWithValue((path, name) async {
              exported.add(name);
              return true;
            }),
          ],
        );
        addTearDown(container.dispose);

        final l10n = lookupAppLocalizations(const Locale('en'));

        Future<void> triggerRightClickSave(Finder target) async {
          final beforeCount = exported.length;
          final pos = tester.getCenter(target);
          final secondary = await tester.createGesture(
            kind: PointerDeviceKind.mouse,
            buttons: kSecondaryMouseButton,
          );
          await secondary.down(pos);
          await secondary.up();
          await tester.pump();
          await tester.tap(find.text(l10n.commonSave));
          var completed = false;
          for (var i = 0; i < 50; i++) {
            await tester.pump();
            if (exported.length > beforeCount) {
              final entries = await tester.runAsync(
                () => tempRoot.list().toList(),
              );
              if (entries!.isEmpty) {
                completed = true;
                break;
              }
            }
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 10)),
            );
          }
          expect(
            completed,
            isTrue,
            reason: 'timed out waiting for export and temp dir cleanup',
          );
          await tester.pump();
        }

        // 1. Collapsed stack front card + 2. Mixed inline image + 3. Standalone single image.
        final messages = [
          _msg(
            from: 'Alice',
            text: 'https://example.com/stack-old.png',
            at: DateTime(2026, 1, 1, 10, 0),
          ),
          _msg(
            from: 'Alice',
            text: 'https://example.com/stack-new.png',
            at: DateTime(2026, 1, 1, 10, 1),
          ),
          _msg(
            from: 'Bob',
            fromUid: 'uid-bob',
            text: 'look:\nhttps://example.com/inline-pic.png',
            at: DateTime(2026, 1, 1, 10, 2),
          ),
          _msg(
            from: 'Cara',
            fromUid: 'uid-cara',
            text: 'https://example.com/solo.png',
            at: DateTime(2026, 1, 1, 10, 3),
          ),
        ];

        await pumpChat(tester, messages: messages, container: container);

        final scrollable = find.byType(Scrollable).first;
        final stackFront = find.byKey(const ValueKey('image-stack-front-0'));
        await tester.scrollUntilVisible(
          stackFront,
          -240,
          scrollable: scrollable,
        );
        await tester.ensureVisible(stackFront);
        await tester.pump();
        await triggerRightClickSave(stackFront);
        expect(exported, ['stack-new.png']);

        final inlineFinder = find.byWidgetPredicate(
          (w) =>
              w is RemoteImage && w.url == 'https://example.com/inline-pic.png',
        );
        await tester.scrollUntilVisible(
          inlineFinder,
          240,
          scrollable: scrollable,
        );
        await tester.ensureVisible(inlineFinder);
        await tester.pump();
        await triggerRightClickSave(inlineFinder);
        expect(exported, ['stack-new.png', 'inline-pic.png']);

        final soloFinder = find.byWidgetPredicate(
          (w) => w is RemoteImage && w.url == 'https://example.com/solo.png',
        );
        await tester.scrollUntilVisible(
          soloFinder,
          240,
          scrollable: scrollable,
        );
        await tester.ensureVisible(soloFinder);
        await tester.pump();
        await triggerRightClickSave(soloFinder);
        expect(exported, ['stack-new.png', 'inline-pic.png', 'solo.png']);

        // 4. MediaGrid tile right-click save.
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: buildAppTheme(Brightness.light),
              locale: const Locale('en'),
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              builder: (context, child) =>
                  PrismRootScope(brightness: Brightness.light, child: child!),
              home: Scaffold(
                body: MediaGrid(
                  urls: const ['https://example.com/grid-shot.png'],
                  onOpen: (_) {},
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        await triggerRightClickSave(find.byType(RemoteImage));
        expect(exported.last, 'grid-shot.png');
        expect(container.read(noticeCenterProvider), isNotEmpty);
        final leftovers = await tester.runAsync(() => tempRoot.list().toList());
        expect(leftovers, isEmpty);
      },
    );

    testWidgets(
      'stacked cloud images prefer t_ thumbnails in deck and open viewer with p_ original URL',
      (tester) async {
        const p1 =
            'https://i.146514.xyz/202612/p_11111111111111111111111111111111.webp';
        const t1 =
            'https://i.146514.xyz/202612/t_11111111111111111111111111111111.webp';
        const p2 =
            'https://i.146514.xyz/202612/p_22222222222222222222222222222222.webp';
        const t2 =
            'https://i.146514.xyz/202612/t_22222222222222222222222222222222.webp';
        PaintingBinding.instance.imageCache.clear();
        PaintingBinding.instance.imageCache.clearLiveImages();
        api.fetchedUrls.clear();

        await pumpChat(
          tester,
          messages: [
            _msg(from: 'Alice', text: p1, at: DateTime(2026, 1, 1, 9, 0)),
            _msg(from: 'Alice', text: p2, at: DateTime(2026, 1, 1, 9, 1)),
          ],
        );

        expect(api.fetchedUrls, containsAll(<String>[t1, t2]));
        expect(api.fetchedUrls, isNot(contains(p1)));
        expect(api.fetchedUrls, isNot(contains(p2)));

        api.fetchedUrls.clear();
        await tester.tap(find.byKey(const ValueKey('image-stack-front-0')));
        await tester.pump();
        await tester.pump();
        expect(find.byType(MediaViewer), findsOneWidget);
        expect(api.fetchedUrls, contains(p2));
      },
    );
  });
}
