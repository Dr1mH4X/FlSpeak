//! TS 服务器频道图片缓存、路径编码与光栅图格式校验。

use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

use tokio::sync::mpsc;

use super::cache::{self, MediaCacheSpec};
use super::images::{MAX_IMAGE_BYTES, image_format};
use crate::SessionError;

/// TS 服务器频道聊天图片默认子目录。
pub(crate) const CHANNEL_IMAGES_SUBDIR: &str = "/flspeak-images";
const MAX_CHANNEL_IMAGES_PER_SERVER: usize = 256;
const MAX_CHANNEL_IMAGE_BYTES_PER_SERVER: u64 = 256 * 1024 * 1024;
const MAX_REMOTE_PATH_BYTES: usize = 512;

const SPEC: MediaCacheSpec = MediaCacheSpec {
    dir_name: "channel-images",
    max_entry_bytes: MAX_IMAGE_BYTES,
    max_files_per_server: MAX_CHANNEL_IMAGES_PER_SERVER,
    max_bytes_per_server: MAX_CHANNEL_IMAGE_BYTES_PER_SERVER,
    sync_all: false,
};

/// TS 服务器聊天图片仅放行光栅图魔数（PNG / JPEG / GIF / WebP），明确拒绝 SVG 等格式。
pub(crate) fn raster_image_format(bytes: &[u8]) -> Option<(&'static str, &'static str)> {
    match image_format(bytes) {
        Some(found @ ("image/png" | "image/jpeg" | "image/gif" | "image/webp", _)) => Some(found),
        _ => None,
    }
}

pub(crate) fn is_supported_raster_image(bytes: &[u8]) -> bool {
    raster_image_format(bytes).is_some()
}

/// 校验频道图片远端路径：必须以 `/` 开头且为非根目录文件，禁止 `.`、`..`、反斜杠、空段与控制字符。
pub(crate) fn validate_channel_image_path(path: &str) -> Result<(), SessionError> {
    if path.len() > MAX_REMOTE_PATH_BYTES {
        return Err(SessionError::FileInvalidPath);
    }
    crate::channel_tools::remote_file_path(path)
}

/// 生成带 UTC 时间前缀的文件名：`<YYYYMMDD-HHMMSS>-<8位随机十六进制>.<ext>`。
pub(crate) fn generate_chat_image_filename(extension: &str) -> String {
    let now_secs = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs();
    format_chat_image_filename(now_secs, rand::random::<u32>(), extension)
}

pub(crate) fn format_chat_image_filename(
    unix_secs: u64,
    random_suffix: u32,
    extension: &str,
) -> String {
    let days = (unix_secs / 86_400) as i64;
    let secs_of_day = unix_secs % 86_400;
    let hour = secs_of_day / 3_600;
    let minute = (secs_of_day % 3_600) / 60;
    let second = secs_of_day % 60;
    let (year, month, day) = civil_from_days(days);
    format!(
        "{year:04}{month:02}{day:02}-{hour:02}{minute:02}{second:02}-{random_suffix:08x}.{extension}"
    )
}

/// Howard Hinnant 算法：将 Unix 纪元以来的天数转为公历 `(year, month, day)`。
fn civil_from_days(days_since_epoch: i64) -> (i64, u32, u32) {
    let z = days_since_epoch + 719_468;
    let era = if z >= 0 { z } else { z - 146_096 } / 146_097;
    let doe = (z - era * 146_097) as u64;
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365;
    let y = yoe as i64 + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    let year = y + i64::from(m <= 2);
    (year, m as u32, d as u32)
}

fn is_uri_unreserved(byte: u8) -> bool {
    byte.is_ascii_alphanumeric() || matches!(byte, b'-' | b'_' | b'.' | b'~')
}

fn percent_encode_segment(segment: &str) -> String {
    let mut out = String::with_capacity(segment.len());
    for byte in segment.bytes() {
        if is_uri_unreserved(byte) {
            out.push(byte as char);
        } else {
            use std::fmt::Write;
            let _ = write!(&mut out, "%{byte:02X}");
        }
    }
    out
}

