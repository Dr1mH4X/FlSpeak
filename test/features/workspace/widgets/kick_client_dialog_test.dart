import 'dart:async';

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
import 'package:flspeak/core/providers.dart';
import 'package:flspeak/l10n/app_localizations.dart';
import 'package:flspeak/localization.dart';
import 'package:flspeak/features/workspace/widgets/client_actions.dart';
import 'package:flspeak/theme/app_theme.dart';
import 'package:flspeak/widgets/prism.dart';

final _zh = lookupAppLocalizations(const Locale('zh'));
final _en = lookupAppLocalizations(const Locale('en'));

const _peer = ClientView(id: 2, nickname: 'Peer', uid: 'peer', channelId: 5);

class _Controller extends SessionController {
  final calls =
      <
        ({
          String uid,
          int id,
          int channel,
          KickTarget target,
          String reason,
          int epoch,
        })
      >[];
  Completer<bool>? pending;
  @override
  SessionView build() => const SessionView(
    activeServerId: 'server',
    connectionEpoch: 3,
    state: CoreSessionState.connected(clientId: 1, channelId: 5),
    clients: [_peer],
  );
  @override
  Future<bool> kickClient(
    ClientView client,
    KickTarget target,
    String reason,
    int connectionEpoch,
  ) {
    calls.add((
      uid: client.uid,
      id: client.id,
      channel: client.channelId,
      target: target,
      reason: reason,
      epoch: connectionEpoch,
    ));
    pending = Completer<bool>();
    return pending!.future;
  }

  void replacePeerConnection() => state = state.copyWith(
    clients: [
      const ClientView(id: 3, nickname: 'Peer', uid: 'peer', channelId: 5),
    ],
  );

  void reconnect() => state = state.copyWith(connectionEpoch: 4);
  void bumpAccessRevision() =>
      state = state.copyWith(accessRevision: state.accessRevision + 1);
  void switchServer(String id) =>
      state = state.copyWith(activeServerId: id, connectionEpoch: 5);
  void setConnected(bool value) => state = state.copyWith(
    state: value
        ? const CoreSessionState.connected(clientId: 1, channelId: 5)
        : const CoreSessionState.disconnected(),
  );
  void setBusy(bool value) => state = state.copyWith(busy: value);
  void moveSelfToChannel(int channelId) => state = state.copyWith(
    state: CoreSessionState.connected(clientId: 1, channelId: channelId),
  );
  void removePeer() => state = state.copyWith(clients: const []);
  void restorePeer() => state = state.copyWith(clients: const [_peer]);
  void replacePeerSlot() => state = state.copyWith(
    clients: [
      const ClientView(id: 2, nickname: 'Other', uid: 'other', channelId: 5),
    ],
  );
  void movePeer() => state = state.copyWith(
    clients: [
      const ClientView(id: 2, nickname: 'Peer', uid: 'peer', channelId: 9),
    ],
  );
}

class _Access {
  _Access({
    required this.channel,
    required this.server,
    this.channelPower = 50,
    this.serverPower = 50,
  });
  bool channel;
  bool server;
  int channelPower;
  int serverPower;
  int? connectionEpoch = 42;
  Completer<AccessView>? pending;
  Error? error;
}

Future<void> _openActionsMenu(
  WidgetTester tester, {
  bool compactMenuOnTap = false,
}) async {
  if (compactMenuOnTap) {
    await tester.tap(find.byType(ClientActionsButton));
    await tester.pumpAndSettle();
    return;
  }
  final more = find.byWidgetPredicate(
    (w) => w is GlyphIcon && w.glyph == Glyphs.more,
  );
  if (more.evaluate().isNotEmpty) {
    await tester.tap(more);
  } else {
    await tester.tap(
      find.byType(ClientActionsButton),
      buttons: kSecondaryButton,
    );
  }
  await tester.pumpAndSettle();
}

