---
name: fls-release-log
description: 发版前写 docs/release/<tag>.md、补写或改写某个版本的 Release 正文时使用；按 git 提交归纳终端用户可见变化。
---

# 发版日志

## Sources of truth

- [docs/release/AGENTS.md](../../../docs/release/AGENTS.md)
- [docs/ci-cd.md](../../../docs/ci-cd.md)

## 工作流步骤

1. **定 tag 与提交范围**：`git fetch --tags` 后取 `git describe --tags --abbrev=0 main` 作上一版；tag 由用户指定，未指定时按 semver 推断（含 `feat`/破坏性进 minor/major，否则 patch；无 tag 时由用户定首版）。`git rev-list --count main..dev` 为 `0` 时直接在 `main` 取 `<prev>..main`，否则取 `<prev>..<branch>`。
2. **提炼用户结果**：跑 `git log` 不加 `--first-parent` 以穿透 merge commit，按 `Merge pull request #N` / `(#N)` 溯源（跳过总发布 merge commit 本身）；拿不准时用 `git show <sha>` 核实，省略无用户感知的内部重构/测试/文档改动。
3. **成稿与核查**：按 [docs/release/AGENTS.md](../../../docs/release/AGENTS.md) 写 `docs/release/<tag>.md`，剔除内部符号与工程黑话；仅当用户需手动操作时写 `## 升级注意`；`## 贡献者` 用 `git log <range> --no-merges --pretty=%an` 取人类作者并过滤机器人。
4. **同步版本与发布**：运行 `just bump <version>` 同步各配置文件与中英文 README 下载直链，再跑 `just rules-check` 与 `just md-wrap-check` 校验版本号、首行与小节顺序。`dev` 有未合入提交时用 Merge commit（非 Squash）合入 `main`；推送发版分支与 tag，CI 自动发布（含 `-beta`/`-rc`/`-dev` 自动标为预发布）。

## 验证命令

```sh
git fetch --tags
git describe --tags --abbrev=0 main
git rev-list --count main..dev
just bump <version>
dart tool/check_repo_rules.dart
just md-wrap-check
gh release view <tag> --json name,body
```

## 报告要求

报告目标 tag、首行摘要、提交范围与数量、各分类条目数、升级注意（无则写无）、贡献者与写出路径，单列存疑条目的判断依据。
