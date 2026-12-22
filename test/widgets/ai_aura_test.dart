import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:flspeak/core/models.dart';
import 'package:flspeak/core/preferences.dart';
import 'package:flspeak/theme/app_theme.dart';
import 'package:flspeak/widgets/ai_aura.dart';
import 'package:flspeak/widgets/monogram.dart';
import 'package:flspeak/widgets/prism.dart';

ClientView _tsClaw({
  int id = 10,
  String nickname = 'TSClaw',
  int channelId = 1,
  ClientType clientType = ClientType.bot,
  String? appName = 'TeamSpeakClaw',
  String? prefix = '!claw',
  List<BotCommandView> commands = const [],
}) => ClientView(
  id: id,
  uid: 'uid-$id',
  nickname: nickname,
  channelId: channelId,
  clientType: clientType,
  appName: appName,
  botCommandPrefix: prefix,
  botCommands: commands,
);

void main() {
  group('tsclaw detection and triggers', () {
    test('isTsClawClient matches only non-standard/non-FlSpeak TeamSpeakClaw peers', () {
      expect(isTsClawClient(_tsClaw(appName: 'TeamSpeakClaw')), isTrue);
      expect(isTsClawClient(_tsClaw(appName: '  teamspeakclaw ')), isTrue);
      expect(isTsClawClient(_tsClaw(appName: 'TeamSpeakClaw v0.1.0')), isTrue);
      expect(
        isTsClawClient(
          _tsClaw(clientType: ClientType.custom, appName: 'TeamSpeakClaw'),
        ),
        isTrue,
      );
      expect(isTsClawClient(_tsClaw(appName: 'tsclaw')), isFalse);
      expect(isTsClawClient(_tsClaw(appName: 'TeamSpeakClawBot')), isFalse);
      expect(isTsClawClient(_tsClaw(appName: 'MusicBot')), isFalse);
      expect(isTsClawClient(_tsClaw(appName: null)), isFalse);
      expect(
        isTsClawClient(
          _tsClaw(clientType: ClientType.standard, appName: 'TeamSpeakClaw'),
        ),
        isFalse,
      );
      expect(
        isTsClawClient(
          _tsClaw(clientType: ClientType.flSpeak, appName: 'TeamSpeakClaw'),
        ),
        isFalse,
      );
    });

    test(
      'matchesTsClawTriggerPrefix respects word boundaries and mixed bots',
      () {
        final claw = _tsClaw(prefix: '!claw');
        expect(matchesTsClawTriggerPrefix('!claw', claw), isTrue);
        expect(matchesTsClawTriggerPrefix('!CLAW', claw), isTrue);
        expect(matchesTsClawTriggerPrefix('!claw summarize', claw), isTrue);
        expect(matchesTsClawTriggerPrefix('!claw\nmultiline', claw), isTrue);
        expect(matchesTsClawTriggerPrefix('!claw，总结一下', claw), isTrue);
        expect(matchesTsClawTriggerPrefix('!claw帮我看看', claw), isTrue);
        expect(matchesTsClawTriggerPrefix('!', claw), isFalse);
        expect(matchesTsClawTriggerPrefix('!cl', claw), isFalse);
        expect(matchesTsClawTriggerPrefix('!claw2', claw), isFalse);
        expect(matchesTsClawTriggerPrefix('!clawbot', claw), isFalse);
        expect(matchesTsClawTriggerPrefix('hello !claw', claw), isFalse);

        // Single-char punctuation prefix with explicit commands ignores other bots' commands.
        final commandClaw = _tsClaw(
          prefix: '!',
          commands: const [BotCommandView(name: 'ask', args: '', desc: '')],
        );
        expect(matchesTsClawTriggerPrefix('!ask hi', commandClaw), isTrue);
        expect(matchesTsClawTriggerPrefix('!play song', commandClaw), isFalse);
        expect(matchesTsClawTriggerPrefix('!', commandClaw), isFalse);

        // Single-char punctuation prefix without commands allows freeform, rejects "!!!".
        final freeformClaw = _tsClaw(prefix: '!');
        expect(matchesTsClawTriggerPrefix('!', freeformClaw), isTrue);
        expect(matchesTsClawTriggerPrefix('! hello', freeformClaw), isTrue);
        expect(matchesTsClawTriggerPrefix('!!!', freeformClaw), isFalse);

        // Missing prefix falls back only to declared slash commands.
        final slashClaw = _tsClaw(
          prefix: null,
          commands: const [BotCommandView(name: 'chat', args: '', desc: '')],
        );
        expect(matchesTsClawTriggerPrefix('/chat hi', slashClaw), isTrue);
        expect(matchesTsClawTriggerPrefix('/other hi', slashClaw), isFalse);
      },
    );

    test('matchesTsClawMention matches @mentions without matching emails or longer names', () {
      expect(matchesTsClawMention('@TSClaw', 'TSClaw'), isTrue);
      expect(matchesTsClawMention('hey @tsclaw help', 'TSClaw'), isTrue);
      expect(matchesTsClawMention('@TSClaw, check this', 'TSClaw'), isTrue);
      expect(matchesTsClawMention('@TSClaw帮我看看', 'TSClaw'), isTrue);
      expect(matchesTsClawMention('mail user@tsclaw.dev', 'TSClaw'), isFalse);
      expect(matchesTsClawMention('@TSClawBot hi', 'TSClaw'), isFalse);
      expect(matchesTsClawMention('TSClaw without at', 'TSClaw'), isFalse);
    });

    test('resolveAiComposerAuraMode covers channel, direct, typing, and disabled states', () {
      final claw = _tsClaw(prefix: '!claw', nickname: 'TSClaw');
      final musicBot = _tsClaw(
        id: 11,
        nickname: 'MusicBot',
        appName: 'MusicBot',
        prefix: '!',
      );

      // Disabled composer or server scope always stays off.
      expect(
        resolveAiComposerAuraMode(
          scope: ChatScope.direct,
          canSend: false,
          text: 'hi',
          hasFocus: true,
          hasAttachment: false,
          selectedRecipient: claw,
          isSelectedRecipientTyping: true,
          channelTsClawClients: [claw],
        ),
        AiComposerAuraMode.off,
      );
      expect(
        resolveAiComposerAuraMode(
          scope: ChatScope.server,
          canSend: true,
          text: '!claw hi',
          hasFocus: true,
          hasAttachment: false,
          selectedRecipient: claw,
          isSelectedRecipientTyping: false,
          channelTsClawClients: [claw],
        ),
        AiComposerAuraMode.off,
      );

      // Direct chat with tsclaw transitions standby -> active -> thinking.
      expect(
        resolveAiComposerAuraMode(
          scope: ChatScope.direct,
          canSend: true,
          text: '',
          hasFocus: false,
          hasAttachment: false,
          selectedRecipient: claw,
          isSelectedRecipientTyping: false,
          channelTsClawClients: const [],
        ),
        AiComposerAuraMode.standby,
      );
      expect(
        resolveAiComposerAuraMode(
          scope: ChatScope.direct,
          canSend: true,
          text: '',
          hasFocus: true,
          hasAttachment: false,
          selectedRecipient: claw,
          isSelectedRecipientTyping: false,
          channelTsClawClients: const [],
        ),
        AiComposerAuraMode.active,
      );
      expect(
        resolveAiComposerAuraMode(
          scope: ChatScope.direct,
          canSend: true,
          text: 'draft',
          hasFocus: false,
          hasAttachment: false,
          selectedRecipient: claw,
          isSelectedRecipientTyping: false,
          channelTsClawClients: const [],
        ),
        AiComposerAuraMode.active,
      );
      expect(
        resolveAiComposerAuraMode(
          scope: ChatScope.direct,
          canSend: true,
          text: '',
          hasFocus: false,
          hasAttachment: false,
          selectedRecipient: claw,
          isSelectedRecipientTyping: true,
          channelTsClawClients: const [],
        ),
        AiComposerAuraMode.thinking,
      );
      expect(
        resolveAiComposerAuraMode(
          scope: ChatScope.direct,
          canSend: true,
          text: 'hi',
          hasFocus: true,
          hasAttachment: false,
          selectedRecipient: musicBot,
          isSelectedRecipientTyping: true,
          channelTsClawClients: const [],
        ),
        AiComposerAuraMode.off,
      );

      // Channel scope activates on prefix or @mention when tsclaw is in channel.
      expect(
        resolveAiComposerAuraMode(
          scope: ChatScope.channel,
          canSend: true,
          text: '!claw hi',
          hasFocus: true,
          hasAttachment: false,
          selectedRecipient: null,
          isSelectedRecipientTyping: false,
          channelTsClawClients: [claw],
        ),
        AiComposerAuraMode.active,
      );
      expect(
        resolveAiComposerAuraMode(
          scope: ChatScope.channel,
          canSend: true,
          text: 'please @TSClaw help',
          hasFocus: true,
          hasAttachment: false,
          selectedRecipient: null,
          isSelectedRecipientTyping: false,
          channelTsClawClients: [claw],
        ),
        AiComposerAuraMode.active,
      );
      expect(
        resolveAiComposerAuraMode(
          scope: ChatScope.channel,
          canSend: true,
          text: '!claw hi',
          hasFocus: true,
          hasAttachment: false,
          selectedRecipient: null,
          isSelectedRecipientTyping: false,
          channelTsClawClients: const [],
        ),
        AiComposerAuraMode.off,
      );
    });
  });

  group('AiAuraPalette and widgets', () {
    test(
      'palette anchors fixed rose-pink and separates rose from green with blue',
      () {
        expect(AiAuraPalette.light.rose, const Color(defaultPrimaryColor));
        final colors = AiAuraPalette.dark.sweepColors(1.0);
        expect(colors.length, AiAuraPalette.sweepStops.length);
        for (var i = 0; i < colors.length - 1; i++) {
          final pair = (colors[i], colors[i + 1]);
          expect(
            pair == (AiAuraPalette.dark.rose, AiAuraPalette.dark.green) ||
                pair == (AiAuraPalette.dark.green, AiAuraPalette.dark.rose),
            isFalse,
          );
        }
      },
    );

    testWidgets(
      'AiComposerAura respects reduced motion, TickerMode sleep, and isolates repaints',
      (tester) async {
        const parentBoundaryKey = Key('parent-boundary');
        Widget buildHost({
          required AiComposerAuraMode mode,
          required Brightness brightness,
          bool disableAnimations = false,
          bool tickerEnabled = true,
        }) => MaterialApp(
          theme: buildAppTheme(brightness),
          home: MediaQuery(
            data: MediaQueryData(disableAnimations: disableAnimations),
            child: TickerMode(
              enabled: tickerEnabled,
              child: Scaffold(
                body: Center(
                  child: RepaintBoundary(
                    key: parentBoundaryKey,
                    child: SizedBox(
                      width: 320,
                      height: 56,
                      child: AiComposerAura(
                        mode: mode,
                        borderRadius: AppRadius.xl,
                        restingBorderColor: Colors.grey,
                        child: const SizedBox.expand(),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        // Active mode ticks smoothly without rebuilding widgets or repainting parent boundary.
        await tester.pumpWidget(
          buildHost(
            mode: AiComposerAuraMode.active,
            brightness: Brightness.dark,
          ),
        );
        await tester.pump(const Duration(milliseconds: 16));

        final parentBoundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(parentBoundaryKey),
        );
        parentBoundary.debugResetMetrics();
        var rebuilds = 0;
        final prevRebuild = debugOnRebuildDirtyWidget;
        debugOnRebuildDirtyWidget = (_, _) => rebuilds++;
        try {
          await tester.pump(const Duration(milliseconds: 16));
        } finally {
          debugOnRebuildDirtyWidget = prevRebuild;
        }
        expect(rebuilds, 0);
        expect(
          parentBoundary.debugSymmetricPaintCount +
              parentBoundary.debugAsymmetricPaintCount,
          0,
        );

        // Returning to off while animations are enabled completes exit fade and stops the flow ticker.
        await tester.pumpWidget(
          buildHost(mode: AiComposerAuraMode.off, brightness: Brightness.dark),
        );
        await tester.pumpAndSettle();

        // Background sleep (TickerMode disabled) halts continuous ticks.
        await tester.pumpWidget(
          buildHost(
            mode: AiComposerAuraMode.thinking,
            brightness: Brightness.dark,
            tickerEnabled: false,
          ),
        );
        await tester.pumpAndSettle();

        // Reduced motion renders static prism rim cleanly in light mode with no running ticker.
        await tester.pumpWidget(
          buildHost(
            mode: AiComposerAuraMode.active,
            brightness: Brightness.light,
            disableAnimations: true,
          ),
        );
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'MemberAvatar mounts AiSpeakingHalo only when speaking with aiAura and respects TickerMode/reduced motion',
      (tester) async {
        const parentBoundaryKey = Key('avatar-parent-boundary');
        Widget buildAvatar({
          required bool speaking,
          required bool aiAura,
          bool disableAnimations = false,
          bool tickerEnabled = true,
        }) => MaterialApp(
          theme: buildAppTheme(Brightness.dark),
          home: MediaQuery(
            data: MediaQueryData(disableAnimations: disableAnimations),
            child: TickerMode(
              enabled: tickerEnabled,
              child: Scaffold(
                body: Center(
                  child: RepaintBoundary(
                    key: parentBoundaryKey,
                    child: MemberAvatar(
                      label: 'TC',
                      size: AvatarSize.small,
                      speaking: speaking,
                      aiAura: aiAura,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.pumpWidget(buildAvatar(speaking: false, aiAura: true));
        expect(find.byType(AiSpeakingHalo), findsNothing);

        await tester.pumpWidget(buildAvatar(speaking: true, aiAura: false));
        expect(find.byType(AiSpeakingHalo), findsNothing);

        await tester.pumpWidget(buildAvatar(speaking: true, aiAura: true));
        expect(find.byType(AiSpeakingHalo), findsOneWidget);
        await tester.pump(const Duration(milliseconds: 16));

        final parentBoundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(parentBoundaryKey),
        );
        parentBoundary.debugResetMetrics();
        var rebuilds = 0;
        final prevRebuild = debugOnRebuildDirtyWidget;
        debugOnRebuildDirtyWidget = (_, _) => rebuilds++;
        try {
          await tester.pump(const Duration(milliseconds: 16));
        } finally {
          debugOnRebuildDirtyWidget = prevRebuild;
        }
        expect(rebuilds, 0);
        expect(
          parentBoundary.debugSymmetricPaintCount +
              parentBoundary.debugAsymmetricPaintCount,
          0,
        );

        await tester.pumpWidget(
          buildAvatar(speaking: true, aiAura: true, tickerEnabled: false),
        );
        await tester.pumpAndSettle();

        await tester.pumpWidget(
          buildAvatar(speaking: true, aiAura: true, disableAnimations: true),
        );
        await tester.pumpAndSettle();
      },
    );
  });
}
