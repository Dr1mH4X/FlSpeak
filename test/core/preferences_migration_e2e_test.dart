import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flspeak/core/preferences.dart';

import 'hotkey_e2e_harness.dart';

void main() {
  group('Multi-action hotkey JSON persistence and legacy migration', () {
    test(
      'persists all five hotkey actions with single keys across store reload',
      () async {
        final path = await createTempPreferencesPath();
        final expectedHotkeys = <String, Object?>{
          HotkeyWireIds.toggleMic: bindingJson(LogicalKeyboardKey.keyM),
          HotkeyWireIds.toggleSpeaker: bindingJson(LogicalKeyboardKey.keyD),
          HotkeyWireIds.pushToTalk: bindingJson(LogicalKeyboardKey.space),
          HotkeyWireIds.toggleAway: bindingJson(LogicalKeyboardKey.keyL),
          HotkeyWireIds.toggleVoiceMode: bindingJson(LogicalKeyboardKey.f8),
        };
        await seedPreferencesJson(path, <String, Object?>{
          'schemaVersion': 5,
          'nickname': 'Alice',
          'hotkeys': expectedHotkeys,
        });

        final loaded = await PreferencesStore.load(path);
        await loaded.save(loaded.current);

        final reopened = await PreferencesStore.load(path);
        final diskJson = await readPreferencesJson(path);
        final persistedHotkeys = diskJson['hotkeys'];
        expect(
          persistedHotkeys,
          isA<Map<String, Object?>>(),
          reason: 'Disk JSON must retain the hotkeys map across reload',
        );
        expect(persistedHotkeys, equals(expectedHotkeys));
        expect(
          reopened.current.toJson()['hotkeys'],
          equals(expectedHotkeys),
          reason:
              'SessionPreferences serialization must preserve all 5 actions',
        );
      },
    );

    test('persists modifier bitmasks for ctrl, shift, alt, meta, and combined chords', () async {
      final path = await createTempPreferencesPath();
      final expectedHotkeys = <String, Object?>{
        HotkeyWireIds.toggleMic: bindingJson(
          LogicalKeyboardKey.keyM,
          modifiers: HotkeyModifierMasks.ctrl,
        ),
        HotkeyWireIds.toggleSpeaker: bindingJson(
          LogicalKeyboardKey.keyS,
          modifiers: HotkeyModifierMasks.shift,
        ),
        HotkeyWireIds.toggleAway: bindingJson(
          LogicalKeyboardKey.keyA,
          modifiers: HotkeyModifierMasks.alt,
        ),
        HotkeyWireIds.toggleVoiceMode: bindingJson(
          LogicalKeyboardKey.keyV,
          modifiers:
              HotkeyModifierMasks.meta |
              HotkeyModifierMasks.ctrl |
              HotkeyModifierMasks.shift,
        ),
      };
      await seedPreferencesJson(path, <String, Object?>{
        'schemaVersion': 5,
        'nickname': 'Alice',
        'hotkeys': expectedHotkeys,
      });

      final store = await PreferencesStore.load(path);
      await store.save(store.current);

      final diskJson = await readPreferencesJson(path);
      final hotkeys = diskJson['hotkeys'] as Map<String, Object?>?;
      expect(hotkeys, isNotNull);
      expect(
        (hotkeys![HotkeyWireIds.toggleMic] as Map)['modifiers'],
        HotkeyModifierMasks.ctrl,
      );
      expect(
        (hotkeys[HotkeyWireIds.toggleSpeaker] as Map)['modifiers'],
        HotkeyModifierMasks.shift,
      );
      expect(
        (hotkeys[HotkeyWireIds.toggleAway] as Map)['modifiers'],
        HotkeyModifierMasks.alt,
      );
      expect(
        (hotkeys[HotkeyWireIds.toggleVoiceMode] as Map)['modifiers'],
        HotkeyModifierMasks.meta |
            HotkeyModifierMasks.ctrl |
            HotkeyModifierMasks.shift,
      );
    });

    test('migrates legacy pttHotkey into pushToTalk with zero modifiers when hotkeys map is absent', () async {
      final path = await createTempPreferencesPath();
      final legacyKeyId = LogicalKeyboardKey.keyV.keyId;
      await seedPreferencesJson(path, <String, Object?>{
        'schemaVersion': 5,
        'nickname': 'LegacyUser',
        'pttHotkey': legacyKeyId,
      });

      final store = await PreferencesStore.load(path);
      expect(store.current.pttHotkey, legacyKeyId);

      await store.save(store.current);
      final diskJson = await readPreferencesJson(path);
      final hotkeys = diskJson['hotkeys'] as Map<String, Object?>?;
      expect(
        hotkeys,
        isNotNull,
        reason: 'Saving migrated preferences must write hotkeys map',
      );
      expect(
        hotkeys![HotkeyWireIds.pushToTalk],
        equals(<String, Object?>{'keyId': legacyKeyId, 'modifiers': 0}),
      );
    });

    test('clears an individual hotkey binding and preserves remaining actions on disk', () async {
      final path = await createTempPreferencesPath();
      await seedPreferencesJson(path, <String, Object?>{
        'schemaVersion': 5,
        'nickname': 'Alice',
        'hotkeys': <String, Object?>{
          HotkeyWireIds.toggleMic: bindingJson(
            LogicalKeyboardKey.keyM,
            modifiers: HotkeyModifierMasks.ctrl,
          ),
          HotkeyWireIds.pushToTalk: bindingJson(LogicalKeyboardKey.keyT),
          HotkeyWireIds.toggleAway: bindingJson(
            LogicalKeyboardKey.keyL,
            modifiers: HotkeyModifierMasks.alt,
          ),
        },
      });

      final initialStore = await PreferencesStore.load(path);
      final initialJson = initialStore.current.toJson();
      expect(
        (initialJson['hotkeys'] as Map).containsKey(HotkeyWireIds.pushToTalk),
        isTrue,
      );

      // Simulate clearing pushToTalk on disk and reloading/re-saving.
      final updatedPayload = Map<String, Object?>.from(initialJson);
      final updatedHotkeys = Map<String, Object?>.from(
        updatedPayload['hotkeys'] as Map<String, Object?>,
      )..remove(HotkeyWireIds.pushToTalk);
      updatedPayload['hotkeys'] = updatedHotkeys;
      updatedPayload['pttHotkey'] = null;

      final parsedAfterClear = SessionPreferences.fromJson(updatedPayload);
      await initialStore.save(parsedAfterClear);

      final diskJson = await readPreferencesJson(path);
      final hotkeys = diskJson['hotkeys'] as Map<String, Object?>;
      expect(hotkeys.containsKey(HotkeyWireIds.pushToTalk), isFalse);
      expect(
        hotkeys[HotkeyWireIds.toggleMic],
        equals(
          bindingJson(
            LogicalKeyboardKey.keyM,
            modifiers: HotkeyModifierMasks.ctrl,
          ),
        ),
      );
      expect(
        hotkeys[HotkeyWireIds.toggleAway],
        equals(
          bindingJson(
            LogicalKeyboardKey.keyL,
            modifiers: HotkeyModifierMasks.alt,
          ),
        ),
      );
    });

    test('preserves existing server profiles, streamViewerHeight, and custom fields during hotkey save', () async {
      final path = await createTempPreferencesPath();
      await seedPreferencesJson(path, <String, Object?>{
        'schema': 3,
        'schemaVersion': 5,
        'nickname': 'Alice',
        'streamViewerHeight': 360.0,
        'servers': <Object?>[
          <String, Object?>{
            'id': 'voice.example.org:9987',
            'label': 'Team Server',
            'host': 'voice.example.org',
            'port': 9987,
          },
        ],
        'hotkeys': <String, Object?>{
          HotkeyWireIds.toggleSpeaker: bindingJson(
            LogicalKeyboardKey.keyD,
            modifiers: HotkeyModifierMasks.ctrl | HotkeyModifierMasks.shift,
          ),
        },
      });

      final store = await PreferencesStore.load(path);
      await store.save(store.current.copyWith(nickname: 'AliceUpdated'));

      final diskJson = await readPreferencesJson(path);
      expect(diskJson['nickname'], 'AliceUpdated');
      expect(diskJson['streamViewerHeight'], 360.0);
      expect(diskJson['schema'], 3);
      expect(diskJson['servers'], isA<List<dynamic>>());
      expect(
        (diskJson['servers'] as List<dynamic>).single['label'],
        'Team Server',
      );
      expect(
        (diskJson['hotkeys'] as Map)[HotkeyWireIds.toggleSpeaker],
        equals(
          bindingJson(
            LogicalKeyboardKey.keyD,
            modifiers: HotkeyModifierMasks.ctrl | HotkeyModifierMasks.shift,
          ),
        ),
      );
    });

    test('round-trips nested ui and audio preferences format while preserving multi-action hotkeys', () async {
      final nestedInput = <String, Object?>{
        'ui': <String, Object?>{
          'schemaVersion': 5,
          'nickname': 'NestedUser',
          'pttHotkey': LogicalKeyboardKey.keyB.keyId,
          'hotkeys': <String, Object?>{
            HotkeyWireIds.toggleMic: bindingJson(
              LogicalKeyboardKey.keyM,
              modifiers: HotkeyModifierMasks.meta,
            ),
            HotkeyWireIds.toggleVoiceMode: bindingJson(
              LogicalKeyboardKey.f9,
              modifiers: HotkeyModifierMasks.alt,
            ),
          },
        },
        'audio': <String, Object?>{'noiseSuppression': false},
      };

      final prefs = SessionPreferences.fromJson(nestedInput);
      final serialized = prefs.toJson();
      final hotkeys = serialized['hotkeys'] as Map<String, Object?>?;
      expect(prefs.nickname, 'NestedUser');
      expect(prefs.noiseSuppression, isFalse);
      expect(hotkeys, isNotNull);
      expect(
        hotkeys![HotkeyWireIds.toggleMic],
        equals(
          bindingJson(
            LogicalKeyboardKey.keyM,
            modifiers: HotkeyModifierMasks.meta,
          ),
        ),
      );
      expect(
        hotkeys[HotkeyWireIds.toggleVoiceMode],
        equals(
          bindingJson(
            LogicalKeyboardKey.f9,
            modifiers: HotkeyModifierMasks.alt,
          ),
        ),
      );
      expect(
        hotkeys[HotkeyWireIds.pushToTalk],
        equals(bindingJson(LogicalKeyboardKey.keyB)),
      );
    });
  });

  group(
    'Hotkey persistence boundaries, corruption recovery, and atomicity',
    () {
      test('explicit hotkeys pushToTalk binding takes precedence over legacy pttHotkey', () {
        final prefs = SessionPreferences.fromJson(<String, Object?>{
          'nickname': 'DualFieldUser',
          'pttHotkey': LogicalKeyboardKey.keyA.keyId,
          'hotkeys': <String, Object?>{
            HotkeyWireIds.pushToTalk: bindingJson(LogicalKeyboardKey.keyP),
          },
        });

        final serialized = prefs.toJson();
        final hotkeys = serialized['hotkeys'] as Map<String, Object?>?;
        expect(hotkeys, isNotNull);
        expect(
          hotkeys![HotkeyWireIds.pushToTalk],
          equals(bindingJson(LogicalKeyboardKey.keyP)),
        );
      });

      test('tolerates null or missing hotkeys field and initializes empty bindings cleanly', () {
        final missing = SessionPreferences.fromJson(const <String, Object?>{
          'nickname': 'Minimal',
        });
        final explicitNull = SessionPreferences.fromJson(
          const <String, Object?>{'nickname': 'Minimal', 'hotkeys': null},
        );

        expect(missing.toJson()['hotkeys'], equals(const <String, Object?>{}));
        expect(
          explicitNull.toJson()['hotkeys'],
          equals(const <String, Object?>{}),
        );
      });

      test('ignores malformed, non-map, or unknown action entries in hotkeys without crashing', () {
        final prefs = SessionPreferences.fromJson(<String, Object?>{
          'nickname': 'Tolerant',
          'hotkeys': <String, Object?>{
            'unknownAction': bindingJson(LogicalKeyboardKey.keyQ),
            HotkeyWireIds.toggleMic: 'not-a-map',
            HotkeyWireIds.toggleSpeaker: 12345,
            HotkeyWireIds.toggleAway: bindingJson(
              LogicalKeyboardKey.keyL,
              modifiers: HotkeyModifierMasks.ctrl,
            ),
          },
        });

        final hotkeys = prefs.toJson()['hotkeys'] as Map<String, Object?>?;
        expect(hotkeys, isNotNull);
        expect(hotkeys!.containsKey('unknownAction'), isFalse);
        expect(hotkeys.containsKey(HotkeyWireIds.toggleMic), isFalse);
        expect(hotkeys.containsKey(HotkeyWireIds.toggleSpeaker), isFalse);
        expect(
          hotkeys[HotkeyWireIds.toggleAway],
          equals(
            bindingJson(
              LogicalKeyboardKey.keyL,
              modifiers: HotkeyModifierMasks.ctrl,
            ),
          ),
        );
      });

      test('drops hotkey entries with invalid keyId or modifiers, defaults null modifiers to 0, and masks unknown bits', () {
        final prefs = SessionPreferences.fromJson(<String, Object?>{
          'nickname': 'MaskSanitizer',
          'hotkeys': <String, Object?>{
            HotkeyWireIds.toggleMic: <String, Object?>{
              'keyId': 'bad-key-id',
              'modifiers': 1,
            },
            HotkeyWireIds.toggleSpeaker: <String, Object?>{'modifiers': 2},
            HotkeyWireIds.pushToTalk: <String, Object?>{
              'keyId': LogicalKeyboardKey.keyP.keyId,
              'modifiers': 'bad-mod',
            },
            HotkeyWireIds.toggleAway: <String, Object?>{
              'keyId': LogicalKeyboardKey.keyK.keyId,
              'modifiers': null,
            },
            HotkeyWireIds.toggleVoiceMode: <String, Object?>{
              'keyId': LogicalKeyboardKey.keyF.keyId,
              // Includes out-of-range bits beyond ctrl|shift|alt|meta (0x0F).
              'modifiers': 0xFF,
            },
          },
        });

        final hotkeys = prefs.toJson()['hotkeys'] as Map<String, Object?>?;
        expect(hotkeys, isNotNull);
        expect(hotkeys!.containsKey(HotkeyWireIds.toggleMic), isFalse);
        expect(hotkeys.containsKey(HotkeyWireIds.toggleSpeaker), isFalse);
        expect(hotkeys.containsKey(HotkeyWireIds.pushToTalk), isFalse);
        expect(
          hotkeys[HotkeyWireIds.toggleAway],
          equals(bindingJson(LogicalKeyboardKey.keyK, modifiers: 0)),
        );
        final voiceModeMods =
            (hotkeys[HotkeyWireIds.toggleVoiceMode] as Map)['modifiers'] as int;
        expect(
          voiceModeMods & ~0x0F,
          0,
          reason: 'Out-of-range modifier bits must be masked out',
        );
      });

      test('legacy pttHotkey with non-integer value is safely ignored during migration', () {
        final prefs = SessionPreferences.fromJson(const <String, Object?>{
          'nickname': 'BadLegacy',
          'pttHotkey': 'KeyV',
        });

        expect(prefs.pttHotkey, isNull);
        final hotkeys = prefs.toJson()['hotkeys'] as Map<String, Object?>?;
        expect(hotkeys, isNotNull);
        expect(hotkeys!.containsKey(HotkeyWireIds.pushToTalk), isFalse);
      });

      test('concurrent hotkey preference saves serialize atomically without leaving temporary files', () async {
        final path = await createTempPreferencesPath();
        final store = await PreferencesStore.load(path);
        final keys = <LogicalKeyboardKey>[
          LogicalKeyboardKey.keyA,
          LogicalKeyboardKey.keyB,
          LogicalKeyboardKey.keyC,
          LogicalKeyboardKey.keyD,
          LogicalKeyboardKey.keyE,
        ];

        await Future.wait(<Future<SessionPreferences>>[
          for (var i = 0; i < 20; i++)
            store.save(
              SessionPreferences.fromJson(<String, Object?>{
                'nickname': 'Concurrent-$i',
                'hotkeys': <String, Object?>{
                  HotkeyWireIds.toggleMic: bindingJson(
                    keys[i % keys.length],
                    modifiers: HotkeyModifierMasks.ctrl,
                  ),
                },
              }),
            ),
        ]);

        final diskJson = await readPreferencesJson(path);
        expect(diskJson['nickname'], 'Concurrent-19');
        expect(
          (diskJson['hotkeys'] as Map)[HotkeyWireIds.toggleMic],
          equals(
            bindingJson(
              keys[19 % keys.length],
              modifiers: HotkeyModifierMasks.ctrl,
            ),
          ),
        );
        expect(await File('$path.tmp').exists(), isFalse);
      });
    },
  );
}
