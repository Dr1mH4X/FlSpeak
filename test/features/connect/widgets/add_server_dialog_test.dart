import 'dart:async';
import 'dart:ui' show Tristate;

import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/semantics.dart';
import 'package:material_ui/material_ui.dart'
    hide
        ButtonStyle,
        FilledButton,
        IconButton,
        InputDecorationTheme,
        OutlinedButton,
        Switch,
        TextButton,
        TextField;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flspeak/core/preferences.dart';
import 'package:flspeak/core/providers.dart';
import 'package:flspeak/core/server_icon.dart';
import 'package:flspeak/features/connect/connect_page.dart';
import 'package:flspeak/features/connect/widgets/server_row.dart';
import 'package:flspeak/l10n/app_localizations.dart';
import 'package:flspeak/localization.dart';
import 'package:flspeak/theme/app_theme.dart';
import 'package:flspeak/widgets/app_navigation_sidebar.dart';
import 'package:flspeak/widgets/monogram.dart';
import 'package:flspeak/widgets/prism.dart';

final _zh = lookupAppLocalizations(const Locale('zh'));

const _original = ServerProfileView(
  id: 'old.example.com:9987',
  label: 'Original',
  host: 'old.example.com',
  port: 9987,
  explicitPort: true,
);

class _Core extends Fake implements CoreSession {
  _Core({List<ServerProfileView>? servers, IdentityListView? identities})
    : _servers = servers ?? [_original],
      _identities =
          identities ??
          const IdentityListView(activeIdentityId: '', identities: []);

  final List<ServerProfileView> _servers;
  final IdentityListView _identities;
  final changes = StreamController<CoreEvent>.broadcast(sync: true);
  final edits = <({String id, String label, String address})>[];
  final editOptions = <ServerProfileOptionsView?>[];
  bool fail = false;
  @override
  Stream<CoreEvent> events() => changes.stream;
  @override
  Future<List<ServerProfileView>> listServers() async => _servers;
  @override
  Future<List<ServerIconView>> listServerIcons() async => const [];
  @override
  Future<IdentityListView> listIdentities() async => _identities;
  @override
  Future<ServerProfileView> updateServer({
    required String id,
    required String label,
    required String address,
    ServerProfileOptionsView? options,
  }) async {
    edits.add((id: id, label: label, address: address));
    editOptions.add(options);
    if (fail) throw const CoreError.connection(message: 'refused');
    final updated = ServerProfileView(
      id: address,
      label: label,
      host: 'new.example.com',
      port: 9999,
      identityId: options?.identityId,
    );
    changes.add(CoreEvent.servers(profiles: [updated]));
    return updated;
  }
}

