import 'dart:typed_data';

import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart'
    hide
        ButtonStyle,
        FilledButton,
        IconButton,
        OutlinedButton,
        PopupMenuItem,
        Switch,
        TextButton,
        TextField;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flspeak/core/models.dart';
import 'package:flspeak/core/preferences.dart';
import 'package:flspeak/core/providers.dart';
import 'package:flspeak/core/web_panel.dart';
import 'package:flspeak/l10n/app_localizations.dart';
import 'package:flspeak/localization.dart';
import 'package:flspeak/theme/app_theme.dart';
import 'package:flspeak/features/workspace/widgets/client_actions.dart';
import 'package:flspeak/widgets/prism.dart';

final _zh = lookupAppLocalizations(const Locale('zh'));

class _FakeCore extends Fake implements CoreSession {
  @override
  Future<Uint8List?> fetchAvatar({required String uid}) async => null;

  @override
  Future<Uint8List?> loadSelfAvatarSnapshot({String? identityId}) async => null;
}

class _Controller extends SessionController {
  _Controller({this.extraClients = const []});
  final List<ClientView> extraClients;
  final calls = <({String uid, int? clientId, String message})>[];
  final renameCalls = <String>[];
  bool succeed = false;
  @override
  SessionView build() => SessionView(
    state: const CoreSessionState.connected(clientId: 1, channelId: 1),
    clients: [
      const ClientView(id: 1, nickname: 'Self', uid: 'self', channelId: 1),
      const ClientView(id: 2, nickname: 'Peer', uid: 'peer', channelId: 1),
      ...extraClients,
    ],
  );
  @override
  Future<bool> pokeClient(String uid, String message, {int? clientId}) async {
    calls.add((uid: uid, clientId: clientId, message: message));
    return succeed;
  }

  @override
  Future<bool> updateNickname(String rawNickname) async {
    renameCalls.add(rawNickname);
    return true;
  }
}

