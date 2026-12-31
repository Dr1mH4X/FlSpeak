//! 媒体与文件传输子模块：传输状态、图标、头像、频道文件与频道图片。

mod avatars;
mod channel_images;
mod files;
mod icons;
mod pacer;
#[cfg(test)]
mod tests;

pub(in crate::actor) use pacer::{ImagePriority, MediaPacer, is_ts_flood_error};
#[cfg(test)]
pub(crate) use pacer::{
    MEDIA_PACER_AIMD_RECOVERY_SUCCESSES, MEDIA_PACER_AIMD_STEP_DOWN, MEDIA_PACER_BASE_INTERVAL,
    MEDIA_PACER_CONNECT_SETTLE, MEDIA_PACER_FLOOD_BASE_PAUSE, MEDIA_PACER_FLOOD_MAX_PAUSE,
    MEDIA_PACER_INTERACTIVE_YIELD, MEDIA_PACER_MAX_INTERVAL,
};

use std::collections::{HashSet, VecDeque};
use std::pin::Pin;
use std::task::{Context, Poll};

use tsclient_rs::FileDownloadInfo;

use super::connect::validate_port;
use super::*;
use crate::TransferDirection;
use files::s3_upload_error;

#[cfg(test)]
use avatars::classify_avatar_error;
#[cfg(test)]
use files::{ProgressReader, S3UploadStream, run_s3_upload, run_tcp_upload};

const TRANSFER_PROGRESS_BYTES: u64 = 256 * 1024;

/// 通过 RAII 守卫跟踪正在进行的普通文件上传/下载任务数量。
pub(super) struct ActiveTransferGuard(Arc<AtomicUsize>);

impl ActiveTransferGuard {
    fn enter(counter: &Arc<AtomicUsize>) -> Self {
        counter.fetch_add(1, Ordering::Relaxed);
        Self(Arc::clone(counter))
    }
}

impl Drop for ActiveTransferGuard {
    fn drop(&mut self) {
        self.0.fetch_sub(1, Ordering::Relaxed);
    }
}

#[cfg(test)]
pub(super) fn enter_active_transfer_for_test(counter: &Arc<AtomicUsize>) -> ActiveTransferGuard {
    ActiveTransferGuard::enter(counter)
}
const TRANSFER_PROGRESS_INTERVAL: Duration = Duration::from_millis(200);
pub(crate) const MAX_CHANNEL_ICON_RETRIES: u8 = 5;
pub(crate) const CHANNEL_ICON_RETRY_STEP: Duration = Duration::from_millis(300);
pub(crate) const MAX_AVATAR_TRANSIENT_RETRIES: u8 = 5;
pub(crate) const AVATAR_TRANSIENT_RETRY_DELAY: Duration = Duration::from_millis(500);
pub(crate) const AVATAR_FAILURE_COOLDOWN: Duration = Duration::from_secs(30);
pub(crate) const MAX_AVATAR_FAILURE_ATTEMPTS: u8 = 3;
const IMAGE_QUEUE_CAPACITY: usize = 256;
const MAX_SERVER_IMAGE_BYTES: usize = 1024 * 1024;
const MAX_CONCURRENT_CHANNEL_IMAGE_DOWNLOADS: usize = 3;
const MAX_PENDING_CHANNEL_IMAGES: usize = 64;
const MAX_CHANNEL_IMAGE_FLOOD_RETRIES: u8 = 3;

/// 跟踪并自动清理单次传输或批量文件操作的取消句柄。
pub(super) struct TransferAbortGuard {
    aborts: Arc<parking_lot::Mutex<HashMap<u64, AbortSignal>>>,
    id: u64,
}

impl TransferAbortGuard {
    fn register(
        aborts: &Arc<parking_lot::Mutex<HashMap<u64, AbortSignal>>>,
        id: u64,
    ) -> (AbortSignal, Self) {
        let signal = AbortSignal::new();
        aborts.lock().insert(id, signal.clone());
        (
            signal,
            Self {
                aborts: Arc::clone(aborts),
                id,
            },
        )
    }
}

