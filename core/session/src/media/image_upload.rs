use std::net::IpAddr;
use std::time::{Duration, Instant};

use async_trait::async_trait;
use reqwest::{Client, Request, Url, redirect::Policy};

use super::images::{ImageError, MAX_IMAGE_BYTES, image_format};
use super::progress::{ProgressCallback, chunked_upload_body};
use crate::{SessionError, SessionHandle};

/// 聊天图片上传策略抽象：由模式显式路由至 TS 服务器文件、云图床或自定义 HTTP PUT 图床，禁止静默跨后端回退。
#[async_trait]
pub trait ImageUploader: Send + Sync {
    async fn upload(&self, bytes: Vec<u8>) -> Result<String, SessionError>;
}

/// 外部自定义 HTTP PUT 图床上传器。
#[derive(Debug, Clone)]
pub struct HttpPutUploader {
    pub upload_base: String,
    pub public_base: String,
    pub token: Option<String>,
}

#[async_trait]
impl ImageUploader for HttpPutUploader {
    async fn upload(&self, bytes: Vec<u8>) -> Result<String, SessionError> {
        upload_image(
            &self.upload_base,
            &self.public_base,
            self.token.as_deref(),
            bytes,
        )
        .await
        .map_err(|err| match err {
            ImageError::TooLarge => SessionError::ImageTooLarge {
                max_bytes: MAX_IMAGE_BYTES as u64,
            },
            ImageError::UnsupportedContent(_) => SessionError::ImageUnsupportedFormat,
            other => SessionError::Transfer(other.to_string()),
        })
    }
}

/// TS 服务器文件区图片上传器（自动探测 TS6 S3 或 TS3 TCP 传输）。
#[derive(Clone)]
pub struct TsServerUploader {
    pub session: SessionHandle,
    pub channel_id: u64,
    pub password: Option<String>,
}

#[async_trait]
impl ImageUploader for TsServerUploader {
    async fn upload(&self, bytes: Vec<u8>) -> Result<String, SessionError> {
        self.session
            .upload_channel_image(self.channel_id, bytes, self.password.clone())
            .await
    }
}

pub fn validate_image_host(upload_base: &str, public_base: &str) -> Result<(), ImageError> {
    base_url(upload_base)?;
    base_url(public_base)?;
    Ok(())
}

/// 图床由用户配置；聊天消息不能指定上传目标。公开地址也只从配置生成。
pub async fn upload_image(
    upload_base: &str,
    public_base: &str,
    token: Option<&str>,
    bytes: Vec<u8>,
) -> Result<String, ImageError> {
    upload_image_with_progress(upload_base, public_base, token, bytes, None).await
}

