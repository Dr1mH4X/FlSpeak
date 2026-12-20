library;

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show ExternalLibrary;

import 'src/rust/frb_generated.dart' as generated;
import 'src/rust/frb_generated.dart' show RustLibApi;

export 'src/rust/api/session.dart';
export 'src/rust/api/update.dart';
export 'src/rust/frb_generated.dart' show RustLibApi;

/// 显式加载 Rust 动态库要用到（非打包环境，例如桌面运行时）。
export 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show ExternalLibrary;

/// Rust FFI 生命周期入口：区分真实原生库初始化与纯 Dart 测试替身，
/// 避免单测替身误触发仅在原生后端存活时才执行的持久化、日志与自动更新链路。
abstract final class RustLib {
  static bool _isMock = false;

  /// FFI 入口是否已初始化（包含原生库与测试替身）。
  static bool get isInitialized => generated.RustLib.instance.initialized;

  /// 原生 Rust 动态库是否已通过 [init] 完成初始化（[initMock] 替身返回 false）。
  static bool get isNativeInitialized =>
      generated.RustLib.instance.initialized && !_isMock;

  /// 初始化真实原生 Rust 动态库。
  static Future<void> init({
    ExternalLibrary? externalLibrary,
    bool forceSameCodegenVersion = true,
  }) async {
    await generated.RustLib.init(
      externalLibrary: externalLibrary,
      forceSameCodegenVersion: forceSameCodegenVersion,
    );
    _isMock = false;
  }

  /// 以纯 Dart 替身初始化 FFI（仅用于单元测试，不加载原生库）。
  static void initMock({required RustLibApi api}) {
    generated.RustLib.initMock(api: api);
    _isMock = true;
  }

  /// 释放已初始化的 FFI 实例。
  static void dispose() {
    generated.RustLib.dispose();
    _isMock = false;
  }
}

/// 原生 Rust 动态库是否已初始化；单测中使用 [RustLib.initMock] 时为 false。
bool get isRustLibInitialized => RustLib.isNativeInitialized;
