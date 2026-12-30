---
name: fls-pre-push-checks
description: 推送、强推、把 PR 标为可评审或声称检查通过之前使用：按即将推出的 diff 选出覆盖它的最小检查集。
---

# 推送前的检查

## Sources of truth

- [justfile](../../../justfile)
- [docs/development.md](../../../docs/development.md)
- [docs/testing.md](../../../docs/testing.md)
- [.github/workflows/checks.yml](../../../.github/workflows/checks.yml)

## 工作流步骤

1. 确认改动范围：`git status --short --branch` 与 `git diff --stat origin/main...HEAD`。
2. 按改动面选最小覆盖集：
   - `core/`：从 `plugins/flspeak_ffi/rust` 跑定向 `cargo test -p <crate>` 与 `cargo clippy --workspace --all-targets --all-features -- -D warnings`；涉及连接边界按 [docs/connection-boundary.md](../../../docs/connection-boundary.md) 核查决策记录与回归测试。
   - `plugins/flspeak_ffi/rust/src/api/**`：重跑 `just codegen-check`。
   - `lib/`、`test/`、`assets/arb/`：改了 `assets/arb/` 先 `flutter gen-l10n`，再跑 `dart format lib test tool/setup.dart`、`flutter analyze --no-fatal-infos`、`just test`。
   - `docs/`、`.agents/`、`AGENTS.md`：跑 `just rules-check`。
   - `website/`：跑 `just website-check`。
   - 无法在本机复现的 CI 矩阵（`.github/workflows/`、`tool/setup.dart`）推送后看 `gh pr checks`，不假装本地已验。
3. 仅在跨子系统改动、诊断 CI 失败或用户要求时跑全量 `just check`。
4. 重写历史推送时用 `git push --force-with-lease=<branch>:<observed-oid>`，绝不用裸 `--force`；推送后核对 `git rev-parse HEAD origin/$(git branch --show-current)` 与 `gh pr checks`。

## 验证命令

```sh
git status --short --branch
git diff --stat origin/main...HEAD
just rules-check
just language-check
gh pr checks
```

## 报告要求

报告改动范围、所选检查与跳过理由、每条命令实际结果、远端 ref 对齐状态与 `gh pr checks` 状态（pending 如实报 pending）。