void main() {
  testWidgets(
    'member action opens via right-click on desktop without three-dots button, submits poke and preserves text on failure',
    (tester) async {
      final container = ProviderContainer(
        overrides: [sessionViewProvider.overrideWith(_Controller.new)],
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
            home: const Scaffold(
              body: ClientActionsButton(
                client: ClientView(
                  id: 2,
                  nickname: 'Peer',
                  uid: 'peer',
                  channelId: 1,
                ),
                child: SizedBox(width: 240, height: 40, child: Text('Peer')),
              ),
            ),
          ),
        ),
      );
      expect(
        find.byWidgetPredicate((w) => w is GlyphIcon && w.glyph == Glyphs.more),
        findsNothing,
      );
      expect(find.byIcon(Icons.more_horiz_rounded), findsNothing);
      await tester.tap(find.text('Peer'), buttons: kSecondaryButton);
      await tester.pumpAndSettle();
      final popupMenu = tester.widget<PopupMenu>(find.byType(PopupMenu));
      final menuItems = popupMenu.items.map((item) => item.label).toList();
      expect(menuItems, [
        _zh.chatDirectAction,
        _zh.pokeAction,
        _zh.memberLocalAudio,
        _zh.memberPermissions,
      ]);
      final chatIcon = tester.widget<GlyphIcon>(
        find.descendant(
          of: find.byType(PopupMenu),
          matching: find.byWidgetPredicate(
            (w) => w is GlyphIcon && w.glyph == AppGlyphs.chat,
          ),
        ),
      );
      expect(chatIcon.size, IconSizes.toolbar);
      await tester.tap(find.text(_zh.pokeAction));
      await tester.pumpAndSettle();
      final pokeField = find.byKey(const ValueKey('poke-message-field'));
      await tester.enterText(pokeField, 'hello 🌍');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('poke-submit')));
      await tester.pumpAndSettle();
      expect(pokeField, findsOneWidget);
      expect(tester.widget<TextField>(pokeField).controller!.text, 'hello 🌍');
      final controller =
          container.read(sessionViewProvider.notifier) as _Controller;
      controller.succeed = true;
      await tester.tap(find.byKey(const ValueKey('poke-submit')));
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsNothing);
      expect(controller.calls, [
        (uid: 'peer', clientId: 2, message: 'hello 🌍'),
        (uid: 'peer', clientId: 2, message: 'hello 🌍'),
      ]);
    },
  );

  testWidgets(
    'member action shows three-dots button on compact screen and opens anchored to the button',
    (tester) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final container = ProviderContainer(
        overrides: [sessionViewProvider.overrideWith(_Controller.new)],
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
            home: const Scaffold(
              body: SizedBox(
                width: 360,
                child: ClientActionsButton(
                  client: ClientView(
                    id: 2,
                    nickname: 'Peer',
                    uid: 'peer',
                    channelId: 1,
                  ),
                  child: Text('Peer'),
                ),
              ),
            ),
          ),
        ),
      );
      final moreFinder = find.byWidgetPredicate(
        (w) => w is GlyphIcon && w.glyph == Glyphs.more,
      );
      expect(moreFinder, findsOneWidget);
      expect(tester.widget<GlyphIcon>(moreFinder).size, IconSizes.toolbar);
      await tester.tap(moreFinder);
      await tester.pumpAndSettle();
      final menuLeft = tester.getTopLeft(find.byType(PopupMenu)).dx;
      expect(menuLeft, greaterThan(100));
    },
  );

  testWidgets(
    'right-clicking self opens rename and avatar menu and launches edit mode directly',
    (tester) async {
      final controller = _Controller();
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(_FakeCore()),
          sessionViewProvider.overrideWith(() => controller),
          preferencesStoreProvider.overrideWithValue(
            PreferencesStore.inMemory(
              preferences: const SessionPreferences(
                nickname: 'Self',
                locale: 'zh',
              ),
            ),
          ),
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
            home: const Scaffold(
              body: ClientActionsButton(
                client: ClientView(
                  id: 1,
                  nickname: 'Self',
                  uid: 'self',
                  channelId: 1,
                ),
                child: SizedBox(width: 240, height: 40, child: Text('Self')),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Self'), buttons: kSecondaryButton);
      await tester.pumpAndSettle();
      final popupMenu = tester.widget<PopupMenu>(find.byType(PopupMenu));
      expect(
        popupMenu.items.map((item) => item.label).toList(),
        equals([_zh.identityRename, _zh.avatarManage, _zh.memberPermissions]),
      );
      final permissionsItem = popupMenu.items.firstWhere(
        (item) => item.label == _zh.memberPermissions,
      );
      expect(permissionsItem.onPressed, isNull);

      await tester.tap(find.text(_zh.identityRename));
      await tester.pumpAndSettle();
      final nicknameField = find.byKey(
        const ValueKey('identity-nickname-field'),
      );
      expect(nicknameField, findsOneWidget);
      await tester.enterText(nicknameField, 'NewSelf');
      await tester.tap(find.byKey(const ValueKey('identity-dialog-done')));
      await tester.pumpAndSettle();
      expect(controller.renameCalls, equals(['NewSelf']));
      expect(find.text(_zh.identityTitle), findsNothing);

      await tester.tap(find.text('Self'), buttons: kSecondaryButton);
      await tester.pumpAndSettle();
      await tester.tap(find.text(_zh.avatarManage));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('avatar-choose')), findsOneWidget);
    },
  );

  testWidgets(
    'compact self chip opens details, rename, and avatar actions menu on tap',
    (tester) async {
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(_FakeCore()),
          sessionViewProvider.overrideWith(_Controller.new),
          preferencesStoreProvider.overrideWithValue(
            PreferencesStore.inMemory(
              preferences: const SessionPreferences(
                nickname: 'Self',
                locale: 'zh',
              ),
            ),
          ),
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
              body: ClientActionsButton(
                client: const ClientView(
                  id: 1,
                  nickname: 'Self',
                  uid: 'self',
                  channelId: 1,
                ),
                compactMenuOnTap: true,
                onShowDetails: () {},
                child: const Text('Self'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Self'));
      await tester.pumpAndSettle();
      final popupMenu = tester.widget<PopupMenu>(find.byType(PopupMenu));
      expect(
        popupMenu.items.map((item) => item.label).toList(),
        equals([
          _zh.memberDetails,
          _zh.identityRename,
          _zh.avatarManage,
          _zh.memberPermissions,
        ]),
      );
      final permissionsItem = popupMenu.items.firstWhere(
        (item) => item.label == _zh.memberPermissions,
      );
      expect(permissionsItem.onPressed, isNull);
    },
  );

  testWidgets(
    'self menu enables and opens member permissions on desktop and compact tap when authorized',
    (tester) async {
      const selfGroups = [
        MemberGroupView(
          channelId: 1,
          id: 6,
          name: 'Server Admin',
          kind: GroupKind.server,
          member: true,
          canAdd: true,
          canRemove: true,
        ),
      ];
      for (final compactMenuOnTap in [false, true]) {
        final container = ProviderContainer(
          overrides: [
            coreSessionProvider.overrideWithValue(_FakeCore()),
            sessionViewProvider.overrideWith(_Controller.new),
            sessionAccessProvider.overrideWith(
              (ref) async => const AccessView(
                memberAddPower: 75,
                memberRemovePower: 75,
                canManageMembers: true,
              ),
            ),
            memberGroupsProvider((clientId: 1, uid: 'self'))
                .overrideWith((ref) async => selfGroups),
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
                body: ClientActionsButton(
                  client: const ClientView(
                    id: 1,
                    nickname: 'Self',
                    uid: 'self',
                    channelId: 1,
                  ),
                  compactMenuOnTap: compactMenuOnTap,
                  onShowDetails: compactMenuOnTap ? () {} : null,
                  child: const SizedBox(
                    width: 240,
                    height: 40,
                    child: Text('Self'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(
          find.text('Self'),
          buttons: compactMenuOnTap ? kPrimaryButton : kSecondaryButton,
        );
        await tester.pumpAndSettle();

        final permissionsItem = tester
            .widget<PopupMenu>(find.byType(PopupMenu))
            .items
            .firstWhere((item) => item.label == _zh.memberPermissions);
        expect(permissionsItem.onPressed, isNotNull);

        await tester.tap(find.text(_zh.memberPermissions));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('member-group-switch-6')),
          findsOneWidget,
        );

        await tester.tap(
          find.byWidgetPredicate(
            (widget) => widget is GlyphIcon && widget.glyph == Glyphs.close,
          ),
        );
        await tester.pumpAndSettle();
      }
    },
  );

  testWidgets('poke dialog allows sending an empty poke message', (
    tester,
  ) async {
    final controller = _Controller()..succeed = true;
    final container = ProviderContainer(
      overrides: [sessionViewProvider.overrideWith(() => controller)],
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
          home: const Scaffold(
            body: ClientActionsButton(
              client: ClientView(
                id: 2,
                nickname: 'Peer',
                uid: 'peer',
                channelId: 1,
              ),
              child: SizedBox(width: 240, height: 40, child: Text('Peer')),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Peer'), buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text(_zh.pokeAction));
    await tester.pumpAndSettle();

    final submitButton = find.byKey(const ValueKey('poke-submit'));
    expect(tester.widget<FilledButton>(submitButton).onPressed, isNotNull);
    await tester.tap(submitButton);
    await tester.pumpAndSettle();

    expect(find.byType(TextField), findsNothing);
    expect(controller.calls, [(uid: 'peer', clientId: 2, message: '')]);
  });

  testWidgets(
    'right-clicking self in multi-identity mode opens rename directly on connectedIdentityId',
    (tester) async {
      final controller = _BoundSelfController();
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(_FakeCore()),
          sessionViewProvider.overrideWith(() => controller),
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
            home: const Scaffold(
              body: ClientActionsButton(
                client: ClientView(
                  id: 1,
                  nickname: 'BoundNick',
                  uid: 'uid-bound',
                  channelId: 1,
                ),
                child: SizedBox(
                  width: 240,
                  height: 40,
                  child: Text('BoundNick'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('BoundNick'), buttons: kSecondaryButton);
      await tester.pumpAndSettle();
      await tester.tap(find.text(_zh.identityRename));
      await tester.pumpAndSettle();

      final field = find.byKey(const ValueKey('identity-nickname-field'));
      expect(field, findsOneWidget);
      expect(tester.widget<TextField>(field).controller!.text, 'BoundNick');

      await tester.enterText(field, 'BoundUpdated');
      await tester.tap(find.byKey(const ValueKey('identity-dialog-done')));
      await tester.pumpAndSettle();

      expect(controller.renameIdentityCalls, [
        (id: 'id-bound', nickname: 'BoundUpdated'),
      ]);
      expect(find.text(_zh.identityTitle), findsNothing);
    },
  );

  testWidgets(
    'bot with ui:web_panel adds single Open panel entry to member menu and opens confirm dialog',
    (tester) async {
      const bot = ClientView(
        id: 22,
        nickname: 'MusicBot',
        uid: 'bot-uid',
        channelId: 1,
        clientType: ClientType.bot,
        capabilities: [kWebPanelCapability],
        webPanel: WebPanelView(
          url: 'https://panel.example.com/bot',
          title: 'Music Console',
        ),
      );
      final openedUrls = <String>[];
      final container = ProviderContainer(
        overrides: [
          sessionViewProvider.overrideWith(
            () => _Controller(extraClients: const [bot]),
          ),
          webPanelUrlOpenerProvider.overrideWithValue((url) async {
            openedUrls.add(url);
            return true;
          }),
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
            home: const Scaffold(
              body: ClientActionsButton(
                client: bot,
                child: SizedBox(
                  width: 240,
                  height: 40,
                  child: Text('MusicBot'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('MusicBot'), buttons: kSecondaryButton);
      await tester.pumpAndSettle();

      final popupMenu = tester.widget<PopupMenu>(find.byType(PopupMenu));
      expect(popupMenu.items.first.label, _zh.webPanelOpenAction);

      await tester.tap(find.text(_zh.webPanelOpenAction));
      await tester.pumpAndSettle();
      expect(find.text(_zh.webPanelConfirmTitle), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('web-panel-open')));
      await tester.pumpAndSettle();
      expect(openedUrls, ['https://panel.example.com/bot']);
    },
  );

  testWidgets(
    'ServerQuery client actions hide local audio and screen watch while keeping direct chat, poke, and permissions',
    (tester) async {
      const queryClient = ClientView(
        id: 30,
        nickname: 'serveradmin',
        uid: 'serveradmin',
        channelId: 1,
        isServerQuery: true,
      );
      final container = ProviderContainer(
        overrides: [
          sessionViewProvider.overrideWith(_QueryStreamController.new),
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
            home: const Scaffold(
              body: ClientActionsButton(
                client: queryClient,
                child: SizedBox(
                  width: 240,
                  height: 40,
                  child: Text('serveradmin'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('serveradmin'), buttons: kSecondaryButton);
      await tester.pumpAndSettle();

      final popupMenu = tester.widget<PopupMenu>(find.byType(PopupMenu));
      final labels = popupMenu.items.map((item) => item.label).toList();
      expect(labels, isNot(contains(_zh.memberLocalAudio)));
      expect(labels, isNot(contains(_zh.streamWatchScreen)));
      expect(labels, isNot(contains(_zh.streamStopWatching)));
      expect(labels, [
        _zh.chatDirectAction,
        _zh.pokeAction,
        _zh.memberPermissions,
      ]);
    },
  );
}

class _QueryStreamController extends SessionController {
  @override
  SessionView build() => const SessionView(
    state: CoreSessionState.connected(
      clientId: 1,
      channelId: 1,
      screenShareSupported: true,
    ),
    clients: [
      ClientView(id: 1, nickname: 'Self', uid: 'self', channelId: 1),
      ClientView(
        id: 30,
        nickname: 'serveradmin',
        uid: 'serveradmin',
        channelId: 1,
        isServerQuery: true,
      ),
    ],
    streams: [
      StreamView(id: 'stream-30', clientId: 30, name: 'Ghost', hasAudio: false),
    ],
  );
}

class _BoundSelfController extends SessionController {
  final renameIdentityCalls = <({String id, String nickname})>[];

  @override
  SessionView build() => const SessionView(
    state: CoreSessionState.connected(clientId: 1, channelId: 1),
    activeIdentityId: 'id-active',
    connectedIdentityId: 'id-bound',
    identities: <IdentityView>[
      IdentityView(
        id: 'id-active',
        nickname: 'ActiveNick',
        sha1Uid: 'sha1-active',
        sha256Uid: 'sha256-active',
        securityLevel: 8,
        createdAt: 1000,
      ),
      IdentityView(
        id: 'id-bound',
        nickname: 'BoundNick',
        sha1Uid: 'sha1-bound',
        sha256Uid: 'sha256-bound',
        securityLevel: 12,
        createdAt: 2000,
      ),
    ],
    clients: <ClientView>[
      ClientView(id: 1, nickname: 'BoundNick', uid: 'uid-bound', channelId: 1),
    ],
  );

  @override
  Future<bool> renameIdentity({
    required String id,
    required String nickname,
  }) async {
    renameIdentityCalls.add((id: id, nickname: nickname));
    return true;
  }
}
