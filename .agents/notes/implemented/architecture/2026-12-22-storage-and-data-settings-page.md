# Agent Note: 存储与数据三级设置页及媒体缓存清理

Status: implemented

## Problem

「清除聊天记录」原本直接放在「设置 → 通用」二级菜单内，缺少统一承载数据、缓存与日志目录定位以及可重建媒体缓存清理的入口；同时如果清理动作直接绕过 `core/session` 的串行磁盘队列删目录，可能与正在进行的头像、频道图标、频道图片或第三方图片写入发生竞态。

## Decision

- **二级终末页收敛存储与目录入口**：通过 `SettingsCategory.storage`（「设置 → 存储」）承接目录定位与清理动作，一级「数据」分组保留「日志等级」直出，将「清除聊天记录」收纳至该终末页。页面仅保留两个 `ListHeader` 分组：「目录」在桌面端与 Android 上统一展示数据目录、缓存目录与日志目录三行，每行仅显示图标、名称与复制图标按钮（不内联展示绝对路径，点击整行或按钮均写入剪贴板并提示「已复制」）；「清理」不展示磁盘占用大小，避免进入页面时同步扫描目录造成主线程或磁盘 I/O 开销。
- **区分可逆缓存清理与破坏性历史清除**：「清理缓存」直接执行无二次确认弹窗，仅清理可重建媒体缓存并提示「已清理缓存」；「清除聊天记录」保持不可逆确认弹窗（`showAppModal<bool>`）。
- **经 Actor 串行投递至四个磁盘队列**：Rust 新增 `SessionCommand::ClearMediaCache` 并经 FFI 暴露 `CoreSession.clear_media_cache`。Actor 在连接与断开态下统一清理内存中的头像负缓存、冷却表、无哈希拉取记录与远端图片负缓存，并向四个既有 FIFO 磁盘队列分别投递 `ClearAll` / `ClearChannelIcons`，仅删除 `avatars/`、`channel-icons/`、`channel-images/` 与 `remote-images/`，绝不触碰日志、`server-icons/`、`self-avatar.bin`、`preferences.json`、`identity.json`、`secrets.*` 或 `history/`。Dart 侧在 Rust 返回成功后同步清空 `PaintingBinding.instance.imageCache`、`clearMemberAvatarCache` 与 `channelIconProvider`。

## Alternatives considered

- **在目录行内联展示完整绝对路径或增加「打开目录」按钮**：长路径在窄屏和不同系统下易折行混乱，且 Android 不适合直接调用文件管理器；仅提供名称与复制图标按钮保持跨平台一致与界面克制。
- **在设置页展示实时缓存与聊天记录字节占用**：进入页面即递归统计 `cache/` 与 `history/` 会引入额外磁盘遍历与异步闪烁状态；与极简设计目标不符，因此省略体积统计。
- **在 Dart 侧直接递归删除缓存目录**：会绕开 Rust 侧四个 FIFO 媒体队列及内存负缓存，可能与并发写入竞态或残留负缓存状态；复用 Actor 命令与队列任务可保持串行一致。
- **为「清理缓存」也弹确认框**：媒体缓存完全可从远端按需重建，无数据丢失风险，免确认直清可减少多余打断。

## Consequences

- 用户可在所有平台上快速复制数据、缓存与日志目录地址，并独立清理可重建媒体缓存而不影响日志、身份凭据、服务器图标或聊天历史。
- 四个媒体磁盘队列各自承接清理任务，避免与在途落盘交错；残余风险是清理期间仍可能有尚未完成的在途 HTTP 响应按队列顺序在清理后重新写入单条缓存文件，但不会损坏目录或影响持久数据。

## Testing

- Rust 单测与集成测试：`core/session` 验证 `clear_all` / `clear_flat_all` 仅删除目标子目录，以及 `actor_clear_media_cache_removes_rebuildable_dirs_and_preserves_persistent_files` 确认日志与持久文件完好保留。
- Dart 单测与组件测试：`chat_messages_test.dart` 验证 `clearMediaCache` 调用 FFI 并发出信息提示；`settings_page_test.dart` 覆盖 macOS 与 Android 下的目录路径隐藏、复制剪贴板、免确认清缓存与带确认清历史；`settings_hierarchy_e2e_test.dart` 锁定二级菜单入口层级。

## Related

- [聊天图片与 TS6 富文本](../../../../docs/images.md)
- [后端核心链路与生命周期](../../../../docs/backend.md)
- [架构](../../../../docs/architecture.md)
