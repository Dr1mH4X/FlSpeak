# Agent Note: FlSpeak 官方可选云图床与连接边界例外

Status: implemented

## Problem

自托管 TeamSpeak 服务器的频道文件传输受服务器磁盘配额、上传权限与 S3 兼容性限制，且只支持当前所在频道聊天；私聊与服务器广播聊天缺乏开箱即用的跨频道发图方式。用户若自行部署对象存储与自定义 HTTP PUT 图床，配置与维护门槛较高。引入可选云图床必须在满足零登录、低运营成本、强隔离与防滥用的同时，不破坏现有自托管服务器与禁止 myTeamSpeak 官方云的连接边界。

## Decision

- 在 [docs/connection-boundary.md](../../../../docs/connection-boundary.md) 中新增可选的 `flspeakCloud` 连接边界例外：`flspeakCloud` 为默认图片上传模式，但在填入非空兑换码前不会向 `https://api.146514.xyz` 发起任何请求（聊天侧本地通过 `NoticeCenter` 引导前往设置），填入兑换码后才向固定的 `https://api.146514.xyz` 发起额度查询与图片上传，并返回固定公开源 `https://i.146514.xyz/` 下的图片地址；用户可随时切换至 `tsServer` 或 `customHttpPut`，不连 myTeamSpeak 或官方媒体服务。
- 独立于客户端仓库维护 Cloudflare Workers + D1 + R2 云图床后端，域名与客户端主站分离，采用 90 天 R2 对象生命周期过期与响应头安全策略（`X-Content-Type-Options: nosniff`、`Content-Security-Policy: default-src 'none'; style-src 'unsafe-inline'; sandbox`、`Cache-Control: public, max-age=7776000, immutable`）。
- 鉴权采用零注册的兑换码机制（`FLS-XXXX-XXXX-XXXX-XXXX`）：非敏感模式与自定义 HTTP PUT 根地址写入 Rust `preferences.json`，兑换码与自定义图床 Bearer token 统一并入 Rust `SecretStore` 并于启动时一次性载入内存（移除 Dart 侧 `flutter_secure_storage` 依赖，避免聊天发图期间触发系统钥匙串弹窗；macOS 使用 Data Protection Keychain，ad-hoc 签名返回 `-34018` 时回退 App Sandbox `0600` 文件 `secrets.json` 并支持一次性迁移旧版 `secrets.enc`），绝不写入日志。服务端仅存储标准化兑换码的 SHA-256 摘要（IP 计数使用加盐 SHA-256 摘要），按 31 天滚动窗口计费（默认 `2 GiB / 31天`）并施加每日 5 IP 软上限以抑制多人共享滥用。
- 图片上传在 Rust `core/session/src/media/cloud_image.rs` 的阻塞工作池内执行客户端预处理：白名单仅放行 `PNG`/`JPEG`/`GIF`/`WebP` 魔数（拒绝 `AVIF`/`SVG` 等）；多帧动态 GIF 与带动画标记的 WebP 在不超过 `5 MiB` 时原样透传；静态图先按安全像素上限解码并应用 EXIF 方向，再丢弃 EXIF 元数据、以 `CatmullRom` 等比缩放长边至 `2560px` 以内，最后经纯安全 Rust `zenwebp` 编码为 `q=80` 的 WebP（`<= 5 MiB`）。
- 出站请求沿用系统代理配置并强制 `Policy::none()` 禁用重定向，任何 `3xx` 响应直接拒绝；返回的公开 URL 必须精确匹配 `https://i.146514.xyz` 的协议、主机与端口，禁止凭据、查询串、片段及路径穿越，且与 [2026-10-18-connection-boundary.md](2026-10-18-connection-boundary.md) 一样保持对 myTeamSpeak 附件的隔离（参见 [2026-10-18-ts6-attachments.md](2026-10-18-ts6-attachments.md)）。
- 失败绝不跨模式静默回退；服务端错误码与 HTTP 状态映射为稳定 `SessionError` / `CoreError` 变体（`CloudCdkInvalid`、`CloudCdkExpired`、`CloudCdkBlocked`、`ImageTooLarge`、`ImageUnsupportedFormat`、`FileQuotaExceeded`），前端只显示本地化提示。

## Alternatives considered

- **采用 AVIF 替代 WebP**：AVIF 在静态图上有略高的压缩率，但纯 Rust 编码链路在桌面与移动端体积、编译耗时与依赖复杂度（或引入 C 工具链）上代价明显，而 `zenwebp` 以纯安全 Rust、零 C 依赖提供跨平台一致且高速的 WebP 编码，同时主流解码端与浏览器兼容性更稳妥。
- **坚持纯自托管、完全不提供官方可选云图床**：虽然边界最简单，但无法解决无文件权限服务器、TS3 老服务器以及私聊/服务器广播场景的开箱即用发图需求。通过独立域名、默认关闭、显式开启与严格 URL/重定向校验，把例外收敛在可审计的单一出口内。
- **复用 myTeamSpeak 或自建登录系统**：myTeamSpeak 违背 FlSpeak 的自托管定位；自建注册登录会引入身份数据保管、密码重置与会话生命周期复杂度。采用兑换码与赞助订单自助查询免除了登录体系和个人数据留存。
- **接入 Turnstile 人机验证替代兑换码配额与 IP 软上限**：桌面与移动端原生客户端内嵌人机挑战交互笨重、易被系统代理或无头环境阻断，且违背轻量直接的发图体验。兑换码本身即付费准入凭据，配合滚动字节额度与每日 5 IP 软上限即可在零验证码下控制成本与滥用。

## Consequences

- `flspeakCloud` 默认选中且在未填兑换码时保持零外连，`tsServer` 提供纯自托管服务器文件模式，`customHttpPut` 保留给自建图床用户；三模式配置互不覆盖，清除单项配置不改变当前模式，失败不回退。
- 引入纯安全 Rust 依赖 `image`（仅 `png`/`jpeg`/`gif`/`webp` 特性）与 `zenwebp`，在 Release profile 中为两者开启 `opt-level = 3`，以兼顾编解码速度与跨平台零 C 依赖构建。
- 残余风险是独立域名的可用性与滥用治理依赖 Cloudflare 侧规则与人工/管理接口封禁哈希；客户端仍需通过相似域名、重定向拒绝与魔数白名单回归测试守住安全边界。
- 完整图片链路与连接策略见 [docs/images.md](../../../../docs/images.md) 与 [docs/connection-boundary.md](../../../../docs/connection-boundary.md)。

## Testing

- `cargo test -p session`
- `cargo clippy --workspace --all-targets --all-features -- -D warnings`
- `just codegen-check`
- `dart tool/check_language.dart && dart tool/check_repo_rules.dart && just md-wrap-check`
