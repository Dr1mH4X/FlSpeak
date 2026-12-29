import 'dart:async';

import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart' hide TextField;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flspeak/core/identity/identity.dart';
import 'package:flspeak/core/models.dart';
import 'package:flspeak/core/notices.dart';
import 'package:flspeak/core/preferences.dart';
import 'package:flspeak/core/providers.dart';
import 'package:flspeak/l10n/app_localizations.dart';
import 'package:flspeak/localization.dart';
import 'package:flspeak/theme/app_theme.dart';
import 'package:flspeak/router.dart';
import 'package:flspeak/features/connect/connect_page.dart';
import 'package:flspeak/features/connect/widgets/connect_greeting.dart';
import 'package:flspeak/features/connect/widgets/identity_card.dart';
import 'package:flspeak/features/connect/widgets/server_row.dart';
import 'package:flspeak/widgets/app_navigation_sidebar.dart';
import 'package:flspeak/widgets/compact_navigation_shell.dart';
import 'package:flspeak/widgets/expressive_frame.dart';
import 'package:flspeak/widgets/monogram.dart';
import 'package:flspeak/widgets/prism.dart';
import 'package:flspeak/widgets/scaffold/scaffold.dart' as app_scaffold;

final _zh = lookupAppLocalizations(const Locale('zh'));
final _en = lookupAppLocalizations(const Locale('en'));

class _FakeCore extends Fake implements CoreSession {
  @override
  Stream<CoreEvent> events() => const Stream.empty();

  @override
  Future<Uint8List?> fetchAvatar({required String uid}) async => null;

  @override
  Future<Uint8List?> loadSelfAvatarSnapshot({String? identityId}) async => null;
}

class _TestSessionController extends SessionController {
  @override
  SessionView build() => const SessionView(
    state: CoreSessionState.disconnected(),
    servers: [
      ServerProfileView(
        id: 'server-1',
        label: 'Test Server',
        host: '127.0.0.1',
        port: 9987,
      ),
    ],
  );
}

class _ConnectedSessionController extends _TestSessionController {
  @override
  SessionView build() => super.build().copyWith(
    state: const CoreSessionState.connected(clientId: 1, channelId: 5),
    activeServerId: 'server-1',
  );
}

class _AvatarSessionController extends _ConnectedSessionController {
  @override
  SessionView build() => super.build().copyWith(
    clients: const [
      ClientView(id: 1, nickname: 'Self', uid: 'self-uid', channelId: 5),
    ],
  );
}

class _PendingAvatarCore extends _FakeCore {
  final pending = Completer<Uint8List?>();

  @override
  Future<Uint8List?> fetchAvatar({required String uid}) => pending.future;
}

final _previewAvatar = Uint8List.fromList([
  0x89,
  0x50,
  0x4E,
  0x47,
  0x0D,
  0x0A,
  0x1A,
  0x0A,
  0x00,
  0x00,
  0x00,
  0x0D,
  0x49,
  0x48,
  0x44,
  0x52,
]);

final _freshAvatar = Uint8List.fromList([
  0x89,
  0x50,
  0x4E,
  0x47,
  0x0D,
  0x0A,
  0x1A,
  0x0A,
  0x00,
  0x00,
  0x00,
  0x0D,
  0x49,
  0x48,
  0x44,
  0x53,
]);

const _switchServers = [
  ServerProfileView(id: 'a', label: 'A', host: 'a.example.com', port: 9987),
  ServerProfileView(id: 'b', label: 'B', host: 'b.example.com', port: 9987),
];

class _SwitchingCore extends _FakeCore {
  _SwitchingCore(this.changes);
  final StreamController<CoreEvent> changes;
  final disconnected = Completer<void>();
  final connected = Completer<void>();
  final calls = <String>[];
  @override
  Stream<CoreEvent> events() => changes.stream;
  @override
  Future<List<ServerProfileView>> listServers() async => _switchServers;
  @override
  Future<List<ServerIconView>> listServerIcons() async => const [];
  @override
  Future<IdentityListView> listIdentities() async =>
      const IdentityListView(activeIdentityId: '', identities: []);
  @override
  Future<void> disconnect() {
    calls.add('disconnect');
    return disconnected.future;
  }

  @override
  Future<void> connect({
    required String id,
    required String nickname,
    ConnectAuthOptionsView? options,
  }) {
    calls.add(id);
    return connected.future;
  }
}

class _LiveSwitchSession extends SessionController {
  @override
  SessionView build() => super.build().copyWith(
    state: const CoreSessionState.connected(clientId: 1, channelId: 5),
    activeServerId: 'a',
    servers: _switchServers,
  );
}

