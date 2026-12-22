import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flspeak/core/models.dart';
import 'package:flspeak/core/providers.dart';
import 'package:flspeak/l10n/app_localizations.dart';
import 'package:flspeak/localization.dart';
import 'package:flspeak/router.dart';
import 'package:flspeak/theme/app_theme.dart';
import 'package:flspeak/features/workspace/workspace_page.dart';
import 'package:flspeak/features/workspace/workspace_shell.dart';
import 'package:flspeak/features/workspace/workspace_state.dart';
import 'package:flspeak/features/workspace/widgets/channel_details_pane.dart';
import 'package:flspeak/features/workspace/widgets/media_grid.dart';
import 'package:flspeak/widgets/glyph_segmented_control.dart';
import 'package:flspeak/widgets/prism.dart';

final _zh = lookupAppLocalizations(const Locale('zh'));

class _FakeCore extends Fake implements CoreSession {
  _FakeCore({this.descriptionResult, this.throwError = false});

  final String? descriptionResult;
  final bool throwError;
  int callCount = 0;

  @override
  Future<String> channelDescription({required int channelId}) async {
    callCount++;
    if (throwError) {
      throw const CoreError.internal(message: 'Failed to fetch description');
    }
    return descriptionResult ?? '';
  }
}

class _Controller extends SessionController {
  _Controller({this.chatScope = ChatScope.server});

  final ChatScope chatScope;

  @override
  SessionView build() => SessionView(
    state: const CoreSessionState.connected(clientId: 1, channelId: 7),
    chatScope: chatScope,
    channels: const [
      ChannelView(
        id: 7,
        parentId: 0,
        name: 'General Discussion',
        description: '',
      ),
      ChannelView(id: 8, parentId: 0, name: 'Gaming Channel', description: ''),
    ],
    activeServerId: 'server-1',
  );
}

