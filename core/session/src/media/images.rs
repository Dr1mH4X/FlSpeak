//! 第三方图片 URL 的抓取器：SSRF 防护、磁盘 LRU 缓存、并发限流、单飞合并与像素维度守卫。

use std::collections::HashMap;
use std::io::Cursor;
use std::net::{IpAddr, Ipv4Addr, Ipv6Addr, SocketAddr};
use std::path::PathBuf;
use std::sync::{Arc, Mutex, OnceLock};
use std::time::Duration;

use reqwest::header::{CACHE_CONTROL, CONTENT_LENGTH, CONTENT_TYPE, LOCATION};
use reqwest::redirect::Policy;
use reqwest::{Client, Url};
use thiserror::Error;
use tokio::sync::{Semaphore, oneshot};

use super::cache::{self, DiskJob, DiskQueue, FlatCacheSpec};
use super::progress::{ProgressCallback, ProgressThrottle};

/// 聊天图片字节大小安全上限。
pub const MAX_IMAGE_BYTES: usize = 20 * 1024 * 1024;
const MAX_REDIRECTS: usize = 3;
const TIMEOUT: Duration = Duration::from_secs(15);
const MAX_CONCURRENT_REMOTE_FETCHES: usize = 3;
const REMOTE_IMAGE_MTIME_TOUCH_INTERVAL: Duration = Duration::from_secs(3600);
const MAX_IMAGE_DIMENSION: u32 = 16_384;
const MAX_IMAGE_PIXELS: u64 = 64_000_000;

const REMOTE_IMAGE_CACHE: FlatCacheSpec = FlatCacheSpec {
    dir_name: "remote-images",
    max_entry_bytes: MAX_IMAGE_BYTES,
    max_files: 512,
    max_bytes: 256 * 1024 * 1024,
    sync_all: false,
};

#[derive(Debug, Error)]
pub enum ImageError {
    #[error("invalid image URL: {0}")]
    InvalidUrl(String),
    #[error("image URL points to a disallowed host: {0}")]
    BlockedHost(String),
    #[error("image address is not allowed: {0}")]
    BlockedAddress(String),
    #[error("image request failed: {0}")]
    Request(String),
    #[error("unsupported image format: {0}")]
    UnsupportedContent(String),
    #[error("image exceeds the 20 MiB limit")]
    TooLarge,
    #[error("too many image redirects")]
    TooManyRedirects,
}

fn clone_image_error(err: &ImageError) -> ImageError {
    match err {
        ImageError::InvalidUrl(msg) => ImageError::InvalidUrl(msg.clone()),
        ImageError::BlockedHost(msg) => ImageError::BlockedHost(msg.clone()),
        ImageError::BlockedAddress(msg) => ImageError::BlockedAddress(msg.clone()),
        ImageError::Request(msg) => ImageError::Request(msg.clone()),
        ImageError::UnsupportedContent(msg) => ImageError::UnsupportedContent(msg.clone()),
        ImageError::TooLarge => ImageError::TooLarge,
        ImageError::TooManyRedirects => ImageError::TooManyRedirects,
    }
}

enum RemoteImageDiskJob {
    Load {
        cache_base: PathBuf,
        file_name: String,
        on_done: oneshot::Sender<Option<Vec<u8>>>,
    },
    Save {
        cache_base: PathBuf,
        file_name: String,
        bytes: Vec<u8>,
    },
    Remove {
        cache_base: PathBuf,
        file_name: String,
    },
}

impl DiskJob for RemoteImageDiskJob {
    fn run(self) {
        match self {
            RemoteImageDiskJob::Load {
                cache_base,
                file_name,
                on_done,
            } => {
                let hit = cache::load_flat_hit(
                    &cache_base,
                    REMOTE_IMAGE_CACHE,
                    &file_name,
                    REMOTE_IMAGE_MTIME_TOUCH_INTERVAL,
                );
                let _ = on_done.send(hit);
            }
            RemoteImageDiskJob::Save {
                cache_base,
                file_name,
                bytes,
            } => {
                if let Err(error) =
                    cache::save_flat(&cache_base, REMOTE_IMAGE_CACHE, &file_name, &bytes)
                {
                    tracing::warn!(
                        target: "session",
                        error = %error,
                        "failed to save the remote image cache"
                    );
                }
            }
            RemoteImageDiskJob::Remove {
                cache_base,
                file_name,
            } => {
                cache::remove_flat_entry(&cache_base, REMOTE_IMAGE_CACHE, &file_name);
            }
        }
    }
}

