import 'package:flspeak/core/models.dart';
import 'package:flspeak/core/preferences.dart';
import 'package:flspeak/core/providers.dart';
import 'package:flspeak/features/connect/widgets/connect_greeting.dart';
import 'package:flspeak/l10n/app_localizations.dart';
import 'package:flspeak/localization.dart';
import 'package:flspeak/theme/app_theme.dart';
import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _EmptySessionController extends SessionController {
  _EmptySessionController([this.initial = const SessionView()]);

  final SessionView initial;

  @override
  SessionView build() => initial;
}

Widget _app({
  required DateTime Function() clock,
  SessionPreferences preferences = const SessionPreferences(nickname: 'Alice'),
  SessionView session = const SessionView(),
  Locale locale = const Locale('zh'),
  ConnectPrompt prompt = ConnectPrompt.whereToChat,
}) {
  return ProviderScope(
    key: ValueKey(
      '${clock().toIso8601String()}-${locale.languageCode}-${prompt.name}-${session.activeIdentityId}',
    ),
    overrides: [
      sessionViewProvider.overrideWith(() => _EmptySessionController(session)),
      preferencesStoreProvider.overrideWithValue(
        PreferencesStore.inMemory(preferences: preferences),
      ),
      clockProvider.overrideWithValue(clock),
      connectPromptProvider.overrideWithValue(prompt),
    ],
    child: MaterialApp(
      theme: buildAppTheme(Brightness.light),
      locale: locale,
      localizationsDelegates: appLocalizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: const Scaffold(
        body: Padding(padding: EdgeInsets.all(20), child: ConnectGreeting()),
      ),
    ),
  );
}

void main() {
  final zh = lookupAppLocalizations(const Locale('zh'));
  final en = lookupAppLocalizations(const Locale('en'));

  testWidgets('greeting follows the local day period', (tester) async {
    final cases = <(DateTime, String Function(String))>[
      (DateTime(2026, 5, 1, 5), zh.connectGreetingMorning),
      (DateTime(2026, 5, 1, 11, 59), zh.connectGreetingMorning),
      (DateTime(2026, 5, 1, 12), zh.connectGreetingAfternoon),
      (DateTime(2026, 5, 1, 17, 59), zh.connectGreetingAfternoon),
      (DateTime(2026, 5, 1, 18), zh.connectGreetingEvening),
      (DateTime(2026, 5, 1, 23, 59), zh.connectGreetingEvening),
      (DateTime(2026, 5, 1, 0), zh.connectGreetingLateNight),
      (DateTime(2026, 5, 1, 4, 59), zh.connectGreetingLateNight),
    ];

    for (final (time, format) in cases) {
      await tester.pumpWidget(_app(clock: () => time));
      await tester.pumpAndSettle();

      final expected = format('Alice');
      expect(find.text(expected), findsOneWidget, reason: '$time');
      expect(expected, contains('Alice'));
    }
  });

  testWidgets('greeting refreshes when the day period changes', (tester) async {
    var now = DateTime(2026, 5, 1, 11, 59, 30);
    await tester.pumpWidget(_app(clock: () => now));
    await tester.pumpAndSettle();

    expect(find.text(zh.connectGreetingMorning('Alice')), findsOneWidget);

    now = DateTime(2026, 5, 1, 12, 0, 30);
    await tester.pump(const Duration(minutes: 1));
    await tester.pumpAndSettle();

    expect(find.text(zh.connectGreetingAfternoon('Alice')), findsOneWidget);
  });

  testWidgets('greeting omits placeholder nicknames', (tester) async {
    await tester.pumpWidget(
      _app(
        clock: () => DateTime(2026, 5, 1, 9),
        preferences: const SessionPreferences(
          nickname: SessionPreferences.fallbackNickname,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text(zh.connectGreetingHello), findsOneWidget);
    expect(
      find.textContaining(SessionPreferences.fallbackNickname),
      findsNothing,
    );
  });

  testWidgets('greeting welcomes back a nameless returning user', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        clock: () => DateTime(2026, 5, 1, 9),
        preferences: SessionPreferences(
          nickname: SessionPreferences.fallbackNickname,
          lastConnected: {'server-1': DateTime(2026, 4, 30)},
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text(zh.connectGreetingWelcomeBack), findsOneWidget);
  });

  testWidgets('prompt keeps the provider choice', (tester) async {
    final cases = <(ConnectPrompt, String)>[
      (ConnectPrompt.whereToChat, zh.connectPromptWhere),
      (ConnectPrompt.whatToDo, zh.connectPromptDoing),
      (ConnectPrompt.hopIn, zh.connectPromptHopIn),
    ];

    for (final (prompt, expected) in cases) {
      await tester.pumpWidget(
        _app(clock: () => DateTime(2026, 5, 1, 9), prompt: prompt),
      );
      await tester.pumpAndSettle();

      expect(find.text(expected), findsOneWidget);
    }
  });

  testWidgets('greeting and prompt localize to English', (tester) async {
    await tester.pumpWidget(
      _app(
        clock: () => DateTime(2026, 5, 1, 20),
        locale: const Locale('en'),
        prompt: ConnectPrompt.hopIn,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text(en.connectGreetingEvening('Alice')), findsOneWidget);
    expect(find.text(en.connectPromptHopIn), findsOneWidget);
  });

  testWidgets('greeting name stays on one line with ellipsis', (tester) async {
    await tester.pumpWidget(
      _app(
        clock: () => DateTime(2026, 5, 1, 9),
        preferences: const SessionPreferences(
          nickname: 'A very long identity name',
        ),
      ),
    );
    await tester.pumpAndSettle();

    final greeting = tester.widget<Text>(
      find.text(zh.connectGreetingMorning('A very long identity name')),
    );
    expect(greeting.maxLines, 1);
    expect(greeting.overflow, TextOverflow.ellipsis);
  });

  testWidgets('greeting prefers active identity nickname over preferences', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        clock: () => DateTime(2026, 5, 1, 9),
        preferences: const SessionPreferences(nickname: 'StalePref'),
        session: const SessionView(
          activeIdentityId: 'work',
          identities: <IdentityView>[
            IdentityView(
              id: 'work',
              nickname: 'WorkAlias',
              sha1Uid: 'sha1-work',
              sha256Uid: 'sha256-work',
              securityLevel: 12,
              createdAt: 1000,
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text(zh.connectGreetingMorning('WorkAlias')), findsOneWidget);
    expect(find.textContaining('StalePref'), findsNothing);
  });
}
