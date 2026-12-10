# AGENTS.md — FFI bridge

补充根 [AGENTS.md](../../AGENTS.md)，仅覆盖 `plugins/flspeak_ffi/`。禁止引用 `tsclient_rs` 与生成物一致性由 `tool/check_repo_rules.dart` 与 `just codegen-check` 校验。

- `rust/src/api/` 是唯一的 flutter_rust_bridge 暴露面，不直接暴露 `core/` 内部类型。
- 本层只做转发与类型转换，协议、连接边界、音频、日志订阅器与持久化逻辑留在 `core/`；不传输原始音频帧。
- 事件订阅取消必须在 `shutdown()` 之后执行，避免等待下一次广播失败才收尾。
- 错误统一映射为 `CoreError` 枚举变体，Dart 不解析 Rust 内部错误文本。
