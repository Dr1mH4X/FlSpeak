# AGENTS.md — 官网与展示站点

构建与类型检查入口见根 `justfile`（`just website-check`）；`src/i18n/translations.ts` 中英文键对齐由 TypeScript 编译期校验。

- 仅负责产品展示与下载指引，不引入应用运行期协议或业务状态。
- 不提交构建产物 `dist/`。
