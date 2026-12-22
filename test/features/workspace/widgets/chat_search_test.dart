import 'package:flutter_test/flutter_test.dart';

import 'package:flspeak/core/models.dart';
import 'package:flspeak/features/workspace/widgets/chat_search.dart';

ChatMessage _msg(int index, String from, String text) => ChatMessage(
  from: from,
  fromUid: 'uid-$index',
  text: text,
  at: DateTime(2026, 1, 1, 12, 0, index),
  scope: ChatScope.channel,
  targetId: 1,
);

void main() {
  test('findChatSearchMatches performs case-insensitive search over body and sender', () {
    final messages = [
      _msg(0, 'Alice', 'Hello World'),
      _msg(1, 'Bob', 'unrelated line'),
      _msg(2, 'Carol', 'say HELLO again'),
      _msg(3, 'Alice', 'ping'),
    ];
    expect(findChatSearchMatches(messages, ''), isEmpty);
    expect(findChatSearchMatches(messages, '   '), isEmpty);
    expect(findChatSearchMatches(messages, 'hello'), equals([0, 2]));
    expect(findChatSearchMatches(messages, 'alice'), equals([0, 3]));
  });

  test('stepChatSearchCursor wraps around cleanly in both directions', () {
    expect(stepChatSearchCursor(current: 0, total: 3, previous: true), 2);
    expect(stepChatSearchCursor(current: 2, total: 3, previous: false), 0);
    expect(stepChatSearchCursor(current: 1, total: 3, previous: false), 2);
    expect(stepChatSearchCursor(current: 1, total: 3, previous: true), 0);
    expect(stepChatSearchCursor(current: 0, total: 0, previous: false), 0);
  });
}