/// 上传图片至自定义 HTTP PUT 图床，并推送节流上传进度与成功后缓存直写。
pub async fn upload_image_with_progress(
    upload_base: &str,
    public_base: &str,
    token: Option<&str>,
    bytes: Vec<u8>,
    on_progress: Option<ProgressCallback>,
) -> Result<String, ImageError> {
    let host = Url::parse(upload_base.trim())
        .ok()
        .and_then(|url| url.host_str().map(str::to_owned))
        .unwrap_or_default();
    let size = bytes.len();
    let started = Instant::now();
    let client = Client::builder()
        .no_proxy()
        .redirect(Policy::none())
        .timeout(Duration::from_secs(60))
        .build()
        .map_err(|err| {
            tracing::warn!(target: "session", host = %host, "image upload client could not be built");
            ImageError::Request(err.to_string())
        })?;
    let (request, public_url, cached_bytes) =
        upload_request(&client, upload_base, public_base, token, bytes, on_progress).inspect_err(
            |err| match err {
                ImageError::BlockedHost(_) => tracing::warn!(
                    target: "session",
                    host = %host,
                    "image upload blocked: host is not allowed"
                ),
                other => tracing::warn!(
                    target: "session",
                    host = %host,
                    bytes = size,
                    reason = %other,
                    "image upload rejected before sending"
                ),
            },
        )?;
    tracing::info!(target: "session", host = %host, bytes = size, "image upload started");
    let response = client.execute(request).await.map_err(|err| {
        // 不记录 reqwest 错误文本，避免带出完整 URL。
        tracing::warn!(
            target: "session",
            host = %host,
            bytes = size,
            timeout = err.is_timeout(),
            connect = err.is_connect(),
            elapsed_ms = started.elapsed().as_millis() as u64,
            "image upload request failed"
        );
        ImageError::Request(err.to_string())
    })?;
    let status = response.status();
    if !status.is_success() {
        tracing::warn!(
            target: "session",
            host = %host,
            status = status.as_u16(),
            elapsed_ms = started.elapsed().as_millis() as u64,
            "image upload refused by the host"
        );
        return Err(ImageError::Request(format!(
            "upload returned HTTP {}",
            status.as_u16()
        )));
    }
    super::images::seed_remote_image_cache(public_url.as_str(), cached_bytes);
    tracing::info!(
        target: "session",
        host = %host,
        bytes = size,
        status = status.as_u16(),
        elapsed_ms = started.elapsed().as_millis() as u64,
        "image upload finished"
    );
    Ok(public_url.to_string())
}

fn upload_request(
    client: &Client,
    upload_base: &str,
    public_base: &str,
    token: Option<&str>,
    bytes: Vec<u8>,
    on_progress: Option<ProgressCallback>,
) -> Result<(Request, Url, Vec<u8>), ImageError> {
    let upload_base = base_url(upload_base)?;
    let public_base = base_url(public_base)?;
    if bytes.len() > MAX_IMAGE_BYTES {
        return Err(ImageError::TooLarge);
    }
    let (mime, extension) = image_format(&bytes).ok_or_else(|| {
        ImageError::UnsupportedContent("only PNG/JPEG/GIF/WebP/AVIF are supported".into())
    })?;
    let filename = format!("{:032x}.{extension}", rand::random::<u128>());
    let target = upload_base
        .join(&filename)
        .map_err(|err| ImageError::InvalidUrl(err.to_string()))?;
    let public_url = public_base
        .join(&filename)
        .map_err(|err| ImageError::InvalidUrl(err.to_string()))?;
    let (body, total) = chunked_upload_body(bytes.clone(), on_progress);
    let mut request = client
        .put(target)
        .header(reqwest::header::CONTENT_TYPE, mime)
        .header(reqwest::header::CONTENT_LENGTH, total.to_string())
        .body(body);
    if let Some(token) = token.filter(|token| !token.is_empty()) {
        request = request.bearer_auth(token);
    }
    Ok((
        request
            .build()
            .map_err(|err| ImageError::Request(err.to_string()))?,
        public_url,
        bytes,
    ))
}

