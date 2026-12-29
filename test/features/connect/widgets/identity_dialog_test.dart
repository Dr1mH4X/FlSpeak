import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' show CheckedState, Tristate;

import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart'
    hide
        IconButton,
        InputDecorationTheme,
        OutlinedButton,
        Switch,
        TextButton,
        TextField;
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
import 'package:flspeak/widgets/monogram.dart';
import 'package:flspeak/widgets/prism.dart'
    show
        AppGlyphs,
        GlyphIcon,
        InputDecorationTheme,
        OutlinedButton,
        PopupMenu,
        PrismRootScope,
        SelectionBadge,
        Surface,
        SurfaceCard,
        SurfaceLevel,
        SurfaceScope,
        Switch,
        TextField,
        formSheetShape;
import 'package:flspeak/features/connect/widgets/identity_dialog.dart';

class _FakeCore extends Fake implements CoreSession {
  @override
  Stream<CoreEvent> events() => const Stream.empty();

  @override
  Future<Uint8List?> fetchAvatar({required String uid}) async => null;
}

class _AvatarSession extends SessionController {
  @override
  SessionView build() => const SessionView(
    state: CoreSessionState.connected(clientId: 1, channelId: 5),
    activeServerId: 'server-1',
    clients: [
      ClientView(id: 1, nickname: 'Self', uid: 'self-uid', channelId: 5),
    ],
  );
}

final _zh = lookupAppLocalizations(const Locale('zh'));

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

