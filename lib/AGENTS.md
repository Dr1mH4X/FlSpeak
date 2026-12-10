# AGENTS.md — Flutter UI

补充根 [AGENTS.md](../AGENTS.md)，仅覆盖 `lib/`。禁用 `Tooltip`/`SnackBar`/`package:flutter/material.dart`/圆弧角/时序等待、`SessionController` 禁写日志及 `arb/` 键对齐由 `tool/check_repo_rules.dart` 校验。

- 组件优先经 [lib/widgets/prism.dart](widgets/prism.dart) 复用 `prism_ui` 原语（缺口在桥接文件补导出），同时引入 `material_ui` 时 `hide` 同名冲突控件，不在 `lib/` 手写替代控件（规格见 [docs/ui-design.md](../docs/ui-design.md)）。
- `SessionController` 消费唯一 `CoreEvent` 流并收敛为不可变 `SessionView`；页面只读 `sessionViewProvider` 并发送语义化命令，不保存会话状态，也不依赖 `CoreSession` 内部状态。
- 用户可见文案一律走 `arb/`，不在 widget 中硬编码中英文。
- 页面级瞬时提示统一经 `NoticeCenter`（`lib/core/notices.dart`）派发；字段校验留在输入框旁，持久状态留在页面上。
- 动画与 `shaders/` 走 `AppMotion` 并遵守 `AppearanceSettings.reduced_motion`（减少动效时降级为静态）。
- 系统目录调起统一经 `launchOrCopyDirectory`（超时或失败降级复制路径并提示）；`WindowDragRegion` 不得遮挡返回按钮或可交互控件。
- 编码反面与性能规则见 [docs/defensive-patterns/README.md](../docs/defensive-patterns/README.md)。