struct InFlightRemoteImage {
    waiters: Vec<oneshot::Sender<Result<Vec<u8>, ImageError>>>,
    progress: Arc<Mutex<Vec<ProgressCallback>>>,
}

struct RemoteImageLoader {
    semaphore: Arc<Semaphore>,
    in_flight: Mutex<HashMap<String, InFlightRemoteImage>>,
    disk: DiskQueue<RemoteImageDiskJob>,
}

impl RemoteImageLoader {
    fn new() -> Self {
        Self {
            semaphore: Arc::new(Semaphore::new(MAX_CONCURRENT_REMOTE_FETCHES)),
            in_flight: Mutex::new(HashMap::new()),
            disk: DiskQueue::new("flspeak-remote-image-disk"),
        }
    }
}

fn remote_loader() -> &'static RemoteImageLoader {
    static LOADER: OnceLock<RemoteImageLoader> = OnceLock::new();
    LOADER.get_or_init(RemoteImageLoader::new)
}

fn cache_file_name(canonical_url: &str) -> String {
    format!("{}.bin", cache::sha256_hex(canonical_url))
}

/// 上传成功后直写远程图片缓存，避免发送方随即二次回拉。
pub(super) fn seed_remote_image_cache(url: &str, bytes: Vec<u8>) {
    let Some(cache_base) = cache::global_cache_root() else {
        return;
    };
    let Ok(parsed) = Url::parse(url.trim()) else {
        return;
    };
    if !matches!(parsed.scheme(), "http" | "https") {
        return;
    }
    if bytes.is_empty()
        || bytes.len() > MAX_IMAGE_BYTES
        || !looks_like_image(&bytes)
        || validate_image_dimensions(&bytes).is_err()
    {
        return;
    }
    remote_loader().disk.dispatch(RemoteImageDiskJob::Save {
        cache_base,
        file_name: cache_file_name(parsed.as_str()),
        bytes,
    });
}

/// 抓取一张第三方 URL 图片，返回原始字节。
pub async fn fetch_image(raw_url: &str) -> Result<Vec<u8>, ImageError> {
    fetch_image_with_progress(raw_url, None).await
}

/// 抓取一张第三方 URL 图片并推送节流下载进度；始终先校验 URL 再查缓存或单飞表。
pub async fn fetch_image_with_progress(
    raw_url: &str,
    on_progress: Option<ProgressCallback>,
) -> Result<Vec<u8>, ImageError> {
    let cache_base = cache::global_cache_root();
    let result = fetch_with_loader(
        remote_loader(),
        cache_base,
        raw_url,
        on_progress,
        |url, progress| async move { fetch_image_network(url, progress).await },
    )
    .await;
    if let Err(error) = &result {
        log_fetch_failure(raw_url, error);
    }
    result
}

