# Agent Note: 自头像离线快照

Status: implemented

## Problem

连接页的身份卡与「管理身份」对话框只在有活跃服务器会话时读取自头像。应用重启或掉线后会话进入 Disconnected，`SessionView.selfClient` 为空，`memberAvatarProvider` 没有可用的服务器上下文，界面回退到昵称缩写圆。Rust 侧虽然已有按服务器和头像哈希组织的头像磁盘缓存，但离线时拿不到哈希，也没有读取入口。用户期望重新打开应用时仍能看到上次看到的自己头像。

## Decision

- **按身份分槽快照**：每份本机身份各自保留一份最近一次成功看到的自头像快照，不按服务器分槽（身份存储与多身份架构见[多身份管理与 TS3 .ini 身份导入](../architecture/2026-12-29-multi-identity-and-ts3-ini-import.md)）。快照语义是[自头像](../../../../docs/GLOSSARY.md)在服务器侧的最近一次快照，不引入独立的本地资料头像。
- **Rust 持久化**：快照文件为 `<应用支持目录>/identity-avatars/<id>.bin`，与 `preferences.json` 位于同一数据目录（旧版单槽 `identity-avatar.bin` 在多身份迁移时自动迁入 `identity-avatars/default.bin`）。读写与清空由 `core/session` 的 `media/self_avatar` 模块负责，不进入 `preferences.json`，也不复用 `avatars/` 的 512 个 / 32 MiB LRU 预算，且 `clear_media_cache` 不触碰 `identity-avatars/`。
- **单一 FIFO 阻塞线程**：快照的读取、写入与清理都通过 `AvatarDiskQueue` 的阻塞工作线程串行执行；该队列同时承载成员头像缓存，保证「写入快照」与随后的「读取快照」严格有序，且不阻塞 Actor 主线程。
- **原子写**：写入复用 `media/cache` 的 `write_atomic`，先写同目录临时文件再原子替换目标文件；写盘失败只记录警告。
- **读取校验**：`load_self_avatar_snapshot` 读取时校验身份 ID 为安全单段标识、文件存在、非空、`<= 1 MiB` 且通过 `media/avatars` 的 `is_supported_image`（PNG / JPEG / GIF / WebP）；缺失、损坏或超限时记录警告并返回 `None`，不阻塞启动。
- **刷新与清理规则**：快照读写与清空严格绑定当前会话的 `connected_identity_id`。Actor 拉取到自己的非空头像字节时覆盖对应身份槽位；本机上传自头像成功立即写入上传字节；本机删除自头像成功立即清空对应槽位；删除身份时同步入队清理 `<id>.bin`。加载中、拉取失败、服务器返回 `null`、断线、重启、移除服务器都保留现有快照。
- **`null` 不自动清空**：当前 FFI 把「服务器没有头像」与「无权读取 / 未找到」都映射成 `None`，自动清空会因权限不足误删有效快照。连接期间服务器返回 `null` 时界面仍显示缩写圆，快照只用于未连接、加载中与加载失败的兜底。
- **FFI 只读入口**：`CoreSession::load_self_avatar_snapshot(identity_id: Option<String>)` 返回 `Option<Vec<u8>>`（`identity_id` 为 `None` 或空白时解析为当前激活身份 ID，经水合镜像直读而不排队阻塞在建连命令之后）。`main()` 在 `runApp` 前预加载并写入 `identityAvatarInitialBytesProvider`；Dart 只保留内存快照，收到自头像变更、切换激活身份或上传/删除完成后再次调用 FFI 刷新内存兜底。
- **界面统一**：桌面身份卡、窄屏身份条与「管理身份」对话框共用 `identityAvatarProvider`；离线时头像保持不可点，「管理身份」按钮照常打开对话框。
- **不过期**：不设 TTL、不降透明度、不增加「离线」或「上次同步」文案。快照只在新头像到达或本机删除时变化。

## Alternatives considered

- **Dart 侧独立文件**：由 Flutter 直接读写 `identity-avatar.bin`，实现简单且不需要 FFI；但把媒体缓存与磁盘持久化留在界面层，破坏「Dart 只负责 UI 与 WebRTC」的边界，也绕开了 Rust 的单一 FIFO 写盘线程。
- **复用 Rust `avatars/` 缓存并扫描最新文件**：离线时没有头像哈希，扫描可能重新翻出已删除或别的服务器的旧文件，还与 LRU 淘汰竞争。
- **写入 `preferences.json` 的 base64 字段**：最多 1 MiB 的二进制会让设置文件膨胀，且混淆设置与图像数据。
- **按服务器分槽**：身份卡面向选中的本机身份展示「你是谁」，同一身份连接不同服务器时按服务器再细分槽位会增加来源元数据与合并策略复杂度；按身份分槽已能隔离多身份自头像，且每份身份只需保留最近一次看到的自头像快照。
- **服务器返回 `null` 就清空**：实现简单，但会把权限不足或未找到当成头像已删除，丢失有效快照。
- **过期提示或 TTL**：会让头像再次消失，或引入与现有界面文案约束冲突的说明文字。

## Consequences

- 每份身份快照最多占用 1 MiB，与成员头像缓存各存一份；成员头像缓存的 LRU 淘汰、按服务器清理与 `clear_media_cache` 都不会影响 `identity-avatars/<id>.bin`。
- 上传/删除命令返回前，快照写入或清空已经进入同一 FIFO 队列；随后由 Dart 发起的 `load_self_avatar_snapshot` 排在它之后，因此读到的就是最新状态，不需要额外的完成事件。
- 自头像拉取路径在把字节交给等待者之前先排队写入快照，Dart 侧的刷新同样能看到新文件。
- 启动时多一次 FFI 读盘；文件缺失或损坏时返回 `None`，界面直接使用内存初始值（为空时显示缩写圆）。
- 服务器返回 `null` 时，连接期间界面显示缩写圆；断开后快照重新出现。这是「当前服务器状态优先、离线用最近快照」的有意取舍。
- 若以后要区分「确认无头像」与「读取失败」，需要给 `ClientView` 增加头像标志或让拉取返回三态，再考虑在确认无头像时清空快照。

## Testing

- `core/session` 的 `media::self_avatar` 测试覆盖保存/读取/清空、原子写无残留、超限与不支持格式的拒绝，以及空 store path 的安全处理。
- `media::avatars` 的 FIFO 队列测试覆盖快照保存后读取到最新值、清空后读到 `None`，以及 `avatars/` 的孤儿清理不影响根目录快照。
- Actor 测试覆盖默认与非默认 `connected_identity_id` 的上传写入快照、删除清空快照、网络拉取与磁盘命中写入快照、断线保留快照、`NotFound`/`None` 保留快照，以及跨身份槽位隔离。
- Session 集成测试覆盖 `LoadSelfAvatarSnapshot` 命令从 store 读取快照。
- Flutter 测试覆盖离线、加载中、服务器返回 `null`、拉取失败、上传/删除后的 FFI 刷新、三处界面统一兜底与离线不可点击。
