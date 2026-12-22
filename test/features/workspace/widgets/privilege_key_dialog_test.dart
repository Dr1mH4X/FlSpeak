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

final _zh = lookupAppLocalizations(const Locale('zh'));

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
                  child: const Text(
                    'Open',
                    key: ValueKey('open-privilege-dialog'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(const ValueKey('open-privilege-dialog')));
      await tester.pumpAndSettle();

      // Empty input validation.
      await tester.tap(find.byKey(const ValueKey('privilege-key-submit')));
      await tester.pumpAndSettle();
      expect(find.text(_zh.privilegeKeyRequired), findsOneWidget);
      expect(controller.tokens, isEmpty);

      // 3840 invalid token shows inline error and keeps modal open.
      controller.nextError = const CoreError.privilegeKeyInvalid(
        message: 'invalid',
      );
      await tester.enterText(
        find.byKey(const ValueKey('privilege-key-field')),
        '  BAD-KEY  ',
      );
      await tester.tap(find.byKey(const ValueKey('privilege-key-submit')));
      await tester.pumpAndSettle();
      expect(find.text(_zh.privilegeKeyInvalid), findsOneWidget);
      expect(controller.tokens, ['BAD-KEY']);

      // 2568 permission denied shows inline error.
      controller.nextError = const CoreError.privilegeKeyPermissionDenied(
        message: 'denied',
      );
      await tester.tap(find.byKey(const ValueKey('privilege-key-submit')));
      await tester.pumpAndSettle();
      expect(find.text(_zh.privilegeKeyPermissionDenied), findsOneWidget);

      // Success closes dialog and emits info notice.
      controller.nextError = null;
      await tester.enterText(
        find.byKey(const ValueKey('privilege-key-field')),
        'GOOD-KEY',
      );
      await tester.tap(find.byKey(const ValueKey('privilege-key-submit')));
      await tester.pumpAndSettle();
      expect(await dialogFuture, isTrue);
      expect(find.byKey(const ValueKey('privilege-key-field')), findsNothing);
      final notices = container.read(noticeCenterProvider);
      expect(notices.first.message, _zh.privilegeKeySuccess);
      expect(notices.first.tone, NoticeTone.info);
    },
  );
}