async fn fetch_with_loader<F, Fut>(
    loader: &'static RemoteImageLoader,
    cache_base: Option<PathBuf>,
    raw_url: &str,
    on_progress: Option<ProgressCallback>,
    fetcher: F,
) -> Result<Vec<u8>, ImageError>
where
    F: FnOnce(Url, Option<ProgressCallback>) -> Fut + Send + 'static,
    Fut: std::future::Future<Output = Result<(Vec<u8>, bool), ImageError>> + Send + 'static,
{
    let validated = validate_url(raw_url)?;
    let key = validated.as_str().to_owned();
    let (reply_tx, reply_rx) = oneshot::channel();

    let (should_spawn, progress_arc) = {
        let mut guard = loader
            .in_flight
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if let Some(entry) = guard.get_mut(&key) {
            entry.waiters.push(reply_tx);
            if let Some(cb) = on_progress {
                entry
                    .progress
                    .lock()
                    .unwrap_or_else(|poisoned| poisoned.into_inner())
                    .push(cb);
            }
            (false, None)
        } else {
            let listeners = on_progress.into_iter().collect::<Vec<_>>();
            let progress_arc = Arc::new(Mutex::new(listeners));
            guard.insert(
                key.clone(),
                InFlightRemoteImage {
                    waiters: vec![reply_tx],
                    progress: Arc::clone(&progress_arc),
                },
            );
            (true, Some(progress_arc))
        }
    };

    if should_spawn && let Some(progress_arc) = progress_arc {
        let file_name = cache_file_name(&key);
        tokio::spawn(async move {
            // 先查磁盘缓存；命中但魔数或像素维度异常时立即删档并回落网络抓取。
            if let Some(base) = cache_base.clone() {
                let (disk_tx, disk_rx) = oneshot::channel();
                loader.disk.dispatch(RemoteImageDiskJob::Load {
                    cache_base: base.clone(),
                    file_name: file_name.clone(),
                    on_done: disk_tx,
                });
                if let Ok(Some(bytes)) = disk_rx.await {
                    if looks_like_image(&bytes) && validate_image_dimensions(&bytes).is_ok() {
                        finish_remote_waiters(loader, &key, Ok(bytes));
                        return;
                    }
                    loader.disk.dispatch(RemoteImageDiskJob::Remove {
                        cache_base: base,
                        file_name: file_name.clone(),
                    });
                }
            }

            let Ok(_permit) = loader.semaphore.clone().acquire_owned().await else {
                finish_remote_waiters(
                    loader,
                    &key,
                    Err(ImageError::Request("image loader stopped".into())),
                );
                return;
            };

            let fanout: ProgressCallback = Arc::new(move |transferred, total| {
                let listeners = progress_arc
                    .lock()
                    .unwrap_or_else(|poisoned| poisoned.into_inner())
                    .clone();
                for listener in listeners {
                    listener(transferred, total);
                }
            });

            // 超时计时放在获取并发许可之后，避免排队等待被误判为网络超时。
            let outcome = tokio::time::timeout(TIMEOUT, fetcher(validated, Some(fanout)))
                .await
                .map_err(|_| ImageError::Request("image load timed out".into()))
                .and_then(|inner| inner);

            let final_result = match outcome {
                Ok((bytes, cacheable)) => {
                    if cacheable && let Some(base) = cache_base {
                        loader.disk.dispatch(RemoteImageDiskJob::Save {
                            cache_base: base,
                            file_name,
                            bytes: bytes.clone(),
                        });
                    }
                    Ok(bytes)
                }
                Err(err) => Err(err),
            };
            finish_remote_waiters(loader, &key, final_result);
        });
    }

    reply_rx
        .await
        .unwrap_or_else(|_| Err(ImageError::Request("image fetch task cancelled".into())))
}

fn finish_remote_waiters(
    loader: &RemoteImageLoader,
    key: &str,
    result: Result<Vec<u8>, ImageError>,
) {
    let waiters = loader
        .in_flight
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .remove(key)
        .map(|entry| entry.waiters)
        .unwrap_or_default();
    match result {
        Ok(bytes) => {
            for waiter in waiters {
                let _ = waiter.send(Ok(bytes.clone()));
            }
        }
        Err(err) => {
            for waiter in waiters {
                let _ = waiter.send(Err(clone_image_error(&err)));
            }
        }
    }
}

/// 只记录域名与稳定原因码：完整 URL（含查询串）与 reqwest 错误文本都可能带出敏感信息。
fn log_fetch_failure(raw_url: &str, error: &ImageError) {
    let (domain, reason) = match error {
        ImageError::BlockedHost(host) => (host.clone(), "blocked_host"),
        ImageError::BlockedAddress(address) => (address.clone(), "blocked_address"),
        other => {
            let domain = Url::parse(raw_url.trim())
                .ok()
                .and_then(|url| url.host_str().map(str::to_owned))
                .unwrap_or_default();
            let reason = match other {
                ImageError::InvalidUrl(_) => "invalid_url",
                ImageError::Request(_) => "request_failed",
                ImageError::UnsupportedContent(_) => "unsupported_content",
                ImageError::TooLarge => "too_large",
                ImageError::TooManyRedirects => "too_many_redirects",
                ImageError::BlockedHost(_) | ImageError::BlockedAddress(_) => "blocked",
            };
            (domain, reason)
        }
    };
    tracing::warn!(target: "session", domain = %domain, reason, "external image fetch failed");
}

fn cache_control_forbids_store(headers: &reqwest::header::HeaderMap) -> bool {
    headers
        .get_all(CACHE_CONTROL)
        .iter()
        .filter_map(|value| value.to_str().ok())
        .flat_map(|raw| raw.split(','))
        .any(|directive| directive.trim().eq_ignore_ascii_case("no-store"))
}

