# AGENTS.md — Agent Notes

Agent Note 只记录代码、测试与参考文档解释不了的长期决策理由（取舍、放弃的方案与代价）。路径、状态行与必备小节由 `tool/check_repo_rules.dart` 校验，写作规范见 [docs/AGENTS.md](../../docs/AGENTS.md)。

## 什么时候写、改、归档与删

- **新增**：仅当架构、生命周期、并发、音频、连接边界或 FFI 接口存在明确 tradeoff 时建笔记；先检索同主题旧笔记，被完全取代的旧笔记在同一 PR 归档或删除。纯文案与机械改动不建笔记。
- **更新**：代码变更路径、符号或默认值时就地更新笔记事实，不追加变更日志；推翻既有决策时新建一篇并互链。
- **归档与删除**：局部机械笔记直接删除并修入站链接；决策完整且仅具历史价值的 `implemented/` 笔记移入 `archived/{class}/`，在 `Status: implemented` 下插入 `Archived: YYYY-MM-DD`，正文冻结不再修改或校验链接。`proposed/` 笔记不归档，过时则转为 `rejected/`。
- **实质要求**：`## Alternatives considered` 必须写实际考虑并放弃的方案（每案一段、加粗论点引导）；笔记间一律使用相对路径链接。
