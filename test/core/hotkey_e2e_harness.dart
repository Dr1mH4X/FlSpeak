import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart'
    show
        TargetPlatform,
        debugDefaultTargetPlatformOverride,
        defaultTargetPlatform;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:material_ui/material_ui.dart'
    hide
        ButtonStyle,
        FilledButton,
        IconButton,
        OutlinedButton,
        PopupMenuItem,
        Switch,
        TextButton;

import 'package:flspeak/app.dart';
import 'package:flspeak/core/models.dart';
import 'package:flspeak/core/preferences.dart';
import 'package:flspeak/core/providers.dart';
import 'package:flspeak/features/settings/settings_page.dart';
import 'package:flspeak/features/settings/widgets/settings_section.dart';
import 'package:flspeak/l10n/app_localizations.dart';
import 'package:flspeak/localization.dart';
import 'package:flspeak/router.dart';
import 'package:flspeak/theme/app_theme.dart';
import 'package:flspeak/widgets/prism.dart';

/// Canonical wire IDs for the five supported hotkey actions.
abstract final class HotkeyWireIds {
  static const String toggleMic = 'toggleMic';
  static const String toggleSpeaker = 'toggleSpeaker';
  static const String pushToTalk = 'pushToTalk';
  static const String toggleAway = 'toggleAway';
  static const String toggleVoiceMode = 'toggleVoiceMode';
  static const String disconnect = 'disconnect';
  static const String toggleScreenShare = 'toggleScreenShare';

  static const List<String> all = <String>[
    toggleMic,
    toggleSpeaker,
    pushToTalk,
    toggleAway,
    toggleVoiceMode,
    disconnect,
    toggleScreenShare,
  ];
}

/// Modifier bitmask constants matching HotkeyModifiers.
abstract final class HotkeyModifierMasks {
  static const int none = 0;
  static const int ctrl = 1 << 0;
  static const int shift = 1 << 1;
  static const int alt = 1 << 2;
  static const int meta = 1 << 3;
}

/// Maps [TargetPlatform] to the simulator platform keymap name used by
/// `WidgetTester.sendKey*Event`.
String keySimulatorPlatformFor(TargetPlatform platform) => switch (platform) {
  TargetPlatform.macOS => 'macos',
  TargetPlatform.windows => 'windows',
  TargetPlatform.linux => 'linux',
  TargetPlatform.android => 'android',
  TargetPlatform.iOS => 'ios',
  TargetPlatform.fuchsia => 'fuchsia',
};

/// Overrides `defaultTargetPlatform` for the active test and restores it on teardown.
TargetPlatform useTestPlatform(TargetPlatform platform) {
  debugDefaultTargetPlatformOverride = platform;
  addTearDown(() => debugDefaultTargetPlatformOverride = null);
  return platform;
}

class E2eCoreSession extends Fake implements CoreSession {
  E2eCoreSession({AudioDevicesView? devices})
    : _devices = devices ?? const AudioDevicesView(inputs: [], outputs: []);

  final AudioDevicesView _devices;

  @override
  Future<AudioDevicesView> listAudioDevices() async => _devices;
}

class E2eSessionController extends SessionController {
  E2eSessionController({
    this.initialConnected = true,
    this.initialPttMode = true,
    this.initialMuted = false,
    this.initialDeafened = false,
    this.initialAway = false,
  });

  final bool initialConnected;
  final bool initialPttMode;
  final bool initialMuted;
  final bool initialDeafened;
  final bool initialAway;

  final List<String> actionLog = <String>[];
  final List<bool> pttPresses = <bool>[];
  final List<bool> rawPttActiveCalls = <bool>[];
  int setMutedCalls = 0;
  int setDeafenedCalls = 0;
  int setAwayCalls = 0;
  int setPttModeCalls = 0;
  int setPttActiveCalls = 0;

  @override
  SessionView build() => SessionView(
    state: initialConnected
        ? const CoreSessionState.connected(clientId: 1, channelId: 5)
        : const CoreSessionState.disconnected(),
    pttMode: initialPttMode,
    muted: initialMuted,
    deafened: initialDeafened,
    away: initialAway,
  );

  void setConnected(bool connected) {
    state = state.copyWith(
      state: connected
          ? const CoreSessionState.connected(clientId: 1, channelId: 5)
          : const CoreSessionState.disconnected(),
    );
  }

  @override
  Future<void> setMuted(bool muted) async {
    setMutedCalls++;
    actionLog.add('muted:$muted');
    state = state.copyWith(muted: muted);
  }

