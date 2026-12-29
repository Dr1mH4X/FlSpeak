import 'dart:async';
import 'dart:io';

import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart'
    hide FilledButton, LinearProgressIndicator, TextField;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import 'package:flspeak/core/models.dart';
import 'package:flspeak/core/notices.dart';
import 'package:flspeak/core/platform/file_drop.dart';
import 'package:flspeak/core/platform/file_export.dart';
import 'package:flspeak/core/providers.dart';
import 'package:flspeak/features/workspace/widgets/channel_files_pane.dart';
import 'package:flspeak/l10n/app_localizations.dart';
import 'package:flspeak/localization.dart';
import 'package:flspeak/widgets/prism.dart';

final _zh = lookupAppLocalizations(const Locale('zh'));
final _en = lookupAppLocalizations(const Locale('en'));

Widget _wrapPrism(BuildContext context, Widget? child) =>
    PrismRootScope(brightness: Brightness.light, child: child!);

const _fullAccess = ChannelFileAccessView(
  supportsCreateDirectory: true,
  canBrowse: true,
  canUpload: true,
  canDownload: true,
  canCreateDirectory: true,
  canRename: true,
  canDelete: true,
);

class _Core extends Fake implements CoreSession {
  ChannelFileAccessView fileAccess = _fullAccess;
  final paths = <String>[];
  final createdDirs = <String>[];
  final uploads = <({String localPath, String remotePath, bool overwrite})>[];
  final renames = <({String oldPath, String newPath, bool isDirectory})>[];
  final deletes = <({String path, bool isDirectory})>[];
  final cancelledTransfers = <int>[];
  final eventsController = StreamController<CoreEvent>.broadcast();
  DirectorySummaryView inspectSummary = const DirectorySummaryView(
    fileCount: 3,
    totalBytes: 4096,
    isS3: true,
  );
  bool requirePassword = true;
  int nextTransferId = 10;

  @override
  Stream<CoreEvent> events() => eventsController.stream;

  @override
  Future<List<ServerProfileView>> listServers() async => const [];

  @override
  Future<List<ServerIconView>> listServerIcons() async => const [];

  @override
  Future<IdentityListView> listIdentities() async =>
      const IdentityListView(activeIdentityId: '', identities: []);

  @override
  Future<ChannelFileAccessView> channelFileAccess({
    required int channelId,
  }) async => fileAccess;

  @override
  Future<List<ChannelFileView>> listFiles({
    required int channelId,
    required String path,
    String? password,
  }) async {
    expect(channelId, 5);
    paths.add(path);
    if (requirePassword && password != 'secret') {
      throw const CoreError.channelPasswordRequired(
        message: 'password required',
      );
    }
    return path == '/'
        ? const [
            ChannelFileView(
              name: 'folder',
              path: '/folder',
              directory: true,
              size: 0,
            ),
            ChannelFileView(
              name: 'fixture.txt',
              path: '/fixture.txt',
              directory: false,
              size: 5,
            ),
            ChannelFileView(
              name: 'notes.md',
              path: '/notes.md',
              directory: false,
              size: 1536,
            ),
            ChannelFileView(
              name: 'recording.ogg',
              path: '/recording.ogg',
              directory: false,
              size: 2621440,
            ),
            ChannelFileView(
              name: 'archive.tar.gz',
              path: '/archive.tar.gz',
              directory: false,
              size: 1610612736,
            ),
          ]
        : [];
  }

  @override
  Future<int> uploadFile({
    required String localPath,
    required String remotePath,
    required int channelId,
    String? password,
    required bool overwrite,
  }) async {
    uploads.add((
      localPath: localPath,
      remotePath: remotePath,
      overwrite: overwrite,
    ));
    final id = nextTransferId++;
    eventsController.add(
      CoreEvent.transferStarted(
        id: id,
        direction: CoreTransferDirection.upload,
        remotePath: remotePath,
        total: 100,
      ),
    );
    return id;
  }

  @override
  Future<void> cancelTransfer({required int id}) async {
    cancelledTransfers.add(id);
    eventsController.add(CoreEvent.transferFinished(id: id, cancelled: true));
  }

  @override
  Future<void> createDirectory({
    required int channelId,
    required String path,
    String? password,
  }) async {
    createdDirs.add(path);
  }

  @override
  Future<DirectorySummaryView> inspectDirectory({
    required int channelId,
    required String path,
    String? password,
  }) async => inspectSummary;

