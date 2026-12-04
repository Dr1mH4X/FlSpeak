# 参与 FlSpeak 贡献

[English](CONTRIBUTING.md) | [中文](CONTRIBUTING.zh.md)

感谢你对 FlSpeak 的关注与贡献！在提交 Pull Request 之前，请先阅读以下约定。

## 分支与 PR 工作流

本仓库维护两个长期分支：

- `main`：稳定发布分支。请**不要**直接向 `main` 提交 Pull Request。
- `dev`：日常开发分支。**所有 Pull Request 请基于 `dev` 创建，并提交（target）到 `dev` 分支。**

推荐的开发流程：

```sh
git clone https://github.com/Dr1mH4X/FlSpeak.git
cd FlSpeak
git checkout dev
git pull origin dev
git checkout -b feat/your-feature-name
```

在 GitHub 上发起 PR 时，请确认 **base branch** 选择的是 `dev`。

## 从源码构建与开发命令

### 前置要求

- **Flutter**：`>= 3.29.0`
- **Rust**：`>= 1.85.0`
- **just**：命令执行器（可通过 `cargo install just` 或 `brew install just` 安装）
- **平台系统依赖**：
  - macOS：`pkg-config`（推荐使用 `brew install pkgconf`）
  - Linux：`libsecret-1-dev`、`libasound2-dev`

### 常用开发命令

安装并同步 Flutter 依赖：

```sh
flutter pub get
```

启动当前宿主平台的桌面开发客户端：

```sh
just run
```

运行提交前全量检查（格式化、Clippy、静态分析、Dart/Rust 测试与官网检查）：

```sh
just check
```

运行与 CI 一致的只读静态检查（不修改本地文件）：

```sh
just ci
```

如果修改了 `plugins/flspeak_ffi/rust/src/api/**` 下的 FFI 接口，需要重新生成并校验绑定：

```sh
just codegen
just codegen-check
```

更多关于 Rust 工具链、FFI 生成、测试约定与发版构建的细节，请参阅 [docs/development.md](docs/development.md)。

## 提交与 PR 规范

- **提交信息（Commit）**：采用英文 [Conventional Commits](https://www.conventionalcommits.org/) 格式，标题不超过 100 字符，描述小写开头、结尾不加句号：
  ```text
  feat(session): add a channel switch command
  fix(proto): reject look-alike official domains
  docs(contributing): document dev branch workflow
  ```
- **PR 模板**：按 `.github/pull_request_template.md` 填写。
