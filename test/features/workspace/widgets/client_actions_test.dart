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
import 'package:flspeak/l10n/app_localizations.dart';
import 'package:flspeak/localization.dart';
import 'package:flspeak/theme/app_theme.dart';
import 'package:flspeak/features/workspace/widgets/client_actions.dart';
import 'package:flspeak/widgets/prism.dart';

class _FakeCore extends Fake implements CoreSession {
  @override
  Future<Uint8List?> fetchAvatar({required String uid}) async => null;
}

class _Controller extends SessionController {
  final calls = <({String uid, int? clientId, String message})>[];
  final renameCalls = <String>[];
  bool succeed = false;
  @override
  SessionView build() => const SessionView(
    state: CoreSessionState.connected(clientId: 1, channelId: 1),
    clients: [ClientView(id: 1, nickname: 'Self', uid: 'self', channelId: 1)],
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
      expect(menuItems, ['私信', '戳一戳', '本地音频', '权限管理', '踢出频道', '踢出服务器']);
      final chatIcon = tester.widget<GlyphIcon>(
        find.descendant(
          of: find.byType(PopupMenu),
          matching: find.byWidgetPredicate(
            (w) => w is GlyphIcon && w.glyph == AppGlyphs.chat,
          ),
        ),
      );
      expect(chatIcon.size, IconSizes.toolbar);
      await tester.tap(find.text('戳一戳'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'hello 🌍');
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, '戳一戳'));
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'hello 🌍',
      );
      final controller =
          container.read(sessionViewProvider.notifier) as _Controller;
      controller.succeed = true;
      await tester.tap(find.widgetWithText(FilledButton, '戳一戳'));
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
        equals(['修改昵称', '管理头像']),
      );

      await tester.tap(find.text('修改昵称'));
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'NewSelf');
      await tester.tap(find.widgetWithText(FilledButton, '完成'));
      await tester.pumpAndSettle();
      expect(controller.renameCalls, equals(['NewSelf']));
      expect(find.text('身份'), findsNothing);

      await tester.tap(find.text('Self'), buttons: kSecondaryButton);
      await tester.pumpAndSettle();
      await tester.tap(find.text('管理头像'));
      await tester.pumpAndSettle();
      expect(find.text('头像'), findsOneWidget);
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
        equals(['用户详情', '修改昵称', '管理头像']),
      );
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
    await tester.tap(find.text('戳一戳'));
    await tester.pumpAndSettle();

    final submitButton = find.widgetWithText(FilledButton, '戳一戳');
    expect(tester.widget<FilledButton>(submitButton).onPressed, isNotNull);
    await tester.tap(submitButton);
    await tester.pumpAndSettle();

    expect(find.byType(TextField), findsNothing);
    expect(controller.calls, [(uid: 'peer', clientId: 2, message: '')]);
  });
}