  @override
  Future<void> setDeafened(bool deafened) async {
    setDeafenedCalls++;
    actionLog.add('deafened:$deafened');
    state = state.copyWith(deafened: deafened);
  }

  @override
  Future<void> setAway(bool away) async {
    setAwayCalls++;
    actionLog.add('away:$away');
    state = state.copyWith(away: away);
  }

  @override
  Future<void> setPttMode(bool enabled) async {
    setPttModeCalls++;
    actionLog.add('pttMode:$enabled');
    state = state.copyWith(pttMode: enabled);
  }

  @override
  Future<void> setPttActive(bool active) async {
    rawPttActiveCalls.add(active);
    setPttActiveCalls++;
    pttPresses.add(active);
    actionLog.add('pttActive:$active');
    if (active && (!state.connected || !state.pttMode)) {
      return;
    }
    state = state.copyWith(selfSpeaking: active);
  }
}

typedef SyncResultBuilder = Map<String, Object?> Function(
  String id,
  int code,
  int modifiers,
);

class MockGlobalHotkeyChannel {
  MockGlobalHotkeyChannel({
    SyncResultBuilder? syncResultBuilder,
    this.requestPermissionResult = false,
    this.openPermissionSettingsResult = true,
  }) : syncResultBuilder = syncResultBuilder ?? _alwaysRegistered;

  static const MethodChannel channel = MethodChannel('flspeak/global_hotkey');

  SyncResultBuilder syncResultBuilder;
  bool requestPermissionResult;
  bool openPermissionSettingsResult;

  /// Optional custom handler for `syncBindings` to support async/late responses.
  Future<Object?> Function(List<Map<String, Object?>> bindings)?
  customSyncHandler;

  final List<MethodCall> calls = <MethodCall>[];
  final List<List<Map<String, Object?>>> syncBindingsCalls =
      <List<Map<String, Object?>>>[];
  int unregisterAllCount = 0;
  int requestPermissionCount = 0;
  int openPermissionSettingsCount = 0;

  static Map<String, Object?> _alwaysRegistered(
    String id,
    int code,
    int modifiers,
  ) => <String, Object?>{'ok': true, 'reason': 'registered', 'code': null};

  void install() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          switch (call.method) {
            case 'syncBindings':
              final rawList = call.arguments as List<dynamic>? ?? const [];
              final parsed = <Map<String, Object?>>[
                for (final item in rawList)
                  if (item is Map) item.cast<String, Object?>(),
              ];
              syncBindingsCalls.add(parsed);
              if (customSyncHandler != null) {
                return customSyncHandler!(parsed);
              }
              return <String, Object?>{
                for (final entry in parsed)
                  if (entry['id'] is String)
                    entry['id'] as String: syncResultBuilder(
                      entry['id'] as String,
                      (entry['code'] as int?) ?? 0,
                      (entry['modifiers'] as int?) ?? 0,
                    ),
              };
            case 'unregisterAll':
              unregisterAllCount++;
              return null;
            case 'requestPermission':
              requestPermissionCount++;
              return requestPermissionResult;
            case 'openPermissionSettings':
              openPermissionSettingsCount++;
              return openPermissionSettingsResult;
            default:
              return null;
          }
        });
    addTearDown(uninstall);
  }

  void uninstall() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  }

  Map<String, Map<String, Object?>>? latestSyncedBindingsById() {
    if (syncBindingsCalls.isEmpty) {
      return null;
    }
    final last = syncBindingsCalls.last;
    return <String, Map<String, Object?>>{
      for (final item in last)
        if (item['id'] is String) item['id'] as String: item,
    };
  }

  Future<void> sendNativeKeyDown(WidgetTester tester, String wireId) async {
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      channel.name,
      const StandardMethodCodec().encodeMethodCall(
        MethodCall('onKeyDown', <String, Object?>{'id': wireId}),
      ),
      (_) {},
    );
  }

  Future<void> sendNativeKeyUp(WidgetTester tester, String wireId) async {
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      channel.name,
      const StandardMethodCodec().encodeMethodCall(
        MethodCall('onKeyUp', <String, Object?>{'id': wireId}),
      ),
      (_) {},
    );
  }
}

class _SyncFilePreferencesStore extends PreferencesStore {
  _SyncFilePreferencesStore(this._filePath, SessionPreferences initial)
    : _current = initial,
      super.inMemory(preferences: initial);

  final String _filePath;
  SessionPreferences _current;

