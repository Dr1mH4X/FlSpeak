import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flspeak/core/logging/log_export.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

int _crc32(Uint8List bytes) {
  var crc = 0xFFFFFFFF;
  for (final byte in bytes) {
    crc ^= byte;
    for (var bit = 0; bit < 8; bit++) {
      if ((crc & 1) != 0) {
        crc = (crc >>> 1) ^ 0xEDB88320;
      } else {
        crc = crc >>> 1;
      }
    }
  }
  return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}

Map<String, ({int method, int crc32, Uint8List data})> _readZipEntries(
  Uint8List zip,
) {
  final view = ByteData.sublistView(zip);
  var eocdOffset = -1;
  for (var i = zip.length - 22; i >= 0; i--) {
    if (view.getUint32(i, Endian.little) == 0x06054b50) {
      eocdOffset = i;
      break;
    }
  }
  if (eocdOffset < 0) {
    throw const FormatException('Missing EOCD signature');
  }

  final entryCount = view.getUint16(eocdOffset + 10, Endian.little);
  final centralOffset = view.getUint32(eocdOffset + 16, Endian.little);
  final entries = <String, ({int method, int crc32, Uint8List data})>{};
  var cursor = centralOffset;
  final rawInflate = ZLibCodec(raw: true);

  for (var i = 0; i < entryCount; i++) {
    expect(view.getUint32(cursor, Endian.little), equals(0x02014b50));
    final flags = view.getUint16(cursor + 8, Endian.little);
    expect(flags & 0x0800, equals(0x0800));
    final method = view.getUint16(cursor + 10, Endian.little);
    final crc = view.getUint32(cursor + 16, Endian.little);
    final compressedSize = view.getUint32(cursor + 20, Endian.little);
    final uncompressedSize = view.getUint32(cursor + 24, Endian.little);
    final nameLen = view.getUint16(cursor + 28, Endian.little);
    final extraLen = view.getUint16(cursor + 30, Endian.little);
    final commentLen = view.getUint16(cursor + 32, Endian.little);
    final localOffset = view.getUint32(cursor + 42, Endian.little);

    final name = utf8.decode(zip.sublist(cursor + 46, cursor + 46 + nameLen));
    cursor += 46 + nameLen + extraLen + commentLen;

    expect(view.getUint32(localOffset, Endian.little), equals(0x04034b50));
    final localMethod = view.getUint16(localOffset + 8, Endian.little);
    final localCrc = view.getUint32(localOffset + 14, Endian.little);
    final localCompressedSize = view.getUint32(localOffset + 18, Endian.little);
    final localUncompressedSize = view.getUint32(
      localOffset + 22,
      Endian.little,
    );
    final localNameLen = view.getUint16(localOffset + 26, Endian.little);
    final localExtraLen = view.getUint16(localOffset + 28, Endian.little);
    final dataStart = localOffset + 30 + localNameLen + localExtraLen;
    final payload = zip.sublist(dataStart, dataStart + localCompressedSize);

    expect(localMethod, equals(method));
    expect(localCrc, equals(crc));
    expect(localCompressedSize, equals(compressedSize));
    expect(localUncompressedSize, equals(uncompressedSize));

    final Uint8List raw = switch (method) {
      0 => payload,
      8 => Uint8List.fromList(rawInflate.decode(payload)),
      _ => throw FormatException('Unsupported compression method: $method'),
    };
    expect(raw.length, equals(uncompressedSize));
    expect(_crc32(raw), equals(crc));
    entries[name] = (method: method, crc32: crc, data: raw);
  }

  return entries;
}

