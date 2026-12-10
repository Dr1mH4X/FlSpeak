# 聊天图片与 TS6 富文本

## TS6 官方附件边界

TS6 官方图片消息是含 `msg_type: "ts.file.myts"` 与 `file_id` 的 JSON 文本，字节托管在 myTeamSpeak 附件服务而非自托管 TeamSpeak 服务器。依据自托管连接边界，FlSpeak 仅解析其元数据展示「不支持的图片格式」占位卡片并将原始 JSON 留存本地历史，绝不把 `file_id` 送入 URL 抓取器，发送侧也不伪造 `ts.file.myts`。相关决策见 [.agents/notes/implemented/architecture/2026-10-18-ts6-attachments.md](../.agents/notes/implemented/architecture/2026-10-18-ts6-attachments.md)。

## 第三方图片抓取与 SSRF 策略

- 普通文本链接不预抓取，仅对显式图片语法与图片扩展名整行链接经 Rust `core/session/src/media/images.rs` 按需抓取。
- 抓取器强制拒绝非 http/https、含凭据 URL、官方主机黑名单、环回与私网地址，DNS 解析后固定 IP 发请求并逐跳复检重定向，同时按文件头或 `Content-Type` 校验图片格式。
- **透明代理例外**：显式放行 RFC 2544 网段 `198.18.0.0/15`（TUN/fake-IP 透明代理网关），并支持系统/环境变量代理交由远端解析，避免误杀代理环境同时持续拦截真实私网与环回。
- 尚未接线：磁盘 LRU 缓存、解码后最大像素上限与客户端 EXIF 剥离。

## 自配 HTTP PUT 图床与富文本

- 图床配置（上传根地址、公开访问根地址、可选 Bearer token）必须存于操作系统安全存储（Secure Storage），不落盘至普通偏好或聊天历史；根地址仅接受无凭据/查询/片段的 HTTPS URL（本地回环开发允许 HTTP）并校验官方主机黑名单。
- 上传成功仅凭 2xx 状态码并以公开访问根地址与本地生成的随机文件名拼装 URL，不信任或解析服务端响应正文与重定向；上传失败保留草稿供重试。
- 聊天富文本仅作用于展示层，收发与本地历史始终保留原始文本。