Future<({ProviderContainer container, _Controller controller, _Access access})>
_mount(
  WidgetTester tester, {
  bool channel = true,
  bool server = true,
  int channelPower = 50,
  int serverPower = 50,
  Locale locale = const Locale('zh'),
  TextScaler textScaler = TextScaler.noScaling,
  bool compactMenuOnTap = false,
}) async {
  final controller = _Controller();
  final access = _Access(
    channel: channel,
    server: server,
    channelPower: channelPower,
    serverPower: serverPower,
  );
  final container = ProviderContainer(
    retry: (retryCount, error) => null,
    overrides: [
      sessionViewProvider.overrideWith(() => controller),
      sessionAccessProvider.overrideWith((ref) async {
        ref.watch(
          sessionViewProvider.select(
            (v) => (
              v.connected,
              v.connectionEpoch,
              v.selfChannelId,
              v.accessRevision,
            ),
          ),
        );
        final error = access.error;
        if (error != null) {
          throw error;
        }
        final pending = access.pending;
        if (pending != null) {
          return pending.future;
        }
        return AccessView(
          kickChannelPower: access.channelPower,
          kickServerPower: access.serverPower,
          canKickChannel: access.channel,
          canKickServer: access.server,
          connectionEpoch: access.connectionEpoch,
        );
      }),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildAppTheme(Brightness.light),
        locale: locale,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: textScaler),
          child: PrismRootScope(brightness: Brightness.light, child: child!),
        ),
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: ClientActionsButton(
            client: _peer,
            compactMenuOnTap: compactMenuOnTap,
            child: const SizedBox(width: 120, height: 40),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await _openActionsMenu(tester, compactMenuOnTap: compactMenuOnTap);
  return (container: container, controller: controller, access: access);
}

List<PopupMenuItem> _openPopupItems(WidgetTester tester) =>
    tester.widget<PopupMenu>(find.byType(PopupMenu)).items;

PopupMenuItem _popupMenuItemByLabel(WidgetTester tester, String label) =>
    _openPopupItems(tester).firstWhere((item) => item.label == label);

void _expectKickActionsHidden(List<PopupMenuItem> items) {
  expect(
    items.map((item) => item.label),
    isNot(anyOf(contains(_zh.kickChannel), contains(_zh.kickServer))),
  );
}

Future<void> _expectLiveKickToggleAndConfirm(
  WidgetTester tester,
  ({ProviderContainer container, _Controller controller, _Access access})
  context,
) async {
  _expectKickActionsHidden(_openPopupItems(tester));

  context.access.channel = true;
  context.container.invalidate(sessionAccessProvider);
  await tester.pumpAndSettle();

  final channelItem = _popupMenuItemByLabel(tester, _zh.kickChannel);
  expect(channelItem.onPressed, isNotNull);
  expect(channelItem.danger, isTrue);
  expect(
    _openPopupItems(tester).map((item) => item.label),
    isNot(contains(_zh.kickServer)),
  );

  context.access.channel = false;
  context.container.invalidate(sessionAccessProvider);
  await tester.pumpAndSettle();
  _expectKickActionsHidden(_openPopupItems(tester));

  context.access.channel = true;
  context.container.invalidate(sessionAccessProvider);
  await tester.pumpAndSettle();
  await tester.tap(find.text(_zh.kickChannel));
  await tester.pumpAndSettle();
  expect(find.byKey(const ValueKey('kick-confirm')), findsOneWidget);
}

void main() {
  testWidgets('kick confirmation fits a small screen with large English text', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await _mount(
      tester,
      locale: const Locale('en'),
      textScaler: const TextScaler.linear(2),
    );
    await tester.tap(find.text(_en.kickServer));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('kick-confirm')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'open desktop right-click menu updates live on promotion and demotion without reopening; raw power alone cannot show kicks',
    (tester) async {
      final context = await _mount(
        tester,
        channel: false,
        server: false,
        channelPower: 75,
        serverPower: 75,
      );
      await _expectLiveKickToggleAndConfirm(tester, context);
    },
  );

  testWidgets(
    'server kick requires confirmation, prevents duplicates and retains reason after refusal',
    (tester) async {
      final context = await _mount(tester);
      await tester.tap(find.text(_zh.kickServer));
      await tester.pumpAndSettle();
      expect(context.controller.calls, isEmpty);
      await tester.enterText(
        find.byKey(const ValueKey('kick-reason-field')),
        'reason | test',
      );
      await tester.tap(find.byKey(const ValueKey('kick-confirm')));
      await tester.pump();
      expect(
        tester
            .widget<FilledButton>(find.byKey(const ValueKey('kick-confirm')))
            .onPressed,
        isNull,
      );
      expect(context.controller.calls.single, (
        uid: 'peer',
        id: 2,
        channel: 5,
        target: KickTarget.server,
        reason: 'reason | test',
        epoch: 42,
      ));
      context.controller.pending!.complete(false);
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'reason | test',
      );
      await tester.tap(find.byKey(const ValueKey('kick-confirm')));
      await tester.pump();
      context.controller.pending!.complete(true);
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsNothing);
      expect(context.controller.calls, hasLength(2));
    },
  );

  testWidgets('cancel makes no request; channel kick allows an empty reason', (
    tester,
  ) async {
    final context = await _mount(tester);
    await tester.tap(find.text(_zh.kickChannel));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('kick-cancel')));
    await tester.pumpAndSettle();
    expect(context.controller.calls, isEmpty);
    await _openActionsMenu(tester);
    await tester.tap(find.text(_zh.kickChannel));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('kick-confirm')));
    await tester.pump();
    expect(context.controller.calls.single.target, KickTarget.channel);
    expect(context.controller.calls.single.reason, '');
    context.controller.pending!.complete(true);
    await tester.pumpAndSettle();
  });

  testWidgets('reconnect invalidates an open confirmation', (tester) async {
    final context = await _mount(tester);
    await tester.tap(find.text(_zh.kickServer));
    await tester.pumpAndSettle();
    context.controller.reconnect();
    await tester.pumpAndSettle();
    expect(find.text(_zh.kickConnectionChanged), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(find.byKey(const ValueKey('kick-confirm')))
          .onPressed,
      isNull,
    );
    expect(context.controller.calls, isEmpty);
  });

  testWidgets(
    'channel move and permission revocation disable a pending confirmation',
    (tester) async {
      final context = await _mount(tester);
      await tester.tap(find.text(_zh.kickChannel));
      await tester.pumpAndSettle();
      context.access.channel = false;
      context.container.invalidate(sessionAccessProvider);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<FilledButton>(find.byKey(const ValueKey('kick-confirm')))
            .onPressed,
        isNull,
      );
      context.access.channel = true;
      context.container.invalidate(sessionAccessProvider);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<FilledButton>(find.byKey(const ValueKey('kick-confirm')))
            .onPressed,
        isNotNull,
      );
      context.controller.movePeer();
      await tester.pumpAndSettle();
      expect(find.text(_zh.kickTargetUnavailable), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(find.byKey(const ValueKey('kick-confirm')))
            .onPressed,
        isNull,
      );
      expect(context.controller.calls, isEmpty);
    },
  );

  testWidgets(
    'menu cannot open when disconnected or busy, hides kicks when epoch is missing, and ignores unmounted callback',
    (tester) async {
      final context = await _mount(tester);
      final channelItem = _popupMenuItemByLabel(tester, _zh.kickChannel);
      final capturedOnPressed = channelItem.onPressed;
      expect(capturedOnPressed, isNotNull);
      expect(channelItem.danger, isTrue);

      await tester.tapAt(Offset.zero);
      await tester.pumpAndSettle();

      context.controller.setBusy(true);
      await tester.pumpAndSettle();
      await _openActionsMenu(tester);
      expect(find.byType(PopupMenu), findsNothing);

      context.controller.setBusy(false);
      context.controller.setConnected(false);
      await tester.pumpAndSettle();
      await _openActionsMenu(tester);
      expect(find.byType(PopupMenu), findsNothing);

      context.controller.setConnected(true);
      context.access.connectionEpoch = null;
      context.container.invalidate(sessionAccessProvider);
      await tester.pumpAndSettle();
      await _openActionsMenu(tester);
      _expectKickActionsHidden(_openPopupItems(tester));

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      expect(capturedOnPressed, returnsNormally);
      expect(tester.takeException(), isNull);
      expect(context.controller.calls, isEmpty);
    },
  );

  testWidgets(
    'open menu stays steady during same-connection reload and closes cleanly on disconnect or server switch',
    (tester) async {
      final context = await _mount(tester, channel: true, server: false);
      expect(_popupMenuItemByLabel(tester, _zh.kickChannel).danger, isTrue);

      final reload = Completer<AccessView>();
      context.access.pending = reload;
      context.controller.bumpAccessRevision();
      await tester.pump();
      expect(_popupMenuItemByLabel(tester, _zh.kickChannel).danger, isTrue);

      reload.complete(
        const AccessView(
          canKickChannel: false,
          canKickServer: false,
          connectionEpoch: 42,
        ),
      );
      context.access.pending = null;
      await tester.pumpAndSettle();
      _expectKickActionsHidden(_openPopupItems(tester));

      context.controller.setConnected(false);
      await tester.pumpAndSettle();
      expect(find.byType(PopupMenu), findsNothing);

      context.controller.setConnected(true);
      context.access.channel = true;
      context.container.invalidate(sessionAccessProvider);
      await tester.pumpAndSettle();
      await _openActionsMenu(tester);
      expect(_popupMenuItemByLabel(tester, _zh.kickChannel).danger, isTrue);

      final nextServerPending = Completer<AccessView>();
      context.access.pending = nextServerPending;
      context.controller.switchServer('other');
      await tester.pumpAndSettle();
      expect(find.byType(PopupMenu), findsNothing);

      await _openActionsMenu(tester);
      _expectKickActionsHidden(_openPopupItems(tester));
      nextServerPending.complete(
        const AccessView(
          canKickChannel: false,
          canKickServer: false,
          connectionEpoch: 99,
        ),
      );
      await tester.pumpAndSettle();
      _expectKickActionsHidden(_openPopupItems(tester));
    },
  );

  testWidgets(
    'compact tap popup menu updates live on promotion and demotion, opens confirm, and closes on disconnect',
    (tester) async {
      final context = await _mount(
        tester,
        channel: false,
        server: false,
        compactMenuOnTap: true,
      );
      await _expectLiveKickToggleAndConfirm(tester, context);

      await tester.tap(find.byKey(const ValueKey('kick-cancel')));
      await tester.pumpAndSettle();
      await _openActionsMenu(tester, compactMenuOnTap: true);
      expect(_popupMenuItemByLabel(tester, _zh.kickChannel).danger, isTrue);

      context.controller.setConnected(false);
      await tester.pumpAndSettle();
      expect(find.byType(PopupMenu), findsNothing);
    },
  );

  testWidgets(
    'narrow three-dot menu updates live on promotion and demotion and opens kick confirmation',
    (tester) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final context = await _mount(tester, channel: false, server: false);
      await _expectLiveKickToggleAndConfirm(tester, context);
    },
  );

  testWidgets(
    'open menu closes when target leaves or slot UID changes, drops cached access across channels and errors, and closes on access epoch change',
    (tester) async {
      final context = await _mount(tester, channel: true, server: false);
      expect(_popupMenuItemByLabel(tester, _zh.kickChannel).danger, isTrue);

      // Same-connection self channel change drops previous channel's access while loading.
      final channelReload = Completer<AccessView>();
      context.access.pending = channelReload;
      context.controller.moveSelfToChannel(9);
      await tester.pump();
      _expectKickActionsHidden(_openPopupItems(tester));
      channelReload.complete(
        const AccessView(
          canKickChannel: true,
          canKickServer: false,
          connectionEpoch: 42,
        ),
      );
      context.access.pending = null;
      await tester.pumpAndSettle();
      expect(_popupMenuItemByLabel(tester, _zh.kickChannel).danger, isTrue);

      // Access error hides kick items without throwing.
      context.access.error = StateError('access failed');
      context.container.invalidate(sessionAccessProvider);
      await tester.pumpAndSettle();
      _expectKickActionsHidden(_openPopupItems(tester));

      context.access.error = null;
      context.container.invalidate(sessionAccessProvider);
      await tester.pumpAndSettle();
      expect(_popupMenuItemByLabel(tester, _zh.kickChannel).danger, isTrue);

      // Rust AccessView.connectionEpoch change closes menu and never displays the new epoch's grant,
      // even if sessionAccessProvider re-enters AsyncLoading before the post-frame pop runs.
      final nextEpoch = Completer<AccessView>();
      context.access.pending = nextEpoch;
      context.access.connectionEpoch = 43;
      context.container.invalidate(sessionAccessProvider);
      await tester.pump();
      nextEpoch.complete(
        const AccessView(
          canKickChannel: true,
          canKickServer: false,
          connectionEpoch: 43,
        ),
      );
      context.access.pending = null;
      await tester.pump();
      await tester.pump();
      expect(find.byType(PopupMenu), findsNothing);
      context.access.pending = Completer<AccessView>();
      context.controller.bumpAccessRevision();
      await tester.pumpAndSettle();
      expect(find.byType(PopupMenu), findsNothing);
      context.access.pending = null;
      context.container.invalidate(sessionAccessProvider);
      await tester.pumpAndSettle();

      // Target leaving closes the open menu.
      await _openActionsMenu(tester);
      expect(_popupMenuItemByLabel(tester, _zh.kickChannel).danger, isTrue);
      context.controller.removePeer();
      await tester.pumpAndSettle();
      expect(find.byType(PopupMenu), findsNothing);

      // Same client ID replaced by a different UID closes the open menu.
      context.controller.restorePeer();
      await tester.pumpAndSettle();
      await _openActionsMenu(tester);
      expect(_popupMenuItemByLabel(tester, _zh.kickChannel).danger, isTrue);
      context.controller.replacePeerSlot();
      await tester.pumpAndSettle();
      expect(find.byType(PopupMenu), findsNothing);
    },
  );

  testWidgets(
    'compactMenuOnTap calls onShowDetails instead of opening popup when busy or disconnected',
    (tester) async {
      final controller = _Controller();
      var detailsCalls = 0;
      final container = ProviderContainer(
        retry: (retryCount, error) => null,
        overrides: [
          sessionViewProvider.overrideWith(() => controller),
          sessionAccessProvider.overrideWith(
            (ref) async => const AccessView(
              canKickChannel: true,
              canKickServer: true,
              connectionEpoch: 42,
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
            builder: (context, child) =>
                PrismRootScope(brightness: Brightness.light, child: child!),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: ClientActionsButton(
                client: _peer,
                compactMenuOnTap: true,
                onShowDetails: () => detailsCalls++,
                child: const SizedBox(width: 120, height: 40),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      controller.setBusy(true);
      await tester.pumpAndSettle();
      await tester.tap(find.byType(ClientActionsButton));
      await tester.pumpAndSettle();
      expect(find.byType(PopupMenu), findsNothing);
      expect(detailsCalls, 1);

      controller.setBusy(false);
      controller.setConnected(false);
      await tester.pumpAndSettle();
      await tester.tap(find.byType(ClientActionsButton));
      await tester.pumpAndSettle();
      expect(find.byType(PopupMenu), findsNothing);
      expect(detailsCalls, 2);
    },
  );

  testWidgets(
    'PopupAnchor menus close automatically when host widget is disposed',
    (tester) async {
      for (final compact in [true, false]) {
        if (!compact) {
          tester.view.physicalSize = const Size(400, 800);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
        } else {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        }
        final showHost = ValueNotifier<bool>(true);
        addTearDown(showHost.dispose);
        final controller = _Controller();
        final container = ProviderContainer(
          retry: (retryCount, error) => null,
          overrides: [
            sessionViewProvider.overrideWith(() => controller),
            sessionAccessProvider.overrideWith(
              (ref) async => const AccessView(
                canKickChannel: true,
                canKickServer: false,
                connectionEpoch: 42,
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
              builder: (context, child) =>
                  PrismRootScope(brightness: Brightness.light, child: child!),
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: Scaffold(
                body: ValueListenableBuilder<bool>(
                  valueListenable: showHost,
                  builder: (_, visible, _) => visible
                      ? ClientActionsButton(
                          client: _peer,
                          compactMenuOnTap: compact,
                          child: const SizedBox(width: 120, height: 40),
                        )
                      : const SizedBox.shrink(),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await _openActionsMenu(tester, compactMenuOnTap: compact);
        expect(find.byType(PopupMenu), findsOneWidget);

        showHost.value = false;
        await tester.pumpAndSettle();
        expect(find.byType(PopupMenu), findsNothing);
        expect(tester.takeException(), isNull);
      }
    },
  );
}