async fn fetch_image_network(
    mut current: Url,
    on_progress: Option<ProgressCallback>,
) -> Result<(Vec<u8>, bool), ImageError> {
    for redirects in 0..=MAX_REDIRECTS {
        let client = build_client(&current).await?;
        let response = client
            .get(current.clone())
            .send()
            .await
            .map_err(|err| ImageError::Request(err.to_string()))?;

        if response.status().is_redirection() {
            if redirects == MAX_REDIRECTS {
                return Err(ImageError::TooManyRedirects);
            }
            let location = response
                .headers()
                .get(LOCATION)
                .and_then(|value| value.to_str().ok())
                .ok_or_else(|| ImageError::InvalidUrl("redirect is missing Location".into()))?;
            let next = current
                .join(location)
                .map_err(|err| ImageError::InvalidUrl(err.to_string()))?;
            current = validate_url(next.as_str())?;
            continue;
        }

        if !response.status().is_success() {
            return Err(ImageError::Request(format!(
                "HTTP {}",
                response.status().as_u16()
            )));
        }

        let content_length = response
            .headers()
            .get(CONTENT_LENGTH)
            .and_then(|value| value.to_str().ok())
            .and_then(|value| value.parse::<u64>().ok());
        if let Some(length) = content_length
            && length > MAX_IMAGE_BYTES as u64
        {
            return Err(ImageError::TooLarge);
        }

        let content_type = response
            .headers()
            .get(CONTENT_TYPE)
            .and_then(|value| value.to_str().ok())
            .unwrap_or("")
            .to_ascii_lowercase();
        let cacheable = !cache_control_forbids_store(response.headers());

        let bytes = read_limited(response, content_length, on_progress).await?;
        if bytes.is_empty() {
            return Err(ImageError::UnsupportedContent("empty response".into()));
        }
        if !content_type.starts_with("image/") && !looks_like_image(&bytes) {
            return Err(ImageError::UnsupportedContent(content_type));
        }
        if !looks_like_image(&bytes) {
            return Err(ImageError::UnsupportedContent(
                "content-type is an image but the bytes are not PNG/JPEG/GIF/WebP/AVIF".into(),
            ));
        }
        validate_image_dimensions(&bytes)?;
        return Ok((bytes, cacheable));
    }

    Err(ImageError::TooManyRedirects)
}

async fn read_limited(
    mut response: reqwest::Response,
    content_length: Option<u64>,
    on_progress: Option<ProgressCallback>,
) -> Result<Vec<u8>, ImageError> {
    let mut bytes = Vec::new();
    let mut throttle = ProgressThrottle::new();
    throttle.emit(&on_progress, 0, content_length, true);
    while let Some(chunk) = response
        .chunk()
        .await
        .map_err(|err| ImageError::Request(err.to_string()))?
    {
        if bytes.len().saturating_add(chunk.len()) > MAX_IMAGE_BYTES {
            return Err(ImageError::TooLarge);
        }
        bytes.extend_from_slice(&chunk);
        throttle.emit(&on_progress, bytes.len() as u64, content_length, false);
    }
    let total = bytes.len() as u64;
    throttle.emit(&on_progress, total, Some(total), true);
    Ok(bytes)
}

/// 仅解析文件头验证 PNG/JPEG/GIF/WebP 尺寸与总像素上限；AVIF 直接放行。
pub(super) fn validate_image_dimensions(bytes: &[u8]) -> Result<(), ImageError> {
    let (mime, _) = image_format(bytes)
        .ok_or_else(|| ImageError::UnsupportedContent("unsupported image format".into()))?;
    let fmt = match mime {
        "image/avif" => return Ok(()),
        "image/png" => image::ImageFormat::Png,
        "image/jpeg" => image::ImageFormat::Jpeg,
        "image/gif" => image::ImageFormat::Gif,
        "image/webp" => image::ImageFormat::WebP,
        _ => {
            return Err(ImageError::UnsupportedContent(
                "unsupported image format".into(),
            ));
        }
    };
    let (width, height) = image::ImageReader::with_format(Cursor::new(bytes), fmt)
        .into_dimensions()
        .map_err(|_| ImageError::UnsupportedContent("corrupt image header".into()))?;
    if width == 0
        || height == 0
        || width > MAX_IMAGE_DIMENSION
        || height > MAX_IMAGE_DIMENSION
        || u64::from(width).saturating_mul(u64::from(height)) > MAX_IMAGE_PIXELS
    {
        return Err(ImageError::UnsupportedContent(
            "image dimensions exceed safety limits".into(),
        ));
    }
    Ok(())
}

