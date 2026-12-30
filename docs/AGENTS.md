# AGENTS.md — 文档标准

`docs/` 面向使用者与维护者，`.agents/` 面向编码代理。相对链接、禁 `file:line`、显式 CoT 标记、发版日志/笔记/技能结构由 `tool/check_repo_rules.dart` 校验。

## 一事实一归属

每类事实只留一个归属地，其余地方只放链接：

| 层级 | 职责 |
|---|---|
| 根 `README.md`、`docs/README.zh.md` 与 `.github/CONTRIBUTING*.md` | 终端用户与外部贡献者入口（唯一保持中英双语配对的文档） |
| 根 `AGENTS.md` | 自动化无法判定的全局约束与入口指针 |
| `docs/architecture.md` | 分层边界、线程模型与「尚未接线」清单 |
| `docs/` 主题文档 | 跨 crate 业务契约、安全边界与已知限制（不写单一文件内部实现） |
| `docs/defensive-patterns/` | 改动面映射表与自动化无法判定的编码/审查/文案/性能准则 |
| `docs/development.md` / `testing.md` / `ci-cd.md` | 平台环境细节、手动联调与发版简化说明 |
| `docs/release/` | 面向终端用户的版本发布正文 |
| `assets/THIRD_PARTY_NOTICES.txt` | 第三方代码、内嵌权重与 Rust 依赖许可证声明（`just notices` 生成） |
| `.agents/notes/` | 代码与文档载不下的长期决策取舍（ADR） |
| `.agents/skills/` | Agent 侧可复用工作流与判据（不复述归属文档规则） |
| 目录级 `AGENTS.md` | 该目录特有的非机械约束 |

## 写作判据

- 技术参考与 Agent 文档统一使用中文单语，只陈述当前事实，不写历史演变、PR/commit 编号或 spec 规划语气。
- 一段一物理行，禁 emoji，不手抄源码已表达的目录树、类型字段或默认值；未完成能力显式标注「尚未接线」。
- 源码注释只解释代码无法表达的「为什么」（不变量、生命周期所有权、外部协议怪癖），不写控制流流水账或面向评审者的辩解。
- 改动公开契约、边界或行为时，在同一提交同步更新对应归属文档。
