import 'dart:async';
import 'dart:typed_data';

import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart'
    hide
        ButtonStyle,
        FilledButton,
        IconButton,
        OutlinedButton,
        PopupMenuItem,
        Slider,
        Switch,
        TextButton,
        TextField;

import 'package:flspeak/core/models.dart';
import 'package:flspeak/core/providers.dart';
import 'package:flspeak/features/workspace/widgets/channel_pane.dart';
import 'package:flspeak/features/workspace/widgets/client_actions.dart';
import 'package:flspeak/features/workspace/widgets/member_avatar.dart';
import 'package:flspeak/features/workspace/widgets/member_details_pane.dart';
import 'package:flspeak/features/workspace/widgets/member_status_flags.dart';
import 'package:flspeak/features/workspace/widgets/members_pane.dart';
import 'package:flspeak/l10n/app_localizations.dart';
import 'package:flspeak/localization.dart';
import 'package:flspeak/theme/app_theme.dart';
import 'package:flspeak/widgets/prism.dart' hide Divider;

final _zh = lookupAppLocalizations(const Locale('zh'));

typedef _MemberAudioCall = ({String uid, int offset, bool muted, bool persist});

class _MemberAudioCore extends Fake implements CoreSession {
  @override
  Future<Uint8List> fetchAvatar({required String uid}) async => Uint8List(0);
}

class _Controller extends SessionController {
  _Controller({
    this.initialOverrides = const <String, CoreMemberAudioOverride>{},
    this.initialSpeaking = const <int>{},
  });

  final Map<String, CoreMemberAudioOverride> initialOverrides;
  final Set<int> initialSpeaking;
  final calls = <_MemberAudioCall>[];

  @override
  SessionView build() => SessionView(
    state: const CoreSessionState.connected(clientId: 1, channelId: 1),
    activeServerId: 'server-1',
    clients: const [
      ClientView(id: 1, nickname: 'Self', uid: 'self-uid', channelId: 1),
      ClientView(id: 2, nickname: 'Peer', uid: 'peer-uid', channelId: 1),
    ],
    channels: const [
      ChannelView(id: 1, parentId: 0, name: 'Main', description: ''),
    ],
    speaking: initialSpeaking,
    memberAudioByUid: initialOverrides,
  );

  @override
  Future<void> setMemberAudio(
    String uid, {
    required int volumeOffsetPercent,
    required bool muted,
    required bool persist,
  }) async {
    calls.add((
      uid: uid,
      offset: volumeOffsetPercent,
      muted: muted,
      persist: persist,
    ));
    final current = state.memberAudioByUid[uid];
    final nextOverride = (volumeOffsetPercent == 0 && !muted)
        ? null
        : CoreMemberAudioOverride(
            uid: uid,
            volumeOffsetPercent: volumeOffsetPercent,
            muted: muted,
          );
    if (current != nextOverride) {
      final next = Map<String, CoreMemberAudioOverride>.of(
        state.memberAudioByUid,
      );
      if (nextOverride == null) {
        next.remove(uid);
      } else {
        next[uid] = nextOverride;
      }
      state = state.copyWith(memberAudioByUid: Map.unmodifiable(next));
    }
  }
}

