# Flutter 界面设计规范

圆弧角禁用由 `tool/check_repo_rules.dart` 校验，表面步进、超椭圆主题、字阶与按压无水波纹行为由 `test/widgets/surface_tonal_test.dart` 与 `test/widgets/press_feedback_test.dart` 锁定，性能与休眠约束见 [docs/defensive-patterns/ui-performance.md](defensive-patterns/ui-performance.md)。此处只保留代码与测试无法表达的视觉文法与交互意图。

## 组件选型与 Prism 优先

- 所有标准控件、表面容器、表单输入与反馈原语优先经 [lib/widgets/prism.dart](../lib/widgets/prism.dart) 复用 `prism_ui`（缺口先在桥接层补导出）；同时引入 `package:material_ui/material_ui.dart` 时必须 `hide` 与桥接层同名的冲突控件，不在 `lib/` 手写替代控件。
- 表单字段标题以独立标签置于输入框上方，横排紧凑槽位直接用 `hintText`。
- `lib/widgets/` 与 `lib/features/` 仅承接业务插槽装配、桌面窗口宿主交互或 `prism_ui` 未覆盖的专项组件。

## 表面层级、颜色与形状意图

- **明度台阶优先、无多余描边**：通过 `SurfaceScope`（`page` → `card` → `block` → `inset`）与深色提升层 `ElevatedSurfaceTheme` 区分层级，浮层取 `SurfaceLevel.floatingOf(colorScheme)`；普通卡片与列表行外围不加描边。
- **克制用色**：色彩仅标识选中、激活、错误与核心动作；禁止用 `primaryContainer` / `secondaryContainer` / `tertiaryContainer` 给普通卡片、列表行、图标底框或导航上底色；正文不用 `outline`；分隔线统一取 `dividerColorOf(context)`（禁用 `outlineVariant`），仅桌面侧栏/顶栏边界、输入框轮廓与键盘聚焦环保留线条。
- **连续超椭圆与同心圆角**：所有圆角使用 `AppShape` / 超椭圆原语，嵌套容器满足同心关系 `r_inner = r_outer - padding`；桌面原生窗口控制按钮保留系统方形几何。
- **图标与字阶**：业务图标使用 `Glyphs`/`AppGlyphs` 经 `GlyphIcon`/`AnimatedGlyph` 渲染；排版统一走 `AppTextStyle`。

## 按压反馈分工

- 常规按钮、卡片、列表行与侧栏导航使用无水波纹 `PressSurface`（`PressLook.tint`）；顶栏工具按钮包裹 `ElasticButton`；所有 `showAppModal` 弹窗底部操作栏统一使用 `ModalActionBar`（48px 全宽药丸按钮，破坏性确认采用红字浅底并与 Prism `AlertDialog` 一致）；桌面原生窗口控制按钮保留纯悬停/按下明暗着色，不参与弹性形变。

## 安全区、响应式导航与液态玻璃边界

- **安全区去重**：Android 运行于 `SystemUiMode.edgeToEdge`；宽屏侧栏自带 `SafeArea` 并经 `SidebarContentInset` 剥离该侧水平边距，避免右侧内容区重复退避；悬浮顶栏页面按 `context.appBarInset` 预留高度。
- **返回栈与宽窄屏差异**：一级总览页与设置概览页为导航目的地，不绘返回按钮；每级详情整页推入并逐级退栈，退出全屏观看优先于退栈；Android 根界面在已连接/连接中/重连中时返回将任务移入后台保活语音，未连接时二次返回退出。
- **液态玻璃附着边界**：`LiquidGlass` 仅用于下层有滚动内容或页面正文透出的悬浮组件（聊天悬浮输入栏/操作栏/附件条/斜杠命令面板、频道树底部悬浮语音状态卡、窄屏悬浮底栏与展开侧栏浮层）；桌面固定停靠侧栏与右侧内容面板保持不透明纯色表面。
