# 后端核心链路与生命周期

语音链路见 [音频](audio.md)，图片见 [聊天图片与 TS6 富文本](images.md)，频道权限与文件见 [频道访问、权限组与文件](channels.md)，更新检查见 [架构](architecture.md)。

## Actor 所有权与子状态清理

- `SessionHandle::spawn` 在单线程 Tokio runtime + `LocalSet` 上独占 `tsclient-rs::Client`；所有涉及 `Client` 的外部调用经 MPSC 命令队列串行执行，事件经有界广播派发，原始音频帧不进入事件广播。
- 子域状态（重连、目录、休眠、屏幕共享、媒体传输）私有封装在各子模块中；断线与切频道清理统一收口到 `reset_on_disconnect()` / `reset_on_channel_change()`，且迟到回调必须经连接代次拦截，不得污染新会话。
- 跨 FFI 提示只传稳定 notice code（`voice.*`、`session.*`），详细诊断写后端日志。

## 目录同步、重连与身份升级

- 服务端拒绝显式列表命令时回退至 `tsclient-rs` 维护的 `directory_snapshot()`；连接期间按 30 秒周期轮询对齐结构变化，仅内容变动时广播快照。
- 自动重连仅在非用户主动断开且此前处于已连接状态的异常断线时触发；手动连接/断开递增连接代次，旧重连定时任务失效。
- 连续 3 次建连握手超时触发身份等级提升；挖矿跑在独立 OS 线程，不阻塞 Actor 且支持取消；身份、档案与压缩历史通过同目录临时文件 + `sync_all` + 原子 rename 写入，Unix 权限严格为 `0600`。

## 文本消息、遥测与开放协议

- 文本消息经 Markdown 转安全 BBCode 并按块分片，由 Actor 串行发送并等待服务器确认，Dart 仅在确认后清空草稿；戳一下不入聊天历史。
- 网络遥测只在面板可见期间采样，协议 ping 为延迟权威值；响应服务端连接信息查询时合并短时重复请求。
- 开放身份互认与机器人斜杠命令通过 Actor 同线程 `spawn_local` 异步派发以避免阻塞主循环，跨频道探测遇服务端 `524` 防洪错误立即熔断清空队列。

## 低占用休眠与唤醒对齐

- `set_power_mode` 切换 `Foreground` / `ShallowSleep` / `DeepSleep`；断线时保留窗口休眠档位，仅清会话级脏标记。
- **浅休眠**：停发 50 Hz 电平与说话光环广播（内部仍维护最新说话快照），语音、心跳、目录、聊天与推流信令保持实时。
- **深休眠**：额外暂停 30 秒周期轮询与开放协议探测，将非强制目录/头像/遥测/非活跃流变更折叠为脏标记；文本消息落盘、语音控制、断线重连以及本机推流（`ActivePublish`）与观看（`ActiveWatch`）的流状态与信令始终直通不抑制；本端被移入未知新频道时立即补发快照以保持系统通知栏频道名准确。
- **唤醒**：回 `Foreground` 立即恢复电平并按权威状态补发说话状态，按脏标记确定性补发快照与头像变更，并在错过周期轮询时触发服务端权威目录同步。
- **无头驻留与水合重接**：桌面端使用 `CoreSession.attachOrInit` 将唯一 `SessionHandle` 托管在常驻持久化槽位内，通过 `detachView` 仅中断事件流而不停机；无头期间由轻量镜像响应原生托盘菜单与全局热键（含按住说话），并在收到消息时维持单调消息序号 `seq`。引擎重建时先订阅 `events()` 再调用 `hydrate()` 获取 `SessionHydrationView` 与单次消费的 `UiTransientContextView`（仅含频道/成员选区、页签、作用域、未读游标与不超过 32 条纯文本草稿），结合 `lastSeenMessageSeq` 补全离线未读并折叠水合期缓冲事件；显式退出时经 `shutdownPersistentSession` 或原生 `flspeak_headless_shutdown` 顺序关闭会话与后端日志。
