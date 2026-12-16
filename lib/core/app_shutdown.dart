import 'package:flspeak_ffi/flspeak_ffi.dart';

import 'logging/logger.dart';
import 'preferences.dart';

/// 退出或视图分离前的统一收尾：先排空偏好写入，按需停止后端持久化会话，再关闭日志管道。
///
/// 顺序不可颠倒——偏好写入与会话收尾的诊断须在日志管道关闭前落盘。
Future<void> shutdownAppPipelines(
  PreferencesStore store, {
  bool shutdownBackend = true,
  Future<void> Function()? shutdownSession,
  Future<void> Function()? shutdownRustLogging,
}) async {
  logInfo(
    shutdownBackend ? 'App exit requested' : 'App view detached',
    target: 'app',
    fields: {'shutdown_backend': shutdownBackend},
  );
  await store.flush();
  try {
    if (shutdownBackend) {
      if (shutdownSession != null) {
        await shutdownSession();
      } else if (isRustLibInitialized) {
        await shutdownPersistentSession();
      }
    }
  } finally {
    await shutdownLoggingPipeline(
      shutdownRust: shutdownBackend,
      shutdownRustLogging: shutdownRustLogging,
    );
  }
}
