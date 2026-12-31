import 'package:flspeak/core/models.dart';
import 'package:flspeak/core/notices.dart';
import 'package:flspeak/core/providers.dart';
import 'package:flspeak/core/web_panel.dart';
import 'package:flspeak/features/workspace/widgets/web_panel_dialog.dart';
import 'package:flspeak/l10n/app_localizations.dart';
import 'package:flspeak/localization.dart';
import 'package:flspeak/theme/app_theme.dart';
import 'package:flspeak/widgets/prism.dart';
import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart'
    hide AlertDialog, ButtonStyle, SelectableText, TextButton;

final _zh = lookupAppLocalizations(const Locale('zh'));

class _WebPanelController extends SessionController {
  _WebPanelController(this._initial, {this.onFetch});

  final SessionView _initial;
  final void Function(_WebPanelController controller, int clid, String uid)?
  onFetch;
  final fetchCalls = <({int clid, String uid})>[];

  @override
  SessionView build() => _initial;

  void setClients(List<ClientView> clients) {
    state = state.copyWith(clients: clients);
  }

  @override
  Future<void> fetchWebPanel(int targetClid, String targetUid) async {
    fetchCalls.add((clid: targetClid, uid: targetUid));
    onFetch?.call(this, targetClid, targetUid);
  }
}

