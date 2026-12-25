# AGENTS.md

FlSpeak 是 TeamSpeak 第三方客户端：Flutter 负责 UI、纯 UI 偏好、OS 桥接与 WebRTC，Rust 负责协议、连接边界、音频、媒体缓存、权限与非 UI 持久化。结构边界、平台权限、输出语言、ARB 对齐、CI 版本同步与文档格式由 `just check`（含 `clippy.toml`、`tool/check_language.dart`、`tool/check_repo_rules.dart`）机械校验，此处只保留自动化无法判定的约束。

## 必守边界

1. **只连自托管服务器**：不实现 myTeamSpeak 账号、云同步、官方媒体上传或附件下载；放宽连接边界须先写决策记录并补相似域名与重定向测试（见 [docs/connection-boundary.md](docs/connection-boundary.md)）。
2. **`Client` 串行所有权**：所有 `tsclient-rs` 协议调用只经 `core/session` actor 串行执行，不并发调用协议库（见 [docs/architecture.md](docs/architecture.md)）。
3. **音频零跨 FFI**：Rust 侧自闭环采集、编解码与播放，Dart 只收 UI 事件与标量电平（见 [docs/audio.md](docs/audio.md)）。
4. **生成物不手改**：`frb_generated.*`、`plugins/flspeak_ffi/lib/src/rust/**`、`lib/l10n/**` 由生成器产出。
5. **UI、文案与无障碍**：组件优先经 [lib/widgets/prism.dart](lib/widgets/prism.dart) 复用 `prism_ui`；文案极简且不泄漏底层实现细节，保持单层语义节点与完整标签（见 [docs/defensive-patterns/ui.md](docs/defensive-patterns/ui.md)）。

## 协作与流程

- **改动前查阅**：按改动面查 [docs/defensive-patterns/README.md](docs/defensive-patterns/README.md) 映射表及对应子树入口（[core/AGENTS.md](core/AGENTS.md)、[lib/AGENTS.md](lib/AGENTS.md)、[plugins/flspeak_ffi/AGENTS.md](plugins/flspeak_ffi/AGENTS.md)、[docs/AGENTS.md](docs/AGENTS.md)）。
- **技能**：UI 改动用 [fls-client-ui-ux](.agents/skills/fls-client-ui-ux/SKILL.md)，性能排查用 [fls-ui-performance](.agents/skills/fls-ui-performance/SKILL.md)，审查用 [fls-code-review](.agents/skills/fls-code-review/SKILL.md)，推前验证用 [fls-pre-push-checks](.agents/skills/fls-pre-push-checks/SKILL.md)，发版与发版日志用 [fls-release](.agents/skills/fls-release/SKILL.md)，去 CoT 泄漏用 [fls-trim-cot-leakage](.agents/skills/fls-trim-cot-leakage/SKILL.md)。
- **AI PR 声明**：AI 编写或辅助编写的 PR，创建前必须请用户明确提供 **Agent、模型名称/版本、思考强度** 并填入 [.github/pull_request_template.md](.github/pull_request_template.md) 末尾；信息不全时等待用户补充，禁止自行推测补全。
- **Issue 与术语**：GitHub issue 位于 `Dr1mH4X/FlSpeak`（`origin`），用 `gh` 操作；领域术语以 [GLOSSARY.md](GLOSSARY.md) 为准。
- **验证入口**：按改动面选最小检查集，全量门禁为 `just check`。
