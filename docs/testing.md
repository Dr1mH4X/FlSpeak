# 测试约定

常规测试入口见根 [justfile](../justfile)（`just test`、`just rust-test`、`just rust-test-proto`、`just check`），输出语言由 `tool/check_language.dart` 校验，测试禁写官方主机字面量由 `tool/check_repo_rules.dart` 校验。

## 单测摆放与夹具规范

- **Rust**：单测放在同文件 `#[cfg(test)] mod tests { use super::*; }` 中紧贴实现，测试名用英文 `snake_case`，断言用 `assert!`/`assert_eq!`，不依赖网络或真实服务器。
- **Dart**：单测集中在根 `test/` 下镜像 `lib/` 目录并命名为 `<被测文件>_test.dart`。验证中文 locale 的 widget test 须显式指定 `Locale('zh')`，中文数据只作 UI 夹具，不进入测试描述或失败消息。
- **按改动面选最小测试集**：改动单 crate 时只跑所属 crate 及直接依赖，不反射式跑全量。

## 手动真实环境测试（不走 CI）

以下测试默认忽略或位于 `integration_test/`，仅用于人工联调：

- **真实服务器连接**（`core/session/tests/live_connect.rs`，关闭音频不触发麦克风权限）：`just live-test ts.example.com [昵称]`；额外设置 `FLSPEAK_TEST_ICON_DIR` 可验证并导出频道图标（需目标服务器含自定义图标）。
- **在线消息探针**（`core/session/examples/live_probe.rs`，原文写 stdout 与 `/tmp/flspeak-probe.log`）：`just probe example.com [昵称] [秒数]`。
- **macOS 真机屏幕共享联调**（`integration_test/live_publish_test.dart`，需本机已保存服务器且授予屏幕录制权限）：`just live-share [target]`（`target` 按昵称子串匹配观看方客户端）。
