# Agent Note: OS 标准媒体缓存收口、传输进度流与 HTTP 图片 `[url]` 线协议

Status: implemented

## Problem

可重建的媒体 LRU 缓存（头像、频道图标、频道图片）长期混放在持久化数据目录 `data_dir` 中，备份或同步用户数据时容易掺入大量临时图片；三个子域各自手写了一套阻塞线程队列与 `Flush` 样板，而第三方 HTTP 图片抓取缺乏磁盘缓存、并发限流、单飞合并、像素尺寸守卫与上传直写，且前后端图片上传/下载缺少字节进度流。另一方面，HTTP 图片以 `[img]...[/img]` 发出后，部分第三方 TeamSpeak 客户端无法直接识别或点击，影响跨客户端互通。

## Decision

- 在 `core/session/src/media/cache.rs` 引入启动期配置 `configure_media_cache_dir(data_dir, cache_dir)`（FFI 经 `init_settings(store_path, cache_dir)` 可选注入）：持久数据（`preferences.json`、`identity.json`、`secrets.bin`、`history.jsonl`、`logs/`、`self-avatar.bin`、`server-icons/`、`update-cache.json`）留在 `data_dir`；可重建缓存（`avatars/`、`channel-icons/`、`channel-images/`、`remote-images/`）路由至 OS 缓存目录 `cache_dir`，并在 `store_path.parent()` 与配置目录不匹配时回退至同级目录以保证单测隔离。若 `cache_dir != data_dir`，后台一次性尽力清理旧版 `data_dir` 下的可重建子目录。
- 抽取通用 `DiskJob` / `DiskQueue<J>` 与目录级缓存原语（`sha256_hex` 复用 `ring::digest::SHA256`、`FlatCacheSpec`、`load_hit_in_dir` 按阈值节流 `mtime` 更新、`save_in_dir` 原子写并触发 LRU 淘汰），让 `AvatarDiskQueue`、`IconDiskQueue`、`ChannelImageDiskQueue` 与 `RemoteImageLoader` 共用同一实现。不对外暴露缓存统计或清缓存 FFI 接口。
- 在 `core/session/src/media/images.rs` 接入 `remote-images/` 平铺 LRU 缓存（`512` 文件 / `256 MiB`，`mtime` 刷新节流 `1 小时`），并实现 `Semaphore(3)` 并发上限、可抵御调用方取消的单飞合并、超时置于获取许可之后、`validate_url` 始终先于查缓存与单飞、尊重 `Cache-Control: no-store`，以及只解析文件头的 PNG/JPEG/GIF/WebP 尺寸守卫（`1..=16384` 且总像素 `<= 64_000_000`，AVIF 放行）。云图床、自定义 HTTP PUT 上传成功后直写 `remote-images/`，避免发送方二次回拉。
- 新增 `core/session/src/media/progress.rs` 提供 `ProgressCallback`、`ProgressThrottle`（起始 0、每 `>= 32 KiB`、间隔 `>= 50ms` 或完成触发）与 `32 KiB` 分块 `chunked_upload_body`（显式设置 `CONTENT_LENGTH` 满足 Cloudflare Workers 与 S3 预签名 PUT），并在 FFI 层暴露 `CoreImageTransferEvent` 与 5 个 `*_stream` 接口（`fetch_image_stream`、`upload_cloud_image_stream`、`upload_image_stream`、`CoreSession::upload_channel_image_stream`、`CoreSession::fetch_channel_image_stream`），保留既有非流式接口兼容。
- 线协议在 `core/session/src/text_format.rs` 区分 HTTP 图片与内部媒体：发送侧 `http://` / `https://` 图片输出 `[url]<url>[/url]`，`tsfile://` 保持 `[img]...[/img]`；接收侧仅对无标签裸 `[url]<http(s)-image-url>[/url]`（剥离查询串与片段后扩展名为 `.png`/`.jpg`/`.jpeg`/`.gif`/`.webp`/`.avif`）还原为 `![image](<url>)`，保留 `[url=href]label[/url]` 为普通链接，并保留 `[img]...[/img]` 兼容。

## Alternatives considered

- **继续将媒体缓存写入 `data_dir`**：实现省事，但会让操作系统备份、云盘同步与清理工具把可重建图片当作用户持久数据，违背跨平台目录规范。
- **保留三个手写磁盘队列各自维护**：各子域仅 `Job` 定义不同，重复线程启动、错误处理、内联回退与测试 `Flush` 容易在后续修补时产生行为漂移。
- **在 HTTP 抓取时暴露清缓存与缓存统计 FFI**：会扩充跨边界 API 面与 UI 设置负担，而 LRU 预算与 OS 系统清理已能自动收敛磁盘占用。
- **继续对外部 HTTP 图片发送 `[img]...[/img]`**：虽然保持与早期 Markdown 映射一致，但在官方与部分第三方 TeamSpeak 客户端中兼容性差；改用裸 `[url]` 既保留点击能力又允许 FlSpeak 无损识别为图片卡片。

## Consequences

- 可重建媒体缓存集中落在 OS 缓存目录且自动按预算淘汰，用户持久数据目录保持精简；单测使用独立临时目录，不受全局配置污染。
- 第三方图片与频道图片共享相同的并发上限（`3`）、单飞去重与进度节流模型，上传后即刻命中本地缓存，减少冗余带宽与解码前内存炸弹风险。
- 残余风险是 `image` crate 不解析 AVIF 尺寸头，AVIF 的解码边界仍依赖宿主解码器；`[url]` 规则仅匹配常见图片扩展名，无扩展名图床链接会退回普通可点击链接显示。
- 整体策略见 [docs/images.md](../../../../docs/images.md) 与 [docs/architecture.md](../../../../docs/architecture.md)。

## Testing

- `cargo test -p session`
- `cargo test --manifest-path plugins/flspeak_ffi/rust/Cargo.toml`
- `cargo clippy --workspace --all-targets --all-features -- -D warnings`
- `just codegen-check`
- `dart tool/check_language.dart && dart tool/check_repo_rules.dart && just md-wrap-check`
