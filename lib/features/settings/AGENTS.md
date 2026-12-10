# AGENTS.md — 设置与配置

补充根 [AGENTS.md](../../../AGENTS.md) 与 [lib/AGENTS.md](../../AGENTS.md)；三级层级与无小标题规则同时由 `test/features/settings/settings_hierarchy_e2e_test.dart` 锁定。

- **整页推入，不用半屏抽屉**：二三级设置经 `prism_ui` `showExtend(forceFull: true)` 占满主区，不绘制设置侧栏，支持顶栏返回与 `ESC` 逐级退栈；一级概览页作为导航目的地不显示返回按钮。
- **小标题仅限终末页**：一级概览页与二级中转页（「通用」）用无标题卡片，只展示名称、图标与当前值；仅终末设置页使用 `ListHeader` 分组小标题，且仅「外观」页顶部放 `ThemeLivePreview`。
- **文案与合规**：遵守 [docs/defensive-patterns/ui.md](../../../docs/defensive-patterns/ui.md)；未直接依赖源码的文件中不出现模仿或对齐外部项目的名称字样。
