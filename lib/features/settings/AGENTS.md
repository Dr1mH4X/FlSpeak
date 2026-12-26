# AGENTS.md — 设置与配置

补充根 [AGENTS.md](../../../AGENTS.md) 与 [lib/AGENTS.md](../../AGENTS.md)；两级分组层级与终末页小标题规则同时由 `test/features/settings/settings_hierarchy_e2e_test.dart` 锁定。

- **两级导航与整页推入**：一级设置页作为分组目录直接承载高频行内控件与各模块入口，不再设中转菜单；二级终末页经 `prism_ui` `showExtend(forceFull: true)` 占满主区，不绘制设置侧栏，支持顶栏返回与 `ESC` 直接退回一级目录；一级目录作为导航目的地不显示返回按钮；弹窗、抽屉与从「关于」进入的只读合规页（「开源软件声明」）不计入配置导航层级。
- **分组小标题规则**：一级分组目录与配置型二级终末页使用 `ListHeader` 分组；仅「外观」页顶部放 `ThemeLivePreview`，「关于」页保留独立身份卡片布局。
- **文案与合规**：遵守 [docs/defensive-patterns/ui.md](../../../docs/defensive-patterns/ui.md)；未直接依赖源码的文件中不出现模仿或对齐外部项目的名称字样。
