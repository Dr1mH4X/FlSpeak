import 'logging/logger.dart';
import 'preferences.dart';

/// 正常退出前的统一收尾：先排空偏好写入，再关闭日志管道。
///
/// 顺序不可颠倒——偏好写入失败要经日志管道留痕，管道先关就只剩 console。
Future<void> shutdownAppPipelines(PreferencesStore store) async {
  await store.flush();
  await shutdownLoggingPipeline();
}
