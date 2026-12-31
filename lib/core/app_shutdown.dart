import 'package:flspeak_ffi/flspeak_ffi.dart';

import 'logging/logger.dart';
import 'platform/android_app_lifecycle.dart';
import 'preferences.dart';

/// 退出或视图分离前的统一收尾：先排空偏好写入，按需停止后端持久化会话，再关闭日志管道。
///
/// 顺序不可颠倒——偏好写入与会话收尾的诊断须在日志管道关闭前落盘。
/// Android 上 `MainActivity` 销毁后进程可能继续存活，跳过持久化会话与进程级 Rust 日志关闭，
/// 仅刷新偏好与前端日志观察器，避免进程级 Rust 日志永久进入 `Phase::ShutDown`。
Future<void> shutdownAppPipelines(
  PreferencesStore store, {
  bool shutdownBackend = true,
  Future<void> Function()? shutdownSession,
  Future<void> Function()? shutdownRustLogging,
}) async {
  final shouldShutdownBackend = shutdownBackend && !isAndroidPlatform();
  logInfo(
    shouldShutdownBackend ? 'App exit requested' : 'App view detached',
    target: 'app',
    fields: {'shutdown_backend': shouldShutdownBackend},
  );
  await store.flush();
  try {
    if (shouldShutdownBackend) {
      if (shutdownSession != null) {
        await shutdownSession();
      } else if (isRustLibInitialized) {
        await shutdownPersistentSession();
      }
    }
  } finally {
    await shutdownLoggingPipeline(
      shutdownRust: shouldShutdownBackend,
      shutdownRustLogging: shutdownRustLogging,
    );
  }
}
