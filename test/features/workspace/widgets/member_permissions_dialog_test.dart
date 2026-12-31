import 'dart:async';
import 'dart:ui' show CheckedState, Tristate;

import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/gestures.dart';
import 'package:flutter/semantics.dart';
import 'package:material_ui/material_ui.dart'
    hide
        ButtonStyle,
        Card,
        Divider,
        FilledButton,
        IconButton,
        OutlinedButton,
        PopupMenuItem,
        Switch,
        TextButton;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flspeak/core/models.dart';
import 'package:flspeak/core/providers.dart';
import 'package:flspeak/features/workspace/widgets/client_actions.dart';
import 'package:flspeak/features/workspace/widgets/member_permissions_dialog.dart';
import 'package:flspeak/l10n/app_localizations.dart';
import 'package:flspeak/localization.dart';
import 'package:flspeak/theme/app_theme.dart';
import 'package:flspeak/widgets/prism.dart';

final _zh = lookupAppLocalizations(const Locale('zh'));

class _Controller extends SessionController {
  _Controller({this.channels = const []});

  final List<ChannelView> channels;
  final changes =
      <
        ({
          String uid,
          int? clientId,
          int group,
          int channelId,
          GroupKind kind,
          bool enabled,
        })
      >[];

  @override
  SessionView build() => SessionView(
    state: const CoreSessionState.connected(clientId: 1, channelId: 5),
    channels: channels,
    clients: const [
      ClientView(id: 1, nickname: 'Self', uid: 'self', channelId: 5),
      ClientView(id: 2, nickname: 'Peer', uid: 'peer', channelId: 5),
    ],
  );

  @override
  Future<bool> setMemberGroup(
    String uid,
    MemberGroupView group,
    bool enabled, {
    int? clientId,
  }) async {
    changes.add((
      uid: uid,
      clientId: clientId,
      group: group.id,
      channelId: group.channelId,
      kind: group.kind,
      enabled: enabled,
    ));
    return true;
  }
}

class _LiveCore extends Fake implements CoreSession {
  _LiveCore(this.eventsController);

  final StreamController<CoreEvent> eventsController;
  final List<Future<List<MemberGroupView>> Function()> groupResponses = [];
  final List<
    ({
      String uid,
      int clientId,
      int groupId,
      int channelId,
      GroupKind kind,
      bool enabled,
    })
  >
  groupUpdates = [];
  int memberGroupsCalls = 0;

  @override
  Stream<CoreEvent> events() => eventsController.stream;

  @override
  Future<List<ServerProfileView>> listServers() async => const [];

  @override
  Future<List<ServerIconView>> listServerIcons() async => const [];

  @override
  Future<IdentityListView> listIdentities() async =>
      const IdentityListView(activeIdentityId: '', identities: []);

  @override
  Future<AccessView> access() async => const AccessView(
    memberAddPower: 50,
    memberRemovePower: 50,
    canManageMembers: true,
  );

  @override
  Future<List<MemberGroupView>> memberGroups({
    required String uid,
    required int clientId,
  }) {
    final index = memberGroupsCalls++;
    if (index < groupResponses.length) {
      return groupResponses[index]();
    }
    return Future<List<MemberGroupView>>.value(_groups);
  }

  @override
  Future<void> setMemberGroup({
    required String uid,
    required int clientId,
    required int groupId,
    required int channelId,
    required GroupKind kind,
    required bool enabled,
  }) async {
    groupUpdates.add((
      uid: uid,
      clientId: clientId,
      groupId: groupId,
      channelId: channelId,
      kind: kind,
      enabled: enabled,
    ));
  }
}

const _groups = [
  MemberGroupView(
    channelId: 5,
    id: 6,
    name: 'Server Admin',
    kind: GroupKind.server,
    member: false,
    canAdd: false,
    canRemove: false,
  ),
  MemberGroupView(
    channelId: 5,
    id: 7,
    name: 'Normal',
    kind: GroupKind.server,
    member: false,
    canAdd: true,
    canRemove: true,
  ),
  MemberGroupView(
    channelId: 5,
    id: 8,
    name: 'Guest',
    kind: GroupKind.channel,
    member: true,
    canAdd: true,
    canRemove: true,
  ),
  MemberGroupView(
    channelId: 5,
    id: 12,
    name: 'Operator',
    kind: GroupKind.channel,
    member: false,
    canAdd: true,
    canRemove: true,
  ),
  MemberGroupView(
    channelId: 5,
    id: 13,
    name: 'Locked Role',
    kind: GroupKind.channel,
    member: false,
    canAdd: false,
    canRemove: false,
  ),
];

