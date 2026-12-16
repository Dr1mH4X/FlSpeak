use crate::{SessionError, SessionEvent};
use std::path::{Path, PathBuf};
use std::pin::Pin;
use std::sync::{
    Arc, Mutex, OnceLock,
    atomic::{AtomicU64, Ordering},
};
use std::task::{Context, Poll};
use std::time::{Duration, Instant};
use tokio::io::AsyncWrite;
use tokio::sync::broadcast;
use tsclient_rs::{
    AbortSignal, FileDownloadInfo, FileTransferOptions, S3DownloadDataOptions, S3FileDownloadInfo,
    S3TransferOptions,
};
const TRANSFER_PROGRESS_BYTES: u64 = 256 * 1024;
const TRANSFER_PROGRESS_INTERVAL: Duration = Duration::from_millis(200);

/// 无重定向 HTTP 客户端，专用于 TS6 S3 预签名传输，防止服务端重定向绕过主机边界。
pub(crate) fn s3_http_client() -> reqwest::Client {
    static CLIENT: OnceLock<reqwest::Client> = OnceLock::new();
    CLIENT
        .get_or_init(|| {
            reqwest::Client::builder()
                .redirect(reqwest::redirect::Policy::none())
                .build()
                .unwrap_or_else(|_| reqwest::Client::new())
        })
        .clone()
}

#[allow(clippy::too_many_arguments)]
pub(crate) async fn receive(
    host: String,
    info: FileDownloadInfo,
    destination: PathBuf,
    id: u64,
    events: broadcast::Sender<SessionEvent>,
    epoch: u64,
    current: Arc<AtomicU64>,
    abort: AbortSignal,
) -> Result<(), SessionError> {
    let started = Instant::now();
    let outcome = receive_inner(
        host,
        info,
        destination.clone(),
        id,
        events,
        epoch,
        current,
        abort,
    )
    .await;
    log_download_outcome("tcp", id, &destination, started, &outcome).await;
    outcome
}

#[allow(clippy::too_many_arguments)]
async fn receive_inner(
    host: String,
    info: FileDownloadInfo,
    destination: PathBuf,
    id: u64,
    events: broadcast::Sender<SessionEvent>,
    epoch: u64,
    current: Arc<AtomicU64>,
    abort: AbortSignal,
) -> Result<(), SessionError> {
    if destination
        .try_exists()
        .map_err(|error| SessionError::Transfer(error.to_string()))?
    {
        return Err(SessionError::Transfer("destination already exists".into()));
    }
    if abort.is_aborted() {
        return Err(SessionError::TransferCancelled);
    }
    let staging =
        destination.with_file_name(format!(".flspeak-{:032x}.part", rand::random::<u128>()));
    let file = tokio::fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(&staging)
        .await
        .map_err(|error| SessionError::Transfer(error.to_string()))?;
    let options = FileTransferOptions {
        signal: Some(abort.clone()),
        ..Default::default()
    };
    let transfer = async {
        let mut writer = ProgressWriter::new(file, id, info.size, events);
        tsclient_rs::download_file_data_with_options(&host, &info, &mut writer, &options)
            .await
            .map_err(|err| {
                if abort.is_aborted() {
                    SessionError::TransferCancelled
                } else {
                    crate::channel_tools::protocol_error(err)
                }
            })?;
        writer
            .inner
            .sync_all()
            .await
            .map_err(|error| SessionError::Transfer(error.to_string()))?;
        drop(writer);
        if abort.is_aborted() {
            return Err(SessionError::TransferCancelled);
        }
        let link_result = tokio::fs::hard_link(&staging, &destination).await;
        finish_staging(&staging, &destination, link_result).await
    };
    let disconnected = async {
        while current.load(Ordering::SeqCst) == epoch {
            tokio::time::sleep(Duration::from_millis(100)).await;
        }
    };
    let outcome = tokio::select! {
        biased;
        () = disconnected => {
            abort.abort();
            Err(SessionError::NotConnected)
        }
        () = abort.wait_for_abort() => Err(SessionError::TransferCancelled),
        result = transfer => result,
    };
    let cleanup = match tokio::fs::remove_file(&staging).await {
        Ok(()) => Ok(()),
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(()),
        Err(error) => {
            tracing::warn!(
                target: "session",
                transfer_id = id,
                error = %error,
                "failed to remove the staged download file"
            );
            Err(SessionError::Transfer(error.to_string()))
        }
    };
    outcome.and(cleanup)
}

