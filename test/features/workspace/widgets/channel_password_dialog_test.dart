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
import 'package:flspeak/core/providers.dart';
import 'package:flspeak/l10n/app_localizations.dart';
import 'package:flspeak/localization.dart';
import 'package:flspeak/features/workspace/workspace_state.dart';
import 'package:flspeak/features/workspace/widgets/channel_pane.dart';
import 'package:flspeak/theme/app_theme.dart';
import 'package:flspeak/widgets/prism.dart';

final _zh = lookupAppLocalizations(const Locale('zh'));

class _Controller extends SessionController {
  bool bypass = false;
  final passwords = <String?>[];
  @override
  SessionView build() => const SessionView(
    state: CoreSessionState.connected(clientId: 1, channelId: 1),
    activeServerId: 'server',
    channels: [
      ChannelView(id: 1, parentId: 0, name: 'Home', description: ''),
      ChannelView(
        id: 2,
        parentId: 0,
        name: 'Locked',
        description: '',
        passwordProtected: true,
      ),
    ],
  );
  @override
  Future<bool> joinChannel(int channelId, {String? password}) async {
    passwords.add(password);
    if (!bypass && password != 'secret') {
      throw const CoreError.channelPasswordRequired(
        message: 'password required',
      );
    }
    state = state.copyWith(
      state: CoreSessionState.connected(clientId: 1, channelId: channelId),
    );
    return true;
  }
}

Future<ProviderContainer> _mount(
  WidgetTester tester,
  _Controller controller,
) async {
  final container = ProviderContainer(
    overrides: [sessionViewProvider.overrideWith(() => controller)],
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
        builder: (context, child) =>
            PrismRootScope(brightness: Brightness.light, child: child!),
        home: const Scaffold(body: ChannelPanel()),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text('Locked'));
  await tester.pump(const Duration(milliseconds: 80));
  await tester.tap(find.text('Locked'));
  await tester.pumpAndSettle();
  return container;
}

void main() {
  testWidgets(
    'password prompt appears only after server refusal and supports correction',
    (tester) async {
      final controller = _Controller();
      final container = await _mount(tester, controller);
      expect(find.text(_zh.channelPasswordTitle), findsOneWidget);
      final passwordField = find.byKey(
        const ValueKey('channel-password-field'),
      );
      await tester.enterText(passwordField, 'wrong');
      await tester.tap(find.byKey(const ValueKey('channel-password-submit')));
      await tester.pumpAndSettle();
      expect(find.text(_zh.channelPasswordWrong), findsOneWidget);
      expect(tester.widget<TextField>(passwordField).controller!.text, 'wrong');
      await tester.enterText(passwordField, 'secret');
      await tester.tap(find.byKey(const ValueKey('channel-password-submit')));
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsNothing);
      expect(controller.passwords, [null, 'wrong', 'secret']);
      expect(container.read(activeChannelIdProvider), 2);
    },
  );
  testWidgets('authorized password bypass does not open the prompt', (
    tester,
  ) async {
    final controller = _Controller()..bypass = true;
    final container = await _mount(tester, controller);
    expect(controller.passwords, [null]);
    expect(find.text(_zh.channelPasswordTitle), findsNothing);
    expect(container.read(activeChannelIdProvider), 2);
  });
  testWidgets('cancelling password entry restores previous channel selection', (
    tester,
  ) async {
    final container = await _mount(tester, _Controller());
    await tester.tap(find.byKey(const ValueKey('channel-password-cancel')));
    await tester.pumpAndSettle();
    expect(container.read(activeChannelIdProvider), 1);
  });
}
