# 后端核心链路与生命周期

语音链路见 [音频](audio.md)，图片见 [聊天图片与 TS6 富文本](images.md)，频道权限与文件见 [频道访问、权限组与文件](channels.md)，更新检查见 [架构](architecture.md)。

## Actor 所有权与子状态清理

- `SessionHandle::spawn` 在单线程 Tokio runtime + `LocalSet` 上独占 `tsclient-rs::Client`；所有涉及 `Client` 的外部调用经 MPSC 命令队列串行执行，事件经有界广播派发，原始音频帧不进入事件广播。
- 子域状态（重连、目录、休眠、屏幕共享、媒体传输）私有封装在各子模块中；断线与切频道清理统一收口到 `reset_on_disconnect()` / `reset_on_channel_change()`，且迟到回调必须经连接代次拦截，不得污染新会话。
- 跨 FFI 提示只传稳定 notice code（`voice.*`、`session.*`），详细诊断写后端日志。

## 目录同步、凭据存储、重连与身份升级

- 频道目录接入 `tsclient-rs` 实时频道创建、编辑、移动、删除、描述变更与密码状态变更通知：纯频道变更经独立事件下发且不触发权限探针缓存失效，删除父频道时按整棵子树级联清理订阅与前端描述缓存；`ViewStore` 就绪后周期兜底校对降频至 5 分钟（未就绪时保持 30 秒），服务端拒绝显式列表命令时回退至 `ViewStore` 内存快照，且内容未变时跳过广播。
- 服务器密码、默认频道密码、一次性权限密钥与图片上传凭据（云图床兑换码、自定义 HTTP PUT Bearer token）独立于 `preferences.json` 统一由 Rust `SecretStore` 保管：Windows / iOS / 具备签名 entitlement 的 macOS 由系统钥匙串（Apple 平台使用 Data Protection Keychain）保管 32 字节主密钥并加密 `secrets.enc`（`FLS1`）；macOS ad-hoc 签名构建在 Data Protection Keychain 返回 `-34018` 时自动回退至 App Sandbox 内独立 `0600` 文件 `secrets.json`（不访问旧版登录钥匙串，若发现旧版 `secrets.enc` 则一次性迁移清理）；Android 通过 Keystore AES-256-GCM 封装主密钥存入 `secrets.enc` 文件头（`FLSA`）并在系统备份规则中排除该文件；Linux 使用独立 `0600` 文件 `secrets.json`。读取或解密失败时进入显式锁定态阻断凭据写入且不覆盖旧文件，经前端重置入口归档 `.bak` 后重建主密钥；服务器凭据通过 FFI 仅向界面暴露 `has_*` 布尔位与非敏感字段，一次性权限密钥在 `initserver` 成功后自动清除且自动重连不重发。
- 自动重连仅在非用户主动断开且此前处于已连接状态的异常断线时触发；手动连接/断开递增连接代次，旧重连定时任务失效；自动重连遇到服务器密码（`1028`）或默认频道密码（`781`）错误时立即中止重连并转交前端弹窗输入。
- 本机多身份存储位于 `<data_dir>/identities/`：元数据索引 `index.json` 保存 `schemaVersion`、`activeIdentityId` 及各身份 `id`、`nickname`、`createdAt`，每份身份私钥独立存放在 `<id>.key`（`base64(d):offset`，经 `fsync` + Unix `0600` 原子写入并读回校验，派生 UID 与安全等级由 `.key` 实时计算不冗余落盘）。单份 `.key` 损坏时保留原文件并仅隔离该槽位，其余健康身份不受影响；`index.json` 或旧版 `identity.json` 损坏时进入身份库锁定态阻止写入并保留原文件；旧版 `identity.json` 与 `identity-avatar.bin` 在首次启动时经读回校验后幂等迁移至 `default` 槽位。新建与导入 TS3 `.ini`（两步式只读预览与不覆盖导入，强制常规文件与 64 KiB 上限、严格 DER 与公钥一致性校验、重复公钥拒绝覆盖）均支持单次写盘原子激活；空昵称回退占位昵称 `FlSpeakUser`，激活身份昵称变更同步镜像至 `UiSettings.nickname`。
- 服务器档案可选绑定 `identity_id`（缺省跟随激活身份），建连时若绑定身份缺失则告警回退激活身份；删除身份按顺序校验锁定/缺失、唯一身份、升级中与使用中四重门禁，先提交身份删除再解除关联服务器绑定（不写凭据库，凭据库锁定时仍可删除）并清理对应自头像快照。会话状态、自动重连与安全等级提升均钉死发起建连时的 `connected_identity_id`，不受途中切换激活身份或修改档案绑定影响；连续 3 次建连握手超时或服务端拒绝校验身份（`519`）触发目标身份安全等级提升，挖矿跑在独立 OS 线程且支持取消，完成后回交 Actor 校验代次并串行原子写盘至目标 `<id>.key`。离线自头像快照按身份隔离存放在 `<data_dir>/identity-avatars/<id>.bin`，经 `AvatarDiskQueue` 串行读写并绑定 `connected_identity_id`，不受 `clear_media_cache` 清理影响；档案、凭据库与压缩历史同样通过同目录临时文件 + `sync_all` + 原子 rename 写入且 Unix 权限严格为 `0600`。

