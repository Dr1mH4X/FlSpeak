# 连接边界

FlSpeak 只连接用户手动录入的自托管 TeamSpeak 服务器；官方主机清单唯一维护在 `core/proto` 的 `FORBIDDEN_HOST_SUFFIXES`（单一来源由 `tool/check_repo_rules.dart` 校验），不在 UI、FFI 或存储层复制审查逻辑。

## 硬性策略

- **禁止官方服务**：不实现 myTeamSpeak 账号登录、云同步、官方媒体上传或附件下载；不使用 `named.myteamspeak.com/lookup`。
- **录入与最终出口**：仅接受 IP、域名或 `localhost`（可带端口），裸昵称在 `server::parse_address` 拒绝；原始域名与 SRV（`_ts3._udp.<domain>`）解析结果均由 `core/proto` 检查官方主机清单并经 `hickory-resolver` 解析为 IPv4 `SocketAddr` 后建连，IPv6 字面量直接拒绝，A 记录失败不回退协议库系统解析；`proto::DenyResolver` 恒定拒绝解析请求以阻断 `tsclient-rs` 内置 discovery。
- **Android DNS 上游**：Android 由宿主 `ConnectivityManager` 经 FFI `set_android_dns_servers` 注入活跃网络 DNS，系统 DNS 缺失或失败时回退内置公共 DNS。
- **媒体与文件传输**：第三方图片抓取复用官方主机黑名单并执行 SSRF 防护（禁止私网/环回/重定向绕过，见 [images.md](images.md)）；频道文件传输主机必须经 `proto::check_transfer_host` 校验等于会话主机。
- **版本更新检查例外**：仅允许无重定向请求固定的 `https://api.github.com/repos/Dr1mH4X/FlSpeak/releases`（无内置 token、超时与体积受限、失败静默不覆盖缓存）。
- **可选云图床例外**：`flspeakCloud` 为默认图片上传模式，但在用户填入非空兑换码前不会向 `https://api.146514.xyz` 发起任何请求（聊天选图、粘贴与上传均在本地经 `NoticeCenter` 引导前往设置）；填入兑换码后才允许请求固定的 `https://api.146514.xyz`（额度查询与上传）并接受固定公开源 `https://i.146514.xyz/` 的图片地址；不设注册登录、不携带 Cookie、遵循系统代理并强制 `Policy::none()` 拒绝任何重定向，返回地址必须精确匹配公开源协议、主机与端口且不含凭据、查询串、片段与路径穿越，相关决策与相似域名/重定向回归要求见 [.agents/notes/implemented/architecture/2026-12-21-flspeak-cloud-image-host.md](../.agents/notes/implemented/architecture/2026-12-21-flspeak-cloud-image-host.md)。

## 变更治理

任何放宽连接边界的改动都属于架构决策：动手前先按 [.agents/notes/AGENTS.md](../.agents/notes/AGENTS.md) 写明理由与残余风险，并在同一提交补充相似域名与目标重定向回归测试。
