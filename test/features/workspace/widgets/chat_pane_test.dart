import 'dart:async';
import 'dart:convert';

import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:material_ui/material_ui.dart'
    hide
        ButtonStyle,
        FilledButton,
        IconButton,
        OutlinedButton,
        SelectionArea,
        Switch,
        TextButton,
        TextField;
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/gestures.dart'
    show PointerDeviceKind, kSecondaryMouseButton;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flspeak/core/models.dart';
import 'package:flspeak/core/image_host.dart';
import 'package:flspeak/core/providers.dart';
import 'package:flspeak/l10n/app_localizations.dart';
import 'package:flspeak/localization.dart';
import 'package:flspeak/theme/app_theme.dart';
import 'package:flspeak/features/workspace/widgets/chat_pane.dart';
import 'package:flspeak/features/workspace/widgets/chat_scope_picker.dart';
import 'package:flspeak/features/workspace/widgets/member_avatar.dart';
import 'package:flspeak/features/workspace/widgets/message_content.dart';
import 'package:flspeak/widgets/ai_aura.dart';
import 'package:flspeak/widgets/monogram.dart';
import 'package:flspeak/widgets/prism.dart';
import 'package:flspeak/widgets/progress_ring.dart';
import 'package:flspeak/widgets/scaffold/scaffold.dart' as app_scaffold;

final _zh = lookupAppLocalizations(const Locale('zh'));

class _ChatHarness extends StatefulWidget {
  const _ChatHarness({this.pick, this.upload, this.send, super.key});
  final Future<PickedChatImage?> Function()? pick;
  final Future<String?> Function(
    Uint8List, {
    ImageUploadProgressCallback? onProgress,
  })?
  upload;
  final Future<bool> Function(String, String)? send;
  @override
  State<_ChatHarness> createState() => _ChatHarnessState();
}

class _ChatHarnessState extends State<_ChatHarness> {
  String recipient = 'alice';
  List<ChatMessage> messages = [];
  void select(String uid) => setState(() => recipient = uid);
  void replaceMessages(List<ChatMessage> value) =>
      setState(() => messages = value);
  @override
  Widget build(BuildContext context) {
    final target = recipient;
    return MaterialApp(
      theme: buildAppTheme(Brightness.light),
      locale: const Locale('zh'),
      localizationsDelegates: appLocalizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      builder: (context, child) =>
          PrismRootScope(brightness: Brightness.light, child: child!),
      home: Scaffold(
        body: ChatPane(
          channelName: 'Lobby',
          messages: messages,
          scope: ChatScope.direct,
          canSendChannel: true,
          busy: false,
          selfClientId: 1,
          recipients: const [
            ClientView(id: 2, nickname: 'Alice', uid: 'alice', channelId: 5),
            ClientView(id: 3, nickname: 'Bob', uid: 'bob', channelId: 5),
          ],
          recipientUid: target,
          recipientId: target == 'alice' ? 2 : 3,
          onRecipientChanged: select,
          onScopeChanged: (_) {},
          onSend: (text) =>
              widget.send?.call(target, text) ?? Future.value(true),
          onPickImage: widget.pick,
          onUploadImage: widget.upload,
        ),
      ),
    );
  }
}

PickedChatImage _picked() => PickedChatImage(
  bytes: base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGNIcznzHwAFAAJ2x7r4FgAAAABJRU5ErkJggg==',
  ),
  name: 'picked.png',
);

Future<void> _pickImageViaMenu(WidgetTester tester) async {
  await tester.tap(find.byIcon(Icons.add_photo_alternate_outlined));
}

