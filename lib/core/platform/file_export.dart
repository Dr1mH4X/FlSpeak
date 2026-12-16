import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../logging/logger.dart';

final fileExportProvider = Provider<Future<bool> Function(String, String)>(
  (ref) => exportDownloadedFile,
);

Future<bool> exportDownloadedFile(String path, String name) async {
  var operation = 'saveDownload';
  try {
    if (Platform.isAndroid) {
      return await const MethodChannel('flspeak/files').invokeMethod<String>(
            'saveDownload',
            {'path': path, 'name': name},
          ) !=
          null;
    }
    operation = 'getSaveLocation';
    final location = await getSaveLocation(suggestedName: name);
    if (location == null) return false;
    operation = 'saveTo';
    await XFile(path).saveTo(location.path);
    return true;
  } on Object catch (e, st) {
    logWarn(
      'file export failed',
      target: 'app',
      fields: <String, dynamic>{
        'operation': operation,
        'error_type': e.runtimeType.toString(),
        if (e is PlatformException) 'code': e.code,
        if (e is PlatformException) 'message': e.message,
      },
      stackTrace: st,
    );
    rethrow;
  }
}
