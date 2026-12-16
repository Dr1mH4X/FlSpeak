//! 第三方图片 URL 的抓取器：只服务聊天里明确出现的 URL，官方主机清单与连接共用一份。

use std::net::{IpAddr, Ipv4Addr, Ipv6Addr, SocketAddr};
use std::time::Duration;

use reqwest::header::{CONTENT_LENGTH, CONTENT_TYPE, LOCATION};
use reqwest::redirect::Policy;
use reqwest::{Client, Url};
use thiserror::Error;

/// 聊天图片字节大小安全上限。
pub const MAX_IMAGE_BYTES: usize = 20 * 1024 * 1024;
const MAX_REDIRECTS: usize = 3;
const TIMEOUT: Duration = Duration::from_secs(15);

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

/// 抓取一张第三方 URL 图片，返回原始字节。
pub async fn fetch_image(raw_url: &str) -> Result<Vec<u8>, ImageError> {
    let result = tokio::time::timeout(TIMEOUT, fetch_image_inner(raw_url))
        .await
        .map_err(|_| ImageError::Request("image load timed out".into()))
        .and_then(|inner| inner);
    if let Err(error) = &result {
        log_fetch_failure(raw_url, error);
    }
    result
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

async fn fetch_image_inner(raw_url: &str) -> Result<Vec<u8>, ImageError> {
    let mut current = validate_url(raw_url)?;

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

        if let Some(length) = response
            .headers()
            .get(CONTENT_LENGTH)
            .and_then(|value| value.to_str().ok())
            .and_then(|value| value.parse::<usize>().ok())
            && length > MAX_IMAGE_BYTES
        {
            return Err(ImageError::TooLarge);
        }

        let content_type = response
            .headers()
            .get(CONTENT_TYPE)
            .and_then(|value| value.to_str().ok())
            .unwrap_or("")
            .to_ascii_lowercase();

        let bytes = read_limited(response).await?;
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
        return Ok(bytes);
    }

    Err(ImageError::TooManyRedirects)
}

async fn read_limited(mut response: reqwest::Response) -> Result<Vec<u8>, ImageError> {
    let mut bytes = Vec::new();
    while let Some(chunk) = response
        .chunk()
        .await
        .map_err(|err| ImageError::Request(err.to_string()))?
    {
        if bytes.len().saturating_add(chunk.len()) > MAX_IMAGE_BYTES {
            return Err(ImageError::TooLarge);
        }
        bytes.extend_from_slice(&chunk);
    }
    Ok(bytes)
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
    use super::*;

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
}
