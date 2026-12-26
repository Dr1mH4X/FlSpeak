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
  final changes = StreamController<CoreEvent>.broadcast(sync: true);
  final edits = <({String id, String label, String address})>[];
  bool fail = false;
  @override
  Stream<CoreEvent> events() => changes.stream;
  @override
  Future<List<ServerProfileView>> listServers() async => [_original];
  @override
  Future<List<ServerIconView>> listServerIcons() async => const [];
  @override
  Future<ServerProfileView> updateServer({
    required String id,
    required String label,
    required String address,
    ServerProfileOptionsView? options,
  }) async {
    edits.add((id: id, label: label, address: address));
    if (fail) throw const CoreError.connection(message: 'refused');
    final updated = ServerProfileView(
      id: address,
      label: label,
      host: 'new.example.com',
      port: 9999,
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
      await tester.enterText(addressField, 'nickname');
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
}