## 文本消息、私聊输入状态、遥测与开放协议

- 文本消息经 Markdown 转安全 BBCode 并按块分片，由 Actor 串行发送并等待服务器确认，Dart 仅在确认后清空草稿；戳一下不入聊天历史。
- 本地聊天历史按服务器地址哈希拆分为分片文件（`history/<hash>/seg-*.jsonl`），每片固定条数并保留上限分片以限制磁盘占用；启动时仅载入最近热窗口，聊天区向上滚动时按游标按需分页读取更早分片，旧版单文件历史在读取时一次性迁移并清理；设置页「通用 → 存储与数据」提供本地历史清除入口，可同步删除磁盘分片并清空内存消息与未读计数。
- 私聊“对方正在输入”接收端按 `client_id` 建表并设 6 秒超时，收到该 `client_id` 新私聊、`notifyclientchatclosed`、成员离开或断线时立即清除；发送端对真实非空输入按 4 秒节流发送 `clientchatcomposing`，仅在 6 秒内显式退出或切换私聊目标时发送 `clientchatclosed`。
- 网络遥测只在面板可见期间按 1 Hz 采样，协议 ping 为延迟权威值；响应服务端连接信息查询时合并短时重复请求。已连接且处于 Opus Voice 有效采集期间，后台每 6 秒低频复查丢包率以驱动自适应 FEC（与面板 1 Hz 采样共用 5 秒去重窗口，遇 `2568` 静默熔断并回退本地统计）；由于 TeamSpeak 服务端的 `client2server` 丢包百分比为会话累计均值、长连接后突发丢包响应较慢，控制器结合 60 秒本地保活丢包突发信号并采用较敏感的 `0.5%` 升档门限补偿。
- 开放身份互认与机器人斜杠命令通过 Actor 同线程 `spawn_local` 异步派发以避免阻塞主循环，跨频道探测遇服务端 `524` 防洪错误立即熔断清空队列。

## 低占用休眠与唤醒对齐

- `set_power_mode` 切换 `Foreground` / `ShallowSleep` / `DeepSleep`；断线时保留窗口休眠档位，仅清会话级脏标记。
- **浅休眠**：停发 50 Hz 电平、说话光环与私聊输入状态广播（内部仍维护最新快照与过期清理），语音、心跳、目录、聊天与推流信令保持实时。
- **深休眠**：额外暂停周期兜底校对与开放协议探测，将非强制目录/描述失效/头像/遥测/非活跃流变更折叠为脏标记；文本消息落盘、语音控制、断线重连以及本机推流（`ActivePublish`）与观看（`ActiveWatch`）的流状态与信令始终直通不抑制；本端被移入未知新频道或当前频道被改名时立即补发快照以保持系统通知栏与托盘频道名准确。
- **唤醒**：回 `Foreground` 立即恢复电平并按权威状态补发说话与私聊输入状态，按脏标记确定性补发快照、频道描述失效与头像变更，并在错过周期校对时触发服务端权威目录同步。
- **无头驻留与水合重接**：桌面端使用 `CoreSession.attachOrInit` 将唯一 `SessionHandle` 托管在常驻持久化槽位内，通过 `detachView` 仅中断事件流而不停机；无头期间由轻量镜像响应原生托盘菜单与全局热键（含按住说话），并在收到消息时维持单调消息序号 `seq`。引擎重建时先订阅 `events()` 再调用 `hydrate()` 获取 `SessionHydrationView` 与单次消费的 `UiTransientContextView`（仅含频道/成员选区、页签、作用域、未读游标与不超过 32 条纯文本草稿），结合 `lastSeenMessageSeq` 补全离线未读并折叠水合期缓冲事件；显式退出时经 `shutdownPersistentSession` 或原生 `flspeak_headless_shutdown` 顺序关闭会话与后端日志。
