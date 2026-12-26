import 'dart:typed_data';

import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:material_ui/material_ui.dart' hide TextField;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flspeak/core/models.dart';
import 'package:flspeak/core/notices.dart';
import 'package:flspeak/core/preferences.dart';
import 'package:flspeak/core/providers.dart';
import 'package:flspeak/l10n/app_localizations.dart';
import 'package:flspeak/localization.dart';
import 'package:flspeak/theme/app_theme.dart';
import 'package:flspeak/widgets/monogram.dart';
import 'package:flspeak/widgets/prism.dart'
    show Surface, TextField, formSheetShape;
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
    int serverCount = 0,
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
              serverCount: serverCount,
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
    'the identity dialog shows the current identity, real server count, and rename entry',
    (tester) async {
      await tester.pumpWidget(
        buildTestWidget(
          nickname: 'FlSpeakUser',
          serverCount: 3,
          onRename: (_) {},
        ),
      );
      await tester.tap(find.byKey(const ValueKey('open-identity-dialog')));
      await tester.pumpAndSettle();

      expect(find.text(_zh.identityTitle), findsOneWidget);
      expect(find.text('FlSpeakUser'), findsOneWidget);
      expect(find.text(_zh.serversUsedBy(3)), findsOneWidget);
      expect(find.byKey(const ValueKey('identity-edit')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('identity-dialog-done')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'empty initial nickname and committing blank nickname fall back to fallbackNickname for display',
    (tester) async {
      String? updated;
      await tester.pumpWidget(
        buildTestWidget(
          nickname: '   ',
          serverCount: 0,
          onRename: (val) => updated = val,
        ),
      );
      await tester.tap(find.byKey(const ValueKey('open-identity-dialog')));
      await tester.pumpAndSettle();

      expect(find.text(SessionPreferences.fallbackNickname), findsOneWidget);
      expect(find.text(_zh.serversUsedBy(0)), findsOneWidget);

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
                    serverCount: 1,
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
    'startEditing opens input immediately and async failure keeps edit mode open until success',
    (tester) async {
      var allowCommit = false;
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
                    serverCount: 1,
                    startEditing: true,
                    onCommitRename: (value) async {
                      submitted.add(value);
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
      await tester.tap(find.byKey(const ValueKey('identity-dialog-done')));
      await tester.pumpAndSettle();
      expect(submitted, equals(['UpdatedName']));
      expect(find.text(_zh.identityTitle), findsOneWidget);
      expect(find.byType(TextField), findsOneWidget);

      allowCommit = true;
      await tester.tap(find.byKey(const ValueKey('identity-dialog-done')));
      await tester.pumpAndSettle();
      expect(submitted, equals(['UpdatedName', 'UpdatedName']));
      expect(find.text(_zh.identityTitle), findsNothing);
    },
  );
}