void main() {
  for (final lateEvent in [false, true]) {
    testWidgets(
      'switching servers reaches the workspace with either API/event order, late=$lateEvent',
      (tester) async {
        final changes = StreamController<CoreEvent>.broadcast(sync: true);
        final core = _SwitchingCore(changes);
        final container = ProviderContainer(
          overrides: [
            coreSessionProvider.overrideWithValue(core),
            sessionViewProvider.overrideWith(_LiveSwitchSession.new),
          ],
        );
        addTearDown(() async {
          container.dispose();
          await changes.close();
        });
        final router = container.read(routerProvider);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp.router(
              theme: buildAppTheme(Brightness.light),
              locale: const Locale('en'),
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              builder: (context, child) =>
                  PrismRootScope(brightness: Brightness.light, child: child!),
              routerConfig: router,
            ),
          ),
        );
        await tester.pumpAndSettle();
        router.go('${AppRoutes.connect}?server=b');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(core.calls, ['disconnect']);
        core.changes.add(
          const CoreEvent.state(
            state: CoreSessionState.reconnecting(attempt: 1, delayMs: 1000),
          ),
        );
        core.changes.add(
          const CoreEvent.state(
            state: CoreSessionState.connected(clientId: 1, channelId: 5),
          ),
        );
        await tester.pump();
        expect(
          router.routeInformationProvider.value.uri.path,
          AppRoutes.connect,
        );
        core.disconnected.complete();
        core.changes.add(
          const CoreEvent.state(state: CoreSessionState.disconnected()),
        );
        core.changes.add(
          const CoreEvent.state(state: CoreSessionState.connecting()),
        );
        await tester.pump();
        expect(core.calls, ['disconnect', 'b']);
        if (lateEvent) {
          core.connected.complete();
          await tester.pump();
        }
        core.changes.add(
          const CoreEvent.state(
            state: CoreSessionState.connected(clientId: 2, channelId: 8),
          ),
        );
        if (!lateEvent) core.connected.complete();
        await tester.pumpAndSettle();
        expect(
          router.routeInformationProvider.value.uri.path,
          AppRoutes.workspace,
        );
        expect(container.read(sessionViewProvider).activeServerId, 'b');
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets('connected identity avatar opens the avatar dialog', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          coreSessionProvider.overrideWithValue(_FakeCore()),
          sessionViewProvider.overrideWith(_AvatarSessionController.new),
        ],
        child: MaterialApp(
          theme: buildAppTheme(Brightness.light),
          locale: const Locale('en'),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (context, child) =>
              PrismRootScope(brightness: Brightness.light, child: child!),
          home: const ConnectPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('identity-avatar')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('identity-avatar')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('avatar-choose')), findsOneWidget);
  });

  testWidgets('compact identity avatar opens only the avatar dialog', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(600, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          coreSessionProvider.overrideWithValue(_FakeCore()),
          sessionViewProvider.overrideWith(_AvatarSessionController.new),
        ],
        child: MaterialApp(
          theme: buildAppTheme(Brightness.light),
          locale: const Locale('en'),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (context, child) =>
              PrismRootScope(brightness: Brightness.light, child: child!),
          home: const ConnectPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('identity-avatar')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('avatar-choose')), findsOneWidget);
    expect(find.byKey(const ValueKey('identity-dialog-done')), findsNothing);
  });

  for (final size in [const Size(1200, 900), const Size(600, 800)]) {
    testWidgets(
      'disconnected identity avatar shows a connection notice at ${size.width.toInt()}px',
      (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final container = ProviderContainer(
          overrides: [
            coreSessionProvider.overrideWithValue(_FakeCore()),
            sessionViewProvider.overrideWith(_TestSessionController.new),
          ],
        );
        addTearDown(container.dispose);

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
              home: const ConnectPage(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final l10n = lookupAppLocalizations(const Locale('en'));
        expect(find.byKey(const ValueKey('identity-avatar')), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('identity-avatar')));
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('avatar-choose')), findsNothing);
        expect(
          find.byKey(const ValueKey('identity-dialog-done')),
          findsNothing,
        );
        final notices = container.read(noticeCenterProvider);
        expect(notices, hasLength(1));
        expect(notices.single.message, l10n.avatarRequiresConnection);
        expect(notices.single.tone, NoticeTone.info);
      },
    );
  }

  testWidgets('disconnected identity card shows the cached snapshot', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          coreSessionProvider.overrideWithValue(_FakeCore()),
          sessionViewProvider.overrideWith(_TestSessionController.new),
          identityAvatarInitialBytesProvider.overrideWithValue(_previewAvatar),
        ],
        child: MaterialApp(
          theme: buildAppTheme(Brightness.light),
          locale: const Locale('en'),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (context, child) =>
              PrismRootScope(brightness: Brightness.light, child: child!),
          home: const ConnectPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final avatar = tester.widget<IdentityAvatar>(find.byType(IdentityAvatar));
    expect(avatar.image, _previewAvatar);
  });

  testWidgets('connected identity card shows the snapshot while loading', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final core = _PendingAvatarCore();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          sessionViewProvider.overrideWith(_AvatarSessionController.new),
          identityAvatarInitialBytesProvider.overrideWithValue(_previewAvatar),
        ],
        child: MaterialApp(
          theme: buildAppTheme(Brightness.light),
          locale: const Locale('en'),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (context, child) =>
              PrismRootScope(brightness: Brightness.light, child: child!),
          home: const ConnectPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    var avatar = tester.widget<IdentityAvatar>(find.byType(IdentityAvatar));
    expect(avatar.image, _previewAvatar);

    core.pending.complete(_freshAvatar);
    await tester.pumpAndSettle();
    avatar = tester.widget<IdentityAvatar>(find.byType(IdentityAvatar));
    expect(avatar.image, _freshAvatar);
  });

  testWidgets(
    'connected identity card shows a monogram when the server has no avatar',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            coreSessionProvider.overrideWithValue(_FakeCore()),
            sessionViewProvider.overrideWith(_AvatarSessionController.new),
            identityAvatarInitialBytesProvider.overrideWithValue(
              _previewAvatar,
            ),
          ],
          child: MaterialApp(
            theme: buildAppTheme(Brightness.light),
            locale: const Locale('en'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) =>
                PrismRootScope(brightness: Brightness.light, child: child!),
            home: const ConnectPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final avatar = tester.widget<IdentityAvatar>(find.byType(IdentityAvatar));
      expect(avatar.image, isNull);
    },
  );

  for (final locale in ['zh', 'en']) {
    for (final scale in [1.0, 2.0]) {
      testWidgets(
        'connected compact layout supports $locale at text scale $scale',
        (tester) async {
          tester.view.physicalSize = const Size(360, 850);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                coreSessionProvider.overrideWithValue(_FakeCore()),
                sessionViewProvider.overrideWith(
                  _ConnectedSessionController.new,
                ),
              ],
              child: MaterialApp(
                theme: buildAppTheme(Brightness.light),
                locale: Locale(locale),
                localizationsDelegates: appLocalizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                builder: (context, child) => MediaQuery(
                  data: MediaQuery.of(context)
                      .copyWith(textScaler: TextScaler.linear(scale)),
                  child: PrismRootScope(
                    brightness: Brightness.light,
                    child: child!,
                  ),
                ),
                home: const ConnectPage(),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(
            find.bySemanticsLabel(
              lookupAppLocalizations(Locale(locale)).workspaceReturn,
            ),
            findsOneWidget,
          );
        },
      );
    }
  }

  testWidgets('compact layout places the identity row below the greeting', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(600, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          coreSessionProvider.overrideWithValue(_FakeCore()),
          sessionViewProvider.overrideWith(_TestSessionController.new),
        ],
        child: MaterialApp(
          theme: buildAppTheme(Brightness.light),
          locale: const Locale('zh'),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (context, child) =>
              PrismRootScope(brightness: Brightness.light, child: child!),
          home: const ConnectPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final titleFinder = find.byType(ConnectGreeting);
    final stripFinder = find.byType(IdentityStrip);

    expect(titleFinder, findsOneWidget);
    expect(stripFinder, findsOneWidget);

    final titleBottom = tester.getBottomLeft(titleFinder).dy;
    final stripTop = tester.getTopLeft(stripFinder).dy;

    expect(stripTop, greaterThan(titleBottom));
    expect(
      find.descendant(of: stripFinder, matching: find.textContaining('台服务器')),
      findsNothing,
    );
    final manageInkWell = tester.widget<AnimatedInkWell>(
      find.descendant(
        of: stripFinder,
        matching: find.byKey(const ValueKey('identity-manage')),
      ),
    );
    expect(
      manageInkWell.customBorder,
      AppShape.all(Radii.inner(AppCorner.xl, 12)),
    );
    final avatarCenterY = tester
        .getCenter(
          find.descendant(
            of: stripFinder,
            matching: find.byKey(const ValueKey('identity-avatar')),
          ),
        )
        .dy;
    final nameCenterY = tester
        .getCenter(
          find.descendant(of: stripFinder, matching: find.text('FlSpeakUser')),
        )
        .dy;
    expect(nameCenterY, closeTo(avatarCenterY, 2.0));
  });

  testWidgets('managing identity updates the nickname on the connect page', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          coreSessionProvider.overrideWithValue(_FakeCore()),
          sessionViewProvider.overrideWith(_TestSessionController.new),
        ],
        child: MaterialApp(
          theme: buildAppTheme(Brightness.light),
          locale: const Locale('zh'),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (context, child) =>
              PrismRootScope(brightness: Brightness.light, child: child!),
          home: const ConnectPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('FlSpeakUser'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('identity-manage')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('identity-edit')));
    await tester.pumpAndSettle();

    final renameField = find.byKey(const ValueKey('identity-nickname-field'));
    await tester.enterText(renameField, 'Alice');
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('identity-dialog-done')));
    await tester.pumpAndSettle();

    expect(find.text('Alice'), findsOneWidget);
    expect(find.textContaining('Alice'), findsNWidgets(2));
    expect(find.text('FlSpeakUser'), findsNothing);
  });

  testWidgets(
    'submitting an empty nickname in the identity dialog falls back to the default nickname',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final store = PreferencesStore.inMemory(
        preferences: const SessionPreferences(nickname: 'Bob'),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            coreSessionProvider.overrideWithValue(_FakeCore()),
            sessionViewProvider.overrideWith(_TestSessionController.new),
            preferencesStoreProvider.overrideWithValue(store),
          ],
          child: MaterialApp(
            theme: buildAppTheme(Brightness.light),
            locale: const Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) =>
                PrismRootScope(brightness: Brightness.light, child: child!),
            home: const ConnectPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Bob'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('identity-manage')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('identity-edit')));
      await tester.pumpAndSettle();

      final renameField = find.byKey(const ValueKey('identity-nickname-field'));
      await tester.enterText(renameField, '   ');
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('identity-dialog-done')));
      await tester.pumpAndSettle();

      expect(find.text('FlSpeakUser'), findsOneWidget);
      expect(find.text('Bob'), findsNothing);
    },
  );

  testWidgets(
    'canceling edit in the identity dialog then submitting does not change the nickname',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final store = PreferencesStore.inMemory(
        preferences: const SessionPreferences(nickname: 'Charlie'),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            coreSessionProvider.overrideWithValue(_FakeCore()),
            sessionViewProvider.overrideWith(_TestSessionController.new),
            preferencesStoreProvider.overrideWithValue(store),
          ],
          child: MaterialApp(
            theme: buildAppTheme(Brightness.light),
            locale: const Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) =>
                PrismRootScope(brightness: Brightness.light, child: child!),
            home: const ConnectPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Charlie'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('identity-manage')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('identity-edit')));
      await tester.pumpAndSettle();

      final renameField = find.byKey(const ValueKey('identity-nickname-field'));
      await tester.enterText(renameField, 'NewCharlie');
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('identity-cancel')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('identity-dialog-done')));
      await tester.pumpAndSettle();

      expect(find.text('Charlie'), findsOneWidget);
      expect(find.text('NewCharlie'), findsNothing);
    },
  );

  testWidgets(
    'desktop server rows omit the overflow button and open the context menu at the pointer',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            coreSessionProvider.overrideWithValue(_FakeCore()),
            sessionViewProvider.overrideWith(_TestSessionController.new),
          ],
          child: MaterialApp(
            theme: buildAppTheme(Brightness.light),
            locale: const Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) =>
                PrismRootScope(brightness: Brightness.light, child: child!),
            home: const ConnectPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byWidgetPredicate((w) => w is GlyphIcon && w.glyph == Glyphs.more),
        findsNothing,
      );
      final rowRect = tester.getRect(find.byType(ServerRow));
      final clickPoint = Offset(
        rowRect.left + rowRect.width * 0.65,
        rowRect.center.dy,
      );
      await tester.tapAt(clickPoint, buttons: kSecondaryButton);
      await tester.pumpAndSettle();

      final menuLeft = tester.getTopLeft(find.byType(PopupMenu)).dx;
      expect(menuLeft, closeTo(clickPoint.dx, 4.0));
    },
  );

  testWidgets(
    'narrow server rows show the overflow button and open the menu from it',
    (tester) async {
      tester.view.physicalSize = const Size(500, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            coreSessionProvider.overrideWithValue(_FakeCore()),
            sessionViewProvider.overrideWith(_TestSessionController.new),
          ],
          child: MaterialApp(
            theme: buildAppTheme(Brightness.light),
            locale: const Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) =>
                PrismRootScope(brightness: Brightness.light, child: child!),
            home: const ConnectPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final rowRect = tester.getRect(find.byType(ServerRow));
      final moreFinder = find.byWidgetPredicate(
        (w) => w is GlyphIcon && w.glyph == Glyphs.more,
      );
      expect(moreFinder, findsOneWidget);
      await tester.tap(moreFinder);
      await tester.pumpAndSettle();

      final menuLeft = tester.getTopLeft(find.byType(PopupMenu)).dx;
      expect(menuLeft, greaterThan(rowRect.center.dx));
    },
  );

  testWidgets(
    'home uses a pageColor base and xl squircle cards in light and dark modes',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      for (final brightness in Brightness.values) {
        final theme = buildAppTheme(brightness);
        final prismScheme = buildPrismColorScheme(brightness: brightness);
        final pageColor = surfaceColorFor(SurfaceLevel.page, prismScheme);
        final cardColor = surfaceColorFor(SurfaceLevel.card, prismScheme);
        expect(cardColor, isNot(pageColor));

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              coreSessionProvider.overrideWithValue(_FakeCore()),
              sessionViewProvider.overrideWith(_TestSessionController.new),
            ],
            child: MaterialApp(
              theme: theme,
              locale: const Locale('zh'),
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              builder: (context, child) =>
                  PrismRootScope(brightness: brightness, child: child!),
              home: const ConnectPage(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final scaffold = tester.widget<app_scaffold.Scaffold>(
          find.byType(app_scaffold.Scaffold),
        );
        expect(scaffold.backgroundColor, pageColor);

        final pageCanvas = tester.widget<Material>(
          find
              .descendant(
                of: find.byType(ConnectPage),
                matching: find.byWidgetPredicate(
                  (w) => w is Material && w.color == pageColor,
                ),
              )
              .first,
        );
        expect(pageCanvas.color, pageColor);

        final cards = tester
            .widgetList<SurfaceCard>(find.byType(SurfaceCard))
            .toList();
        expect(cards, isNotEmpty);
        for (final card in cards) {
          final box = tester.widget<DecoratedBox>(
            find
                .descendant(
                  of: find.byWidget(card),
                  matching: find.byType(DecoratedBox),
                )
                .first,
          );
          final decoration = box.decoration as ShapeDecoration;
          expect(decoration.color, cardColor);
          expect(decoration.shape, card.shape ?? AppShape.xl);
        }
      }
    },
  );

  testWidgets(
    'ServerRow connecting uses left ExpressiveFrame spin without ActivityIndicator',
    (tester) async {
      tester.view.physicalSize = const Size(1000, 700);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            coreSessionProvider.overrideWithValue(_FakeCore()),
            sessionViewProvider.overrideWith(_TestSessionController.new),
          ],
          child: MaterialApp(
            theme: buildAppTheme(Brightness.light),
            locale: const Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) =>
                PrismRootScope(brightness: Brightness.light, child: child!),
            home: Scaffold(
              body: ServerRow(
                profile: const ServerProfileView(
                  id: 'server-1',
                  label: 'Test Server',
                  host: '127.0.0.1',
                  port: 9987,
                ),
                connected: false,
                connecting: true,
                enabled: false,
                lastConnected: null,
                onTap: () {},
                onRemove: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 250));

      expect(find.text(_zh.sessionConnecting), findsOneWidget);
      expect(find.byType(ActivityIndicator), findsNothing);
      final frame = tester.widget<ExpressiveFrame>(
        find.byType(ExpressiveFrame),
      );
      expect(frame.loading, isTrue);
    },
  );

  testWidgets(
    'inactive ServerRow dims leaf widgets without Opacity or AnimatedOpacity layers',
    (tester) async {
      tester.view.physicalSize = const Size(1000, 700);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final theme = buildAppTheme(Brightness.light);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            coreSessionProvider.overrideWithValue(_FakeCore()),
            sessionViewProvider.overrideWith(_TestSessionController.new),
          ],
          child: MaterialApp(
            theme: theme,
            locale: const Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) =>
                PrismRootScope(brightness: Brightness.light, child: child!),
            home: Scaffold(
              body: ServerRow(
                profile: const ServerProfileView(
                  id: 'server-1',
                  label: 'Test Server',
                  host: '127.0.0.1',
                  port: 9987,
                ),
                connected: false,
                connecting: false,
                enabled: false,
                lastConnected: null,
                onTap: () {},
                onRemove: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final rowFinder = find.byType(ServerRow);
      expect(
        find.descendant(of: rowFinder, matching: find.byType(AnimatedOpacity)),
        findsNothing,
      );
      expect(
        find.descendant(of: rowFinder, matching: find.byType(Opacity)),
        findsNothing,
      );

      final badge = tester.widget<ServerBadge>(find.byType(ServerBadge));
      expect(badge.opacity, closeTo(0.5, 0.001));

      final frame = tester.widget<ExpressiveFrame>(
        find.byType(ExpressiveFrame),
      );
      expect(
        frame.color?.a,
        closeTo(theme.colorScheme.surfaceContainerHigh.a * 0.5, 0.01),
      );

      final title = tester.widget<Text>(find.text('Test Server'));
      expect(title.style?.color?.a, closeTo(0.5, 0.01));

      final host = tester.widget<Text>(find.text('127.0.0.1:9987'));
      expect(
        host.style?.color?.a,
        closeTo(theme.colorScheme.onSurfaceVariant.a * 0.5, 0.01),
      );

      final arrow = tester.widget<Icon>(
        find.byIcon(Icons.arrow_forward_rounded),
      );
      expect(
        arrow.color?.a,
        closeTo(theme.colorScheme.onSurfaceVariant.a * 0.5, 0.01),
      );
    },
  );

  testWidgets(
    'the circular search button remains visible with an empty server list and aligns to the right of the Servers label',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            coreSessionProvider.overrideWithValue(_FakeCore()),
            sessionViewProvider.overrideWith(_EmptySessionController.new),
          ],
          child: MaterialApp(
            theme: buildAppTheme(Brightness.light),
            locale: const Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) =>
                PrismRootScope(brightness: Brightness.light, child: child!),
            home: const ConnectPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(TextField), findsNothing);
      final titleFinder = find.descendant(
        of: find.byType(SingleChildScrollView),
        matching: find.text(_zh.serversTitle),
      );
      final searchFinder = find.byKey(const ValueKey('connect-search-button'));
      final addFinder = find.byKey(const ValueKey('connect-add-server'));
      expect(titleFinder, findsOneWidget);
      expect(searchFinder, findsOneWidget);
      expect(addFinder, findsOneWidget);

      final titleRect = tester.getRect(titleFinder);
      final searchRect = tester.getRect(searchFinder);
      final addRect = tester.getRect(addFinder);

      expect(searchRect.size, const Size(36, 36));
      expect(searchRect.center.dy, closeTo(titleRect.center.dy, 4.0));
      expect(searchRect.center.dy, closeTo(addRect.center.dy, 4.0));
      expect(searchRect.left, greaterThan(titleRect.right));
      expect(searchRect.right, lessThan(addRect.left));
      expect(
        searchRect.left - titleRect.right,
        lessThan(addRect.left - searchRect.right),
      );
    },
  );

  testWidgets(
    'search expands on tap, filters, keeps focus after clearing, collapses on empty blur, and clears and collapses on Esc',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            coreSessionProvider.overrideWithValue(_FakeCore()),
            sessionViewProvider.overrideWith(_TwoServersSessionController.new),
          ],
          child: MaterialApp(
            theme: buildAppTheme(Brightness.light),
            locale: const Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) =>
                PrismRootScope(brightness: Brightness.light, child: child!),
            home: const ConnectPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(ServerRow), findsNWidgets(2));
      expect(find.byType(TextField), findsNothing);

      await tester.tap(find.byKey(const ValueKey('connect-search-button')));
      await tester.pumpAndSettle();

      final searchField = find.byKey(const ValueKey('connect-search-field'));
      expect(searchField, findsOneWidget);
      final fieldFinder = find.descendant(
        of: searchField,
        matching: find.byType(TextField),
      );
      expect(fieldFinder, findsOneWidget);
      expect(tester.getSize(searchField).width, lessThanOrEqualTo(260));

      await tester.enterText(fieldFinder, 'b.example');
      await tester.pumpAndSettle();
      expect(find.byType(ServerRow), findsOneWidget);

      // 失焦但内容非空时保持展开，不丢失筛选输入。
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsOneWidget);
      expect(find.byType(ServerRow), findsOneWidget);

      // 点击清空按钮清空内容并恢复焦点，保持展开。
      await tester.tap(
        find.byWidgetPredicate(
          (w) => w is GlyphIcon && w.glyph == Glyphs.clearField,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(ServerRow), findsNWidgets(2));
      expect(find.byType(TextField), findsOneWidget);
      expect(tester.widget<TextField>(fieldFinder).focusNode?.hasFocus, isTrue);

      // 内容为空且失焦时自动收起为圆形按钮。
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsNothing);
      expect(
        find.byKey(const ValueKey('connect-search-button')),
        findsOneWidget,
      );

      // 再次展开并输入文本，按 Esc 立即清空并收起。
      await tester.tap(find.byKey(const ValueKey('connect-search-button')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'nomatch');
      await tester.pumpAndSettle();
      expect(find.text(_zh.serverSearchEmpty), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsNothing);
      expect(find.byType(ServerRow), findsNWidgets(2));
    },
  );

  testWidgets(
    'the expanded search field does not overflow on narrow screens at 2x text scale',
    (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            coreSessionProvider.overrideWithValue(_FakeCore()),
            sessionViewProvider.overrideWith(_TwoServersSessionController.new),
          ],
          child: MaterialApp(
            theme: buildAppTheme(Brightness.light),
            locale: const Locale('en'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: const TextScaler.linear(2.0)),
              child: PrismRootScope(
                brightness: Brightness.light,
                child: child!,
              ),
            ),
            home: const ConnectPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.ensureVisible(
        find.byKey(const ValueKey('connect-search-button')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('connect-search-button')));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byType(TextField), findsOneWidget);
      expect(find.text(_en.serversTitle), findsOneWidget);
      expect(find.byKey(const ValueKey('connect-add-server')), findsOneWidget);
    },
  );

  testWidgets(
    'the content search field keeps a flat surface with LiquidGlass enabled and preserves clear behavior and the 36dp section header height',
    (tester) async {
      Future<void> mount(LiquidGlassQuality? quality) async {
        await tester.pumpWidget(
          ProviderScope(
            key: ValueKey(quality),
            overrides: [
              coreSessionProvider.overrideWithValue(_FakeCore()),
              sessionViewProvider.overrideWith(
                _TwoServersSessionController.new,
              ),
            ],
            child: MaterialApp(
              theme: buildAppTheme(Brightness.light),
              locale: const Locale('zh'),
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              builder: (context, child) => PrismRootScope(
                brightness: Brightness.light,
                liquidGlass: quality,
                child: child!,
              ),
              home: const ConnectPage(),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      await mount(null);
      final initialSurface = tester.widget<GooSurface>(find.byType(GooSurface));
      expect(initialSurface.glass, isNull);
      expect(initialSurface.shadows, isEmpty);
      expect(
        tester.getSize(find.byType(GooSurface)).height,
        TonalButtonSize.section.button,
      );
      expect(
        tester.getSize(find.byKey(const ValueKey('connect-add-server'))).height,
        TonalButtonSize.section.button,
      );

      await tester.tap(find.byKey(const ValueKey('connect-search-button')));
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsOneWidget);
      expect(find.byType(GooPane), findsOneWidget);
      expect(tester.widget<GooSurface>(find.byType(GooSurface)).glass, isNull);

      await tester.enterText(find.byType(TextField), 'B');
      await tester.pumpAndSettle();
      expect(find.byType(ServerRow), findsOneWidget);

      await tester.tap(
        find.byWidgetPredicate(
          (w) => w is GlyphIcon && w.glyph == Glyphs.clearField,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(ServerRow), findsNWidgets(2));

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsNothing);

      await mount(LiquidGlassQuality.standard);
      final glassSurface = tester.widget<GooSurface>(find.byType(GooSurface));
      expect(glassSurface.glass, isNull);
      expect(glassSurface.shadows, isEmpty);

      await tester.tap(find.byKey(const ValueKey('connect-search-button')));
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsOneWidget);
      expect(tester.widget<GooSurface>(find.byType(GooSurface)).glass, isNull);
    },
  );

  testWidgets(
    'the connect page clears the status bar on narrow and wide layouts',
    (tester) async {
      Future<void> verifyForSize(Size size, {required bool wide}) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              coreSessionProvider.overrideWithValue(_FakeCore()),
              sessionViewProvider.overrideWith(_TestSessionController.new),
            ],
            child: MaterialApp(
              theme: buildAppTheme(Brightness.light),
              locale: const Locale('zh'),
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(padding: const EdgeInsets.only(top: 40, bottom: 24)),
                child: PrismRootScope(
                  brightness: Brightness.light,
                  child: child!,
                ),
              ),
              home: const ConnectPage(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final barFinder = find.byType(ScaffoldBar);
        expect(barFinder, findsOneWidget);
        expect(tester.getTopLeft(barFinder).dy, 0.0);

        final barTitle = find.descendant(
          of: barFinder,
          matching: find.text(_zh.homeTitle),
        );
        expect(tester.getTopLeft(barTitle).dy, greaterThanOrEqualTo(40.0));

        final introGreeting = find.byType(ConnectGreeting);
        expect(
          tester.getTopLeft(introGreeting).dy,
          greaterThanOrEqualTo(40.0 + pageToolbarHeight),
        );

        if (wide) {
          final toggle = find.descendant(
            of: find.byType(AppNavigationSidebar),
            matching: find.byType(GlyphIcon),
          );
          expect(tester.getTopLeft(toggle).dy, greaterThanOrEqualTo(40.0));
        }
      }

      await verifyForSize(const Size(390, 844), wide: false);
      await verifyForSize(const Size(900, 800), wide: true);
    },
  );

  testWidgets(
    'compact home tab omits the top bar title while clearing status bar and cutouts',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            coreSessionProvider.overrideWithValue(_FakeCore()),
            sessionViewProvider.overrideWith(_TestSessionController.new),
          ],
          child: MaterialApp(
            theme: buildAppTheme(Brightness.light),
            locale: const Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(padding: const EdgeInsets.fromLTRB(24, 48, 12, 24)),
              child: PrismRootScope(
                brightness: Brightness.light,
                child: child!,
              ),
            ),
            home: const CompactRootTabScope(active: true, child: ConnectPage()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(ScaffoldBar), findsNothing);
      expect(find.text(_zh.appName), findsNothing);
      expect(find.byType(FloatingHeader), findsOneWidget);

      final greetingRect = tester.getRect(find.byType(ConnectGreeting));
      expect(greetingRect.top, 48.0 + 24.0);
      expect(greetingRect.left, 20.0 + 24.0);
      expect(390.0 - greetingRect.right, 20.0 + 12.0);
    },
  );

  for (final size in [const Size(380, 600), const Size(360, 700)]) {
    testWidgets(
      'connect page renders without overflow at ${size.width.toInt()}x${size.height.toInt()}',
      (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              coreSessionProvider.overrideWithValue(_FakeCore()),
              sessionViewProvider.overrideWith(
                _TwoServersSessionController.new,
              ),
            ],
            child: MaterialApp(
              theme: buildAppTheme(Brightness.light),
              locale: const Locale('zh'),
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              builder: (context, child) =>
                  PrismRootScope(brightness: Brightness.light, child: child!),
              home: const ConnectPage(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'connect page displays identity upgrade banner and cancels cleanly on tap',
    (tester) async {
      for (final (size, brightness) in [
        (const Size(390, 844), Brightness.dark),
        (const Size(1200, 800), Brightness.light),
      ]) {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final controller = _UpgradingIdentityController();
        await tester.pumpWidget(
          ProviderScope(
            key: ValueKey((size, brightness)),
            overrides: [
              coreSessionProvider.overrideWithValue(_FakeCore()),
              sessionViewProvider.overrideWith(() => controller),
            ],
            child: MaterialApp(
              theme: buildAppTheme(brightness),
              locale: const Locale('zh'),
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              builder: (context, child) =>
                  PrismRootScope(brightness: brightness, child: child!),
              home: const ConnectPage(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        expect(
          find.byKey(const ValueKey('connect-identity-upgrade-banner')),
          findsOneWidget,
        );
        expect(find.textContaining('13'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('identity-upgrade-cancel')));
        await tester.pumpAndSettle();

        expect(controller.cancelCalls, 1);
        expect(
          find.byKey(const ValueKey('connect-identity-upgrade-banner')),
          findsNothing,
        );
      }
    },
  );

  testWidgets(
    'cancelling server password prompt clears connecting state and re-enables row removal',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final controller = _PasswordRejectingSessionController();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            coreSessionProvider.overrideWithValue(_FakeCore()),
            sessionViewProvider.overrideWith(() => controller),
            preferencesStoreProvider.overrideWithValue(
              PreferencesStore.inMemory(),
            ),
          ],
          child: MaterialApp(
            theme: buildAppTheme(Brightness.light),
            locale: const Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) =>
                PrismRootScope(brightness: Brightness.light, child: child!),
            home: const ConnectPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byType(ServerRow).first);
      // Dialog opens while the row behind it is still in connecting state (infinite spin).
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(
        find.byKey(const ValueKey('connect-auth-password-field')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('connect-auth-cancel')));
      // Cancelling must immediately stop the connecting spinner and settle.
      await tester.pumpAndSettle();

      expect(find.text(_zh.sessionConnecting), findsNothing);
      expect(
        tester.widget<ServerRow>(find.byType(ServerRow).first).connecting,
        isFalse,
      );
      expect(
        tester.widget<ServerRow>(find.byType(ServerRow).first).enabled,
        isTrue,
      );

      // Context menu must open again and allow removing the server.
      await tester.tap(find.byType(ServerRow).first, buttons: kSecondaryButton);
      await tester.pumpAndSettle();
      await tester.tap(find.text(_zh.serverRemoveFromList));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('server-remove-confirm')));
      await tester.pumpAndSettle();

      expect(controller.removedIds, ['a']);
      expect(find.byType(ServerRow), findsOneWidget);
    },
  );

  testWidgets(
    'connected ServerRow menu exposes privilege key in order while disconnected ServerRow omits it',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            coreSessionProvider.overrideWithValue(_FakeCore()),
            sessionViewProvider.overrideWith(
              _ConnectedFirstServerController.new,
            ),
            preferencesStoreProvider.overrideWithValue(
              PreferencesStore.inMemory(),
            ),
          ],
          child: MaterialApp(
            theme: buildAppTheme(Brightness.light),
            locale: const Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) =>
                PrismRootScope(brightness: Brightness.light, child: child!),
            home: const ConnectPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final rows = find.byType(ServerRow);
      expect(rows, findsNWidgets(2));

      // Connected row menu exposes edit -> icon -> privilege key -> remove.
      await tester.tap(rows.first, buttons: kSecondaryButton);
      await tester.pumpAndSettle();

      final editFinder = find.text(_zh.serverEdit);
      final iconFinder = find.text(_zh.serverIconChange);
      final keyFinder = find.text(_zh.privilegeKeyMenu);
      final removeFinder = find.text(_zh.serverRemoveFromList);
      expect(editFinder, findsOneWidget);
      expect(iconFinder, findsOneWidget);
      expect(keyFinder, findsOneWidget);
      expect(removeFinder, findsOneWidget);
      expect(
        tester.getTopLeft(editFinder).dy,
        lessThan(tester.getTopLeft(iconFinder).dy),
      );
      expect(
        tester.getTopLeft(iconFinder).dy,
        lessThan(tester.getTopLeft(keyFinder).dy),
      );
      expect(
        tester.getTopLeft(keyFinder).dy,
        lessThan(tester.getTopLeft(removeFinder).dy),
      );

      await tester.tap(keyFinder);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('privilege-key-field')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('privilege-key-cancel')));
      await tester.pumpAndSettle();

      // Disconnected row omits privilege key.
      await tester.tap(rows.last, buttons: kSecondaryButton);
      await tester.pumpAndSettle();
      expect(find.text(_zh.privilegeKeyMenu), findsNothing);
    },
  );

  testWidgets(
    'connect page connects with bound identity nickname and blocks active avatar edit when connected with another identity',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final controller = _BoundIdentityConnectController();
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
            home: const ConnectPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('ActiveNick'), findsOneWidget);

      // Connected using id-bound while active identity is id-active -> tapping active avatar notifies avatarRequiresConnection.
      await tester.tap(find.byKey(const ValueKey('identity-avatar')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('avatar-choose')), findsNothing);
      expect(
        container.read(noticeCenterProvider).first.message,
        _zh.avatarRequiresConnection,
      );

      // Tapping bound server row connects using the bound identity's nickname (not active identity's nickname).
      await tester.tap(find.byKey(const ValueKey('server-row-bound-srv')));
      await tester.pumpAndSettle();
      expect(controller.connectCalls, [
        (id: 'bound-srv', nickname: 'BoundNick'),
      ]);
    },
  );

  for (final size in [const Size(1200, 900), const Size(600, 800)]) {
    testWidgets(
      'connect page surfaces locked identity store banner on cold start at ${size.width.toInt()}px',
      (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              coreSessionProvider.overrideWithValue(_FakeCore()),
              sessionViewProvider.overrideWith(
                _LockedIdentityStoreController.new,
              ),
            ],
            child: MaterialApp(
              theme: buildAppTheme(Brightness.light),
              locale: const Locale('zh'),
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              builder: (context, child) =>
                  PrismRootScope(brightness: Brightness.light, child: child!),
              home: const ConnectPage(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('connect-identity-store-locked-banner')),
          findsOneWidget,
        );
        expect(find.text(_zh.identityStoreLockedBanner), findsOneWidget);
        expect(find.text(_zh.identityStoreLockedHint), findsOneWidget);
      },
    );
  }
}

