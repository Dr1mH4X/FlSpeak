# 聊天图片与 TS6 富文本

## TS6 官方附件边界

TS6 官方图片消息是含 `msg_type: "ts.file.myts"` 与 `file_id` 的 JSON 文本，字节托管在需账号鉴权的 myTeamSpeak 附件服务而非 TeamSpeak 服务器文件区。因 FlSpeak 不集成 myTeamSpeak 账号与鉴权附件服务，仅解析其元数据展示「不支持的图片格式」占位卡片并将原始 JSON 留存本地历史，绝不把 `file_id` 送入 URL 抓取器，发送侧也不伪造 `ts.file.myts`。相关决策见 [.agents/notes/implemented/architecture/2026-10-18-ts6-attachments.md](../.agents/notes/implemented/architecture/2026-10-18-ts6-attachments.md)。

## 第三方图片抓取与 SSRF 策略

- 普通文本链接不预抓取；第三方图片抓取统一经 Rust `core/session/src/media/images.rs` 裁决，默认仅对本地 `remote-images/` 缓存命中与自动加载白名单（FlSpeak 云图床精确源站 `https://i.146514.xyz`，以及当前处于 `customHttpPut` 模式时配置的 `http_put_public_base` 源站与路径段前缀）免确认联网。
- 非白名单且未命中本地缓存的外部图片（含 `[img]`、Markdown `![]()`、整行裸图链与自标题链接）零外连，统一在 `RemoteImage`（覆盖聊天正文、媒体墙与全屏查看器）原位展示「点击加载外部图片」占位卡片（不显示域名或 URL）；点击后弹出含完整 URL（点击链接即复制）及「取消 / 加载图片」双按钮的确认框。确认状态仅在当前会话视图内存中按精确 URL 共享，切换频道、切换聊天目标、断线或重启即清空；若再次进入时已命中本地磁盘缓存则直接显示、不再弹窗。
- 自动加载遇到 `30x` 重定向时逐跳复检白名单，跳出白名单立即中止并转为确认门禁；对 `ConfirmationRequired` 以外的抓取失败维护 `60 秒` 内存负缓存（上限 `512` 条）避免反复请求，仅在用户显式点击「加载图片」或「重试」时绕过负缓存。
- 抓取器强制拒绝非 http/https、含凭据 URL、环回与私网地址，并经共享连接池的自定义公网 DNS 解析器（开启 HTTP/2）在建连前校验所有解析地址、逐跳复检重定向，同时按文件头与 `Content-Type` 校验图片格式。
- **透明代理例外**：显式放行 RFC 2544 网段 `198.18.0.0/15`（TUN/fake-IP 透明代理网关），并支持系统/环境变量代理交由远端解析，避免误杀代理环境同时持续拦截真实私网与环回。
- 第三方抓取接入 OS 标准缓存目录下的 `remote-images/` 平铺 LRU 缓存（`512` 文件 / `256 MiB`，key 为规范 URL 的 SHA-256，`mtime` 刷新节流 `1 小时`）、`Semaphore(3)` 并发上限、防取消单飞合并、`Cache-Control: no-store` 跳过落盘，以及 PNG/JPEG/GIF/WebP 仅文件头尺寸守卫（`1..=16384` 且总像素 `<= 64_000_000`）；URL 安全校验始终先于查缓存与单飞，命中损坏文件自动删档并回落网络。可重建媒体缓存（`avatars/`、`channel-icons/`、`channel-images/`、`remote-images/`）统一经启动期 `init_settings` 路由至 OS 缓存目录（持久数据留在 `data_dir`），且各传输链路（TS3 TCP、TS6 S3、云图床、自定义 HTTP PUT 与第三方抓取）均通过流式 FFI 接口推送节流字节进度。设置页「通用 → 存储与数据」提供可重建媒体缓存一键清理入口，不影响日志与持久数据。
- 尚未接线：AVIF 文件头尺寸校验（`image` crate 不解码 AVIF）。

## 聊天图片上传（三模式与预处理管线）