void main() {
  Widget buildTestWidget({
    required String nickname,
    required ValueChanged<String> onRename,
    Uint8List? avatarBytes,
    ProviderContainer? container,
  }) {
    final app = MaterialApp(
      locale: const Locale('zh'),
      localizationsDelegates: appLocalizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: buildAppTheme(Brightness.light),
      home: Scaffold(
        body: Builder(
          builder: (context) => ElevatedButton(
            onPressed: () => showIdentityDialog(
              context,
              nickname: nickname,
              onRename: onRename,
              avatarBytes: avatarBytes,
            ),
            child: const Text('Open', key: ValueKey('open-identity-dialog')),
          ),
        ),
      ),
    );
    return container == null
        ? ProviderScope(child: app)
        : UncontrolledProviderScope(container: container, child: app);
  }

  testWidgets(
    'the identity dialog shows the centered current identity without server count and rename entry',
    (tester) async {
      await tester.pumpWidget(
        buildTestWidget(nickname: 'FlSpeakUser', onRename: (_) {}),
      );
      await tester.tap(find.byKey(const ValueKey('open-identity-dialog')));
      await tester.pumpAndSettle();

      expect(find.text(_zh.identityTitle), findsOneWidget);
      expect(find.text('FlSpeakUser'), findsOneWidget);
      expect(find.textContaining('台服务器'), findsNothing);
      expect(find.byKey(const ValueKey('identity-edit')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('identity-dialog-done')),
        findsOneWidget,
      );

      final avatarCenterY = tester
          .getCenter(find.byKey(const ValueKey('identity-avatar')))
          .dy;
      final nameCenterY = tester.getCenter(find.text('FlSpeakUser')).dy;
      expect(nameCenterY, closeTo(avatarCenterY, 2.0));
    },
  );

  testWidgets(
    'entering and blurring inline rename keeps single-identity container size unchanged',
    (tester) async {
      await tester.pumpWidget(
        buildTestWidget(nickname: 'FlSpeakUser', onRename: (_) {}),
      );
      await tester.tap(find.byKey(const ValueKey('open-identity-dialog')));
      await tester.pumpAndSettle();

      final boxFinder = find
          .ancestor(
            of: find.byKey(const ValueKey('identity-row')),
            matching: find.byType(DecoratedBox),
          )
          .first;
      final idleSize = tester.getSize(boxFinder);

      await tester.tap(find.byKey(const ValueKey('identity-edit')));
      await tester.pumpAndSettle();

      final editingBoxFinder = find
          .ancestor(
            of: find.byKey(const ValueKey('identity-editor')),
            matching: find.byType(DecoratedBox),
          )
          .first;
      expect(tester.getSize(editingBoxFinder), equals(idleSize));

      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      expect(tester.getSize(editingBoxFinder), equals(idleSize));
    },
  );

  testWidgets(
    'empty initial nickname and committing blank nickname fall back to fallbackNickname for display',
    (tester) async {
      String? updated;
      await tester.pumpWidget(
        buildTestWidget(nickname: '   ', onRename: (val) => updated = val),
      );
      await tester.tap(find.byKey(const ValueKey('open-identity-dialog')));
      await tester.pumpAndSettle();

      expect(find.text(SessionPreferences.fallbackNickname), findsOneWidget);
      expect(find.textContaining('台服务器'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('identity-edit')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('identity-nickname-field')),
        '   ',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('identity-save')));
      await tester.pumpAndSettle();

      expect(updated, equals('   '));
      expect(find.byType(TextField), findsNothing);
      expect(find.text(SessionPreferences.fallbackNickname), findsOneWidget);
    },
  );

  testWidgets(
    'disconnected identity dialog shows the cached snapshot and notifies on avatar tap',
    (tester) async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      await tester.pumpWidget(
        buildTestWidget(
          nickname: 'FlSpeakUser',
          onRename: (_) {},
          avatarBytes: _previewAvatar,
          container: container,
        ),
      );
      await tester.tap(find.byKey(const ValueKey('open-identity-dialog')));
      await tester.pumpAndSettle();

      final l10n = lookupAppLocalizations(const Locale('zh'));
      final avatar = tester.widget<IdentityAvatar>(find.byType(IdentityAvatar));
      expect(avatar.image, _previewAvatar);
      expect(find.byKey(const ValueKey('identity-avatar')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('identity-avatar')));
      await tester.pumpAndSettle();

      expect(find.text(l10n.avatarTitle), findsNothing);
      final notices = container.read(noticeCenterProvider);
      expect(notices, hasLength(1));
      expect(notices.single.message, l10n.avatarRequiresConnection);
      expect(notices.single.tone, NoticeTone.info);
    },
  );

  testWidgets(
    'submitting without changes closes the dialog without calling onRename',
    (tester) async {
      var renamed = false;
      await tester.pumpWidget(
        buildTestWidget(
          nickname: 'FlSpeakUser',
          onRename: (_) => renamed = true,
        ),
      );
      await tester.tap(find.byKey(const ValueKey('open-identity-dialog')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('identity-dialog-done')));
      await tester.pumpAndSettle();

      expect(find.text(_zh.identityTitle), findsNothing);
      expect(renamed, isFalse);
    },
  );

  testWidgets(
    'submitting in edit mode passes the input text and closes the dialog',
    (tester) async {
      String? updated;
      await tester.pumpWidget(
        buildTestWidget(
          nickname: 'FlSpeakUser',
          onRename: (val) => updated = val,
        ),
      );
      await tester.tap(find.byKey(const ValueKey('open-identity-dialog')));
      await tester.pumpAndSettle();

      // 点击铅笔进入编辑模式
      await tester.tap(find.byKey(const ValueKey('identity-edit')));
      await tester.pumpAndSettle();

      final inputFinder = find.byKey(const ValueKey('identity-nickname-field'));
      expect(inputFinder, findsOneWidget);

      // 输入新昵称
      await tester.enterText(inputFinder, 'NewName');
      await tester.pumpAndSettle();

      // 点击底部的完成按钮
      await tester.tap(find.byKey(const ValueKey('identity-dialog-done')));
      await tester.pumpAndSettle();

      expect(updated, equals('NewName'));
      expect(find.text(_zh.identityTitle), findsNothing);
    },
  );

  testWidgets(
    'submitting an empty string in edit mode passes the original input without client-side validation',
    (tester) async {
      String? updated;
      await tester.pumpWidget(
        buildTestWidget(
          nickname: 'FlSpeakUser',
          onRename: (val) => updated = val,
        ),
      );
      await tester.tap(find.byKey(const ValueKey('open-identity-dialog')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('identity-edit')));
      await tester.pumpAndSettle();

      final inputFinder = find.byKey(const ValueKey('identity-nickname-field'));
      await tester.enterText(inputFinder, '');
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('identity-dialog-done')));
      await tester.pumpAndSettle();

      expect(updated, equals(''));
      expect(find.text(_zh.identityTitle), findsNothing);
    },
  );

  testWidgets(
    'leaving edit mode with the inline cancel then submitting does not trigger a rename',
    (tester) async {
      String? updated;
      await tester.pumpWidget(
        buildTestWidget(
          nickname: 'FlSpeakUser',
          onRename: (val) => updated = val,
        ),
      );
      await tester.tap(find.byKey(const ValueKey('open-identity-dialog')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('identity-edit')));
      await tester.pumpAndSettle();

      final inputFinder = find.byKey(const ValueKey('identity-nickname-field'));
      await tester.enterText(inputFinder, 'DiscardedName');
      await tester.pumpAndSettle();

      // 点击行内取消
      await tester.tap(find.byKey(const ValueKey('identity-cancel')));
      await tester.pumpAndSettle();

      expect(inputFinder, findsNothing);
      expect(find.text('FlSpeakUser'), findsOneWidget);

      // 点击完成关闭弹窗
      await tester.tap(find.byKey(const ValueKey('identity-dialog-done')));
      await tester.pumpAndSettle();

      expect(find.text(_zh.identityTitle), findsNothing);
      expect(updated, isNull);
    },
  );

  testWidgets(
    'the inline save icon submits the input text and exits edit mode',
    (tester) async {
      String? updated;
      await tester.pumpWidget(
        buildTestWidget(
          nickname: 'FlSpeakUser',
          onRename: (val) => updated = val,
        ),
      );
      await tester.tap(find.byKey(const ValueKey('open-identity-dialog')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('identity-edit')));
      await tester.pumpAndSettle();

      final inputFinder = find.byKey(const ValueKey('identity-nickname-field'));
      await tester.enterText(inputFinder, 'SavedViaCheck');
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('identity-save')));
      await tester.pumpAndSettle();

      expect(updated, equals('SavedViaCheck'));
      expect(inputFinder, findsNothing);
      expect(find.text('SavedViaCheck'), findsOneWidget);

      // 点击完成关闭
      await tester.tap(find.byKey(const ValueKey('identity-dialog-done')));
      await tester.pumpAndSettle();

      expect(find.text(_zh.identityTitle), findsNothing);
    },
  );

  testWidgets('the keyboard done or enter action submits and exits edit mode', (
    tester,
  ) async {
    String? updated;
    await tester.pumpWidget(
      buildTestWidget(
        nickname: 'FlSpeakUser',
        onRename: (val) => updated = val,
      ),
    );
    await tester.tap(find.byKey(const ValueKey('open-identity-dialog')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('identity-edit')));
    await tester.pumpAndSettle();

    final inputFinder = find.byKey(const ValueKey('identity-nickname-field'));
    await tester.enterText(inputFinder, 'SubmittedViaEnter');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();

    expect(updated, equals('SubmittedViaEnter'));
    expect(inputFinder, findsNothing);
    expect(find.text('SubmittedViaEnter'), findsOneWidget);
  });

  testWidgets(
    'identity dialog avatar switches inline without stacking a second modal',
    (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            coreSessionProvider.overrideWithValue(_FakeCore()),
            sessionViewProvider.overrideWith(_AvatarSession.new),
          ],
          child: MaterialApp(
            locale: const Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: buildAppTheme(Brightness.light),
            home: Scaffold(
              body: Builder(
                builder: (context) => ElevatedButton(
                  onPressed: () => showIdentityDialog(
                    context,
                    nickname: 'FlSpeakUser',
                    onRename: (_) {},
                    avatarUid: 'self-uid',
                  ),
                  child: const Text(
                    'Open',
                    key: ValueKey('open-identity-dialog'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('open-identity-dialog')));
      await tester.pumpAndSettle();

      final modalSurfaces = find.byWidgetPredicate(
        (w) => w is Surface && w.shape == formSheetShape,
      );
      expect(modalSurfaces, findsOneWidget);
      expect(find.byKey(const ValueKey('identity-avatar')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('identity-avatar')));
      await tester.pumpAndSettle();

      expect(modalSurfaces, findsOneWidget);
      expect(find.text(_zh.avatarTitle), findsOneWidget);
      expect(find.byKey(const ValueKey('avatar-choose')), findsOneWidget);
      expect(find.byKey(const ValueKey('identity-dialog-done')), findsNothing);

      await tester.tap(find.byKey(const ValueKey('avatar-cancel')));
      await tester.pumpAndSettle();

      expect(modalSurfaces, findsOneWidget);
      expect(find.byKey(const ValueKey('identity-avatar')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('identity-dialog-done')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'startEditing opens input immediately, disables done while busy, and async failure keeps edit mode open until success',
    (tester) async {
      var allowCommit = false;
      Completer<bool>? pendingCommit;
      final submitted = <String>[];
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            locale: const Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: buildAppTheme(Brightness.light),
            home: Scaffold(
              body: Builder(
                builder: (context) => ElevatedButton(
                  onPressed: () => showIdentityDialog(
                    context,
                    nickname: 'InitialName',
                    startEditing: true,
                    onCommitRename: (value) async {
                      submitted.add(value);
                      final pending = pendingCommit;
                      if (pending != null) {
                        return pending.future;
                      }
                      return allowCommit;
                    },
                  ),
                  child: const Text(
                    'Open',
                    key: ValueKey('open-identity-dialog'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(const ValueKey('open-identity-dialog')));
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsOneWidget);

      await tester.enterText(
        find.byKey(const ValueKey('identity-nickname-field')),
        'UpdatedName',
      );
      pendingCommit = Completer<bool>();
      await tester.tap(find.byKey(const ValueKey('identity-dialog-done')));
      await tester.pump();
      // While commit is in flight, Done button is disabled and ignores repeat taps.
      await tester.tap(find.byKey(const ValueKey('identity-dialog-done')));
      await tester.pump();
      expect(submitted, equals(['UpdatedName']));

      pendingCommit.complete(false);
      pendingCommit = null;
      await tester.pumpAndSettle();
      expect(find.text(_zh.identityTitle), findsOneWidget);
      expect(find.byType(TextField), findsOneWidget);

      allowCommit = true;
      await tester.tap(find.byKey(const ValueKey('identity-dialog-done')));
      await tester.pumpAndSettle();
      expect(submitted, equals(['UpdatedName', 'UpdatedName']));
      expect(find.text(_zh.identityTitle), findsNothing);
    },
  );

  testWidgets(
    'rejects nicknames outside 3..=30 Unicode characters via NoticeCenter and accepts 30 CJK characters',
    (tester) async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final submitted = <String>[];
      await tester.pumpWidget(
        buildTestWidget(
          nickname: 'InitialName',
          onRename: submitted.add,
          container: container,
        ),
      );

      await tester.tap(find.byKey(const ValueKey('open-identity-dialog')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('identity-edit')));
      await tester.pumpAndSettle();

      // 2 Chinese characters (6 UTF-8 bytes) is under the 3-character minimum -> blocked with NoticeCenter.
      await tester.enterText(
        find.byKey(const ValueKey('identity-nickname-field')),
        '测试',
      );
      await tester.tap(find.byKey(const ValueKey('identity-save')));
      await tester.pumpAndSettle();

      expect(submitted, isEmpty);
      expect(find.byType(TextField), findsOneWidget);
      expect(
        container.read(noticeCenterProvider).first.message,
        _zh.nicknameInvalidLength(3, 30),
      );

      // 31 Chinese characters exceeds max 30 -> blocked with NoticeCenter.
      await tester.enterText(
        find.byKey(const ValueKey('identity-nickname-field')),
        '测' * 31,
      );
      await tester.tap(find.byKey(const ValueKey('identity-save')));
      await tester.pumpAndSettle();

      expect(submitted, isEmpty);
      expect(find.byType(TextField), findsOneWidget);
      expect(
        container.read(noticeCenterProvider).first.message,
        _zh.nicknameInvalidLength(3, 30),
      );

      // 30 Chinese characters (90 UTF-8 bytes) is valid -> commits cleanly.
      final thirtyChinese = '测' * 30;
      await tester.enterText(
        find.byKey(const ValueKey('identity-nickname-field')),
        thirtyChinese,
      );
      await tester.tap(find.byKey(const ValueKey('identity-save')));
      await tester.pumpAndSettle();

      expect(submitted, equals([thirtyChinese]));
      expect(find.byType(TextField), findsNothing);
      expect(find.text(thirtyChinese), findsOneWidget);
    },
  );

  group('multi-identity management dialog', () {
    Widget buildMultiDialogHarness({
      required ProviderContainer container,
      bool startEditing = false,
      String? initialEditIdentityId,
    }) {
      return UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          locale: const Locale('zh'),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: buildAppTheme(Brightness.light),
          builder: (context, child) =>
              PrismRootScope(brightness: Brightness.light, child: child!),
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) => ElevatedButton(
                onPressed: () => showCurrentIdentityDialog(
                  context,
                  ref,
                  startEditing: startEditing,
                  initialEditIdentityId: initialEditIdentityId,
                ),
                child: const Text(
                  'Open',
                  key: ValueKey('open-multi-identity-dialog'),
                ),
              ),
            ),
          ),
        ),
      );
    }

    testWidgets(
      'lists identities with radio semantics without button flag, switches active, renames, expands details with UID copy, and gates delete',
      (tester) async {
        final semantics = tester.ensureSemantics();
        final copiedTexts = <String>[];
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async {
            if (call.method == 'Clipboard.setData') {
              final args = call.arguments as Map<dynamic, dynamic>;
              copiedTexts.add(args['text'] as String);
            }
            return null;
          },
        );
        addTearDown(() {
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.platform,
            null,
          );
        });
        try {
          final events = StreamController<CoreEvent>.broadcast(sync: true);
          final core = _MultiIdentityDialogCore(
            events,
            initialActiveId: 'id-main',
            initialIdentities: const <IdentityView>[
              IdentityView(
                id: 'id-main',
                nickname: 'MainNick',
                sha1Uid: 'sha1-main-uid',
                sha256Uid: 'sha256-main-uid',
                securityLevel: 10,
                createdAt: 1000,
              ),
              IdentityView(
                id: 'id-alt',
                nickname: 'AltNick',
                sha1Uid: 'sha1-alt-uid',
                sha256Uid: 'sha256-alt-uid',
                securityLevel: 14,
                createdAt: 2000,
              ),
              IdentityView(
                id: 'id-broken',
                nickname: 'BrokenNick',
                sha1Uid: '',
                sha256Uid: '',
                securityLevel: 0,
                createdAt: 3000,
                corrupted: true,
              ),
            ],
            initialServers: const <ServerProfileView>[
              ServerProfileView(
                id: 's1',
                label: 'S1',
                host: 's1.example.com',
                port: 9987,
                identityId: 'id-alt',
              ),
              ServerProfileView(
                id: 's-broken',
                label: 'BrokenSrv',
                host: 'broken.example.com',
                port: 9987,
                identityId: 'id-broken',
              ),
            ],
          );
          final container = ProviderContainer(
            overrides: [coreSessionProvider.overrideWithValue(core)],
          );
          addTearDown(() async {
            container.dispose();
            await events.close();
          });

          container.read(sessionViewProvider);
          await tester.pumpWidget(
            buildMultiDialogHarness(container: container),
          );
          await tester.pumpAndSettle();

          // Mark id-main as in-use connected identity so its delete button is disabled.
          events.add(
            const CoreEvent.state(
              state: CoreSessionState.connected(clientId: 1, channelId: 5),
              connectedIdentityId: 'id-main',
            ),
          );
          await tester.pumpAndSettle();

          await tester.tap(
            find.byKey(const ValueKey('open-multi-identity-dialog')),
          );
          await tester.pumpAndSettle();

          // Radio selection zone exposes mutually exclusive checked/selected without button=true.
          final mainSelectNode = tester.getSemantics(
            find.byKey(const ValueKey('identity-select-id-main')),
          );
          final mainData = mainSelectNode.getSemanticsData();
          expect(mainData.flagsCollection.isInMutuallyExclusiveGroup, isTrue);
          expect(mainData.flagsCollection.isChecked, CheckedState.isTrue);
          expect(mainData.flagsCollection.isButton, isFalse);

          final altSelectNode = tester.getSemantics(
            find.byKey(const ValueKey('identity-select-id-alt')),
          );
          final altData = altSelectNode.getSemanticsData();
          expect(altData.flagsCollection.isInMutuallyExclusiveGroup, isTrue);
          expect(altData.flagsCollection.isChecked, CheckedState.isFalse);
          expect(altData.flagsCollection.isButton, isFalse);

          // Active and inactive identity names keep the same font weight, omit server count / middle-dot copy, and stay vertically centered.
          expect(
            tester.widget<Text>(find.text('MainNick')).style?.fontWeight,
            equals(tester.widget<Text>(find.text('AltNick')).style?.fontWeight),
          );
          expect(find.textContaining('·'), findsNothing);
          expect(find.textContaining('台服务器'), findsNothing);
          expect(find.textContaining('密钥'), findsNothing);
          final mainRow = find.byKey(const ValueKey('identity-item-id-main'));
          expect(
            find.descendant(of: mainRow, matching: find.byType(SelectionBadge)),
            findsOneWidget,
          );
          final mainRowCenterY = tester
              .getCenter(find.byKey(const ValueKey('identity-select-id-main')))
              .dy;
          expect(
            tester.getCenter(find.text('MainNick')).dy,
            closeTo(mainRowCenterY, 2.0),
          );

          // Trailing actions button includes identity nickname in its semantic label, and Import uses AppGlyphs.upload.
          final mainActionsNode = tester.getSemantics(
            find.byKey(const ValueKey('identity-actions-id-main')),
          );
          expect(
            mainActionsNode.getSemanticsData().label,
            _zh.identityActions('MainNick'),
          );
          expect(
            find.descendant(
              of: find.byKey(const ValueKey('identity-import-open')),
              matching: find.byWidgetPredicate(
                (w) => w is GlyphIcon && w.glyph == AppGlyphs.upload,
              ),
            ),
            findsOneWidget,
          );

          // Corrupted identity row stays clean (muted name, no inline red subtitle) and notifies via NoticeCenter on tap.
          final brokenRow = find.byKey(
            const ValueKey('identity-item-id-broken'),
          );
          final brokenText = tester.widget<Text>(
            find.descendant(of: brokenRow, matching: find.text('BrokenNick')),
          );
          final scheme = Theme.of(tester.element(brokenRow)).colorScheme;
          expect(brokenText.style?.color, scheme.onSurfaceVariant);
          expect(
            find.descendant(
              of: brokenRow,
              matching: find.text(_zh.errorIdentityCorrupted),
            ),
            findsNothing,
          );

          await tester.tap(
            find.byKey(const ValueKey('identity-select-id-broken')),
          );
          await tester.pumpAndSettle();
          expect(core.calls, isNot(contains('setActive:id-broken')));
          final brokenNotice = container.read(noticeCenterProvider).first;
          expect(brokenNotice.message, _zh.errorIdentityCorrupted);
          expect(brokenNotice.tone, NoticeTone.error);
          expect(brokenNotice.message, isNot(contains('密钥')));

          // Expanding details on corrupted identity displays clean corrupted notice without blank UIDs.
          await tester.tap(
            find.byKey(const ValueKey('identity-actions-id-broken')),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.text(_zh.identityDetailsShow));
          await tester.pumpAndSettle();
          expect(
            find.descendant(
              of: find.byKey(const ValueKey('identity-details-id-broken')),
              matching: find.text(_zh.errorIdentityCorrupted),
            ),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey('identity-copy-sha1-id-broken')),
            findsNothing,
          );

          // In-use id-main row keeps delete clickable without inline subtitle and emits NoticeCenter reason on tap.
          await tester.tap(
            find.byKey(const ValueKey('identity-actions-id-main')),
          );
          await tester.pumpAndSettle();
          expect(find.byType(PopupMenu), findsOneWidget);
          expect(find.text(_zh.identityDelete), findsOneWidget);
          expect(find.text(_zh.errorIdentityInUse), findsNothing);
          await tester.tap(find.text(_zh.identityDelete));
          await tester.pumpAndSettle();
          expect(
            find.byKey(const ValueKey('identity-delete-confirm')),
            findsNothing,
          );
          final inUseNotice = container.read(noticeCenterProvider).first;
          expect(inUseNotice.message, _zh.errorIdentityInUse);
          expect(inUseNotice.tone, NoticeTone.info);

          // Tap alt radio zone to switch active identity without changing font weight.
          await tester.tap(
            find.byKey(const ValueKey('identity-select-id-alt')),
          );
          await tester.pumpAndSettle();
          expect(core.calls, contains('setActive:id-alt'));
          expect(
            container.read(sessionViewProvider).activeIdentityId,
            'id-alt',
          );
          expect(
            tester.widget<Text>(find.text('MainNick')).style?.fontWeight,
            equals(tester.widget<Text>(find.text('AltNick')).style?.fontWeight),
          );

          // Expand details on id-alt via row actions menu and copy TS3 / TS6 UIDs.
          await tester.tap(
            find.byKey(const ValueKey('identity-actions-id-alt')),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.text(_zh.identityDetailsShow));
          await tester.pumpAndSettle();
          expect(find.text('14'), findsOneWidget);
          expect(find.text('sha1-alt-uid'), findsOneWidget);
          expect(find.text('sha256-alt-uid'), findsOneWidget);

          // Copyable UID row must not announce TS3 UID label twice.
          final sha1CopyNode = tester.getSemantics(
            find.byKey(const ValueKey('identity-copy-sha1-id-alt')),
          );
          final sha1Label = sha1CopyNode.getSemanticsData().label;
          expect(_zh.identityTs3Uid.allMatches(sha1Label).length, equals(1));

          await tester.tap(
            find.byKey(const ValueKey('identity-copy-sha1-id-alt')),
          );
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(const ValueKey('identity-copy-sha256-id-alt')),
          );
          await tester.pumpAndSettle();
          expect(copiedTexts, equals(['sha1-alt-uid', 'sha256-alt-uid']));
          expect(
            container.read(noticeCenterProvider).first.message,
            _zh.commonCopied,
          );

          // Inline rename on id-alt via row actions menu.
          await tester.tap(
            find.byKey(const ValueKey('identity-actions-id-alt')),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.text(_zh.identityRename));
          await tester.pumpAndSettle();
          await tester.enterText(
            find.byKey(const ValueKey('identity-nickname-field')),
            'AltRenamed',
          );
          await tester.tap(find.byKey(const ValueKey('identity-save')));
          await tester.pumpAndSettle();
          expect(core.calls, contains('rename:id-alt:AltRenamed'));
          expect(find.text('AltRenamed'), findsOneWidget);

          // Delete confirmation runs inline without stacking a second modal and shows bound server warning.
          final modalSurfaces = find.byWidgetPredicate(
            (w) => w is Surface && w.shape == formSheetShape,
          );
          expect(modalSurfaces, findsOneWidget);
          await tester.tap(
            find.byKey(const ValueKey('identity-actions-id-alt')),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.text(_zh.identityDelete));
          await tester.pumpAndSettle();
          expect(modalSurfaces, findsOneWidget);
          expect(
            find.text(_zh.identityDeleteBodyWithServers(1)),
            findsOneWidget,
          );

          await tester.tap(
            find.byKey(const ValueKey('identity-delete-confirm')),
          );
          await tester.pumpAndSettle();
          expect(core.calls, contains('delete:id-alt'));
          expect(modalSurfaces, findsOneWidget);
          expect(
            find.byKey(const ValueKey('identity-item-id-alt')),
            findsNothing,
          );
        } finally {
          semantics.dispose();
        }
      },
    );

    testWidgets(
      'create identity subview validates length inline, sets active switch semantics, and chains setActiveIdentity',
      (tester) async {
        final events = StreamController<CoreEvent>.broadcast(sync: true);
        final core = _MultiIdentityDialogCore(
          events,
          initialActiveId: 'id-main',
          initialIdentities: const <IdentityView>[
            IdentityView(
              id: 'id-main',
              nickname: 'MainNick',
              sha1Uid: 'sha1-main',
              sha256Uid: 'sha256-main',
              securityLevel: 8,
              createdAt: 1000,
            ),
          ],
        );
        final container = ProviderContainer(
          overrides: [coreSessionProvider.overrideWithValue(core)],
        );
        addTearDown(() async {
          container.dispose();
          await events.close();
        });

        container.read(sessionViewProvider);
        await tester.pumpWidget(buildMultiDialogHarness(container: container));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('open-multi-identity-dialog')),
        );
        await tester.pumpAndSettle();

        // Single identity hides delete action from the row menu.
        await tester.tap(
          find.byKey(const ValueKey('identity-actions-id-main')),
        );
        await tester.pumpAndSettle();
        expect(find.text(_zh.identityRename), findsOneWidget);
        expect(find.text(_zh.identityDetailsShow), findsOneWidget);
        expect(find.text(_zh.identityDelete), findsNothing);
        await tester.tapAt(const Offset(4, 4));
        await tester.pumpAndSettle();

        final modalSurfaces = find.byWidgetPredicate(
          (w) => w is Surface && w.shape == formSheetShape,
        );
        await tester.tap(find.byKey(const ValueKey('identity-create-open')));
        await tester.pumpAndSettle();
        expect(modalSurfaces, findsOneWidget);

        // Short nickname triggers inline validation error without calling core.
        await tester.enterText(
          find.byKey(const ValueKey('identity-create-nickname-field')),
          'ab',
        );
        await tester.tap(find.byKey(const ValueKey('identity-create-submit')));
        await tester.pumpAndSettle();
        expect(find.text(_zh.nicknameInvalidLength(3, 30)), findsOneWidget);
        expect(core.calls, isEmpty);

        // Verify switch carries required semanticLabel.
        final activeSwitch = tester.widget<Switch>(
          find.byKey(const ValueKey('identity-create-set-active')),
        );
        expect(activeSwitch.semanticLabel, _zh.identitySetAsActive);

        await tester.enterText(
          find.byKey(const ValueKey('identity-create-nickname-field')),
          'GamingNick',
        );
        await tester.tap(
          find.byKey(const ValueKey('identity-create-set-active')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('identity-create-submit')));
        await tester.pumpAndSettle();

        expect(core.calls, ['create:GamingNick:active=true']);
        expect(
          container.read(sessionViewProvider).activeIdentityId,
          'id-created',
        );
        expect(modalSurfaces, findsOneWidget);
        expect(find.text('GamingNick'), findsOneWidget);
      },
    );

    testWidgets(
      'TS3 .ini import previews UIDs/level, blocks duplicate overwrite with switch action, and imports unique identity',
      (tester) async {
        final events = StreamController<CoreEvent>.broadcast(sync: true);
        final core = _MultiIdentityDialogCore(
          events,
          initialActiveId: 'id-main',
          initialIdentities: const <IdentityView>[
            IdentityView(
              id: 'id-main',
              nickname: 'MainNick',
              sha1Uid: 'sha1-main',
              sha256Uid: 'sha256-main',
              securityLevel: 8,
              createdAt: 1000,
            ),
            IdentityView(
              id: 'id-existing',
              nickname: 'ExistingTS3',
              sha1Uid: 'sha1-dup',
              sha256Uid: 'sha256-dup',
              securityLevel: 20,
              createdAt: 2000,
            ),
          ],
        );
        var pickedPath = '/tmp/dup.ini';
        final container = ProviderContainer(
          overrides: [
            coreSessionProvider.overrideWithValue(core),
            ts3IdentityFilePickerProvider.overrideWithValue(
              () async => pickedPath,
            ),
          ],
        );
        addTearDown(() async {
          container.dispose();
          await events.close();
        });

        container.read(sessionViewProvider);
        await tester.pumpWidget(buildMultiDialogHarness(container: container));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('open-multi-identity-dialog')),
        );
        await tester.pumpAndSettle();

        // 1. Duplicate preview blocks import and offers switch-to-existing.
        core.nextPreview = const Ts3IdentityImportPreviewView(
          sha1Uid: 'sha1-dup',
          sha256Uid: 'sha256-dup',
          securityLevel: 20,
          suggestedNickname: 'DupName',
          duplicateIdentityId: 'id-existing',
        );
        await tester.tap(find.byKey(const ValueKey('identity-import-open')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('identity-import-duplicate-banner')),
          findsOneWidget,
        );
        expect(
          find.text(_zh.identityImportDuplicate('ExistingTS3')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('identity-import-submit')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('identity-import-switch-existing')),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(const ValueKey('identity-import-switch-existing')),
        );
        await tester.pumpAndSettle();
        expect(core.calls, contains('setActive:id-existing'));
        expect(
          container.read(sessionViewProvider).activeIdentityId,
          'id-existing',
        );

        // 2. Non-duplicate preview prefills suggestedNickname and imports cleanly with setActive.
        pickedPath = '/tmp/fresh.ini';
        core.nextPreview = const Ts3IdentityImportPreviewView(
          sha1Uid: 'sha1-fresh',
          sha256Uid: 'sha256-fresh',
          securityLevel: 18,
          suggestedNickname: 'ImportedSuggested',
        );
        await tester.tap(find.byKey(const ValueKey('identity-import-open')));
        await tester.pumpAndSettle();

        expect(find.text('sha1-fresh'), findsOneWidget);
        expect(find.text('sha256-fresh'), findsOneWidget);
        expect(
          tester
              .widget<TextField>(
                find.byKey(const ValueKey('identity-import-nickname-field')),
              )
              .controller!
              .text,
          'ImportedSuggested',
        );

        await tester.tap(
          find.byKey(const ValueKey('identity-import-set-active')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('identity-import-submit')));
        await tester.pumpAndSettle();

        expect(
          core.calls,
          contains('import:/tmp/fresh.ini:ImportedSuggested:active=true'),
        );
        expect(
          container.read(sessionViewProvider).activeIdentityId,
          'id-imported',
        );

        // 3. Clearing the prefilled suggested nickname sends explicit '' so Rust falls back to FlSpeakUser.
        pickedPath = '/tmp/cleared.ini';
        core.nextPreview = const Ts3IdentityImportPreviewView(
          sha1Uid: 'sha1-cleared',
          sha256Uid: 'sha256-cleared',
          securityLevel: 12,
          suggestedNickname: 'PrefilledFromIni',
        );
        await tester.tap(find.byKey(const ValueKey('identity-import-open')));
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const ValueKey('identity-import-nickname-field')),
          '',
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('identity-import-submit')));
        await tester.pumpAndSettle();

        expect(core.calls.last, 'import:/tmp/cleared.ini::active=false');
        expect(find.text(SessionPreferences.fallbackNickname), findsOneWidget);
      },
    );

    testWidgets(
      'disabled radio identity row in locked store uses readOnly without enabled=false on macOS and keeps disabled on Android',
      (tester) async {
        final semantics = tester.ensureSemantics();
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        try {
          for (final platform in [
            TargetPlatform.macOS,
            TargetPlatform.android,
          ]) {
            debugDefaultTargetPlatformOverride = platform;
            final events = StreamController<CoreEvent>.broadcast(sync: true);
            final core = _MultiIdentityDialogCore(
              events,
              initialActiveId: 'id-main',
              locked: true,
              initialIdentities: const <IdentityView>[
                IdentityView(
                  id: 'id-main',
                  nickname: 'MainNick',
                  sha1Uid: 'sha1-main',
                  sha256Uid: 'sha256-main',
                  securityLevel: 8,
                  createdAt: 1000,
                ),
                IdentityView(
                  id: 'id-alt',
                  nickname: 'AltNick',
                  sha1Uid: 'sha1-alt',
                  sha256Uid: 'sha256-alt',
                  securityLevel: 12,
                  createdAt: 2000,
                ),
              ],
            );
            final container = ProviderContainer(
              overrides: [coreSessionProvider.overrideWithValue(core)],
            );

            container.read(sessionViewProvider);
            await tester.pumpWidget(
              buildMultiDialogHarness(container: container),
            );
            await tester.pumpAndSettle();
            await tester.tap(
              find.byKey(const ValueKey('open-multi-identity-dialog')),
            );
            await tester.pumpAndSettle();

            final altNode = tester.getSemantics(
              find.byKey(const ValueKey('identity-select-id-alt')),
            );
            final flags = altNode.getSemanticsData().flagsCollection;
            expect(flags.isInMutuallyExclusiveGroup, isTrue);
            expect(flags.isButton, isFalse);
            if (platform == TargetPlatform.macOS) {
              expect(flags.isReadOnly, isTrue);
              expect(flags.isEnabled, isNot(Tristate.isFalse));
            } else {
              expect(flags.isEnabled, Tristate.isFalse);
            }

            await tester.pumpWidget(const SizedBox.shrink());
            await tester.pumpAndSettle();
            container.dispose();
            await events.close();
          }
        } finally {
          semantics.dispose();
        }
      },
    );

    testWidgets(
      'locked identity store shows locked banner, disables create/import, and hides rename and delete in row menu',
      (tester) async {
        final events = StreamController<CoreEvent>.broadcast(sync: true);
        final core = _MultiIdentityDialogCore(
          events,
          initialActiveId: 'id-main',
          locked: true,
          initialIdentities: const <IdentityView>[
            IdentityView(
              id: 'id-main',
              nickname: 'MainNick',
              sha1Uid: 'sha1-main',
              sha256Uid: 'sha256-main',
              securityLevel: 8,
              createdAt: 1000,
            ),
            IdentityView(
              id: 'id-alt',
              nickname: 'AltNick',
              sha1Uid: 'sha1-alt',
              sha256Uid: 'sha256-alt',
              securityLevel: 12,
              createdAt: 2000,
            ),
          ],
        );
        final container = ProviderContainer(
          overrides: [coreSessionProvider.overrideWithValue(core)],
        );
        addTearDown(() async {
          container.dispose();
          await events.close();
        });

        container.read(sessionViewProvider);
        await tester.pumpWidget(buildMultiDialogHarness(container: container));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('open-multi-identity-dialog')),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('identity-store-locked-banner')),
          findsOneWidget,
        );
        expect(
          tester
              .widget<OutlinedButton>(
                find.byKey(const ValueKey('identity-create-open')),
              )
              .onPressed,
          isNull,
        );
        expect(
          tester
              .widget<OutlinedButton>(
                find.byKey(const ValueKey('identity-import-open')),
              )
              .onPressed,
          isNull,
        );

        await tester.tap(find.byKey(const ValueKey('identity-actions-id-alt')));
        await tester.pumpAndSettle();
        expect(find.text(_zh.identityDetailsShow), findsOneWidget);
        expect(find.text(_zh.identityRename), findsNothing);
        expect(find.text(_zh.identityDelete), findsNothing);
      },
    );

    testWidgets(
      'deleting an upgrading identity notifies via NoticeCenter and delayed menu callbacks survive dialog disposal',
      (tester) async {
        final events = StreamController<CoreEvent>.broadcast(sync: true);
        final core = _MultiIdentityDialogCore(
          events,
          initialActiveId: 'id-main',
          initialIdentities: const <IdentityView>[
            IdentityView(
              id: 'id-main',
              nickname: 'MainNick',
              sha1Uid: 'sha1-main',
              sha256Uid: 'sha256-main',
              securityLevel: 8,
              createdAt: 1000,
            ),
            IdentityView(
              id: 'id-alt',
              nickname: 'AltNick',
              sha1Uid: 'sha1-alt',
              sha256Uid: 'sha256-alt',
              securityLevel: 12,
              createdAt: 2000,
            ),
          ],
        );
        final container = ProviderContainer(
          overrides: [coreSessionProvider.overrideWithValue(core)],
        );
        addTearDown(() async {
          container.dispose();
          await events.close();
        });

        container.read(sessionViewProvider);
        events.add(
          const CoreEvent.identityUpgrade(
            identityId: 'id-alt',
            from: 12,
            to: 20,
          ),
        );
        await tester.pumpWidget(buildMultiDialogHarness(container: container));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('open-multi-identity-dialog')),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const ValueKey('identity-actions-id-alt')));
        await tester.pumpAndSettle();
        expect(find.text(_zh.errorIdentityUpgrading), findsNothing);
        await tester.tap(find.text(_zh.identityDelete));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('identity-delete-confirm')),
          findsNothing,
        );
        final notice = container.read(noticeCenterProvider).first;
        expect(notice.message, _zh.errorIdentityUpgrading);
        expect(notice.tone, NoticeTone.info);

        // Trigger a delayed PopupAnchor menu action and dispose dialog mid-animation.
        await tester.tap(
          find.byKey(const ValueKey('identity-actions-id-main')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text(_zh.identityRename));
        await tester.pump(const Duration(milliseconds: 20));
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'multi-identity dialog isolates high-frequency speaking, telemetry, and transfer updates from rebuilding',
      (tester) async {
        final events = StreamController<CoreEvent>.broadcast(sync: true);
        final core = _MultiIdentityDialogCore(
          events,
          initialActiveId: 'id-main',
          initialIdentities: const <IdentityView>[
            IdentityView(
              id: 'id-main',
              nickname: 'MainNick',
              sha1Uid: 'sha1-main',
              sha256Uid: 'sha256-main',
              securityLevel: 8,
              createdAt: 1000,
            ),
          ],
        );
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
            connectedIdentityId: 'id-main',
          ),
        );
        events.add(
          const CoreEvent.snapshot(
            channels: <ChannelView>[],
            clients: <ClientView>[
              ClientView(id: 1, nickname: 'MainNick', uid: 'u1', channelId: 5),
              ClientView(id: 2, nickname: 'Peer', uid: 'u2', channelId: 5),
            ],
          ),
        );
        await tester.pumpWidget(buildMultiDialogHarness(container: container));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('open-multi-identity-dialog')),
        );
        await tester.pumpAndSettle();

        final dialogRoot = tester.element(
          find.byWidgetPredicate(
            (w) => w is Surface && w.shape == formSheetShape,
          ),
        );
        bool isInsideDialog(Element element) {
          if (identical(element, dialogRoot)) return true;
          var inside = false;
          element.visitAncestorElements((ancestor) {
            if (identical(ancestor, dialogRoot)) {
              inside = true;
              return false;
            }
            return true;
          });
          return inside;
        }

        final rebuiltInDialog = <String>[];
        final prevRebuild = debugOnRebuildDirtyWidget;
        debugOnRebuildDirtyWidget = (element, _) {
          if (isInsideDialog(element)) {
            rebuiltInDialog.add(element.widget.runtimeType.toString());
          }
        };
        try {
          events.add(CoreEvent.speaking(clientIds: Int32List.fromList([2])));
          events.add(const CoreEvent.selfSpeaking(speaking: true));
          events.add(
            const CoreEvent.network(
              telemetry: NetworkTelemetry(
                roundTripMs: 32,
                jitterMs: 3,
                recentFailurePercent: 0,
                probesSent: 20,
                probesFailed: 0,
                connectedSeconds: 90,
                lossInPercent: 0,
                lossOutPercent: 0,
                sampledAt: 2000,
              ),
            ),
          );
          events.add(
            const CoreEvent.transferStarted(
              id: 7,
              direction: CoreTransferDirection.download,
              remotePath: '/file.bin',
              total: 1024,
            ),
          );
          events.add(
            const CoreEvent.transferProgress(
              id: 7,
              transferred: 512,
              total: 1024,
            ),
          );
          await tester.pump();
          expect(rebuiltInDialog, isEmpty);

          // Control check: an actual identity change DOES rebuild the dialog.
          events.add(
            const CoreEvent.identities(
              list: IdentityListView(
                activeIdentityId: 'id-main',
                identities: <IdentityView>[
                  IdentityView(
                    id: 'id-main',
                    nickname: 'UpdatedNick',
                    sha1Uid: 'sha1-main',
                    sha256Uid: 'sha256-main',
                    securityLevel: 8,
                    createdAt: 1000,
                  ),
                ],
              ),
            ),
          );
          await tester.pump();
          expect(rebuiltInDialog, isNotEmpty);
        } finally {
          debugOnRebuildDirtyWidget = prevRebuild;
        }
      },
    );

    testWidgets(
      'multi-identity dialog renders without overflow on narrow viewport at 2x text scale',
      (tester) async {
        tester.view.physicalSize = const Size(360, 700);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final events = StreamController<CoreEvent>.broadcast(sync: true);
        final core = _MultiIdentityDialogCore(
          events,
          initialActiveId: 'id-main',
          initialIdentities: const <IdentityView>[
            IdentityView(
              id: 'id-main',
              nickname: 'VeryLongIdentityNicknameForNarrowScreen',
              sha1Uid: 'sha1-main-very-long-uid-value-0123456789',
              sha256Uid: 'sha256-main-very-long-uid-value-0123456789',
              securityLevel: 24,
              createdAt: 1000,
            ),
            IdentityView(
              id: 'id-broken',
              nickname: 'BrokenLongNickname',
              sha1Uid: '',
              sha256Uid: '',
              securityLevel: 0,
              createdAt: 2000,
              corrupted: true,
            ),
          ],
        );
        final container = ProviderContainer(
          overrides: [coreSessionProvider.overrideWithValue(core)],
        );
        addTearDown(() async {
          container.dispose();
          await events.close();
        });

        container.read(sessionViewProvider);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              locale: const Locale('en'),
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              theme: buildAppTheme(Brightness.light),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: const TextScaler.linear(2.0)),
                child: PrismRootScope(
                  brightness: Brightness.light,
                  child: child!,
                ),
              ),
              home: Scaffold(
                body: Consumer(
                  builder: (context, ref, _) => ElevatedButton(
                    onPressed: () => showCurrentIdentityDialog(context, ref),
                    child: const Text(
                      'Open',
                      key: ValueKey('open-multi-identity-dialog'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const ValueKey('open-multi-identity-dialog')),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.textContaining('·'), findsNothing);
      },
    );

    for (final (label, brightness, pureBlack, expectedDialogLevel) in const [
      ('light', Brightness.light, false, SurfaceLevel.card),
      ('dark', Brightness.dark, false, SurfaceLevel.block),
      ('pureBlack', Brightness.dark, true, SurfaceLevel.block),
    ]) {
      testWidgets(
        'inline rename slot and expanded details keep distinct surface contrast from parent SurfaceCard in desktop $label mode',
        (tester) async {
          tester.view.physicalSize = const Size(1280, 800);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          final events = StreamController<CoreEvent>.broadcast(sync: true);
          final core = _MultiIdentityDialogCore(
            events,
            initialActiveId: 'id-main',
            initialIdentities: const <IdentityView>[
              IdentityView(
                id: 'id-main',
                nickname: 'MainNick',
                sha1Uid: 'sha1-main',
                sha256Uid: 'sha256-main',
                securityLevel: 10,
                createdAt: 1000,
              ),
              IdentityView(
                id: 'id-alt',
                nickname: 'AltNick',
                sha1Uid: 'sha1-alt',
                sha256Uid: 'sha256-alt',
                securityLevel: 14,
                createdAt: 2000,
              ),
            ],
          );
          final container = ProviderContainer(
            overrides: [coreSessionProvider.overrideWithValue(core)],
          );
          addTearDown(() async {
            container.dispose();
            await events.close();
          });

          container.read(sessionViewProvider);
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: MaterialApp(
                locale: const Locale('zh'),
                localizationsDelegates: appLocalizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                theme: buildAppTheme(brightness, pureBlack: pureBlack),
                builder: (context, child) => PrismRootScope(
                  brightness: brightness,
                  pureBlack: pureBlack,
                  child: child!,
                ),
                home: Scaffold(
                  body: Consumer(
                    builder: (context, ref, _) => ElevatedButton(
                      onPressed: () => showCurrentIdentityDialog(context, ref),
                      child: const Text(
                        'Open',
                        key: ValueKey('open-multi-identity-dialog'),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          await tester.tap(
            find.byKey(const ValueKey('open-multi-identity-dialog')),
          );
          await tester.pumpAndSettle();

          final cardFinder = find.byType(SurfaceCard).first;
          expect(
            SurfaceScope.of(tester.element(cardFinder)),
            expectedDialogLevel,
          );
          final cardDecoration =
              tester
                      .widget<DecoratedBox>(
                        find
                            .descendant(
                              of: cardFinder,
                              matching: find.byType(DecoratedBox),
                            )
                            .first,
                      )
                      .decoration
                  as ShapeDecoration;
          final cardColor = cardDecoration.color!;

          // 1. Expanded details panel contrasts cleanly with parent SurfaceCard.
          await tester.tap(
            find.byKey(const ValueKey('identity-actions-id-alt')),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.text(_zh.identityDetailsShow));
          await tester.pumpAndSettle();

          final detailsFinder = find.byKey(
            const ValueKey('identity-details-id-alt'),
          );
          final detailsDecoration =
              tester
                      .widget<DecoratedBox>(
                        find
                            .descendant(
                              of: detailsFinder,
                              matching: find.byType(DecoratedBox),
                            )
                            .first,
                      )
                      .decoration
                  as ShapeDecoration;
          expect(detailsDecoration.color, isNotNull);
          expect(detailsDecoration.color, isNot(cardColor));

          // 2. Inline rename input slot contrasts cleanly with parent SurfaceCard, matches InputDecorationTheme, and preserves row/card/avatar geometry across focus transitions.
          final mainRowFinder = find.byKey(
            const ValueKey('identity-item-id-main'),
          );
          final mainAvatarFinder = find.byKey(
            const ValueKey('identity-avatar-id-main'),
          );
          final idleCardSize = tester.getSize(cardFinder);
          final idleRowSize = tester.getSize(mainRowFinder);
          final idleAvatarTopLeft = tester.getTopLeft(mainAvatarFinder);

          await tester.tap(
            find.byKey(const ValueKey('identity-actions-id-main')),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.text(_zh.identityRename));
          await tester.pumpAndSettle();

          final renameRowFinder = find.byKey(
            const ValueKey('identity-item-id-main'),
          );
          expect(tester.getSize(renameRowFinder), equals(idleRowSize));
          expect(tester.getSize(cardFinder), equals(idleCardSize));
          expect(
            tester.getTopLeft(mainAvatarFinder),
            equals(idleAvatarTopLeft),
          );

          FocusManager.instance.primaryFocus?.unfocus();
          await tester.pumpAndSettle();
          expect(tester.getSize(renameRowFinder), equals(idleRowSize));
          expect(tester.getSize(cardFinder), equals(idleCardSize));

          final renameDecoration =
              tester
                      .widget<DecoratedBox>(
                        find
                            .descendant(
                              of: renameRowFinder,
                              matching: find.byType(DecoratedBox),
                            )
                            .first,
                      )
                      .decoration
                  as ShapeDecoration;
          final expectedInputFill = InputDecorationTheme.of(
            tester.element(renameRowFinder),
          ).fillColor;
          expect(renameDecoration.color, expectedInputFill);
          expect(renameDecoration.color, isNot(cardColor));
        },
      );
    }
  });
}

class _MultiIdentityDialogCore extends Fake implements CoreSession {
  _MultiIdentityDialogCore(
    this.eventsController, {
    required String initialActiveId,
    required List<IdentityView> initialIdentities,
    List<ServerProfileView> initialServers = const <ServerProfileView>[],
    this.locked = false,
  }) : _activeId = initialActiveId,
       _identities = List<IdentityView>.of(initialIdentities),
       _servers = List<ServerProfileView>.of(initialServers);

  final StreamController<CoreEvent> eventsController;
  final bool locked;
  final calls = <String>[];
  String _activeId;
  final List<IdentityView> _identities;
  final List<ServerProfileView> _servers;
  int _importSeq = 0;
  Ts3IdentityImportPreviewView? nextPreview;

  void _emitIdentities() {
    eventsController.add(
      CoreEvent.identities(
        list: IdentityListView(
          activeIdentityId: _activeId,
          identities: List<IdentityView>.unmodifiable(_identities),
          locked: locked,
        ),
      ),
    );
  }

  @override
  Stream<CoreEvent> events() => eventsController.stream;

  @override
  Future<List<ServerProfileView>> listServers() async => _servers;

  @override
  Future<List<ServerIconView>> listServerIcons() async => const [];

  @override
  Future<IdentityListView> listIdentities() async => IdentityListView(
    activeIdentityId: _activeId,
    identities: List<IdentityView>.unmodifiable(_identities),
    locked: locked,
  );

  @override
  Future<Uint8List?> loadSelfAvatarSnapshot({String? identityId}) async => null;

  @override
  Future<Uint8List?> fetchAvatar({required String uid}) async => null;

  @override
  Future<IdentityView> createIdentity({
    required String nickname,
    required bool setActive,
  }) async {
    calls.add('create:$nickname:active=$setActive');
    final created = IdentityView(
      id: 'id-created',
      nickname: nickname,
      sha1Uid: 'sha1-created',
      sha256Uid: 'sha256-created',
      securityLevel: 8,
      createdAt: 4000,
    );
    _identities.add(created);
    if (setActive) {
      _activeId = created.id;
    }
    _emitIdentities();
    return created;
  }

  @override
  Future<void> setActiveIdentity({required String id}) async {
    calls.add('setActive:$id');
    _activeId = id;
    _emitIdentities();
  }

  @override
  Future<IdentityView> renameIdentity({
    required String id,
    required String nickname,
  }) async {
    calls.add('rename:$id:$nickname');
    final idx = _identities.indexWhere((e) => e.id == id);
    final old = _identities[idx];
    final updated = IdentityView(
      id: old.id,
      nickname: nickname,
      sha1Uid: old.sha1Uid,
      sha256Uid: old.sha256Uid,
      securityLevel: old.securityLevel,
      createdAt: old.createdAt,
    );
    _identities[idx] = updated;
    _emitIdentities();
    return updated;
  }

  @override
  Future<void> deleteIdentity({required String id}) async {
    calls.add('delete:$id');
    _identities.removeWhere((e) => e.id == id);
    if (_activeId == id && _identities.isNotEmpty) {
      _activeId = _identities.first.id;
    }
    _emitIdentities();
  }

  @override
  Future<Ts3IdentityImportPreviewView> previewTs3IdentityImport({
    required String path,
  }) async {
    calls.add('preview:$path');
    return nextPreview!;
  }

  @override
  Future<IdentityView> importTs3Identity({
    required String path,
    String? nickname,
    required bool setActive,
  }) async {
    calls.add('import:$path:${nickname ?? 'null'}:active=$setActive');
    final resolvedNickname = nickname == null
        ? (nextPreview?.suggestedNickname ??
              SessionPreferences.fallbackNickname)
        : (nickname.trim().isEmpty
              ? SessionPreferences.fallbackNickname
              : nickname.trim());
    final id = _importSeq++ == 0 ? 'id-imported' : 'id-imported-$_importSeq';
    final imported = IdentityView(
      id: id,
      nickname: resolvedNickname,
      sha1Uid: nextPreview?.sha1Uid ?? 'sha1-imp',
      sha256Uid: nextPreview?.sha256Uid ?? 'sha256-imp',
      securityLevel: nextPreview?.securityLevel ?? 16,
      createdAt: 5000,
    );
    _identities.add(imported);
    if (setActive) {
      _activeId = imported.id;
    }
    _emitIdentities();
    return imported;
  }
}
