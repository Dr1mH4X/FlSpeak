import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:material_ui/material_ui.dart'
    hide
        ButtonStyle,
        Checkbox,
        FilledButton,
        IconButton,
        OutlinedButton,
        Switch,
        TextButton,
        TextField;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flspeak/core/models.dart';
import 'package:flspeak/core/preferences.dart';
import 'package:flspeak/core/providers.dart';
import 'package:flspeak/features/connect/widgets/add_server_dialog.dart';
import 'package:flspeak/features/connect/widgets/connect_auth_dialog.dart';
import 'package:flspeak/features/connect/widgets/secrets_reset_dialog.dart';
import 'package:flspeak/l10n/app_localizations.dart';
import 'package:flspeak/localization.dart';
import 'package:flspeak/theme/app_theme.dart';
import 'package:flspeak/widgets/prism.dart';

final _zh = lookupAppLocalizations(const Locale('zh'));

class _AuthController extends SessionController {
  _AuthController(this._initial);

  final SessionView _initial;
  final connectCalls = <ConnectAuthOptionsView?>[];
  final addCalls = <ServerProfileOptionsView?>[];
  final updateCalls = <ServerProfileOptionsView?>[];
  int resetCalls = 0;
  final List<CoreError?> scriptedConnectErrors = [];

  @override
  SessionView build() => _initial;

  @override
  Future<bool> connect({
    required String id,
    required String nickname,
    ConnectAuthOptionsView? options,
    bool passwordPrompt = false,
  }) async {
    connectCalls.add(options);
    final nextError = scriptedConnectErrors.isEmpty
        ? null
        : scriptedConnectErrors.removeAt(0);
    if (nextError != null) {
      throw nextError;
    }
    return true;
  }

  @override
  Future<ServerProfileView> addServer({
    required String label,
    required String address,
    ServerProfileOptionsView? options,
  }) async {
    addCalls.add(options);
    return ServerProfileView(
      id: 'added-1',
      label: label,
      host: address,
      port: 9987,
      explicitPort: false,
      defaultChannel: options?.defaultChannel,
    );
  }

  @override
  Future<ServerProfileView> updateServer({
    required String id,
    required String label,
    required String address,
    ServerProfileOptionsView? options,
  }) async {
    updateCalls.add(options);
    return ServerProfileView(
      id: id,
      label: label,
      host: 'ts.example.com',
      port: 9987,
      explicitPort: false,
      defaultChannel: options?.defaultChannel,
    );
  }

  @override
  Future<bool> resetSecretStore() async {
    resetCalls++;
    state = state.copyWith(secretsLocked: false);
    return true;
  }
}

Widget _wrapApp(ProviderContainer container, Widget child) =>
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
    );

