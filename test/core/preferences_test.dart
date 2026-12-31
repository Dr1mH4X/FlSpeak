import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flspeak/core/hotkeys.dart';
import 'package:flspeak/core/logging/json_lines_file_observer.dart';
import 'package:flspeak/core/logging/logger.dart';
import 'package:flspeak/core/preferences.dart';
import 'package:talker/talker.dart';
import 'package:flspeak/core/server_icon.dart';

class _RenameFailure extends Fake implements File {
  _RenameFailure(this.file);
  final File file;
  @override
  Future<File> writeAsString(
    String contents, {
    FileMode mode = FileMode.write,
    Encoding encoding = utf8,
    bool flush = false,
  }) async {
    await file.writeAsString(
      contents,
      mode: mode,
      encoding: encoding,
      flush: flush,
    );
    return this;
  }

  @override
  Future<File> rename(String newPath) =>
      Future.error(FileSystemException('rename failed', newPath));
}

class _RecordingPreferencesStore extends PreferencesStore {
  _RecordingPreferencesStore([SessionPreferences? preferences])
    : super.inMemory(preferences: preferences);

  final List<SessionPreferences> saveCalls = <SessionPreferences>[];

  @override
  Future<SessionPreferences> save(SessionPreferences preferences) {
    saveCalls.add(preferences);
    return super.save(preferences);
  }
}

/// 删除测试临时目录；目录里出现未排空的写入时直接失败，不静默留下残留。
Future<void> _deleteTempDir(Directory directory) async {
  try {
    await directory.delete(recursive: true);
  } on FileSystemException catch (error) {
    fail('temp dir not empty after teardown: ${directory.path}\n$error');
  }
}

