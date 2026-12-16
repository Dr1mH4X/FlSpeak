import 'package:flspeak_ffi/flspeak_ffi.dart';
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

import 'package:flspeak/core/models.dart';
import 'package:flspeak/core/notices.dart';
import 'package:flspeak/core/providers.dart';
import 'package:flspeak/features/workspace/widgets/privilege_key_dialog.dart';
import 'package:flspeak/l10n/app_localizations.dart';
import 'package:flspeak/localization.dart';
import 'package:flspeak/theme/app_theme.dart';
import 'package:flspeak/widgets/prism.dart';

class _PrivilegeKeyController extends SessionController {
  final tokens = <String>[];
  CoreError? nextError;

  @override
  SessionView build() => const SessionView(
    state: CoreSessionState.connected(clientId: 1, channelId: 5),
    activeServerId: 'server-1',
    connectionEpoch: 2,
  );

  @override
  Future<void> usePrivilegeKey(String token) async {
    tokens.add(token);
    final error = nextError;
    if (error != null) {
      throw error;
    }
  }
}

void main() {
  testWidgets(
    'privilege key dialog validates inline errors and notifies on success',
    (tester) async {
      final controller = _PrivilegeKeyController();
      final container = ProviderContainer(
        overrides: [sessionViewProvider.overrideWith(() => controller)],
      );
      addTearDown(container.dispose);

      late Future<bool> dialogFuture;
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
              body: Consumer(
                builder: (context, ref, _) => FilledButton(
                  onPressed: () {
                    dialogFuture = showPrivilegeKeyDialog(context, ref);
                  },
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      // Empty input validation.
      await tester.tap(find.widgetWithText(FilledButton, '兑换'));
      await tester.pumpAndSettle();
      expect(find.text('请输入权限密钥'), findsOneWidget);
      expect(controller.tokens, isEmpty);

      // 3840 invalid token shows inline error and keeps modal open.
      controller.nextError = const CoreError.privilegeKeyInvalid(
        message: 'invalid',
      );
      await tester.enterText(find.byType(TextField), '  BAD-KEY  ');
      await tester.tap(find.widgetWithText(FilledButton, '兑换'));
      await tester.pumpAndSettle();
      expect(find.text('权限密钥无效或已被使用'), findsOneWidget);
      expect(controller.tokens, ['BAD-KEY']);

      // 2568 permission denied shows inline error.
      controller.nextError = const CoreError.privilegeKeyPermissionDenied(
        message: 'denied',
      );
      await tester.tap(find.widgetWithText(FilledButton, '兑换'));
      await tester.pumpAndSettle();
      expect(find.text('无权使用权限密钥'), findsOneWidget);

      // Success closes dialog and emits info notice.
      controller.nextError = null;
      await tester.enterText(find.byType(TextField), 'GOOD-KEY');
      await tester.tap(find.widgetWithText(FilledButton, '兑换'));
      await tester.pumpAndSettle();
      expect(await dialogFuture, isTrue);
      expect(find.byType(TextField), findsNothing);
      final notices = container.read(noticeCenterProvider);
      expect(notices.first.message, '已兑换权限密钥');
      expect(notices.first.tone, NoticeTone.info);
    },
  );
}