void main() {
  const testChannel = ChannelView(
    id: 7,
    parentId: 0,
    name: 'General Discussion',
    description: '',
  );

  testWidgets('displays channel description fetched from core', (tester) async {
    final core = _FakeCore(descriptionResult: 'Welcome to TeamSpeak channel!');
    final container = ProviderContainer(
      overrides: [
        coreSessionProvider.overrideWithValue(core),
        sessionViewProvider.overrideWith(_Controller.new),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          locale: Locale('zh'),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(body: ChannelDetailsPane(channel: testChannel)),
        ),
      ),
    );

    // Initial loading
    expect(find.byType(ActivityIndicator), findsOneWidget);

    await tester.pumpAndSettle();

    expect(find.text('General Discussion'), findsOneWidget);
    expect(find.text('Welcome to TeamSpeak channel!'), findsOneWidget);
    expect(core.callCount, 1);
  });

  testWidgets('displays empty state when channel description is blank', (
    tester,
  ) async {
    final core = _FakeCore(descriptionResult: '   ');
    final container = ProviderContainer(
      overrides: [
        coreSessionProvider.overrideWithValue(core),
        sessionViewProvider.overrideWith(_Controller.new),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          locale: Locale('zh'),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(body: ChannelDetailsPane(channel: testChannel)),
        ),
      ),
    );

    await tester.pumpAndSettle();

    expect(find.text(_zh.channelDescriptionEmpty), findsOneWidget);
  });

  testWidgets('displays error and allows retry when fetch fails', (
    tester,
  ) async {
    final core = _FakeCore(throwError: true);
    final container = ProviderContainer(
      overrides: [
        coreSessionProvider.overrideWithValue(core),
        sessionViewProvider.overrideWith(_Controller.new),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          locale: Locale('zh'),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(body: ChannelDetailsPane(channel: testChannel)),
        ),
      ),
    );

    await tester.pumpAndSettle();

    expect(find.text(_zh.channelDescriptionFailed), findsOneWidget);
    expect(
      find.byKey(const ValueKey('channel-description-retry')),
      findsOneWidget,
    );

    // Tap retry
    await tester.tap(find.byKey(const ValueKey('channel-description-retry')));
    await tester.pump();
    expect(core.callCount, 2);
  });

  testWidgets(
    'switching to details tab displays channel details in workspace without dialog',
    (tester) async {
      final core = _FakeCore(descriptionResult: 'Channel topic & details');
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          sessionViewProvider.overrideWith(
            () => _Controller(chatScope: ChatScope.channel),
          ),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            locale: Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(body: WorkspacePage()),
          ),
        ),
      );

      await tester.pumpAndSettle();

      // Find details segment in the header
      final detailsTab = find.descendant(
        of: find.byWidgetPredicate((widget) => widget is GlyphSegmentedControl),
        matching: find.bySemanticsLabel(_zh.chatTabDetails),
      );
      expect(detailsTab, findsOneWidget);

      // Switch to details tab
      await tester.tap(detailsTab);
      await tester.pumpAndSettle();

      // Verify that ChannelDetailsPane is shown in the workspace without any modal sheet
      expect(find.byType(ChannelDetailsPane), findsOneWidget);
      expect(
        find.byWidgetPredicate(
          (w) => w is Surface && w.shape == formSheetShape,
        ),
        findsNothing,
      );
      expect(find.text('Channel topic & details'), findsOneWidget);

      // Verify that the pane starts from the top and is not vertically centered
      final channelTitleOffset = tester.getTopLeft(
        find.descendant(
          of: find.byType(ChannelDetailsPane),
          matching: find.text('General Discussion'),
        ),
      );
      // Header is 64px, padding is 24px, inner padding is 16px -> dy is around 104px (not vertically centered at ~250px)
      expect(channelTitleOffset.dy, lessThan(150));
    },
  );

  testWidgets(
    'switching channel preserves active tab without resetting to chat',
    (tester) async {
      final core = _FakeCore(descriptionResult: 'Gaming Channel Details');
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          sessionViewProvider.overrideWith(
            () => _Controller(chatScope: ChatScope.channel),
          ),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            locale: Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(body: WorkspacePage()),
          ),
        ),
      );

      await tester.pumpAndSettle();

      // Switch to media segment
      final mediaTab = find.descendant(
        of: find.byWidgetPredicate((widget) => widget is GlyphSegmentedControl),
        matching: find.bySemanticsLabel(_zh.chatTabMedia),
      );
      expect(mediaTab, findsOneWidget);
      await tester.tap(mediaTab);
      await tester.pumpAndSettle();

      expect(find.byType(MediaGrid), findsOneWidget);

      // Select another channel (previewing channel 8)
      container
          .read(selectedChannelProvider.notifier)
          .select(8, serverId: 'server-1');
      await tester.pumpAndSettle();

      // Tab should still be media, not reset to chat
      expect(find.byType(MediaGrid), findsOneWidget);
      expect(find.text('Gaming Channel'), findsOneWidget);
    },
  );

  testWidgets(
    'light mode WorkspaceShell uses page surface distinct from ChannelDetailsPane SurfaceCard',
    (tester) async {
      final core = _FakeCore(descriptionResult: 'Visible channel details');
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          sessionViewProvider.overrideWith(_Controller.new),
          sessionAccessProvider.overrideWith((ref) async => const AccessView()),
        ],
      );
      addTearDown(container.dispose);

      final theme = buildAppTheme(Brightness.light);
      final expectedPageColor = surfaceColorFor(
        SurfaceLevel.page,
        theme.colorScheme,
      );
      final expectedCardColor = surfaceColorFor(
        SurfaceLevel.card,
        theme.colorScheme,
      );
      expect(expectedCardColor, isNot(expectedPageColor));

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: theme,
            locale: const Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) =>
                PrismRootScope(brightness: Brightness.light, child: child!),
            home: const WorkspaceShell(
              location: AppRoutes.workspace,
              child: ChannelDetailsPane(channel: testChannel),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final shellScaffold = tester.widget<Scaffold>(
        find
            .descendant(
              of: find.byType(WorkspaceShell),
              matching: find.byType(Scaffold),
            )
            .first,
      );
      expect(shellScaffold.backgroundColor, expectedPageColor);

      final cardBoxes = tester.widgetList<DecoratedBox>(
        find.descendant(
          of: find.descendant(
            of: find.byType(ChannelDetailsPane),
            matching: find.byType(SurfaceCard),
          ),
          matching: find.byType(DecoratedBox),
        ),
      );
      expect(cardBoxes, isNotEmpty);
      for (final box in cardBoxes) {
        final decoration = box.decoration as ShapeDecoration;
        expect(decoration.color, expectedCardColor);
        expect(decoration.color, isNot(shellScaffold.backgroundColor));
      }
    },
  );
}
