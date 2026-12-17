import '../../../core/models.dart';
import '../../../theme/app_theme.dart';
import 'message_content.dart';

String _formatChatMessageBody(String raw) {
  final attachment = parseTs6Attachment(raw);
  if (attachment != null) {
    final body = attachment.body.trim();
    if (body.isNotEmpty && body != attachment.fileName) {
      return '[${attachment.fileName}] $body';
    }
    return '[${attachment.fileName}]';
  }
  return raw.trim();
}

String _escapeMarkdownInline(String text) => text.replaceAllMapped(
  RegExp(r'[\\*_`\[\]<>~]'),
  (match) => '\\${match.group(0)}',
);

String _stripQuotedContent(String body) {
  final lines = body.split('\n');
  var inFence = false;
  var hasQuoteLine = false;
  for (final line in lines) {
    final trimmed = line.trimLeft();
    if (trimmed.startsWith('```') || trimmed.startsWith('~~~')) {
      inFence = !inFence;
      continue;
    }
    if (!inFence && trimmed.startsWith('>')) {
      hasQuoteLine = true;
      break;
    }
  }
  if (!hasQuoteLine) return body;

  inFence = false;
  final kept = <String>[];
  var skippedQuote = false;
  for (final line in lines) {
    final trimmed = line.trimLeft();
    if (trimmed.startsWith('```') || trimmed.startsWith('~~~')) {
      inFence = !inFence;
      skippedQuote = false;
      kept.add(line);
      continue;
    }
    if (!inFence && trimmed.startsWith('>')) {
      skippedQuote = true;
      continue;
    }
    if (skippedQuote && trimmed.isEmpty) {
      if (kept.isEmpty || kept.last.trim().isEmpty) {
        continue;
      }
    }
    skippedQuote = false;
    kept.add(line);
  }
  final stripped = kept.join('\n').trim();
  if (stripped.isNotEmpty) {
    return stripped;
  }
  // 整条消息全为引用时剥离外层 `>` 前缀再引用，避免后端 `[quote]` 嵌套解析错位。
  return [
    for (final line in lines)
      line.trimLeft().replaceFirst(RegExp(r'^(?:>\s*)+'), ''),
  ].join('\n').trim();
}

/// 将单条菜单复制或多选勾选复制的消息格式化为纯正文文本（不加前缀）。
///
/// 多条消息按单个换行拼接；TS6 官方附件转为 `[文件名]` 避免导出原始 JSON。
String formatChatMessagesForCopy(List<ChatMessage> messages) {
  final bodies = [
    for (final message in messages)
      if (_formatChatMessageBody(message.text) case final body
          when body.isNotEmpty)
        body,
  ];
  return bodies.join('\n');
}

/// 将鼠标拖选到的消息片段格式化为剪贴板文本。
///
/// 仅选中单条消息时原样输出片段（无前缀）；跨越多条消息时按各条实际选中片段
/// 添加时间与昵称前缀（同天 `HH:MM`，跨天补月日，跨年补年份，多行另起一行）。
String formatChatSelectionForCopy(
  List<({ChatMessage message, String text})> selections,
) {
  if (selections.isEmpty) return '';
  if (selections.length == 1) return selections.first.text;

  final first = selections.first.message.at;
  final multiDay = selections.any(
    (s) =>
        s.message.at.year != first.year ||
        s.message.at.month != first.month ||
        s.message.at.day != first.day,
  );
  final multiYear = selections.any((s) => s.message.at.year != first.year);

  String formatTime(DateTime at) {
    final time = clockTime(at);
    if (!multiDay) return time;
    final month = at.month.toString().padLeft(2, '0');
    final day = at.day.toString().padLeft(2, '0');
    if (!multiYear) return '$month-$day $time';
    return '${at.year}-$month-$day $time';
  }

  final buffer = StringBuffer();
  for (var i = 0; i < selections.length; i++) {
    if (i > 0) buffer.writeln();
    final (:message, :text) = selections[i];
    final header = '${formatTime(message.at)} ${message.from}:';
    final body = text.trim();
    if (body.isEmpty) {
      buffer.write(header);
    } else if (body.contains('\n')) {
      buffer.writeln(header);
      buffer.write(body);
    } else {
      buffer.write('$header $body');
    }
  }
  return buffer.toString();
}

/// 将一条聊天消息格式化为插入输入框的 Markdown 引用块。
///
/// 单行输出 `> **昵称**: 内容\n\n`，多行输出 `> **昵称**:\n> 第一行\n> 第二行\n\n`；
/// 自动剔除原消息中的旧引用块，TS6 官方附件转为 `[文件名]`。
String formatChatMessageForQuote(ChatMessage message) {
  final author = _escapeMarkdownInline(message.from.trim());
  final header = author.isEmpty ? '' : '**$author**:';
  final rawBody = _formatChatMessageBody(message.text)
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n');
  final body = _stripQuotedContent(rawBody);

  if (body.isEmpty) {
    return header.isEmpty ? '' : '> $header\n\n';
  }
  if (!body.contains('\n')) {
    return header.isEmpty ? '> $body\n\n' : '> $header $body\n\n';
  }
  final buffer = StringBuffer();
  if (header.isNotEmpty) {
    buffer.writeln('> $header');
  }
  for (final line in body.split('\n')) {
    if (line.isEmpty) {
      buffer.writeln('>');
    } else {
      buffer.writeln('> $line');
    }
  }
  buffer.writeln();
  return buffer.toString();
}