  @override
  Future<BatchFileOperationView> renameFile({
    required int channelId,
    required String oldPath,
    required String newPath,
    required bool isDirectory,
    String? password,
  }) async {
    renames.add((oldPath: oldPath, newPath: newPath, isDirectory: isDirectory));
    return const BatchFileOperationView(succeeded: 1);
  }

  @override
  Future<BatchFileOperationView> deleteFile({
    required int channelId,
    required String path,
    required bool isDirectory,
    String? password,
  }) async {
    deletes.add((path: path, isDirectory: isDirectory));
    return const BatchFileOperationView(succeeded: 3);
  }
}

class _Controller extends SessionController {
  final started = Completer<void>();
  final release = Completer<void>();

  @override
  SessionView build() => const SessionView(
    state: CoreSessionState.connected(clientId: 1, channelId: 5),
  );

  @override
  Future<bool> downloadChannelFile(
    int channelId,
    String path,
    String localPath, {
    String? password,
    ValueChanged<int>? onStarted,
  }) async {
    expect(channelId, 5);
    expect(path, '/fixture.txt');
    expect(password, 'secret');
    started.complete();
    await release.future;
    await File(localPath).writeAsString('hello');
    return true;
  }
}

class _LiveSessionController extends SessionController {
  @override
  SessionView build() {
    final base = super.build();
    return base.copyWith(
      state: const CoreSessionState.connected(clientId: 1, channelId: 5),
      activeServerId: 'srv-1',
      connectionEpoch: 1,
    );
  }
}

class _Paths extends PathProviderPlatform {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getTemporaryPath() async => path;
}

class _PendingFiles extends Fake implements CoreSession {
  final replies = <Completer<List<ChannelFileView>>>[];

  @override
  Future<ChannelFileAccessView> channelFileAccess({
    required int channelId,
  }) async => _fullAccess;

  @override
  Future<List<ChannelFileView>> listFiles({
    required int channelId,
    required String path,
    String? password,
  }) {
    final reply = Completer<List<ChannelFileView>>();
    replies.add(reply);
    return reply.future;
  }
}

class _FakeDropChannel extends DesktopFileDropChannel {
  final controller = StreamController<DesktopFileDropEvent>.broadcast();
  final released = <List<String>>[];

  @override
  Stream<DesktopFileDropEvent> get events => controller.stream;

  @override
  Future<void> releasePaths(List<String> paths) async {
    released.add(List<String>.of(paths));
  }

  @override
  void dispose() {
    controller.close();
    super.dispose();
  }
}