void main() {
  late Directory rootDir;
  late Directory logDir;
  late Directory tempRoot;

  setUp(() async {
    rootDir = await Directory.systemTemp.createTemp('flspeak_log_export_test_');
    logDir = Directory(p.join(rootDir.path, 'logs'));
    tempRoot = Directory(p.join(rootDir.path, 'tmp'));
    await logDir.create(recursive: true);
    await tempRoot.create(recursive: true);
  });

  tearDown(() async {
    if (await rootDir.exists()) {
      await rootDir.delete(recursive: true);
    }
  });

  test('suggestedLogArchiveName uses UTC timestamp without colons', () {
    final name = suggestedLogArchiveName(
      DateTime.parse('2026-12-29T11:30:51+08:00'),
    );
    expect(name, equals('flspeak-logs-20261229-033051.zip'));
    expect(name, isNot(contains(':')));
  });

  test('returns empty without calling exportFile when no logs exist', () async {
    var called = false;
    final missingStatus = await exportLogArchive(
      logDir: Directory(p.join(rootDir.path, 'missing')),
      exportFile: (_, _) async {
        called = true;
        return true;
      },
      flushLogs: () async {},
      tempRootProvider: () async => tempRoot,
    );
    expect(missingStatus, equals(LogExportStatus.empty));
    expect(called, isFalse);

    await File(p.join(logDir.path, 'secrets.enc')).writeAsString('secret');
    await File(p.join(logDir.path, 'notes.txt')).writeAsString('ignored');
    await Directory(p.join(logDir.path, 'backend.2026-12-29.log')).create();

    final nonMatchingStatus = await exportLogArchive(
      logDir: logDir,
      exportFile: (_, _) async {
        called = true;
        return true;
      },
      flushLogs: () async {},
      tempRootProvider: () async => tempRoot,
    );
    expect(nonMatchingStatus, equals(LogExportStatus.empty));
    expect(called, isFalse);
    expect(tempRoot.listSync(), isEmpty);
  });

  test(
    'flushes logs, zips only matching regular log files, and cleans up',
    () async {
      final backendContent = List.filled(
        40,
        '{"level":"INFO","message":"connected","target":"session"}',
      ).join('\n');
      const frontendContent =
          '{"level":"WARN","message":"slow","target":"app"}';
      await File(p.join(logDir.path, 'backend.2026-12-29.log'))
          .writeAsString(backendContent);
      await File(p.join(logDir.path, 'frontend.2026-12-29.log'))
          .writeAsString(frontendContent);
      await File(p.join(logDir.path, 'dart.2026-12-20.log')).writeAsString('');
      await File(p.join(logDir.path, 'rust.2026-12-20.log'))
          .writeAsString('ok');
      await File(p.join(logDir.path, 'identity.json')).writeAsString('nope');
      final identitiesDir = await Directory(p.join(logDir.path, 'identities'))
          .create(recursive: true);
      await File(p.join(identitiesDir.path, 'index.json'))
          .writeAsString('{"activeIdentityId":"default"}');
      await File(p.join(identitiesDir.path, 'default.key'))
          .writeAsString('secret-private-key');

      final outsideSecret = File(p.join(rootDir.path, 'outside.log'));
      await outsideSecret.writeAsString('must-not-escape');
      if (!Platform.isWindows) {
        await Link(p.join(logDir.path, 'backend.2026-12-28.log'))
            .create(outsideSecret.path);
      }

      var flushed = false;
      String? exportedName;
      Uint8List? exportedBytes;
      String? capturedTempPath;

      final status = await exportLogArchive(
        logDir: logDir,
        flushLogs: () async {
          flushed = true;
          await File(p.join(logDir.path, 'frontend.2026-12-30.log'))
              .writeAsString('{"level":"INFO","message":"flushed"}');
        },
        tempRootProvider: () async => tempRoot,
        now: () => DateTime.utc(2026, 12, 29, 3, 30, 51),
        exportFile: (path, name) async {
          expect(flushed, isTrue);
          capturedTempPath = path;
          exportedName = name;
          exportedBytes = await File(path).readAsBytes();
          return true;
        },
      );

      expect(status, equals(LogExportStatus.exported));
      expect(exportedName, equals('flspeak-logs-20261229-033051.zip'));
      expect(exportedBytes, isNotNull);
      expect(File(capturedTempPath!).existsSync(), isFalse);
      expect(tempRoot.listSync(), isEmpty);

      final entries = _readZipEntries(exportedBytes!);
      expect(
        entries.keys.toList(),
        equals([
          'backend.2026-12-29.log',
          'dart.2026-12-20.log',
          'frontend.2026-12-29.log',
          'frontend.2026-12-30.log',
          'rust.2026-12-20.log',
        ]),
      );
      expect(entries['backend.2026-12-29.log']!.method, equals(8));
      expect(
        utf8.decode(entries['backend.2026-12-29.log']!.data),
        equals(backendContent),
      );
      expect(entries['dart.2026-12-20.log']!.method, equals(0));
      expect(entries['dart.2026-12-20.log']!.data, isEmpty);
      expect(
        utf8.decode(entries['frontend.2026-12-29.log']!.data),
        equals(frontendContent),
      );
      expect(
        utf8.decode(entries['frontend.2026-12-30.log']!.data),
        equals('{"level":"INFO","message":"flushed"}'),
      );
      expect(utf8.decode(entries['rust.2026-12-20.log']!.data), equals('ok'));
    },
  );

  test('returns cancelled and cleans temp dir on cancel or error', () async {
    await File(p.join(logDir.path, 'frontend.2026-12-29.log'))
        .writeAsString('log line');

    final cancelled = await exportLogArchive(
      logDir: logDir,
      flushLogs: () async {},
      tempRootProvider: () async => tempRoot,
      exportFile: (_, _) async => false,
    );
    expect(cancelled, equals(LogExportStatus.cancelled));
    expect(tempRoot.listSync(), isEmpty);

    await expectLater(
      exportLogArchive(
        logDir: logDir,
        flushLogs: () async {},
        tempRootProvider: () async => tempRoot,
        exportFile: (_, _) async =>
            throw const FileSystemException('disk full'),
      ),
      throwsA(isA<FileSystemException>()),
    );
    expect(tempRoot.listSync(), isEmpty);
  });

  test(
    'cleans up temp dir and skips exportFile when archive ends up empty',
    () async {
      await File(p.join(logDir.path, 'frontend.2026-12-29.log'))
          .writeAsString('transient');

      var exportCalled = false;
      Directory? createdTempDir;
      final status = await exportLogArchive(
        logDir: logDir,
        flushLogs: () async {},
        tempRootProvider: () async => tempRoot,
        writeArchive: (outputPath, sourcePaths) async {
          createdTempDir = File(outputPath).parent;
          expect(createdTempDir!.existsSync(), isTrue);
          expect(sourcePaths, hasLength(1));
          return 0;
        },
        exportFile: (_, _) async {
          exportCalled = true;
          return true;
        },
      );

      expect(status, equals(LogExportStatus.empty));
      expect(exportCalled, isFalse);
      expect(createdTempDir, isNotNull);
      expect(createdTempDir!.existsSync(), isFalse);
      expect(tempRoot.listSync(), isEmpty);
    },
  );

  test('writes standard IEEE CRC-32 check value in ZIP headers', () async {
    await File(p.join(logDir.path, 'frontend.2026-12-29.log'))
        .writeAsString('123456789');

    Uint8List? exportedBytes;
    final status = await exportLogArchive(
      logDir: logDir,
      flushLogs: () async {},
      tempRootProvider: () async => tempRoot,
      exportFile: (path, _) async {
        exportedBytes = await File(path).readAsBytes();
        return true;
      },
    );

    expect(status, equals(LogExportStatus.exported));
    final entries = _readZipEntries(exportedBytes!);
    final entry = entries['frontend.2026-12-29.log']!;
    expect(entry.crc32, equals(0xCBF43926));
    expect(utf8.decode(entry.data), equals('123456789'));
  });
}
