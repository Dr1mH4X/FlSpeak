# 连接边界

FlSpeak 保持连接中立，支持连接用户录入的任意 TeamSpeak 服务器（含域名、IPv4、方括号 IPv6 与服务器裸昵称），同时守住账号隔离、SSRF 防护与传输主机校验边界，相关决策见 [.agents/notes/implemented/architecture/2026-12-28-neutral-connection-and-tsclient-resolver.md](../.agents/notes/implemented/architecture/2026-12-28-neutral-connection-and-tsclient-resolver.md)。

## 硬性策略

- **不集成 myTeamSpeak 账号与云服务**：不实现 myTeamSpeak 账号登录、云同步、官方媒体上传或 `ts.file.myts` 鉴权附件下载（保留占位卡片提示，见 [images.md](images.md)）。
- **地址发现与双栈解析**：`core/server` 接受 IPv4、方括号 IPv6、域名、`localhost` 与服务器裸昵称（可带端口），拒绝含协议前缀或非法字符的输入；地址发现与双栈建连统一交由 `tsclient-rs` 执行（开启 `nickname_lookup: true` 并经 `ResolverOptions.http_client` 注入遵循系统代理且限时 4 秒的客户端供 `named.myteamspeak.com/lookup` 使用，完整支持 `_ts3._udp` SRV、`_tsdns._tcp` 与 TCP 41144 TSDNS 及 OS 双栈 A/AAAA）。当档案显式指定端口时，`core/proto` 经 `ResolverOptions.resolve_srv` 返回空结果跳过全部 SRV 查询，保留 `tsclient-rs` 的直连 TCP 41144 TSDNS 与直连 `host:port`。
- **Android DNS 上游**：Android 由宿主 `ConnectivityManager` 经 FFI `set_android_dns_servers` 注入活跃网络 DNS 供 `core/proto` 执行 SRV 查询，系统 DNS 缺失或传输失败时回退内置公共 DNS（`223.5.5.5`、`1.1.1.1`、`2400:3200::1`、`2606:4700:4700::1111`）；常规主机名 A/AAAA 走 OS 原生解析以兼容 Android Bionic `netd`，含下划线 `_` 的多标签解析目标（如 Cloudflare Proxy 生成的 `_dc-srv.*` SRV 目标，会被 Android Bionic `getaddrinfo` 拒绝）由 `core/proto` 经同一 Android DNS 上游与回退链路按系统 DNS 地址族（全 IPv6 时优先 IPv6，否则优先 IPv4）双栈解析为 IP。
- **媒体与文件传输**：第三方图片抓取强制执行 SSRF 防护（禁止非 http/https、含凭据 URL、环回与私网地址及重定向绕过，见 [images.md](images.md)）；TS3 TCP 文件/头像/图标传输主机必须经 `proto::check_transfer_host` 校验等于建连后的 `client.remote_host()`（支持 IPv6 规范化比对）；TS6 S3 预签名 URL 必须经 `validate_s3_presigned_url` 校验 `http`/`https` 协议与非空主机。
- **版本更新检查例外**：仅允许无重定向请求固定的 `https://api.github.com/repos/Dr1mH4X/FlSpeak/releases`（无内置 token、超时与体积受限、失败静默不覆盖缓存）。
- **可选云图床例外**：`flspeakCloud` 为默认图片上传模式，但在用户填入非空兑换码前不会向 `https://api.146514.xyz` 发起任何请求（聊天选图、粘贴与上传均在本地经 `NoticeCenter` 引导前往设置）；填入兑换码后才允许请求固定的 `https://api.146514.xyz`（额度查询与上传）并接受固定公开源 `https://i.146514.xyz/` 的图片地址；不设注册登录、不携带 Cookie、遵循系统代理并强制 `Policy::none()` 拒绝任何重定向，返回地址必须精确匹配公开源协议、主机与端口且不含凭据、查询串、片段与路径穿越，相关决策与相似域名/重定向回归要求见 [.agents/notes/implemented/architecture/2026-12-21-flspeak-cloud-image-host.md](../.agents/notes/implemented/architecture/2026-12-21-flspeak-cloud-image-host.md)。
- **Bot 外部 Web 面板链接**：通过 OpenProtocol `ui:web_panel` 能力与 `tsclient:panel` 按需单播获取的外部面板地址仅接受无凭据、无控制字符的 `http`/`https` 链接且绝不截断；FlSpeak 绝不在后台预抓取也不在进程内加载 WebView，必须先弹窗展示来源 Bot 与完整 URL 经人工确认，再由 Android Chrome Custom Tabs（无支持浏览器时显式回退系统默认浏览器）或桌面系统默认浏览器在独立进程打开，相关决策见 [.agents/notes/implemented/feature/2026-12-29-bot-web-panel-open-protocol.md](../.agents/notes/implemented/feature/2026-12-29-bot-web-panel-open-protocol.md)。

## 变更治理

任何放宽上述安全或账号边界的改动都属于架构决策：动手前先按 [.agents/notes/AGENTS.md](../.agents/notes/AGENTS.md) 写明理由与残余风险，并在同一提交补充回归测试。