fn validate_url(raw: &str) -> Result<Url, ImageError> {
    let trimmed = raw.trim();
    let url = Url::parse(trimmed).map_err(|err| ImageError::InvalidUrl(err.to_string()))?;
    if !matches!(url.scheme(), "http" | "https") {
        return Err(ImageError::InvalidUrl(
            "only http/https image URLs are allowed".into(),
        ));
    }
    if !url.username().is_empty() || url.password().is_some() {
        return Err(ImageError::InvalidUrl(
            "image URL must not contain credentials".into(),
        ));
    }
    let host = url
        .host_str()
        .ok_or_else(|| ImageError::InvalidUrl("hostname is missing".into()))?;
    if server::normalize_host(host).is_empty() {
        return Err(ImageError::InvalidUrl("hostname is missing".into()));
    }
    if proto::forbidden_host(host).is_some() {
        return Err(ImageError::BlockedHost(host.to_string()));
    }
    if is_forbidden_local_host(host) {
        return Err(ImageError::BlockedAddress(host.to_string()));
    }
    Ok(url)
}

fn is_forbidden_local_host(host: &str) -> bool {
    let normalized = server::normalize_host(host);
    normalized == "localhost"
        || normalized.ends_with(".localhost")
        || normalized.ends_with(".local")
        || normalized.ends_with(".internal")
        || normalized.ends_with(".lan")
}

async fn build_client(url: &Url) -> Result<Client, ImageError> {
    let host = url
        .host_str()
        .ok_or_else(|| ImageError::InvalidUrl("hostname is missing".into()))?;
    let port = url
        .port_or_known_default()
        .ok_or_else(|| ImageError::InvalidUrl("port is missing".into()))?;

    let (mut builder, has_proxy) =
        crate::proxy::configure(Client::builder().timeout(TIMEOUT).redirect(Policy::none()));

    let literal_host = server::normalize_host(host);
    if let Ok(ip) = literal_host.parse::<IpAddr>() {
        if !is_public_ip(ip) {
            return Err(ImageError::BlockedAddress(host.to_string()));
        }
    } else if !has_proxy {
        let addresses = tokio::net::lookup_host((host, port))
            .await
            .map_err(|err| ImageError::Request(format!("DNS resolution failed: {err}")))?;
        let mut public_addresses: Vec<SocketAddr> = Vec::new();
        for address in addresses {
            if !is_public_ip(address.ip()) {
                return Err(ImageError::BlockedAddress(format!(
                    "{host} -> {}",
                    address.ip()
                )));
            }
            public_addresses.push(address);
        }
        if public_addresses.is_empty() {
            return Err(ImageError::Request("DNS returned no results".into()));
        }
        builder = builder.resolve_to_addrs(host, &public_addresses);
    }

    builder
        .build()
        .map_err(|err| ImageError::Request(err.to_string()))
}

fn is_public_ip(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(ip) => is_public_v4(ip),
        IpAddr::V6(ip) => is_public_v6(ip),
    }
}

fn is_public_v4(ip: Ipv4Addr) -> bool {
    let octets = ip.octets();
    if ip.is_private()
        || ip.is_loopback()
        || ip.is_link_local()
        || ip.is_broadcast()
        || ip.is_documentation()
        || ip.is_unspecified()
        || ip.is_multicast()
    {
        return false;
    }
    // 100.64.0.0/10 (CGNAT) 也不是公共图片主机。
    // 注：198.18.0.0/15 (benchmark) 是 RFC 2544 基准测试保留网段，但现代透明网卡代理
    // （如 Clash/FlClash/Sing-box）默认将其作为 Fake-IP 网段。放行该网段不增加局域网/环回
    // SSRF 风险，并允许透明代理正常拉取图片。
    !(octets[0] == 100 && (64..=127).contains(&octets[1]))
}

fn is_public_v6(ip: Ipv6Addr) -> bool {
    if let Some(mapped) = ip.to_ipv4_mapped() {
        return is_public_v4(mapped);
    }
    !(ip.is_loopback()
        || ip.is_unspecified()
        || ip.is_multicast()
        || ip.is_unique_local()
        || ip.is_unicast_link_local())
}