Future<ProviderContainer> _mount(
  WidgetTester tester, {
  required bool allowed,
  List<MemberGroupView> groups = _groups,
  List<ChannelView> channels = const [],
  Brightness brightness = Brightness.light,
  bool pureBlack = false,
}) async {
  final container = ProviderContainer(
    overrides: [
      sessionViewProvider.overrideWith(() => _Controller(channels: channels)),
      sessionAccessProvider.overrideWith(
        (ref) async => AccessView(
          memberAddPower: 50,
          memberRemovePower: 50,
          canManageMembers: allowed,
        ),
      ),
      memberGroupsProvider((clientId: 2, uid: 'peer'))
          .overrideWith((ref) async => groups),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildAppTheme(brightness, pureBlack: pureBlack),
        locale: const Locale('zh'),
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => PrismRootScope(
          brightness: brightness,
          pureBlack: pureBlack,
          child: child!,
        ),
        home: const Scaffold(
          body: ClientActionsButton(
            client: ClientView(
              id: 2,
              nickname: 'Peer',
              uid: 'peer',
              channelId: 5,
            ),
            child: SizedBox(width: 120, height: 40),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.byType(ClientActionsButton), buttons: kSecondaryButton);
  await tester.pumpAndSettle();
  return container;
}

void main() {
  testWidgets('ordinary user sees a disabled permission management action', (
    tester,
  ) async {
    await _mount(tester, allowed: false);
    final button = tester
        .widget<PopupMenu>(find.byType(PopupMenu))
        .items
        .firstWhere((item) => item.label == _zh.memberPermissions);
    expect(button.onPressed, isNull);
  });

  testWidgets(
    'dialog shows target nickname in header without bottom close button and toggles assignable server roles via whole-row tap',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        final container = await _mount(tester, allowed: true);
        await tester.tap(find.text(_zh.memberPermissions));
        await tester.pumpAndSettle();

        // Target nickname sits in modal header description; redundant bottom Close button is gone.
        expect(find.text(_zh.memberPermissions), findsOneWidget);
        expect(find.text('Peer'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('member-permissions-close')),
          findsNothing,
        );
        expect(find.text(_zh.commonClose), findsNothing);

        // Grouped list headers and rows are rendered with Prism primitives.
        expect(find.byType(ListHeader), findsNWidgets(2));
        expect(
          find.byKey(const ValueKey('member-group-server-6')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('member-group-server-7')),
          findsOneWidget,
        );

        final adminSwitch = tester.widget<Switch>(
          find.byKey(const ValueKey('member-group-switch-6')),
        );
        final normalSwitch = tester.widget<Switch>(
          find.byKey(const ValueKey('member-group-switch-7')),
        );
        expect(adminSwitch.onChanged, isNull);
        expect(normalSwitch.onChanged, isNotNull);

        // Single-layer toggled semantics on server group rows.
        final normalSemantics = tester
            .getSemantics(find.byKey(const ValueKey('member-group-server-7')))
            .getSemanticsData();
        expect(normalSemantics.label, 'Normal');
        expect(normalSemantics.flagsCollection.isToggled, Tristate.isFalse);
        expect(normalSemantics.hasAction(SemanticsAction.tap), isTrue);

        // Disabled server group row tap does nothing.
        await tester.tap(find.text('Server Admin'));
        await tester.pumpAndSettle();
        expect(
          (container.read(sessionViewProvider.notifier) as _Controller).changes,
          isEmpty,
        );

        // Whole-row tap on title toggles the assignable server group.
        await tester.tap(find.text('Normal'));
        await tester.pumpAndSettle();
        expect(
          (container.read(sessionViewProvider.notifier) as _Controller).changes,
          [
            (
              uid: 'peer',
              clientId: 2,
              group: 7,
              channelId: 5,
              kind: GroupKind.server,
              enabled: true,
            ),
          ],
        );
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets(
    'channel group rows use whole-row radio selection, mark direct current as non-clickable, and block disabled rows',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        final container = await _mount(tester, allowed: true);
        await tester.tap(find.text(_zh.memberPermissions));
        await tester.pumpAndSettle();

        final directRow = tester.widget<DecorationListItem>(
          find.byKey(const ValueKey('member-group-channel-8')),
        );
        expect(directRow.radio, isTrue);
        expect(directRow.isSelected, isTrue);
        expect(directRow.onPressed, isNull);
        expect(
          find.byKey(const ValueKey('member-group-channel-selected-8')),
          findsOneWidget,
        );

        final assignableRow = tester.widget<DecorationListItem>(
          find.byKey(const ValueKey('member-group-channel-12')),
        );
        expect(assignableRow.radio, isTrue);
        expect(assignableRow.isSelected, isFalse);
        expect(assignableRow.onPressed, isNotNull);
        expect(
          find.byKey(const ValueKey('member-group-channel-selected-12')),
          findsNothing,
        );

        final lockedRow = tester.widget<DecorationListItem>(
          find.byKey(const ValueKey('member-group-channel-13')),
        );
        expect(lockedRow.radio, isTrue);
        expect(lockedRow.isSelected, isFalse);
        expect(lockedRow.onPressed, isNull);

        // Verify mutually exclusive radio semantics on direct-current and clickable rows.
        final directSemantics = tester
            .getSemantics(find.byKey(const ValueKey('member-group-channel-8')))
            .getSemanticsData();
        expect(
          directSemantics.flagsCollection.isInMutuallyExclusiveGroup,
          isTrue,
        );
        expect(directSemantics.flagsCollection.isChecked, CheckedState.isTrue);
        expect(directSemantics.flagsCollection.isSelected, Tristate.isTrue);
        expect(directSemantics.hasAction(SemanticsAction.tap), isFalse);

        final assignableSemantics = tester
            .getSemantics(find.byKey(const ValueKey('member-group-channel-12')))
            .getSemanticsData();
        expect(
          assignableSemantics.flagsCollection.isInMutuallyExclusiveGroup,
          isTrue,
        );
        expect(
          assignableSemantics.flagsCollection.isChecked,
          CheckedState.isFalse,
        );
        expect(assignableSemantics.hasAction(SemanticsAction.tap), isTrue);

        // Tapping direct-current or locked rows produces no RPC.
        await tester.tap(find.byKey(const ValueKey('member-group-channel-8')));
        await tester.tap(find.byKey(const ValueKey('member-group-channel-13')));
        await tester.pumpAndSettle();
        expect(
          (container.read(sessionViewProvider.notifier) as _Controller).changes,
          isEmpty,
        );

        // Tapping assignable channel group row directly assigns it.
        await tester.tap(find.byKey(const ValueKey('member-group-channel-12')));
        await tester.pumpAndSettle();
        expect(
          (container.read(sessionViewProvider.notifier) as _Controller).changes,
          [
            (
              uid: 'peer',
              clientId: 2,
              group: 12,
              channelId: 5,
              kind: GroupKind.channel,
              enabled: true,
            ),
          ],
        );
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets(
    'inherited channel group distinguishes clickable-to-pin from locked, uses semanticHint without hardcoded punctuation, and allows whole-row tap to pin',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        const inheritedGroups = [
          MemberGroupView(
            channelId: 5,
            id: 9,
            name: 'Channel Admin',
            kind: GroupKind.channel,
            member: true,
            canAdd: true,
            canRemove: true,
            inherited: true,
            inheritedChannelId: 2,
          ),
          MemberGroupView(
            channelId: 5,
            id: 10,
            name: 'Voice',
            kind: GroupKind.channel,
            member: true,
            canAdd: false,
            canRemove: false,
            inherited: true,
            inheritedChannelId: 999,
          ),
          MemberGroupView(
            channelId: 5,
            id: 8,
            name: 'Guest',
            kind: GroupKind.channel,
            member: true,
            canAdd: true,
            canRemove: true,
            inherited: false,
          ),
          MemberGroupView(
            channelId: 5,
            id: 12,
            name: 'Operator',
            kind: GroupKind.channel,
            member: false,
            canAdd: true,
            canRemove: true,
          ),
        ];
        final container = await _mount(
          tester,
          allowed: true,
          groups: inheritedGroups,
          channels: const [
            ChannelView(
              id: 2,
              parentId: 0,
              name: '[cspacer0]Parent Lobby',
              description: '',
            ),
            ChannelView(id: 5, parentId: 2, name: 'Sub Room', description: ''),
          ],
        );

        await tester.tap(find.text(_zh.memberPermissions));
        await tester.pumpAndSettle();

        // Empty server groups section is hidden completely.
        expect(find.text(_zh.serverGroups), findsNothing);
        expect(find.text(_zh.channelGroups), findsOneWidget);
        expect(find.byType(ListHeader), findsOneWidget);

        final dialogScheme = Theme.of(
          tester.element(find.byKey(const ValueKey('member-group-channel-9'))),
        ).colorScheme;
        final disabledColor = dialogScheme.onSurface.withValues(alpha: 0.38);

        // Clickable-to-pin inherited group has active title color + onSurfaceVariant check mark.
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('member-group-inherited-9')),
            matching: find.text(_zh.groupInheritedFrom('Parent Lobby')),
          ),
          findsOneWidget,
        );
        final clickableInheritedTitle = tester.widget<Text>(
          find.descendant(
            of: find.byKey(const ValueKey('member-group-channel-9')),
            matching: find.text('Channel Admin'),
          ),
        );
        expect(clickableInheritedTitle.style?.color, dialogScheme.onSurface);
        final inheritedMark = tester.widget<GlyphIcon>(
          find.byKey(const ValueKey('member-group-channel-inherited-mark-9')),
        );
        expect(inheritedMark.color, dialogScheme.onSurfaceVariant);

        // Locked inherited group (canAdd: false) uses disabled title & muted check mark before hover.
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('member-group-inherited-10')),
            matching: find.text(_zh.groupInherited),
          ),
          findsOneWidget,
        );
        final lockedInheritedTitle = tester.widget<Text>(
          find.descendant(
            of: find.byKey(const ValueKey('member-group-channel-10')),
            matching: find.text('Voice'),
          ),
        );
        expect(lockedInheritedTitle.style?.color, disabledColor);
        final lockedInheritedMark = tester.widget<GlyphIcon>(
          find.byKey(const ValueKey('member-group-channel-inherited-mark-10')),
        );
        expect(lockedInheritedMark.color, disabledColor);
        expect(
          tester
              .widget<DecorationListItem>(
                find.byKey(const ValueKey('member-group-channel-10')),
              )
              .onPressed,
          isNull,
        );

        // Direct current channel group has primary check mark, no inherited subtitle, and stays non-clickable.
        expect(
          find.byKey(const ValueKey('member-group-inherited-8')),
          findsNothing,
        );
        final selectedMark = tester.widget<GlyphIcon>(
          find.byKey(const ValueKey('member-group-channel-selected-8')),
        );
        expect(selectedMark.color, dialogScheme.primary);
        expect(
          tester
              .widget<DecorationListItem>(
                find.byKey(const ValueKey('member-group-channel-8')),
              )
              .onPressed,
          isNull,
        );

        // Identical 20px trailing box width across direct-current, inherited, and unselected rows.
        final directTrailingW = tester
            .getSize(
              find.byKey(const ValueKey('member-group-channel-trailing-8')),
            )
            .width;
        final inheritedTrailingW = tester
            .getSize(
              find.byKey(const ValueKey('member-group-channel-trailing-9')),
            )
            .width;
        final unselectedTrailingW = tester
            .getSize(
              find.byKey(const ValueKey('member-group-channel-trailing-12')),
            )
            .width;
        expect(directTrailingW, 20);
        expect(inheritedTrailingW, directTrailingW);
        expect(unselectedTrailingW, directTrailingW);

        // Inherited channel group row uses native semanticLabel + semanticHint without hardcoded punctuation.
        final inheritedRow = tester.widget<DecorationListItem>(
          find.byKey(const ValueKey('member-group-channel-9')),
        );
        expect(inheritedRow.onPressed, isNotNull);
        expect(inheritedRow.isSelected, isFalse);
        expect(inheritedRow.semanticLabel, 'Channel Admin');
        expect(
          inheritedRow.semanticHint,
          _zh.groupInheritedFrom('Parent Lobby'),
        );
        final inheritedSemantics = tester
            .getSemantics(find.byKey(const ValueKey('member-group-channel-9')))
            .getSemanticsData();
        expect(inheritedSemantics.label, 'Channel Admin');
        expect(inheritedSemantics.hint, _zh.groupInheritedFrom('Parent Lobby'));

        await tester.tap(find.byKey(const ValueKey('member-group-channel-9')));
        await tester.pumpAndSettle();
        expect(
          (container.read(sessionViewProvider.notifier) as _Controller).changes,
          [
            (
              uid: 'peer',
              clientId: 2,
              group: 9,
              channelId: 5,
              kind: GroupKind.channel,
              enabled: true,
            ),
          ],
        );
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets(
    'hides empty channel groups section when only server groups exist',
    (tester) async {
      await _mount(
        tester,
        allowed: true,
        groups: const [
          MemberGroupView(
            channelId: 5,
            id: 7,
            name: 'Normal',
            kind: GroupKind.server,
            member: true,
            canAdd: true,
            canRemove: true,
          ),
        ],
      );

      await tester.tap(find.text(_zh.memberPermissions));
      await tester.pumpAndSettle();

      expect(find.text(_zh.serverGroups), findsOneWidget);
      expect(find.text(_zh.channelGroups), findsNothing);
      expect(find.byType(ListHeader), findsOneWidget);
    },
  );

  for (final (label, brightness, pureBlack) in const [
    ('light', Brightness.light, false),
    ('dark', Brightness.dark, false),
    ('pureBlack', Brightness.dark, true),
  ]) {
    testWidgets(
      'grouped rows maintain distinct surface contrast from desktop modal background in $label mode',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await _mount(
          tester,
          allowed: true,
          brightness: brightness,
          pureBlack: pureBlack,
        );
        await tester.tap(find.text(_zh.memberPermissions));
        await tester.pumpAndSettle();

        final prismScheme = buildPrismColorScheme(
          brightness: brightness,
          pureBlack: pureBlack,
        );
        final modalSurface = tester.widget<Surface>(
          find.byWidgetPredicate(
            (w) => w is Surface && w.shape == formSheetShape,
          ),
        );
        final expectedModalBg = surfaceColorFor(
          floatingSurfaceLevelFor(prismScheme),
          prismScheme,
        );
        final expectedRowFill = surfaceColorFor(
          floatingSurfaceLevelFor(prismScheme).next,
          prismScheme.elevated,
        );
        expect(modalSurface.color, expectedModalBg);
        expect(expectedRowFill, isNot(expectedModalBg));

        final staticRowBox = tester.widget<DecoratedBox>(
          find
              .descendant(
                of: find.byKey(const ValueKey('member-group-server-6')),
                matching: find.byType(DecoratedBox),
              )
              .first,
        );
        final staticRowFill =
            (staticRowBox.decoration as ShapeDecoration).color!;
        expect(staticRowFill, expectedRowFill);
        expect(staticRowFill, isNot(modalSurface.color));

        final interactiveRowSurface = tester.widget<CardSurface>(
          find
              .descendant(
                of: find.byKey(const ValueKey('member-group-server-7')),
                matching: find.byType(CardSurface),
              )
              .first,
        );
        expect(interactiveRowSurface.fill, expectedRowFill);

        if (brightness == Brightness.dark) {
          expect(
            staticRowFill.computeLuminance(),
            greaterThan(modalSurface.color!.computeLuminance()),
          );
        } else {
          expect(
            staticRowFill.computeLuminance(),
            lessThan(modalSurface.color!.computeLuminance()),
          );
        }
      },
    );
  }

  for (final (label, platform, size) in const [
    ('desktop FormSheet', TargetPlatform.macOS, Size(1280, 800)),
    ('mobile SnapSheet', TargetPlatform.android, Size(390, 844)),
  ]) {
    testWidgets(
      'preserves equal sibling row heights, aligned headers, and non-clipping geometry in $label',
      (tester) async {
        debugDefaultTargetPlatformOverride = platform;
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          debugDefaultTargetPlatformOverride = null;
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await _mount(tester, allowed: true);
        await tester.tap(find.text(_zh.memberPermissions));
        await tester.pumpAndSettle();

        // Static direct-current, clickable, and locked channel-group rows share identical height.
        final directHeight = tester
            .getSize(find.byKey(const ValueKey('member-group-channel-8')))
            .height;
        final clickableHeight = tester
            .getSize(find.byKey(const ValueKey('member-group-channel-12')))
            .height;
        final lockedHeight = tester
            .getSize(find.byKey(const ValueKey('member-group-channel-13')))
            .height;
        expect(directHeight, closeTo(clickableHeight, 0.01));
        expect(lockedHeight, closeTo(clickableHeight, 0.01));
        if (platform == TargetPlatform.android) {
          expect(directHeight, greaterThanOrEqualTo(48));
        }

        // Section headers align horizontally with row titles.
        final headerLeft = tester.getTopLeft(find.text(_zh.serverGroups)).dx;
        final serverTitleLeft = tester.getTopLeft(find.text('Normal')).dx;
        final channelTitleLeft = tester.getTopLeft(find.text('Guest')).dx;
        expect(headerLeft, closeTo(serverTitleLeft, 0.5));
        expect(headerLeft, closeTo(channelTitleLeft, 0.5));

        // Scrollable viewport does not clip the first ListHeader top or last row bottom.
        final scrollRect = tester.getRect(find.byType(SingleChildScrollView));
        final firstHeaderRect = tester.getRect(find.byType(ListHeader).first);
        final lastRowRect = tester.getRect(
          find.byKey(const ValueKey('member-group-channel-13')),
        );
        expect(firstHeaderRect.top, greaterThanOrEqualTo(scrollRect.top));
        expect(lastRowRect.bottom, lessThanOrEqualTo(scrollRect.bottom));
      },
    );
  }

  testWidgets(
    'reloading after toggle and AccessChanged keeps group list visible without flashing ActivityIndicator',
    (tester) async {
      final events = StreamController<CoreEvent>.broadcast(sync: true);
      final core = _LiveCore(events);
      final reloadAfterToggle = Completer<List<MemberGroupView>>();
      final reloadAfterAccessChanged = Completer<List<MemberGroupView>>();
      core.groupResponses.addAll([
        () async => _groups,
        () => reloadAfterToggle.future,
        () => reloadAfterAccessChanged.future,
      ]);

      final container = ProviderContainer(
        overrides: [coreSessionProvider.overrideWithValue(core)],
      );
      addTearDown(() async {
        container.dispose();
        await events.close();
      });

      container.read(sessionViewProvider);
      events.add(
        const CoreEvent.state(
          state: CoreSessionState.connected(clientId: 1, channelId: 5),
        ),
      );
      events.add(
        const CoreEvent.snapshot(
          channels: [
            ChannelView(id: 5, parentId: 0, name: 'Lobby', description: ''),
          ],
          clients: [
            ClientView(id: 1, nickname: 'Self', uid: 'self', channelId: 5),
            ClientView(id: 2, nickname: 'Peer', uid: 'peer', channelId: 5),
          ],
        ),
      );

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
              body: Builder(
                builder: (context) => TextButton(
                  key: const ValueKey('open-permissions'),
                  onPressed: () => showMemberPermissions(
                    context,
                    const ClientView(
                      id: 2,
                      nickname: 'Peer',
                      uid: 'peer',
                      channelId: 5,
                    ),
                  ),
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('open-permissions')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('member-group-switch-7')),
        findsOneWidget,
      );
      expect(find.byType(ActivityIndicator), findsNothing);

      // Toggle server group row -> setMemberGroup completes -> accessRevision triggers reload.
      await tester.tap(find.byKey(const ValueKey('member-group-server-7')));
      await tester.pump();
      await tester.pump();
      expect(core.memberGroupsCalls, 2);
      expect(find.byType(ActivityIndicator), findsNothing);
      expect(
        find.byKey(const ValueKey('member-group-switch-7')),
        findsOneWidget,
      );

      reloadAfterToggle.complete([
        _groups[0],
        const MemberGroupView(
          channelId: 5,
          id: 7,
          name: 'Normal',
          kind: GroupKind.server,
          member: true,
          canAdd: true,
          canRemove: true,
        ),
        _groups[2],
      ]);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<Switch>(find.byKey(const ValueKey('member-group-switch-7')))
            .value,
        isTrue,
      );

      // Live CoreEvent.accessChanged triggers reload without flashing loading indicator.
      events.add(const CoreEvent.accessChanged());
      await tester.pump();
      await tester.pump();
      expect(core.memberGroupsCalls, 3);
      expect(find.byType(ActivityIndicator), findsNothing);
      expect(
        find.byKey(const ValueKey('member-group-switch-7')),
        findsOneWidget,
      );

      reloadAfterAccessChanged.complete(_groups);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<Switch>(find.byKey(const ValueKey('member-group-switch-7')))
            .value,
        isFalse,
      );
    },
  );

  testWidgets(
    'permission denied error displays typed localized message and retry reloads',
    (tester) async {
      final events = StreamController<CoreEvent>.broadcast(sync: true);
      final core = _LiveCore(events);
      core.groupResponses.addAll([
        () => Future<List<MemberGroupView>>.error(
          const CoreError.permissionDenied(),
        ),
        () async => _groups,
      ]);
      final container = ProviderContainer(
        overrides: [coreSessionProvider.overrideWithValue(core)],
      );
      addTearDown(() async {
        container.dispose();
        await events.close();
      });

      container.read(sessionViewProvider);
      events.add(
        const CoreEvent.state(
          state: CoreSessionState.connected(clientId: 1, channelId: 5),
        ),
      );
      events.add(
        const CoreEvent.snapshot(
          channels: [
            ChannelView(id: 5, parentId: 0, name: 'Lobby', description: ''),
          ],
          clients: [
            ClientView(id: 1, nickname: 'Self', uid: 'self', channelId: 5),
            ClientView(id: 2, nickname: 'Peer', uid: 'peer', channelId: 5),
          ],
        ),
      );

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
              body: Builder(
                builder: (context) => TextButton(
                  key: const ValueKey('open-permissions'),
                  onPressed: () => showMemberPermissions(
                    context,
                    const ClientView(
                      id: 2,
                      nickname: 'Peer',
                      uid: 'peer',
                      channelId: 5,
                    ),
                  ),
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('open-permissions')));
      await tester.pumpAndSettle();

      expect(core.memberGroupsCalls, 1);
      expect(
        tester
            .widget<Text>(
              find.byKey(const ValueKey('member-permissions-error')),
            )
            .data,
        _zh.errorPermissionDenied,
      );

      await tester.tap(find.byKey(const ValueKey('member-permissions-retry')));
      await tester.pumpAndSettle();
      expect(core.memberGroupsCalls, 2);
      expect(
        find.byKey(const ValueKey('member-group-switch-7')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'target member going offline while dialog is open shows unavailable message without redundant RPC',
    (tester) async {
      final events = StreamController<CoreEvent>.broadcast(sync: true);
      final core = _LiveCore(events);
      core.groupResponses.add(() async => _groups);
      final container = ProviderContainer(
        overrides: [coreSessionProvider.overrideWithValue(core)],
      );
      addTearDown(() async {
        container.dispose();
        await events.close();
      });

      container.read(sessionViewProvider);
      events.add(
        const CoreEvent.state(
          state: CoreSessionState.connected(clientId: 1, channelId: 5),
        ),
      );
      events.add(
        const CoreEvent.snapshot(
          channels: [
            ChannelView(id: 5, parentId: 0, name: 'Lobby', description: ''),
          ],
          clients: [
            ClientView(id: 1, nickname: 'Self', uid: 'self', channelId: 5),
            ClientView(id: 2, nickname: 'Peer', uid: 'peer', channelId: 5),
          ],
        ),
      );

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
              body: Builder(
                builder: (context) => TextButton(
                  key: const ValueKey('open-permissions'),
                  onPressed: () => showMemberPermissions(
                    context,
                    const ClientView(
                      id: 2,
                      nickname: 'Peer',
                      uid: 'peer',
                      channelId: 5,
                    ),
                  ),
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('open-permissions')));
      await tester.pumpAndSettle();
      expect(core.memberGroupsCalls, 1);
      expect(
        find.byKey(const ValueKey('member-group-switch-7')),
        findsOneWidget,
      );

      // Target leaves while modal is open -> no extra RPC, explicit unavailable message shown.
      events.add(const CoreEvent.clientLeft(id: 2));
      await tester.pumpAndSettle();
      expect(core.memberGroupsCalls, 1);
      expect(
        tester
            .widget<Text>(
              find.byKey(const ValueKey('member-permissions-error')),
            )
            .data,
        _zh.kickTargetUnavailable,
      );
    },
  );
}