#[allow(clippy::too_many_arguments)]
pub(crate) async fn receive_s3(
    info: S3FileDownloadInfo,
    destination: PathBuf,
    id: u64,
    events: broadcast::Sender<SessionEvent>,
    epoch: u64,
    current: Arc<AtomicU64>,
    abort: AbortSignal,
) -> Result<(), SessionError> {
    let started = Instant::now();
    let outcome =
        receive_s3_inner(info, destination.clone(), id, events, epoch, current, abort).await;
    log_download_outcome("s3", id, &destination, started, &outcome).await;
    outcome
}

#[allow(clippy::too_many_arguments)]
async fn receive_s3_inner(
    info: S3FileDownloadInfo,
    destination: PathBuf,
    id: u64,
    events: broadcast::Sender<SessionEvent>,
    epoch: u64,
    current: Arc<AtomicU64>,
    abort: AbortSignal,
) -> Result<(), SessionError> {
    if destination
        .try_exists()
        .map_err(|error| SessionError::Transfer(error.to_string()))?
    {
        return Err(SessionError::Transfer("destination already exists".into()));
    }
    if abort.is_aborted() {
        return Err(SessionError::TransferCancelled);
    }
    let staging =
        destination.with_file_name(format!(".flspeak-{:032x}.part", rand::random::<u128>()));
    let mut file = tokio::fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(&staging)
        .await
        .map_err(|error| SessionError::Transfer(error.to_string()))?;
    let throttle = Arc::new(Mutex::new((0u64, Instant::now())));
    let progress_events = events.clone();
    let options = S3DownloadDataOptions {
        seek_position: 0,
        transfer: S3TransferOptions {
            http_client: Some(s3_http_client()),
            signal: Some(abort.clone()),
            on_progress: Some(Arc::new(move |progress| {
                let Ok(mut state) = throttle.lock() else {
                    return;
                };
                if progress.transferred_bytes.saturating_sub(state.0) < TRANSFER_PROGRESS_BYTES
                    && state.1.elapsed() < TRANSFER_PROGRESS_INTERVAL
                    && progress.transferred_bytes < progress.total_bytes
                {
                    return;
                }
                state.0 = progress.transferred_bytes;
                state.1 = Instant::now();
                let _ = progress_events.send(SessionEvent::TransferProgress {
                    id,
                    transferred: progress.transferred_bytes,
                    total: progress.total_bytes,
                });
            })),
        },
    };
    let transfer = async {
        tsclient_rs::download_s3_file_data(&info, &mut file, &options)
            .await
            .map_err(|err| {
                if abort.is_aborted() {
                    SessionError::TransferCancelled
                } else {
                    crate::channel_tools::protocol_error(err)
                }
            })?;
        file.sync_all()
            .await
            .map_err(|error| SessionError::Transfer(error.to_string()))?;
        drop(file);
        if abort.is_aborted() {
            return Err(SessionError::TransferCancelled);
        }
        let link_result = tokio::fs::hard_link(&staging, &destination).await;
        finish_staging(&staging, &destination, link_result).await
    };
    let disconnected = async {
        while current.load(Ordering::SeqCst) == epoch {
            tokio::time::sleep(Duration::from_millis(100)).await;
        }
    };
    let outcome = tokio::select! {
        biased;
        () = disconnected => {
            abort.abort();
            Err(SessionError::NotConnected)
        }
        () = abort.wait_for_abort() => Err(SessionError::TransferCancelled),
        result = transfer => result,
    };
    let cleanup = match tokio::fs::remove_file(&staging).await {
        Ok(()) => Ok(()),
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(()),
        Err(error) => {
            tracing::warn!(
                target: "session",
                transfer_id = id,
                error = %error,
                "failed to remove the staged download file"
            );
            Err(SessionError::Transfer(error.to_string()))
        }
    };
    outcome.and(cleanup)
}

