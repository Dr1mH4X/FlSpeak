# Agent Note: 设置页两级分组目录与终末页统一规范

Status: implemented

## Problem

设置模块随提示音、全局快捷键、图片上传与存储清理等功能持续扩展，原有的二级「通用」中转菜单逐渐膨胀为混装多领域入口与应用行为选项的杂物桶，导致语音客户端最高频的「语音」「提示音」「屏幕共享」均被埋在第三层，一级概览则只剩四行无分组入口；同时「外观」在二级即使用分组小标题，原有「仅三级允许小标题」的统一口径实际上已经失效，「语音」与「图片上传」页内部也存在缺失小标题的配置段。

## Decision

- **取消「通用」中转页，收敛为两级导航**：一级设置页作为分组目录（`通话`、`偏好`、`数据`、`其他`）直接展示各模块入口与高频独立控件；所有功能详情页统一为二级终末页，经 `prism_ui` `showExtend(forceFull: true)` 整页推入，返回或 `ESC` 一次退回一级目录；删除 `GeneralSubcategory` 双层状态机，由单一 `SettingsCategory?` 驱动导航与生命周期收尾（离开 `SettingsCategory.voice` 结束测试麦克风）。
- **高频独立项直出 L1，延迟硬件查询留在终末页**：「语言」「关闭至托盘（仅桌面）」「日志等级」「自动检查更新」均为零副作用单步操作，直接置于一级对应分组内即点即用；「麦克风 / 扬声器」设备选择继续留在「语音」终末页，避免窄屏常驻设置标签触发 `audioDevicesProvider` 硬件枚举，也保持设备切换与「测试麦克风」同页联动。
- **一级目录与配置终末页统一使用 `ListHeader` 分组**：取消「非终末页禁小标题」约束，补齐「语音」页「显示」小标题与「图片上传」页「服务」小标题；「关于」页维持原有独立 `AboutCard` 卡片布局，不强行改为列表页。
- **分组与条目文案精简无连接词**：一级四组标题采用双字名词（`通话`、`偏好`、`数据`、`其他`），存储页标题同步精简为「存储」。

## Alternatives considered

- **保留一级无小标题并平铺全部终末页**：虽能减少一层点击，但一级会变成十余行无结构长列表，扫读成本高于分组目录。
- **将「自动检查更新」移入「关于」、将「日志等级」移入「存储」**：虽可进一步压缩一级行数，但排障切换日志等级需要翻入「存储」查找，直觉性更差；保留二者在一级「数据」「其他」分组内直出既紧邻相关入口，又支持单步切换。
- **将音频设备或降噪/按住说话开关拆到一级目录**：会在设置标签常驻时提前触发音频设备枚举，并割裂「按住说话」与动态快捷键行、「设备选择」与「测试麦克风」的同页联动。

## Consequences

- 语音、提示音、快捷键、屏幕共享、图片上传与存储入口均从三次点击降为两次点击，四个独立应用项在一级单步生效，深链（如提示横幅直达图片上传设置）也只需传递单一 `SettingsCategory`。
- 一级目录与各配置型二级终末页共享同一套 `generateSection` / `ListHeader` 视觉文法，测试断言与导航辅助函数同步简化。

## Testing

- 层级与导航回归：[`test/features/settings/settings_hierarchy_e2e_test.dart`](../../../../test/features/settings/settings_hierarchy_e2e_test.dart) 覆盖一级四组 `ListHeader` 与直出控件、二级终末页 `ListHeader` 与 `ESC`/返回单步退回一级目录。
- 组件与集成回归：[`test/features/settings/settings_page_test.dart`](../../../../test/features/settings/settings_page_test.dart)、[`test/app_test.dart`](../../../../test/app_test.dart) 与 [`test/widgets/compact_navigation_shell_test.dart`](../../../../test/widgets/compact_navigation_shell_test.dart)。

## Related

- [已归档：设置页三级导航与小标题收敛规范](../../archived/architecture/2026-11-07-settings-three-level-navigation-and-subheadings.md)
- [存储与数据设置页及媒体缓存清理](2026-12-22-storage-and-data-settings-page.md)
- [设置目录约束](../../../../lib/features/settings/AGENTS.md)
