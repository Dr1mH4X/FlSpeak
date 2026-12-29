# Flutter 界面文案、操作按钮与无障碍

禁用 `Tooltip`/`tooltip:`、`SnackBar`、`package:flutter/material.dart`、圆弧角 API 与 `NoticeCenter` 通知句号由 `tool/check_repo_rules.dart` 校验；以下为界面文案、视觉与无障碍语义准则：

## 操作按钮与文案

- 按钮文字已清楚表达意图时只显示按钮文字，不在旁侧或 `subtitle` 重复解释；图标按钮通过 `semanticLabel` 或子级 `Semantics` 提供无障碍名称（`MaterialLocalizations.*Tooltip` 仅作语义文案）。
- 说明文案只用于三类情形：破坏性/不可逆操作警告、按钮禁用的原因、复杂表单输入框旁的校验提示（不放操作按钮旁）。
- 禁止向终端用户泄漏技术实现细节（轮询/采样频率、限流等待、协议库缺陷、架构妥协或以「密钥」「私钥」代指用户身份）；只陈述用户关心的事实与下一步操作。

## 组件复用与视觉禁令

- 交互控件、表面容器与反馈原语优先经 [lib/widgets/prism.dart](../../lib/widgets/prism.dart) 复用 `prism_ui`（缺口在桥接文件补导出），同时引入 `material_ui` 时 `hide` 同名冲突控件，不手写重复控件。
- 表单下拉选择框统一使用 [lib/widgets/prism.dart](../../lib/widgets/prism.dart) 的 `FormSelectField` 共享 `InputDecorationTheme`（常态无描边、仅聚焦与错误态显描边）并配独立上置标题，不把设置行样式混入表单。
- `PopupAnchor` 与 `PopupMenu` 的菜单项回调在关闭动效结束后延迟触发，凡传入 `PopupMenuItem.onPressed` 的 `State` 回调开头必须加 `if (!mounted) return;` 守卫（涉及互斥操作时一并检查 `_busy`），避免弹窗销毁后触发 `setState` 异常。
- 禁止在按钮或卡片上使用 `0.94` 缩放按压，禁止在普通卡片、输入框常态或设置行外围添加描边或图标色块底框。
- 上游组件优先与单向主题链路、合成安全的动效与玻璃表面、视口适配的浮层与信息层级、交互态几何统一与单一热区、同心圆角与非破坏性媒体裁切的原则与禁止项统一归属 [../ui-design.md](../ui-design.md)。

## 无障碍语义

交互组件必须产出单层、具名、状态真实的语义节点（桥接契约由 [prism_test.dart](../../test/widgets/prism_test.dart) 锁定）：

- **单层交互节点**：`PressSurface`、`Card`、`AnimatedInkWell`、`IconButton` 自带按钮语义边界；补充名称或展开态时把 `Semantics(label:, expanded:)` 放进子级（或用 `IconButton(semanticLabel:)`），不在外层叠加 `Semantics(button: true)`，以免无 `onTap` 的外层按钮在 macOS 吞掉 `AXPress`。整行已可点击时（如设置下拉、目录复制行），尾部控件用 `OptionsValueButton(embedded: true)` 或 `ExcludeSemantics` 消除按钮套按钮（`ExcludeSemantics` 仅移除无障碍语义，不拦截指针事件；热区归属见 [../ui-design.md](../ui-design.md)）。
- **桥接防 `AXUnknown`**：静态分组行（`DecorationListItem(onPressed: null)`）、按钮（`IconButton`/`TextButton`/`FilledButton`/`OutlinedButton`/`TonalButton`）与底部弹层（`SnapSheetRoute`）统一经 [lib/widgets/prism.dart](../../lib/widgets/prism.dart) 引入。桥接层让静态行绕开 `RenderCardSurface` 禁用按钮边界、让 macOS 禁用按钮降级为只读语义（规避 Flutter macOS 引擎 `kDisabled` 隐藏角色与子节点的限制），并让 `SnapSheetRoute` 在入场动画期间同步语义变换与路由边界。
- **互斥选中态**：分段标签、导航目的地、单选行与选项卡片使用 `inMutuallyExclusiveGroup: true` 配合 `checked` 与 `selected`（如 `SegmentedControl`、`GlyphSegmentedControl`、`DecorationListItem(radio: true)`），不叠加 `button: true`，使 macOS 以 `AXRadioButton` 暴露 `AXValue` 选中态。
- **表单、开关与链接**：所有 `TextField` 外包 `Semantics(label:)`，必填星号合入同一 `Text.rich` 并在 `TextSpan` 上置 `semanticsLabel: ''`；输入框附属操作按钮作为 `TextField` 语义兄弟节点排布（如 `SearchField`），不放进 `prism_ui` `InputDecoration.suffixIcon`（会被 macOS `FlutterTextField` 隐藏）；所有 `Switch` 必传 `semanticLabel`；链接用单层 `Semantics(container: true, link: true)`，不重复声明与子 `Text` 同名的 `label`，也不在链接内嵌套按钮。
- **已知 macOS 引擎边界**：Flutter macOS 引擎当前会为所有 `AXPlatformNodeCocoa` 默认上报 `collapsed`、`FlutterTextField` 未聚焦时不暴露 `AXTitle`/`AXPlaceholderValue`/`AXSecureTextField`、`ModalBarrier` 映射为 `AXStaticText`，且未实现 `AXIdentifier` 与 `dialog`/`sheet` 角色；排查 macOS AX 树时勿在 Dart 侧为此堆叠无效包装。
