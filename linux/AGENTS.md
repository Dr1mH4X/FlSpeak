# AGENTS.md — Linux 平台工程

禁止引入 `appindicator` 由 `tool/check_repo_rules.dart` 校验，快捷键与托盘源码结构由 `test/core/platform/*_runner_structure_test.dart` 锁定。

- XWayland 下严禁伪装 X11 全局快捷键注册成功；Portal 不可用及鼠标侧键一律返回 `unsupportedPlatform` 降级为应用内监听。
- 仅当 `StatusNotifierWatcher` 在线且 `IsStatusNotifierHostRegistered` 为真时允许拦截 `delete-event` 隐藏至托盘。
- 发行包必须保证运行时动态库在 `LD_LIBRARY_PATH` 可见；不擅自修改 Flutter 嵌入器核心参数。