/// 将 `(channel_id, remote_path)` 编码为相对当前服务器的 `tsfile://<cid><percent-encoded-path>` URI。
pub(crate) fn format_tsfile_uri(
    channel_id: u64,
    remote_path: &str,
) -> Result<String, SessionError> {
    if channel_id == 0 {
        return Err(SessionError::NotInChannel);
    }
    validate_channel_image_path(remote_path)?;
    let encoded_segments: Vec<String> = remote_path[1..]
        .split('/')
        .map(percent_encode_segment)
        .collect();
    Ok(format!(
        "tsfile://{channel_id}/{}",
        encoded_segments.join("/")
    ))
}

fn hex_nibble(byte: u8) -> Option<u8> {
    match byte {
        b'0'..=b'9' => Some(byte - b'0'),
        b'a'..=b'f' => Some(byte - b'a' + 10),
        b'A'..=b'F' => Some(byte - b'A' + 10),
        _ => None,
    }
}

/// 解码 percent-encoded 路径并执行严格的频道文件路径校验。
pub(crate) fn decode_channel_image_path(encoded: &str) -> Result<String, SessionError> {
    if !encoded.starts_with('/') {
        return Err(SessionError::FileInvalidPath);
    }
    let bytes = encoded.as_bytes();
    let mut decoded = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' {
            if i + 2 >= bytes.len() {
                return Err(SessionError::FileInvalidPath);
            }
            let hi = hex_nibble(bytes[i + 1]).ok_or(SessionError::FileInvalidPath)?;
            let lo = hex_nibble(bytes[i + 2]).ok_or(SessionError::FileInvalidPath)?;
            let value = (hi << 4) | lo;
            // 禁止通过 %2F / %5C 伪造路径分隔符。
            if value == b'/' || value == b'\\' || value == 0 {
                return Err(SessionError::FileInvalidPath);
            }
            decoded.push(value);
            i += 3;
        } else {
            decoded.push(bytes[i]);
            i += 1;
        }
    }
    let path = String::from_utf8(decoded).map_err(|_| SessionError::FileInvalidPath)?;
    validate_channel_image_path(&path)?;
    Ok(path)
}

fn cache_file_name(channel_id: u64, remote_path: &str) -> String {
    format!("{channel_id}.{}.bin", cache::sha1_hex(remote_path))
}

fn load_from_disk(
    store_path: &Path,
    server_id: &str,
    channel_id: u64,
    remote_path: &str,
) -> Option<Vec<u8>> {
    if channel_id == 0 || validate_channel_image_path(remote_path).is_err() {
        return None;
    }
    let bytes = cache::load_hit(
        store_path,
        SPEC,
        server_id,
        &cache_file_name(channel_id, remote_path),
    )?;
    if !is_supported_raster_image(&bytes) {
        return None;
    }
    Some(bytes)
}

fn save_to_disk(
    store_path: &Path,
    server_id: &str,
    channel_id: u64,
    remote_path: &str,
    bytes: &[u8],
) -> Result<(), String> {
    if channel_id == 0
        || validate_channel_image_path(remote_path).is_err()
        || !is_supported_raster_image(bytes)
    {
        return Err("invalid channel image cache data".to_string());
    }
    cache::save(
        store_path,
        SPEC,
        server_id,
        &cache_file_name(channel_id, remote_path),
        bytes,
    )
}

enum ChannelImageDiskJob {
    Load {
        store_path: PathBuf,
        server_id: String,
        channel_id: u64,
        remote_path: String,
        on_done: Box<dyn FnOnce(Option<Vec<u8>>) + Send>,
    },
    Save {
        store_path: PathBuf,
        server_id: String,
        channel_id: u64,
        remote_path: String,
        bytes: Vec<u8>,
    },
    RemoveServer {
        store_path: PathBuf,
        server_id: String,
    },
    MoveServer {
        store_path: PathBuf,
        old_id: String,
        new_id: String,
    },
    PruneOrphans {
        store_path: PathBuf,
        active_server_ids: Vec<String>,
    },
    #[cfg(test)]
    Flush(tokio::sync::oneshot::Sender<()>),
}

