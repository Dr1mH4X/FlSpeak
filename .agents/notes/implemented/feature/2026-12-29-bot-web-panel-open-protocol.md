# Agent Note: OpenProtocol Bot 外部 Web 面板发现与受控跳转

Status: implemented

## Problem

TeamSpeak 音乐与管理类 Bot 常自带响应式 Web 控制台（例如 `NeteaseTSBot` 的独立 WebUI），但标准 TeamSpeak 协议无法向客户端声明面板地址。如果为了承载 Bot 控制台而在 FlSpeak 内引入应用内嵌 WebView 或中心化插件商城，会直接破坏三项核心约束：Android System WebView 会向宿主进程注入无法卸载的 Chromium 原生库导致常驻内存永久抬升，桌面端引入 WebView2/WebKitGTK 会破坏 Linux 便携包 ABI 兼容与无头托盘卸载，且中心化插件商店与 FlSpeak 的连接中立和安全隔离边界冲突。

## Decision

在保留现有 `tsclient:commands` 聊天命令补全不变的前提下，经 OpenProtocol（`v = 1`）扩展只读外部 Web 面板发现，并统一交由受控外部浏览器打开，确保宿主进程零 WebView 依赖与零常驻内存上涨：

- **协议发现与按需拉取**：在 `core/session` 复用 `tsclient-rs` 的 `ui:web_panel` 能力标签与 `tsclient:panel` 单播子协议（`get_req` / `get_ack`）。面板 URL 不进入进房广播，也不在发现成员时自动预拉，仅在用户打开该 Bot 的成员详情或点击入口时按 UID 发起单播查询，沿用 `OpenProtocolEngine` 的 5 秒回复冷却、15 秒在途去重、`524` 防洪回滚、身份变更失效与 1024 节点缓存淘汰。
- **数据模型与 FFI 边界**：`core/session` 与 `plugins/flspeak_ffi` 在 `ClientView` 上新增可选 `WebPanelView { url, title }`，并新增 `fetch_web_panel(target_clid, target_uid)` 串行命令；Rust 侧由 `tsclient-rs` 在解析期拒绝非 `http`/`https`、含 `@` 凭据、空白/控制字符、非法 IPv6 字面量或超长（`> 512` 字符）的 URL 且绝不截断。
- **统一确认门禁与跨端拉起**：客户端在成员菜单（`ClientActionsButton`）与成员详情页（`MemberDetailsPane`）为声明 `ui:web_panel` 或已缓存面板信息的远端成员展示单个「打开面板」入口。点击后四端统一弹出与外部图片共用的确认对话框，展示来源 Bot 昵称、面板标题与完整 URL（点击链接区域即复制且不关闭弹窗），底部保留「取消 / 打开」双按钮；不执行任何后台预抓取。确认后，Android 端先校验 `supportsLaunchMode(LaunchMode.inAppBrowserView)`（配合 `AndroidManifest.xml` 中 `<queries>` 声明 `CustomTabsService`），可用时以 Chrome Custom Tabs 独立浏览器进程打开，不可用时显式回退至 `LaunchMode.externalApplication`（阻断 `url_launcher_android` 静默回退宿主 `WebViewActivity`）；桌面三端统一经 `LaunchMode.externalApplication` 交由系统默认浏览器打开。
- **日志与本地联调**：前端拉起失败仅向 `target: 'app'` 记录主机名与错误摘要，绝不记录含查询串的完整 URL；`core/proto` 的 `server_probe` 示例补充可选 `--announce-panel` 参数，便于离线/实服联调 OpenProtocol 面板宣称与单播应答。

## Alternatives considered

- **引入客户端内嵌或独立弹窗系统 WebView（`webview_flutter` / `desktop_webview_window`）**：Android 端首次加载 WebView 会把 `libmonochrome.so` 映射到宿主进程且关闭后不释放，增加后台语音前台服务被系统回收的风险；Linux 端静态链接 `webkit2gtk-4.0`/`4.1` 会导致跨发行版 ABI 分裂与 Wayland DMA-BUF 崩溃；桌面端亦与深休眠卸载和无头托盘卸载基线冲突。
- **构建类似 WebSpeak 的中心化插件商城与脚本运行时**：WebSpeak 属于自托管服务端网关，可运行插件 Node 后端反代同机 `127.0.0.1` 接口；FlSpeak 为纯本地连接中立客户端，不应引入中心化分发审核体系或本地脚本运行沙箱。
- **在发现声明 `ui:web_panel` 的成员时自动预拉 `tsclient:panel`**：会与 `tsclient:commands` 叠加产生双倍单播探测流量，增加大房间触发服务端 `524` 防洪限流的概率，且上游 OpenProtocol 规范明确要求面板查询保持纯按需单播。
- **Android 端跳过确认弹窗直接唤起 Chrome Custom Tabs**：房间内任意成员都可伪造 OpenProtocol 报文下发钓鱼页或公网 IP 探测地址；四端统一弹出完整 URL 确认框能避免移动端误触并维持一致的安全契约。

## Consequences

- `core/session` 与 `plugins/flspeak_ffi` 暴露 `WebPanelView` 与 `fetch_web_panel`，客户端无需新增任何 Flutter 或原生 WebView 依赖，四端常驻内存与打包体积零增长。
- 由于目标页面交由用户本机浏览器或 Chrome Custom Tabs 直接访问而不经 Rust 后端代抓，不构成客户端代理 SSRF，因此协议与确认流允许用户确认后访问自托管 Bot 的 `http://` 或局域网地址；残余风险（用户确认打开恶意外部站点或向远端暴露本机浏览器状态）由强制展示完整 URL 的人工确认门禁及系统浏览器进程隔离承担。
- `android/app/src/main/AndroidManifest.xml` 在 `<queries>` 新增 `CustomTabsService` 查询声明，未新增任何运行时危险权限。

## Testing

- `core/session` 单元测试与集成测试覆盖 `fetch_web_panel` 断线回滚、缓存命中短路、`tsclient:panel` `get_ack` 更新快照、非法或含凭据 URL 拒收、身份变更与能力移除清缓存以及 `invalidate_handlers` 断线清空。
- `plugins/flspeak_ffi` 单元测试覆盖 `CoreClientView` 到 `ClientView` 的 `web_panel` 字段映射。
- `core/proto` 示例单测覆盖 `server_probe` 的 `--announce-panel` 参数解析与非法 URL 拒绝。
- Flutter 单测覆盖 `openWebPanelUrl` 的 URL 合法性校验、Android Custom Tabs 可用/不可用防 WebView 回退分支与桌面端外开分支、`showWebPanelConfirmDialog` 响应式布局与复制/取消/确认交互，以及 `MemberDetailsPane`、`ClientActionsButton` 与 `SessionController.fetchWebPanel` 行为回归。

## Related

- [PluginCommand 开放身份互认与 Bot 斜杠命令协议](2026-11-12-open-identity-and-bot-slash-commands.md)
- [连接边界](../../../../docs/connection-boundary.md)
