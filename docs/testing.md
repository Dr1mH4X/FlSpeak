# 测试约定

## 单测摆放

Rust 单测与实现同文件，为 `#[cfg(test)] mod tests { use super::*; }` 块，同 Rust 惯例：紧贴被测代码，可访问私有项。测试名称用描述性的英文 snake_case。

- 同步测试用 `#[test]`，异步测试用 `#[tokio::test]`
- 断言只用 `assert!` / `assert_eq!`
- 不依赖网络与真实服务器；需要官方域名做测试夹具时，从 `core/proto` 的 `FORBIDDEN_HOST_SUFFIXES` 拼，不要写字面量

Dart 单测集中放置在根目录 `test/` 下，镜像 `lib/` 源码目录层级，命名 `<被测文件>_test.dart`（例如 `lib/app.dart` 对应 `test/app_test.dart`）。`flutter test` 默认直接扫描 `test/`：`just test` 即 `flutter test`。

## 测试输出语言

- 测试描述、`reason`、`expect`/`panic` 消息与测试内 `print` 输出使用英文；注释用中文。
- widget test 按被测界面的 locale 断言产品文案；验证中文 locale 的测试显式指定 `zh`。中文文案只作为 UI 夹具，不进入测试描述或失败消息。
- 测试夹具可以使用中文数据（频道名、昵称、release notes），它们不进入测试失败消息。

## 测试范围选择

提交改动时按「变更面」选最小测试集，不默认全量运行：改动所在 crate 及其直接依赖跑通即可，只改文档/配置时不重跑整套测试。定向示例（从 `plugins/flspeak_ffi/rust` 跑或使用 `just rust-test-proto`）：

```sh
cargo test -p server -p proto
```

常用测试命令映射：
- `just test`：运行 Dart 单元测试
- `just rust-test`：运行全量 Rust 单元测试
- `just rust-test-proto`：仅运行档案与协议测试（不依赖 Opus 工具链）
- `just check`：本地全量门禁（格式化、静态分析与全量测试聚合）

各 CI 作业的触发与设计见 [ci-cd.md](ci-cd.md)。

## 真实服务器测试（手动，不走 CI）

`core/session/tests/live_connect.rs` 默认 `#[ignore]`，只在显式指定时运行；它关闭音频，不会申请麦克风/扬声器权限：

```sh
cd plugins/flspeak_ffi/rust
FLSPEAK_TEST_SERVER=ts.example.com \
FLSPEAK_TEST_NICKNAME=flspeak-probe \
cargo test -p session --test live_connect -- --ignored --nocapture
```

快捷命令：`just live-test ts.example.com [昵称]`。

注意：tsclient-rs 走 UDP 9987，SRV/A 记录解析与官方主机检查见[连接边界](connection-boundary.md)，TSDNS 尚未实现。服务器对访客关闭 `channellist` 时，测试只验证连接与状态，列表调用会打印权限拒绝而不判失败。

设置 `FLSPEAK_TEST_ICON_DIR` 时，真实连接测试还会通过 actor 下载非零频道图标，并把原始图片和 `channels.json` 保存到该目录；此模式要求目标服务器至少有一个自定义频道图标。

### 最小消息探针（后台等消息）

`core/session/examples/live_probe.rs` 会保持在线，把收到的文本消息**原文**写到 stdout 和 `/tmp/flspeak-probe.log`，用于抓 TS6 图片消息的 BBCode/URL 格式：

```sh
cd plugins/flspeak_ffi/rust
FLSPEAK_TEST_SERVER=example.com \
FLSPEAK_TEST_NICKNAME=flspeak-probe \
FLSPEAK_PROBE_SECONDS=1800 \
cargo run -p session --example live_probe
```

快捷命令：`just probe example.com [昵称] [秒数]`。

访客身份可能没有服务器广播权限（`insufficient client permissions`）；连接、收消息不受影响。停止用 Ctrl-C，或把 `FLSPEAK_PROBE_SECONDS` 设小。

### 真机屏幕共享联调（WebRTC）

`integration_test/live_publish_test.dart` 位于顶层 `integration_test/`（不走 `just test` 与 CI），使用真实 `flutter_webrtc` 栈在 macOS 桌面端发起屏幕共享推流，等待频道内目标客户端点击观看并输出协商过程：

```sh
flutter test integration_test/live_publish_test.dart -d macos --timeout none --dart-define=LIVE_TARGET=x414
```

快捷命令：`just live-share [target]`（`target` 默认 `x414`，按昵称子串匹配频道内的观看方客户端）。

运行前提：本机已保存至少一个服务器配置（优先匹配主机名含 `dreamhax` 的条目，否则取首条），且系统已授予屏幕录制权限。
