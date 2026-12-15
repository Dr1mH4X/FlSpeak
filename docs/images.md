# 聊天图片与 TS6 富文本

## TS6 官方附件边界

TS6 官方图片消息是含 `msg_type: "ts.file.myts"` 与 `file_id` 的 JSON 文本，字节托管在 myTeamSpeak 附件服务而非自托管 TeamSpeak 服务器。依据自托管连接边界，FlSpeak 仅解析其元数据展示「不支持的图片格式」占位卡片并将原始 JSON 留存本地历史，绝不把 `file_id` 送入 URL 抓取器，发送侧也不伪造 `ts.file.myts`。相关决策见 [.agents/notes/implemented/architecture/2026-10-18-ts6-attachments.md](../.agents/notes/implemented/architecture/2026-10-18-ts6-attachments.md)。

## 第三方图片抓取与 SSRF 策略

- 普通文本链接不预抓取，仅对显式图片语法与图片扩展名整行链接经 Rust `core/session/src/media/images.rs` 按需抓取。
- 抓取器强制拒绝非 http/https、含凭据 URL、官方主机黑名单、环回与私网地址，DNS 解析后固定 IP 发请求并逐跳复检重定向，同时按文件头或 `Content-Type` 校验图片格式。
- **透明代理例外**：显式放行 RFC 2544 网段 `198.18.0.0/15`（TUN/fake-IP 透明代理网关），并支持系统/环境变量代理交由远端解析，避免误杀代理环境同时持续拦截真实私网与环回。
- 尚未接线：磁盘 LRU 缓存、解码后最大像素上限与客户端 EXIF 剥离。

## 聊天图片上传（TS 服务器文件与自定义 HTTP PUT）

- 图片上传提供显式模式切换，默认使用当前已连接 TeamSpeak 服务器的频道文件目录（TS6 S3 服务器自动走 S3 预签名上传，TS3 走 TCP 传输），也可切换至自定义 HTTP PUT 图床；切回服务器文件模式时保留已填写的 HTTP PUT 配置，且服务器文件模式失败时绝不静默回退到外部图床。
- 服务器文件模式仅支持当前所在频道的频道聊天，图片以 UTC 时间戳前缀写入 `/flspeak-images/<YYYYMMDD-HHMMSS>-<8hex>.<ext>`（无建目录权限时每连接回退一次至根目录）并发送 `![](<tsfile://<cid><percent-encoded-path>>)`；读取侧严格以消息自身 `target_id` 钉死频道权限、校验 20 MiB 双阶段上限与 PNG/JPEG/GIF/WebP 魔数白名单，并通过 singleflight 去重、每服务器磁盘 LRU 缓存与单连接并发上限控制开销，频道加锁或失败时在图片卡片原位降级提示并提供重试。
- 自定义 HTTP PUT 图床配置（上传根地址、公开访问根地址、可选 Bearer token）存于操作系统安全存储（Secure Storage），不落盘至普通偏好或聊天历史；根地址仅接受无凭据/查询/片段的 HTTPS URL（本地回环开发允许 HTTP）并校验官方主机黑名单，旧版已有合法图床配置自动无损迁移至自定义图床模式。
- 上传成功仅凭 2xx 状态码并以公开访问根地址与本地生成的随机文件名拼装 URL，不信任或解析服务端响应正文与重定向；上传失败保留草稿供重试。
- 全屏媒体查看器支持复用跨平台导出保存当前图片、双指/滚轮/双击缩放平移以及桌面端方向键切换与 `Esc` 关闭，并遵循系统减弱动态效果设置。
- 聊天富文本仅作用于展示层，收发与本地历史始终保留原始文本。