impl ChannelImageDiskJob {
    fn run(self) {
        match self {
            ChannelImageDiskJob::Load {
                store_path,
                server_id,
                channel_id,
                remote_path,
                on_done,
            } => {
                on_done(load_from_disk(
                    &store_path,
                    &server_id,
                    channel_id,
                    &remote_path,
                ));
            }
            ChannelImageDiskJob::Save {
                store_path,
                server_id,
                channel_id,
                remote_path,
                bytes,
            } => {
                if let Err(error) =
                    save_to_disk(&store_path, &server_id, channel_id, &remote_path, &bytes)
                {
                    tracing::warn!(
                        target: "session",
                        channel_id,
                        error = %error,
                        "failed to save the channel image cache"
                    );
                }
            }
            ChannelImageDiskJob::RemoveServer {
                store_path,
                server_id,
            } => {
                cache::remove_server(&store_path, SPEC, &server_id);
            }
            ChannelImageDiskJob::MoveServer {
                store_path,
                old_id,
                new_id,
            } => {
                cache::move_server(&store_path, SPEC, &old_id, &new_id);
            }
            ChannelImageDiskJob::PruneOrphans {
                store_path,
                active_server_ids,
            } => {
                let refs: Vec<&str> = active_server_ids.iter().map(String::as_str).collect();
                cache::prune_orphans(&store_path, SPEC, &refs);
            }
            #[cfg(test)]
            ChannelImageDiskJob::Flush(reply) => {
                let _ = reply.send(());
            }
        }
    }
}

/// 单一 FIFO 阻塞磁盘线程队列，负责频道图片按服磁盘缓存的读写与清理。
pub(crate) struct ChannelImageDiskQueue {
    tx: Option<mpsc::UnboundedSender<ChannelImageDiskJob>>,
}

impl ChannelImageDiskQueue {
    pub(crate) fn new() -> Self {
        let (tx, mut rx) = mpsc::unbounded_channel::<ChannelImageDiskJob>();
        match std::thread::Builder::new()
            .name("flspeak-channel-image-disk".into())
            .spawn(move || {
                while let Some(job) = rx.blocking_recv() {
                    job.run();
                }
            }) {
            Ok(_) => Self { tx: Some(tx) },
            Err(error) => {
                tracing::warn!(
                    target: "session",
                    error = %error,
                    "failed to spawn the channel image disk worker; falling back to inline IO"
                );
                Self { tx: None }
            }
        }
    }

    fn dispatch(&self, job: ChannelImageDiskJob) {
        if let Some(tx) = &self.tx {
            if let Err(mpsc::error::SendError(job)) = tx.send(job) {
                job.run();
            }
        } else {
            job.run();
        }
    }

    pub(crate) fn load(
        &self,
        store_path: PathBuf,
        server_id: String,
        channel_id: u64,
        remote_path: String,
        on_done: impl FnOnce(Option<Vec<u8>>) + Send + 'static,
    ) {
        self.dispatch(ChannelImageDiskJob::Load {
            store_path,
            server_id,
            channel_id,
            remote_path,
            on_done: Box::new(on_done),
        });
    }

    pub(crate) fn save(
        &self,
        store_path: PathBuf,
        server_id: String,
        channel_id: u64,
        remote_path: String,
        bytes: Vec<u8>,
    ) {
        self.dispatch(ChannelImageDiskJob::Save {
            store_path,
            server_id,
            channel_id,
            remote_path,
            bytes,
        });
    }

    pub(crate) fn remove_server(&self, store_path: PathBuf, server_id: String) {
        self.dispatch(ChannelImageDiskJob::RemoveServer {
            store_path,
            server_id,
        });
    }

    pub(crate) fn move_server(&self, store_path: PathBuf, old_id: String, new_id: String) {
        self.dispatch(ChannelImageDiskJob::MoveServer {
            store_path,
            old_id,
            new_id,
        });
    }

    pub(crate) fn prune_orphans(&self, store_path: PathBuf, active_server_ids: Vec<String>) {
        self.dispatch(ChannelImageDiskJob::PruneOrphans {
            store_path,
            active_server_ids,
        });
    }