class _LockedIdentityStoreController extends SessionController {
  @override
  SessionView build() => const SessionView(
    state: CoreSessionState.disconnected(),
    identityStoreLocked: true,
    servers: _switchServers,
  );
}

class _BoundIdentityConnectController extends SessionController {
  final connectCalls = <({String id, String nickname})>[];

  @override
  SessionView build() => const SessionView(
    state: CoreSessionState.connected(clientId: 1, channelId: 5),
    activeServerId: 'other-srv',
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
      ClientView(id: 1, nickname: 'BoundNick', uid: 'uid-bound', channelId: 5),
    ],
    servers: <ServerProfileView>[
      ServerProfileView(
        id: 'bound-srv',
        label: 'Bound Server',
        host: 'bound.example.com',
        port: 9987,
        identityId: 'id-bound',
      ),
    ],
  );

  @override
  Future<bool> connect({
    required String id,
    required String nickname,
    ConnectAuthOptionsView? options,
    bool passwordPrompt = false,
  }) async {
    connectCalls.add((id: id, nickname: nickname));
    return false;
  }
}

class _PasswordRejectingSessionController extends SessionController {
  final removedIds = <String>[];

  @override
  SessionView build() => const SessionView(
    state: CoreSessionState.disconnected(),
    servers: _switchServers,
  );