Future<ProviderContainer> _mountTrigger(
  WidgetTester tester, {
  required SessionController Function() controllerBuilder,
  required ClientView target,
  required Future<bool> Function(String url) opener,
  Size viewport = const Size(1280, 800),
  Duration fetchTimeout = const Duration(seconds: 5),
}) async {
  tester.view.physicalSize = viewport;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });

  final container = ProviderContainer(
    overrides: [
      sessionViewProvider.overrideWith(controllerBuilder),
      webPanelUrlOpenerProvider.overrideWithValue(opener),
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
        builder: (context, child) =>
            PrismRootScope(brightness: Brightness.light, child: child!),
        home: Scaffold(
          body: Consumer(
            builder: (context, ref, _) => Center(
              child: TextButton(
                key: const ValueKey('trigger-panel'),
                onPressed: () => openMemberWebPanel(
                  context,
                  ref,
                  target,
                  timeout: fetchTimeout,
                ),
                child: const Text('Trigger'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  return container;
}

void main() {
  testWidgets(
    'confirm dialog shows bot name, panel title, click-to-copy URL, and two side-by-side buttons',
    (tester) async {
      String? copiedText;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copiedText =
              (call.arguments as Map<dynamic, dynamic>)['text'] as String?;
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );

      const bot = ClientView(
        id: 10,
        nickname: 'MusicBot',
        uid: 'bot-uid',
        channelId: 1,
        clientType: ClientType.bot,
        capabilities: [kWebPanelCapability],
        webPanel: WebPanelView(
          url: 'https://panel.example.com/music?room=1',
          title: 'TSBot Music',
        ),
      );
      final openedUrls = <String>[];
      final container = await _mountTrigger(
        tester,
        controllerBuilder: () => _WebPanelController(
          const SessionView(
            state: CoreSessionState.connected(clientId: 1, channelId: 1),
            clients: [bot],
          ),
        ),
        target: bot,
        opener: (url) async {
          openedUrls.add(url);
          return true;
        },
      );

      await tester.tap(find.byKey(const ValueKey('trigger-panel')));
      await tester.pumpAndSettle();

      expect(find.text(_zh.webPanelConfirmTitle), findsOneWidget);
      expect(find.text('MusicBot · TSBot Music'), findsOneWidget);
      expect(
        find.text('https://panel.example.com/music?room=1'),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('web-panel-copy')), findsNothing);

      final cancelRect = tester.getRect(
        find.byKey(const ValueKey('web-panel-cancel')),
      );
      final openRect = tester.getRect(
        find.byKey(const ValueKey('web-panel-open')),
      );
      expect(cancelRect.left, lessThan(openRect.left));
      expect(cancelRect.center.dy, closeTo(openRect.center.dy, 0.5));
      expect(cancelRect.width, closeTo(openRect.width, 0.5));
      expect(cancelRect.height, closeTo(openRect.height, 0.5));

      // Tapping the URL box copies the link and emits notice without closing the dialog.
      await tester.tap(find.byKey(const ValueKey('web-panel-url')));
      await tester.pumpAndSettle();
      expect(copiedText, 'https://panel.example.com/music?room=1');
      expect(find.text(_zh.webPanelConfirmTitle), findsOneWidget);
      expect(
        container.read(noticeCenterProvider).single.message,
        _zh.aboutCopySuccess,
      );

      // Confirm opens URL via opener.
      await tester.tap(find.byKey(const ValueKey('web-panel-open')));
      await tester.pumpAndSettle();
      expect(openedUrls, ['https://panel.example.com/music?room=1']);
      expect(find.text(_zh.webPanelConfirmTitle), findsNothing);
    },
  );

  testWidgets(
    'compact confirm dialog keeps two side-by-side buttons and cancel aborts launch',
    (tester) async {
      const bot = ClientView(
        id: 10,
        nickname: 'MusicBot',
        uid: 'bot-uid',
        channelId: 1,
        clientType: ClientType.bot,
        capabilities: [kWebPanelCapability],
        webPanel: WebPanelView(url: 'https://panel.example.com/music'),
      );
      final openedUrls = <String>[];
      await _mountTrigger(
        tester,
        viewport: const Size(390, 844),
        controllerBuilder: () => _WebPanelController(
          const SessionView(
            state: CoreSessionState.connected(clientId: 1, channelId: 1),
            clients: [bot],
          ),
        ),
        target: bot,
        opener: (url) async {
          openedUrls.add(url);
          return true;
        },
      );

      await tester.tap(find.byKey(const ValueKey('trigger-panel')));
      await tester.pumpAndSettle();

      final cancelRect = tester.getRect(
        find.byKey(const ValueKey('web-panel-cancel')),
      );
      final openRect = tester.getRect(
        find.byKey(const ValueKey('web-panel-open')),
      );
      expect(cancelRect.left, lessThan(openRect.left));
      expect(cancelRect.center.dy, closeTo(openRect.center.dy, 0.5));
      expect(cancelRect.width, closeTo(openRect.width, 0.5));

      await tester.tap(find.byKey(const ValueKey('web-panel-cancel')));
      await tester.pumpAndSettle();
      expect(openedUrls, isEmpty);
      expect(find.text(_zh.webPanelConfirmTitle), findsNothing);
    },
  );

  testWidgets(
    'openMemberWebPanel fetches on demand when panel is not yet cached and opens dialog on arrival',
    (tester) async {
      const botBefore = ClientView(
        id: 10,
        nickname: 'MusicBot',
        uid: 'bot-uid',
        channelId: 1,
        clientType: ClientType.bot,
        capabilities: [kWebPanelCapability],
      );
      const botAfter = ClientView(
        id: 10,
        nickname: 'MusicBot',
        uid: 'bot-uid',
        channelId: 1,
        clientType: ClientType.bot,
        capabilities: [kWebPanelCapability],
        webPanel: WebPanelView(
          url: 'https://panel.example.com/live',
          title: 'Live Console',
        ),
      );
      late _WebPanelController controller;
      final openedUrls = <String>[];
      await _mountTrigger(
        tester,
        controllerBuilder: () {
          controller = _WebPanelController(
            const SessionView(
              state: CoreSessionState.connected(clientId: 1, channelId: 1),
              clients: [botBefore],
            ),
            onFetch: (ctrl, _, _) {
              ctrl.setClients(const [botAfter]);
            },
          );
          return controller;
        },
        target: botBefore,
        opener: (url) async {
          openedUrls.add(url);
          return true;
        },
      );

      await tester.tap(find.byKey(const ValueKey('trigger-panel')));
      await tester.pumpAndSettle();

      expect(controller.fetchCalls, [(clid: 10, uid: 'bot-uid')]);
      expect(find.text('https://panel.example.com/live'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('web-panel-open')));
      await tester.pumpAndSettle();
      expect(openedUrls, ['https://panel.example.com/live']);
    },
  );

  testWidgets(
    'openMemberWebPanel shows notices on fetch timeout and launch failure',
    (tester) async {
      const botPending = ClientView(
        id: 10,
        nickname: 'SilentBot',
        uid: 'silent-uid',
        channelId: 1,
        clientType: ClientType.bot,
        capabilities: [kWebPanelCapability],
      );
      final container = await _mountTrigger(
        tester,
        fetchTimeout: const Duration(milliseconds: 50),
        controllerBuilder: () => _WebPanelController(
          const SessionView(
            state: CoreSessionState.connected(clientId: 1, channelId: 1),
            clients: [botPending],
          ),
        ),
        target: botPending,
        opener: (_) async => false,
      );

      await tester.tap(find.byKey(const ValueKey('trigger-panel')));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpAndSettle();
      expect(
        container.read(noticeCenterProvider).last.message,
        _zh.webPanelUnavailable,
      );

      const botFailOpen = ClientView(
        id: 11,
        nickname: 'FailOpenBot',
        uid: 'fail-uid',
        channelId: 1,
        clientType: ClientType.bot,
        capabilities: [kWebPanelCapability],
        webPanel: WebPanelView(url: 'https://panel.example.com/fail'),
      );
      final container2 = await _mountTrigger(
        tester,
        controllerBuilder: () => _WebPanelController(
          const SessionView(
            state: CoreSessionState.connected(clientId: 1, channelId: 1),
            clients: [botFailOpen],
          ),
        ),
        target: botFailOpen,
        opener: (_) async => false,
      );
      await tester.tap(find.byKey(const ValueKey('trigger-panel')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('web-panel-open')));
      await tester.pumpAndSettle();
      expect(
        container2.read(noticeCenterProvider).last.message,
        _zh.webPanelOpenFailed,
      );
    },
  );
}
