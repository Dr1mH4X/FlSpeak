# Agent Note: 频道树折叠未读、分片聊天历史与桌面快捷键扩展

Status: implemented

## Problem

在大型 TeamSpeak 服务器与长时间驻留场景下，日常高频交互存在三类效率与性能瓶颈：第一，频道树不支持父节点折叠记忆与未读数提示，子频道层级较深时寻找活跃房间成本高；第二，聊天区缺少回到底部未读胶囊、会话内关键词搜索高亮定位、斜杠命令与 `@` 成员提及的键盘补全以及设置页清除本地聊天历史入口，同时单文件 `messages.jsonl` 在消息增多后启动载入与尾部重写成本持续上升；第三，桌面快捷键缺少小键盘与 `F13`–`F24` 按键支持，也不支持绑定“断开连接”与“开关屏幕共享”动作。

## Decision

- **按服务器分片的本地聊天历史与按需分页**：在 `core/session` 存储层将本地聊天历史按服务器地址哈希拆分为 `history/<sha256_hex32>/seg-XXXXXX.jsonl` 分片（每片 `200` 条、上限 `50` 片），以 `(shard_id << 20) | line_index` 编码稳定游标；启动与水合仅加载最近热窗口（`100` 条）及 `has_more_history` / `oldest_history_cursor`，旧版单文件 `messages.jsonl` 在首次读取时一次性迁移并移除。前端 `ChatPane` 滚至顶部附近（`pixels <= 160`）时经 `loadOlderHistory` 按游标向上分页，头插时使用 `ListController.jumpToItem` 锚定原顶部可见消息，不在长历史下触发全量加载或跳底；设置页「通用」二级菜单提供带确认弹窗的本地历史清除入口，可同步删除磁盘分片并清空内存消息、分页缓存与未读计数。
- **线性展开与局部重建的频道树折叠与未读聚合**：在 `SessionPreferences.collapsedChannels`（同步落盘至 Rust `UiSettings.collapsed_channels`）按服务器持久化折叠父节点集合。纯函数 `flattenChannelTree` 以 `O(N)` 展开可见行并输出隐藏后代到最顶层折叠祖先的映射，`aggregateVisibleChannelUnread` 以 `O(U)` 将未读数累加到折叠祖先上。`ChannelPanel` 对折叠集合与未读表使用窄 `.select` 与独立引用缓存，并只向每行 `MemoBuilder.inputs` 传入该行自身状态与计数；展开/折叠按钮与未读徽标设置独立语义容器节点。
- **聊天补全、回到底部胶囊与安全搜索高亮**：斜杠命令与 `@` 提及统一收口到纯解析器 `resolveChatAutocomplete` / `applyChatAutocomplete`（抑制 IME 组词期拦截），以 `ValueNotifier` 维护高亮索引与 Esc 忽略词元，通过 `PrismListView` 按固定行高渲染，确保上下键切换零 `ChatPane` 重建。回到底部胶囊与未读计数同样由 `ValueNotifier` 驱动，在用户上翻后收到新消息时零消息行重建。会话内搜索复用 `Prism` `SearchField`，以 `O(M)` 缓存匹配索引，按行传入高亮参数确保游标步进最多重建 `2` 个可见消息行；`MessageContent` 在 GFM、`<color>` 与 `<u>` 之后追加 `_SearchHighlightInlineSyntax`，并用带查询词与激活状态的 `ValueKey` 触发重解析，避免破坏 Markdown 链接或代码跨度。
- **桌面快捷键键码与动作扩展**：新增 `HotkeyAction.disconnect`（可在 `connected` / `connecting` / `reconnecting` 下触发，宽屏工作区断开后返回连接页）与 `HotkeyAction.toggleScreenShare`（要求已入频道，带重入守卫与最小化/隐藏窗口唤起），Rust 无头托盘镜像同步支持 `disconnect`。按键表扩展全部 `17` 个小键盘键与 `F13`–`F24`（因 macOS Carbon `Events.h` 止步于 `F20`，macOS 映射 `F13`–`F20`，Windows 与 Linux 映射 `F13`–`F24`）；Windows 低级钩子以 `0x10000 | VK_RETURN` 配合 `LLKHF_EXTENDED` 区分主键盘与小键盘回车；Linux `keycode_to_portal_trigger` 同步补齐 `F13`–`F24` 与全部 `KP_*` Portal 键名，并由 `hotkey_native_parity_test.dart` 机械锁定跨端一致性。

## Alternatives considered

- **继续使用单文件 `messages.jsonl` 并增大内存热窗口**：实现改动更小，但每次清理或压缩仍需重写整份历史文件，且启动加载随历史线性恶化；分片追加写与按需游标分页把日常读写与内存开销固定在常量热窗口内。
- **通过 `setState` 维护滚动回底胶囊与补全高亮索引**：代码最直观，但滚动时或收到新消息以及连按方向键时都会触发整块 `ChatPane` 重建；改用 `ValueNotifier` 局部监听可将热路径消息行重建降为 `0`。
- **在 Markdown 渲染前用正则直接插入高亮标记**：容易破坏 URL、行内代码与 `<color>` 标签结构；将 `_SearchHighlightInlineSyntax` 放在 GFM 与自定义内联语法之后可保持富文本结构完整。
- **在 macOS 上强行伪造 `F21`–`F24` 映射**：Carbon 键码定义止步于 `F20`，伪造值会在系统层误绑或注册失败；按平台实际能力显式返回 `null` 并在录制器给出不支持提示更稳妥。

## Consequences

- 大频道树（`240` 频道 / `300` 成员）与长聊天记录（`500` 消息）保持视口级虚拟化与严格有界的局部重建；聊天历史磁盘占用受分片上限约束且支持设置页一键清空。
- 跨端桌面快捷键覆盖小键盘与扩展功能键并补齐断开连接/开关屏幕共享能力；Linux Portal 触发键名与 Dart 键码表由自动化测试锁死，避免后续增键漏配。
- 残余风险是当前会话内搜索仅检索已加载进内存的热窗口与已分页历史，更早磁盘分片需用户点击“加载更早消息”或滚至顶部载入后再匹配；Windows/Linux 原生钩子与 Portal 的真实键入仍需在对应桌面环境做手工回归验证。

## Testing

- Rust 单测与集成测试：`cargo test -p session -p flspeak_ffi --all-features`（分片轮转、游标分页、作用域过滤、旧版单文件迁移、连接/断开态清空历史、无头断开快捷键、`collapsed_channels` 设置校验与迁移）。
- 偏好、模型、组件与端到端测试：`chat_messages_test.dart`、`channel_tree_model_test.dart`、`chat_autocomplete_test.dart`、`chat_search_test.dart`、`workspace_page_test.dart`、`chat_pane_test.dart`、`settings_page_test.dart`、`settings_hierarchy_e2e_test.dart`、`hotkeys_test.dart`、`hotkey_native_parity_test.dart`、`app_test.dart`。
- 确定性计数性能回归测试：`workspace_performance_test.dart` 验证大频道树虚拟化、折叠与单频道未读隔离重建，以及长聊天回底未读与补全方向键零消息行重建、搜索步进最多 `2` 行重建与头插锚定。

## Related

- [架构](../../../../docs/architecture.md)
- [后端核心链路与生命周期](../../../../docs/backend.md)
