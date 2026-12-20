import 'dart:async';

import 'support/fake_rust_lib_api.dart';

/// 为 `test/` 下全部纯 Dart 单测统一安装默认 [FakeRustLibApi] 替身，
/// 避免各测试文件重复初始化样板，并保证本地与 CI（无原生库）环境一致。
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  installTestRustLibMock();
  await testMain();
}