/// 记录下载结局：成功 INFO，断线与失败 WARN，用户取消仅 DEBUG（取消入口已记 INFO）。
async fn log_download_outcome(
    transport: &'static str,
    id: u64,
    destination: &Path,
    started: Instant,
    outcome: &Result<(), SessionError>,
) {
    let elapsed_ms = started.elapsed().as_millis() as u64;
    match outcome {
        Ok(()) => {
            let bytes = tokio::fs::metadata(destination)
                .await
                .map(|meta| meta.len())
                .unwrap_or(0);
            tracing::info!(
                target: "session",
                transfer_id = id,
                transport,
                bytes,
                elapsed_ms,
                "file download completed"
            );
        }
        Err(SessionError::TransferCancelled) => {
            tracing::debug!(
                target: "session",
                transfer_id = id,
                transport,
                elapsed_ms,
                "file download cancelled"
            );
        }
        Err(SessionError::NotConnected) => {
            tracing::warn!(
                target: "session",
                transfer_id = id,
                transport,
                elapsed_ms,
                "file download interrupted by disconnect"
            );
        }
        Err(error) => {
            tracing::warn!(
                target: "session",
                transfer_id = id,
                transport,
                elapsed_ms,
                error = %error,
                "file download failed"
            );
        }
    }
}

async fn finish_staging(
    staging: &Path,
    destination: &Path,
    link_result: std::io::Result<()>,
) -> Result<(), SessionError> {
    match link_result {
        Ok(()) => Ok(()),
        Err(error) if error.kind() == std::io::ErrorKind::AlreadyExists => {
            Err(SessionError::Transfer(error.to_string()))
        }
        Err(error) => {
            tracing::debug!(
                target: "session",
                error = %error,
                "hard link unavailable, renaming the staged file instead"
            );
            if destination
                .try_exists()
                .map_err(|error| SessionError::Transfer(error.to_string()))?
            {
                return Err(SessionError::Transfer("destination already exists".into()));
            }
            tokio::fs::rename(staging, destination)
                .await
                .map_err(|error| SessionError::Transfer(error.to_string()))
        }
    }
}

/// 下载进度写入器。
struct ProgressWriter {
    inner: tokio::fs::File,
    id: u64,
    total: u64,
    transferred: u64,
    last_emit_bytes: u64,
    last_emit_at: Instant,
    events: broadcast::Sender<SessionEvent>,
}

impl ProgressWriter {
    fn new(
        inner: tokio::fs::File,
        id: u64,
        total: u64,
        events: broadcast::Sender<SessionEvent>,
    ) -> Self {
        Self {
            inner,
            id,
            total,
            transferred: 0,
            last_emit_bytes: 0,
            last_emit_at: Instant::now(),
            events,
        }
    }

    fn record(&mut self, written: usize) {
        self.transferred += written as u64;
        if self.transferred.saturating_sub(self.last_emit_bytes) < TRANSFER_PROGRESS_BYTES
            && self.last_emit_at.elapsed() < TRANSFER_PROGRESS_INTERVAL
        {
            return;
        }
        self.last_emit_bytes = self.transferred;
        self.last_emit_at = Instant::now();
        let _ = self.events.send(SessionEvent::TransferProgress {
            id: self.id,
            transferred: self.transferred,
            total: self.total,
        });
    }
}

impl AsyncWrite for ProgressWriter {
    fn poll_write(
        self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: &[u8],
    ) -> Poll<std::io::Result<usize>> {
        let this = self.get_mut();
        let poll = Pin::new(&mut this.inner).poll_write(cx, buf);
        if let Poll::Ready(Ok(written)) = &poll {
            this.record(*written);
        }
        poll
    }