  @override
  Future<bool> connect({
    required String id,
    required String nickname,
    ConnectAuthOptionsView? options,
    bool passwordPrompt = false,
  }) async {
    state = state.copyWith(
      state: const CoreSessionState.connecting(),
      activeServerId: id,
      busy: true,
    );
    state = state.copyWith(
      state: const CoreSessionState.disconnected(),
      activeServerId: null,
      busy: false,
    );
    throw const CoreError.serverPasswordRequired(message: '1028');
  }

  @override
  Future<void> removeServer(String id) async {
    removedIds.add(id);
    state = state.copyWith(
      servers: state.servers.where((server) => server.id != id).toList(),
    );
  }
}

class _TwoServersSessionController extends SessionController {
  @override
  SessionView build() => const SessionView(
    state: CoreSessionState.disconnected(),
    servers: _switchServers,
  );
}

class _EmptySessionController extends SessionController {
  @override
  SessionView build() =>
      const SessionView(state: CoreSessionState.disconnected(), servers: []);
}

class _UpgradingIdentityController extends SessionController {
  int cancelCalls = 0;

  @override
  SessionView build() => const SessionView(
    state: CoreSessionState.disconnected(),
    servers: _switchServers,
    identityUpgradeTarget: 13,
  );

  @override
  Future<void> cancelIdentityUpgrade() async {
    cancelCalls++;
    state = state.copyWith(identityUpgradeTarget: null);
  }
}

class _ConnectedFirstServerController extends SessionController {
  @override
  SessionView build() => SessionView(
    state: const CoreSessionState.connected(clientId: 1, channelId: 1),
    activeServerId: _switchServers.first.id,
    servers: _switchServers,
  );
}
