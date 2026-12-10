# AGENTS.md — macOS 平台工程

App Sandbox entitlements 与禁用 `NSEvent.addGlobalMonitorForEvents` 由 `tool/check_repo_rules.dart` 校验，窗口/快捷键/托盘源码结构由 `test/core/platform/*_runner_structure_test.dart` 锁定。

- 本地调试构建须使用固定签名证书，防止重建改变签名导致 TCC 输入监控授权失效；Hardened Runtime 下保持 Rust 动态库签名。
- 无边框自绘顶栏必须避让系统红绿灯；全屏态关闭至托盘须先退出全屏再隐藏，避免残留黑屏 Space。
