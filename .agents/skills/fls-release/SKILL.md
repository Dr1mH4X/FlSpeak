---
name: fls-release
description: 正式发版流程与 docs/release/<tag>.md 编写。
disable-model-invocation: true
---

# 正式发版与发版日志

## Sources of truth

- [docs/ci-cd.md](../../../docs/ci-cd.md)
- [docs/release/AGENTS.md](../../../docs/release/AGENTS.md)
- [.github/workflows/ci.yml](../../../.github/workflows/ci.yml)
- [.github/workflows/release.yml](../../../.github/workflows/release.yml)

## 工作流步骤

若只需单独编写、补写或改写 `docs/release/<tag>.md`，只执行步骤 3 并在汇报后结束；完整发版按 1→5 依次执行：

1. **检查改动、预检并推送至 `dev`**：确认当前分支为 `dev`，检查 `git status --porcelain`；有未提交改动时按 `git-commit` 分逻辑提交。若本地 `dev` 领先 `origin/dev`，先按 `fls-pre-push-checks` 跑最小覆盖检查集（仅作快速门禁，不替代远端 CI），通过后执行 `git push origin dev` 并核对 `HEAD` 与 `origin/dev` 一致。
2. **触发并盯守 `dev` 分支 CI**：推送后确认远端 ref 已指向目标 `HEAD`（`git ls-remote origin refs/heads/dev`），再运行 `gh workflow run ci.yml --ref dev`，取出 `headSha` 等于目标 `HEAD` 的新 `run-id`（若检出旧提交则重触发）。运行 `gh run watch <run-id> --exit-status` 等结果。若失败，用 `gh run view <run-id> --log-failed` 定位并修复，按 `git-commit` 提交、跑 `fls-pre-push-checks`、推送至 `dev` 后重新触发并等待，直到全绿再进入下一步。
3. **生成发版日志并等待用户检查**：
   - **定 tag 与提交范围**：`git fetch origin 'refs/tags/v*:refs/tags/v*'` 后取 `git describe --tags --abbrev=0 --match 'v*' main` 作上一版（跳过滚动标签 `nightly`，避免 `git fetch --tags` 冲突）；tag 由用户指定，未指定时按 semver 推断（含 `feat`/破坏性进 minor/major，否则 patch；无 `v*` tag 时由用户定首版）。`git rev-list --count main..dev` 为 `0` 时取 `<prev>..main`，否则取 `<prev>..<branch>`。
   - **提炼用户结果**：跑 `git log`（不加 `--first-parent`，穿透 merge commit），按 `Merge pull request #N` / `(#N)` 溯源并跳过总发布 merge commit；拿不准时用 `git show <sha>` 核实。
   - **成稿与核查**：按 [docs/release/AGENTS.md](../../../docs/release/AGENTS.md)（含单主线短语标题、零内部符号、升级注意条件）写 `docs/release/<tag>.md`；`## 贡献者` 用 `git log <range> --no-merges --pretty=%an` 取人类作者并过滤机器人。
   - **同步版本与校验**：完整发版时运行 `just bump <version>`（仅补写或改写历史发版日志时跳过），再跑通 `just rules-check` 与 `just md-wrap-check`。
   - **暂停待审**：展示发版日志路径、目标 tag、首行标题、提交范围与数量、各分类条目数、升级注意（无则写无）、贡献者、存疑条目判断依据与校验结果，**停下等待用户确认**；通过前不提交发版日志、不合入 `main`、不打 tag。若用户要求调整，修改并重跑校验后再次等待确认。
4. **合入 `main`**：用户确认后，若发版日志与版本号改动尚未提交，先在 `dev` 按 `git-commit` 提交并推送至 `origin/dev`。随后切至 `main`，执行 `git pull --ff-only origin main && git merge --no-ff dev` 保留合并节点（禁止 squash 或 rebase；冲突时停下交由用户处理），核查状态后 `git push origin main`。
5. **打 tag 发版并快进同步 `dev`**：在 `main` 合并提交上执行 `git tag v<version> && git push origin v<version>`（触发 [release.yml](../../../.github/workflows/release.yml)；含 `-beta`/`-rc`/`-dev` 自动标为预发布）。切回 `dev` 执行 `git merge --ff-only main && git push origin dev`，核对 `main`、`dev`、`origin/main`、`origin/dev` 与 `v<version>` 指向同一 SHA，并查询 Release 状态。

## 验证命令

```sh
git branch --show-current
git status --porcelain
git push origin dev
git rev-parse HEAD origin/dev
git ls-remote origin refs/heads/dev
gh workflow run ci.yml --ref dev
gh run list --workflow=ci.yml --branch=dev --event=workflow_dispatch --limit=5 --json databaseId,status,conclusion,headSha
gh run watch <run-id> --exit-status
gh run view <run-id> --log-failed
git fetch origin 'refs/tags/v*:refs/tags/v*'
git describe --tags --abbrev=0 --match 'v*' main
git rev-list --count main..dev
just bump <version>
just rules-check
just md-wrap-check
git checkout main && git pull --ff-only origin main && git merge --no-ff dev && git push origin main
git tag v<version> && git push origin v<version>
git checkout dev && git merge --ff-only main && git push origin dev
git rev-parse main dev origin/main origin/dev v<version>
gh release view v<version> --json name,tagName,isPrerelease,url
```

## 报告要求

完整发版按步骤报告：本地提交与 `origin/dev` 推送结果、`dev` CI `run-id` 与结论（失败时附修复摘要）、步骤 3 暂停待审的全部核查项与校验结果、`main` 合并提交 SHA、发布 tag 与 `release.yml` 运行状态（运行中如实报 pending），以及 `main`/`dev`/远端 ref/tag 对齐情况。仅写发版日志时报告步骤 3 的全部核查项与校验结果。
