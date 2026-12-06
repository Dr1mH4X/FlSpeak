# Flutter 界面文案与操作按钮

禁用 `Tooltip`/`tooltip:`、`SnackBar`、`package:flutter/material.dart` 与圆弧角 API 由 `tool/check_repo_rules.dart` 校验；以下为界面文案与视觉判断准则：

## 操作按钮与文案

- 按钮文字已清楚表达意图时只显示按钮文字，不在旁侧或 `subtitle` 重复解释；图标按钮通过 `semanticLabel` 或 `Semantics` 提供无障碍名称（`MaterialLocalizations.*Tooltip` 仅作语义文案）。
- 说明文案只用于三类情形：破坏性/不可逆操作警告、按钮禁用的原因、复杂表单输入框旁的校验提示（不放操作按钮旁）。
- 禁止向终端用户泄漏技术实现细节（轮询/采样频率、限流等待、协议库缺陷或架构妥协）；只陈述用户关心的事实与下一步操作。

## 组件复用与视觉禁令

- 交互控件、表面容器与反馈原语优先经 [lib/widgets/prism.dart](../../lib/widgets/prism.dart) 复用 `prism_ui`（缺口在桥接文件补导出），同时引入 `material_ui` 时 `hide` 同名冲突控件，不手写重复控件。
- 禁止在按钮或卡片上使用 `0.94` 缩放按压，禁止在普通卡片或设置行外围添加描边或图标色块底框（规格见 [../ui-design.md](../ui-design.md)）。