  @override
  String? get path => _filePath;

  @override
  SessionPreferences get current => _current;

  static _SyncFilePreferencesStore loadSync(String path) {
    try {
      final file = File(path);
      if (file.existsSync()) {
        final decoded = jsonDecode(file.readAsStringSync());
        if (decoded is Map) {
          return _SyncFilePreferencesStore(
            path,
            SessionPreferences.fromJson(decoded.cast<String, Object?>()),
          );
        }
      }
    } catch (_) {}
    return _SyncFilePreferencesStore(
      path,
      const SessionPreferences(nickname: SessionPreferences.fallbackNickname),
    );
  }

  @override
  Future<SessionPreferences> save(SessionPreferences preferences) async {
    final trimmed = preferences.nickname.trim();
    final normalizedNickname = trimmed.isEmpty
        ? SessionPreferences.fallbackNickname
        : trimmed;
    final normalized = preferences.copyWith(nickname: normalizedNickname);
    final file = File(_filePath);
    file.parent.createSync(recursive: true);

    Map<String, Object?> existing = {};
    if (file.existsSync()) {
      try {
        final decoded = jsonDecode(file.readAsStringSync());
        if (decoded is Map) {
          existing = decoded.cast<String, Object?>();
        }
      } catch (_) {}
    }

    final serialized = normalized.toJson();
    final payload = Map<String, Object?>.from(existing);
    if (payload['ui'] is Map) {
      final uiFields = Map<String, Object?>.from(serialized)
        ..remove('schemaVersion');
      final uiPayload = Map<String, Object?>.from(
        (payload['ui'] as Map).cast<String, Object?>(),
      )..addAll(uiFields);
      payload['ui'] = uiPayload;
      if (serialized.containsKey('schemaVersion')) {
        payload['schemaVersion'] = serialized['schemaVersion'];
      }
    } else {
      payload.addAll(serialized);
    }
    final audioPayload = payload['audio'] is Map
        ? Map<String, Object?>.from(
            (payload['audio'] as Map).cast<String, Object?>(),
          )
        : <String, Object?>{};
    audioPayload['noiseSuppression'] = normalized.noiseSuppression;
    payload['audio'] = audioPayload;

    final temporary = File('$_filePath.tmp');
    temporary.writeAsStringSync(jsonEncode(payload), flush: true);
    temporary.renameSync(_filePath);
    _current = normalized;
    return _current;
  }
}

Future<String> createTempPreferencesPath() async {
  final dir = Directory.systemTemp.createTempSync('flspeak-e2e-');
  addTearDown(() {
    if (dir.existsSync()) {
      dir.deleteSync(recursive: true);
    }
  });
  return '${dir.path}/preferences.json';
}

Future<void> seedPreferencesJson(
  String path,
  Map<String, Object?> payload,
) async {
  final file = File(path);
  file.parent.createSync(recursive: true);
  file.writeAsStringSync(jsonEncode(payload), flush: true);
}

Future<Map<String, Object?>> readPreferencesJson(String path) async {
  final file = File(path);
  final raw = file.readAsStringSync();
  return (jsonDecode(raw) as Map).cast<String, Object?>();
}

Map<String, Object?> bindingJson(
  LogicalKeyboardKey key, {
  int modifiers = HotkeyModifierMasks.none,
}) => <String, Object?>{'keyId': key.keyId, 'modifiers': modifiers};

