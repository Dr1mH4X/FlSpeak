import 'package:flutter/services.dart';
import 'package:flspeak_ffi/flspeak_ffi.dart';

enum ChatAutocompleteKind { command, mention }

class ChatAutocompleteItem {
  const ChatAutocompleteItem({
    required this.label,
    required this.insertText,
    this.args = '',
    this.description = '',
    this.secondaryLabel = '',
  });

  final String label;
  final String insertText;
  final String args;
  final String description;
  final String secondaryLabel;
}

class ChatAutocompleteState {
  const ChatAutocompleteState({
    required this.kind,
    required this.token,
    required this.replaceStart,
    required this.replaceEnd,
    required this.items,
  });

  final ChatAutocompleteKind kind;
  final String token;
  final int replaceStart;
  final int replaceEnd;
  final List<ChatAutocompleteItem> items;
}

bool _isWhitespace(int codeUnit) =>
    codeUnit == 0x20 ||
    codeUnit == 0x09 ||
    codeUnit == 0x0A ||
    codeUnit == 0x0D;

/// 解析当前光标位置的斜杠命令或成员 `@` 提及候选列表。
ChatAutocompleteState? resolveChatAutocomplete(
  TextEditingValue value, {
  required List<ClientView> commandBots,
  required String Function(ClientView) prefixFor,
  required List<ClientView> recipients,
  required int? activeChannelId,
}) {
  if (value.composing.isValid ||
      !value.selection.isValid ||
      !value.selection.isCollapsed) {
    return null;
  }
  final cursor = value.selection.baseOffset;
  final text = value.text;
  if (cursor <= 0 || cursor > text.length) {
    return null;
  }

  final beforeCursor = text.substring(0, cursor);
  final hasWhitespaceBeforeCursor = beforeCursor.codeUnits.any(_isWhitespace);

  // 1. 行首无空白时优先匹配机器人斜杠/自定义前缀命令。
  if (!hasWhitespaceBeforeCursor && commandBots.isNotEmpty) {
    final commandItems = <ChatAutocompleteItem>[];
    for (final bot in commandBots) {
      final commands = bot.botCommands;
      if (commands.isEmpty) {
        continue;
      }
      final prefix = prefixFor(bot);
      if (prefix.isEmpty || !beforeCursor.startsWith(prefix)) {
        continue;
      }
      final query = beforeCursor.substring(prefix.length).toLowerCase();
      for (final cmd in commands) {
        if (cmd.name.toLowerCase().startsWith(query)) {
          commandItems.add(
            ChatAutocompleteItem(
              label: '$prefix${cmd.name}',
              insertText: '$prefix${cmd.name} ',
              args: cmd.args,
              description: cmd.desc,
              secondaryLabel: bot.nickname,
            ),
          );
        }
      }
    }
    if (commandItems.isNotEmpty) {
      return ChatAutocompleteState(
        kind: ChatAutocompleteKind.command,
        token: beforeCursor,
        replaceStart: 0,
        replaceEnd: cursor,
        items: commandItems,
      );
    }
  }

  // 2. 从光标向左扫描当前词，仅在 `@` 位于行首或空白之后时触发成员提及。
  if (recipients.isEmpty) {
    return null;
  }
  var tokenStart = cursor - 1;
  while (tokenStart >= 0 && !_isWhitespace(text.codeUnitAt(tokenStart))) {
    tokenStart--;
  }
  tokenStart++;
  if (tokenStart >= cursor || text.codeUnitAt(tokenStart) != 0x40) {
    return null;
  }
  final token = text.substring(tokenStart, cursor);
  final query = token.substring(1).toLowerCase();

  final scored = <({int rank, int order, ClientView peer})>[];
  for (var i = 0; i < recipients.length; i++) {
    final peer = recipients[i];
    final lowerName = peer.nickname.toLowerCase();
    if (query.isNotEmpty && !lowerName.contains(query)) {
      continue;
    }
    final inActiveChannel =
        activeChannelId != null && peer.channelId == activeChannelId;
    final isPrefix = query.isEmpty || lowerName.startsWith(query);
    final rank = (inActiveChannel ? 0 : 2) + (isPrefix ? 0 : 1);
    scored.add((rank: rank, order: i, peer: peer));
  }
  if (scored.isEmpty) {
    return null;
  }
  scored.sort((a, b) {
    final byRank = a.rank.compareTo(b.rank);
    if (byRank != 0) {
      return byRank;
    }
    return a.order.compareTo(b.order);
  });

  return ChatAutocompleteState(
    kind: ChatAutocompleteKind.mention,
    token: token,
    replaceStart: tokenStart,
    replaceEnd: cursor,
    items: [
      for (final entry in scored)
        ChatAutocompleteItem(
          label: '@${entry.peer.nickname}',
          insertText: '@${entry.peer.nickname} ',
        ),
    ],
  );
}

/// 将选中的候选词替换进输入框，保留替换区间前后的既有草稿并将光标置于尾随空格后。
TextEditingValue applyChatAutocomplete(
  TextEditingValue current,
  ChatAutocompleteState state,
  int index,
) {
  final clamped = index.clamp(0, state.items.length - 1);
  final item = state.items[clamped];
  final text = current.text;
  final start = state.replaceStart.clamp(0, text.length);
  final end = state.replaceEnd.clamp(start, text.length);
  final nextText = text.replaceRange(start, end, item.insertText);
  final cursor = start + item.insertText.length;
  return TextEditingValue(
    text: nextText,
    selection: TextSelection.collapsed(offset: cursor),
  );
}