void main() {
  for (final staleError in [false, true]) {
    testWidgets(
      'latest file listing owns data and loading state, stale error=$staleError',
      (tester) async {
        final core = _PendingFiles();
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              coreSessionProvider.overrideWithValue(core),
              sessionViewProvider.overrideWith(_Controller.new),
            ],
            child: const MaterialApp(
              locale: Locale('zh'),
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              builder: _wrapPrism,
              home: Scaffold(body: ChannelFilesPane(channelId: 5)),
            ),
          ),
        );
        await tester.pump();
        core.replies[0].completeError(
          const CoreError.channelPasswordRequired(message: 'password'),
        );
        await tester.pump();
        await tester.enterText(find.byType(TextField), 'first');
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pump();
        await tester.enterText(find.byType(TextField), 'second');
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pump();
        expect(core.replies, hasLength(3));
        core.replies[2].complete(const [
          ChannelFileView(
            name: 'latest.txt',
            path: '/latest.txt',
            directory: false,
            size: 1,
          ),
        ]);
        await tester.pump();
        if (staleError) {
          core.replies[1].completeError(
            const CoreError.channelPasswordRequired(
              message: 'obsolete password',
            ),
          );
        } else {
          core.replies[1].complete(const [
            ChannelFileView(
              name: 'old.txt',
              path: '/old.txt',
              directory: false,
              size: 1,
            ),
          ]);
        }
        await tester.pumpAndSettle();
        expect(find.text('latest.txt'), findsOneWidget);
        expect(find.text('old.txt'), findsNothing);
        expect(find.byType(TextField), findsNothing);
      },
    );
  }

  testWidgets(
    'password-protected file list browses folders and exports verified bytes',
    (tester) async {
      final root = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('fls-file-ui-'),
      ))!;
      addTearDown(() => tester.runAsync(() => root.delete(recursive: true)));
      final previous = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _Paths(root.path);
      addTearDown(() => PathProviderPlatform.instance = previous);
      final core = _Core();
      addTearDown(core.eventsController.close);
      var exported = false;
      final controller = _Controller();
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          sessionViewProvider.overrideWith(() => controller),
          fileExportProvider.overrideWithValue((path, name) async {
            expect(name, 'fixture.txt');
            expect(await File(path).readAsString(), 'hello');
            exported = true;
            return true;
          }),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            locale: Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: _wrapPrism,
            home: Scaffold(body: ChannelFilesPane(channelId: 5)),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(_zh.channelPasswordTitle), findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey('file-password-field')),
        'secret',
      );
      await tester.tap(find.byKey(const ValueKey('file-unlock-button')));
      await tester.pumpAndSettle();
      expect(find.text('fixture.txt'), findsOneWidget);
      expect(find.text('5 B'), findsOneWidget);
      expect(find.text('1.5 KiB'), findsOneWidget);
      expect(find.text('2.5 MiB'), findsOneWidget);
      expect(find.text('1.5 GiB'), findsOneWidget);
      await tester.tap(find.text('folder'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('file-list-empty')), findsOneWidget);
      await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
      await tester.pumpAndSettle();
      expect(find.text('fixture.txt'), findsOneWidget);
      await tester.tap(
        find.descendant(
          of: find.ancestor(
            of: find.text('fixture.txt'),
            matching: find.byType(ContextMenuRegion),
          ),
          matching: find.byIcon(Icons.download_rounded),
        ),
      );
      for (
        var attempt = 0;
        attempt < 50 && !controller.started.isCompleted;
        attempt++
      ) {
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
      }
      expect(controller.started.isCompleted, isTrue);
      // Switching away and back must preserve the active download state.
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            locale: Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: _wrapPrism,
            home: Scaffold(body: ChannelFilesPane(channelId: 5)),
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      controller.release.complete();
      for (var attempt = 0; attempt < 30; attempt++) {
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        final remaining = await tester.runAsync(() => root.list().toList());
        if (exported && remaining!.isEmpty) {
          break;
        }
      }
      await tester.pumpAndSettle();
      expect(exported, isTrue);
      expect(core.paths, ['/', '/', '/folder', '/', '/']);
      final files = await tester.runAsync(() => root.list().toList());
      expect(files, isEmpty);
    },
  );

  testWidgets(
    'upload prompts overwrite, streams isolated progress without rebuilding file rows, and supports cancel',
    (tester) async {
      final core = _Core()..requirePassword = false;
      addTearDown(core.eventsController.close);

      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          sessionViewProvider.overrideWith(_LiveSessionController.new),
          channelFilePickerProvider.overrideWithValue(
            () async => ['/tmp/fixture.txt'],
          ),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            locale: Locale('en'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: _wrapPrism,
            home: Scaffold(body: ChannelFilesPane(channelId: 5)),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Tapping upload for existing filename prompts overwrite confirmation.
      await tester.tap(find.byIcon(Icons.upload_file_rounded));
      await tester.pumpAndSettle();
      expect(find.text(_en.fileOverwriteTitle), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('file-overwrite-confirm')));
      await tester.pump();
      await tester.pump();
      expect(core.uploads, hasLength(1));
      expect(core.uploads.single.overwrite, isTrue);
      expect(find.byIcon(Icons.close_rounded), findsOneWidget);

      // Stream 15 progress ticks -> file list row widgets stay identical and their
      // render objects are never recreated by isolated progress updates.
      final fixtureRow = find.ancestor(
        of: find.text('fixture.txt'),
        matching: find.byType(ListRow),
      );
      final rowElement = tester.element(fixtureRow);
      final rowWidget = rowElement.widget;
      final rowRenderObject = rowElement.renderObject;
      for (var i = 1; i <= 15; i++) {
        core.eventsController.add(
          CoreEvent.transferProgress(id: 10, transferred: i * 5, total: 100),
        );
        await tester.pump();
        final currentElement = tester.element(fixtureRow);
        expect(currentElement, same(rowElement));
        expect(currentElement.widget, same(rowWidget));
        expect(currentElement.renderObject, same(rowRenderObject));
      }
      expect(find.text('75 B / 100 B'), findsOneWidget);

      // Cancel active upload.
      await tester.tap(find.byIcon(Icons.close_rounded));
      await tester.pumpAndSettle();
      expect(core.cancelledTransfers, [10]);
      expect(find.byIcon(Icons.close_rounded), findsNothing);
    },
  );

  testWidgets(
    'desktop drag-and-drop filters folders, uploads regular files, and releases paths',
    (tester) async {
      final root = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('fls-dnd-pane-'),
      ))!;
      addTearDown(() => tester.runAsync(() => root.delete(recursive: true)));
      final file = File('${root.path}/drop.bin')..writeAsBytesSync([1, 2, 3]);
      final folder = Directory('${root.path}/sub')..createSync();

      final core = _Core()..requirePassword = false;
      addTearDown(core.eventsController.close);
      final dropChannel = _FakeDropChannel();
      addTearDown(dropChannel.dispose);

      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          sessionViewProvider.overrideWith(_LiveSessionController.new),
          desktopFileDropChannelProvider.overrideWithValue(dropChannel),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            locale: Locale('en'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: _wrapPrism,
            home: Scaffold(body: ChannelFilesPane(channelId: 5)),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final listCenter = tester.getCenter(find.byType(PrismListView));
      dropChannel.controller.add(
        DesktopFileDropEvent(
          kind: DesktopFileDropKind.enter,
          position: listCenter,
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(find.byKey(const ValueKey('file-drop-hint')), findsOneWidget);

      dropChannel.controller.add(
        DesktopFileDropEvent(
          kind: DesktopFileDropKind.drop,
          position: listCenter,
          paths: [file.path, folder.path],
        ),
      );
      await tester.pump();
      await tester.pump();

      expect(core.uploads, hasLength(1));
      expect(core.uploads.single.remotePath, '/drop.bin');
      core.eventsController.add(const CoreEvent.transferFinished(id: 10));
      await tester.pumpAndSettle();

      expect(dropChannel.released, [
        [file.path, folder.path],
      ]);
      expect(
        container
            .read(noticeCenterProvider)
            .any((n) => n.message == _en.fileDropDirectoriesUnsupported(1)),
        isTrue,
      );
    },
  );

  testWidgets(
    'permission-gated folder creation, S3 empty-folder notice, rename, and directory delete pre-count',
    (tester) async {
      final core = _Core()..requirePassword = false;
      addTearDown(core.eventsController.close);

      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          sessionViewProvider.overrideWith(_LiveSessionController.new),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            locale: Locale('en'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: _wrapPrism,
            home: Scaffold(body: ChannelFilesPane(channelId: 5)),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Create directory in TS3 mode.
      await tester.tap(find.byIcon(Icons.create_new_folder_outlined));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('file-name-field')),
        'docs',
      );
      await tester.tap(find.byKey(const ValueKey('file-name-confirm')));
      await tester.pumpAndSettle();
      expect(core.createdDirs, ['/docs']);

      // Open overflow menu on folder -> Delete shows pre-counted summary (3 files, 4.0 KiB).
      final folderRow = find.ancestor(
        of: find.text('folder'),
        matching: find.byType(ContextMenuRegion),
      );
      await tester.tap(
        find.descendant(
          of: folderRow,
          matching: find.byIcon(Icons.more_horiz_rounded),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(_en.fileDelete));
      await tester.pumpAndSettle();
      expect(find.text(_en.fileDeleteDirBody(3, '4.0 KiB')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('file-delete-confirm')));
      await tester.pumpAndSettle();
      expect(core.deletes, [(path: '/folder', isDirectory: true)]);

      // Rename file via overflow menu.
      final fileRow = find.ancestor(
        of: find.text('fixture.txt'),
        matching: find.byType(ContextMenuRegion),
      );
      await tester.tap(
        find.descendant(
          of: fileRow,
          matching: find.byIcon(Icons.more_horiz_rounded),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(_en.fileRename));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('file-name-field')),
        'renamed.txt',
      );
      await tester.tap(find.byKey(const ValueKey('file-name-confirm')));
      await tester.pumpAndSettle();
      expect(core.renames, [
        (oldPath: '/fixture.txt', newPath: '/renamed.txt', isDirectory: false),
      ]);

      // Switch to S3 capabilities (supportsCreateDirectory = false) -> tapping New Folder explains S3 limit.
      core.fileAccess = const ChannelFileAccessView(
        supportsCreateDirectory: false,
        canBrowse: true,
        canUpload: true,
        canDownload: true,
        canCreateDirectory: false,
        canRename: true,
        canDelete: true,
      );
      container.invalidate(channelFileAccessProvider(5));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.create_new_folder_outlined));
      await tester.pumpAndSettle();
      expect(
        container
            .read(noticeCenterProvider)
            .any((n) => n.message == _en.fileNewFolderUnsupported),
        isTrue,
      );
    },
  );
}
