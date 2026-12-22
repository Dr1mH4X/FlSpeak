import '../../../core/models.dart';

/// 在当前会话消息列表内执行 O(M) 大小写无关的关键词匹配（正文与发送者昵称）。
List<int> findChatSearchMatches(List<ChatMessage> messages, String rawQuery) {
  final query = rawQuery.trim().toLowerCase();
  if (query.isEmpty || messages.isEmpty) {
    return const <int>[];
  }
  final matches = <int>[];
  for (var i = 0; i < messages.length; i++) {
    final msg = messages[i];
    if (msg.text.toLowerCase().contains(query) ||
        msg.from.toLowerCase().contains(query)) {
      matches.add(i);
    }
  }
  return matches;
}

/// 在匹配结果间循环跳转游标。
int stepChatSearchCursor({
  required int current,
  required int total,
  required bool previous,
}) {
  if (total <= 0) {
    return 0;
  }
  if (previous) {
    return (current - 1 + total) % total;
  }
  return (current + 1) % total;
}
