import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:talker/talker.dart';

import 'json_lines_file_observer.dart';

/// 纯文本控制台日志格式化器，不绘制边框或分隔线。
class PlainLoggerFormatter implements LoggerFormatter {
  const PlainLoggerFormatter();

  @override
  String fmt(LogDetails details, TalkerLoggerSettings settings) {
    final msg = details.message?.toString() ?? '';
    if (!settings.enableColors) {
      return msg;
    }
    return msg.split('\n').map(details.pen.write).join('\n');
  }
}

Talker _createTalker({
  required bool useConsoleLogs,
  TalkerObserver? observer,
}) => Talker(
  logger: TalkerLogger(formatter: const PlainLoggerFormatter()),
  settings: TalkerSettings(
    useConsoleLogs: useConsoleLogs,
    maxHistoryItems: 1000,
  ),
  observer: observer,
);

/// 生产路径在 `initLoggingPipeline` 里替换成带文件观察器的实例；
/// 测试与初始化前的日志落在这个不写盘的控制台实例上。
Talker talker = _createTalker(useConsoleLogs: false);

JsonLinesFileObserver? _fileObserver;
String? _observerLogDir;
LogLevel? _observerMinimumLevel;
DateTime Function()? _observerNow;

class LoggingSetup {
  const LoggingSetup({required this.logDir, this.error});

  final Directory? logDir;
  final Object? error;
}

/// 日志目录与 `preferences.json` 同级，设置页展示的就是这个路径。
Directory logDirectoryFor(String storePath) =>
    Directory(p.join(p.dirname(storePath), 'logs'));

Future<Directory> resolveLogDirectory() async {
  final support = await getApplicationSupportDirectory();
  return Directory(p.join(support.path, 'logs'));
}

/// 初始化日志管道。任何一步失败都退回控制台日志并继续启动，
/// 失败原因交给启动提示与设置页处理。
Future<LoggingSetup> initLoggingPipeline({
  Directory? overrideLogDir,
  Future<void> Function(String logDir)? initRust,
  DateTime Function()? now,
  LogLevel? minimumLevel,
}) async {
  Directory? logDir;
  Object? error;

  try {
    logDir = overrideLogDir ?? await resolveLogDirectory();
  } catch (e) {
    error = e;
  }

  JsonLinesFileObserver? observer;
  if (logDir != null) {
    try {
      await logDir.create(recursive: true);
      observer = JsonLinesFileObserver(
        logDir.path,
        minimumLevel:
            minimumLevel ?? (kDebugMode ? LogLevel.debug : LogLevel.info),
        now: now,
      );
      unawaited(observer.pruneNow());
    } catch (e) {
      error ??= e;
      logDir = null;
    }
  }

  if (observer != null) {
    try {
      final dir = logDir!;
      if (initRust != null) {
        await initRust(dir.path);
      } else if (isRustLibInitialized) {
        await initLogging(logDir: dir.path);
      }
    } catch (e) {
      // Rust 文件日志不可用时，Dart 侧仍写自己的文件。
      error ??= e;
    }
  }

  final previous = _fileObserver;
  _fileObserver = observer;
  if (observer != null && logDir != null) {
    _observerLogDir = logDir.path;
    _observerMinimumLevel = observer.minimumLevel;
    _observerNow = now;
  } else {
    _observerLogDir = null;
    _observerMinimumLevel = null;
    _observerNow = null;
  }
  if (previous != null) {
    await previous.dispose();
  }

  talker = _createTalker(useConsoleLogs: kDebugMode, observer: observer);

  return LoggingSetup(logDir: logDir, error: error);
}

/// 运行期热切换前端日志筛选等级。
void setFrontendLogLevel(LogLevel level) {
  _observerMinimumLevel = level;
  _fileObserver?.minimumLevel = level;
}

/// 同步前后端日志等级；测试可通过 [setRust] 注入替代的后端回调。
Future<void> syncLogLevel(
  LogLevel level, {
  required String rustLevelId,
  Future<void> Function(String level)? setRust,
}) async {
  setFrontendLogLevel(level);
  try {
    if (setRust != null) {
      await setRust(rustLevelId);
    } else if (isRustLibInitialized) {
      await setLogLevel(level: rustLevelId);
    }
  } on Object catch (error) {
    logError('failed to sync backend log level', error: error);
  }
}

/// 仅关闭前端文件日志观察器并记住目录与等级，供引擎卸载拒绝时恢复；绝不关闭 Rust 后端日志。
Future<void> closeFrontendLoggingObserver() async {
  final observer = _fileObserver;
  _fileObserver = null;
  if (observer != null) {
    _observerLogDir = observer.logDir;
    _observerMinimumLevel = observer.minimumLevel;
  }
  talker = _createTalker(useConsoleLogs: kDebugMode);
  if (observer != null) {
    try {
      await observer.dispose();
    } catch (e) {
      debugPrint('flush log failed: $e');
    }
  }
}

/// 原生拒绝卸载引擎时重新挂载前端文件日志观察器。
Future<void> reopenFrontendLoggingObserver() async {
  if (_fileObserver != null) {
    return;
  }
  final logDir = _observerLogDir;
  if (logDir == null) {
    return;
  }
  try {
    await Directory(logDir).create(recursive: true);
    final observer = JsonLinesFileObserver(
      logDir,
      minimumLevel:
          _observerMinimumLevel ??
          (kDebugMode ? LogLevel.debug : LogLevel.info),
      now: _observerNow,
    );
    unawaited(observer.pruneNow());
    _fileObserver = observer;
    talker = _createTalker(useConsoleLogs: kDebugMode, observer: observer);
  } catch (e) {
    debugPrint('reopen log failed: $e');
  }
}

/// 退出前把队列写完；无头卸载路径只关前端文件观察器，显式退出才关闭 Rust 后端日志。
Future<void> shutdownLoggingPipeline({
  bool shutdownRust = true,
  Future<void> Function()? shutdownRustLogging,
}) async {
  await closeFrontendLoggingObserver();
  if (!shutdownRust) {
    return;
  }
  _observerLogDir = null;
  _observerMinimumLevel = null;
  _observerNow = null;

  try {
    if (shutdownRustLogging != null) {
      await shutdownRustLogging();
    } else if (isRustLibInitialized) {
      await shutdownLogging();
    }
  } catch (e) {
    debugPrint('shutdown logging failed: $e');
  }
}

void logDebug(
  String message, {
  String target = 'app',
  Map<String, dynamic>? fields,
  Object? error,
  StackTrace? stackTrace,
}) {
  _log(message, LogLevel.debug, target, fields, error, stackTrace);
}

void logInfo(
  String message, {
  String target = 'app',
  Map<String, dynamic>? fields,
  Object? error,
  StackTrace? stackTrace,
}) {
  _log(message, LogLevel.info, target, fields, error, stackTrace);
}

void logWarn(
  String message, {
  String target = 'app',
  Map<String, dynamic>? fields,
  Object? error,
  StackTrace? stackTrace,
}) {
  _log(message, LogLevel.warning, target, fields, error, stackTrace);
}

void logError(
  String message, {
  String target = 'app',
  Map<String, dynamic>? fields,
  Object? error,
  StackTrace? stackTrace,
}) {
  _log(message, LogLevel.error, target, fields, error, stackTrace);
}

void _log(
  String message,
  LogLevel level,
  String target,
  Map<String, dynamic>? fields,
  Object? error,
  StackTrace? stackTrace,
) {
  talker.logCustom(
    StructuredTalkerLog(
      message,
      fields: fields,
      logLevel: level,
      exception: error,
      stackTrace: stackTrace,
      title: target,
    ),
  );
}
