//! 媒体上传/下载共享进度回调、节流器与带 `Content-Length` 友好的分块上传体。

use std::pin::Pin;
use std::sync::Arc;
use std::task::{Context, Poll};
use std::time::{Duration, Instant};

use futures_core::Stream;

/// 媒体传输进度回调：`(已传输字节数, 已知总字节数)`。
pub type ProgressCallback = Arc<dyn Fn(u64, Option<u64>) + Send + Sync>;

const PROGRESS_BYTES_STEP: u64 = 32 * 1024;
const PROGRESS_INTERVAL: Duration = Duration::from_millis(50);
const UPLOAD_CHUNK_BYTES: usize = 32 * 1024;

/// 进度回调节流器：在起始字节 0、每推进 >= 32 KiB、间隔 >= 50ms 或完成时触发。
#[derive(Debug, Default)]
pub(crate) struct ProgressThrottle {
    last_bytes: u64,
    last_emit: Option<Instant>,
}

impl ProgressThrottle {
    pub(crate) fn new() -> Self {
        Self::default()
    }

    pub(crate) fn should_emit(
        &mut self,
        transferred: u64,
        total: Option<u64>,
        force: bool,
    ) -> bool {
        let is_initial = self.last_emit.is_none();
        let is_final = total.is_some_and(|expected| expected > 0 && transferred >= expected);
        let bytes_delta = transferred.saturating_sub(self.last_bytes);
        let time_elapsed = self
            .last_emit
            .is_some_and(|prev| prev.elapsed() >= PROGRESS_INTERVAL);
        if force || is_initial || is_final || bytes_delta >= PROGRESS_BYTES_STEP || time_elapsed {
            self.last_bytes = transferred;
            self.last_emit = Some(Instant::now());
            true
        } else {
            false
        }
    }

    pub(crate) fn emit(
        &mut self,
        callback: &Option<ProgressCallback>,
        transferred: u64,
        total: Option<u64>,
        force: bool,
    ) {
        if let Some(cb) = callback
            && self.should_emit(transferred, total, force)
        {
            cb(transferred, total);
        }
    }
}

struct ChunkedProgressStream {
    bytes: Vec<u8>,
    offset: usize,
    total: u64,
    started: bool,
    on_progress: Option<ProgressCallback>,
    throttle: ProgressThrottle,
}

impl Stream for ChunkedProgressStream {
    type Item = Result<Vec<u8>, std::io::Error>;

    fn poll_next(self: Pin<&mut Self>, _cx: &mut Context<'_>) -> Poll<Option<Self::Item>> {
        let this = self.get_mut();
        if !this.started {
            this.started = true;
            this.throttle
                .emit(&this.on_progress, 0, Some(this.total), true);
        }
        if this.offset >= this.bytes.len() {
            return Poll::Ready(None);
        }
        let end = this
            .offset
            .saturating_add(UPLOAD_CHUNK_BYTES)
            .min(this.bytes.len());
        let chunk = this.bytes[this.offset..end].to_vec();
        this.offset = end;
        let sent = this.offset as u64;
        let is_done = this.offset >= this.bytes.len();
        this.throttle
            .emit(&this.on_progress, sent, Some(this.total), is_done);
        Poll::Ready(Some(Ok(chunk)))
    }
}

/// 将字节载荷包装为 32 KiB 分块流式 `reqwest::Body` 并返回总字节数。
///
/// 调用方必须显式设置 `CONTENT_LENGTH` 头（Cloudflare Workers 与 S3 预签名 PUT 均要求已知长度）。
pub(crate) fn chunked_upload_body(
    bytes: Vec<u8>,
    on_progress: Option<ProgressCallback>,
) -> (reqwest::Body, u64) {
    let total = bytes.len() as u64;
    let stream = ChunkedProgressStream {
        bytes,
        offset: 0,
        total,
        started: false,
        on_progress,
        throttle: ProgressThrottle::new(),
    };
    (reqwest::Body::wrap_stream(stream), total)
}

#[cfg(test)]
mod tests {
    use std::sync::Mutex;

    use super::*;

    #[test]
    fn throttle_emits_start_step_and_completion() {
        let mut throttle = ProgressThrottle::new();
        assert!(throttle.should_emit(0, Some(100_000), false));
        assert!(!throttle.should_emit(1024, Some(100_000), false));
        assert!(throttle.should_emit(32 * 1024, Some(100_000), false));
        assert!(!throttle.should_emit(32 * 1024 + 100, Some(100_000), false));
        assert!(throttle.should_emit(100_000, Some(100_000), false));
    }

    #[tokio::test]
    async fn chunked_upload_body_reports_zero_intermediate_and_total() {
        let events = Arc::new(Mutex::new(Vec::new()));
        let captured = Arc::clone(&events);
        let cb: ProgressCallback = Arc::new(move |sent, total| {
            captured.lock().unwrap().push((sent, total));
        });
        let payload = vec![42u8; 80 * 1024];
        let (_body, total) = chunked_upload_body(payload.clone(), Some(cb));
        assert_eq!(total, payload.len() as u64);

        let mut stream = ChunkedProgressStream {
            bytes: payload,
            offset: 0,
            total,
            started: false,
            on_progress: Some(Arc::new({
                let captured = Arc::clone(&events);
                move |sent, t| captured.lock().unwrap().push((sent, t))
            })),
            throttle: ProgressThrottle::new(),
        };
        let mut collected = 0usize;
        std::future::poll_fn(|cx| {
            while let Poll::Ready(item) = Pin::new(&mut stream).poll_next(cx) {
                match item {
                    Some(Ok(chunk)) => collected += chunk.len(),
                    Some(Err(err)) => panic!("unexpected stream error: {err}"),
                    None => return Poll::Ready(()),
                }
            }
            Poll::Pending
        })
        .await;
        assert_eq!(collected as u64, total);
        let log = events.lock().unwrap();
        assert_eq!(log.first().copied(), Some((0, Some(total))));
        assert_eq!(log.last().copied(), Some((total, Some(total))));
        assert!(log.len() >= 3);
    }
}
