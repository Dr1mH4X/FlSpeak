import 'package:flspeak/core/web_panel.dart';
import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter_test/flutter_test.dart';
import 'package:url_launcher/url_launcher.dart';

void main() {
  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
  });

  test('parseWebPanelUri accepts http and https and rejects unsafe urls', () {
    expect(
      parseWebPanelUri('https://panel.example.com/music?tab=1')?.toString(),
      'https://panel.example.com/music?tab=1',
    );
    expect(
      parseWebPanelUri('  http://192.168.1.10:8080/  ')?.toString(),
      'http://192.168.1.10:8080/',
    );
    expect(parseWebPanelUri(''), isNull);
    expect(parseWebPanelUri('javascript:alert(1)'), isNull);
    expect(parseWebPanelUri('file:///etc/passwd'), isNull);
    expect(parseWebPanelUri('https://user:pass@panel.example.com'), isNull);
    expect(parseWebPanelUri('https://panel.example.com/a b'), isNull);
    expect(parseWebPanelUri('https://panel.example.com/a\nb'), isNull);
    expect(parseWebPanelUri('https://'), isNull);
  });

  test(
    'clientSupportsWebPanel checks cached webPanel and ui:web_panel capability',
    () {
      const plain = ClientView(
        id: 1,
        nickname: 'Peer',
        uid: 'u1',
        channelId: 1,
      );
      const capOnly = ClientView(
        id: 2,
        nickname: 'BotA',
        uid: 'u2',
        channelId: 1,
        capabilities: [kWebPanelCapability],
      );
      const cached = ClientView(
        id: 3,
        nickname: 'BotB',
        uid: 'u3',
        channelId: 1,
        webPanel: WebPanelView(url: 'https://panel.example.com'),
      );

      expect(clientSupportsWebPanel(plain), isFalse);
      expect(clientSupportsWebPanel(capOnly), isTrue);
      expect(clientSupportsWebPanel(cached), isTrue);
    },
  );

  test(
    'openWebPanelUrl uses Chrome Custom Tabs on Android when supported',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final modes = <LaunchMode>[];
      var showTitleSeen = false;

      final opened = await openWebPanelUrl(
        'https://panel.example.com/bot',
        supportsMode: (mode) async => mode == LaunchMode.inAppBrowserView,
        launcher:
            (
              uri, {
              LaunchMode mode = LaunchMode.platformDefault,
              BrowserConfiguration browserConfiguration =
                  const BrowserConfiguration(),
            }) async {
              modes.add(mode);
              showTitleSeen = browserConfiguration.showTitle;
              return true;
            },
      );

      expect(opened, isTrue);
      expect(modes, [LaunchMode.inAppBrowserView]);
      expect(showTitleSeen, isTrue);
    },
  );

  test('openWebPanelUrl falls back explicitly to external browser on Android without Custom Tabs', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final modes = <LaunchMode>[];

    final opened = await openWebPanelUrl(
      'https://panel.example.com/bot',
      supportsMode: (_) async => false,
      launcher:
          (
            uri, {
            LaunchMode mode = LaunchMode.platformDefault,
            BrowserConfiguration browserConfiguration =
                const BrowserConfiguration(),
          }) async {
            modes.add(mode);
            return true;
          },
    );

    expect(opened, isTrue);
    expect(modes, [LaunchMode.externalApplication]);
  });

  test('openWebPanelUrl falls back to external browser when Android Custom Tabs throws', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final modes = <LaunchMode>[];

    final opened = await openWebPanelUrl(
      'https://panel.example.com/bot',
      supportsMode: (_) async => true,
      launcher:
          (
            uri, {
            LaunchMode mode = LaunchMode.platformDefault,
            BrowserConfiguration browserConfiguration =
                const BrowserConfiguration(),
          }) async {
            modes.add(mode);
            if (mode == LaunchMode.inAppBrowserView) {
              throw Exception('custom tabs unavailable');
            }
            return true;
          },
    );

    expect(opened, isTrue);
    expect(modes, [
      LaunchMode.inAppBrowserView,
      LaunchMode.externalApplication,
    ]);
  });

  test(
    'openWebPanelUrl opens system default browser directly on desktop',
    () async {
      for (final platform in [
        TargetPlatform.macOS,
        TargetPlatform.windows,
        TargetPlatform.linux,
      ]) {
        debugDefaultTargetPlatformOverride = platform;
        var checkedCustomTabs = false;
        final modes = <LaunchMode>[];

        final opened = await openWebPanelUrl(
          'https://panel.example.com/bot',
          supportsMode: (_) async {
            checkedCustomTabs = true;
            return true;
          },
          launcher:
              (
                uri, {
                LaunchMode mode = LaunchMode.platformDefault,
                BrowserConfiguration browserConfiguration =
                    const BrowserConfiguration(),
              }) async {
                modes.add(mode);
                return true;
              },
        );

        expect(opened, isTrue);
        expect(checkedCustomTabs, isFalse);
        expect(modes, [LaunchMode.externalApplication]);
      }
    },
  );

  test(
    'openWebPanelUrl rejects unsafe URL without invoking launcher',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      var called = false;
      final opened = await openWebPanelUrl(
        'javascript:alert(1)',
        launcher:
            (
              uri, {
              LaunchMode mode = LaunchMode.platformDefault,
              BrowserConfiguration browserConfiguration =
                  const BrowserConfiguration(),
            }) async {
              called = true;
              return true;
            },
      );
      expect(opened, isFalse);
      expect(called, isFalse);
    },
  );
}