Future<void> _dragSelectMouse(
  WidgetTester tester,
  Offset start,
  Offset end, {
  int steps = 6,
}) async {
  final gesture = await tester.startGesture(
    start,
    kind: PointerDeviceKind.mouse,
  );
  for (var i = 1; i <= steps; i++) {
    await gesture.moveTo(Offset.lerp(start, end, i / steps)!);
    await tester.pump(const Duration(milliseconds: 16));
  }
  await gesture.up();
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('private recipients keep separate drafts', (tester) async {
    final key = GlobalKey<_ChatHarnessState>();
    await tester.pumpWidget(_ChatHarness(key: key));
    await tester.enterText(find.byType(TextField).last, 'for Alice');
    key.currentState!.select('bob');
    await tester.pump();
    expect(
      tester.widget<TextField>(find.byType(TextField).last).controller!.text,
      '',
    );
    await tester.enterText(find.byType(TextField).last, 'for Bob');
    key.currentState!.select('alice');
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byType(TextField).last).controller!.text,
      'for Alice',
    );
    key.currentState!.select('bob');
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byType(TextField).last).controller!.text,
      'for Bob',
    );
  });

  testWidgets('late image selection belongs to the original recipient', (
    tester,
  ) async {
    final key = GlobalKey<_ChatHarnessState>();
    final picked = Completer<PickedChatImage?>();
    await tester.pumpWidget(_ChatHarness(key: key, pick: () => picked.future));
    await _pickImageViaMenu(tester);
    await tester.pumpAndSettle();
    key.currentState!.select('bob');
    await tester.pump();
    picked.complete(_picked());
    await tester.pumpAndSettle();
    expect(find.byType(Image), findsNothing);
    key.currentState!.select('alice');
    await tester.pumpAndSettle();
    expect(find.byType(Image), findsOneWidget);
  });

  testWidgets(
    'switching target during upload keeps its cached image and cannot send it to the new target',
    (tester) async {
      final key = GlobalKey<_ChatHarnessState>();
      final upload = Completer<String?>();
      var uploads = 0;
      final sent = <(String, String)>[];
      await tester.pumpWidget(
        _ChatHarness(
          key: key,
          pick: () async => _picked(),
          upload: (_, {onProgress}) {
            uploads++;
            return upload.future;
          },
          send: (target, text) async {
            sent.add((target, text));
            return true;
          },
        ),
      );
      await tester.enterText(find.byType(TextField).last, 'caption');
      await _pickImageViaMenu(tester);
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.send_rounded));
      await tester.pump();
      key.currentState!.select('bob');
      await tester.pump();
      upload.complete('https://images.example.com/picked.png');
      await tester.pumpAndSettle();
      expect(sent, isEmpty);
      expect(find.byType(Image), findsNothing);
      key.currentState!.select('alice');
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.send_rounded));
      await tester.pumpAndSettle();
      expect(uploads, 1);
      expect(sent.single, (
        'alice',
        'caption\n![](<https://images.example.com/picked.png>)',
      ));
    },
  );

  testWidgets('a completed send clears its inactive draft', (tester) async {
    final key = GlobalKey<_ChatHarnessState>();
    final reply = Completer<bool>();
    await tester.pumpWidget(
      _ChatHarness(key: key, send: (_, text) => reply.future),
    );
    await tester.enterText(find.byType(TextField).last, 'already sent');
    await tester.pump();
    await tester.tap(find.byIcon(Icons.send_rounded));
    await tester.pump();
    key.currentState!.select('bob');
    await tester.pump();
    reply.complete(true);
    await tester.pumpAndSettle();
    key.currentState!.select('alice');
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byType(TextField).last).controller!.text,
      '',
    );
  });

  testWidgets(
    'incoming chat preserves history reading and follows capped history while at the bottom',
    (tester) async {
      final key = GlobalKey<_ChatHarnessState>();
      ChatMessage message(int id, {String? text}) => ChatMessage(
        from: 'Alice',
        fromUid: 'alice',
        fromId: 2,
        text: text ?? 'message $id',
        at: DateTime.utc(2026, 1, 1).add(Duration(seconds: id)),
        scope: ChatScope.direct,
        targetId: 1,
      );
      await tester.pumpWidget(_ChatHarness(key: key));
      var messages = List.generate(40, (index) => message(index));
      key.currentState!.replaceMessages(messages);
      await tester.pumpAndSettle();
      final scroll = tester
          .widget<CustomScrollView>(find.byType(CustomScrollView))
          .controller!;
      scroll.jumpTo(0);
      await tester.pump();
      messages = [...messages, message(40)];
      key.currentState!.replaceMessages(messages);
      await tester.pumpAndSettle();
      expect(scroll.offset, 0);
      scroll.jumpTo(scroll.position.maxScrollExtent);
      await tester.pump();
      key.currentState!.replaceMessages([
        ...messages.skip(1),
        message(41, text: List.filled(12, 'long message').join('\n')),
      ]);
      await tester.pumpAndSettle();
      expect(scroll.position.extentAfter, lessThan(1));

      key.currentState!.replaceMessages([
        ...messages,
        message(42, text: List.filled(16, 'another long message').join('\n')),
      ]);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      await tester.drag(find.byType(CustomScrollView), const Offset(0, 300));
      await tester.pumpAndSettle();
      expect(scroll.position.extentAfter, greaterThan(72));

      key.currentState!.replaceMessages([
        ...messages,
        ChatMessage(
          from: 'Self',
          fromUid: 'self',
          fromId: 1,
          text: List.filled(16, 'own message').join('\n'),
          at: DateTime.utc(2026, 1, 2),
          scope: ChatScope.direct,
          targetId: 2,
          peerUid: 'alice',
          fromSelf: true,
        ),
      ]);
      await tester.pumpAndSettle();
      expect(scroll.position.extentAfter, lessThan(1));
    },
  );

  testWidgets(
    'pending send cannot duplicate; failure retains draft; success clears it',
    (tester) async {
      var response = Completer<bool>();
      var sends = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          locale: const Locale('zh'),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (context, child) =>
              PrismRootScope(brightness: Brightness.light, child: child!),
          home: Scaffold(
            body: ChatPane(
              channelName: 'Lobby',
              messages: const [],
              scope: ChatScope.channel,
              canSendChannel: true,
              busy: false,
              recipients: const [],
              recipientUid: null,
              onRecipientChanged: (_) {},
              onScopeChanged: (_) {},
              onSend: (_) {
                sends++;
                return response.future;
              },
            ),
          ),
        ),
      );
      await tester.enterText(find.byType(TextField), 'unsent draft');
      await tester.pump();
      await tester.tap(find.byIcon(Icons.send_rounded));
      await tester.pump();
      final input = tester.widget<TextField>(find.byType(TextField));
      expect(input.controller!.text, '');
      expect(input.enabled, isTrue);
      expect(input.focusNode!.hasFocus, isTrue);
      expect(
        tester
            .widget<IconButton>(
              find.ancestor(
                of: find.byIcon(Icons.send_rounded),
                matching: find.byType(IconButton),
              ),
            )
            .onPressed,
        isNull,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(sends, 1);
      response.complete(false);
      await tester.pumpAndSettle();
      expect(input.controller!.text, 'unsent draft');
      expect(input.focusNode!.hasFocus, isTrue);
      response = Completer<bool>();
      await tester.tap(find.byIcon(Icons.send_rounded));
      await tester.pump();
      response.complete(true);
      await tester.pumpAndSettle();
      expect(input.controller!.text, '');
      expect(input.focusNode!.hasFocus, isTrue);
      expect(sends, 2);
    },
  );

  testWidgets(
    'compact recipient picker names the private target and flattens peers without repeating subtitle',
    (tester) async {
      tester.view.physicalSize = const Size(420, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      String? chosen;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sessionViewProvider.overrideWith(_CompactTextSession.new),
          ],
          child: MaterialApp(
            theme: buildAppTheme(Brightness.light),
            locale: const Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) =>
                PrismRootScope(brightness: Brightness.light, child: child!),
            home: Scaffold(
              body: ChatPane(
                channelName: 'Lobby',
                description: 'Channel introduction',
                messages: const [],
                scope: ChatScope.direct,
                canSendChannel: false,
                busy: false,
                recipients: const [
                  ClientView(
                    id: 2,
                    nickname: 'Peer',
                    uid: 'peer',
                    channelId: 1,
                  ),
                ],
                recipientUid: 'peer',
                onRecipientChanged: (uid) => chosen = uid,
                onScopeChanged: (_) {},
                onSend: (_) async => true,
              ),
            ),
          ),
        ),
      );
      expect(find.text('Channel introduction'), findsNothing);
      expect(find.text('Peer'), findsNothing);
      final composerField = tester.widget<TextField>(
        find.byKey(const ValueKey('chat-composer-field')),
      );
      expect(composerField.decoration?.hintText, contains('Peer'));
      await tester.tap(find.byIcon(Icons.person_rounded));
      await tester.pumpAndSettle();
      // 单层拍平列表：不经折叠菜单，直接显示私聊分组标题与成员昵称，且不重复「私聊」副标题。
      expect(find.byType(ExpansionTile), findsNothing);
      expect(
        find.descendant(
          of: find.byType(ChatScopeList),
          matching: find.text(_zh.chatScopeDirect),
        ),
        findsOneWidget,
      );
      final peerRow = find.byKey(const ValueKey('chat-scope-peer-2'));
      expect(peerRow, findsOneWidget);
      expect(
        find.descendant(
          of: peerRow,
          matching: find.byType(SessionMemberAvatar),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: peerRow, matching: find.text(_zh.chatDirectTag)),
        findsNothing,
      );
      await tester.tap(peerRow);
      await tester.pumpAndSettle();
      expect(chosen, 'peer');
    },
  );

  testWidgets(
    'compact scope sheet hugs content height without leaving empty bottom space',
    (tester) async {
      tester.view.physicalSize = const Size(420, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sessionViewProvider.overrideWith(_CompactTextSession.new),
          ],
          child: MaterialApp(
            theme: buildAppTheme(Brightness.light),
            locale: const Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) =>
                PrismRootScope(brightness: Brightness.light, child: child!),
            home: Scaffold(
              body: ChatPane(
                channelName: 'Lobby',
                messages: const [],
                scope: ChatScope.channel,
                canSendChannel: true,
                busy: false,
                recipients: const [
                  ClientView(
                    id: 2,
                    nickname: 'Alice',
                    uid: 'alice',
                    channelId: 1,
                  ),
                ],
                recipientUid: null,
                onRecipientChanged: (_) {},
                onScopeChanged: (_) {},
                onSend: (_) async => true,
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byIcon(Icons.chat_bubble_rounded));
      await tester.pumpAndSettle();

      expect(find.byType(ExpansionTile), findsNothing);
      expect(find.text('Alice'), findsOneWidget);
      final sheetRect = tester.getRect(find.byType(BottomSheet));
      // 仅 2 个范围 + 1 个私聊成员时按内容自适应，远低于 SnapSheetRoute 默认 9/16 (450px)。
      expect(sheetRect.height, lessThan(320.0));
    },
  );

  testWidgets(
    'compact unread scopes and peers surface markers on the scope control and flattened sheet',
    (tester) async {
      tester.view.physicalSize = const Size(420, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sessionViewProvider.overrideWith(_CompactTextSession.new),
          ],
          child: MaterialApp(
            theme: buildAppTheme(Brightness.light),
            locale: const Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) =>
                PrismRootScope(brightness: Brightness.light, child: child!),
            home: Scaffold(
              body: ChatPane(
                channelName: 'Lobby',
                messages: const [],
                scope: ChatScope.channel,
                canSendChannel: true,
                busy: false,
                recipients: const [
                  ClientView(
                    id: 2,
                    nickname: 'Alice',
                    uid: 'alice',
                    channelId: 1,
                  ),
                ],
                recipientUid: null,
                unreadScopes: const {ChatScope.server},
                unreadPeers: const {'alice'},
                onRecipientChanged: (_) {},
                onScopeChanged: (_) {},
                onSend: (_) async => true,
              ),
            ),
          ),
        ),
      );

      final badge = tester.widget<UnreadDotBadge>(find.byType(UnreadDotBadge));
      expect(badge.visible, isTrue);
      await tester.tap(find.byIcon(Icons.chat_bubble_rounded));
      await tester.pumpAndSettle();
      // 服务器行与私聊成员行各一个主题主色未读圆点。
      final scopeDots = find.descendant(
        of: find.byType(ChatScopeList),
        matching: find.byType(UnreadDot),
      );
      expect(scopeDots, findsNWidgets(2));
      final lightScheme = buildAppTheme(Brightness.light).colorScheme;
      for (final dot in tester.widgetList<UnreadDot>(scopeDots)) {
        expect(dot.color, lightScheme.primary);
      }
    },
  );

  testWidgets(
    'image send preserves uploaded URL and draft on failure; retry does not upload twice',
    (tester) async {
      final image = PickedChatImage(
        bytes: base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGNIcznzHwAFAAJ2x7r4FgAAAABJRU5ErkJggg==',
        ),
        name: 'picked.png',
      );
      var uploads = 0;
      final sent = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          locale: const Locale('zh'),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (context, child) =>
              PrismRootScope(brightness: Brightness.light, child: child!),
          home: Scaffold(
            body: ChatPane(
              channelName: 'Lobby',
              messages: const [],
              scope: ChatScope.channel,
              canSendChannel: true,
              busy: false,
              recipients: const [],
              recipientUid: null,
              onRecipientChanged: (_) {},
              onScopeChanged: (_) {},
              onPickImage: () async => image,
              onUploadImage: (bytes, {onProgress}) async {
                uploads++;
                return 'https://images.example.com/object.png';
              },
              onSend: (text) async {
                sent.add(text);
                return sent.length > 1;
              },
            ),
          ),
        ),
      );
      await _pickImageViaMenu(tester);
      await tester.pump();
      await tester.runAsync(
        () => precacheImage(
          MemoryImage(image.bytes),
          tester.element(find.byType(Scaffold)),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('picked.png'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'caption');
      await tester.pump();
      await tester.tap(find.byIcon(Icons.send_rounded));
      await tester.pumpAndSettle();
      expect(find.text('picked.png'), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'caption',
      );
      await tester.tap(find.byIcon(Icons.send_rounded));
      await tester.pumpAndSettle();
      expect(uploads, 1);
      expect(sent, hasLength(2));
      expect(sent[0], sent[1]);
      expect(sent[1], 'caption\n![](<https://images.example.com/object.png>)');
      expect(find.text('picked.png'), findsNothing);
    },
  );

  testWidgets(
    'long channel name falls back to generic channel hint without growing composer height',
    (tester) async {
      Widget buildPane(String channelName) => MaterialApp(
        theme: buildAppTheme(Brightness.light),
        locale: const Locale('zh'),
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: SizedBox(
            width: 360,
            height: 600,
            child: ChatPane(
              channelName: channelName,
              messages: const [],
              scope: ChatScope.channel,
              canSendChannel: true,
              busy: false,
              recipients: const [],
              recipientUid: null,
              onRecipientChanged: (_) {},
              onScopeChanged: (_) {},
              onSend: (_) async => true,
            ),
          ),
        ),
      );

      await tester.pumpWidget(buildPane('Lobby'));
      final shortField = tester.widget<TextField>(
        find.byKey(const ValueKey('chat-composer-field')),
      );
      expect(shortField.decoration?.hintText, contains('Lobby'));
      final shortHeight = tester
          .getSize(find.byKey(const ValueKey('chat-composer-field')))
          .height;

      await tester.pumpWidget(
        buildPane('*入口 Entrance* 墓地 —— 超长频道名称测试 AABBCCDDEEFFGG'),
      );
      final longField = tester.widget<TextField>(
        find.byKey(const ValueKey('chat-composer-field')),
      );
      expect(longField.decoration?.hintText, contains(_zh.chatScopeChannel));
      final longHeight = tester
          .getSize(find.byKey(const ValueKey('chat-composer-field')))
          .height;
      expect(longHeight, shortHeight);
    },
  );

  testWidgets('composer send button does not force minimumSize Sizes.touch', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        locale: const Locale('zh'),
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) =>
            PrismRootScope(brightness: Brightness.light, child: child!),
        home: Scaffold(
          body: SizedBox(
            width: 360,
            height: 600,
            child: ChatPane(
              channelName: 'Lobby',
              messages: const [],
              scope: ChatScope.channel,
              canSendChannel: true,
              busy: false,
              recipients: const [],
              recipientUid: null,
              onRecipientChanged: (_) {},
              onScopeChanged: (_) {},
              onSend: (_) async => true,
            ),
          ),
        ),
      ),
    );

    final sendButton = tester.widget<IconButton>(
      find.widgetWithIcon(IconButton, Icons.send_rounded),
    );
    expect(
      sendButton.style?.minimumSize,
      isNot(const Size(Sizes.touch, Sizes.touch)),
    );
    expect(sendButton.style?.backgroundColor?.resolve({}), isNull);
  });

  testWidgets(
    'slash command autocomplete renders Rust-provided commands, filters by prefix, completes with space, and auto-dismisses',
    (tester) async {
      var botRecipient = const ClientView(
        id: 9,
        nickname: 'MusicBot',
        uid: 'bot-uid',
        channelId: 5,
        clientType: ClientType.bot,
        capabilities: ['chat:slash_commands'],
      );

      late StateSetter updateState;
      await tester.pumpWidget(
        StatefulBuilder(
          builder: (context, setState) {
            updateState = setState;
            return MaterialApp(
              theme: buildAppTheme(Brightness.light),
              locale: const Locale('zh'),
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: Scaffold(
                body: SizedBox(
                  width: 480,
                  height: 600,
                  child: ChatPane(
                    channelName: 'Lobby',
                    messages: const [],
                    scope: ChatScope.direct,
                    canSendChannel: true,
                    busy: false,
                    selfClientId: 1,
                    recipients: [botRecipient],
                    recipientUid: 'bot-uid',
                    recipientId: 9,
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

      // 命令未加载或为空列表时，输入 "/" 不渲染浮层。
      await tester.enterText(find.byType(TextField), '/');
      await tester.pump();
      expect(find.text('/play'), findsNothing);

      // 明确已加载但命令列表为空时，同样不渲染浮层。
      updateState(() {
        botRecipient = const ClientView(
          id: 9,
          nickname: 'MusicBot',
          uid: 'bot-uid',
          channelId: 5,
          clientType: ClientType.bot,
          capabilities: ['chat:slash_commands'],
          botCommandsLoaded: true,
        );
      });
      await tester.pump();
      expect(find.text('/play'), findsNothing);

      // 回包填入 botCommands 后，浮层展示匹配的命令项。
      updateState(() {
        botRecipient = const ClientView(
          id: 9,
          nickname: 'MusicBot',
          uid: 'bot-uid',
          channelId: 5,
          clientType: ClientType.bot,
          capabilities: ['chat:slash_commands'],
          botCommandsLoaded: true,
          botCommands: [
            BotCommandView(name: 'play', args: '<url|歌名>', desc: '点播指定歌曲或音频流'),
            BotCommandView(name: 'skip', args: '', desc: '跳过当前播放曲目'),
          ],
        );
      });
      await tester.pumpAndSettle();
      expect(find.text('/play'), findsOneWidget);
      expect(find.text('<url|歌名>'), findsOneWidget);
      expect(find.text('点播指定歌曲或音频流'), findsOneWidget);
      expect(find.text('/skip'), findsOneWidget);

      // 输入前缀过滤命令列表。
      await tester.enterText(find.byType(TextField), '/pl');
      await tester.pump();
      expect(find.text('/play'), findsOneWidget);
      expect(find.text('/skip'), findsNothing);

      // 点击候选命令后自动填入 "/play " 并收起补全浮层。
      await tester.tap(find.text('/play'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        '/play ',
      );
      expect(find.text('点播指定歌曲或音频流'), findsNothing);
    },
  );

  testWidgets(
    'command autocomplete strictly matches declared botCommandPrefix and completes with it',
    (tester) async {
      const botRecipient = ClientView(
        id: 9,
        nickname: 'TSMusicBot',
        uid: 'bot-uid',
        channelId: 5,
        clientType: ClientType.bot,
        capabilities: ['chat:slash_commands'],
        botCommandPrefix: '!',
        botCommands: [
          BotCommandView(name: 'play', args: '<url>', desc: '播放音乐'),
          BotCommandView(name: 'skip', args: '', desc: '下一首'),
        ],
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          locale: const Locale('zh'),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SizedBox(
              width: 480,
              height: 600,
              child: ChatPane(
                channelName: 'Lobby',
                messages: const [],
                scope: ChatScope.direct,
                canSendChannel: true,
                busy: false,
                selfClientId: 1,
                selfChannelId: 5,
                recipients: const [botRecipient],
                recipientUid: 'bot-uid',
                recipientId: 9,
                onRecipientChanged: (_) {},
                onScopeChanged: (_) {},
                onSend: (_) async => true,
              ),
            ),
          ),
        ),
      );

      // 声明了 "!" 前缀的机器人不响应 "/"。
      await tester.enterText(find.byType(TextField), '/');
      await tester.pump();
      expect(find.text('/play'), findsNothing);
      expect(find.text('!play'), findsNothing);

      // 键入 "!" 后匹配并展示 "!play" 与 "!skip"。
      await tester.enterText(find.byType(TextField), '!');
      await tester.pumpAndSettle();
      expect(find.text('!play'), findsOneWidget);
      expect(find.text('!skip'), findsOneWidget);

      await tester.enterText(find.byType(TextField), '!pl');
      await tester.pump();
      expect(find.text('!play'), findsOneWidget);
      expect(find.text('!skip'), findsNothing);

      await tester.tap(find.text('!play'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        '!play ',
      );
      expect(find.text('播放音乐'), findsNothing);
    },
  );

  testWidgets(
    'channel chat merges commands from same-channel bots with matching prefix and shows bot label',
    (tester) async {
      const musicBot = ClientView(
        id: 9,
        nickname: 'TSMusicBot',
        uid: 'music-uid',
        channelId: 5,
        clientType: ClientType.bot,
        capabilities: ['chat:slash_commands'],
        botCommandPrefix: '!',
        botCommands: [
          BotCommandView(name: 'play', args: '<url>', desc: '播放音乐'),
        ],
      );
      const clawBot = ClientView(
        id: 10,
        nickname: 'ClawBot',
        uid: 'claw-uid',
        channelId: 5,
        clientType: ClientType.bot,
        capabilities: ['chat:slash_commands'],
        botCommands: [
          BotCommandView(name: 'ask', args: '<prompt>', desc: '向助手提问'),
        ],
      );
      const remoteBot = ClientView(
        id: 11,
        nickname: 'RemoteBot',
        uid: 'remote-uid',
        channelId: 8,
        clientType: ClientType.bot,
        capabilities: ['chat:slash_commands'],
        botCommandPrefix: '!',
        botCommands: [BotCommandView(name: 'ping', args: '', desc: '远程频道命令')],
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          locale: const Locale('zh'),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SizedBox(
              width: 480,
              height: 600,
              child: ChatPane(
                channelName: 'Lobby',
                messages: const [],
                scope: ChatScope.channel,
                canSendChannel: true,
                busy: false,
                selfClientId: 1,
                selfChannelId: 5,
                recipients: const [musicBot, clawBot, remoteBot],
                recipientUid: null,
                onRecipientChanged: (_) {},
                onScopeChanged: (_) {},
                onSend: (_) async => true,
              ),
            ),
          ),
        ),
      );

      // 键入 "!" 只匹配当前频道且前缀为 "!" 的 TSMusicBot，并显示机器人名称标签。
      await tester.enterText(find.byType(TextField), '!');
      await tester.pumpAndSettle();
      expect(find.text('!play'), findsOneWidget);
      expect(find.text('TSMusicBot'), findsOneWidget);
      expect(find.text('/ask'), findsNothing);
      expect(find.text('!ping'), findsNothing);

      // 键入 "/" 只匹配未声明前缀（默认 "/"）的 ClawBot。
      await tester.enterText(find.byType(TextField), '/');
      await tester.pumpAndSettle();
      expect(find.text('/ask'), findsOneWidget);
      expect(find.text('ClawBot'), findsOneWidget);
      expect(find.text('!play'), findsNothing);
    },
  );

  testWidgets(
    'enter and send button both preserve composer focus across busy sends for consecutive messages',
    (tester) async {
      final sent = <String>[];
      var busy = false;
      late StateSetter updateState;

      await tester.pumpWidget(
        StatefulBuilder(
          builder: (context, setState) {
            updateState = setState;
            return MaterialApp(
              theme: buildAppTheme(Brightness.light),
              locale: const Locale('zh'),
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              builder: (context, child) =>
                  PrismRootScope(brightness: Brightness.light, child: child!),
              home: Scaffold(
                body: ChatPane(
                  channelName: 'Lobby',
                  messages: const [],
                  scope: ChatScope.channel,
                  canSendChannel: true,
                  busy: busy,
                  recipients: const [],
                  recipientUid: null,
                  onRecipientChanged: (_) {},
                  onScopeChanged: (_) {},
                  onSend: (text) async {
                    updateState(() => busy = true);
                    await Future<void>.delayed(Duration.zero);
                    sent.add(text);
                    updateState(() => busy = false);
                    return true;
                  },
                ),
              ),
            );
          },
        ),
      );

      final field = find.byType(TextField);
      await tester.tap(field);
      await tester.pump();
      tester.testTextInput.enterText('first');
      await tester.pump();
      expect(tester.widget<TextField>(field).focusNode!.hasFocus, isTrue);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(tester.widget<TextField>(field).focusNode!.hasFocus, isTrue);
      await tester.pumpAndSettle();
      expect(sent, ['first']);
      expect(tester.widget<TextField>(field).focusNode!.hasFocus, isTrue);

      // 不重新点击输入框，直接键入第二条并点击发送按钮。
      tester.testTextInput.enterText('second');
      await tester.pump();
      await tester.tap(find.byIcon(Icons.send_rounded));
      await tester.pumpAndSettle();
      expect(sent, ['first', 'second']);
      expect(tester.widget<TextField>(field).focusNode!.hasFocus, isTrue);

      // 点击输入框与发送栏外部区域时仍能正常收起焦点。
      await tester.tap(find.byType(CustomScrollView));
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(field).focusNode!.hasFocus, isFalse);
    },
  );

  testWidgets(
    'typing a new message during pending send keeps it clean on both success and failure',
    (tester) async {
      var pending = Completer<bool>();
      final sent = <String>[];

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          locale: const Locale('zh'),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (context, child) =>
              PrismRootScope(brightness: Brightness.light, child: child!),
          home: Scaffold(
            body: ChatPane(
              channelName: 'Lobby',
              messages: const [],
              scope: ChatScope.channel,
              canSendChannel: true,
              busy: false,
              recipients: const [],
              recipientUid: null,
              onRecipientChanged: (_) {},
              onScopeChanged: (_) {},
              onSend: (text) {
                sent.add(text);
                return pending.future;
              },
            ),
          ),
        ),
      );

      final field = find.byType(TextField);
      await tester.enterText(field, 'first');
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();

      // 第一条尚未完成时立即输入第二条，成功完成不会混入旧文本。
      tester.testTextInput.enterText('second');
      await tester.pump();
      pending.complete(true);
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(field).controller!.text, 'second');

      // 第二条发送期间若又输入第三条，即使第二条失败也不覆盖用户新输入。
      pending = Completer<bool>();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      tester.testTextInput.enterText('third');
      await tester.pump();
      pending.complete(false);
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(field).controller!.text, 'third');
      expect(sent, ['first', 'second']);
    },
  );

  testWidgets(
    'tapping outside during async image upload does not yank focus back after completion',
    (tester) async {
      final upload = Completer<String?>();
      final sent = <String>[];

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          locale: const Locale('zh'),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (context, child) =>
              PrismRootScope(brightness: Brightness.light, child: child!),
          home: Scaffold(
            body: ChatPane(
              channelName: 'Lobby',
              messages: const [],
              scope: ChatScope.channel,
              canSendChannel: true,
              busy: false,
              recipients: const [],
              recipientUid: null,
              onRecipientChanged: (_) {},
              onScopeChanged: (_) {},
              onPickImage: () async => _picked(),
              onUploadImage: (_, {onProgress}) => upload.future,
              onSend: (text) async {
                sent.add(text);
                return true;
              },
            ),
          ),
        ),
      );

      await _pickImageViaMenu(tester);
      await tester.pumpAndSettle();

      await tester.tap(find.byIcon(Icons.send_rounded));
      await tester.pump();
      final field = find.byType(TextField);
      expect(tester.widget<TextField>(field).focusNode!.hasFocus, isTrue);

      // 上传期间用户主动点到消息列表失焦。
      await tester.tap(find.byType(CustomScrollView));
      await tester.pump();
      expect(tester.widget<TextField>(field).focusNode!.hasFocus, isFalse);

      upload.complete('https://images.example.com/async.png');
      await tester.pumpAndSettle();
      expect(sent, ['![](<https://images.example.com/async.png>)']);
      expect(tester.widget<TextField>(field).focusNode!.hasFocus, isFalse);
    },
  );

  testWidgets(
    'upload ProgressRing wraps Send button only for image uploads on wide and compact bars',
    (tester) async {
      for (final isCompact in [false, true]) {
        tester.view.physicalSize = isCompact
            ? const Size(420, 800)
            : const Size(1000, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final upload = Completer<String?>();
        ImageUploadProgressCallback? capturedProgress;
        final textSend = Completer<bool>();
        final sent = <String>[];

        await tester.pumpWidget(
          ProviderScope(
            key: ValueKey(isCompact),
            overrides: [
              sessionViewProvider.overrideWith(_CompactTextSession.new),
            ],
            child: MaterialApp(
              theme: buildAppTheme(Brightness.light),
              locale: const Locale('zh'),
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              builder: (context, child) =>
                  PrismRootScope(brightness: Brightness.light, child: child!),
              home: Scaffold(
                body: ChatPane(
                  channelName: 'Lobby',
                  messages: const [],
                  scope: ChatScope.channel,
                  canSendChannel: true,
                  busy: false,
                  recipients: const [],
                  recipientUid: null,
                  onRecipientChanged: (_) {},
                  onScopeChanged: (_) {},
                  onPickImage: () async => _picked(),
                  onUploadImage: (_, {onProgress}) {
                    capturedProgress = onProgress;
                    return upload.future;
                  },
                  onSend: (text) {
                    sent.add(text);
                    return text.contains('![]')
                        ? Future.value(true)
                        : textSend.future;
                  },
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Plain-text send must NOT display ProgressRing.
        await tester.enterText(find.byType(TextField), 'hello');
        await tester.pump();
        await tester.tap(find.byIcon(Icons.send_rounded));
        await tester.pump();
        expect(find.byType(ProgressRing), findsNothing);
        textSend.complete(true);
        await tester.pumpAndSettle();

        // Image upload displays ProgressRing around Send and tracks determinate progress.
        await _pickImageViaMenu(tester);
        await tester.pumpAndSettle();
        await tester.tap(find.byIcon(Icons.send_rounded));
        await tester.pump();
        expect(find.byType(ProgressRing), findsOneWidget);
        expect(find.byIcon(Icons.send_rounded), findsOneWidget);
        expect(
          tester.widget<ProgressRing>(find.byType(ProgressRing)).progress,
          isNull,
        );

        capturedProgress?.call(0.45);
        await tester.pump();
        expect(
          tester.widget<ProgressRing>(find.byType(ProgressRing)).progress,
          closeTo(0.45, 0.01),
        );

        // Finishing clears ProgressRing.
        upload.complete('https://i.146514.xyz/202612/uploaded.webp');
        await tester.pumpAndSettle();
        expect(find.byType(ProgressRing), findsNothing);
        expect(sent.last, '![](<https://i.146514.xyz/202612/uploaded.webp>)');
      }
    },
  );

  testWidgets(
    'floating composer and slash menu toggle LiquidGlass via scope and bottom scroll clears composer',
    (tester) async {
      final messages = List.generate(
        30,
        (index) => ChatMessage(
          from: 'Alice',
          fromUid: 'alice',
          fromId: 2,
          text: 'message $index',
          at: DateTime.utc(2026, 1, 1).add(Duration(seconds: index)),
          scope: ChatScope.channel,
          targetId: 5,
        ),
      );
      const bot = ClientView(
        id: 7,
        nickname: 'HelperBot',
        uid: 'helper-bot',
        channelId: 5,
        clientType: ClientType.bot,
        capabilities: ['chat:slash_commands'],
        botCommandPrefix: '/',
        botCommands: [BotCommandView(name: 'ask', args: '', desc: '提问')],
      );

      Future<void> mount(LiquidGlassQuality? quality) async {
        await tester.pumpWidget(
          MaterialApp(
            key: ValueKey(quality),
            theme: buildAppTheme(Brightness.light),
            locale: const Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) => PrismRootScope(
              brightness: Brightness.light,
              liquidGlass: quality,
              child: child!,
            ),
            home: Scaffold(
              body: SizedBox(
                width: 640,
                height: 480,
                child: ChatPane(
                  channelName: 'Lobby',
                  messages: messages,
                  scope: ChatScope.channel,
                  canSendChannel: true,
                  busy: false,
                  selfClientId: 1,
                  selfChannelId: 5,
                  recipients: const [bot],
                  recipientUid: null,
                  onRecipientChanged: (_) {},
                  onScopeChanged: (_) {},
                  onSend: (_) async => true,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      await mount(null);
      expect(find.byType(LiquidGlass), findsNothing);
      final listFinder = find.byType(CustomScrollView);
      final scrollable = tester.state<ScrollableState>(
        find
            .descendant(of: listFinder, matching: find.byType(Scrollable))
            .first,
      );
      scrollable.position.jumpTo(scrollable.position.maxScrollExtent);
      await tester.pumpAndSettle();

      final lastMessageFinder = find.text('message 29');
      expect(lastMessageFinder, findsOneWidget);
      final lastMessageBottom = tester.getBottomLeft(lastMessageFinder).dy;
      final composerTop = tester.getTopLeft(find.byType(TextField)).dy;
      expect(lastMessageBottom, lessThanOrEqualTo(composerTop));

      await tester.enterText(find.byType(TextField), '/');
      await tester.pumpAndSettle();
      expect(find.text('/ask'), findsOneWidget);
      expect(find.byType(LiquidGlass), findsNothing);

      await mount(LiquidGlassQuality.standard);
      expect(find.byType(LiquidGlass), findsOneWidget);

      await tester.enterText(find.byType(TextField), '/');
      await tester.pumpAndSettle();
      expect(find.text('/ask'), findsOneWidget);
      expect(find.byType(LiquidGlass), findsNWidgets(2));
    },
  );

  testWidgets(
    'desktop composer left button directly invokes onPickImage without opening a popup menu',
    (tester) async {
      var picks = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          locale: const Locale('zh'),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (context, child) =>
              PrismRootScope(brightness: Brightness.light, child: child!),
          home: Scaffold(
            body: ChatPane(
              channelName: 'Lobby',
              messages: const [],
              scope: ChatScope.channel,
              canSendChannel: true,
              busy: false,
              recipients: const [
                ClientView(
                  id: 2,
                  nickname: 'Alice',
                  uid: 'alice',
                  channelId: 1,
                ),
              ],
              recipientUid: null,
              onRecipientChanged: (_) {},
              onScopeChanged: (_) {},
              onSend: (_) async => true,
              onPickImage: () async {
                picks++;
                return null;
              },
            ),
          ),
        ),
      );

      final attachButton = find.byKey(
        const ValueKey('chat-composer-attach-image'),
      );
      expect(attachButton, findsOneWidget);
      expect(find.byIcon(Icons.add_photo_alternate_outlined), findsOneWidget);
      await tester.tap(attachButton);
      await tester.pumpAndSettle();
      expect(picks, 1);
      expect(find.byType(PopupMenu), findsNothing);
    },
  );

  testWidgets(
    'desktop composer keeps unified 48px single-line capsule, even line metrics, and pins buttons on multiline',
    (tester) async {
      tester.view.physicalSize = const Size(960, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          locale: const Locale('zh'),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (context, child) =>
              PrismRootScope(brightness: Brightness.light, child: child!),
          home: Scaffold(
            body: ChatPane(
              channelName: 'Lobby',
              messages: const [],
              scope: ChatScope.channel,
              canSendChannel: true,
              busy: false,
              recipients: const [],
              recipientUid: null,
              onRecipientChanged: (_) {},
              onScopeChanged: (_) {},
              onSend: (_) async => true,
              onPickImage: () async => null,
            ),
          ),
        ),
      );

      final capsuleFinder = find.byKey(const ValueKey('chat-composer-ai-aura'));
      final attachButton = find.byKey(
        const ValueKey('chat-composer-attach-image'),
      );
      final sendButton = find.widgetWithIcon(IconButton, Icons.send_rounded);
      final fieldFinder = find.byKey(const ValueKey('chat-composer-field'));

      final field = tester.widget<TextField>(fieldFinder);
      expect(field.decoration?.isCollapsed, isTrue);
      expect(field.minLines, 1);
      expect(field.maxLines, 6);
      expect(field.style?.leadingDistribution, TextLeadingDistribution.even);

      final singlePadding = field.decoration!.contentPadding!.resolve(
        TextDirection.ltr,
      );
      expect(singlePadding.top, closeTo(singlePadding.bottom, 0.01));
      expect(singlePadding.left, closeTo(infoSectionContentGap, 0.01));
      expect(singlePadding.right, closeTo(infoSectionContentGap, 0.01));

      final singleCapsuleRect = tester.getRect(capsuleFinder);
      final singleAttachRect = tester.getRect(attachButton);
      final singleSendRect = tester.getRect(sendButton);
      final singleFieldRect = tester.getRect(fieldFinder);
      expect(singleCapsuleRect.height, closeTo(48.0, 0.5));
      expect(singleAttachRect.size, const Size.square(36));
      expect(singleSendRect.size, const Size.square(36));
      expect(
        singleAttachRect.center.dy,
        closeTo(singleFieldRect.center.dy, 0.5),
      );
      expect(singleSendRect.center.dy, closeTo(singleFieldRect.center.dy, 0.5));

      await tester.enterText(
        fieldFinder,
        List.generate(8, (i) => 'line $i').join('\n'),
      );
      await tester.pumpAndSettle();

      final multiCapsuleRect = tester.getRect(capsuleFinder);
      final multiAttachRect = tester.getRect(attachButton);
      final multiSendRect = tester.getRect(sendButton);
      expect(multiCapsuleRect.height, greaterThan(singleCapsuleRect.height));
      expect(multiCapsuleRect.height, lessThanOrEqualTo(160.0));
      expect(
        multiCapsuleRect.bottom - multiAttachRect.bottom,
        closeTo(listHeaderGap, 0.5),
      );
      expect(
        multiCapsuleRect.bottom - multiSendRect.bottom,
        closeTo(listHeaderGap, 0.5),
      );
    },
  );

  testWidgets(
    'compact composer center capsule stays 48px on single line with collapsed even metrics',
    (tester) async {
      tester.view.physicalSize = const Size(420, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sessionViewProvider.overrideWith(_CompactTextSession.new),
          ],
          child: MaterialApp(
            theme: buildAppTheme(Brightness.light),
            locale: const Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) =>
                PrismRootScope(brightness: Brightness.light, child: child!),
            home: Scaffold(
              body: ChatPane(
                channelName: 'Lobby',
                messages: const [],
                scope: ChatScope.channel,
                canSendChannel: true,
                busy: false,
                recipients: const [],
                recipientUid: null,
                onRecipientChanged: (_) {},
                onScopeChanged: (_) {},
                onSend: (_) async => true,
                onPickImage: () async => null,
              ),
            ),
          ),
        ),
      );

      final capsuleFinder = find.byKey(const ValueKey('chat-composer-ai-aura'));
      final fieldFinder = find.byKey(const ValueKey('chat-composer-field'));
      final field = tester.widget<TextField>(fieldFinder);
      expect(field.decoration?.isCollapsed, isTrue);
      expect(field.style?.leadingDistribution, TextLeadingDistribution.even);
      final padding = field.decoration!.contentPadding!.resolve(
        TextDirection.ltr,
      );
      expect(padding.top, closeTo(padding.bottom, 0.01));
      expect(tester.getRect(capsuleFinder).height, closeTo(48.0, 0.5));
    },
  );

  testWidgets(
    'paste shortcut in composer attaches image, blocks rejected image paste, and falls back to text paste',
    (tester) async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'Clipboard.getData') {
              return <String, dynamic>{'text': 'pasted text'};
            }
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null),
      );

      var pasteCalls = 0;
      ChatImagePasteResult nextPaste = (handled: true, image: _picked());
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          locale: const Locale('zh'),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (context, child) =>
              PrismRootScope(brightness: Brightness.light, child: child!),
          home: Scaffold(
            body: ChatPane(
              channelName: 'Lobby',
              messages: const [],
              scope: ChatScope.channel,
              canSendChannel: true,
              busy: false,
              recipients: const [],
              recipientUid: null,
              onRecipientChanged: (_) {},
              onScopeChanged: (_) {},
              onSend: (_) async => true,
              onPasteImage: () async {
                pasteCalls++;
                return nextPaste;
              },
            ),
          ),
        ),
      );

      final field = find.byType(TextField);
      await tester.tap(field);
      await tester.pump();

      final modifier =
          defaultTargetPlatform == TargetPlatform.macOS ||
              defaultTargetPlatform == TargetPlatform.iOS
          ? LogicalKeyboardKey.metaLeft
          : LogicalKeyboardKey.controlLeft;

      Future<void> triggerPaste() async {
        await tester.sendKeyDownEvent(modifier);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
        await tester.sendKeyUpEvent(modifier);
        await tester.pumpAndSettle();
      }

      // 剪贴板有图片且允许粘贴：直接进入预览，不粘贴文本。
      await triggerPaste();
      expect(pasteCalls, 1);
      expect(find.text('picked.png'), findsOneWidget);
      expect(tester.widget<TextField>(field).controller!.text, '');

      // 移除预览后输入框保持焦点；模拟图床未配置导致被拒绝（handled: true, image: null）：不回退粘贴文本。
      await tester.tap(find.byIcon(Icons.close_rounded));
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(field).focusNode!.hasFocus, isTrue);
      nextPaste = (handled: true, image: null);
      await triggerPaste();
      expect(pasteCalls, 2);
      expect(find.text('picked.png'), findsNothing);
      expect(tester.widget<TextField>(field).controller!.text, '');

      // 剪贴板无图片（handled: false）：回退执行正常文本粘贴。
      nextPaste = (handled: false, image: null);
      await triggerPaste();
      expect(pasteCalls, 3);
      expect(tester.widget<TextField>(field).controller!.text, 'pasted text');
    },
  );

  test('formatChatMessagesForCopy formats plain bodies without prefixes and handles TS6 attachments', () {
    ChatMessage msg(String from, String text, DateTime at) => ChatMessage(
      from: from,
      fromUid: from.toLowerCase(),
      fromId: 1,
      text: text,
      at: at,
      scope: ChatScope.channel,
      targetId: 5,
    );

    expect(formatChatMessagesForCopy(const []), '');
    expect(
      formatChatMessagesForCopy([
        msg('Alice', '  晚上打一把吗  ', DateTime(2026, 11, 25, 14, 2)),
      ]),
      '晚上打一把吗',
    );

    final combined = formatChatMessagesForCopy([
      msg('Alice', '晚上打一把吗', DateTime(2026, 11, 25, 14, 2)),
      msg('Bob', '行\n等我十分钟', DateTime(2026, 11, 25, 14, 3)),
      msg(
        'Carol',
        '{"msg_type":"ts.file.myts","file_id":"abc","file_name":"shot.png","file_size":1024,"body":"截图"}',
        DateTime(2026, 11, 25, 14, 5),
      ),
      msg(
        'Dave',
        '{"msg_type":"ts.file.myts","file_id":"def","file_name":"plain.png","file_size":512,"body":""}',
        DateTime(2026, 11, 25, 14, 6),
      ),
    ]);
    expect(combined, '晚上打一把吗\n行\n等我十分钟\n[shot.png] 截图\n[plain.png]');
  });

  test('formatChatSelectionForCopy omits prefix for single message and adds prefix across multiple messages', () {
    ChatMessage msg(String from, String text, DateTime at) => ChatMessage(
      from: from,
      fromUid: from.toLowerCase(),
      fromId: 1,
      text: text,
      at: at,
      scope: ChatScope.channel,
      targetId: 5,
    );

    expect(formatChatSelectionForCopy(const []), '');
    expect(
      formatChatSelectionForCopy([
        (
          message: msg('Alice', '晚上打一把吗', DateTime(2026, 11, 25, 14, 2)),
          text: '打一把',
        ),
      ]),
      '打一把',
    );

    final sameDay = formatChatSelectionForCopy([
      (
        message: msg('Alice', '晚上打一把吗', DateTime(2026, 11, 25, 14, 2)),
        text: '打一把吗',
      ),
      (
        message: msg('Bob', '行\n等我十分钟', DateTime(2026, 11, 25, 14, 3)),
        text: '行\n等我十分钟',
      ),
    ]);
    expect(sameDay, '14:02 Alice: 打一把吗\n14:03 Bob:\n行\n等我十分钟');

    final multiDay = formatChatSelectionForCopy([
      (message: msg('Alice', '昨天', DateTime(2026, 11, 24, 23, 58)), text: '昨天'),
      (message: msg('Bob', '今天', DateTime(2026, 11, 25, 0, 2)), text: '今天'),
    ]);
    expect(multiDay, '11-24 23:58 Alice: 昨天\n11-25 00:02 Bob: 今天');

    final multiYear = formatChatSelectionForCopy([
      (message: msg('Alice', '去年', DateTime(2025, 12, 31, 23, 59)), text: '去年'),
      (message: msg('Bob', '新年', DateTime(2026, 1, 1, 0, 1)), text: '新年'),
    ]);
    expect(multiYear, '2025-12-31 23:59 Alice: 去年\n2026-01-01 00:01 Bob: 新年');
  });

  test('formatChatMessageForQuote generates Markdown blockquotes and handles nested quotes, code blocks, and media', () {
    ChatMessage msg(String from, String text) => ChatMessage(
      from: from,
      fromUid: from.toLowerCase(),
      fromId: 1,
      text: text,
      at: DateTime(2026, 11, 25, 14, 2),
      scope: ChatScope.channel,
      targetId: 5,
    );

    expect(
      formatChatMessageForQuote(msg('Alice', '晚上打一把吗')),
      '> **Alice**: 晚上打一把吗\n\n',
    );
    expect(
      formatChatMessageForQuote(msg('Alice', '第一段\n\n第二段')),
      '> **Alice**:\n> 第一段\n>\n> 第二段\n\n',
    );
    expect(
      formatChatMessageForQuote(msg('a_b*c[1]', 'hi')),
      '> **a\\_b\\*c\\[1\\]**: hi\n\n',
    );
    expect(
      formatChatMessageForQuote(msg('Bob', '> **Alice**: 之前的话\n\n我同意')),
      '> **Bob**: 我同意\n\n',
    );
    expect(
      formatChatMessageForQuote(msg('Bob', '第一段\n\n> 旧引用\n\n第二段')),
      '> **Bob**:\n> 第一段\n>\n> 第二段\n\n',
    );
    expect(
      formatChatMessageForQuote(msg('Bob', '> **Alice**: 原话')),
      '> **Bob**: **Alice**: 原话\n\n',
    );
    expect(
      formatChatMessageForQuote(msg('Bob', '```sh\n> out.txt\n```')),
      '> **Bob**:\n> ```sh\n> > out.txt\n> ```\n\n',
    );
    expect(
      formatChatMessageForQuote(
        msg(
          'Carol',
          '{"msg_type":"ts.file.myts","file_id":"abc","file_name":"shot.png","file_size":1024,"body":"截图"}',
        ),
      ),
      '> **Carol**: [shot.png] 截图\n\n',
    );
    expect(
      formatChatMessageForQuote(
        msg('Carol', '![](<https://img.example.com/a.png>)'),
      ),
      '> **Carol**: ![](<https://img.example.com/a.png>)\n\n',
    );
  });

  testWidgets(
    'chat feed copies single and multi-selected messages without prefixes and quotes into composer',
    (tester) async {
      String? copied;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'Clipboard.setData') {
              copied = (call.arguments as Map)['text'] as String?;
            }
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null),
      );

      var copyNoticeCount = 0;
      final messages = [
        ChatMessage(
          from: 'Alice',
          fromUid: 'alice',
          fromId: 2,
          text: 'first line',
          at: DateTime(2026, 11, 25, 14, 2),
          scope: ChatScope.channel,
          targetId: 5,
        ),
        ChatMessage(
          from: 'Bob',
          fromUid: 'bob',
          fromId: 3,
          text: 'middle line 1\nmiddle line 2',
          at: DateTime(2026, 11, 25, 14, 3),
          scope: ChatScope.channel,
          targetId: 5,
        ),
        ChatMessage(
          from: 'Carol',
          fromUid: 'carol',
          fromId: 4,
          text: 'third line',
          at: DateTime(2026, 11, 25, 14, 4),
          scope: ChatScope.channel,
          targetId: 5,
        ),
      ];

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          locale: const Locale('zh'),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (context, child) =>
              PrismRootScope(brightness: Brightness.light, child: child!),
          home: Scaffold(
            body: ChatPane(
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
              onMessagesCopied: () => copyNoticeCount++,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 聊天列表由统一的 prism_ui SelectionArea 托管，消息正文不各自隔离 SelectableText。
      final selectionAreaFinder = find.byType(SelectionArea);
      expect(selectionAreaFinder, findsOneWidget);
      expect(
        tester.widget<SelectionArea>(selectionAreaFinder).contextMenuBuilder,
        TextSelectionMenu.selectableRegion,
      );
      for (final widget in tester.widgetList<MessageContent>(
        find.byType(MessageContent),
      )) {
        expect(widget.selectable, isFalse);
      }

      // 单条消息菜单顺序为 复制 / 引用 / 多选，单条复制不含前缀。
      await tester.tap(find.text('third line'), buttons: kSecondaryMouseButton);
      await tester.pumpAndSettle();
      final copyTop = tester.getTopLeft(find.text(_zh.commonCopy)).dy;
      final quoteTop = tester.getTopLeft(find.text(_zh.chatQuote)).dy;
      final selectTop = tester.getTopLeft(find.text(_zh.chatSelectMessages)).dy;
      expect(copyTop, lessThan(quoteTop));
      expect(quoteTop, lessThan(selectTop));

      await tester.tap(find.text(_zh.commonCopy));
      await tester.pumpAndSettle();
      expect(copied, 'third line');
      expect(copyNoticeCount, 1);

      // 进入多选勾选多条，复制按时间顺序拼接纯正文（不含前缀）。
      await tester.tap(find.text('third line'), buttons: kSecondaryMouseButton);
      await tester.pumpAndSettle();
      await tester.tap(find.text(_zh.chatSelectMessages));
      await tester.pumpAndSettle();
      final selectedCount = find.byKey(const ValueKey('chat-selected-count'));
      expect(tester.widget<Text>(selectedCount).data, contains('1'));
      expect(find.text(_zh.chatQuote), findsNothing);

      await tester.tap(find.text('first line'));
      await tester.pumpAndSettle();
      expect(tester.widget<Text>(selectedCount).data, contains('2'));

      await tester.tap(find.byKey(const ValueKey('chat-selected-copy')));
      await tester.pumpAndSettle();

      expect(copied, 'first line\nthird line');
      expect(copyNoticeCount, 2);
      expect(selectedCount, findsNothing);

      // 点击「引用」自动填充 Markdown 引用并聚焦输入框。
      await tester.tap(find.text('first line'), buttons: kSecondaryMouseButton);
      await tester.pumpAndSettle();
      await tester.tap(find.text(_zh.chatQuote));
      await tester.pumpAndSettle();

      final field = tester.widget<TextField>(find.byType(TextField).last);
      expect(field.controller!.text, '> **Alice**: first line\n\n');
      expect(
        field.controller!.selection,
        const TextSelection.collapsed(
          offset: '> **Alice**: first line\n\n'.length,
        ),
      );
      expect(field.focusNode!.hasFocus, isTrue);

      // 输入框已有草稿时把引用插在最前面并保留原草稿。
      await tester.enterText(find.byType(TextField).last, '我觉得可以');
      await tester.pumpAndSettle();
      await tester.tap(
        find.textContaining('middle line 1'),
        buttons: kSecondaryMouseButton,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(_zh.chatQuote));
      await tester.pumpAndSettle();

      const expectedWithDraft =
          '> **Bob**:\n> middle line 1\n> middle line 2\n\n我觉得可以';
      expect(field.controller!.text, expectedWithDraft);
      expect(
        field.controller!.selection,
        const TextSelection.collapsed(offset: expectedWithDraft.length),
      );
    },
  );

  testWidgets(
    'desktop right-click on selected chat header opens prism_ui PopupMenu',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          locale: const Locale('zh'),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (context, child) =>
              PrismRootScope(brightness: Brightness.light, child: child!),
          home: Scaffold(
            body: ChatPane(
              channelName: 'Lobby',
              description: 'Channel introduction',
              messages: const [],
              scope: ChatScope.channel,
              canSendChannel: true,
              busy: false,
              recipients: const [],
              recipientUid: null,
              onRecipientChanged: (_) {},
              onScopeChanged: (_) {},
              onSend: (_) async => true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final introFinder = find.text('Channel introduction');
      expect(introFinder, findsOneWidget);
      final rect = tester.getRect(introFinder);

      await _dragSelectMouse(
        tester,
        Offset(rect.left + 4, rect.center.dy),
        Offset(rect.right - 4, rect.center.dy),
      );

      final secondary = await tester.createGesture(
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await secondary.down(rect.center);
      await secondary.up();
      await tester.pumpAndSettle();

      expect(find.byType(PopupMenu), findsOneWidget);
      expect(find.byType(AdaptiveTextSelectionToolbar), findsNothing);
      expect(find.text(_zh.commonCopy), findsOneWidget);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  testWidgets(
    'mouse drag selection omits prefix within one message and adds prefixes across multiple messages',
    (tester) async {
      String? copied;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'Clipboard.setData') {
              copied = (call.arguments as Map)['text'] as String?;
            }
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null),
      );

      final messages = [
        ChatMessage(
          from: 'Alice',
          fromUid: 'alice',
          fromId: 2,
          text: 'hello world',
          at: DateTime(2026, 11, 25, 14, 2),
          scope: ChatScope.channel,
          targetId: 5,
        ),
        ChatMessage(
          from: 'Bob',
          fromUid: 'bob',
          fromId: 3,
          text: 'second message',
          at: DateTime(2026, 11, 25, 14, 3),
          scope: ChatScope.channel,
          targetId: 5,
        ),
      ];

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          locale: const Locale('zh'),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (context, child) =>
              PrismRootScope(brightness: Brightness.light, child: child!),
          home: Scaffold(
            body: ChatPane(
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
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      Future<void> triggerCopyShortcut() async {
        final isApple =
            defaultTargetPlatform == TargetPlatform.macOS ||
            defaultTargetPlatform == TargetPlatform.iOS;
        final modifier = isApple
            ? LogicalKeyboardKey.metaLeft
            : LogicalKeyboardKey.controlLeft;
        await tester.sendKeyDownEvent(modifier);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.keyC);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.keyC);
        await tester.sendKeyUpEvent(modifier);
        await tester.pumpAndSettle();
      }

      // 鼠标在单条消息内拖选（从头部附近拉到正文末尾）：不选中昵称/时间，不加前缀。
      final firstHeaderRect = tester.getRect(find.text('Alice'));
      final firstBodyRect = tester.getRect(find.text('hello world'));
      // Focus the SelectableRegion before starting the drag; wait past the
      // double-tap window so the drag begins with consecutiveTapCount == 1.
      await tester.tapAt(firstHeaderRect.centerLeft);
      await tester.pump(const Duration(milliseconds: 500));
      await _dragSelectMouse(
        tester,
        firstHeaderRect.centerLeft,
        firstBodyRect.centerRight + const Offset(20, 0),
      );

      await triggerCopyShortcut();
      expect(copied, 'hello world');

      // 鼠标跨两条消息拖选：按各条实际拖选片段添加时间与昵称前缀，不重复消息头。
      final secondBodyRect = tester.getRect(find.text('second message'));
      await _dragSelectMouse(
        tester,
        Offset(firstBodyRect.center.dx, firstBodyRect.center.dy),
        Offset(secondBodyRect.center.dx, secondBodyRect.center.dy),
      );

      copied = null;
      await triggerCopyShortcut();
      expect(copied, isNotNull);
      expect(copied, startsWith('14:02 Alice: '));
      expect(copied, contains('\n14:03 Bob: '));
      expect(copied, isNot(contains('Bob14:03')));
      expect(copied, isNot(contains('Bob\n14:03')));

      final shortcutResult = copied!;
      copied = null;
      await tester.tap(
        find.text('second message'),
        buttons: kSecondaryMouseButton,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(_zh.commonCopy));
      await tester.pumpAndSettle();
      expect(copied, shortcutResult);
    },
  );

  testWidgets('quote action is hidden when composer cannot send', (
    tester,
  ) async {
    final messages = [
      ChatMessage(
        from: 'Alice',
        fromUid: 'alice',
        fromId: 2,
        text: 'read only message',
        at: DateTime(2026, 11, 25, 14, 2),
        scope: ChatScope.channel,
        targetId: 5,
      ),
    ];

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        locale: const Locale('zh'),
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) =>
            PrismRootScope(brightness: Brightness.light, child: child!),
        home: Scaffold(
          body: ChatPane(
            channelName: 'Lobby',
            messages: messages,
            scope: ChatScope.channel,
            canSendChannel: false,
            busy: false,
            recipients: const [],
            recipientUid: null,
            onRecipientChanged: (_) {},
            onScopeChanged: (_) {},
            onSend: (_) async => true,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.text('read only message'),
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();

    expect(find.text(_zh.commonCopy), findsOneWidget);
    expect(find.text(_zh.chatSelectMessages), findsOneWidget);
    expect(find.text(_zh.chatQuote), findsNothing);
  });

  testWidgets(
    'touch long-press quote switches compact voice bar back to text input and focuses composer',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final messages = [
        ChatMessage(
          from: 'Alice',
          fromUid: 'alice',
          fromId: 2,
          text: 'touch quote target',
          at: DateTime(2026, 11, 25, 14, 2),
          scope: ChatScope.channel,
          targetId: 5,
        ),
      ];

      await tester.pumpWidget(
        ProviderScope(
          overrides: [sessionViewProvider.overrideWith(_CompactPttSession.new)],
          child: MaterialApp(
            theme: buildAppTheme(Brightness.light),
            locale: const Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) =>
                PrismRootScope(brightness: Brightness.light, child: child!),
            home: Scaffold(
              body: ChatPane(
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
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // PTT 模式下移动端底部栏默认处于语音控制栏，未渲染文本输入框。
      expect(find.byType(TextField), findsNothing);

      final targetCenter = tester.getCenter(find.text('touch quote target'));
      final gesture = await tester.startGesture(
        targetCenter,
        kind: PointerDeviceKind.touch,
      );
      await tester.pump(const Duration(milliseconds: 600));
      await gesture.up();
      await tester.pumpAndSettle();

      await tester.tap(find.text(_zh.chatQuote));
      await tester.pumpAndSettle();

      final field = tester.widget<TextField>(find.byType(TextField).last);
      expect(field.controller!.text, '> **Alice**: touch quote target\n\n');
      expect(field.focusNode!.hasFocus, isTrue);
    },
  );

  testWidgets(
    'slash command panel supports ArrowDown, ArrowUp, Tab, Enter without sending, and Escape dismissal',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final sent = <String>[];
      const bot = ClientView(
        id: 10,
        uid: 'bot-uid',
        nickname: 'MusicBot',
        channelId: 5,
        clientType: ClientType.bot,
        botCommandPrefix: '/',
        botCommands: [
          BotCommandView(name: 'play', args: '<url>', desc: 'Play audio'),
          BotCommandView(name: 'pause', args: '', desc: 'Pause audio'),
          BotCommandView(name: 'ping', args: '', desc: 'Check latency'),
        ],
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          locale: const Locale('zh'),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (context, child) =>
              PrismRootScope(brightness: Brightness.light, child: child!),
          home: Scaffold(
            body: ChatPane(
              channelId: 5,
              channelName: 'Lobby',
              messages: const [],
              scope: ChatScope.channel,
              canSendChannel: true,
              busy: false,
              selfClientId: 1,
              selfChannelId: 5,
              recipients: const [bot],
              recipientUid: null,
              onRecipientChanged: (_) {},
              onScopeChanged: (_) {},
              onSend: (text) async {
                sent.add(text);
                return true;
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final fieldFinder = find.byType(TextField);
      await tester.tap(fieldFinder);
      await tester.enterText(fieldFinder, '/p');
      await tester.pumpAndSettle();

      expect(find.text('/play'), findsOneWidget);
      expect(find.text('/pause'), findsOneWidget);
      expect(find.text('/ping'), findsOneWidget);

      // Move down to /pause, up back to /play, down twice to /ping, then Enter inserts without sending.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();

      final field = tester.widget<TextField>(fieldFinder);
      expect(field.controller!.text, equals('/ping '));
      expect(sent, isEmpty);

      // Test Tab completion and Escape dismissal.
      await tester.enterText(fieldFinder, '/pa');
      await tester.pumpAndSettle();
      expect(find.text('/pause'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('/pause'), findsNothing);

      // Changing token reopens panel; Tab inserts selected command without sending.
      await tester.enterText(fieldFinder, '/p');
      await tester.pumpAndSettle();
      expect(find.text('/play'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      expect(field.controller!.text, equals('/play '));
      expect(sent, isEmpty);
    },
  );

  testWidgets(
    'member @ mention autocomplete works with keyboard and tap on desktop and compact, and respects IME composing',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final sent = <String>[];
      const recipients = [
        ClientView(id: 2, uid: 'u2', nickname: 'AlanOther', channelId: 9),
        ClientView(id: 3, uid: 'u3', nickname: 'Alice', channelId: 5),
      ];

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          locale: const Locale('zh'),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (context, child) =>
              PrismRootScope(brightness: Brightness.light, child: child!),
          home: Scaffold(
            body: ChatPane(
              channelId: 5,
              channelName: 'Lobby',
              messages: const [],
              scope: ChatScope.channel,
              canSendChannel: true,
              busy: false,
              selfClientId: 1,
              selfChannelId: 5,
              recipients: recipients,
              recipientUid: null,
              onRecipientChanged: (_) {},
              onScopeChanged: (_) {},
              onSend: (text) async {
                sent.add(text);
                return true;
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final fieldFinder = find.byType(TextField);
      await tester.tap(fieldFinder);
      final field = tester.widget<TextField>(fieldFinder);
      field.controller!.value = const TextEditingValue(
        text: 'hi @al',
        selection: TextSelection.collapsed(offset: 6),
      );
      await tester.pumpAndSettle();

      expect(find.text('@Alice'), findsOneWidget);
      expect(find.text('@AlanOther'), findsOneWidget);
      // Same-channel Alice must appear above AlanOther.
      expect(
        tester.getTopLeft(find.text('@Alice')).dy,
        lessThan(tester.getTopLeft(find.text('@AlanOther')).dy),
      );

      // IME composing suppresses autocomplete and leaves Enter alone.
      field.controller!.value = const TextEditingValue(
        text: 'hi @al',
        selection: TextSelection.collapsed(offset: 6),
        composing: TextRange(start: 3, end: 6),
      );
      await tester.pumpAndSettle();
      expect(find.text('@Alice'), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(sent, isEmpty);

      // Clear composing and pick AlanOther via ArrowDown + Enter.
      field.controller!.value = const TextEditingValue(
        text: 'hi @al',
        selection: TextSelection.collapsed(offset: 6),
      );
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(field.controller!.text, equals('hi @AlanOther '));
      expect(sent, isEmpty);

      // Tap selection also works on compact layout.
      tester.view.physicalSize = const Size(390, 844);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sessionViewProvider.overrideWith(_CompactTextSession.new),
          ],
          child: MaterialApp(
            theme: buildAppTheme(Brightness.light),
            locale: const Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) =>
                PrismRootScope(brightness: Brightness.light, child: child!),
            home: Scaffold(
              body: ChatPane(
                channelId: 5,
                channelName: 'Lobby',
                messages: const [],
                scope: ChatScope.channel,
                canSendChannel: true,
                busy: false,
                selfClientId: 1,
                selfChannelId: 5,
                recipients: recipients,
                recipientUid: null,
                onRecipientChanged: (_) {},
                onScopeChanged: (_) {},
                onSend: (text) async {
                  sent.add(text);
                  return true;
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final compactField = tester.widget<TextField>(
        find.byType(TextField).last,
      );
      await tester.tap(find.byType(TextField).last);
      compactField.controller!.value = const TextEditingValue(
        text: 'yo @al',
        selection: TextSelection.collapsed(offset: 6),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('@Alice'));
      await tester.pumpAndSettle();
      expect(compactField.controller!.text, equals('yo @Alice '));
      expect(sent, isEmpty);
    },
  );

  testWidgets(
    'scrolling up shows back-to-bottom pill, counts incoming unread messages, and scrolls back on tap',
    (tester) async {
      tester.view.physicalSize = const Size(1000, 600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final initial = [
        for (var i = 0; i < 40; i++)
          ChatMessage(
            from: 'Alice',
            fromUid: 'alice',
            fromId: 2,
            text: 'Line $i',
            at: DateTime(2026, 1, 1, 12, i),
            scope: ChatScope.channel,
            targetId: 5,
          ),
      ];

      Widget buildPane(List<ChatMessage> msgs) => MaterialApp(
        theme: buildAppTheme(Brightness.light),
        locale: const Locale('zh'),
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) =>
            PrismRootScope(brightness: Brightness.light, child: child!),
        home: Scaffold(
          body: ChatPane(
            channelId: 5,
            channelName: 'Lobby',
            messages: msgs,
            scope: ChatScope.channel,
            canSendChannel: true,
            busy: false,
            recipients: const [],
            recipientUid: null,
            onRecipientChanged: (_) {},
            onScopeChanged: (_) {},
            onSend: (_) async => true,
          ),
        ),
      );

      await tester.pumpWidget(buildPane(initial));
      await tester.pumpAndSettle();
      final scrollPill = find.byKey(const ValueKey('chat-scroll-pill'));
      expect(scrollPill, findsNothing);

      final scrollable = tester.state<ScrollableState>(
        find.descendant(
          of: find.byType(CustomScrollView),
          matching: find.byType(Scrollable),
        ),
      );
      await tester.drag(find.byType(CustomScrollView), const Offset(0, 600));
      await tester.pumpAndSettle();
      expect(scrollable.position.extentAfter, greaterThan(160));
      expect(scrollPill, findsOneWidget);
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('chat-scroll-pill-label')))
            .data,
        _zh.chatBackToBottom,
      );

      final updated = [
        ...initial,
        ChatMessage(
          from: 'Bob',
          fromUid: 'bob',
          fromId: 3,
          text: 'Incoming 1',
          at: DateTime(2026, 1, 1, 13, 0),
          scope: ChatScope.channel,
          targetId: 5,
        ),
        ChatMessage(
          from: 'Bob',
          fromUid: 'bob',
          fromId: 3,
          text: 'Incoming 2',
          at: DateTime(2026, 1, 1, 13, 1),
          scope: ChatScope.channel,
          targetId: 5,
        ),
      ];
      await tester.pumpWidget(buildPane(updated));
      await tester.pumpAndSettle();
      final pillLabel = find.byKey(const ValueKey('chat-scroll-pill-label'));
      expect(tester.widget<Text>(pillLabel).data, contains('2'));

      await tester.tap(scrollPill);
      await tester.pumpAndSettle();
      expect(scrollable.position.extentAfter, lessThan(2));
      expect(scrollPill, findsNothing);
    },
  );

  testWidgets(
    'scrolling near top triggers onLoadOlderHistory once and prepending preserves anchor',
    (tester) async {
      tester.view.physicalSize = const Size(1000, 600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      var loadCalls = 0;
      List<ChatMessage> makeMsgs(int start, int count) => [
        for (var i = start; i < start + count; i++)
          ChatMessage(
            from: 'Alice',
            fromUid: 'alice',
            fromId: 2,
            text: 'History item $i',
            at: DateTime(2026, 1, 1, 10, i % 60),
            scope: ChatScope.channel,
            targetId: 5,
            historyCursor: i + 1,
          ),
      ];

      final initial = makeMsgs(50, 40);
      Widget buildPane({
        required List<ChatMessage> msgs,
        required bool hasMore,
        required bool loading,
      }) => MaterialApp(
        theme: buildAppTheme(Brightness.light),
        locale: const Locale('zh'),
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) =>
            PrismRootScope(brightness: Brightness.light, child: child!),
        home: Scaffold(
          body: ChatPane(
            channelId: 5,
            channelName: 'Lobby',
            messages: msgs,
            scope: ChatScope.channel,
            canSendChannel: true,
            busy: false,
            hasMoreHistory: hasMore,
            loadingOlderHistory: loading,
            onLoadOlderHistory: () => loadCalls++,
            recipients: const [],
            recipientUid: null,
            onRecipientChanged: (_) {},
            onScopeChanged: (_) {},
            onSend: (_) async => true,
          ),
        ),
      );

      await tester.pumpWidget(
        buildPane(msgs: initial, hasMore: true, loading: false),
      );
      await tester.pumpAndSettle();

      final scrollable = tester.state<ScrollableState>(
        find.descendant(
          of: find.byType(CustomScrollView),
          matching: find.byType(Scrollable),
        ),
      );
      scrollable.position.jumpTo(80);
      await tester.pumpAndSettle();
      expect(loadCalls, equals(1));

      // Re-entry while loadingOlderHistory is true must be suppressed.
      await tester.pumpWidget(
        buildPane(msgs: initial, hasMore: true, loading: true),
      );
      await tester.pump();
      scrollable.position.jumpTo(20);
      await tester.pump();
      expect(loadCalls, equals(1));

      // Prepending 20 older messages keeps the reader away from bottom and away from index 0.
      final prepended = [...makeMsgs(30, 20), ...initial];
      await tester.pumpWidget(
        buildPane(msgs: prepended, hasMore: true, loading: false),
      );
      await tester.pumpAndSettle();
      expect(scrollable.position.pixels, greaterThan(400));
      expect(scrollable.position.extentAfter, greaterThan(400));
    },
  );

  testWidgets(
    'in-conversation search opens via Cmd/Ctrl+F, jumps and highlights without breaking markdown links, and closes on Esc',
    (tester) async {
      tester.view.physicalSize = const Size(1000, 600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final messages = [
        for (var i = 0; i < 30; i++)
          ChatMessage(
            from: 'Alice',
            fromUid: 'alice',
            fromId: 2,
            text: switch (i) {
              2 => 'First alpha [docs](https://example.com) and <color hex="#ff0000">alpha</color>',
              25 => 'Second alpha match here',
              _ => 'Filler line $i',
            },
            at: DateTime(2026, 1, 1, 12, i),
            scope: ChatScope.channel,
            targetId: 5,
          ),
      ];

      var searchOpen = false;
      var searchQuery = '';
      var matches = (current: 0, total: 0);
      var step = (seq: 0, previous: false);
      late StateSetter updateState;

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          locale: const Locale('zh'),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (context, child) =>
              PrismRootScope(brightness: Brightness.light, child: child!),
          home: StatefulBuilder(
            builder: (context, setState) {
              updateState = setState;
              return app_scaffold.Scaffold(
                showBackButton: false,
                floatingHeader: false,
                toolbarHeight: Sizes.header,
                title: 'Lobby',
                searchState: app_scaffold.AppBarSearchState(
                  hintText: _zh.chatSearchHint,
                  semanticLabel: _zh.chatSearchMessages,
                  textFieldKey: const ValueKey('chat-search-field'),
                  onOpen: () => updateState(() => searchOpen = true),
                  onClose: () => updateState(() {
                    searchOpen = false;
                    searchQuery = '';
                    matches = (current: 0, total: 0);
                  }),
                  onSearch: (q) => updateState(() {
                    searchOpen = true;
                    searchQuery = q;
                  }),
                  onSubmitted: () => updateState(() {
                    step = (
                      seq: step.seq + 1,
                      previous: HardwareKeyboard.instance.isShiftPressed,
                    );
                  }),
                  trailing: searchQuery.trim().isEmpty
                      ? null
                      : Text(
                          _zh.chatSearchMatchCount(
                            matches.total == 0 ? 0 : matches.current,
                            matches.total,
                          ),
                          key: const ValueKey('chat-search-match-count'),
                        ),
                ),
                searchActions: [
                  app_scaffold.barActionData(
                    glyph: AppGlyphs.chevronUp,
                    semanticLabel: _zh.chatSearchPrevious,
                    onPressed: matches.total == 0
                        ? null
                        : () => updateState(() {
                            step = (seq: step.seq + 1, previous: true);
                          }),
                  ),
                  app_scaffold.barActionData(
                    glyph: Glyphs.chevronDown,
                    semanticLabel: _zh.chatSearchNext,
                    onPressed: matches.total == 0
                        ? null
                        : () => updateState(() {
                            step = (seq: step.seq + 1, previous: false);
                          }),
                  ),
                ],
                body: Builder(
                  builder: (context) => Padding(
                    padding: EdgeInsets.only(top: context.appBarInset),
                    child: ChatPane(
                      channelId: 5,
                      channelName: 'Lobby',
                      messages: messages,
                      scope: ChatScope.channel,
                      canSendChannel: true,
                      busy: false,
                      hasMoreHistory: true,
                      onLoadOlderHistory: () {},
                      searchOpen: searchOpen,
                      searchQuery: searchQuery,
                      searchStep: step,
                      onSearchMatchStateChanged: (next) {
                        if (matches != next) {
                          updateState(() => matches = next);
                        }
                      },
                      recipients: const [],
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
        ),
      );
      await tester.pumpAndSettle();

      // Focus composer and press platform Cmd/Ctrl+F.
      final modifier =
          defaultTargetPlatform == TargetPlatform.macOS ||
              defaultTargetPlatform == TargetPlatform.iOS
          ? LogicalKeyboardKey.metaLeft
          : LogicalKeyboardKey.controlLeft;
      await tester.tap(find.byType(TextField).first);
      await tester.pump();
      await tester.sendKeyDownEvent(modifier);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tester.sendKeyUpEvent(modifier);
      await tester.pumpAndSettle();

      final searchField = find.byKey(const ValueKey('chat-search-field'));
      expect(searchField, findsOneWidget);

      await tester.enterText(searchField, 'alpha');
      await tester.pumpAndSettle();
      final matchCount = find.byKey(const ValueKey('chat-search-match-count'));
      final firstMatchText = tester.widget<Text>(matchCount).data!;
      expect(firstMatchText, allOf(contains('1'), contains('2')));

      // Jump to second match (index 25 -> message 2) and wrap back to first (index 2).
      await tester.tap(find.bySemanticsLabel(_zh.chatSearchNext));
      await tester.pumpAndSettle();
      final secondMatchText = tester.widget<Text>(matchCount).data!;
      expect(secondMatchText, isNot(firstMatchText));
      expect(secondMatchText, contains('2'));
      expect(find.textContaining('Second alpha match here'), findsOneWidget);

      await tester.tap(find.bySemanticsLabel(_zh.chatSearchPrevious));
      await tester.pumpAndSettle();
      expect(tester.widget<Text>(matchCount).data, firstMatchText);
      expect(find.textContaining('docs'), findsOneWidget);

      // Scroll to top of message list to confirm inline load-older button appears during active search.
      await tester.drag(find.byType(CustomScrollView), const Offset(0, 2000));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('chat-load-older')), findsOneWidget);

      // Escape closes search bar.
      await tester.tap(searchField);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(searchField, findsNothing);
    },
  );

  testWidgets(
    'tsclaw composer aura activates via prefix completion, @mention, and direct standby/active/thinking on wide and compact bars',
    (tester) async {
      const tsclaw = ClientView(
        id: 20,
        nickname: 'TSClaw',
        uid: 'tsclaw-uid',
        channelId: 5,
        clientType: ClientType.bot,
        appName: 'TeamSpeakClaw',
        capabilities: ['chat:slash_commands'],
        botCommandPrefix: '!claw',
      );
      const remoteClaw = ClientView(
        id: 21,
        nickname: 'RemoteClaw',
        uid: 'remote-claw-uid',
        channelId: 9,
        clientType: ClientType.bot,
        appName: 'TeamSpeakClaw',
        capabilities: ['chat:slash_commands'],
        botCommandPrefix: '!remote',
      );
      const musicBot = ClientView(
        id: 22,
        nickname: 'MusicBot',
        uid: 'music-uid',
        channelId: 5,
        clientType: ClientType.bot,
        appName: 'MusicBot',
        botCommandPrefix: '!',
        botCommands: [BotCommandView(name: 'play', args: '', desc: '')],
      );

      AiComposerAuraMode currentAuraMode() => tester
          .widget<AiComposerAura>(
            find.byKey(const ValueKey('chat-composer-ai-aura')),
          )
          .mode;

      Widget buildPane({
        required ChatScope scope,
        String? recipientUid,
        int? recipientId,
        bool canSendChannel = true,
        List<TypingPeerView> typingPeers = const [],
      }) => ProviderScope(
        overrides: [sessionViewProvider.overrideWith(_CompactTextSession.new)],
        child: MaterialApp(
          theme: buildAppTheme(Brightness.dark),
          locale: const Locale('zh'),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (context, child) =>
              PrismRootScope(brightness: Brightness.dark, child: child!),
          home: Scaffold(
            body: ChatPane(
              channelId: 5,
              channelName: 'Lobby',
              messages: const [],
              scope: scope,
              canSendChannel: canSendChannel,
              busy: false,
              selfClientId: 1,
              selfChannelId: 5,
              recipients: const [tsclaw, remoteClaw, musicBot],
              recipientUid: recipientUid,
              recipientId: recipientId,
              typingPeers: typingPeers,
              onRecipientChanged: (_) {},
              onScopeChanged: (_) {},
              onSend: (_) async => true,
            ),
          ),
        ),
      );

      // 1. Wide desktop channel chat: partial "!" shows "!claw" with sparkle, tap completes and lights aura.
      tester.view.physicalSize = const Size(960, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(buildPane(scope: ChatScope.channel));
      await tester.pumpAndSettle();
      expect(currentAuraMode(), AiComposerAuraMode.off);

      final field = find.byKey(const ValueKey('chat-composer-field'));
      await tester.enterText(field, '!c');
      await tester.pump();
      expect(find.text('!claw'), findsOneWidget);
      expect(find.byType(AiClientBadge), findsOneWidget);
      expect(currentAuraMode(), AiComposerAuraMode.off);

      await tester.tap(find.text('!claw'));
      await tester.pump(const Duration(milliseconds: 32));
      expect(tester.widget<TextField>(field).controller!.text, '!claw ');
      expect(currentAuraMode(), AiComposerAuraMode.active);

      // Continues glowing while typing natural language prompt after prefix.
      await tester.enterText(field, '!claw summarize channel');
      await tester.pump(const Duration(milliseconds: 32));
      expect(currentAuraMode(), AiComposerAuraMode.active);

      // Remote-channel tsclaw prefix does NOT activate aura.
      await tester.enterText(field, '!remote hi');
      await tester.pump(const Duration(milliseconds: 32));
      expect(currentAuraMode(), AiComposerAuraMode.off);

      // @TSClaw mention in current channel activates aura.
      await tester.enterText(field, 'hello @TSClaw please help');
      await tester.pump(const Duration(milliseconds: 32));
      expect(currentAuraMode(), AiComposerAuraMode.active);

      // Clearing draft turns aura off and settles cleanly.
      await tester.enterText(field, '');
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      expect(currentAuraMode(), AiComposerAuraMode.off);

      // 2. Direct chat with tsclaw: standby -> active on focus -> thinking on typing -> off for MusicBot.
      await tester.pumpWidget(
        buildPane(
          scope: ChatScope.direct,
          recipientUid: 'tsclaw-uid',
          recipientId: 20,
        ),
      );
      await tester.pump(const Duration(milliseconds: 32));
      expect(currentAuraMode(), AiComposerAuraMode.standby);

      await tester.tap(field);
      await tester.pump(const Duration(milliseconds: 32));
      expect(currentAuraMode(), AiComposerAuraMode.active);

      await tester.pumpWidget(
        buildPane(
          scope: ChatScope.direct,
          recipientUid: 'tsclaw-uid',
          recipientId: 20,
          typingPeers: const [TypingPeerView(clientId: 20, uid: 'tsclaw-uid')],
        ),
      );
      await tester.pump(const Duration(milliseconds: 32));
      expect(currentAuraMode(), AiComposerAuraMode.thinking);

      await tester.pumpWidget(
        buildPane(
          scope: ChatScope.direct,
          recipientUid: 'music-uid',
          recipientId: 22,
          typingPeers: const [TypingPeerView(clientId: 22, uid: 'music-uid')],
        ),
      );
      await tester.pumpAndSettle();
      expect(currentAuraMode(), AiComposerAuraMode.off);

      // 3. Compact mobile composer bar also wires AiComposerAura cleanly.
      tester.view.physicalSize = const Size(390, 844);
      await tester.pumpWidget(buildPane(scope: ChatScope.channel));
      await tester.pumpAndSettle();
      expect(currentAuraMode(), AiComposerAuraMode.off);

      await tester.enterText(field, '!claw mobile prompt');
      await tester.pump(const Duration(milliseconds: 32));
      expect(currentAuraMode(), AiComposerAuraMode.active);

      await tester.enterText(field, '');
      await tester.pumpAndSettle();
      expect(currentAuraMode(), AiComposerAuraMode.off);
    },
  );

  testWidgets(
    'autocomplete panel keeps concentric inset and scroll padding under ultra LiquidGlass in light and dark themes',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      const commands = [
        BotCommandView(name: 'play', args: '<歌曲>', desc: '点歌并立即播放'),
        BotCommandView(name: 'add', args: '<歌曲>', desc: '添加到队列'),
        BotCommandView(name: 'search', args: '<关键词>', desc: '搜索歌曲'),
        BotCommandView(name: 'pause', args: '', desc: '暂停播放'),
        BotCommandView(name: 'resume', args: '', desc: '恢复播放'),
        BotCommandView(name: 'skip', args: '', desc: '跳过当前歌曲'),
        BotCommandView(name: 'stop', args: '', desc: '停止播放'),
      ];

      Future<void> mount({
        required Brightness brightness,
        required List<BotCommandView> botCommands,
      }) async {
        final bot = ClientView(
          id: 9,
          nickname: 'MusicBot',
          uid: 'bot-uid',
          channelId: 5,
          clientType: ClientType.bot,
          capabilities: const ['chat:slash_commands'],
          botCommandPrefix: '!',
          botCommandsLoaded: true,
          botCommands: botCommands,
        );
        await tester.pumpWidget(
          MaterialApp(
            key: ValueKey((brightness, botCommands.length)),
            theme: buildAppTheme(brightness),
            locale: const Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) => PrismRootScope(
              brightness: brightness,
              liquidGlass: LiquidGlassQuality.ultra,
              child: child!,
            ),
            home: Scaffold(
              body: ChatPane(
                channelId: 5,
                channelName: 'Lobby',
                messages: const [],
                scope: ChatScope.direct,
                canSendChannel: true,
                busy: false,
                selfClientId: 1,
                selfChannelId: 5,
                recipients: [bot],
                recipientUid: 'bot-uid',
                recipientId: 9,
                onRecipientChanged: (_) {},
                onScopeChanged: (_) {},
                onSend: (_) async => true,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      for (final brightness in const [Brightness.light, Brightness.dark]) {
        await mount(
          brightness: brightness,
          botCommands: commands.take(5).toList(),
        );
        await tester.tap(find.byType(TextField));
        await tester.enterText(find.byType(TextField), '!');
        await tester.pumpAndSettle();

        final panelGlassFinder = find.ancestor(
          of: find.text('!play'),
          matching: find.byType(LiquidGlass),
        );
        expect(panelGlassFinder, findsOneWidget);
        final panelGlass = tester.widget<LiquidGlass>(panelGlassFinder);
        expect(panelGlass.borderRadius, AppRadius.xl);

        final panelRect = tester.getRect(panelGlassFinder);
        final firstRowBoxFinder = find
            .ancestor(
              of: find.text('!play'),
              matching: find.byType(DecoratedBox),
            )
            .first;
        final firstRowInkFinder = find
            .ancestor(
              of: find.text('!play'),
              matching: find.byType(AnimatedInkWell),
            )
            .first;
        final lastRowBoxFinder = find
            .ancestor(
              of: find.text('!resume'),
              matching: find.byType(DecoratedBox),
            )
            .first;

        final firstRowDecoration =
            tester.widget<DecoratedBox>(firstRowBoxFinder).decoration
                as ShapeDecoration;
        expect(firstRowDecoration.shape, AppShape.md);
        expect(
          tester.widget<AnimatedInkWell>(firstRowInkFinder).selected,
          isTrue,
        );

        final firstRect = tester.getRect(firstRowBoxFinder);
        final lastRect = tester.getRect(lastRowBoxFinder);
        // 24 (AppCorner.xl) - 8 (infoSectionContentGap) = 16 (AppCorner.md).
        expect(firstRect.top - panelRect.top, infoSectionContentGap);
        expect(firstRect.left - panelRect.left, infoSectionContentGap);
        expect(panelRect.right - firstRect.right, infoSectionContentGap);
        expect(panelRect.bottom - lastRect.bottom, infoSectionContentGap);
      }

      // Overflowing list: wrapping to the last item preserves the bottom inset.
      await mount(brightness: Brightness.dark, botCommands: commands);
      await tester.tap(find.byType(TextField));
      await tester.enterText(find.byType(TextField), '!');
      await tester.pumpAndSettle();

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();

      final panelRect = tester.getRect(
        find.ancestor(
          of: find.text('!stop'),
          matching: find.byType(LiquidGlass),
        ),
      );
      final activeLastRowFinder = find
          .ancestor(of: find.text('!stop'), matching: find.byType(DecoratedBox))
          .first;
      final activeLastRect = tester.getRect(activeLastRowFinder);
      expect(panelRect.bottom - activeLastRect.bottom, infoSectionContentGap);
      expect(activeLastRect.left - panelRect.left, infoSectionContentGap);
      expect(panelRect.right - activeLastRect.right, infoSectionContentGap);
    },
  );
}

class _CompactPttSession extends SessionController {
  @override
  SessionView build() => const SessionView(
    state: CoreSessionState.connected(clientId: 1, channelId: 5),
    pttMode: true,
  );
}

class _CompactTextSession extends SessionController {
  @override
  SessionView build() => const SessionView(
    state: CoreSessionState.connected(clientId: 1, channelId: 5),
    pttMode: false,
  );
}
