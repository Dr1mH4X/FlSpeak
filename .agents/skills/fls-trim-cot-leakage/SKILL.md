---
name: fls-trim-cot-leakage
description: 审计或清理文档、代码注释或 Agent Note 中残留的会话视角、变更叙事、评审辩解、控制流流水账与对冲规划文字时使用。
---

# 清理思维链泄漏

## Sources of truth

- [docs/AGENTS.md](../../../docs/AGENTS.md)
- [.agents/notes/AGENTS.md](../../../.agents/notes/AGENTS.md)

## 工作流步骤

1. 划定审计范围，排除 `.agents/notes/archived/`、生成物（`lib/l10n/**`、`plugins/flspeak_ffi/lib/src/rust/**`、`frb_generated.*`）与构建目录。
2. 先跑 `dart tool/check_repo_rules.dart` 清理机械标记，再用下方语义探针筛选隐性变更叙事与评审视角，并通读文字最密处。
3. 对每处候选问：**在 HEAD 上看不到会话与 PR 讨论的读者能否独立验证？** 删会话引用、PR/分支视角、变更史（「之前/不再/曾经/本轮」）、评审辩解、显然控制流叙述与对冲词（「目前应该/先这样」）；保留可解析的 issue/RFC/上游引用、implemented 笔记 `## Problem` 中的修复前形态、告警豁免理由与运行期新旧状态。
4. 删除前逐条核对段落内真实事实是否已落地，改写归属文件并重跑探针。

## 验证命令

```sh
dart tool/check_repo_rules.dart
grep -rnE "之前|不再|曾经|本轮|本批|这一版|目前应该|大概率|评审|reviewer|这条建议" docs/ core/ lib/ .agents/ --include="*.md" --include="*.rs" --include="*.dart"
```

## 报告要求

列出范围、探针命中数、逐条判定（保留/改写/删除）与理由、被删事实的新归属，以及拿不准而保留的段落。