void main() {
  test(
    'a corrupted preferences file falls back to defaults with a warning',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'flspeak-corrupt-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final path = '${directory.path}/preferences.json';
      await File(path).writeAsString('{"nickname": "secret-nick"');
      final before = talker.history.length;

      final store = await PreferencesStore.load(path);

      expect(store.current.nickname, SessionPreferences.fallbackNickname);
      final entries = talker.history
          .skip(before)
          .whereType<StructuredTalkerLog>();
      final warn = entries.singleWhere((e) => e.logLevel == LogLevel.warning);
      expect(warn.title, 'preferences');
      expect(warn.message, isNot(contains('secret-nick')));
      expect('${warn.fields}', isNot(contains('secret-nick')));
    },
  );

  test('a failed rename preserves the existing preferences file', () async {
    final directory = await Directory.systemTemp.createTemp('flspeak-rename-');
    addTearDown(() => directory.delete(recursive: true));
    final path = '${directory.path}/preferences.json';
    final store = await PreferencesStore.load(path);
    await store.save(const SessionPreferences(nickname: 'preserve me'));
    final destination = File(path);
    final temporary = _RenameFailure(File('$path.tmp'));
    await IOOverrides.runZoned(() async {
      await expectLater(
        store.save(const SessionPreferences(nickname: 'replacement')),
        throwsA(isA<FileSystemException>()),
      );
    }, createFile: (name) => name == path ? destination : temporary);
    expect((await PreferencesStore.load(path)).current.nickname, 'preserve me');
  });

  test(
    'concurrent preference saves preserve the last submitted snapshot',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'flspeak-preferences-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final path = '${directory.path}/preferences.json';
      final store = await PreferencesStore.load(path);
      await Future.wait([
        for (var index = 0; index < 30; index++)
          store.save(SessionPreferences(nickname: 'name-$index')),
      ]);
      expect((await PreferencesStore.load(path)).current.nickname, 'name-29');
      expect(await File('$path.tmp').exists(), isFalse);
    },
  );

  test('a failed preference save does not block later saves', () async {
    final directory = await Directory.systemTemp.createTemp(
      'flspeak-preferences-',
    );
    addTearDown(() => directory.delete(recursive: true));
    final blocker = File('${directory.path}/parent');
    await blocker.writeAsString('not a directory');
    final path = '${blocker.path}/preferences.json';
    final store = await PreferencesStore.load(path);
    await expectLater(
      store.save(const SessionPreferences(nickname: 'first')),
      throwsA(isA<FileSystemException>()),
    );
    await blocker.delete();
    await store.save(const SessionPreferences(nickname: 'second'));
    expect((await PreferencesStore.load(path)).current.nickname, 'second');
  });

  test(
    'server icons persist independently and survive reopening the store',
    () async {
      final directory = await Directory.systemTemp.createTemp('flspeak-icons-');
      addTearDown(() => directory.delete(recursive: true));
      final path = '${directory.path}/preferences.json';
      final store = await PreferencesStore.load(path);
      await store.save(
        store.current.copyWith(
          serverIcons: {
            'server-a': ServerIconChoice.preset(ServerIcon.gaming),
            'server-b': ServerIconChoice.preset(ServerIcon.music),
            'server-c': ServerIconChoice.auto,
          },
        ),
      );
      final reopened = await PreferencesStore.load(path);
      expect(reopened.current.serverIcons, {
        'server-a': ServerIconChoice.preset(ServerIcon.gaming),
        'server-b': ServerIconChoice.preset(ServerIcon.music),
        'server-c': ServerIconChoice.auto,
      });
      expect(
        SessionPreferences.fromJson({'nickname': 'test'}).serverIcons,
        isEmpty,
      );

      final explicit = SessionPreferences.fromJson({
        'schemaVersion': 5,
        'nickname': 'test',
        'serverIcons': {
          'explicit-community': 'community',
          'explicit-gaming': 'gaming',
          'explicit-auto': 'auto',
          'unknown-value': 'non-existent',
        },
      });
      expect(explicit.serverIcons, {
        'explicit-community': ServerIconChoice.preset(ServerIcon.community),
        'explicit-gaming': ServerIconChoice.preset(ServerIcon.gaming),
        'explicit-auto': ServerIconChoice.auto,
        'unknown-value': ServerIconChoice.auto,
      });
    },
  );

  test(
    'saving preferences preserves existing servers array and custom fields',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'flspeak-preserve-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final path = '${directory.path}/preferences.json';
      final initial = {
        'schema': 3,
        'servers': [
          {
            'id': 'ts.example.com:9987',
            'label': 'Example',
            'host': 'ts.example.com',
            'port': 9987,
          },
        ],
        'nickname': 'Initial',
      };
      await File(path).writeAsString(jsonEncode(initial));

      final store = await PreferencesStore.load(path);
      expect(store.current.nickname, 'Initial');

      await store.save(store.current.copyWith(nickname: 'Updated'));

      final decoded = jsonDecode(await File(path).readAsString()) as Map;
      expect(decoded['nickname'], 'Updated');
      expect(decoded['servers'], isA<List>());
      expect((decoded['servers'] as List).first['label'], 'Example');
      expect(decoded['schema'], 3);
    },
  );

  test('streamViewerHeight serializes, deserializes and ignores non-finite numbers', () {
    final prefs = const SessionPreferences(nickname: 'TestUser')
        .copyWith(streamViewerHeight: 320.5);
    final json = prefs.toJson();
    expect(json['streamViewerHeight'], 320.5);

    final restored = SessionPreferences.fromJson(json);
    expect(restored.streamViewerHeight, 320.5);

    final invalid = SessionPreferences.fromJson(const {
      'streamViewerHeight': 'invalid',
    });
    expect(invalid.streamViewerHeight, isNull);

    final infinite = SessionPreferences.fromJson(const {
      'streamViewerHeight': double.infinity,
    });
    expect(infinite.streamViewerHeight, isNull);
  });

  test(
    'autoCheckUpdate and logLevel serialize, deserialize, and fall back safely',
    () {
      const defaults = SessionPreferences(nickname: 'TestUser');
      expect(defaults.autoCheckUpdate, isTrue);
      expect(defaults.logLevel, AppLogLevel.defaultForBuild);

      for (final level in AppLogLevel.values) {
        final json = SessionPreferences(
          nickname: 'TestUser',
          autoCheckUpdate: false,
          logLevel: level,
        ).toJson();
        final restored = SessionPreferences.fromJson(json);
        expect(restored.autoCheckUpdate, isFalse);
        expect(restored.logLevel, level);
      }

      final fallback = SessionPreferences.fromJson(const {
        'autoCheckUpdate': 'not-a-bool',
        'logLevel': 'verbose',
      });
      expect(fallback.autoCheckUpdate, isTrue);
      expect(fallback.logLevel, AppLogLevel.defaultForBuild);
    },
  );

  test('noiseSuppression defaults to true, round-trips flat and nested audio json, and falls back safely', () {
    const defaults = SessionPreferences(nickname: 'TestUser');
    expect(defaults.noiseSuppression, isTrue);

    final flatRoundTrip = SessionPreferences.fromJson(
      const SessionPreferences(
        nickname: 'TestUser',
        noiseSuppression: false,
      ).toJson(),
    );
    expect(flatRoundTrip.noiseSuppression, isFalse);

    final nestedAudio = SessionPreferences.fromJson(const {
      'audio': {'noiseSuppression': false},
      'ui': {'nickname': 'TestUser', 'noiseSuppression': true},
    });
    expect(nestedAudio.noiseSuppression, isFalse);

    final fallback = SessionPreferences.fromJson(const {
      'audio': {'noiseSuppression': 'not-a-bool'},
    });
    expect(fallback.noiseSuppression, isTrue);

    final topLevelFallback = SessionPreferences.fromJson(const {
      'ui': {'nickname': 'TestUser'},
      'noiseSuppression': false,
    });
    expect(topLevelFallback.noiseSuppression, isFalse);
  });

  test(
    'fallback save creates audio.noiseSuppression when audio map is absent',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'flspeak-noise-fallback-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final path = '${directory.path}/preferences.json';
      final store = await PreferencesStore.load(path);

      await store.save(
        const SessionPreferences(nickname: 'TestUser', noiseSuppression: false),
      );
      final decoded =
          jsonDecode(await File(path).readAsString()) as Map<String, Object?>;
      expect(decoded['audio'], isA<Map>());
      expect((decoded['audio'] as Map)['noiseSuppression'], isFalse);
      expect(
        (await PreferencesStore.load(path)).current.noiseSuppression,
        isFalse,
      );
    },
  );

  test('screen share preferences default to 720p, 30fps, h264, maintainFramerate and round-trip', () {
    const defaults = SessionPreferences(nickname: 'TestUser');
    expect(defaults.screenShareResolution, ScreenShareResolutionPreset.p720);
    expect(defaults.screenShareFrameRate, ScreenShareFrameRatePreset.fps30);
    expect(defaults.screenShareCodec, ScreenShareCodecPreference.h264);
    expect(
      defaults.screenShareDegradation,
      ScreenShareDegradationPreference.maintainFramerate,
    );

    final missingFields = SessionPreferences.fromJson(const {});
    expect(
      missingFields.screenShareResolution,
      ScreenShareResolutionPreset.p720,
    );
    expect(
      missingFields.screenShareFrameRate,
      ScreenShareFrameRatePreset.fps30,
    );
    expect(missingFields.screenShareCodec, ScreenShareCodecPreference.h264);
    expect(
      missingFields.screenShareDegradation,
      ScreenShareDegradationPreference.maintainFramerate,
    );

    final roundTripped = SessionPreferences.fromJson(
      const SessionPreferences(
        nickname: 'TestUser',
        screenShareResolution: ScreenShareResolutionPreset.p1080,
        screenShareFrameRate: ScreenShareFrameRatePreset.fps60,
        screenShareCodec: ScreenShareCodecPreference.vp8,
        screenShareDegradation:
            ScreenShareDegradationPreference.maintainResolution,
      ).toJson(),
    );
    expect(
      roundTripped.screenShareResolution,
      ScreenShareResolutionPreset.p1080,
    );
    expect(roundTripped.screenShareFrameRate, ScreenShareFrameRatePreset.fps60);
    expect(roundTripped.screenShareCodec, ScreenShareCodecPreference.vp8);
    expect(
      roundTripped.screenShareDegradation,
      ScreenShareDegradationPreference.maintainResolution,
    );
  });

  test('liquidGlass defaults to none, round-trips, and falls back safely', () {
    const defaults = SessionPreferences(nickname: 'TestUser');
    expect(defaults.liquidGlass, LiquidGlassMode.none);
    expect(
      SessionPreferences.fromJson(const {}).liquidGlass,
      LiquidGlassMode.none,
    );

    for (final mode in LiquidGlassMode.values) {
      final restored = SessionPreferences.fromJson(
        SessionPreferences(nickname: 'TestUser', liquidGlass: mode).toJson(),
      );
      expect(restored.liquidGlass, mode);
    }

    final fallback = SessionPreferences.fromJson(const {
      'liquidGlass': 'unknown',
    });
    expect(fallback.liquidGlass, LiquidGlassMode.none);
  });

  test('placeholder nicknames are not explicit', () {
    expect(
      const SessionPreferences(nickname: SessionPreferences.fallbackNickname)
          .hasExplicitNickname,
      isFalse,
    );
    expect(
      const SessionPreferences(nickname: 'ts-client').hasExplicitNickname,
      isFalse,
    );
    expect(
      const SessionPreferences(nickname: '   ').hasExplicitNickname,
      isFalse,
    );
    expect(
      const SessionPreferences(nickname: '  Alice  ').hasExplicitNickname,
      isTrue,
    );
  });

  test('hotkeys default to empty unmodifiable map and sync with pttHotkey', () {
    const defaults = SessionPreferences(nickname: 'TestUser');
    expect(defaults.hotkeys, isEmpty);
    expect(defaults.pttHotkey, isNull);
    expect(
      () => defaults.hotkeys[HotkeyAction.toggleMic] = const HotkeyBinding(
        keyId: 65,
      ),
      throwsUnsupportedError,
    );

    const legacyConstructed = SessionPreferences(
      nickname: 'TestUser',
      pttHotkey: 42,
    );
    expect(legacyConstructed.pttHotkey, 42);
    expect(
      legacyConstructed.hotkeyFor(HotkeyAction.pushToTalk),
      const HotkeyBinding(keyId: 42),
    );
    expect(legacyConstructed.hotkeys, const <HotkeyAction, HotkeyBinding>{
      HotkeyAction.pushToTalk: HotkeyBinding(keyId: 42),
    });
  });

  test(
    'withHotkey and copyWith normalize modifiers and keep pttHotkey synced',
    () {
      final initial = const SessionPreferences(nickname: 'TestUser')
          .withHotkey(
            HotkeyAction.toggleMic,
            HotkeyBinding(
              keyId: LogicalKeyboardKey.keyM.keyId,
              modifiers: HotkeyModifiers.ctrl | HotkeyModifiers.shift,
            ),
          )
          .withHotkey(
            HotkeyAction.toggleSpeaker,
            HotkeyBinding(
              keyId: LogicalKeyboardKey.keyD.keyId,
              modifiers: HotkeyModifiers.alt,
            ),
          )
          .withHotkey(
            HotkeyAction.pushToTalk,
            HotkeyBinding(
              keyId: LogicalKeyboardKey.space.keyId,
              modifiers: HotkeyModifiers.ctrl,
            ),
          )
          .withHotkey(
            HotkeyAction.toggleAway,
            HotkeyBinding(
              keyId: LogicalKeyboardKey.keyA.keyId,
              modifiers: HotkeyModifiers.meta,
            ),
          )
          .withHotkey(
            HotkeyAction.toggleVoiceMode,
            HotkeyBinding(
              keyId: LogicalKeyboardKey.keyV.keyId,
              modifiers: HotkeyModifiers.ctrl,
            ),
          );

      expect(initial.hotkeys.length, 5);
      expect(
        initial.hotkeyFor(HotkeyAction.pushToTalk),
        HotkeyBinding(keyId: LogicalKeyboardKey.space.keyId),
      );
      expect(initial.pttHotkey, LogicalKeyboardKey.space.keyId);

      final updatedPtt = initial.copyWith(
        pttHotkey: LogicalKeyboardKey.f1.keyId,
      );
      expect(updatedPtt.pttHotkey, LogicalKeyboardKey.f1.keyId);
      expect(
        updatedPtt.hotkeyFor(HotkeyAction.pushToTalk),
        HotkeyBinding(keyId: LogicalKeyboardKey.f1.keyId),
      );
      expect(
        updatedPtt.hotkeyFor(HotkeyAction.toggleMic),
        HotkeyBinding(
          keyId: LogicalKeyboardKey.keyM.keyId,
          modifiers: HotkeyModifiers.ctrl | HotkeyModifiers.shift,
        ),
      );

      final clearedPtt = updatedPtt.copyWith(pttHotkey: null);
      expect(clearedPtt.pttHotkey, isNull);
      expect(clearedPtt.hotkeyFor(HotkeyAction.pushToTalk), isNull);
      expect(clearedPtt.hotkeys.length, 4);

      final replacedMap = updatedPtt.copyWith(
        hotkeys: <HotkeyAction, HotkeyBinding>{
          HotkeyAction.toggleMic: HotkeyBinding(
            keyId: LogicalKeyboardKey.keyK.keyId,
          ),
        },
      );
      expect(replacedMap.pttHotkey, isNull);
      expect(replacedMap.hotkeys.length, 1);
    },
  );

  test('hotkeys round-trip through flat and nested ui json envelopes', () {
    final prefs = SessionPreferences(
      nickname: 'TestUser',
      hotkeys: <HotkeyAction, HotkeyBinding>{
        HotkeyAction.toggleMic: HotkeyBinding(
          keyId: LogicalKeyboardKey.keyM.keyId,
          modifiers: HotkeyModifiers.ctrl | HotkeyModifiers.shift,
        ),
        HotkeyAction.toggleSpeaker: HotkeyBinding(
          keyId: LogicalKeyboardKey.keyD.keyId,
          modifiers: HotkeyModifiers.alt,
        ),
        HotkeyAction.pushToTalk: HotkeyBinding(
          keyId: LogicalKeyboardKey.space.keyId,
        ),
        HotkeyAction.toggleAway: HotkeyBinding(
          keyId: LogicalKeyboardKey.keyA.keyId,
          modifiers: HotkeyModifiers.meta,
        ),
        HotkeyAction.toggleVoiceMode: HotkeyBinding(
          keyId: LogicalKeyboardKey.keyV.keyId,
          modifiers: HotkeyModifiers.ctrl,
        ),
      },
    );

    final flatJson = prefs.toJson();
    expect(flatJson['schemaVersion'], 5);
    expect(flatJson['pttHotkey'], LogicalKeyboardKey.space.keyId);
    expect(flatJson['hotkeys'], isA<Map<String, Object?>>());

    final fromFlat = SessionPreferences.fromJson(flatJson);
    expect(fromFlat.hotkeys, prefs.hotkeys);
    expect(fromFlat.pttHotkey, LogicalKeyboardKey.space.keyId);

    final fromNested = SessionPreferences.fromJson(<String, Object?>{
      'schemaVersion': 5,
      'ui': flatJson,
    });
    expect(fromNested.hotkeys, prefs.hotkeys);
    expect(fromNested.pttHotkey, LogicalKeyboardKey.space.keyId);
  });

  test('legacy pttHotkey migrates when hotkeys lacks pushToTalk', () {
    final migratedFlat = SessionPreferences.fromJson(const <String, Object?>{
      'nickname': 'LegacyUser',
      'pttHotkey': 65,
    });
    expect(migratedFlat.pttHotkey, 65);
    expect(
      migratedFlat.hotkeyFor(HotkeyAction.pushToTalk),
      const HotkeyBinding(keyId: 65),
    );

    final migratedPartial = SessionPreferences.fromJson(const <String, Object?>{
      'nickname': 'PartialUser',
      'pttHotkey': 65,
      'hotkeys': <String, Object?>{
        'toggleMic': <String, Object?>{'keyId': 77, 'modifiers': 1},
      },
    });
    expect(migratedPartial.pttHotkey, 65);
    expect(
      migratedPartial.hotkeyFor(HotkeyAction.pushToTalk),
      const HotkeyBinding(keyId: 65),
    );
    expect(
      migratedPartial.hotkeyFor(HotkeyAction.toggleMic),
      const HotkeyBinding(keyId: 77, modifiers: 1),
    );

    final explicitWins = SessionPreferences.fromJson(const <String, Object?>{
      'nickname': 'ExplicitUser',
      'pttHotkey': 65,
      'hotkeys': <String, Object?>{
        'pushToTalk': <String, Object?>{'keyId': 99, 'modifiers': 0},
      },
    });
    expect(explicitWins.pttHotkey, 99);
    expect(
      explicitWins.hotkeyFor(HotkeyAction.pushToTalk),
      const HotkeyBinding(keyId: 99),
    );

    final migratedNested = SessionPreferences.fromJson(const <String, Object?>{
      'schemaVersion': 5,
      'ui': <String, Object?>{'nickname': 'NestedLegacy', 'pttHotkey': 88},
    });
    expect(migratedNested.pttHotkey, 88);
    expect(
      migratedNested.hotkeyFor(HotkeyAction.pushToTalk),
      const HotkeyBinding(keyId: 88),
    );
  });

  test('fromJson skips malformed hotkey entries and normalizes pushToTalk modifiers', () {
    final nonMapHotkeys = SessionPreferences.fromJson(const <String, Object?>{
      'hotkeys': <Object?>['bad'],
      'pttHotkey': 42,
    });
    expect(nonMapHotkeys.pttHotkey, 42);
    expect(nonMapHotkeys.hotkeys, const <HotkeyAction, HotkeyBinding>{
      HotkeyAction.pushToTalk: HotkeyBinding(keyId: 42),
    });

    final partiallyCorrupted = SessionPreferences.fromJson(
      const <String, Object?>{
        'hotkeys': <String, Object?>{
          'unknownAction': <String, Object?>{'keyId': 65, 'modifiers': 1},
          'toggleMic': 'not-a-map',
          'toggleSpeaker': <String, Object?>{'keyId': 0, 'modifiers': 0},
          'toggleAway': <String, Object?>{'keyId': -5, 'modifiers': 0},
          'toggleVoiceMode': <String, Object?>{'keyId': 86, 'modifiers': 'bad'},
          'pushToTalk': <String, Object?>{'keyId': 32, 'modifiers': 3},
        },
      },
    );
    expect(partiallyCorrupted.hotkeys, const <HotkeyAction, HotkeyBinding>{
      HotkeyAction.pushToTalk: HotkeyBinding(keyId: 32, modifiers: 0),
    });
    expect(partiallyCorrupted.pttHotkey, 32);
  });

  test('hotkeys and pttHotkey persist across PreferencesStore disk fallback reopen while preserving servers', () async {
    final directory = await Directory.systemTemp.createTemp(
      'flspeak-hotkeys-store-',
    );
    addTearDown(() => directory.delete(recursive: true));
    final path = '${directory.path}/preferences.json';
    await File(path).writeAsString(
      jsonEncode(const <String, Object?>{
        'servers': <Object?>[
          <String, Object?>{
            'id': 'ts.example.com:9987',
            'label': 'Example',
            'host': 'ts.example.com',
            'port': 9987,
          },
        ],
        'nickname': 'TestUser',
        'pttHotkey': 42,
      }),
    );

    final store = await PreferencesStore.load(path);
    expect(store.current.pttHotkey, 42);
    expect(
      store.current.hotkeyFor(HotkeyAction.pushToTalk),
      const HotkeyBinding(keyId: 42),
    );

    final updated = store.current
        .withHotkey(
          HotkeyAction.toggleMic,
          const HotkeyBinding(
            keyId: 77,
            modifiers: HotkeyModifiers.ctrl | HotkeyModifiers.shift,
          ),
        )
        .withHotkey(HotkeyAction.pushToTalk, const HotkeyBinding(keyId: 99));
    await store.save(updated);

    final reopened = await PreferencesStore.load(path);
    expect(reopened.current.pttHotkey, 99);
    expect(
      reopened.current.hotkeyFor(HotkeyAction.pushToTalk),
      const HotkeyBinding(keyId: 99),
    );
    expect(
      reopened.current.hotkeyFor(HotkeyAction.toggleMic),
      const HotkeyBinding(
        keyId: 77,
        modifiers: HotkeyModifiers.ctrl | HotkeyModifiers.shift,
      ),
    );

    final rawDisk =
        jsonDecode(await File(path).readAsString()) as Map<String, Object?>;
    expect(rawDisk['servers'], isA<List<Object?>>());
    expect((rawDisk['servers'] as List<Object?>).length, 1);
  });

  test('PreferencesStore disk fallback over nested v5 json updates ui, clears pushToTalk, updates audio, and preserves network.servers', () async {
    final directory = await Directory.systemTemp.createTemp(
      'flspeak-hotkeys-v5-fallback-',
    );
    addTearDown(() => directory.delete(recursive: true));
    final path = '${directory.path}/preferences.json';
    await File(path).writeAsString(
      jsonEncode(const <String, Object?>{
        'schemaVersion': 5,
        'network': <String, Object?>{
          'servers': <Object?>[
            <String, Object?>{
              'id': 'ts.example.com:9987',
              'label': 'NestedServer',
              'host': 'ts.example.com',
              'port': 9987,
            },
          ],
        },
        'audio': <String, Object?>{
          'vadThreshold': 0.015,
          'noiseSuppression': true,
        },
        'ui': <String, Object?>{
          'nickname': 'NestedUser',
          'motion': 'system',
          'pttHotkey': 42,
          'hotkeys': <String, Object?>{
            'pushToTalk': <String, Object?>{'keyId': 42, 'modifiers': 0},
            'toggleAway': <String, Object?>{'keyId': 65, 'modifiers': 8},
          },
        },
      }),
    );

    final store = await PreferencesStore.load(path);
    expect(store.current.pttHotkey, 42);
    expect(store.current.noiseSuppression, isTrue);

    final updated = store.current
        .withHotkey(HotkeyAction.pushToTalk, null)
        .withHotkey(
          HotkeyAction.toggleMic,
          const HotkeyBinding(
            keyId: 77,
            modifiers: HotkeyModifiers.ctrl | HotkeyModifiers.shift,
          ),
        )
        .copyWith(noiseSuppression: false);
    await store.save(updated);

    final rawDisk =
        jsonDecode(await File(path).readAsString()) as Map<String, Object?>;
    expect(rawDisk['schemaVersion'], 5);
    final network = rawDisk['network'] as Map<String, Object?>;
    expect((network['servers'] as List<Object?>).length, 1);
    final audio = rawDisk['audio'] as Map<String, Object?>;
    expect(audio['noiseSuppression'], isFalse);
    expect(audio['vadThreshold'], 0.015);
    final ui = rawDisk['ui'] as Map<String, Object?>;
    expect(ui.containsKey('schemaVersion'), isFalse);
    expect(ui['motion'], 'system');
    expect(ui['pttHotkey'], isNull);

    final reopened = await PreferencesStore.load(path);
    expect(reopened.current.pttHotkey, isNull);
    expect(reopened.current.hotkeyFor(HotkeyAction.pushToTalk), isNull);
    expect(
      reopened.current.hotkeyFor(HotkeyAction.toggleMic),
      const HotkeyBinding(
        keyId: 77,
        modifiers: HotkeyModifiers.ctrl | HotkeyModifiers.shift,
      ),
    );
    expect(
      reopened.current.hotkeyFor(HotkeyAction.toggleAway),
      const HotkeyBinding(keyId: 65, modifiers: HotkeyModifiers.meta),
    );
    expect(reopened.current.noiseSuppression, isFalse);
  });

  test('non-positive keyId bindings are treated as cleared in SessionPreferences and PreferencesController', () {
    const seededInvalid = SessionPreferences(
      nickname: 'GuardUser',
      hotkeys: <HotkeyAction, HotkeyBinding>{
        HotkeyAction.pushToTalk: HotkeyBinding(keyId: 0),
        HotkeyAction.toggleMic: HotkeyBinding(keyId: -1, modifiers: 1),
        HotkeyAction.toggleAway: HotkeyBinding(keyId: 65, modifiers: 4),
      },
    );
    expect(seededInvalid.hotkeyFor(HotkeyAction.pushToTalk), isNull);
    expect(seededInvalid.hotkeyFor(HotkeyAction.toggleMic), isNull);
    expect(seededInvalid.pttHotkey, isNull);
    expect(seededInvalid.hotkeys, const <HotkeyAction, HotkeyBinding>{
      HotkeyAction.toggleAway: HotkeyBinding(keyId: 65, modifiers: 4),
    });

    final clearedViaWithHotkey = const SessionPreferences(
      nickname: 'GuardUser',
      pttHotkey: 42,
    ).withHotkey(HotkeyAction.pushToTalk, const HotkeyBinding(keyId: 0));
    expect(clearedViaWithHotkey.pttHotkey, isNull);
    expect(clearedViaWithHotkey.hotkeyFor(HotkeyAction.pushToTalk), isNull);
    expect(clearedViaWithHotkey.hotkeys, isEmpty);
    expect(clearedViaWithHotkey.toJson()['pttHotkey'], isNull);

    final clearedViaCopyWith =
        const SessionPreferences(nickname: 'GuardUser', pttHotkey: 42).copyWith(
          hotkeys: const <HotkeyAction, HotkeyBinding>{
            HotkeyAction.pushToTalk: HotkeyBinding(keyId: -5),
          },
        );
    expect(clearedViaCopyWith.pttHotkey, isNull);
    expect(clearedViaCopyWith.hotkeys, isEmpty);

    final store = PreferencesStore.inMemory(
      preferences: const SessionPreferences(nickname: 'ControllerGuard'),
    );
    final container = ProviderContainer(
      overrides: [preferencesStoreProvider.overrideWithValue(store)],
    );
    addTearDown(container.dispose);

    final controller = container.read(preferencesProvider.notifier);
    controller.setPttHotkey(42);
    expect(container.read(preferencesProvider).pttHotkey, 42);

    controller.setPttHotkey(0);
    expect(container.read(preferencesProvider).pttHotkey, isNull);
    expect(
      container.read(preferencesProvider).hotkeyFor(HotkeyAction.pushToTalk),
      isNull,
    );

    controller.setPttHotkey(42);
    controller.setPttHotkey(-1);
    expect(container.read(preferencesProvider).pttHotkey, isNull);
    expect(
      container.read(preferencesProvider).hotkeyFor(HotkeyAction.pushToTalk),
      isNull,
    );

    controller.setHotkey(
      HotkeyAction.toggleMic,
      const HotkeyBinding(keyId: 77, modifiers: HotkeyModifiers.ctrl),
    );
    expect(
      container.read(preferencesProvider).hotkeyFor(HotkeyAction.toggleMic),
      const HotkeyBinding(keyId: 77, modifiers: HotkeyModifiers.ctrl),
    );

    controller.setHotkey(
      HotkeyAction.toggleMic,
      const HotkeyBinding(keyId: 0, modifiers: HotkeyModifiers.ctrl),
    );
    expect(
      container.read(preferencesProvider).hotkeyFor(HotkeyAction.toggleMic),
      isNull,
    );
  });

  test('PreferencesController setHotkey and setPttHotkey update state synchronously', () {
    final store = PreferencesStore.inMemory(
      preferences: const SessionPreferences(nickname: 'ControllerUser'),
    );
    final container = ProviderContainer(
      overrides: [preferencesStoreProvider.overrideWithValue(store)],
    );
    addTearDown(container.dispose);

    final controller = container.read(preferencesProvider.notifier);
    controller.setHotkey(
      HotkeyAction.toggleMic,
      HotkeyBinding(
        keyId: LogicalKeyboardKey.keyM.keyId,
        modifiers: HotkeyModifiers.ctrl,
      ),
    );
    expect(
      container.read(preferencesProvider).hotkeyFor(HotkeyAction.toggleMic),
      HotkeyBinding(
        keyId: LogicalKeyboardKey.keyM.keyId,
        modifiers: HotkeyModifiers.ctrl,
      ),
    );

    controller.setPttHotkey(LogicalKeyboardKey.space.keyId);
    expect(
      container.read(preferencesProvider).pttHotkey,
      LogicalKeyboardKey.space.keyId,
    );
    expect(
      container.read(preferencesProvider).hotkeyFor(HotkeyAction.pushToTalk),
      HotkeyBinding(keyId: LogicalKeyboardKey.space.keyId),
    );

    // Calling again with identical value is a no-op.
    final snapshotBefore = container.read(preferencesProvider);
    controller.setPttHotkey(LogicalKeyboardKey.space.keyId);
    expect(
      identical(container.read(preferencesProvider), snapshotBefore),
      isTrue,
    );

    controller.setPttHotkey(null);
    expect(container.read(preferencesProvider).pttHotkey, isNull);
    expect(
      container.read(preferencesProvider).hotkeyFor(HotkeyAction.pushToTalk),
      isNull,
    );
  });

  test(
    'closeToTray defaults to true and backfills JSON without the field',
    () async {
      expect(
        const SessionPreferences(nickname: 'TrayUser').closeToTray,
        isTrue,
      );
      expect(
        SessionPreferences.fromJson(const {'nickname': 'Legacy'}).closeToTray,
        isTrue,
      );
      expect(
        SessionPreferences.fromJson(const {
          'schemaVersion': 5,
          'ui': {'nickname': 'Nested', 'closeToTray': false},
        }).closeToTray,
        isFalse,
      );

      final directory = await Directory.systemTemp.createTemp(
        'flspeak-close-to-tray-',
      );
      addTearDown(() => _deleteTempDir(directory));
      final path = '${directory.path}/preferences.json';
      await File(path).writeAsString(jsonEncode(const {'nickname': 'Legacy'}));

      expect((await PreferencesStore.load(path)).current.closeToTray, isTrue);
    },
  );

  test('closeToTray round-trips through PreferencesStore on disk', () async {
    final directory = await Directory.systemTemp.createTemp(
      'flspeak-close-to-tray-',
    );
    addTearDown(() => _deleteTempDir(directory));
    final path = '${directory.path}/preferences.json';

    final store = await PreferencesStore.load(path);
    expect(store.current.closeToTray, isTrue);

    final saved = await store.save(store.current.copyWith(closeToTray: false));
    expect(saved.closeToTray, isFalse);
    expect((await PreferencesStore.load(path)).current.closeToTray, isFalse);
  });

  test('setCloseToTray updates state and hands the snapshot to the store', () {
    final store = _RecordingPreferencesStore();
    final container = ProviderContainer(
      overrides: [preferencesStoreProvider.overrideWithValue(store)],
    );
    addTearDown(container.dispose);

    expect(container.read(preferencesProvider).closeToTray, isTrue);

    container.read(preferencesProvider.notifier).setCloseToTray(false);

    expect(container.read(preferencesProvider).closeToTray, isFalse);
    expect(store.saveCalls.last.closeToTray, isFalse);
  });

  test('flush waits for queued saves to reach disk', () async {
    final directory = await Directory.systemTemp.createTemp('flspeak-flush-');
    addTearDown(() => _deleteTempDir(directory));
    final path = '${directory.path}/preferences.json';
    final store = await PreferencesStore.load(path);

    final first = store.save(const SessionPreferences(nickname: 'first'));
    final second = store.save(const SessionPreferences(nickname: 'second'));
    await store.flush();
    await first;
    await second;

    expect((await PreferencesStore.load(path)).current.nickname, 'second');
  });

  test('concurrent preference controller saves resolving out of order never overwrite newer state', () async {
    final firstGate = Completer<SessionPreferences>();
    final secondGate = Completer<SessionPreferences>();
    var callCount = 0;
    final store = _OutOfOrderPreferencesStore((prefs) {
      callCount++;
      return callCount == 1 ? firstGate.future : secondGate.future;
    });
    final container = ProviderContainer(
      overrides: [preferencesStoreProvider.overrideWithValue(store)],
    );
    addTearDown(container.dispose);

    final notifier = container.read(preferencesProvider.notifier);
    notifier.setNickname('Alice');
    notifier.setNickname('  Bob  ');

    // Second save finishes first with normalized 'Bob'.
    secondGate.complete(const SessionPreferences(nickname: 'Bob'));
    await Future<void>.delayed(Duration.zero);
    expect(container.read(preferencesProvider).nickname, 'Bob');

    // Older first save finishes later with stale 'Alice': must NOT overwrite 'Bob'.
    firstGate.complete(const SessionPreferences(nickname: 'Alice'));
    await Future<void>.delayed(Duration.zero);
    expect(container.read(preferencesProvider).nickname, 'Bob');
  });

  test('syncMirroredNickname invalidates in-flight async saves so stale nickname cannot roll back memory state', () async {
    final inFlightSave = Completer<SessionPreferences>();
    final store = _OutOfOrderPreferencesStore(
      (_) => inFlightSave.future,
      initial: const SessionPreferences(nickname: 'OldNick'),
    );
    final container = ProviderContainer(
      overrides: [preferencesStoreProvider.overrideWithValue(store)],
    );
    addTearDown(container.dispose);

    final notifier = container.read(preferencesProvider.notifier);
    // Trigger an async persistence write carrying OldNick.
    notifier.setTheme(AppThemePreference.dark);
    // Rust mirrors a new active identity nickname before the disk save returns.
    notifier.syncMirroredNickname('MirroredNick');
    expect(container.read(preferencesProvider).nickname, 'MirroredNick');

    // The stale save resolves with OldNick: must NOT overwrite MirroredNick.
    inFlightSave.complete(
      const SessionPreferences(
        nickname: 'OldNick',
        theme: AppThemePreference.dark,
      ),
    );
    await Future<void>.delayed(Duration.zero);
    expect(container.read(preferencesProvider).nickname, 'MirroredNick');
    expect(container.read(preferencesProvider).theme, AppThemePreference.dark);
  });

  test('FFI preference save invokes a single async write and skips audio updates when only UI changes', () async {
    final ffiCalls = <({String uiJson, bool? noiseSuppression})>[];
    var persistedAudioNoise = true;
    final store = PreferencesStore.inMemory(
      preferences: const SessionPreferences(
        nickname: 'Tester',
        noiseSuppression: true,
      ),
      ffiSaver: ({required String uiJson, bool? noiseSuppression}) async {
        ffiCalls.add((uiJson: uiJson, noiseSuppression: noiseSuppression));
        if (noiseSuppression != null) {
          persistedAudioNoise = noiseSuppression;
        }
        final uiMap = jsonDecode(uiJson) as Map<String, Object?>;
        return jsonEncode({
          'ui': uiMap,
          'audio': {'noiseSuppression': persistedAudioNoise},
        });
      },
    );

    // UI-only change: single FFI call, noiseSuppression omitted (null).
    await store.save(store.current.copyWith(locale: 'en'));
    expect(ffiCalls, hasLength(1));
    expect(ffiCalls.single.noiseSuppression, isNull);

    // Noise suppression toggle: single FFI call carrying the new boolean.
    await store.save(store.current.copyWith(noiseSuppression: false));
    expect(ffiCalls, hasLength(2));
    expect(ffiCalls.last.noiseSuppression, isFalse);

    // Subsequent UI-only change: again omits audio write (null).
    await store.save(store.current.copyWith(closeToTray: false));
    expect(ffiCalls, hasLength(3));
    expect(ffiCalls.last.noiseSuppression, isNull);
  });

  test('collapsedChannels defaults empty, sanitizes malformed json, round-trips, and migrates across server rename', () async {
    const defaults = SessionPreferences(nickname: 'TreeUser');
    expect(defaults.collapsedChannels, isEmpty);
    expect(defaults.collapsedChannelsFor('srv-a:9987'), isEmpty);

    final parsed = SessionPreferences.fromJson(const <String, Object?>{
      'schemaVersion': 6,
      'ui': <String, Object?>{
        'nickname': 'TreeUser',
        'collapsedChannels': <String, Object?>{
          'srv-a:9987': <Object?>[10, 0, 5, 10, -3, 'bad'],
          '   ': <Object?>[1, 2],
          'srv-empty': <Object?>[0, -1],
          'srv-bad': 'not-a-list',
        },
      },
    });
    expect(parsed.collapsedChannelsFor('srv-a:9987'), equals({5, 10}));
    expect(parsed.collapsedChannels.containsKey('srv-empty'), isFalse);
    expect(parsed.collapsedChannels.containsKey('srv-bad'), isFalse);
    expect(
      parsed.toJson()['collapsedChannels'],
      equals({
        'srv-a:9987': [5, 10],
      }),
    );

    final directory = await Directory.systemTemp.createTemp(
      'flspeak-collapsed-channels-',
    );
    addTearDown(() => _deleteTempDir(directory));
    final path = '${directory.path}/preferences.json';
    final store = await PreferencesStore.load(path);
    final container = ProviderContainer(
      overrides: [preferencesStoreProvider.overrideWithValue(store)],
    );
    addTearDown(container.dispose);

    final controller = container.read(preferencesProvider.notifier);
    controller.toggleCollapsedChannel('srv-a:9987', 7);
    controller.setChannelCollapsed('srv-a:9987', 3, true);
    expect(
      container.read(preferencesProvider).collapsedChannelsFor('srv-a:9987'),
      equals({3, 7}),
    );

    controller.moveServerPreferences('srv-a:9987', 'srv-b:9999');
    expect(
      container.read(preferencesProvider).collapsedChannelsFor('srv-a:9987'),
      isEmpty,
    );
    expect(
      container.read(preferencesProvider).collapsedChannelsFor('srv-b:9999'),
      equals({3, 7}),
    );

    controller.toggleCollapsedChannel('srv-b:9999', 7);
    expect(
      container.read(preferencesProvider).collapsedChannelsFor('srv-b:9999'),
      equals({3}),
    );

    await store.flush();
    final reopened = await PreferencesStore.load(path);
    expect(reopened.current.collapsedChannelsFor('srv-b:9999'), equals({3}));
  });

  test('showServerQueryClients defaults false, serializes under showServerQueryClients, and persists', () async {
    const defaults = SessionPreferences(nickname: 'QueryPrefUser');
    expect(defaults.showServerQueryClients, isFalse);
    expect(defaults.toJson()['showServerQueryClients'], isFalse);

    expect(
      SessionPreferences.fromJson(const <String, Object?>{
        'nickname': 'LegacyUser',
      }).showServerQueryClients,
      isFalse,
    );
    expect(
      SessionPreferences.fromJson(const <String, Object?>{
        'ui': <String, Object?>{
          'nickname': 'EnabledUser',
          'showServerQueryClients': true,
        },
      }).showServerQueryClients,
      isTrue,
    );
    expect(
      SessionPreferences.fromJson(const <String, Object?>{
        'ui': <String, Object?>{
          'nickname': 'MalformedUser',
          'showServerQueryClients': 'yes',
        },
      }).showServerQueryClients,
      isFalse,
    );

    final directory = await Directory.systemTemp.createTemp('flspeak-show-sq-');
    addTearDown(() => _deleteTempDir(directory));
    final path = '${directory.path}/preferences.json';
    final store = await PreferencesStore.load(path);
    final container = ProviderContainer(
      overrides: [preferencesStoreProvider.overrideWithValue(store)],
    );
    addTearDown(container.dispose);

    expect(container.read(preferencesProvider).showServerQueryClients, isFalse);
    container
        .read(preferencesProvider.notifier)
        .setShowServerQueryClients(true);
    expect(container.read(preferencesProvider).showServerQueryClients, isTrue);

    await store.flush();
    final reopened = await PreferencesStore.load(path);
    expect(reopened.current.showServerQueryClients, isTrue);
  });
}

class _OutOfOrderPreferencesStore extends PreferencesStore {
  _OutOfOrderPreferencesStore(this._onSave, {SessionPreferences? initial})
    : super.inMemory(preferences: initial);

  final Future<SessionPreferences> Function(SessionPreferences) _onSave;

  @override
  Future<SessionPreferences> save(SessionPreferences preferences) =>
      _onSave(preferences);
}