fn looks_like_image(bytes: &[u8]) -> bool {
    image_format(bytes).is_some()
}

pub(super) fn image_format(bytes: &[u8]) -> Option<(&'static str, &'static str)> {
    if bytes.starts_with(b"\x89PNG\r\n\x1a\n") {
        Some(("image/png", "png"))
    } else if bytes.starts_with(&[0xFF, 0xD8, 0xFF]) {
        Some(("image/jpeg", "jpg"))
    } else if bytes.starts_with(b"GIF87a") || bytes.starts_with(b"GIF89a") {
        Some(("image/gif", "gif"))
    } else if bytes.len() >= 12 && &bytes[..4] == b"RIFF" && &bytes[8..12] == b"WEBP" {
        Some(("image/webp", "webp"))
    } else if bytes.len() >= 12 && &bytes[4..8] == b"ftyp" && &bytes[8..12] == b"avif" {
        Some(("image/avif", "avif"))
    } else {
        None
    }
}

#[cfg(test)]
mod tests {
    use std::sync::atomic::{AtomicUsize, Ordering};

    use image::codecs::png::PngEncoder;
    use image::{ColorType, ImageEncoder};
    use tokio::sync::Notify;

    use super::*;

    fn make_png(width: u32, height: u32) -> Vec<u8> {
        let mut out = Vec::new();
        let data = vec![120u8; (width * height * 3) as usize];
        PngEncoder::new(&mut out)
            .write_image(&data, width, height, ColorType::Rgb8.into())
            .unwrap();
        out
    }

    fn make_png_header_only(width: u32, height: u32) -> Vec<u8> {
        let mut buf = Vec::with_capacity(24);
        buf.extend_from_slice(b"\x89PNG\r\n\x1a\n");
        buf.extend_from_slice(&13u32.to_be_bytes());
        buf.extend_from_slice(b"IHDR");
        buf.extend_from_slice(&width.to_be_bytes());
        buf.extend_from_slice(&height.to_be_bytes());
        buf.extend_from_slice(&[8, 2, 0, 0, 0]);
        buf
    }

