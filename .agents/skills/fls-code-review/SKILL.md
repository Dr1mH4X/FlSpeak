---
name: fls-code-review
description: 审查 PR、分支或本地代码改动时使用：对照 docs/defensive-patterns/ 映射表、架构约束与质量门禁逐项核查。
---

# FlSpeak 代码审查工作流

## Sources of truth

- [docs/defensive-patterns/README.md](../../../docs/defensive-patterns/README.md)
- [docs/defensive-patterns/review.md](../../../docs/defensive-patterns/review.md)
- [docs/architecture.md](../../../docs/architecture.md)
- [docs/connection-boundary.md](../../../docs/connection-boundary.md)

## 工作流步骤

1. 提取改动面：`git status --short` 与 `git diff --stat origin/main...HEAD`。
2. 先跑自动化门禁（`dart tool/check_repo_rules.dart`、`dart tool/check_language.dart`、对应静态分析）过滤机械违规。
3. 按 [docs/defensive-patterns/README.md](../../../docs/defensive-patterns/README.md) 打开命中的领域文档，逐项人工审查逻辑正确性、所有权边界、并发时序与 UX 判断。
4. 复核作者是否提供了覆盖改动行为的最小测试证据。

## 验证命令

```sh
dart tool/check_repo_rules.dart
dart tool/check_language.dart
flutter analyze --no-fatal-infos
```

## 报告要求

结论先行：列出审查范围、命中规则的逐项结论、具体缺陷与可执行修复方案，以及放行或阻塞结论；不作客套夸奖或发散改造建议。
