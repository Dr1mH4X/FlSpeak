import 'dart:ui' show Locale;

import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flspeak/core/models.dart';
import 'package:flspeak/l10n/app_localizations.dart';

void main() {
  test('backend notice codes map to localized copy', () {
    final en = lookupAppLocalizations(const Locale('en'));
    final zh = lookupAppLocalizations(const Locale('zh'));

    expect(
      describeBackendNotice('voice.sync_failed', en),
      en.noticeVoiceSyncFailed,
    );
    expect(describeBackendNotice('session.kicked', zh), zh.noticeKicked);
    expect(describeBackendNotice('unknown.code', en), en.noticeUnknown);
  });

  test('core errors do not expose backend detail in the UI', () {
    final en = lookupAppLocalizations(const Locale('en'));
    final zh = lookupAppLocalizations(const Locale('zh'));

    expect(
      describeCoreError(const CoreError.connection(message: 'detail'), en),
      en.errorConnectionFailed,
    );
    expect(
      describeCoreError(const CoreError.blockedAddress(message: 'detail'), zh),
      zh.errorBlockedAddress,
    );
  });

  test('sortClients orders by talkPower desc, case-insensitive nickname asc, id asc', () {
    const unsorted = [
      ClientView(id: 5, nickname: 'charlie', uid: 'u5', channelId: 1),
      ClientView(
        id: 4,
        nickname: 'Bob',
        uid: 'u4',
        channelId: 1,
        talkPower: 50,
      ),
      ClientView(
        id: 3,
        nickname: 'alice',
        uid: 'u3',
        channelId: 1,
        talkPower: 50,
      ),
      ClientView(id: 2, nickname: 'Alpha', uid: 'u2', channelId: 1),
      ClientView(id: 1, nickname: 'alpha', uid: 'u1', channelId: 1),
      ClientView(
        id: 6,
        nickname: 'Admin',
        uid: 'u6',
        channelId: 1,
        talkPower: 75,
      ),
    ];

    final sorted = sortClients(unsorted);
    expect(sorted.map((c) => c.id).toList(), [6, 3, 4, 1, 2, 5]);

    const view = SessionView(clients: unsorted);
    expect(view.clientsIn(1).map((c) => c.id).toList(), [6, 3, 4, 1, 2, 5]);
  });

  test('describeKickedNotice formats channel kick, server kick, and timed or permanent ban', () {
    final en = lookupAppLocalizations(const Locale('en'));
    final zh = lookupAppLocalizations(const Locale('zh'));

    expect(
      describeKickedNotice(
        kind: CoreKickKind.channel,
        invokerName: '',
        reason: '',
        banDurationMs: null,
        l10n: en,
      ),
      en.noticeKickedChannel,
    );
    expect(
      describeKickedNotice(
        kind: CoreKickKind.channel,
        invokerName: 'Admin',
        reason: 'AFK',
        banDurationMs: null,
        l10n: zh,
      ),
      zh.noticeKickedChannelWithReason('Admin · AFK'),
    );
    expect(
      describeKickedNotice(
        kind: CoreKickKind.server,
        invokerName: 'Mod',
        reason: 'Rule violation',
        banDurationMs: null,
        l10n: en,
      ),
      en.noticeKickedServerWithReason('Mod · Rule violation'),
    );
    expect(
      describeKickedNotice(
        kind: CoreKickKind.ban,
        invokerName: '',
        reason: '',
        banDurationMs: null,
        l10n: en,
      ),
      en.noticeBanned,
    );
    expect(
      describeKickedNotice(
        kind: CoreKickKind.ban,
        invokerName: 'Mod',
        reason: '',
        banDurationMs: 0,
        l10n: en,
      ),
      en.noticeBannedWithReason('${en.noticeBanPermanent} · Mod'),
    );
    expect(
      describeKickedNotice(
        kind: CoreKickKind.ban,
        invokerName: 'Mod',
        reason: 'Flood',
        banDurationMs: 120000,
        l10n: zh,
      ),
      zh.noticeBannedWithReason(
        '${zh.noticeBanDurationMinutes(2)} · Mod · Flood',
      ),
    );
    expect(formatBanDuration(45000, en), en.noticeBanDurationSeconds(45));
    expect(formatBanDuration(7200000, en), en.noticeBanDurationHours(2));
    expect(formatBanDuration(172800000, en), en.noticeBanDurationDays(2));
  });
}