    #[cfg(test)]
    pub(crate) async fn flush(&self) {
        let (tx, rx) = tokio::sync::oneshot::channel();
        self.dispatch(ChannelImageDiskJob::Flush(tx));
        let _ = rx.await;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn raster_whitelist_accepts_png_jpeg_gif_webp_and_rejects_svg_and_avif() {
        assert_eq!(
            raster_image_format(b"\x89PNG\r\n\x1a\npayload"),
            Some(("image/png", "png"))
        );
        assert_eq!(
            raster_image_format(&[0xFF, 0xD8, 0xFF, 0xE0]),
            Some(("image/jpeg", "jpg"))
        );
        assert_eq!(
            raster_image_format(b"GIF89a..."),
            Some(("image/gif", "gif"))
        );
        assert_eq!(
            raster_image_format(b"RIFF\x00\x00\x00\x00WEBP"),
            Some(("image/webp", "webp"))
        );
        // SVG and AVIF must be rejected for channel images.
        assert_eq!(
            raster_image_format(b"<svg xmlns=\"http://www.w3.org/2000/svg\"></svg>"),
            None
        );
        assert_eq!(raster_image_format(b"\x00\x00\x00\x1cftypavif"), None);
    }

    #[test]
    fn timestamp_filename_formats_utc_prefix_and_sorts_chronologically() {
        let earlier = format_chat_image_filename(1_765_800_000, 0x00ab_cdef, "png");
        let later = format_chat_image_filename(1_765_800_060, 0x0000_0001, "png");
        assert!(earlier.ends_with("-00abcdef.png"));
        assert!(earlier < later);
        assert_eq!(
            format_chat_image_filename(0, 0x1234_5678, "jpg"),
            "19700101-000000-12345678.jpg"
        );
    }

    #[test]
    fn tsfile_uri_roundtrips_spaces_parens_and_non_ascii_and_rejects_traversal() {
        let path = "/flspeak-images/shot (1) \u{622A}\u{56FE}.png";
        let uri = format_tsfile_uri(42, path).unwrap();
        assert_eq!(
            uri,
            "tsfile://42/flspeak-images/shot%20%281%29%20%E6%88%AA%E5%9B%BE.png"
        );
        let encoded_path = uri.strip_prefix("tsfile://42").unwrap();
        assert_eq!(decode_channel_image_path(encoded_path).unwrap(), path);

        for bad in [
            "no-leading-slash.png",
            "/",
            "/flspeak-images/",
            "/flspeak-images/../secret.png",
            "/flspeak-images/%2e%2e/secret.png",
            "/flspeak-images/a%2Fb.png",
            "/flspeak-images/a%5Cb.png",
            "/flspeak-images/a%00b.png",
            "/flspeak-images/a%0Ab.png",
            "/flspeak-images//dup.png",
        ] {
            assert!(
                decode_channel_image_path(bad).is_err(),
                "expected invalid path for {bad}"
            );
        }
    }

    #[tokio::test]
    async fn disk_queue_persists_and_isolates_by_server_channel_and_path() {
        let dir = std::env::temp_dir().join(format!(
            "flspeak-channel-img-cache-{:x}",
            rand::random::<u64>()
        ));
        let store_path = dir.join("preferences.json");
        let queue = ChannelImageDiskQueue::new();
        let png = b"\x89PNG\r\n\x1a\ncontent".to_vec();

        queue.save(
            store_path.clone(),
            "srv-a".into(),
            5,
            "/flspeak-images/a.png".into(),
            png.clone(),
        );
        queue.flush().await;

        let (tx, rx) = tokio::sync::oneshot::channel();
        queue.load(
            store_path.clone(),
            "srv-a".into(),
            5,
            "/flspeak-images/a.png".into(),
            move |bytes| {
                let _ = tx.send(bytes);
            },
        );
        assert_eq!(rx.await.unwrap(), Some(png));

        let (tx_other, rx_other) = tokio::sync::oneshot::channel();
        queue.load(
            store_path.clone(),
            "srv-a".into(),
            6,
            "/flspeak-images/a.png".into(),
            move |bytes| {
                let _ = tx_other.send(bytes);
            },
        );
        assert_eq!(rx_other.await.unwrap(), None);

        let _ = std::fs::remove_dir_all(&dir);
    }
}
