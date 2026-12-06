# 通用编码反面准则

生产 Rust 禁止 `.unwrap()` 与 `std::thread::sleep`（`clippy.toml`），Dart 禁止 `Future.delayed`/`scheduleMicrotask`/`Future.microtask`/`Priority.idle`（`tool/check_repo_rules.dart`）。以下规则由人工与审查把关：

## 错误传播

不吞异常、不用兜底默认值掩盖失败、不堆防御性补丁；错误按原样暴露，Rust 每层用 `thiserror` 定义错误类型并经 `#[from]` 跨层转换，先修复错误再继续。

## 警告根治

禁止用 `#[allow(...)]`、`// ignore:` 或无意义的变量读取/日志打印掩盖警告；必须从设计或类型根因消除警告。

## 时序不承载正确性

- **Dart / Flutter**：不得用 `addPostFrameCallback` 掩盖生命周期或 Riverpod 通知竞态，也不依赖未受控异步 Future 的完成先后；通过状态机、事件回调或 `ref.listen` 在确定生命周期点驱动状态。
- **Rust**：非测试代码不得用 `tokio::time::sleep` 猜测并等待线程、网络或 Actor 就绪，也不在音频回调中延时或等待；同步一律依赖 Actor MPSC、`oneshot`/`watch` 或无锁环形队列。
