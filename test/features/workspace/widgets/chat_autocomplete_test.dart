import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flspeak/features/workspace/widgets/chat_autocomplete.dart';

ClientView _peer(
  int id,
  String nickname, {
  int channelId = 1,
  List<BotCommandView> commands = const [],
  String? prefix,
  ClientType? clientType,
  String? appName,
}) => ClientView(
  id: id,
  uid: 'uid-$id',
  nickname: nickname,
  channelId: channelId,
  botCommands: commands,
  botCommandPrefix: prefix,
  clientType:
      clientType ?? (commands.isEmpty ? ClientType.standard : ClientType.bot),
  appName: appName,
);

void main() {
  final bot = _peer(
    99,
    'MusicBot',
    channelId: 1,
    prefix: '!',
    commands: const [
      BotCommandView(name: 'play', args: '<url>', desc: 'Play audio'),
      BotCommandView(name: 'pause', args: '', desc: 'Pause audio'),
      BotCommandView(name: 'skip', args: '', desc: 'Skip track'),
    ],
  );
  final recipients = [
    _peer(2, 'Charlie', channelId: 2),
    _peer(3, 'Alice', channelId: 1),
    _peer(4, 'Malice', channelId: 1),
    _peer(5, 'Bob', channelId: 2),
  ];

  test('resolves and applies slash command autocomplete at start of input', () {
    const value = TextEditingValue(
      text: '!p',
      selection: TextSelection.collapsed(offset: 2),
    );
    final state = resolveChatAutocomplete(
      value,
      commandBots: [bot],
      prefixFor: (b) => b.botCommandPrefix ?? '/',
      recipients: recipients,
      activeChannelId: 1,
    );
    expect(state, isNotNull);
    expect(state!.kind, ChatAutocompleteKind.command);
    expect(state.items.map((item) => item.label), equals(['!play', '!pause']));

    final applied = applyChatAutocomplete(value, state, 1);
    expect(applied.text, '!pause ');
    expect(applied.selection, const TextSelection.collapsed(offset: 7));
  });

  test('resolves @ mentions with current-channel priority, ignores emails and IME composing', () {
    const value = TextEditingValue(
      text: 'hello @ali world',
      selection: TextSelection.collapsed(offset: 10),
    );
    final state = resolveChatAutocomplete(
      value,
      commandBots: const [],
      prefixFor: (_) => '/',
      recipients: recipients,
      activeChannelId: 1,
    );
    expect(state, isNotNull);
    expect(state!.kind, ChatAutocompleteKind.mention);
    // Prefix match in current channel ('Alice') ranks before substring ('Malice').
    expect(
      state.items.map((item) => item.label),
      equals(['@Alice', '@Malice']),
    );

    final applied = applyChatAutocomplete(value, state, 0);
    expect(applied.text, 'hello @Alice  world');
    expect(applied.selection, const TextSelection.collapsed(offset: 13));

    // Email addresses must not trigger @ mention completion.
    const email = TextEditingValue(
      text: 'mail user@ali',
      selection: TextSelection.collapsed(offset: 13),
    );
    expect(
      resolveChatAutocomplete(
        email,
        commandBots: const [],
        prefixFor: (_) => '/',
        recipients: recipients,
        activeChannelId: 1,
      ),
      isNull,
    );

    // Active IME composing suppresses autocomplete.
    const composing = TextEditingValue(
      text: '@a',
      selection: TextSelection.collapsed(offset: 2),
      composing: TextRange(start: 1, end: 2),
    );
    expect(
      resolveChatAutocomplete(
        composing,
        commandBots: const [],
        prefixFor: (_) => '/',
        recipients: recipients,
        activeChannelId: 1,
      ),
      isNull,
    );
  });

  test('suggests tsclaw trigger prefix from partial input and marks AI items in commands and @mentions', () {
    final tsclaw = _peer(
      100,
      'TSClaw',
      channelId: 1,
      clientType: ClientType.bot,
      appName: 'TeamSpeakClaw',
      prefix: '!claw',
    );
    final allRecipients = [...recipients, tsclaw];

    // Typing "!" merges tsclaw's "!claw" trigger with MusicBot commands.
    const bangValue = TextEditingValue(
      text: '!',
      selection: TextSelection.collapsed(offset: 1),
    );
    final bangState = resolveChatAutocomplete(
      bangValue,
      commandBots: [bot],
      aiTriggerBots: [tsclaw],
      prefixFor: (b) => b.botCommandPrefix ?? '/',
      recipients: allRecipients,
      activeChannelId: 1,
    );
    expect(bangState, isNotNull);
    expect(bangState!.kind, ChatAutocompleteKind.command);
    expect(bangState.items.first.label, '!claw');
    expect(bangState.items.first.isAi, isTrue);
    expect(bangState.items.first.secondaryLabel, 'TSClaw');
    expect(
      bangState.items.map((item) => item.label),
      containsAll(['!claw', '!play', '!pause', '!skip']),
    );

    // Typing "!cl" narrows to "!claw" and applies trailing space.
    const partialValue = TextEditingValue(
      text: '!cl',
      selection: TextSelection.collapsed(offset: 3),
    );
    final partialState = resolveChatAutocomplete(
      partialValue,
      commandBots: [bot],
      aiTriggerBots: [tsclaw],
      prefixFor: (b) => b.botCommandPrefix ?? '/',
      recipients: allRecipients,
      activeChannelId: 1,
    );
    expect(partialState, isNotNull);
    expect(partialState!.items.map((item) => item.label), equals(['!claw']));
    final applied = applyChatAutocomplete(partialValue, partialState, 0);
    expect(applied.text, '!claw ');
    expect(applied.selection, const TextSelection.collapsed(offset: 6));

    // @mention marks tsclaw with isAi while ordinary peers stay false.
    const mentionValue = TextEditingValue(
      text: '@ts',
      selection: TextSelection.collapsed(offset: 3),
    );
    final mentionState = resolveChatAutocomplete(
      mentionValue,
      commandBots: const [],
      aiTriggerBots: [tsclaw],
      prefixFor: (_) => '/',
      recipients: allRecipients,
      activeChannelId: 1,
    );
    expect(mentionState, isNotNull);
    expect(mentionState!.kind, ChatAutocompleteKind.mention);
    expect(mentionState.items.single.label, '@TSClaw');
    expect(mentionState.items.single.isAi, isTrue);
  });
}
