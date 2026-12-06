# AGENTS.md — Rust core

补充根 [AGENTS.md](../AGENTS.md)，仅覆盖 `core/`。crate 依赖方向、官方主机单一来源、`audio` 静态日志宏、`logging` 非阻塞配置及生产代码禁止 `unwrap`/`thread::sleep` 由 `clippy.toml` 与 `tool/check_repo_rules.dart` 校验。

- `session` 独占 `tsclient-rs::Client`，所有协议调用经 actor 命令队列串行执行；版本更新检查走旁路，不进入命令队列（见 [connection-boundary.md](../docs/connection-boundary.md)）。
- `audio` 实时回调严禁分配、加锁、IO 或动态格式化，线程间数据只经无锁环形缓冲区；编码包回交 actor 调用 `send_voice`。
- 成员头像与自头像快照的磁盘读写只经 `core/session::media` 的 `AvatarDiskQueue` 单一 FIFO 阻塞线程。
- Actor 子状态按子域封装，断线与切频道清理统一收口（见 [backend.md](../docs/backend.md)）。
- 编码反面见 [docs/defensive-patterns/README.md](../docs/defensive-patterns/README.md)，测试约定见 [docs/testing.md](../docs/testing.md)。