    fn leak_loader() -> &'static RemoteImageLoader {
        Box::leak(Box::new(RemoteImageLoader::new()))
    }

    #[test]
    fn rejects_non_http_and_credentials() {
        assert!(matches!(
            validate_url("file:///tmp/a.png"),
            Err(ImageError::InvalidUrl(_))
        ));
        assert!(matches!(
            validate_url("https://user:pass@example.com/a.png"),
            Err(ImageError::InvalidUrl(_))
        ));
    }

    #[test]
    fn rejects_forbidden_hosts() {
        let host = proto::FORBIDDEN_HOST_SUFFIXES[0];
        for url in [
            format!("https://{host}/a.png"),
            format!("https://{host}./a.png"),
            format!("https://{host}../a.png"),
            format!("https://cdn.{host}./a.png"),
        ] {
            assert!(
                matches!(validate_url(&url), Err(ImageError::BlockedHost(_))),
                "{url}"
            );
        }
    }

    #[test]
    fn rejects_local_and_private_hostnames() {
        for url in [
            "http://localhost/a.png",
            "http://localhost./a.png",
            "http://LOCALHOST../a.png",
            "http://app.localhost/a.png",
            "http://app.localhost./a.png",
            "http://my-nas.local/a.png",
            "http://my-nas.local./a.png",
            "http://router.lan/a.png",
            "http://router.lan./a.png",
            "http://router.lan../a.png",
            "http://service.internal/a.png",
            "http://service.internal./a.png",
        ] {
            assert!(
                matches!(validate_url(url), Err(ImageError::BlockedAddress(_))),
                "{url}"
            );
        }
        for empty_dot_url in ["http://./a.png", "https://../a.png"] {
            assert!(
                matches!(validate_url(empty_dot_url), Err(ImageError::InvalidUrl(_))),
                "{empty_dot_url}"
            );
        }
    }

    #[test]
    fn rejects_private_address_literals() {
        for url in [
            "http://127.0.0.1/a.png",
            "http://127.0.0.1./a.png",
            "http://127.0.0.1../a.png",
            "http://10.0.0.1/a.png",
            "http://192.168.1.1/a.png",
            "http://100.64.0.1/a.png",
            "http://[::1]/a.png",
            "http://[::ffff:127.0.0.1]/a.png",
        ] {
            let parsed = validate_url(url).unwrap();
            assert!(
                matches!(
                    build_client_blocking(&parsed),
                    Err(ImageError::BlockedAddress(_))
                ),
                "{url}"
            );
        }
    }

    #[test]
    fn permits_fake_ip_benchmark_range_for_tun_proxies() {
        let parsed = validate_url("http://198.18.0.4/a.png").unwrap();
        assert!(build_client_blocking(&parsed).is_ok());
    }

    fn build_client_blocking(url: &Url) -> Result<Client, ImageError> {
        let runtime = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();
        runtime.block_on(build_client(url))
    }

    #[test]
    fn detects_common_image_magic() {
        assert!(looks_like_image(b"\x89PNG\r\n\x1a\nxxx"));
        assert!(looks_like_image(&[0xFF, 0xD8, 0xFF, 0x00]));
        assert!(looks_like_image(b"GIF89a"));
        assert!(looks_like_image(b"RIFF\0\0\0\0WEBP"));
        assert!(!looks_like_image(b"<html>nope</html>"));
    }

    #[test]
    fn dimension_guard_rejects_oversized_and_allows_avif_and_normal_png() {
        assert!(validate_image_dimensions(&make_png(8, 8)).is_ok());
        assert!(validate_image_dimensions(b"\x00\x00\x00\x1cftypavif\x00\x00\x00\x00avif").is_ok());
        for bad in [
            make_png_header_only(0, 10),
            make_png_header_only(16_385, 10),
            make_png_header_only(10, 16_385),
            make_png_header_only(10_000, 10_000),
        ] {
            assert!(
                matches!(
                    validate_image_dimensions(&bad),
                    Err(ImageError::UnsupportedContent(_))
                ),
                "expected dimension rejection"
            );
        }
    }

    #[test]
    fn cache_control_detects_no_store_token() {
        let mut headers = reqwest::header::HeaderMap::new();
        headers.insert(CACHE_CONTROL, "public, max-age=3600".parse().unwrap());
        assert!(!cache_control_forbids_store(&headers));
        headers.append(CACHE_CONTROL, "private, NO-STORE".parse().unwrap());
        assert!(cache_control_forbids_store(&headers));
    }

    #[tokio::test]
    async fn remote_loader_caches_hits_skips_no_store_and_deletes_corrupt_entries() {
        let cache_base =
            std::env::temp_dir().join(format!("flspeak-remote-cache-{:x}", rand::random::<u64>()));
        std::fs::create_dir_all(&cache_base).unwrap();
        let loader = leak_loader();
        let png = make_png(8, 8);
        let calls = Arc::new(AtomicUsize::new(0));

        // Miss -> network -> cached hit.
        let c1 = Arc::clone(&calls);
        let p1 = png.clone();
        let first = fetch_with_loader(
            loader,
            Some(cache_base.clone()),
            "https://images.example.com/cached.png",
            None,
            move |_url, cb| async move {
                c1.fetch_add(1, Ordering::SeqCst);
                if let Some(cb) = cb {
                    cb(p1.len() as u64, Some(p1.len() as u64));
                }
                Ok((p1, true))
            },
        )
        .await
        .unwrap();
        assert_eq!(first, png);
        loader.disk.flush().await;

        let c2 = Arc::clone(&calls);
        let second = fetch_with_loader(
            loader,
            Some(cache_base.clone()),
            "https://images.example.com/cached.png",
            None,
            move |_url, _cb| async move {
                c2.fetch_add(1, Ordering::SeqCst);
                Err(ImageError::Request("should not hit network".into()))
            },
        )
        .await
        .unwrap();
        assert_eq!(second, png);
        assert_eq!(calls.load(Ordering::SeqCst), 1);

        // no-store skips disk write.
        let p_ns = png.clone();
        fetch_with_loader(
            loader,
            Some(cache_base.clone()),
            "https://images.example.com/ephemeral.png",
            None,
            move |_url, _cb| async move { Ok((p_ns, false)) },
        )
        .await
        .unwrap();
        loader.disk.flush().await;
        let ns_path = cache::flat_dir(&cache_base, REMOTE_IMAGE_CACHE)
            .join(cache_file_name("https://images.example.com/ephemeral.png"));
        assert!(!ns_path.exists());

        // Corrupt cached entry is removed and refetched.
        let corrupt_url = "https://images.example.com/corrupt.png";
        cache::save_flat(
            &cache_base,
            REMOTE_IMAGE_CACHE,
            &cache_file_name(corrupt_url),
            b"not an image",
        )
        .unwrap();
        let p_refetch = png.clone();
        let refetched = fetch_with_loader(
            loader,
            Some(cache_base.clone()),
            corrupt_url,
            None,
            move |_url, _cb| async move { Ok((p_refetch, true)) },
        )
        .await
        .unwrap();
        assert_eq!(refetched, png);
        loader.disk.flush().await;

        // validate_url runs BEFORE cache lookup (even if a file exists for a forbidden URL).
        let forbidden_url = "http://localhost/secret.png";
        cache::save_flat(
            &cache_base,
            REMOTE_IMAGE_CACHE,
            &cache_file_name(forbidden_url),
            &png,
        )
        .unwrap();
        let blocked = fetch_with_loader(
            loader,
            Some(cache_base.clone()),
            forbidden_url,
            None,
            move |_url, _cb| async move {
                panic!("fetcher must never run for blocked URL");
            },
        )
        .await;
        assert!(matches!(blocked, Err(ImageError::BlockedAddress(_))));

        let _ = std::fs::remove_dir_all(&cache_base);
    }

    #[tokio::test]
    async fn singleflight_deduplicates_survives_caller_drop_and_caps_concurrency_at_three() {
        let loader = leak_loader();
        let png = make_png(4, 4);

        // Singleflight + caller drop.
        let sf_calls = Arc::new(AtomicUsize::new(0));
        let gate = Arc::new(Notify::new());
        let g1 = Arc::clone(&gate);
        let sc1 = Arc::clone(&sf_calls);
        let p1 = png.clone();
        let task1 = tokio::spawn(async move {
            fetch_with_loader(
                loader,
                None,
                "https://images.example.com/singleflight.png",
                None,
                move |_url, _cb| async move {
                    sc1.fetch_add(1, Ordering::SeqCst);
                    g1.notified().await;
                    Ok((p1, false))
                },
            )
            .await
        });
        tokio::task::yield_now().await;

        let p2_events = Arc::new(Mutex::new(Vec::new()));
        let p2_capture = Arc::clone(&p2_events);
        let progress_cb: ProgressCallback = Arc::new(move |done, total| {
            p2_capture.lock().unwrap().push((done, total));
        });
        let sc2 = Arc::clone(&sf_calls);
        let task2 = tokio::spawn(async move {
            fetch_with_loader(
                loader,
                None,
                "https://images.example.com/singleflight.png",
                Some(progress_cb),
                move |_url, _cb| async move {
                    sc2.fetch_add(1, Ordering::SeqCst);
                    Err(ImageError::Request("duplicate fetch".into()))
                },
            )
            .await
        });
        tokio::task::yield_now().await;
        task1.abort();
        let _ = task1.await;
        gate.notify_waiters();
        assert_eq!(task2.await.unwrap().unwrap(), png);
        assert_eq!(sf_calls.load(Ordering::SeqCst), 1);

        // Semaphore(3) concurrency cap.
        let active = Arc::new(AtomicUsize::new(0));
        let peak = Arc::new(AtomicUsize::new(0));
        let mut handles = Vec::new();
        for idx in 0..7 {
            let a = Arc::clone(&active);
            let pk = Arc::clone(&peak);
            let p = png.clone();
            handles.push(tokio::spawn(async move {
                fetch_with_loader(
                    loader,
                    None,
                    &format!("https://images.example.com/concurrent-{idx}.png"),
                    None,
                    move |_url, _cb| async move {
                        let current = a.fetch_add(1, Ordering::SeqCst) + 1;
                        pk.fetch_max(current, Ordering::SeqCst);
                        tokio::time::sleep(Duration::from_millis(40)).await;
                        a.fetch_sub(1, Ordering::SeqCst);
                        Ok((p, false))
                    },
                )
                .await
                .unwrap()
            }));
        }
        for handle in handles {
            assert_eq!(handle.await.unwrap(), png);
        }
        assert!(peak.load(Ordering::SeqCst) <= MAX_CONCURRENT_REMOTE_FETCHES);
        assert!(peak.load(Ordering::SeqCst) >= 2);
    }
}
