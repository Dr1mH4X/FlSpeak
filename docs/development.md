# 开发流程

日常验证与构建命令统一维护在根 [justfile](../justfile)（`just --list` 查看全部任务，`just check` 为全量本地门禁，`just ci` 对齐 CI 静态检查，`just codegen-check` 校验 FFI 生成物）。此处只记录 `justfile` 表达不了的平台与仓库约束。

## 环境与平台细节

- **Cargo 工作目录**：`rust-toolchain.toml` 与 `rustfmt.toml` 位于 `plugins/flspeak_ffi/rust/`（native assets 钩子只在该目录查找工具链），手跑 `cargo` 须在该目录执行以命中锁定工具链。
- **Linux 构建依赖**：桌面端需要 `libsecret-1-dev`（图片上传凭据安全存储）、`libgtk-3-dev`、`libx11-dev`、`libxi-dev`；音频全量测试另需 `libasound2-dev` 与 `pkg-config`。
- **跳过 native assets 编译**：`flutter build` 默认经 native assets 钩子编译 Rust；需跳过时在 `pubspec.yaml` 中将 `hooks.user_defines.flspeak_ffi.build_assets` 设为 `false`（`--dart-define` 无效）。
- **`.cargo/config.toml`**：只保留确有需要的跨平台参数，严禁写入本机绝对路径；跨平台环境变量由 CI 或 `setup.dart` 注入。

## 仓库脚本与代码风格

- **`tool/` 脚本**：维护脚本统一用 Dart 编写、不引入未锁定外部二进制依赖，并在同目录配 `*_test.dart` 单测；跨平台构建逻辑归 `setup.dart`，不写按 OS 分叉的 shell 脚本。
- **输出语言与注释**：日志、错误 `Display`、测试输出、`tool/` 与 CI 输出用英文（`tool/check_language.dart` 校验，无法翻译的外部数据字面量用 `// language-check: allow external-data` 豁免）；注释可用中文，只解释「为什么」不复述代码。
- **Rust 风格**：公共类型字段默认 `pub`（与 `tsclient-rs` 保持一致），仅内部细节收窄可见性。
- **Git 提交**：遵循 [CONTRIBUTING.zh.md](../CONTRIBUTING.zh.md) 的 Conventional Commits；破坏性改动加 `!` 与 `BREAKING CHANGE:` 页脚。

## 本地改上游 tsclient-rs

```toml
# 临时加到根 Cargo.toml 末尾，严禁提交
[patch.crates-io]
tsclient-rs = { path = "../tsclient-rs" }
```

调试结束后恢复 `Cargo.toml` 与 `Cargo.lock`，不提交本地路径；上游协作策略见 [与 tsclient-rs 的关系](architecture.md#与-tsclient-rs-的关系)。