Future<(ProviderContainer, String)> mountE2eApp(
  WidgetTester tester, {
  required E2eSessionController controller,
  Map<String, Object?>? seedJson,
  String locale = 'zh',
  String nickname = 'TestUser',
}) async {
  final path = await createTempPreferencesPath();
  if (seedJson != null) {
    final merged = <String, Object?>{
      'schemaVersion': 5,
      'nickname': nickname,
      'locale': locale,
      ...seedJson,
    };
    await seedPreferencesJson(path, merged);
  } else {
    await seedPreferencesJson(path, <String, Object?>{
      'schemaVersion': 5,
      'nickname': nickname,
      'locale': locale,
    });
  }
  final store = _SyncFilePreferencesStore.loadSync(path);
  final container = ProviderContainer(
    overrides: [
      coreSessionProvider.overrideWithValue(E2eCoreSession()),
      storePathProvider.overrideWithValue(path),
      sessionViewProvider.overrideWith(() => controller),
      preferencesStoreProvider.overrideWithValue(store),
      appVersionProvider.overrideWithValue('0.1.0'),
      startupUpdateCheckEnabledProvider.overrideWithValue(false),
    ],
  );
  addTearDown(container.dispose);

  await tester.pumpWidget(
    UncontrolledProviderScope(container: container, child: const TsClientApp()),
  );
  await tester.pumpAndSettle();
  addTearDown(() async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  return (container, path);
}

Future<(ProviderContainer, String)> mountE2eSettingsPage(
  WidgetTester tester, {
  required E2eSessionController controller,
  Map<String, Object?>? seedJson,
  String locale = 'zh',
  String nickname = 'TestUser',
}) async {
  final path = await createTempPreferencesPath();
  await seedPreferencesJson(path, <String, Object?>{
    'schemaVersion': 5,
    'nickname': nickname,
    'locale': locale,
    ...?seedJson,
  });
  final store = _SyncFilePreferencesStore.loadSync(path);
  final container = ProviderContainer(
    overrides: [
      coreSessionProvider.overrideWithValue(E2eCoreSession()),
      storePathProvider.overrideWithValue(path),
      sessionViewProvider.overrideWith(() => controller),
      preferencesStoreProvider.overrideWithValue(store),
      appVersionProvider.overrideWithValue('0.1.0'),
      startupUpdateCheckEnabledProvider.overrideWithValue(false),
    ],
  );
  addTearDown(container.dispose);

  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildAppTheme(Brightness.light),
        locale: Locale(locale),
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) =>
            PrismRootScope(brightness: Brightness.light, child: child!),
        home: const SettingsPage(),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return (container, path);
}

Future<void> openSettingsFromApp(
  WidgetTester tester,
  ProviderContainer container,
) async {
  container.read(routerProvider).go(AppRoutes.settings);
  await tester.pumpAndSettle();
}

Future<void> navigateToGeneralSettings(WidgetTester tester) async {
  final tile = find.widgetWithText(SettingsTile, '通用');
  expect(tile, findsOneWidget);
  await tester.ensureVisible(tile);
  await tester.tap(tile);
  await tester.pumpAndSettle();
}

Future<void> navigateToHotkeysSettings(WidgetTester tester) async {
  final tile = find.widgetWithText(SettingsTile, '快捷键');
  expect(
    tile,
    findsOneWidget,
    reason: 'Level 2 General settings must contain Hotkeys entry',
  );
  await tester.ensureVisible(tile);
  await tester.tap(tile);
  await tester.pumpAndSettle();
}

Future<void> navigateToVoiceSettings(WidgetTester tester) async {
  final tile = find.widgetWithText(SettingsTile, '语音');
  expect(tile, findsOneWidget);
  await tester.ensureVisible(tile);
  await tester.tap(tile);
  await tester.pumpAndSettle();
}

/// Finds the `SettingsTile` on the Level 3 Hotkeys page corresponding to [wireId].
Finder findHotkeyTileOnHotkeysPage(WidgetTester tester, String wireId) {
  final candidates = switch (wireId) {
    HotkeyWireIds.toggleMic => const <String>['开关麦克风快捷键', '开关麦克风', '麦克风静音'],
    HotkeyWireIds.toggleSpeaker => const <String>['开关扬声器快捷键', '开关扬声器', '扬声器静音'],
    HotkeyWireIds.pushToTalk => const <String>['按住说话快捷键', '按住说话'],
    HotkeyWireIds.toggleAway => const <String>[
      '切换离开快捷键',
      '切换「离开」状态',
      '切换离开状态',
      '离开状态',
      '切换离开',
    ],
    HotkeyWireIds.toggleVoiceMode => const <String>[
      '切换发言模式快捷键',
      '切换发言模式',
      '发言模式',
    ],
    HotkeyWireIds.disconnect => const <String>['断开连接'],
    HotkeyWireIds.toggleScreenShare => const <String>['开关屏幕共享'],
    _ => const <String>[],
  };

  for (final exact in candidates) {
    final finder = find.widgetWithText(SettingsTile, exact);
    if (finder.evaluate().isNotEmpty) {
      return finder;
    }
  }

  // Fallback keyword match across visible SettingsTile titles.
  return find.byWidgetPredicate((widget) {
    if (widget is! SettingsTile) {
      return false;
    }
    final title = widget.title;
    return switch (wireId) {
      HotkeyWireIds.toggleMic => title.contains('麦克风'),
      HotkeyWireIds.toggleSpeaker => title.contains('扬声器'),
      HotkeyWireIds.pushToTalk => title.contains('按住说话'),
      HotkeyWireIds.toggleAway => title.contains('离开'),
      HotkeyWireIds.toggleVoiceMode =>
        title.contains('模式') || title.contains('自由发言'),
      _ => false,
    };
  });
}