    fn poll_flush(self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<std::io::Result<()>> {
        Pin::new(&mut self.get_mut().inner).poll_flush(cx)
    }

    fn poll_shutdown(self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<std::io::Result<()>> {
        Pin::new(&mut self.get_mut().inner).poll_shutdown(cx)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;

    async fn root() -> PathBuf {
        let path =
            std::env::temp_dir().join(format!("fls-download-test-{}", rand::random::<u64>()));
        tokio::fs::create_dir_all(&path).await.unwrap();
        path
    }
    async fn server(bytes: &'static [u8], size: u64) -> FileDownloadInfo {
        let socket = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let port = socket.local_addr().unwrap().port();
        tokio::spawn(async move {
            let (mut peer, _) = socket.accept().await.unwrap();
            let mut key = [0; 3];
            peer.read_exact(&mut key).await.unwrap();
            assert_eq!(&key, b"key");
            peer.write_all(bytes).await.unwrap();
        });
        FileDownloadInfo {
            client_file_transfer_id: 1,
            server_file_transfer_id: 1,
            file_transfer_key: "key".into(),
            port: port.into(),
            size,
            seek_position: 0,
            ip: None,
        }
    }
    #[tokio::test]
    async fn complete_download_is_published_and_existing_file_is_preserved() {
        let root = root().await;
        let path = root.join("file.txt");
        let (events, _) = broadcast::channel(8);
        let current = Arc::new(AtomicU64::new(1));
        let info = server(b"verified bytes", 14).await;
        receive(
            "127.0.0.1".into(),
            info.clone(),
            path.clone(),
            1,
            events.clone(),
            1,
            current.clone(),
            AbortSignal::new(),
        )
        .await
        .unwrap();
        assert_eq!(tokio::fs::read(&path).await.unwrap(), b"verified bytes");
        assert!(
            receive(
                "127.0.0.1".into(),
                info,
                path.clone(),
                2,
                events,
                1,
                current,
                AbortSignal::new(),
            )
            .await
            .is_err()
        );
        assert_eq!(tokio::fs::read(&path).await.unwrap(), b"verified bytes");
        let mut entries = tokio::fs::read_dir(&root).await.unwrap();
        assert!(entries.next_entry().await.unwrap().is_some());
        assert!(entries.next_entry().await.unwrap().is_none());
        tokio::fs::remove_dir_all(root).await.unwrap();
    }
    #[tokio::test]
    async fn truncated_download_leaves_no_destination_or_partial_file() {
        let root = root().await;
        let (events, _) = broadcast::channel(8);
        let info = server(b"short", 20).await;
        assert!(
            receive(
                "127.0.0.1".into(),
                info,
                root.join("file"),
                1,
                events,
                1,
                Arc::new(AtomicU64::new(1)),
                AbortSignal::new(),
            )
            .await
            .is_err()
        );
        assert!(
            tokio::fs::read_dir(&root)
                .await
                .unwrap()
                .next_entry()
                .await
                .unwrap()
                .is_none()
        );
        tokio::fs::remove_dir_all(root).await.unwrap();
    }
    #[tokio::test]
    async fn changing_connection_epoch_cancels_and_removes_staging_file() {
        let root = root().await;
        let socket = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let port = socket.local_addr().unwrap().port();
        let current = Arc::new(AtomicU64::new(1));
        let update = current.clone();
        let peer = tokio::spawn(async move {
            let (mut peer, _) = socket.accept().await.unwrap();
            let mut key = [0; 3];
            peer.read_exact(&mut key).await.unwrap();
            update.store(2, Ordering::SeqCst);
            let mut end = [0; 1];
            assert_eq!(peer.read(&mut end).await.unwrap(), 0);
        });
        let info = FileDownloadInfo {
            client_file_transfer_id: 1,
            server_file_transfer_id: 1,
            file_transfer_key: "key".into(),
            port: port.into(),
            size: 100,
            seek_position: 0,
            ip: None,
        };
        let (events, _) = broadcast::channel(8);
        assert!(matches!(
            receive(
                "127.0.0.1".into(),
                info,
                root.join("file"),
                1,
                events,
                1,
                current,
                AbortSignal::new(),
            )
            .await,
            Err(SessionError::NotConnected)
        ));
        peer.await.unwrap();
        assert!(
            tokio::fs::read_dir(&root)
                .await
                .unwrap()
                .next_entry()
                .await
                .unwrap()
                .is_none()
        );
        tokio::fs::remove_dir_all(root).await.unwrap();
    }
    #[tokio::test]
    async fn finish_staging_falls_back_to_rename_when_hard_link_is_blocked() {
        let root = root().await;
        let staging = root.join(".flspeak-fallback.part");
        let destination = root.join("file.txt");
        tokio::fs::write(&staging, b"android fallback")
            .await
            .unwrap();
        finish_staging(
            &staging,
            &destination,
            Err(std::io::Error::from(std::io::ErrorKind::PermissionDenied)),
        )
        .await
        .unwrap();
        assert!(!staging.try_exists().unwrap());
        assert_eq!(
            tokio::fs::read(&destination).await.unwrap(),
            b"android fallback"
        );

        let second_staging = root.join(".flspeak-second.part");
        tokio::fs::write(&second_staging, b"overwrite attempt")
            .await
            .unwrap();
        assert!(
            finish_staging(
                &second_staging,
                &destination,
                Err(std::io::Error::from(std::io::ErrorKind::PermissionDenied)),
            )
            .await
            .is_err()
        );
        assert_eq!(
            tokio::fs::read(&destination).await.unwrap(),
            b"android fallback"
        );
        tokio::fs::remove_dir_all(root).await.unwrap();
    }

    #[tokio::test]
    async fn s3_download_writes_verified_bytes_and_cleans_up_on_http_error() {
        let root = root().await;
        let ok_socket = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let ok_port = ok_socket.local_addr().unwrap().port();
        tokio::spawn(async move {
            let (mut peer, _) = ok_socket.accept().await.unwrap();
            let mut req = [0u8; 512];
            let _ = peer.read(&mut req).await;
            let body = b"s3 verified payload";
            let resp = format!(
                "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                body.len()
            );
            peer.write_all(resp.as_bytes()).await.unwrap();
            peer.write_all(body).await.unwrap();
        });

        let (events, _) = broadcast::channel(8);
        let dest = root.join("s3-file.bin");
        let info = S3FileDownloadInfo {
            channel_id: 5,
            path: "/s3-file.bin".into(),
            url: format!("http://127.0.0.1:{ok_port}/s3-file.bin"),
        };
        receive_s3(
            info,
            dest.clone(),
            10,
            events.clone(),
            1,
            Arc::new(AtomicU64::new(1)),
            AbortSignal::new(),
        )
        .await
        .unwrap();
        assert_eq!(
            tokio::fs::read(&dest).await.unwrap(),
            b"s3 verified payload"
        );

        let err_socket = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let err_port = err_socket.local_addr().unwrap().port();
        tokio::spawn(async move {
            let (mut peer, _) = err_socket.accept().await.unwrap();
            let mut req = [0u8; 512];
            let _ = peer.read(&mut req).await;
            let resp = "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
            peer.write_all(resp.as_bytes()).await.unwrap();
        });

        let missing_dest = root.join("missing.bin");
        let missing_info = S3FileDownloadInfo {
            channel_id: 5,
            path: "/missing.bin".into(),
            url: format!("http://127.0.0.1:{err_port}/missing.bin"),
        };
        assert!(
            receive_s3(
                missing_info,
                missing_dest.clone(),
                11,
                events.clone(),
                1,
                Arc::new(AtomicU64::new(1)),
                AbortSignal::new(),
            )
            .await
            .is_err()
        );
        assert!(!missing_dest.try_exists().unwrap());

        let abort = AbortSignal::new();
        abort.abort();
        let cancelled_dest = root.join("cancelled.bin");
        let cancelled_info = S3FileDownloadInfo {
            channel_id: 5,
            path: "/cancelled.bin".into(),
            url: format!("http://127.0.0.1:{err_port}/cancelled.bin"),
        };
        assert!(matches!(
            receive_s3(
                cancelled_info,
                cancelled_dest.clone(),
                12,
                events,
                1,
                Arc::new(AtomicU64::new(1)),
                abort,
            )
            .await,
            Err(SessionError::TransferCancelled)
        ));
        assert!(!cancelled_dest.try_exists().unwrap());
        tokio::fs::remove_dir_all(root).await.unwrap();
    }
}