Future<ProviderContainer> _mount(
  WidgetTester tester, {
  required _Controller Function() createController,
  required Widget child,
}) async {
  final container = ProviderContainer(
    overrides: [
      coreSessionProvider.overrideWithValue(_MemberAudioCore()),
      sessionViewProvider.overrideWith(createController),
      sessionAccessProvider.overrideWith((ref) async => const AccessView()),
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
        builder: (context, inner) =>
            PrismRootScope(brightness: Brightness.light, child: inner!),
        home: Scaffold(body: child),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

void main() {
  testWidgets(
    'member context menu stays a flat action list with one local audio entry',
    (tester) async {
      late _Controller controller;
      await _mount(
        tester,
        createController: () => controller = _Controller(),
        child: const ClientActionsButton(
          client: ClientView(
            id: 2,
            nickname: 'Peer',
            uid: 'peer-uid',
            channelId: 1,
          ),
          child: SizedBox(width: 240, height: 40, child: Text('Peer')),
        ),
      );

      await tester.tap(find.text('Peer'), buttons: kSecondaryButton);
      await tester.pumpAndSettle();

      final popupMenu = tester.widget<PopupMenu>(find.byType(PopupMenu));
      expect(popupMenu.items.map((item) => item.label).toList(), [
        _zh.chatDirectAction,
        _zh.pokeAction,
        _zh.memberLocalAudio,
        _zh.memberPermissions,
        _zh.kickChannel,
        _zh.kickServer,
      ]);
      expect(popupMenu.items.every((item) => item.section == null), isTrue);
      expect(
        find.descendant(
          of: find.byType(PopupMenu),
          matching: find.byType(Slider),
        ),
        findsNothing,
      );

      await tester.tap(find.text(_zh.memberLocalAudio));
      await tester.pumpAndSettle();
      expect(find.byType(Slider), findsOneWidget);
      expect(find.byType(Switch), findsOneWidget);
      expect(controller.calls, isEmpty);
    },
  );

  testWidgets(
    'local audio dialog adjusts volume and mute, auto-unmutes only above -100, resets, and flushes on close',
    (tester) async {
      late _Controller controller;
      await _mount(
        tester,
        createController: () => controller = _Controller(),
        child: const ClientActionsButton(
          client: ClientView(
            id: 2,
            nickname: 'Peer',
            uid: 'peer-uid',
            channelId: 1,
          ),
          child: SizedBox(width: 240, height: 40, child: Text('Peer')),
        ),
      );

      Future<void> openAudioDialog() async {
        await tester.tap(find.text('Peer'), buttons: kSecondaryButton);
        await tester.pumpAndSettle();
        await tester.tap(find.text(_zh.memberLocalAudio));
        await tester.pumpAndSettle();
      }

      await openAudioDialog();
      expect(find.byKey(const ValueKey('member-audio-reset')), findsNothing);
      expect(find.text('+0%'), findsOneWidget);
      expect(
        tester
            .widget<Switch>(find.byKey(const ValueKey('member-audio-mute')))
            .value,
        isFalse,
      );

      final sliderFinder = find.byKey(const ValueKey('member-audio-slider'));
      expect(sliderFinder, findsOneWidget);
      final slider = tester.widget<Slider>(sliderFinder);
      expect(slider.min, -100);
      expect(slider.max, 100);

      // Drag sends persist: false; onChangeEnd commits persist: true.
      slider.onChanged!(35);
      await tester.pump();
      expect(find.text('+35%'), findsOneWidget);
      expect(find.byKey(const ValueKey('member-audio-reset')), findsOneWidget);
      expect(controller.calls.last, (
        uid: 'peer-uid',
        offset: 35,
        muted: false,
        persist: false,
      ));

      slider.onChangeEnd!(35);
      await tester.pump();
      expect(controller.calls.last, (
        uid: 'peer-uid',
        offset: 35,
        muted: false,
        persist: true,
      ));

      // Reset sets volume offset to 0 with persist: true.
      await tester.tap(find.byKey(const ValueKey('member-audio-reset')));
      await tester.pump();
      expect(controller.calls.last, (
        uid: 'peer-uid',
        offset: 0,
        muted: false,
        persist: true,
      ));

      // Start dragging then close the dialog -> dispose flushes persist: true.
      tester.widget<Slider>(find.byType(Slider)).onChanged!(-40);
      await tester.pump();
      expect(controller.calls.last.persist, isFalse);

      Navigator.of(tester.element(find.byType(Slider))).pop();
      await tester.pumpAndSettle();
      expect(controller.calls.last, (
        uid: 'peer-uid',
        offset: -40,
        muted: false,
        persist: true,
      ));

      // Mute toggle keeps the current offset; slider -100 keeps muted while > -100 auto-unmutes.
      await openAudioDialog();
      final muteToggle = find.byKey(const ValueKey('member-audio-mute'));
      await tester.tap(muteToggle);
      await tester.pump();
      expect(controller.calls.last, (
        uid: 'peer-uid',
        offset: -40,
        muted: true,
        persist: true,
      ));
      expect(tester.widget<Switch>(muteToggle).value, isTrue);

      tester.widget<Slider>(sliderFinder).onChanged!(-100);
      await tester.pump();
      expect(controller.calls.last, (
        uid: 'peer-uid',
        offset: -100,
        muted: true,
        persist: false,
      ));
      expect(tester.widget<Switch>(muteToggle).value, isTrue);

      tester.widget<Slider>(sliderFinder).onChanged!(-99);
      await tester.pump();
      expect(controller.calls.last, (
        uid: 'peer-uid',
        offset: -99,
        muted: false,
        persist: false,
      ));
      expect(tester.widget<Switch>(muteToggle).value, isFalse);

      tester.widget<Slider>(sliderFinder).onChangeEnd!(-99);
      await tester.pump();
      expect(controller.calls.last, (
        uid: 'peer-uid',
        offset: -99,
        muted: false,
        persist: true,
      ));
    },
  );

  testWidgets(
    'locally muted member hides speaking ring and renders distinct local mute flag',
    (tester) async {
      const peer = ClientView(
        id: 2,
        nickname: 'Peer',
        uid: 'peer-uid',
        channelId: 1,
      );
      await _mount(
        tester,
        createController: () => _Controller(
          initialSpeaking: const <int>{2},
          initialOverrides: const <String, CoreMemberAudioOverride>{
            'peer-uid': CoreMemberAudioOverride(
              uid: 'peer-uid',
              volumeOffsetPercent: 0,
              muted: true,
            ),
          },
        ),
        child: const Row(
          children: [
            SizedBox(width: 260, child: MembersPane(channelId: 1)),
            SizedBox(width: 260, child: ChannelPanel()),
            Expanded(child: MemberDetailsPane(client: peer)),
          ],
        ),
      );

      final peerAvatars = tester
          .widgetList<SessionMemberAvatar>(find.byType(SessionMemberAvatar))
          .where((avatar) => avatar.uid == 'peer-uid')
          .toList();
      expect(peerAvatars.length, 3);
      for (final avatar in peerAvatars) {
        expect(avatar.speaking, isFalse);
      }

      expect(
        find.descendant(
          of: find.byType(MemberStatusFlags),
          matching: find.byWidgetPredicate(
            (w) =>
                w is Icon &&
                w.icon == Icons.voice_over_off_rounded &&
                w.semanticLabel == _zh.memberLocallyMuted,
          ),
        ),
        findsNWidgets(2),
      );
      expect(
        find.descendant(
          of: find.byType(MemberDetailsPane),
          matching: find.widgetWithText(TonalChip, _zh.memberLocallyMuted),
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets('MemberDetailsPane always displays local volume for peers', (
    tester,
  ) async {
    const peer = ClientView(
      id: 2,
      nickname: 'Peer',
      uid: 'peer-uid',
      channelId: 1,
    );
    final container = await _mount(
      tester,
      createController: () => _Controller(),
      child: const MemberDetailsPane(client: peer),
    );

    expect(find.text(_zh.memberLocalVolume), findsOneWidget);
    expect(find.text('+0%'), findsOneWidget);
    expect(find.byType(Slider), findsNothing);

    unawaited(
      container
          .read(sessionViewProvider.notifier)
          .setMemberAudio(
            'peer-uid',
            volumeOffsetPercent: 35,
            muted: false,
            persist: true,
          ),
    );
    await tester.pumpAndSettle();
    expect(find.text(_zh.memberLocalVolume), findsOneWidget);
    expect(find.text('+35%'), findsOneWidget);
    expect(find.byType(Slider), findsNothing);

    unawaited(
      container
          .read(sessionViewProvider.notifier)
          .setMemberAudio(
            'peer-uid',
            volumeOffsetPercent: -40,
            muted: false,
            persist: true,
          ),
    );
    await tester.pumpAndSettle();
    expect(find.text(_zh.memberLocalVolume), findsOneWidget);
    expect(find.text('-40%'), findsOneWidget);
  });
}