SettingsTile readTile(WidgetTester tester, Finder finder) {
  expect(finder, findsOneWidget);
  return tester.widget<SettingsTile>(finder);
}

Future<void> sendKeyChord(
  WidgetTester tester, {
  List<LogicalKeyboardKey> modifiers = const <LogicalKeyboardKey>[],
  required LogicalKeyboardKey key,
  String? platform,
}) async {
  final simulatorPlatform =
      platform ?? keySimulatorPlatformFor(defaultTargetPlatform);
  for (final mod in modifiers) {
    await tester.sendKeyDownEvent(mod, platform: simulatorPlatform);
  }
  await tester.sendKeyDownEvent(key, platform: simulatorPlatform);
  await tester.pump();
  await tester.sendKeyUpEvent(key, platform: simulatorPlatform);
  for (final mod in modifiers.reversed) {
    await tester.sendKeyUpEvent(mod, platform: simulatorPlatform);
  }
  await tester.pumpAndSettle();
}

Future<void> sendPlatformKeyDown(
  WidgetTester tester,
  LogicalKeyboardKey key, {
  String? platform,
}) => tester.sendKeyDownEvent(
  key,
  platform: platform ?? keySimulatorPlatformFor(defaultTargetPlatform),
);

Future<void> sendPlatformKeyUp(
  WidgetTester tester,
  LogicalKeyboardKey key, {
  String? platform,
}) => tester.sendKeyUpEvent(
  key,
  platform: platform ?? keySimulatorPlatformFor(defaultTargetPlatform),
);

Future<void> sendPlatformKeyRepeat(
  WidgetTester tester,
  LogicalKeyboardKey key, {
  String? platform,
}) => tester.sendKeyRepeatEvent(
  key,
  platform: platform ?? keySimulatorPlatformFor(defaultTargetPlatform),
);

Future<void> sendPlatformKeyEvent(
  WidgetTester tester,
  LogicalKeyboardKey key, {
  String? platform,
}) => tester.sendKeyEvent(
  key,
  platform: platform ?? keySimulatorPlatformFor(defaultTargetPlatform),
);

Future<void> bindHotkeyViaModal(
  WidgetTester tester,
  Finder tileFinder, {
  List<LogicalKeyboardKey> modifiers = const <LogicalKeyboardKey>[],
  required LogicalKeyboardKey key,
}) async {
  await tester.ensureVisible(tileFinder);
  await tester.tap(tileFinder);
  await tester.pumpAndSettle();
  expect(
    find.text('录制快捷键'),
    findsOneWidget,
    reason: 'Tapping hotkey row must open the hotkey recorder modal',
  );
  await sendKeyChord(tester, modifiers: modifiers, key: key);
}

Future<void> clearHotkeyViaModal(WidgetTester tester, Finder tileFinder) async {
  await tester.ensureVisible(tileFinder);
  await tester.tap(tileFinder);
  await tester.pumpAndSettle();
  final clearBtn = find.text('清除');
  expect(
    clearBtn,
    findsOneWidget,
    reason: 'Bound hotkey recorder modal must provide a Clear action',
  );
  await tester.tap(clearBtn);
  await tester.pumpAndSettle();
}

Set<String> snapshotRecorderModalTexts(WidgetTester tester) {
  final modalScope = find.ancestor(
    of: find.text('录制快捷键'),
    matching: find.byType(SurfaceScope),
  );
  expect(modalScope, findsWidgets);
  final texts = find.descendant(
    of: modalScope.first,
    matching: find.byType(Text),
  );
  return <String>{
    for (final widget in tester.widgetList<Text>(texts))
      if ((widget.data ?? '').trim().isNotEmpty) widget.data!.trim(),
  };
}

void expectRecorderErrorFeedback(
  WidgetTester tester, {
  required Set<String> baselineTexts,
  required String reason,
}) {
  final currentTexts = snapshotRecorderModalTexts(tester);
  final addedTexts = currentTexts.difference(baselineTexts);
  final feedbackPattern = RegExp(
    r'不支持|冲突|单键|仅支持|不能|不可|无效|已绑定|已被|占用|换一个|请换|修饰|组合',
  );
  expect(
    addedTexts.any(feedbackPattern.hasMatch),
    isTrue,
    reason: '$reason (added modal texts: $addedTexts)',
  );
}