Future<ProviderContainer> _mount(WidgetTester tester, _Core core) async {
  tester.view.physicalSize = const Size(1280, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final container = ProviderContainer(
    overrides: [
      coreSessionProvider.overrideWithValue(core),
      preferencesStoreProvider.overrideWithValue(
        PreferencesStore.inMemory(
          preferences: SessionPreferences(
            nickname: 'Test',
            serverIcons: {
              _original.id: ServerIconChoice.preset(ServerIcon.gaming),
            },
            lastConnected: {_original.id: DateTime(2026)},
          ),
        ),
      ),
    ],
  );
  addTearDown(() async {
    container.dispose();
    await core.changes.close();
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
        home: const ConnectPage(),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

Future<void> _openEditor(WidgetTester tester, {required bool homeRow}) async {
  final target = homeRow
      ? find.byType(ServerRow)
      : find.descendant(
          of: find.byType(AppNavigationSidebar),
          matching: find.byType(ServerBadge),
        );
  await tester.tap(target, buttons: kSecondaryButton);
  await tester.pumpAndSettle();
  await tester.tap(find.text(_zh.serverEdit));
  await tester.pumpAndSettle();
}

void main() {
  for (final homeRow in [true, false]) {
    testWidgets(
      '${homeRow ? 'home row' : 'sidebar'} edits the saved profile and migrates its preferences without connecting',
      (tester) async {
        final core = _Core();
        final container = await _mount(tester, core);
        await _openEditor(tester, homeRow: homeRow);
        final sheet = find.byWidgetPredicate(
          (w) => w is Surface && w.shape == formSheetShape,
        );
        final addressField = find.byKey(const ValueKey('server-address-field'));
        final labelField = find.byKey(const ValueKey('server-label-field'));
        expect(
          tester.widget<TextField>(addressField).controller!.text,
          'old.example.com:9987',
        );
        expect(
          tester.widget<TextField>(labelField).controller!.text,
          'Original',
        );
        await tester.enterText(addressField, 'new.example.com:9999');
        await tester.enterText(labelField, 'Renamed');
        await tester.tap(find.byKey(const ValueKey('server-dialog-submit')));
        await tester.pumpAndSettle();
        expect(sheet, findsNothing);
        expect(core.edits, [
          (id: _original.id, label: 'Renamed', address: 'new.example.com:9999'),
        ]);
        final view = container.read(sessionViewProvider);
        expect(view.servers, hasLength(1));
        expect(view.servers.single.label, 'Renamed');
        expect(view.connected, isFalse);
        final preferences = container.read(preferencesProvider);
        expect(
          preferences.serverIcons['new.example.com:9999'],
          ServerIconChoice.preset(ServerIcon.gaming),
        );
        expect(preferences.serverIcons.containsKey(_original.id), isFalse);
        expect(
          preferences.lastConnected['new.example.com:9999'],
          DateTime(2026),
        );
      },
    );
  }

  testWidgets(
    'invalid input and a refused save retain the original profile and editable form',
    (tester) async {
      final core = _Core()..fail = true;
      final container = await _mount(tester, core);
      await _openEditor(tester, homeRow: true);
      final sheet = find.byWidgetPredicate(
        (w) => w is Surface && w.shape == formSheetShape,
      );
      final addressField = find.byKey(const ValueKey('server-address-field'));
      await tester.enterText(addressField, 'https://bad.example.com');
      await tester.tap(find.byKey(const ValueKey('server-dialog-submit')));
      await tester.pumpAndSettle();
      expect(core.edits, isEmpty);
      await tester.enterText(addressField, 'new.example.com:9999');
      await tester.tap(find.byKey(const ValueKey('server-dialog-submit')));
      await tester.pumpAndSettle();
      expect(sheet, findsOneWidget);
      expect(container.read(sessionViewProvider).servers.single, _original);
      expect(
        tester.widget<TextField>(addressField).controller!.text,
        'new.example.com:9999',
      );
      await tester.tap(find.byKey(const ValueKey('server-dialog-cancel')));
      await tester.pumpAndSettle();
      expect(core.edits, hasLength(1));
    },
  );

  testWidgets(
    'server dialog labels input fields, merges required marker, and exposes single-button connection options toggle',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        final core = _Core();
        await _mount(tester, core);
        await _openEditor(tester, homeRow: true);

        final addressNode = tester.getSemantics(
          find.byKey(const ValueKey('server-address-field')),
        );
        expect(
          addressNode.getSemanticsData().flagsCollection.isTextField,
          isTrue,
        );
        expect(addressNode.label, contains(_zh.connectAddressLabel));

        final labelNode = tester.getSemantics(
          find.byKey(const ValueKey('server-label-field')),
        );
        expect(
          labelNode.getSemanticsData().flagsCollection.isTextField,
          isTrue,
        );
        expect(labelNode.label, contains(_zh.serverLabelField));

        // Required asterisk must not split into an isolated semantics node.
        expect(find.semantics.byLabel(RegExp(r'^\s*\*\s*$')), findsNothing);

        final toggleNode = tester.getSemantics(
          find.bySemanticsLabel(_zh.serverConnectionOptions),
        );
        final toggleData = toggleNode.getSemanticsData();
        expect(toggleData.flagsCollection.isButton, isTrue);
        expect(toggleData.hasAction(SemanticsAction.tap), isTrue);
        expect(toggleData.flagsCollection.isExpanded, Tristate.isFalse);
        var nestedButton = false;
        toggleNode.visitChildren((child) {
          if (child.getSemanticsData().flagsCollection.isButton) {
            nestedButton = true;
          }
          return true;
        });
        expect(nestedButton, isFalse);

        tester.semantics.tap(
          find.semantics.byLabel(_zh.serverConnectionOptions),
        );
        await tester.pumpAndSettle();
        expect(
          tester
              .getSemantics(find.bySemanticsLabel(_zh.serverConnectionOptions))
              .getSemanticsData()
              .flagsCollection
              .isExpanded,
          Tristate.isTrue,
        );

        await tester.tap(find.byKey(const ValueKey('server-dialog-cancel')));
        await tester.pumpAndSettle();
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets(
    'server icon picker expands inline without stacking a second modal',
    (tester) async {
      final core = _Core();
      final container = await _mount(tester, core);
      await _openEditor(tester, homeRow: true);

      final modalSurfaces = find.byWidgetPredicate(
        (w) => w is Surface && w.shape == formSheetShape,
      );
      expect(modalSurfaces, findsOneWidget);
      expect(find.byKey(const ValueKey('server-icon-rocket')), findsNothing);

      await tester.tap(find.byKey(const ValueKey('server-icon-change')));
      await tester.pumpAndSettle();

      expect(modalSurfaces, findsOneWidget);
      expect(find.byKey(const ValueKey('server-icon-rocket')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('server-icon-rocket')));
      await tester.pumpAndSettle();

      expect(modalSurfaces, findsOneWidget);
      expect(find.byKey(const ValueKey('server-icon-rocket')), findsNothing);

      await tester.tap(find.byKey(const ValueKey('server-dialog-submit')));
      await tester.pumpAndSettle();

      expect(
        container.read(preferencesProvider).serverIcons[_original.id],
        ServerIconChoice.preset(ServerIcon.rocket),
      );
    },
  );

  testWidgets(
    'accepts bare server nickname and uncompressed uppercase IPv6 literal',
    (tester) async {
      for (final address in const [
        'myclan',
        '[2001:0DB8:0000:0000:0000:0000:0000:0001]:9987',
      ]) {
        final core = _Core();
        await _mount(tester, core);
        await _openEditor(tester, homeRow: true);
        final addressField = find.byKey(const ValueKey('server-address-field'));
        await tester.enterText(addressField, address);
        await tester.tap(find.byKey(const ValueKey('server-dialog-submit')));
        await tester.pumpAndSettle();
        expect(core.edits, [
          (id: _original.id, label: 'Original', address: address),
        ]);
      }
    },
  );

  testWidgets(
    'clearing server label submits empty string and displays host fallback until auto-filled',
    (tester) async {
      final core = _Core();
      await _mount(tester, core);
      await _openEditor(tester, homeRow: true);

      final labelField = find.byKey(const ValueKey('server-label-field'));
      await tester.enterText(labelField, '   ');
      await tester.tap(find.byKey(const ValueKey('server-dialog-submit')));
      await tester.pumpAndSettle();

      expect(core.edits, [
        (id: _original.id, label: '', address: 'old.example.com:9987'),
      ]);
      expect(
        find.descendant(
          of: find.byType(ServerRow),
          matching: find.text('new.example.com'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byType(AppNavigationSidebar),
          matching: find.text('new.example.com'),
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'server identity selector is hidden with a single identity and appears with multiple identities, filtering corrupted and disambiguating duplicate nicknames',
    (tester) async {
      // Single usable identity (even alongside a corrupted slot) -> selector hidden.
      final singleCore = _Core(
        identities: const IdentityListView(
          activeIdentityId: 'id-1',
          identities: <IdentityView>[
            IdentityView(
              id: 'id-1',
              nickname: 'Solo',
              sha1Uid: 'aaaaaa111111',
              sha256Uid: 'sha256-1',
              securityLevel: 8,
              createdAt: 1000,
            ),
            IdentityView(
              id: 'id-broken-only',
              nickname: 'BrokenOnly',
              sha1Uid: '',
              sha256Uid: '',
              securityLevel: 0,
              createdAt: 1500,
              corrupted: true,
            ),
          ],
        ),
      );
      await _mount(tester, singleCore);
      await _openEditor(tester, homeRow: true);
      await tester.tap(
        find.byKey(const ValueKey('server-connection-options-toggle')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('server-identity-selector')),
        findsNothing,
      );
      await tester.tap(find.byKey(const ValueKey('server-dialog-cancel')));
      await tester.pumpAndSettle();

      // Multiple identities (including duplicate nickname + corrupted slot) -> selector shown.
      final multiCore = _Core(
        identities: const IdentityListView(
          activeIdentityId: 'id-1',
          identities: <IdentityView>[
            IdentityView(
              id: 'id-1',
              nickname: 'SameNick',
              sha1Uid: 'abc111999',
              sha256Uid: 'sha256-1',
              securityLevel: 8,
              createdAt: 1000,
            ),
            IdentityView(
              id: 'id-2',
              nickname: 'SameNick',
              sha1Uid: 'def222999',
              sha256Uid: 'sha256-2',
              securityLevel: 12,
              createdAt: 2000,
            ),
            IdentityView(
              id: 'id-corrupted',
              nickname: 'BrokenSlot',
              sha1Uid: '',
              sha256Uid: '',
              securityLevel: 0,
              createdAt: 3000,
              corrupted: true,
            ),
          ],
        ),
      );
      await _mount(tester, multiCore);
      await _openEditor(tester, homeRow: true);
      await tester.tap(
        find.byKey(const ValueKey('server-connection-options-toggle')),
      );
      await tester.pumpAndSettle();

      final selector = find.byKey(const ValueKey('server-identity-selector'));
      expect(selector, findsOneWidget);
      expect(tester.widget(selector), isA<FormSelectField>());
      final labelRect = tester.getRect(find.text(_zh.serverIdentityLabel));
      final selectorRect = tester.getRect(selector);
      expect(labelRect.bottom, lessThanOrEqualTo(selectorRect.top));

      final selectorSurface = tester.widget<PressSurface>(
        find.descendant(of: selector, matching: find.byType(PressSurface)),
      );
      final inputTheme = InputDecorationTheme.of(tester.element(selector));
      expect(selectorSurface.fill, inputTheme.fillColor);
      expect(selectorSurface.side, BorderSide.none);
      final siblingHeight = tester
          .getSize(find.byKey(const ValueKey('server-label-field')))
          .height;
      expect(selectorRect.height, closeTo(siblingHeight, 1.0));

      await tester.tap(selector);
      await tester.pumpAndSettle();

      final menu = find.byType(PopupMenu);
      expect(
        find.descendant(
          of: menu,
          matching: find.text(_zh.serverIdentityFollowActive),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: menu, matching: find.text('SameNick')),
        findsNWidgets(2),
      );
      expect(
        find.descendant(of: menu, matching: find.text('abc111')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: menu, matching: find.text('def222')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: menu, matching: find.text('BrokenSlot')),
        findsNothing,
      );

      await tester.tap(
        find.descendant(of: menu, matching: find.text('def222')),
      );
      await tester.pumpAndSettle();
      expect(find.text('SameNick (def222)'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('server-dialog-submit')));
      await tester.pumpAndSettle();

      expect(multiCore.editOptions.single?.identityId, 'id-2');
    },
  );

  testWidgets(
    'server identity selector disambiguates blank nickname colliding with fallbackNickname',
    (tester) async {
      final core = _Core(
        identities: const IdentityListView(
          activeIdentityId: 'id-blank',
          identities: <IdentityView>[
            IdentityView(
              id: 'id-blank',
              nickname: '   ',
              sha1Uid: 'blk111999',
              sha256Uid: 'sha256-blank',
              securityLevel: 8,
              createdAt: 1000,
            ),
            IdentityView(
              id: 'id-explicit',
              nickname: SessionPreferences.fallbackNickname,
              sha1Uid: 'exp222999',
              sha256Uid: 'sha256-exp',
              securityLevel: 10,
              createdAt: 2000,
            ),
          ],
        ),
      );
      await _mount(tester, core);
      await _openEditor(tester, homeRow: true);
      await tester.tap(
        find.byKey(const ValueKey('server-connection-options-toggle')),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('server-identity-selector')));
      await tester.pumpAndSettle();

      final menu = find.byType(PopupMenu);
      expect(
        find.descendant(
          of: menu,
          matching: find.text(SessionPreferences.fallbackNickname),
        ),
        findsNWidgets(2),
      );
      expect(
        find.descendant(of: menu, matching: find.text('blk111')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: menu, matching: find.text('exp222')),
        findsOneWidget,
      );

      await tester.tap(
        find.descendant(of: menu, matching: find.text('exp222')),
      );
      await tester.pumpAndSettle();
      expect(
        find.text('${SessionPreferences.fallbackNickname} (exp222)'),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('server-dialog-cancel')));
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'editing a server with a bound identity auto-expands connection options and allows clearing binding back to follow active',
    (tester) async {
      const boundServer = ServerProfileView(
        id: 'bound.example.com:9987',
        label: 'Bound',
        host: 'bound.example.com',
        port: 9987,
        identityId: 'id-work',
      );
      final core = _Core(
        servers: const [boundServer],
        identities: const IdentityListView(
          activeIdentityId: 'id-home',
          identities: <IdentityView>[
            IdentityView(
              id: 'id-home',
              nickname: 'HomeNick',
              sha1Uid: 'home111',
              sha256Uid: 'sha256-home',
              securityLevel: 8,
              createdAt: 1000,
            ),
            IdentityView(
              id: 'id-work',
              nickname: 'WorkNick',
              sha1Uid: 'work222',
              sha256Uid: 'sha256-work',
              securityLevel: 12,
              createdAt: 2000,
            ),
          ],
        ),
      );
      await _mount(tester, core);
      await _openEditor(tester, homeRow: true);

      // Connection options auto-expanded with WorkNick selected.
      expect(
        find.byKey(const ValueKey('server-identity-selector')),
        findsOneWidget,
      );
      expect(find.text('WorkNick'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('server-identity-selector')));
      await tester.pumpAndSettle();
      await tester.tap(find.text(_zh.serverIdentityFollowActive));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('server-dialog-submit')));
      await tester.pumpAndSettle();

      expect(core.editOptions.single?.identityId, isNull);
    },
  );

  testWidgets(
    'delayed identity PopupMenuItem callback does not throw if dialog is disposed before menu closes',
    (tester) async {
      final core = _Core(
        identities: const IdentityListView(
          activeIdentityId: 'id-1',
          identities: <IdentityView>[
            IdentityView(
              id: 'id-1',
              nickname: 'HomeNick',
              sha1Uid: 'home111',
              sha256Uid: 'sha256-home',
              securityLevel: 8,
              createdAt: 1000,
            ),
            IdentityView(
              id: 'id-2',
              nickname: 'WorkNick',
              sha1Uid: 'work222',
              sha256Uid: 'sha256-work',
              securityLevel: 12,
              createdAt: 2000,
            ),
          ],
        ),
      );
      await _mount(tester, core);
      await _openEditor(tester, homeRow: true);
      await tester.tap(
        find.byKey(const ValueKey('server-connection-options-toggle')),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('server-identity-selector')));
      await tester.pumpAndSettle();

      // Tap a menu item (triggers delayed callback after morph), then immediately tear down the widget tree.
      await tester.tap(find.text('WorkNick'));
      await tester.pump(const Duration(milliseconds: 20));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
    },
  );
}
