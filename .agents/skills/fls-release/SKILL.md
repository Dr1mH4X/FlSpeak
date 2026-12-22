---
name: fls-release
description: 执行正式发版流程（dev 提交、CI 校验、合入 main、打 tag 发版与同步 dev），或单独编写、补写、改写 docs/release/<tag>.md 时使用。
---

# 正式发版与发版日志

## Sources of truth

- [docs/ci-cd.md](../../../docs/ci-cd.md)
- [docs/release/AGENTS.md](../../../docs/release/AGENTS.md)
- [.github/workflows/ci.yml](../../../.github/workflows/ci.yml)
- [.github/workflows/release.yml](../../../.github/workflows/release.yml)

## 工作流步骤

若只需单独编写、补写或改写 `docs/release/<tag>.md`，只执行步骤 3 并在汇报后结束；完整发版按 1→5 依次执行：

1. **检查本地改动、预检并推送至 `dev`**：确认当前分支为 `dev`，检查 `git status --porcelain`。若有未提交改动，按 `git-commit` 技能分逻辑提交；无改动则跳过提交。若本地 `dev` 领先 `origin/dev`，先按 `fls-pre-push-checks` 技能执行本地最小覆盖检查集（仅作快速门禁，不替代远端跨平台 CI），通过后执行 `git push origin dev` 并核对 `HEAD` 与 `origin/dev` 对齐。
2. **手动触发并同步盯守 `dev` 分支 CI**：推送后先确认远端 ref 已指向目标 `HEAD`（`git ls-remote origin refs/heads/dev`），再通过 `workflow_dispatch` 触发 `gh workflow run ci.yml --ref dev`，取出并核验 `headSha` 等于目标 `HEAD` 的新 `run-id`（若检出旧提交则重触发）。直接在当前会话同步盯盘 `gh run watch <run-id> --exit-status` 直到完成，禁止加 `&` 或丢到 background 脱管。若失败，用 `gh run view <run-id> --log-failed` 定位问题，修复后按 `git-commit` 提交、跑 `fls-pre-push-checks` 并推送至 `dev`，重新触发并盯盘，直到全绿再进入下一步。
3. **生成发版日志并等待用户检查**：
   - **定 tag 与提交范围**：`git fetch --tags` 后取 `git describe --tags --abbrev=0 --match 'v*' main` 作上一版（跳过 `nightly` 滚动标签）；tag 由用户指定，未指定时按 semver 推断（含 `feat`/破坏性进 minor/major，否则 patch；无 `v*` tag 时由用户定首版）。`git rev-list --count main..dev` 为 `0` 时直接在 `main` 取 `<prev>..main`，否则取 `<prev>..<branch>`。
   - **提炼用户结果**：跑 `git log` 不加 `--first-parent` 以穿透 merge commit，按 `Merge pull request #N` / `(#N)` 溯源（跳过总发布 merge commit 本身）；拿不准时用 `git show <sha>` 核实，省略无用户感知的内部重构/测试/文档改动。
   - **成稿与核查**：按 [docs/release/AGENTS.md](../../../docs/release/AGENTS.md) 写 `docs/release/<tag>.md`，核查首行标题为单主线短语（不含「A 与 B」「A、B 与 C」并列堆砌，不用「与/和/及」串联多个改动），剔除内部符号与工程黑话；仅当用户需手动操作时写 `## 升级注意`；`## 贡献者` 用 `git log <range> --no-merges --pretty=%an` 取人类作者并过滤机器人。
   - **同步版本与校验**：完整发版时运行 `just bump <version>` 同步各配置文件与中英文 README 下载直链（仅补写或改写历史发版日志时跳过 `bump`），再跑通 `just rules-check` 与 `just md-wrap-check`。
   - **暂停待审**：展示目标 tag、首行标题、提交范围与数量、各分类条目数、升级注意（无则写无）、贡献者、存疑条目判断依据与校验结果，**停下等待用户确认**；通过前不提交发版日志、不合并 `main`、不打 tag。若用户要求调整，修改并重跑校验后再次等待确认。
4. **将 `dev` 以 `--no-ff` 合入 `main`**：用户确认通过后，若发版日志与版本号改动尚未提交，先在 `dev` 按 `git-commit` 提交并推送至 `origin/dev`。随后切至 `main` 并 `git pull --ff-only origin main`，执行 `git merge --no-ff dev` 保留合并节点，禁止 squash 或 rebase；若发生冲突则停下交由用户处理。合并后核查状态并 `git push origin main`。
5. **`main` 分支发版并快进同步 `dev`**：在 `main` 合并提交上打 tag 并推送：`git tag v<version> && git push origin v<version>`（触发 [release.yml](../../../.github/workflows/release.yml) 打包发布；含 `-beta`/`-rc`/`-dev` 自动标为预发布）。切回 `dev` 执行 `git merge --ff-only main && git push origin dev`，最后核对 `main`、`dev` 与远端 ref 一致以及 Release 状态。

## 验证命令

```sh
git branch --show-current
git status --porcelain
git push origin dev
git rev-parse HEAD origin/dev
git ls-remote origin refs/heads/dev
gh workflow run ci.yml --ref dev
gh run list --workflow=ci.yml --branch=dev --event=workflow_dispatch --limit=1 --json databaseId,status,conclusion,headSha
gh run watch <run-id> --exit-status
gh run view <run-id> --log-failed
git fetch --tags
git describe --tags --abbrev=0 --match 'v*' main
git rev-list --count main..dev
just bump <version>
just rules-check
just md-wrap-check
git checkout main && git pull --ff-only origin main && git merge --no-ff dev && git push origin main
git tag v<version> && git push origin v<version>
git checkout dev && git merge --ff-only main && git push origin dev
git rev-parse main dev origin/main origin/dev
gh release view v<version> --json name,tagName,isPrerelease,url
```

## 报告要求

完整发版按步骤报告：本地提交与 `origin/dev` 推送结果、`dev` CI `run-id` 与结论（若曾失败附修复摘要）、发版日志路径与目标 tag 及首行标题、提交范围与数量、各分类条目数、升级注意（无则写无）、贡献者、存疑条目判断依据与校验结果（步骤 3 停顿待确认）、`main` 合并提交 SHA、发布 tag 与 `release.yml` 运行状态（运行中如实报 pending）以及 `dev` 快进同步后的 `main`/`dev`/远端 ref 对齐情况。仅写发版日志时报告步骤 3 的全部核查项与校验结果。
