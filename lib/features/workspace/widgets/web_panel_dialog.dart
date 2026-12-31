import 'dart:async';

import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/models.dart';
import '../../../core/notices.dart';
import '../../../core/providers.dart';
import '../../../core/web_panel.dart';
import '../../../l10n/app_localizations.dart';
import '../../../widgets/external_url_confirm_dialog.dart';

const Duration _webPanelFetchTimeout = Duration(seconds: 5);

/// 弹出 Bot 外部面板确认对话框：展示来源 Bot、面板标题与完整 URL（点击链接即复制），
/// 提供取消与打开操作。
Future<bool> showWebPanelConfirmDialog(
  BuildContext context, {
  required String url,
  String? botName,
  String? panelTitle,
}) {
  final l10n = AppLocalizations.of(context);
  final metaParts = [
    if (botName != null && botName.trim().isNotEmpty) botName.trim(),
    if (panelTitle != null && panelTitle.trim().isNotEmpty) panelTitle.trim(),
  ];
  return showExternalUrlConfirmDialog(
    context,
    title: l10n.webPanelConfirmTitle,
    subtitle: metaParts.isEmpty ? null : metaParts.join(' · '),
    url: url,
    confirmLabel: l10n.webPanelConfirmOpen,
    urlKey: const ValueKey('web-panel-url'),
    cancelKey: const ValueKey('web-panel-cancel'),
    confirmKey: const ValueKey('web-panel-open'),
  );
}

ClientView? _findLiveClient(SessionView view, ClientView target) {
  for (final peer in view.clients) {
    if (peer.id == target.id && peer.uid == target.uid) {
      return peer;
    }
  }
  return null;
}

/// 按需拉取并确认打开指定成员的外部 Web 面板。
Future<void> openMemberWebPanel(
  BuildContext context,
  WidgetRef ref,
  ClientView client, {
  Duration timeout = _webPanelFetchTimeout,
}) async {
  final l10n = AppLocalizations.of(context);
  final notices = ref.read(noticeCenterProvider.notifier);
  final view = ref.read(sessionViewProvider);
  final current = _findLiveClient(view, client) ?? client;
  var panel = current.webPanel;

  if (panel == null &&
      view.connected &&
      current.uid.isNotEmpty &&
      current.capabilities.contains(kWebPanelCapability)) {
    panel = await _awaitWebPanelFetch(ref, current, timeout);
  }

  if (!context.mounted) return;
  if (panel == null || parseWebPanelUri(panel.url) == null) {
    notices.show(l10n.webPanelUnavailable, tone: NoticeTone.warning);
    return;
  }

  final confirmed = await showWebPanelConfirmDialog(
    context,
    url: panel.url,
    botName: current.nickname,
    panelTitle: panel.title,
  );
  if (!confirmed || !context.mounted) return;

  final opened = await ref.read(webPanelUrlOpenerProvider)(panel.url);
  if (!opened && context.mounted) {
    notices.show(l10n.webPanelOpenFailed, tone: NoticeTone.error);
  }
}

Future<WebPanelView?> _awaitWebPanelFetch(
  WidgetRef ref,
  ClientView target,
  Duration timeout,
) async {
  final completer = Completer<WebPanelView?>();
  final sub = ref.listenManual<SessionView>(sessionViewProvider, (_, next) {
    if (completer.isCompleted) return;
    if (!next.connected) {
      completer.complete(null);
      return;
    }
    final peer = _findLiveClient(next, target);
    if (peer == null) {
      completer.complete(null);
      return;
    }
    if (peer.webPanel != null) {
      completer.complete(peer.webPanel);
    } else if (!peer.capabilities.contains(kWebPanelCapability)) {
      completer.complete(null);
    }
  });
  final timer = Timer(timeout, () {
    if (!completer.isCompleted) {
      completer.complete(null);
    }
  });
  try {
    await ref
        .read(sessionViewProvider.notifier)
        .fetchWebPanel(target.id, target.uid);
    if (!completer.isCompleted) {
      final after = _findLiveClient(ref.read(sessionViewProvider), target);
      if (after?.webPanel != null) {
        completer.complete(after!.webPanel);
      }
    }
    return await completer.future;
  } finally {
    timer.cancel();
    sub.close();
  }
}