- 图片上传提供 `flspeakCloud`、`tsServer` 与 `customHttpPut` 三种模式，默认 `flspeakCloud`（未填写兑换码时零外连并在聊天选图/粘贴/上传时通过 `NoticeCenter` 可点击横幅引导前往设置）；可在设置中切换为 `tsServer` 使用当前已连接 TeamSpeak 服务器的频道文件目录（TS6 S3 服务器自动走 S3 预签名上传，TS3 走 TCP 传输）或 `customHttpPut` 自定义图床；切换模式时保留已保存的兑换码与自定义 HTTP PUT 配置，清除单项配置不影响另一项且保持当前模式，任何模式失败均不跨模式静默回退。
- `tsServer` 模式仅支持当前所在频道的频道聊天，图片以 UTC 时间戳前缀写入 `/flspeak-images/<YYYYMMDD-HHMMSS>-<8hex>.<ext>`（无建目录权限时每连接回退一次至根目录）并发送 `![](<tsfile://<cid><percent-encoded-path>>)`；读取侧严格以消息自身 `target_id` 钉死频道权限、校验 20 MiB 双阶段上限与 PNG/JPEG/GIF/WebP 魔数白名单，并通过 singleflight 去重、每服务器磁盘 LRU 缓存与单连接并发上限控制开销，频道加锁或失败时在图片卡片原位降级提示并提供重试。
- `flspeakCloud` 模式面向跨频道发图（支持私聊、频道聊天与服务器广播），需填写有效兑换码后才会发起外连（由 Rust `SecretStore` 统一持久化并于启动时一次性加载至内存，发图期间不访问系统钥匙串，绝不写入日志）；固定请求 `https://api.146514.xyz` 且禁止重定向、遵循系统代理，返回公开 URL 强制精确匹配 `https://i.146514.xyz/` 源与安全路径，边界例外见 [connection-boundary.md](connection-boundary.md)。
- `flspeakCloud` 上传前在 Rust 侧执行客户端预处理：仅接受 `PNG`/`JPEG`/`GIF`/`WebP` 魔数（拒绝 `AVIF`/`SVG` 等）；输入上限 `20 MiB`；多帧动态 GIF 与含动画标识的 WebP 不重编码直接透传（上限 `5 MiB`）；静态图按安全像素上限解码并在丢弃 EXIF 元数据前应用 EXIF 方向，常规比例图片长边超过 `2048px` 时以 `CatmullRom` 等比缩放，高宽比超过 `2.5` 的长图按短边 `<= 1440px` 且总像素 `<= 4_200_000` 等比缩放以保留文字清晰度，最后经纯安全 Rust `zenwebp` 编码为 `q=80` 的 WebP（保留透明通道，成品上限 `5 MiB`）；对长边超过 `640px` 的静态图复用同一解码图顺手生成长边 `<= 640px`、`q=72` 的 WebP 缩略图（`<= 256 KiB` 且体积严格小于主图时采用）。
- `flspeakCloud` 携带缩略图时经 `POST /v1/upload`（`multipart/form-data`，`image` + `thumb`）单次请求上传并合计计入月度配额，服务端并行写入配对键 `YYYYMM/p_<32hex>.<ext>` 与 `YYYYMM/t_<32hex>.webp` 且对外返回 `p_` 原图 URL（保证官方 TS 客户端与旧版 FlSpeak 直接兼容）；无缩略图（小图或动图）继续走 `PUT /v1/upload` 生成无 `p_` 前缀的普通键，确保 `p_` 前缀严格对应有效 `t_` 对象而零 404 探测。
- `customHttpPut` 自定义 HTTP PUT 图床的非敏感配置（模式、上传根地址、公开访问根地址）存于 Rust `preferences.json`，可选 Bearer token 与云图床兑换码一同存于 Rust `SecretStore`（不落盘至普通偏好或聊天历史，发图期间不访问系统钥匙串）；根地址仅接受无凭据/查询/片段的 HTTPS URL（本地回环开发允许 HTTP）；上传成功仅凭 2xx 状态码并以公开访问根地址与本地生成的随机文件名拼装 URL，不信任或解析服务端响应正文与重定向；上传失败保留草稿供重试。
- `flspeakCloud` 与 `customHttpPut` 上传时均经 `32 KiB` 分块流式请求体携带显式 `CONTENT_LENGTH` 上报节流进度，并在 `2xx` 成功后将已校验成品（云图床配对上传时含 `p_` 主图与 `t_` 缩略图）直写 `remote-images/` 缓存，避免发送方二次回拉；聊天气泡、媒体网格与堆叠图对云图床 `p_` 链接优先加载 `t_` 缩略图并在异常时无感回退 `p_` 原图，全屏媒体查看器、保存与复制始终使用 `p_` 原图链接。
- 跨客户端线协议：发送侧 HTTP/HTTPS 图片输出裸 `[url]<url>[/url]`，`tsfile://` 保持 `[img]...[/img]`；接收侧先保护 `[code]...[/code]` 块，再仅对整行独占的无标签裸 `[url]<http(s)-image-url>[/url]`（剥离查询串与片段后扩展名为 `.png`/`.jpg`/`.jpeg`/`.gif`/`.webp`/`.avif`）还原为 `![image](<url>)`，行内裸 `[url]` 与 `[url=href]label[/url]` 均保留为普通链接，同时继续兼容 `[img]...[/img]`。
- 全屏媒体查看器支持复用跨平台导出保存当前图片、双指/滚轮/双击缩放平移以及桌面端方向键切换与 `Esc` 关闭，并遵循系统减弱动态效果设置。
- 聊天富文本仅作用于展示层，收发与本地历史始终保留原始文本。
