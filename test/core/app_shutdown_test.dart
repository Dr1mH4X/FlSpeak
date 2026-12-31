import 'dart:convert';
import 'dart:io';

import 'package:flspeak/core/app_shutdown.dart';
import 'package:flspeak/core/logging/logger.dart';
import 'package:flspeak/core/preferences.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:talker/talker.dart';

class _RecordingPreferencesStore extends PreferencesStore {
  _RecordingPreferencesStore() : super.inMemory();

  int flushCalls = 0;

  @override
  Future<void> flush() {
    flushCalls++;
    return super.flush();
  }
}

List<File> _frontendLogFiles(Directory dir) => dir
    .listSync()
    .whereType<File>()
    .where((file) => p.basename(file.path).startsWith('frontend.'))
    .toList();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('flspeak_app_shutdown_');
  });

  tearDown(() async {
    debugDefaultTargetPlatformOverride = null;
    await shutdownLoggingPipeline();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test(
    'Android shutdown skips persistent session and Rust logging shutdown while flushing preferences and frontend logs',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;

      await initLoggingPipeline(
        overrideLogDir: tempDir,
        minimumLevel: LogLevel.info,
        initRust: (_) async {},
      );
      final store = _RecordingPreferencesStore();
      final events = <String>[];

      logInfo('before-android-detach', target: 'app');
      await shutdownAppPipelines(
        store,
        shutdownBackend: true,
        shutdownSession: () async => events.add('shutdownSession'),
        shutdownRustLogging: () async => events.add('shutdownRustLogging'),
      );

      expect(store.flushCalls, 1);
      expect(events, isEmpty);

      final files = _frontendLogFiles(tempDir);
      expect(files, isNotEmpty);
      final contentBeforeReopen = files.single.readAsStringSync();
      final linesBeforeReopen = contentBeforeReopen
          .split('\n')
          .where((line) => line.trim().isNotEmpty)
          .map((line) => jsonDecode(line) as Map<String, dynamic>)
          .toList();
      expect(
        linesBeforeReopen.any(
          (entry) => entry['message'] == 'before-android-detach',
        ),
        isTrue,
      );
      expect(
        linesBeforeReopen.any(
          (entry) =>
              entry['message'] == 'App view detached' &&
              entry['shutdown_backend'] == false,
        ),
        isTrue,
      );

      // Observer metadata was preserved so frontend logging can reopen in the same process.
      await reopenFrontendLoggingObserver();
      logInfo('after-android-reopen', target: 'app');
      await flushFrontendLogs();
      expect(
        files.single.readAsStringSync(),
        contains('after-android-reopen'),
      );
    },
  );

  test(
    'desktop exit flushes preferences and shuts down session before Rust logging',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;

      await initLoggingPipeline(
        overrideLogDir: tempDir,
        minimumLevel: LogLevel.info,
        initRust: (_) async {},
      );
      final store = _RecordingPreferencesStore();
      final events = <String>[];

      await shutdownAppPipelines(
        store,
        shutdownBackend: true,
        shutdownSession: () async => events.add('shutdownSession'),
        shutdownRustLogging: () async => events.add('shutdownRustLogging'),
      );

      expect(store.flushCalls, 1);
      expect(events, equals(['shutdownSession', 'shutdownRustLogging']));
    },
  );

  test(
    'desktop exit still shuts down Rust logging when session shutdown throws',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;

      await initLoggingPipeline(
        overrideLogDir: tempDir,
        minimumLevel: LogLevel.info,
        initRust: (_) async {},
      );
      final store = _RecordingPreferencesStore();
      var rustShutdownCalled = false;

      await expectLater(
        () => shutdownAppPipelines(
          store,
          shutdownBackend: true,
          shutdownSession: () async => throw StateError('session boom'),
          shutdownRustLogging: () async {
            rustShutdownCalled = true;
          },
        ),
        throwsStateError,
      );

      expect(store.flushCalls, 1);
      expect(rustShutdownCalled, isTrue);
    },
  );

  test(
    'desktop headless unload skips persistent session and Rust logging shutdown',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;

      await initLoggingPipeline(
        overrideLogDir: tempDir,
        minimumLevel: LogLevel.info,
        initRust: (_) async {},
      );
      final store = _RecordingPreferencesStore();
      final events = <String>[];

      await shutdownAppPipelines(
        store,
        shutdownBackend: false,
        shutdownSession: () async => events.add('shutdownSession'),
        shutdownRustLogging: () async => events.add('shutdownRustLogging'),
      );

      expect(store.flushCalls, 1);
      expect(events, isEmpty);
    },
  );
}
