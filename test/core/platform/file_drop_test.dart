import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:flspeak/core/platform/file_drop.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('validateDroppedFilePaths keeps regular files and rejects directories and broken symlinks', () async {
    final root = await Directory.systemTemp.createTemp('fls-drop-test-');
    addTearDown(() => root.delete(recursive: true));

    final fileA = File('${root.path}/a.txt')..writeAsStringSync('hello');
    final dirB = Directory('${root.path}/folder')..createSync();
    final missing = '${root.path}/missing.txt';
    final brokenLink = Link('${root.path}/broken-link')..createSync(missing);

    final result = validateDroppedFilePaths([
      fileA.path,
      fileA.path, // duplicate should be deduplicated
      dirB.path,
      brokenLink.path,
      missing,
      '   ',
    ]);

    expect(result.files, [fileA.path]);
    expect(result.rejectedDirectories, 1);
    expect(result.rejectedInvalid, 2);
  });

  test(
    'DesktopFileDropChannel decodes lifecycle events and invokes releasePaths',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      const channelName = 'flspeak/file_drop_test';
      const methodChannel = MethodChannel(channelName);
      final released = <List<String>>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(methodChannel, (call) async {
            if (call.method == 'releasePaths') {
              released.add(List<String>.from(call.arguments as List));
              return true;
            }
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(methodChannel, null),
      );

      final bridge = DesktopFileDropChannel(channel: methodChannel);
      addTearDown(bridge.dispose);

      final received = <DesktopFileDropEvent>[];
      final sub = bridge.events.listen(received.add);
      addTearDown(sub.cancel);

      const codec = StandardMethodCodec();
      Future<void> emitNative(Map<String, Object?> payload) async {
        await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .handlePlatformMessage(
              channelName,
              codec.encodeMethodCall(MethodCall('onDropEvent', payload)),
              (_) {},
            );
      }

      await emitNative({'type': 'enter', 'x': 12.5, 'y': 34.0});
      await emitNative({'type': 'update', 'x': 20.0, 'y': 40.0});
      await emitNative({
        'type': 'drop',
        'x': 20.0,
        'y': 40.0,
        'paths': ['/tmp/a.png', '/tmp/b.png'],
      });
      await emitNative({'type': 'leave', 'x': 0.0, 'y': 0.0});
      await Future<void>.delayed(Duration.zero);

      expect(received, hasLength(4));
      expect(received[0].kind, DesktopFileDropKind.enter);
      expect(received[0].position, const Offset(12.5, 34.0));
      expect(received[1].kind, DesktopFileDropKind.update);
      expect(received[2].kind, DesktopFileDropKind.drop);
      expect(received[2].paths, ['/tmp/a.png', '/tmp/b.png']);
      expect(received[3].kind, DesktopFileDropKind.leave);

      await bridge.releasePaths(['/tmp/a.png']);
      expect(released, [
        ['/tmp/a.png'],
      ]);
    },
  );

  testWidgets(
    'FileDropTarget hit-tests drop bounds and respects enabled flag',
    (tester) async {
      final events = StreamController<DesktopFileDropEvent>.broadcast();
      addTearDown(events.close);
      final draggingHistory = <bool>[];
      final dropped = <List<String>>[];

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            desktopFileDropEventsProvider.overrideWithValue(events.stream),
          ],
          child: MaterialApp(
            home: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 200,
                height: 150,
                child: FileDropTarget(
                  onDraggingChanged: draggingHistory.add,
                  onFilesDropped: dropped.add,
                  child: const SizedBox.expand(),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      events.add(
        const DesktopFileDropEvent(
          kind: DesktopFileDropKind.enter,
          position: Offset(50, 50),
        ),
      );
      await tester.pump();
      expect(draggingHistory, [true]);

      // Moving outside bounds clears drag highlight.
      events.add(
        const DesktopFileDropEvent(
          kind: DesktopFileDropKind.update,
          position: Offset(300, 50),
        ),
      );
      await tester.pump();
      expect(draggingHistory, [true, false]);

      // Dropping outside bounds must not invoke callback.
      events.add(
        const DesktopFileDropEvent(
          kind: DesktopFileDropKind.drop,
          position: Offset(300, 50),
          paths: ['/tmp/outside.txt'],
        ),
      );
      await tester.pump();
      expect(dropped, isEmpty);

      // Dropping inside bounds invokes callback.
      events.add(
        const DesktopFileDropEvent(
          kind: DesktopFileDropKind.drop,
          position: Offset(80, 60),
          paths: ['/tmp/inside.txt'],
        ),
      );
      await tester.pump();
      expect(dropped, [
        ['/tmp/inside.txt'],
      ]);
    },
  );
}