fn base_url(raw: &str) -> Result<Url, ImageError> {
    let mut url = Url::parse(raw.trim()).map_err(|err| ImageError::InvalidUrl(err.to_string()))?;
    let host = url
        .host_str()
        .ok_or_else(|| ImageError::InvalidUrl("image host hostname is missing".into()))?;
    let normalized = server::normalize_host(host);
    if normalized.is_empty() {
        return Err(ImageError::InvalidUrl(
            "image host hostname is missing".into(),
        ));
    }
    if proto::forbidden_host(&normalized).is_some() {
        return Err(ImageError::BlockedHost(host.into()));
    }
    let loopback = normalized == "localhost"
        || normalized
            .parse::<IpAddr>()
            .is_ok_and(|ip| ip.is_loopback());
    if url.scheme() != "https" && !(url.scheme() == "http" && loopback) {
        return Err(ImageError::InvalidUrl(
            "image host must use HTTPS; local development may use HTTP".into(),
        ));
    }
    if !url.username().is_empty()
        || url.password().is_some()
        || url.query().is_some()
        || url.fragment().is_some()
    {
        return Err(ImageError::InvalidUrl(
            "image host URL must not contain credentials, query parameters, or fragments".into(),
        ));
    }
    if !url.path().ends_with('/') {
        url.set_path(&format!("{}/", url.path()));
    }
    Ok(url)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn upload_contract_uses_opaque_names_exact_bytes_and_configured_public_base() {
        let bytes = b"\x89PNG\r\n\x1a\npayload".to_vec();
        let (request, public, cached) = upload_request(
            &Client::new(),
            "https://upload.example.com/objects",
            "https://media.example.com/photos",
            Some("test-token"),
            bytes.clone(),
            None,
        )
        .unwrap();
        assert_eq!(request.method(), reqwest::Method::PUT);
        assert_eq!(
            request.headers()[reqwest::header::CONTENT_TYPE],
            "image/png"
        );
        assert_eq!(
            request.headers()[reqwest::header::CONTENT_LENGTH],
            bytes.len().to_string()
        );
        assert_eq!(
            request.headers()[reqwest::header::AUTHORIZATION],
            "Bearer test-token"
        );
        assert_eq!(cached, bytes);
        assert_eq!(
            request.url().path_segments().unwrap().next_back(),
            public.path_segments().unwrap().next_back()
        );
        assert!(request.url().path().starts_with("/objects/"));
        assert!(
            public
                .as_str()
                .starts_with("https://media.example.com/photos/")
        );
    }

    #[test]
    fn rejects_invalid_credentials_and_official_hosts_in_both_bases() {
        for raw in [
            "http://upload.example.com/",
            "https://user:secret@example.com/",
            "https://example.com/?token=secret",
            "file:///tmp/",
        ] {
            assert!(base_url(raw).is_err());
        }
        let official = format!("https://media.{}/", proto::FORBIDDEN_HOST_SUFFIXES[0]);
        assert!(matches!(
            validate_image_host(&official, "https://example.com/"),
            Err(ImageError::BlockedHost(_))
        ));
        assert!(matches!(
            validate_image_host("https://example.com/", &official),
            Err(ImageError::BlockedHost(_))
        ));
        assert!(
            validate_image_host("http://127.0.0.1/upload", "https://images.example.com/").is_ok()
        );
        assert!(
            validate_image_host("http://localhost./upload", "https://images.example.com/").is_ok()
        );
        assert!(validate_image_host("http://[::1]/upload", "https://images.example.com/").is_ok());

        for trailing_dot_official in [
            format!("https://media.{}.", proto::FORBIDDEN_HOST_SUFFIXES[0]),
            format!("https://media.{}..", proto::FORBIDDEN_HOST_SUFFIXES[0]),
        ] {
            assert!(matches!(
                validate_image_host(&trailing_dot_official, "https://example.com/"),
                Err(ImageError::BlockedHost(_))
            ));
            assert!(matches!(
                validate_image_host("https://example.com/", &trailing_dot_official),
                Err(ImageError::BlockedHost(_))
            ));
        }
        for invalid in [
            "https://./upload",
            "https://../upload",
            "http://router.lan./upload",
            "http://app.localhost./upload",
        ] {
            assert!(
                matches!(base_url(invalid), Err(ImageError::InvalidUrl(_))),
                "{invalid}"
            );
        }
    }

    #[test]
    fn refuses_non_images_and_oversized_payloads_before_uploading() {
        assert!(matches!(
            upload_request(
                &Client::new(),
                "https://upload.example.com",
                "https://media.example.com",
                None,
                b"not an image".to_vec(),
                None,
            ),
            Err(ImageError::UnsupportedContent(_))
        ));
        assert!(matches!(
            upload_request(
                &Client::new(),
                "https://upload.example.com",
                "https://media.example.com",
                None,
                vec![0; MAX_IMAGE_BYTES + 1],
                None,
            ),
            Err(ImageError::TooLarge)
        ));
    }
}
