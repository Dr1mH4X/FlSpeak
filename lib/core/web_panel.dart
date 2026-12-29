import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import 'logging/logger.dart';

/// OpenProtocol Bot 外部 Web 面板能力标识。
const String kWebPanelCapability = 'ui:web_panel';

typedef WebPanelUrlOpener = Future<bool> Function(String url);

/// 判断成员是否已缓存外部 Web 面板或宣称支持 `ui:web_panel` 能力。
bool clientSupportsWebPanel(ClientView client) =>
    client.webPanel != null ||
    client.capabilities.contains(kWebPanelCapability);

/// 校验外部 Web 面板地址：仅接受无控制字符、无空白、无凭据的 `http`/`https` 链接。
Uri? parseWebPanelUri(String rawUrl) {
  final trimmed = rawUrl.trim();
  if (trimmed.isEmpty) return null;
  for (final codeUnit in trimmed.codeUnits) {
    if (codeUnit <= 0x20 || codeUnit == 0x7F) {
      return null;
    }
  }
  final uri = Uri.tryParse(trimmed);
  if (uri == null ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty) {
    return null;
  }
  return uri;
}

/// 打开 Bot 外部 Web 面板链接：
/// - Android 优先校验 `supportsLaunchMode(LaunchMode.inAppBrowserView)`，可用时走
///   Chrome Custom Tabs（独立浏览器进程），不可用时显式回退至系统默认浏览器，
///   避免 `url_launcher_android` 静默回退到宿主进程内的 `WebViewActivity`；
/// - 桌面端统一调用系统默认浏览器打开。
Future<bool> openWebPanelUrl(
  String rawUrl, {
  Future<bool> Function(LaunchMode mode)? supportsMode,
  Future<bool> Function(
    Uri url, {
    LaunchMode mode,
    BrowserConfiguration browserConfiguration,
  })?
  launcher,
}) async {
  if (kIsWeb) return false;
  final uri = parseWebPanelUri(rawUrl);
  if (uri == null) return false;
  final checkSupportsMode = supportsMode ?? supportsLaunchMode;
  final runLaunch = launcher ?? launchUrl;

  if (defaultTargetPlatform == TargetPlatform.android) {
    var supportsCustomTabs = false;
    try {
      supportsCustomTabs = await checkSupportsMode(LaunchMode.inAppBrowserView);
    } on Exception catch (error) {
      logWarn(
        'failed to check custom tabs support',
        target: 'app',
        fields: {'host': uri.host},
        error: error,
      );
    }
    if (supportsCustomTabs) {
      try {
        final launched = await runLaunch(
          uri,
          mode: LaunchMode.inAppBrowserView,
          browserConfiguration: const BrowserConfiguration(showTitle: true),
        );
        if (launched) return true;
      } on Exception catch (error) {
        logWarn(
          'failed to launch web panel in custom tabs; falling back to external browser',
          target: 'app',
          fields: {'host': uri.host},
          error: error,
        );
      }
    }
  }

  try {
    final launched = await runLaunch(uri, mode: LaunchMode.externalApplication);
    if (!launched) {
      logWarn(
        'failed to launch web panel in external browser',
        target: 'app',
        fields: {'host': uri.host},
      );
    }
    return launched;
  } on Exception catch (error) {
    logWarn(
      'failed to launch web panel in external browser',
      target: 'app',
      fields: {'host': uri.host},
      error: error,
    );
    return false;
  }
}

/// 可替换的 Bot 外部面板打开器；测试可覆盖为内存记录实现。
final webPanelUrlOpenerProvider = Provider<WebPanelUrlOpener>(
  (ref) => openWebPanelUrl,
);