impl Drop for TransferAbortGuard {
    fn drop(&mut self) {
        self.aborts.lock().remove(&self.id);
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(super) enum ChannelImageDirState {
    SubdirReady,
    FallbackRoot,
}

type ChannelImageFetchKey = (u64, String, u64, String);
type ChannelImageProgressListeners = Arc<parking_lot::Mutex<Vec<crate::media::ProgressCallback>>>;

struct ChannelImageEntry {
    waiters: Vec<oneshot::Sender<Result<Vec<u8>, SessionError>>>,
    progress: ChannelImageProgressListeners,
}

#[derive(Debug)]
struct PendingChannelImage {
    epoch: u64,
    server_id: String,
    channel_id: u64,
    remote_path: String,
    flood_retries: u8,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum TransferTransport {
    Tcp,
    S3,
}

impl TransferTransport {
    pub(crate) fn for_capabilities(caps: &tsclient_rs::ServerCapabilities) -> Self {
        if caps.supports_s3() {
            Self::S3
        } else {
            Self::Tcp
        }
    }
}

pub(super) enum NegotiatedImage {
    Tcp {
        host: String,
        info: FileDownloadInfo,
    },
    S3 {
        info: tsclient_rs::S3FileDownloadInfo,
    },
}

type ImageNegotiation =
    Pin<Box<dyn std::future::Future<Output = Result<NegotiatedImage, ImageFetchError>>>>;
type ChannelIconKey = (u64, String, u32);
type ChannelIconWaiters = Vec<oneshot::Sender<Result<Vec<u8>, SessionError>>>;
type AvatarFetchKey = (u64, String, String, u64);
type AvatarWaiters = Vec<oneshot::Sender<Result<Option<Vec<u8>>, SessionError>>>;

/// 校验 TS6 S3 预签名 URL 的协议与非空主机。
pub(super) fn validate_s3_presigned_url(url: &str) -> Result<(), SessionError> {
    let parsed = reqwest::Url::parse(url)
        .map_err(|_| SessionError::Transfer("invalid S3 transfer URL".into()))?;
    if !matches!(parsed.scheme(), "http" | "https") {
        return Err(SessionError::Transfer(
            "unsupported S3 transfer URL scheme".into(),
        ));
    }
    let host = parsed
        .host_str()
        .ok_or_else(|| SessionError::Transfer("S3 transfer URL missing host".into()))?;
    if server::normalize_host(host).is_empty() {
        return Err(SessionError::Transfer(
            "S3 transfer URL missing host".into(),
        ));
    }
    Ok(())
}

impl Actor {
    /// 校验并返回当前会话的 TCP 文件传输主机，优先以建连后的 `client.remote_host()` 为准。
    pub(super) fn verified_tcp_transfer_host(
        &self,
        client: &Client,
    ) -> Result<String, SessionError> {
        let target = self
            .transfer_target
            .as_ref()
            .ok_or(SessionError::NotConnected)?;
        let transfer_host = client
            .remote_host()
            .filter(|host| !host.is_empty())
            .unwrap_or_else(|| target.host.clone());
        proto::check_transfer_host(target, &transfer_host)?;
        Ok(transfer_host)
    }
}

/// 带字节上限的内存写入器，用于在流式下载 TS6 S3/TCP 媒体时即时拒绝超限载荷并上报进度。
struct LimitedVecWriter {
    buf: Vec<u8>,
    limit: usize,
    total: Option<u64>,
    on_progress: Option<crate::media::ProgressCallback>,
    throttle: crate::media::ProgressThrottle,
}

impl LimitedVecWriter {
    fn new(limit: usize) -> Self {
        Self::with_progress(limit, None, None)
    }

    fn with_progress(
        limit: usize,
        total: Option<u64>,
        on_progress: Option<crate::media::ProgressCallback>,
    ) -> Self {
        let mut throttle = crate::media::ProgressThrottle::new();
        throttle.emit(&on_progress, 0, total, true);
        Self {
            buf: Vec::new(),
            limit,
            total,
            on_progress,
            throttle,
        }
    }
}

impl tokio::io::AsyncWrite for LimitedVecWriter {
    fn poll_write(
        mut self: Pin<&mut Self>,
        _cx: &mut Context<'_>,
        buf: &[u8],
    ) -> Poll<std::io::Result<usize>> {
        if self.buf.len().saturating_add(buf.len()) > self.limit {
            return Poll::Ready(Err(std::io::Error::new(
                std::io::ErrorKind::InvalidData,
                "image size must be between 1 byte and 1 MiB",
            )));
        }
        self.buf.extend_from_slice(buf);
        let written = self.buf.len() as u64;
        let total = self.total;
        let on_progress = self.on_progress.clone();
        self.throttle.emit(&on_progress, written, total, false);
        Poll::Ready(Ok(buf.len()))
    }

    fn poll_flush(self: Pin<&mut Self>, _cx: &mut Context<'_>) -> Poll<std::io::Result<()>> {
        Poll::Ready(Ok(()))
    }

    fn poll_shutdown(self: Pin<&mut Self>, _cx: &mut Context<'_>) -> Poll<std::io::Result<()>> {
        Poll::Ready(Ok(()))
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum ImageTransientReason {
    QueueFull,
    Interrupted,
    ServerBusy(String),
    Timeout,
}

impl ImageTransientReason {
    pub(crate) fn is_prompt_retryable(&self) -> bool {
        matches!(
            self,
            Self::QueueFull | Self::Interrupted | Self::ServerBusy(_)
        )
    }

    pub(crate) fn into_session_error(self) -> SessionError {
        match self {
            Self::QueueFull => SessionError::Transfer("image request queue is full".into()),
            Self::Interrupted => SessionError::Transfer("image negotiation interrupted".into()),
            Self::ServerBusy(message) => SessionError::Protocol(message),
            Self::Timeout => SessionError::Timeout,
        }
    }
}

#[derive(Debug)]
pub(crate) enum ImageFetchError {
    NotFound(String),
    PermissionDenied(String),
    Transient(ImageTransientReason),
    Permanent(SessionError),
}

impl ImageFetchError {
    pub(super) fn into_session_error(self) -> SessionError {
        match self {
            Self::NotFound(message) | Self::PermissionDenied(message) => {
                SessionError::Protocol(message)
            }
            Self::Transient(reason) => reason.into_session_error(),
            Self::Permanent(err) => err,
        }
    }
}

fn classify_image_protocol_error(err: tsclient_rs::Error) -> ImageFetchError {
    use tsclient_rs::ErrorCode;
    if let tsclient_rs::Error::S3Transfer(ref s3_err) = err {
        return match s3_err.status {
            Some(404) => ImageFetchError::NotFound(err.to_string()),
            Some(401 | 403) => ImageFetchError::PermissionDenied(err.to_string()),
            Some(429 | 500 | 502 | 503 | 504) => {
                ImageFetchError::Transient(ImageTransientReason::ServerBusy(err.to_string()))
            }
            _ => ImageFetchError::Permanent(protocol_error(err)),
        };
    }
    if err.is_server_error_code(ErrorCode::FileNotFound)
        || err.is_server_error_code(ErrorCode::FileInvalidPath)
    {
        ImageFetchError::NotFound(err.to_string())
    } else if err.is_server_error_code(ErrorCode::FileInvalidPermissions)
        || err.is_server_error_code(ErrorCode::PermissionsClientInsufficient)
        || err.is_server_error_code(ErrorCode::Permissions)
    {
        ImageFetchError::PermissionDenied(err.to_string())
    } else if matches!(err, tsclient_rs::Error::CommandTimeout { .. }) {
        ImageFetchError::Transient(ImageTransientReason::Timeout)
    } else if is_ts_flood_error(&err) {
        ImageFetchError::Transient(ImageTransientReason::ServerBusy(err.to_string()))
    } else {
        ImageFetchError::Permanent(protocol_error(err))
    }
}

pub(crate) fn channel_icon_retry_delay(attempt: u8, error: &ImageFetchError) -> Option<Duration> {
    match error {
        ImageFetchError::Transient(reason)
            if attempt < MAX_CHANNEL_ICON_RETRIES && reason.is_prompt_retryable() =>
        {
            Some(CHANNEL_ICON_RETRY_STEP * u32::from(attempt + 1))
        }
        _ => None,
    }
}

#[derive(Debug)]
pub(crate) struct AvatarDiskLoad {
    pub(super) epoch: u64,
    pub(super) server_id: String,
    pub(super) uid: String,
    pub(super) revision: u64,
    pub(super) avatar_hash: Option<String>,
    pub(super) remote_path: String,
    pub(super) bytes: Option<Vec<u8>>,
}

#[derive(Debug)]
pub(crate) struct AvatarFetchOutcome {
    pub(super) epoch: u64,
    pub(super) server_id: String,
    pub(super) uid: String,
    pub(super) revision: u64,
    pub(super) avatar_hash: Option<String>,
    pub(super) remote_path: String,
    pub(super) attempt: u8,
    pub(super) result: Result<Vec<u8>, ImageFetchError>,
}

#[derive(Debug)]
pub(crate) struct AvatarRetry {
    pub(super) epoch: u64,
    pub(super) server_id: String,
    pub(super) uid: String,
    pub(super) revision: u64,
    pub(super) avatar_hash: Option<String>,
    pub(super) remote_path: String,
    pub(super) attempt: u8,
}

#[derive(Debug)]
struct AvatarCooldown {
    attempts: u8,
    retry_not_before: Option<tokio::time::Instant>,
    last_error: SessionError,
}

struct PendingImage {
    remote_path: String,
    priority: ImagePriority,
    reply: oneshot::Sender<Result<Vec<u8>, ImageFetchError>>,
    preempt_retries: u8,
}

struct ActiveImage {
    remote_path: String,
    priority: ImagePriority,
    negotiation: ImageNegotiation,
    reply: oneshot::Sender<Result<Vec<u8>, ImageFetchError>>,
    preempt_retries: u8,
}

fn insert_by_priority(queue: &mut VecDeque<PendingImage>, item: PendingImage) {
    let insert_at = queue
        .iter()
        .position(|existing| existing.priority < item.priority)
        .unwrap_or(queue.len());
    queue.insert(insert_at, item);
}

const ICON_PREEMPT_RETRIES: u8 = 5;

fn clone_image_error(error: &SessionError) -> SessionError {
    match error {
        SessionError::Protocol(msg) => SessionError::Protocol(msg.clone()),
        SessionError::Transfer(msg) => SessionError::Transfer(msg.clone()),
        SessionError::Storage(msg) => SessionError::Storage(msg.clone()),
        SessionError::Stream(msg) => SessionError::Stream(msg.clone()),
        SessionError::Spawn(msg) => SessionError::Spawn(msg.clone()),
        SessionError::Timeout => SessionError::Timeout,
        SessionError::NotConnected => SessionError::NotConnected,
        SessionError::Closed => SessionError::Closed,
        SessionError::ChannelPasswordRequired => SessionError::ChannelPasswordRequired,
        SessionError::PermissionDenied {
            permission,
            permission_id,
        } => SessionError::PermissionDenied {
            permission: permission.clone(),
            permission_id: *permission_id,
        },
        SessionError::MemberUnavailable => SessionError::MemberUnavailable,
        SessionError::CannotKickSelf => SessionError::CannotKickSelf,
        SessionError::GroupUnavailable => SessionError::GroupUnavailable,
        SessionError::NotInChannel => SessionError::NotInChannel,
        SessionError::FileAlreadyExists => SessionError::FileAlreadyExists,
        SessionError::FileNotFound => SessionError::FileNotFound,
        SessionError::FilePermissionDenied => SessionError::FilePermissionDenied,
        SessionError::FileQuotaExceeded => SessionError::FileQuotaExceeded,
        SessionError::FileInvalidPath => SessionError::FileInvalidPath,
        SessionError::OperationUnsupported => SessionError::OperationUnsupported,
        SessionError::TransferCancelled => SessionError::TransferCancelled,
        SessionError::ImageTooLarge { max_bytes } => SessionError::ImageTooLarge {
            max_bytes: *max_bytes,
        },
        SessionError::ImageUnsupportedFormat => SessionError::ImageUnsupportedFormat,
        other => SessionError::Transfer(other.to_string()),
    }
}

/// 服务器/频道图标、频道图片与成员头像的在途协商队列、会话缓存与磁盘调度状态。
pub(super) struct MediaTransferState {
    pending_images: VecDeque<PendingImage>,
    active_image: Option<ActiveImage>,
    icons: crate::media::IconCache,
    active_server_icon_id: Option<u32>,
    fetching_server_icon: Option<(u64, String, u32)>,
    in_flight_channel_icons: HashMap<ChannelIconKey, ChannelIconWaiters>,
    avatar_hashes: HashMap<String, Option<String>>,
    avatar_negative_cache: HashSet<String>,
    avatar_cooldowns: HashMap<String, AvatarCooldown>,
    avatar_revisions: HashMap<String, u64>,
    avatars_fetched_without_hash: HashSet<String>,
    in_flight_avatars: HashMap<AvatarFetchKey, AvatarWaiters>,
    avatar_disk: Arc<crate::media::AvatarDiskQueue>,
    icon_disk: crate::media::IconDiskQueue,
    channel_image_disk: crate::media::ChannelImageDiskQueue,
    channel_passwords: HashMap<u64, String>,
    channel_image_dirs: HashMap<u64, ChannelImageDirState>,
    in_flight_channel_images: HashMap<ChannelImageFetchKey, ChannelImageEntry>,
    pending_channel_images: VecDeque<PendingChannelImage>,
    active_channel_image_downloads: usize,
    pub(in crate::actor) pacer: MediaPacer,
    transfer_aborts: Arc<parking_lot::Mutex<HashMap<u64, AbortSignal>>>,
    tcp_transfer_ids: HashMap<u64, u16>,
}

impl MediaTransferState {
    #[cfg(test)]
    pub(super) fn new(store_path: &std::path::Path, active_server_ids: &[&str]) -> Self {
        Self::new_with_avatar_disk(
            store_path,
            active_server_ids,
            Arc::new(crate::media::AvatarDiskQueue::new()),
        )
    }

    pub(super) fn new_with_avatar_disk(
        store_path: &std::path::Path,
        active_server_ids: &[&str],
        avatar_disk: Arc<crate::media::AvatarDiskQueue>,
    ) -> Self {
        let icons = crate::media::IconCache::load_server_icons_only(store_path, active_server_ids);
        let icon_disk = crate::media::IconDiskQueue::new();
        let channel_image_disk = crate::media::ChannelImageDiskQueue::new();
        let active_ids: Vec<String> = active_server_ids
            .iter()
            .map(|id| (*id).to_owned())
            .collect();
        avatar_disk.prune_orphans(store_path.to_path_buf(), active_ids.clone());
        icon_disk.prune_channel_icon_orphans(store_path.to_path_buf(), active_ids.clone());
        channel_image_disk.prune_orphans(store_path.to_path_buf(), active_ids);
        Self {
            pending_images: VecDeque::new(),
            active_image: None,
            icons,
            active_server_icon_id: None,
            fetching_server_icon: None,
            in_flight_channel_icons: HashMap::new(),
            avatar_hashes: HashMap::new(),
            avatar_negative_cache: HashSet::new(),
            avatar_cooldowns: HashMap::new(),
            avatar_revisions: HashMap::new(),
            avatars_fetched_without_hash: HashSet::new(),
            in_flight_avatars: HashMap::new(),
            avatar_disk,
            icon_disk,
            channel_image_disk,
            channel_passwords: HashMap::new(),
            channel_image_dirs: HashMap::new(),
            in_flight_channel_images: HashMap::new(),
            pending_channel_images: VecDeque::new(),
            active_channel_image_downloads: 0,
            pacer: MediaPacer::new(),
            transfer_aborts: Arc::new(parking_lot::Mutex::new(HashMap::new())),
            tcp_transfer_ids: HashMap::new(),
        }
    }

    pub(super) fn set_transfer_aborts(
        &mut self,
        aborts: Arc<parking_lot::Mutex<HashMap<u64, AbortSignal>>>,
    ) {
        self.transfer_aborts = aborts;
    }

    pub(super) fn record_channel_password(&mut self, channel_id: u64, password: Option<&str>) {
        if channel_id == 0 {
            return;
        }
        if let Some(pw) = password.filter(|p| !p.is_empty()) {
            self.channel_passwords.insert(channel_id, pw.to_string());
        }
    }

    pub(super) fn clear_channel_password(&mut self, channel_id: u64) {
        self.channel_passwords.remove(&channel_id);
    }

    pub(super) fn resolved_channel_password(
        &self,
        channel_id: u64,
        explicit: Option<String>,
    ) -> Option<String> {
        explicit
            .filter(|p| !p.is_empty())
            .or_else(|| self.channel_passwords.get(&channel_id).cloned())
    }

    pub(super) fn register_transfer_abort(
        &mut self,
        id: u64,
        server_transfer_id: Option<u16>,
    ) -> (AbortSignal, TransferAbortGuard) {
        if let Some(sftid) = server_transfer_id {
            self.tcp_transfer_ids.insert(id, sftid);
        }
        TransferAbortGuard::register(&self.transfer_aborts, id)
    }

    pub(super) fn clear_tcp_transfer_id(&mut self, id: u64) {
        self.tcp_transfer_ids.remove(&id);
    }

    pub(super) fn abort_transfer(&mut self, id: u64) -> Option<u16> {
        if let Some(signal) = self.transfer_aborts.lock().get(&id) {
            signal.abort();
        }
        self.tcp_transfer_ids.remove(&id)
    }

    pub(super) fn is_transfer_aborted(&self, id: u64) -> bool {
        self.transfer_aborts
            .lock()
            .get(&id)
            .is_some_and(AbortSignal::is_aborted)
    }

    pub(super) fn reset_on_disconnect(&mut self) {
        self.cancel_active_image();
        for request in self.pending_images.drain(..) {
            let _ = request
                .reply
                .send(Err(ImageFetchError::Permanent(SessionError::NotConnected)));
        }
        self.pending_images.shrink_to_fit();
        for (_, waiters) in self.in_flight_channel_icons.drain() {
            for reply in waiters {
                let _ = reply.send(Err(SessionError::NotConnected));
            }
        }
        self.in_flight_channel_icons.shrink_to_fit();
        for (_, entry) in self.in_flight_channel_images.drain() {
            for reply in entry.waiters {
                let _ = reply.send(Err(SessionError::NotConnected));
            }
        }
        self.in_flight_channel_images.shrink_to_fit();
        self.pending_channel_images.clear();
        self.pending_channel_images.shrink_to_fit();
        self.active_channel_image_downloads = 0;
        self.pacer.reset();
        self.channel_passwords.clear();
        self.channel_passwords.shrink_to_fit();
        self.channel_image_dirs.clear();
        self.channel_image_dirs.shrink_to_fit();
        self.tcp_transfer_ids.clear();
        self.tcp_transfer_ids.shrink_to_fit();
        for (_, signal) in self.transfer_aborts.lock().drain() {
            signal.abort();
        }
        self.reset_avatar_session_state();
        self.active_server_icon_id = None;
        self.fetching_server_icon = None;
    }

    pub(super) fn reset_avatar_session_state(&mut self) {
        for (_, waiters) in self.in_flight_avatars.drain() {
            for reply in waiters {
                let _ = reply.send(Err(SessionError::NotConnected));
            }
        }
        self.in_flight_avatars.shrink_to_fit();
        self.avatar_hashes.clear();
        self.avatar_hashes.shrink_to_fit();
        self.avatar_negative_cache.clear();
        self.avatar_negative_cache.shrink_to_fit();
        self.avatar_cooldowns.clear();
        self.avatar_cooldowns.shrink_to_fit();
        self.avatar_revisions.clear();
        self.avatar_revisions.shrink_to_fit();
        self.avatars_fetched_without_hash.clear();
        self.avatars_fetched_without_hash.shrink_to_fit();
    }

    /// 进入深休眠时仅对空闲已清空容器回收堆容量，严格保留头像版本号、已知哈希与冷却状态。
    pub(super) fn shrink_idle_on_deep_sleep(&mut self) {
        if self.pending_images.is_empty() {
            self.pending_images.shrink_to_fit();
        }
        if self.in_flight_channel_icons.is_empty() {
            self.in_flight_channel_icons.shrink_to_fit();
        }
        if self.in_flight_avatars.is_empty() {
            self.in_flight_avatars.shrink_to_fit();
        }
        if self.avatar_hashes.is_empty() {
            self.avatar_hashes.shrink_to_fit();
        }
        if self.avatar_negative_cache.is_empty() {
            self.avatar_negative_cache.shrink_to_fit();
        }
        if self.avatar_cooldowns.is_empty() {
            self.avatar_cooldowns.shrink_to_fit();
        }
        if self.avatar_revisions.is_empty() {
            self.avatar_revisions.shrink_to_fit();
        }
        if self.avatars_fetched_without_hash.is_empty() {
            self.avatars_fetched_without_hash.shrink_to_fit();
        }
        if self.in_flight_channel_images.is_empty() {
            self.in_flight_channel_images.shrink_to_fit();
        }
        if self.pending_channel_images.is_empty() {
            self.pending_channel_images.shrink_to_fit();
        }
        if self.channel_passwords.is_empty() {
            self.channel_passwords.shrink_to_fit();
        }
        if self.channel_image_dirs.is_empty() {
            self.channel_image_dirs.shrink_to_fit();
        }
        if self.tcp_transfer_ids.is_empty() {
            self.tcp_transfer_ids.shrink_to_fit();
        }
    }

    pub(super) fn can_start_next_image(&self, now: tokio::time::Instant) -> bool {
        self.active_image.is_none()
            && !self.pending_images.is_empty()
            && self.pacer.can_dispatch(now)
    }

    pub(super) fn next_pacer_deadline(
        &self,
        now: tokio::time::Instant,
    ) -> Option<tokio::time::Instant> {
        let has_waiting_server_image =
            self.active_image.is_none() && !self.pending_images.is_empty();
        let has_waiting_channel_image = self.active_channel_image_downloads
            < MAX_CONCURRENT_CHANNEL_IMAGE_DOWNLOADS
            && !self.pending_channel_images.is_empty();
        if has_waiting_server_image || has_waiting_channel_image {
            self.pacer.next_ready_at(now)
        } else {
            None
        }
    }

    pub(super) async fn poll_active_image(&mut self) -> Result<NegotiatedImage, ImageFetchError> {
        match &mut self.active_image {
            Some(active) => active.negotiation.as_mut().await,
            None => std::future::pending().await,
        }
    }

    pub(super) fn take_active_image_reply(
        &mut self,
    ) -> oneshot::Sender<Result<Vec<u8>, ImageFetchError>> {
        self.active_image
            .take()
            .expect("polled image request")
            .reply
    }

    fn pop_next_image(&mut self) -> Option<PendingImage> {
        self.pending_images.pop_front()
    }

    fn set_active_image(&mut self, active: ActiveImage) {
        self.active_image = Some(active);
    }

    pub(super) fn enqueue_image(
        &mut self,
        remote_path: &str,
        reply: oneshot::Sender<Result<Vec<u8>, ImageFetchError>>,
        preempt_retries: u8,
    ) {
        self.enqueue_image_with_priority(
            remote_path,
            ImagePriority::Normal,
            reply,
            preempt_retries,
        );
    }

    pub(super) fn enqueue_image_with_priority(
        &mut self,
        remote_path: &str,
        priority: ImagePriority,
        reply: oneshot::Sender<Result<Vec<u8>, ImageFetchError>>,
        preempt_retries: u8,
    ) {
        if self.pending_images.len() >= IMAGE_QUEUE_CAPACITY {
            let _ = reply.send(Err(ImageFetchError::Transient(
                ImageTransientReason::QueueFull,
            )));
            return;
        }
        insert_by_priority(
            &mut self.pending_images,
            PendingImage {
                remote_path: remote_path.to_owned(),
                priority,
                reply,
                preempt_retries,
            },
        );
    }

    pub(super) fn interrupt_active_image(&mut self) {
        if let Some(active) = self.active_image.take() {
            if active.preempt_retries > 0 {
                insert_by_priority(
                    &mut self.pending_images,
                    PendingImage {
                        remote_path: active.remote_path,
                        priority: active.priority,
                        reply: active.reply,
                        preempt_retries: active.preempt_retries - 1,
                    },
                );
            } else {
                let _ = active.reply.send(Err(ImageFetchError::Transient(
                    ImageTransientReason::Interrupted,
                )));
            }
        }
    }

    pub(super) fn cancel_active_image(&mut self) {
        if let Some(active) = self.active_image.take() {
            let _ = active
                .reply
                .send(Err(ImageFetchError::Permanent(SessionError::NotConnected)));
        }
    }

    pub(super) fn list_server_icons(&self) -> Vec<crate::ServerIconView> {
        self.icons.list_server_icons()
    }

    pub(super) fn list_server_icon_arcs(&self) -> Vec<(String, Arc<[u8]>)> {
        self.icons.list_server_icon_arcs()
    }

    pub(super) fn load_self_avatar_snapshot(
        &self,
        store_path: PathBuf,
        identity_id: String,
        callback: impl FnOnce(Option<Vec<u8>>) + Send + 'static,
    ) {
        self.avatar_disk
            .load_self_snapshot(store_path, identity_id, callback);
    }

    pub(in crate::actor) fn clear_self_avatar_snapshot(
        &self,
        store_path: PathBuf,
        identity_id: String,
    ) {
        self.avatar_disk
            .clear_self_snapshot(store_path, identity_id);
    }

    #[cfg(test)]
    pub(in crate::actor) async fn flush_avatar_disk(&self) {
        self.avatar_disk.flush().await;
    }

    /// 清理可重建的媒体缓存（头像、频道图标、频道图片与第三方图片）及负缓存/冷却表，
    /// 不触碰 `server-icons/`、`identities/`、`identity-avatars/`、日志或聊天历史。
    pub(super) async fn clear_media_cache(
        &mut self,
        store_path: &std::path::Path,
    ) -> Result<(), String> {
        self.avatar_negative_cache.clear();
        self.avatar_cooldowns.clear();
        self.avatars_fetched_without_hash.clear();
        let avatars_rx = self.avatar_disk.clear_all(store_path.to_path_buf());
        let icons_rx = self.icon_disk.clear_channel_icons(store_path.to_path_buf());
        let channel_images_rx = self.channel_image_disk.clear_all(store_path.to_path_buf());
        let (avatars, icons, channel_images, remote_images) = tokio::join!(
            avatars_rx,
            icons_rx,
            channel_images_rx,
            crate::media::clear_remote_image_cache(store_path),
        );
        let mut errors = Vec::new();
        for (label, res) in [
            ("avatars", avatars),
            ("channel-icons", icons),
            ("channel-images", channel_images),
        ] {
            match res {
                Ok(Ok(())) => {}
                Ok(Err(err)) => errors.push(err),
                Err(_) => errors.push(format!("{label} disk worker dropped clear request")),
            }
        }
        if let Err(err) = remote_images {
            errors.push(err);
        }
        if errors.is_empty() {
            Ok(())
        } else {
            Err(errors.join("; "))
        }
    }

    pub(super) fn remove_server(&mut self, store_path: &std::path::Path, server_id: &str) -> bool {
        self.avatar_disk
            .remove_server(store_path.to_path_buf(), server_id.to_owned());
        self.channel_image_disk
            .remove_server(store_path.to_path_buf(), server_id.to_owned());
        let (removed, index) = self.icons.clear_server_icon_in_memory(server_id);
        self.icon_disk.remove_server(
            store_path.to_path_buf(),
            server_id.to_owned(),
            removed,
            index,
        );
        removed
    }

    pub(super) fn move_server(
        &mut self,
        store_path: &std::path::Path,
        old_id: &str,
        new_id: &str,
    ) -> Option<Vec<u8>> {
        self.avatar_disk.move_server(
            store_path.to_path_buf(),
            old_id.to_owned(),
            new_id.to_owned(),
        );
        self.channel_image_disk.move_server(
            store_path.to_path_buf(),
            old_id.to_owned(),
            new_id.to_owned(),
        );
        let moved = self.icons.move_server_in_memory(old_id, new_id);
        let (moved_bytes, index) = match moved {
            Some((bytes, index)) => (Some(bytes), Some(index)),
            None => (None, None),
        };
        self.icon_disk.move_server(
            store_path.to_path_buf(),
            old_id.to_owned(),
            new_id.to_owned(),
            moved_bytes.clone(),
            index,
        );
        moved_bytes
    }

    pub(super) fn record_avatar_hash(
        &mut self,
        uid: &str,
        next: Option<String>,
        emit_on_initial_some: bool,
    ) -> bool {
        if uid.is_empty() {
            return false;
        }
        let next = next.filter(|value| !value.is_empty());
        let had_negative = self.avatar_negative_cache.contains(uid);
        let fetched_without_hash = self.avatars_fetched_without_hash.remove(uid);
        let changed = match self.avatar_hashes.get(uid) {
            Some(existing) if existing == &next => return false,
            Some(_) => true,
            None => {
                (fetched_without_hash && !had_negative)
                    || ((had_negative || emit_on_initial_some) && next.is_some())
            }
        };
        self.avatar_hashes.insert(uid.to_owned(), next);
        if changed {
            self.bump_avatar_revision(uid);
            self.avatar_negative_cache.remove(uid);
            self.avatar_cooldowns.remove(uid);
        }
        changed
    }

    pub(super) fn avatar_hash(&self, uid: &str) -> Option<&Option<String>> {
        self.avatar_hashes.get(uid)
    }

    pub(super) fn avatar_revision(&self, uid: &str) -> u64 {
        self.avatar_revisions.get(uid).copied().unwrap_or(0)
    }

    pub(super) fn bump_avatar_revision(&mut self, uid: &str) -> u64 {
        let next = self.avatar_revision(uid) + 1;
        self.avatar_revisions.insert(uid.to_owned(), next);
        next
    }

    pub(super) fn clear_avatar_failure_state(&mut self, uid: &str) {
        self.avatar_negative_cache.remove(uid);
        self.avatar_cooldowns.remove(uid);
    }

    pub(super) fn mark_avatar_not_found(&mut self, uid: String) {
        self.avatar_cooldowns.remove(&uid);
        self.avatar_negative_cache.insert(uid);
    }

    pub(super) fn record_avatar_failure_cooldown(
        &mut self,
        uid: &str,
        error: &SessionError,
        now: tokio::time::Instant,
    ) {
        let attempts = self
            .avatar_cooldowns
            .get(uid)
            .map_or(0, |existing| existing.attempts)
            .saturating_add(1);
        let retry_not_before =
            (attempts < MAX_AVATAR_FAILURE_ATTEMPTS).then_some(now + AVATAR_FAILURE_COOLDOWN);
        if retry_not_before.is_none() {
            tracing::debug!(
                target: "session",
                attempts,
                error = %error,
                "avatar fetch locked into a session-long cooldown after repeated failures"
            );
        }
        self.avatar_cooldowns.insert(
            uid.to_owned(),
            AvatarCooldown {
                attempts,
                retry_not_before,
                last_error: clone_image_error(error),
            },
        );
    }

    pub(super) fn active_avatar_cooldown_error(
        &self,
        uid: &str,
        now: tokio::time::Instant,
    ) -> Option<SessionError> {
        let cooldown = self.avatar_cooldowns.get(uid)?;
        cooldown
            .retry_not_before
            .is_none_or(|deadline| now < deadline)
            .then(|| clone_image_error(&cooldown.last_error))
    }

    fn register_channel_icon_waiter(
        &mut self,
        key: ChannelIconKey,
        reply: oneshot::Sender<Result<Vec<u8>, SessionError>>,
    ) -> bool {
        if let Some(waiters) = self.in_flight_channel_icons.get_mut(&key) {
            waiters.push(reply);
            return false;
        }
        self.in_flight_channel_icons.insert(key, vec![reply]);
        true
    }

    fn has_in_flight_channel_icon(&self, key: &ChannelIconKey) -> bool {
        self.in_flight_channel_icons.contains_key(key)
    }

    fn take_channel_icon_waiters(&mut self, key: &ChannelIconKey) -> Option<ChannelIconWaiters> {
        self.in_flight_channel_icons.remove(key)
    }

    fn fail_channel_icon_waiters(&mut self, key: &ChannelIconKey) {
        if let Some(waiters) = self.in_flight_channel_icons.remove(key) {
            for reply in waiters {
                let _ = reply.send(Err(SessionError::NotConnected));
            }
        }
    }

    fn register_avatar_waiter(
        &mut self,
        key: AvatarFetchKey,
        reply: oneshot::Sender<Result<Option<Vec<u8>>, SessionError>>,
    ) -> bool {
        if let Some(waiters) = self.in_flight_avatars.get_mut(&key) {
            waiters.push(reply);
            return false;
        }
        self.in_flight_avatars.insert(key, vec![reply]);
        true
    }

    fn has_in_flight_avatar(&self, key: &AvatarFetchKey) -> bool {
        self.in_flight_avatars.contains_key(key)
    }

    fn take_in_flight_avatar(&mut self, key: &AvatarFetchKey) -> Option<AvatarWaiters> {
        self.in_flight_avatars.remove(key)
    }

    fn fail_avatar_waiters(&mut self, key: &AvatarFetchKey) {
        if let Some(waiters) = self.in_flight_avatars.remove(key) {
            for reply in waiters {
                let _ = reply.send(Err(SessionError::NotConnected));
            }
        }
    }
}

/// 频道文件管理命令失败统一落盘：返回 `Err` 前必记 WARN，前端无法记录。
fn warn_file_op(op: &'static str, channel_id: u64, error: &SessionError) {
    tracing::warn!(target: "session", op, channel_id, error = %error, "channel file operation failed");
}

async fn wait_for_epoch_change(mut disconnect_rx: watch::Receiver<u64>, epoch: u64) {
    if *disconnect_rx.borrow_and_update() != epoch {
        return;
    }
    while disconnect_rx.changed().await.is_ok() {
        if *disconnect_rx.borrow_and_update() != epoch {
            return;
        }
    }
}