void main() {
  testWidgets(
    'sequential 1028 then 781 connect retries preserve serverPassword and saveServerPassword',
    (tester) async {
      const saved = ServerProfileView(
        id: 'saved-1',
        label: 'Guild',
        host: 'ts.example.com',
        port: 9987,
      );
      final controller = _AuthController(const SessionView(servers: [saved]))
        ..scriptedConnectErrors.addAll([
          const CoreError.serverPasswordRequired(message: '1028'),
          const CoreError.channelPasswordRequired(message: '781'),
          null,
        ]);
      final container = ProviderContainer(
        overrides: [sessionViewProvider.overrideWith(() => controller)],
      );
      addTearDown(container.dispose);

      late Future<bool> resultFuture;
      await tester.pumpWidget(
        _wrapApp(
          container,
          Consumer(
            builder: (context, ref, _) => FilledButton(
              onPressed: () {
                resultFuture = connectWithAuthPrompts(
                  context: context,
                  ref: ref,
                  profile: saved,
                  nickname: 'Alice',
                );
              },
              child: const Text('Go'),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Go'));
      await tester.pumpAndSettle();

      // Step 1: 1028 server password prompt appears with save checkbox unchecked.
      expect(find.text(_zh.serverPasswordTitle), findsWidgets);
      expect(
        find.byKey(const ValueKey('connect-auth-save-checkbox')),
        findsOneWidget,
      );
      await tester.enterText(
        find.byKey(const ValueKey('connect-auth-password-field')),
        ' srv-pass ',
      );
      await tester.tap(
        find.byKey(const ValueKey('connect-auth-save-checkbox')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('connect-auth-submit')));
      await tester.pumpAndSettle();

      // Step 2: 781 default channel password prompt appears with skip button.
      expect(find.text(_zh.serverDefaultChannelPasswordTitle), findsWidgets);
      expect(find.byKey(const ValueKey('connect-auth-skip')), findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey('connect-auth-password-field')),
        'chan-pass',
      );
      await tester.tap(find.byKey(const ValueKey('connect-auth-submit')));
      await tester.pumpAndSettle();

      expect(await resultFuture, isTrue);
      expect(controller.connectCalls, hasLength(3));
      expect(controller.connectCalls[0], isNull);
      expect(controller.connectCalls[1]?.serverPassword, ' srv-pass ');
      expect(controller.connectCalls[1]?.saveServerPassword, isTrue);
      // Third attempt MUST preserve both serverPassword and saveServerPassword.
      expect(controller.connectCalls[2]?.serverPassword, ' srv-pass ');
      expect(controller.connectCalls[2]?.saveServerPassword, isTrue);
      expect(controller.connectCalls[2]?.defaultChannelPassword, 'chan-pass');
      expect(controller.connectCalls[2]?.saveDefaultChannelPassword, isFalse);
      expect(controller.connectCalls[2]?.skipDefaultChannel, isFalse);
    },
  );

  testWidgets(
    'unsaved temporary connection hides save checkbox and supports skip default channel',
    (tester) async {
      const temporary = ServerProfileView(
        id: 'temp-1',
        label: 'Temp',
        host: 'temp.example.com',
        port: 9987,
      );
      final controller = _AuthController(const SessionView(servers: []))
        ..scriptedConnectErrors.addAll([
          const CoreError.serverPasswordRequired(message: '1028'),
          const CoreError.channelPasswordRequired(message: '781'),
          null,
        ]);
      final container = ProviderContainer(
        overrides: [sessionViewProvider.overrideWith(() => controller)],
      );
      addTearDown(container.dispose);

      late Future<bool> resultFuture;
      await tester.pumpWidget(
        _wrapApp(
          container,
          Consumer(
            builder: (context, ref, _) => FilledButton(
              onPressed: () {
                resultFuture = connectWithAuthPrompts(
                  context: context,
                  ref: ref,
                  profile: temporary,
                  nickname: 'Alice',
                );
              },
              child: const Text('Go'),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Go'));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('connect-auth-save-checkbox')),
        findsNothing,
      );
      await tester.enterText(
        find.byKey(const ValueKey('connect-auth-password-field')),
        'temp-pw',
      );
      await tester.tap(find.byKey(const ValueKey('connect-auth-submit')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('connect-auth-save-checkbox')),
        findsNothing,
      );
      await tester.tap(find.byKey(const ValueKey('connect-auth-skip')));
      await tester.pumpAndSettle();

      expect(await resultFuture, isTrue);
      expect(controller.connectCalls.last?.serverPassword, 'temp-pw');
      expect(controller.connectCalls.last?.saveServerPassword, isFalse);
      expect(controller.connectCalls.last?.skipDefaultChannel, isTrue);
    },
  );

  testWidgets(
    'secrets locked banner confirms and resets local credential store',
    (tester) async {
      final controller = _AuthController(
        const SessionView(secretsLocked: true),
      );
      final container = ProviderContainer(
        overrides: [sessionViewProvider.overrideWith(() => controller)],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(_wrapApp(container, const SecretsLockedBanner()));
      await tester.pumpAndSettle();

      expect(find.text(_zh.secretsLockedNotice), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('secrets-locked-reset')));
      await tester.pumpAndSettle();

      expect(find.text(_zh.secretsResetTitle), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('secrets-reset-confirm')));
      await tester.pumpAndSettle();

      expect(controller.resetCalls, 1);
      expect(container.read(sessionViewProvider).secretsLocked, isFalse);
    },
  );

  testWidgets(
    'edit server dialog preserves implicit port, uses current channel, and sends tristate secrets',
    (tester) async {
      const server = ServerProfileView(
        id: 'ts.example.com',
        label: 'Home',
        host: 'ts.example.com',
        port: 9987,
        explicitPort: false,
        hasServerPassword: true,
        hasDefaultChannelPassword: true,
        hasPrivilegeKey: false,
      );
      final controller = _AuthController(
        const SessionView(
          state: CoreSessionState.connected(clientId: 1, channelId: 20),
          activeServerId: 'ts.example.com',
          servers: [server],
          channels: [
            ChannelView(id: 10, parentId: 0, name: 'Voice', description: ''),
            ChannelView(id: 20, parentId: 10, name: 'Squad/1', description: ''),
          ],
        ),
      );
      final container = ProviderContainer(
        overrides: [
          sessionViewProvider.overrideWith(() => controller),
          preferencesStoreProvider.overrideWithValue(
            PreferencesStore.inMemory(),
          ),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        _wrapApp(
          container,
          Builder(
            builder: (context) => FilledButton(
              onPressed: () => showAddServerDialog(context, server: server),
              child: const Text('Edit'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Edit'));
      await tester.pumpAndSettle();

      // Implicit default port prefills bare host without :9987.
      expect(
        tester
            .widget<TextField>(
              find.byKey(const ValueKey('server-address-field')),
            )
            .controller!
            .text,
        'ts.example.com',
      );

      // Connection options auto-expanded because secrets exist.
      // Click "Use current channel" to populate escaped path.
      final useCurrent = find.byKey(
        const ValueKey('server-use-current-channel'),
      );
      await tester.ensureVisible(useCurrent);
      await tester.pumpAndSettle();
      await tester.tap(useCurrent);
      await tester.pumpAndSettle();

      // Clear server password, leave default channel password unchanged, and omit one-time privilege key in edit mode.
      final clearServerPassword = find.byKey(
        const ValueKey('server-password-clear'),
      );
      await tester.ensureVisible(clearServerPassword);
      await tester.pumpAndSettle();
      await tester.tap(clearServerPassword);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('server-privilege-key-section')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('server-privilege-key-field')),
        findsNothing,
      );

      await tester.tap(find.byKey(const ValueKey('server-dialog-submit')));
      await tester.pumpAndSettle();

      expect(controller.updateCalls, hasLength(1));
      final opts = controller.updateCalls.single!;
      expect(opts.defaultChannel, r'Voice/Squad\/1');
      expect(opts.serverPassword, const SecretUpdateView.clear());
      expect(opts.defaultChannelPassword, const SecretUpdateView.unchanged());
      expect(opts.privilegeKey, const SecretUpdateView.unchanged());
    },
  );

  testWidgets(
    'add server dialog exposes privilege key under connection options and trims it on submit',
    (tester) async {
      final controller = _AuthController(const SessionView());
      final container = ProviderContainer(
        overrides: [
          sessionViewProvider.overrideWith(() => controller),
          preferencesStoreProvider.overrideWithValue(
            PreferencesStore.inMemory(),
          ),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        _wrapApp(
          container,
          Builder(
            builder: (context) => FilledButton(
              onPressed: () => showAddServerDialog(context),
              child: const Text('Add'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Add'));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('server-address-field')),
        'ts.example.com',
      );
      await tester.tap(
        find.byKey(const ValueKey('server-connection-options-toggle')),
      );
      await tester.pumpAndSettle();

      final privilegeKeyField = find.byKey(
        const ValueKey('server-privilege-key-field'),
      );
      await tester.ensureVisible(privilegeKeyField);
      await tester.pumpAndSettle();
      await tester.enterText(privilegeKeyField, '  KEY-123  ');
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('server-dialog-submit')));
      await tester.pumpAndSettle();

      expect(controller.addCalls, hasLength(1));
      expect(
        controller.addCalls.single!.privilegeKey,
        const SecretUpdateView.set_(value: 'KEY-123'),
      );
    },
  );
}
