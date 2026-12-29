# Flutter 界面设计规范

圆弧角禁用由 `tool/check_repo_rules.dart` 校验，表面步进、超椭圆主题、字阶与按压无水波纹行为由 `test/widgets/surface_tonal_test.dart` 与 `test/widgets/press_feedback_test.dart` 锁定，性能与休眠约束见 [docs/defensive-patterns/ui-performance.md](defensive-patterns/ui-performance.md)。此处只保留代码与测试无法表达的视觉文法与交互意图。

## 组件选型与 Prism 优先

- **上游组件优先与单向主题链路**：依赖升级或新增交互时优先经 [lib/widgets/prism.dart](../lib/widgets/prism.dart) 采用 `prism_ui` 原生布局、浮层与样式原语（缺口先在桥接层补导出；同时引入 `package:material_ui/material_ui.dart` 时 `hide` 同名冲突控件）；主题与配色转换保持严格单向，统一由主设计系统向下映射。禁止在本地桥接层复制已废弃的组件副本，禁止靠手算差值公式兜底上游内部间距，禁止编写反向转换兼容层或用占位值填充主题语义字段，禁止在包装组件上保留声明却不生效的死参数。
- 表单字段与下拉选择框均以独立标签置于控件上方（通过 `FormSelectField` 共享 `InputDecorationTheme`），横排紧凑槽位直接用 `hintText`。
- `lib/widgets/` 与 `lib/features/` 仅承接业务插槽装配、桌面窗口宿主交互或 `prism_ui` 未覆盖的专项组件。

## 表面层级、颜色与形状意图

- **明度台阶优先、无多余描边**：通过 `SurfaceScope`（`page` → `card` → `block` → `inset`）与深色提升层 `ElevatedSurfaceTheme` 区分层级，浮层取 `SurfaceLevel.floatingOf(colorScheme)`；普通卡片与列表行外围不加描边。
- **分组间距单一来源**：设置与分组列表统一由 `SectionColumn` + `ListHeader` 承载固有 `listSectionGap` 与 `listHeaderGap`；不在分组外层叠加 `bottom` 间距，也不在 `ListHeader` 上下再加 `SizedBox` 或额外垂直内边距。同组内复合控件间距统一按 `infoSectionContentGap`（`8`）。
- **克制用色**：色彩仅标识选中、激活、错误与核心动作；禁止用 `primaryContainer` / `secondaryContainer` / `tertiaryContainer` 给普通卡片、列表行、图标底框或导航上底色；正文不用 `outline`；分隔线统一取 `dividerColorOf(context)`（禁用 `outlineVariant`），仅桌面侧栏/顶栏边界、键盘聚焦环与输入框聚焦/错误态保留线条；输入框常态无描边、靠填充面阶区分，表单下拉选择器通过共享 `InputDecorationTheme` 原语并采用上置标题与输入框保持同源。
- **同心圆角与复合输入聚焦**：所有圆角使用 `AppShape` / 超椭圆原语，嵌套容器保持同心关系 `r_inner = r_outer - padding`，复合输入控件由外层容器统一承载聚焦描边、内层输入无边框（桌面原生窗口控制按钮保留系统方形几何）。禁止在大圆角或胶囊容器内部嵌套小圆角方形聚焦边框。
- **非破坏性媒体裁切**：不规则装饰框仅用于无图时的默认矢量占位，用户或外部上传的位图与 Logo 一律采用标准正圆或轻圆角矩形展示。禁止把不规则几何遮罩直接套在第三方 Logo 或不透明方图上导致图形缺口或露角。
- **图标与字阶**：业务图标使用 `Glyphs`/`AppGlyphs` 经 `GlyphIcon`/`AnimatedGlyph` 渲染；排版统一走 `AppTextStyle`。

## 交互态几何与按压反馈

- **交互态几何统一与单一热区**：同级独立控件与触发器统一使用一致的几何语言（正圆或全胶囊），且 hover、pressed、selected 的形状与内缩一致；列表行严格遵循单一交互范围——单动作行仅保留整行响应，多动作行改为静态行底配独立子控件；导航激活指示器与悬停底纹在视觉上清晰分离。禁止同一行内出现「整行高亮 + 局部子控件高亮」的双重 hover 嵌套，禁止误把隐藏无障碍语义（如 `ExcludeSemantics`）当成拦截桌面端指针事件，禁止在同组列表或相邻控件中混用直角、小圆角与全胶囊。

- 常规按钮、卡片、列表行与侧栏导航使用无水波纹 `PressSurface`（`PressLook.tint`）；顶栏工具按钮包裹 `ElasticButton`；所有 `showAppModal` 弹窗底部操作栏统一使用 `ModalActionBar`（48px 全宽药丸按钮，破坏性确认采用红字浅底并与 Prism `AlertDialog` 一致）；桌面原生窗口控制按钮保留纯悬停/按下明暗着色，不参与弹性形变。

## 安全区、响应式导航与液态玻璃边界

- **安全区去重**：Android 运行于 `SystemUiMode.edgeToEdge`；宽屏侧栏自带 `SafeArea` 并经 `SidebarContentInset` 剥离该侧水平边距，避免右侧内容区重复退避；悬浮顶栏页面按 `context.appBarInset` 预留高度。
- **返回栈与宽窄屏差异**：一级总览页与设置概览页为导航目的地，不绘返回按钮；每级详情整页推入并逐级退栈，退出全屏观看优先于退栈；Android 根界面在已连接/连接中/重连中时返回将任务移入后台保活语音，未连接时二次返回退出。
- **液态玻璃附着边界**：`LiquidGlass` 仅用于下层有滚动内容或页面正文透出的悬浮组件（聊天悬浮输入栏/操作栏/附件条/斜杠命令面板、频道树底部悬浮语音状态卡、窄屏悬浮底栏与展开侧栏浮层）；桌面固定停靠侧栏与右侧内容面板保持不透明纯色表面。

## 浮层层级与过渡动效

- **合成安全的动效与玻璃表面**：搜索栏、弹窗、抽屉等进出场动画统一复用设计系统或脚手架既有过渡原语，并尊重系统的减弱动态效果设置。禁止在毛玻璃或背景折射组件外层叠加普通透明图层（易打断底层采样产生黑边），禁止用裁切高度的方式拦腰截断带圆角和阴影的悬浮容器，禁止让浮层出现或消失推动主内容区滚动边距跳动，禁止按页面重复手写零散的 `AnimationController`。
- **视口适配的浮层与信息层级**：宽屏桌面端优先使用锚定在触发器附近的轻量无遮罩 Popover，移动端窄屏再退回按内容自适应高度（带最大高度上限）的 BottomSheet；选择列表优先单层拍平，有真实头像或标识的实体统一展示真实图像，不堆砌重复副标题。禁止在桌面宽屏直接套用全宽带黑幕的移动端抽屉，禁止给窄屏抽屉设置过大的固定最小高度造成大片空白，禁止把动态长度列表塞进贴底或受限空间的触发菜单导致遮挡主栏。
