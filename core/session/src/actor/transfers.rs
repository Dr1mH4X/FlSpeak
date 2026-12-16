use std::collections::{HashSet, VecDeque};

use super::*;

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
const IMAGE_QUEUE_CAPACITY: usize = 32;
const MAX_SERVER_IMAGE_BYTES: usize = 1024 * 1024;
const MAX_CONCURRENT_CHANNEL_IMAGE_DOWNLOADS: usize = 3;
const MAX_PENDING_CHANNEL_IMAGES: usize = 64;

/// 跟踪并自动清理单次传输或批量文件操作的取消句柄。
pub(super) struct TransferAbortGuard {
    aborts: Arc<std::sync::Mutex<HashMap<u64, AbortSignal>>>,
    id: u64,
}

impl TransferAbortGuard {
    fn register(
        aborts: &Arc<std::sync::Mutex<HashMap<u64, AbortSignal>>>,
        id: u64,
    ) -> (AbortSignal, Self) {
        let signal = AbortSignal::new();
        if let Ok(mut guard) = aborts.lock() {
            guard.insert(id, signal.clone());
        }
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
        if let Ok(mut guard) = self.aborts.lock() {
            guard.remove(&self.id);
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(super) enum ChannelImageDirState {
    SubdirReady,
    FallbackRoot,
}

type ChannelImageFetchKey = (u64, String, u64, String);
type ChannelImageWaiters = Vec<oneshot::Sender<Result<Vec<u8>, SessionError>>>;

#[derive(Debug)]
struct PendingChannelImage {
    epoch: u64,
    server_id: String,
    channel_id: u64,
    remote_path: String,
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

/// 校验 TS6 S3 预签名 URL 的协议与主机边界，拦截指向官方基础设施的重定向。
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
    if let Some(matched) = proto::forbidden_host(host) {
        return Err(ConnectError::Blocked {
            host: host.to_string(),
            matched: matched.to_string(),
        }
        .into());
    }
    Ok(())
}

/// 带字节上限的内存写入器，用于在流式下载 TS6 S3 头像/图标时即时拒绝超限载荷。
struct LimitedVecWriter {
    buf: Vec<u8>,
    limit: usize,
}

impl LimitedVecWriter {
    fn new(limit: usize) -> Self {
        Self {
            buf: Vec::new(),
            limit,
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
    } else if matches!(err, tsclient_rs::Error::ServerError { ref id, .. } if id == "524") {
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
    reply: oneshot::Sender<Result<Vec<u8>, ImageFetchError>>,
    preempt_retries: u8,
}

struct ActiveImage {
    remote_path: String,
    negotiation: ImageNegotiation,
    reply: oneshot::Sender<Result<Vec<u8>, ImageFetchError>>,
    preempt_retries: u8,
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
    avatar_disk: crate::media::AvatarDiskQueue,
    icon_disk: crate::media::IconDiskQueue,
    channel_image_disk: crate::media::ChannelImageDiskQueue,
    channel_passwords: HashMap<u64, String>,
    channel_image_dirs: HashMap<u64, ChannelImageDirState>,
    in_flight_channel_images: HashMap<ChannelImageFetchKey, ChannelImageWaiters>,
    pending_channel_images: VecDeque<PendingChannelImage>,
    active_channel_image_downloads: usize,
    transfer_aborts: Arc<std::sync::Mutex<HashMap<u64, AbortSignal>>>,
    tcp_transfer_ids: HashMap<u64, i32>,
}

impl MediaTransferState {
    pub(super) fn new(store_path: &std::path::Path, active_server_ids: &[&str]) -> Self {
        let icons = crate::media::IconCache::load_server_icons_only(store_path, active_server_ids);
        let avatar_disk = crate::media::AvatarDiskQueue::new();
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
            transfer_aborts: Arc::new(std::sync::Mutex::new(HashMap::new())),
            tcp_transfer_ids: HashMap::new(),
        }
    }

    pub(super) fn set_transfer_aborts(
        &mut self,
        aborts: Arc<std::sync::Mutex<HashMap<u64, AbortSignal>>>,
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
        server_transfer_id: Option<i32>,
    ) -> (AbortSignal, TransferAbortGuard) {
        if let Some(sftid) = server_transfer_id {
            self.tcp_transfer_ids.insert(id, sftid);
        }
        TransferAbortGuard::register(&self.transfer_aborts, id)
    }

    pub(super) fn clear_tcp_transfer_id(&mut self, id: u64) {
        self.tcp_transfer_ids.remove(&id);
    }

    pub(super) fn abort_transfer(&mut self, id: u64) -> Option<i32> {
        if let Ok(guard) = self.transfer_aborts.lock()
            && let Some(signal) = guard.get(&id)
        {
            signal.abort();
        }
        self.tcp_transfer_ids.remove(&id)
    }

    pub(super) fn is_transfer_aborted(&self, id: u64) -> bool {
        self.transfer_aborts
            .lock()
            .ok()
            .and_then(|guard| guard.get(&id).map(AbortSignal::is_aborted))
            .unwrap_or(false)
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
        for (_, waiters) in self.in_flight_channel_images.drain() {
            for reply in waiters {
                let _ = reply.send(Err(SessionError::NotConnected));
            }
        }
        self.in_flight_channel_images.shrink_to_fit();
        self.pending_channel_images.clear();
        self.pending_channel_images.shrink_to_fit();
        self.active_channel_image_downloads = 0;
        self.channel_passwords.clear();
        self.channel_passwords.shrink_to_fit();
        self.channel_image_dirs.clear();
        self.channel_image_dirs.shrink_to_fit();
        self.tcp_transfer_ids.clear();
        self.tcp_transfer_ids.shrink_to_fit();
        if let Ok(mut guard) = self.transfer_aborts.lock() {
            for (_, signal) in guard.drain() {
                signal.abort();
            }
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
    }

    pub(super) fn can_start_next_image(&self) -> bool {
        self.active_image.is_none() && !self.pending_images.is_empty()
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
        if self.pending_images.len() >= IMAGE_QUEUE_CAPACITY {
            let _ = reply.send(Err(ImageFetchError::Transient(
                ImageTransientReason::QueueFull,
            )));
            return;
        }
        self.pending_images.push_back(PendingImage {
            remote_path: remote_path.to_owned(),
            reply,
            preempt_retries,
        });
    }

    pub(super) fn interrupt_active_image(&mut self) {
        if let Some(active) = self.active_image.take() {
            if active.preempt_retries > 0 {
                self.pending_images.push_back(PendingImage {
                    remote_path: active.remote_path,
                    reply: active.reply,
                    preempt_retries: active.preempt_retries - 1,
                });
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

    pub(super) fn load_self_avatar_snapshot(
        &self,
        store_path: PathBuf,
        callback: impl FnOnce(Option<Vec<u8>>) + Send + 'static,
    ) {
        self.avatar_disk.load_self_snapshot(store_path, callback);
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

impl Actor {
    pub(super) fn fetch_remote_icon(
        &mut self,
        icon_id: u32,
        reply: oneshot::Sender<Result<Vec<u8>, SessionError>>,
    ) {
        if icon_id == 0 {
            let _ = reply.send(Err(SessionError::Transfer(
                "icon id must be nonzero".into(),
            )));
            return;
        }
        let (tx, rx) = oneshot::channel();
        self.media.enqueue_image(
            &tsclient_rs::icon_file_name(icon_id),
            tx,
            ICON_PREEMPT_RETRIES,
        );
        tokio::task::spawn_local(async move {
            let result = match rx.await {
                Ok(outcome) => outcome.map_err(ImageFetchError::into_session_error),
                Err(_) => Err(SessionError::NotConnected),
            };
            let _ = reply.send(result);
        });
    }

    pub(super) fn fetch_channel_icon(
        &mut self,
        icon_id: u32,
        reply: oneshot::Sender<Result<Vec<u8>, SessionError>>,
    ) {
        if icon_id == 0 {
            let _ = reply.send(Err(SessionError::Transfer(
                "icon id must be nonzero".into(),
            )));
            return;
        }
        let Some(server_id) = self.active_server_id.clone() else {
            let _ = reply.send(Err(SessionError::NotConnected));
            return;
        };
        let epoch = self.connection_epoch;
        let key = (epoch, server_id.clone(), icon_id);
        if !self.media.register_channel_icon_waiter(key, reply) {
            return;
        }
        let signals = self.signals.clone();
        let store_path = self.store_path.clone();
        let disk_server_id = server_id.clone();
        self.media
            .icon_disk
            .load_channel_icon(store_path, disk_server_id, icon_id, move |bytes| {
                let _ = signals.send(SessionSignal::ChannelIconDiskLoaded {
                    epoch,
                    server_id,
                    icon_id,
                    bytes,
                });
            });
    }

    pub(super) fn handle_channel_icon_disk_loaded(
        &mut self,
        epoch: u64,
        server_id: String,
        icon_id: u32,
        bytes: Option<Vec<u8>>,
    ) {
        let key = (epoch, server_id.clone(), icon_id);
        if !self.media.has_in_flight_channel_icon(&key) {
            return;
        }
        if epoch != self.connection_epoch
            || self.active_server_id.as_deref() != Some(server_id.as_str())
        {
            self.media.fail_channel_icon_waiters(&key);
            return;
        }
        if let Some(bytes) = bytes {
            if let Some(waiters) = self.media.take_channel_icon_waiters(&key) {
                for reply in waiters {
                    let _ = reply.send(Ok(bytes.clone()));
                }
            }
            return;
        }
        self.dispatch_channel_icon_attempt(epoch, server_id, icon_id, 0);
    }

    pub(super) fn dispatch_channel_icon_attempt(
        &mut self,
        epoch: u64,
        server_id: String,
        icon_id: u32,
        attempt: u8,
    ) {
        let (tx, rx) = oneshot::channel();
        self.media.enqueue_image(
            &tsclient_rs::icon_file_name(icon_id),
            tx,
            ICON_PREEMPT_RETRIES,
        );
        let signals = self.signals.clone();
        tokio::task::spawn_local(async move {
            let result = match rx.await {
                Ok(result) => result,
                Err(_) => Err(ImageFetchError::Permanent(SessionError::NotConnected)),
            };
            let _ = signals.send(SessionSignal::ChannelIconFetched {
                epoch,
                server_id,
                icon_id,
                attempt,
                result,
            });
        });
    }

    pub(super) fn handle_channel_icon_fetched(
        &mut self,
        epoch: u64,
        server_id: String,
        icon_id: u32,
        attempt: u8,
        result: Result<Vec<u8>, ImageFetchError>,
    ) {
        let key = (epoch, server_id.clone(), icon_id);
        if !self.media.has_in_flight_channel_icon(&key) {
            return;
        }
        if epoch != self.connection_epoch
            || self.active_server_id.as_deref() != Some(server_id.as_str())
        {
            self.media.fail_channel_icon_waiters(&key);
            return;
        }
        if let Err(ref err) = result
            && let Some(delay) = channel_icon_retry_delay(attempt, err)
        {
            let signals = self.signals.clone();
            tokio::task::spawn_local(async move {
                tokio::time::sleep(delay).await;
                let _ = signals.send(SessionSignal::RetryChannelIcon {
                    epoch,
                    server_id,
                    icon_id,
                    attempt: attempt + 1,
                });
            });
            return;
        }
        let Some(waiters) = self.media.take_channel_icon_waiters(&key) else {
            return;
        };
        match result {
            Ok(bytes) => {
                self.media.icon_disk.save_channel_icon(
                    self.store_path.clone(),
                    server_id,
                    icon_id,
                    bytes.clone(),
                );
                for reply in waiters {
                    let _ = reply.send(Ok(bytes.clone()));
                }
            }
            Err(error) => {
                let error = error.into_session_error();
                if !matches!(error, SessionError::NotConnected) {
                    self.emit(SessionEvent::Log {
                        level: "warn".into(),
                        message: format!("failed to fetch channel icon {icon_id}: {error}"),
                    });
                }
                for reply in waiters {
                    let _ = reply.send(Err(clone_image_error(&error)));
                }
            }
        }
    }

    pub(super) fn handle_retry_channel_icon(
        &mut self,
        epoch: u64,
        server_id: String,
        icon_id: u32,
        attempt: u8,
    ) {
        let key = (epoch, server_id.clone(), icon_id);
        if !self.media.has_in_flight_channel_icon(&key) {
            return;
        }
        if epoch != self.connection_epoch
            || self.active_server_id.as_deref() != Some(server_id.as_str())
        {
            self.media.fail_channel_icon_waiters(&key);
            return;
        }
        self.dispatch_channel_icon_attempt(epoch, server_id, icon_id, attempt);
    }

    pub(super) fn sync_server_icon(&mut self, server_id: String, icon_id: Option<u32>) {
        let Some(icon_id) = icon_id else {
            return;
        };
        self.media.active_server_icon_id = Some(icon_id);
        if icon_id == 0 {
            self.media.fetching_server_icon = None;
            let (removed, index) = self.media.icons.clear_server_icon_in_memory(&server_id);
            self.media.icon_disk.clear_server_icon(
                self.store_path.clone(),
                server_id.clone(),
                removed,
                index,
            );
            if removed {
                self.emit(SessionEvent::ServerIconUpdated {
                    server_id,
                    bytes: None,
                });
            }
            return;
        }
        if self.media.icons.has_server_icon(&server_id, icon_id) {
            return;
        }
        if self
            .media
            .fetching_server_icon
            .as_ref()
            .is_some_and(|(epoch, id, icon)| {
                *epoch == self.connection_epoch && id == &server_id && *icon == icon_id
            })
        {
            return;
        }
        let epoch = self.connection_epoch;
        self.media.fetching_server_icon = Some((epoch, server_id.clone(), icon_id));
        let (reply, rx) = oneshot::channel();
        self.fetch_remote_icon(icon_id, reply);
        let signals = self.signals.clone();
        tokio::task::spawn_local(async move {
            let result = match rx.await {
                Ok(result) => result,
                Err(_) => Err(SessionError::NotConnected),
            };
            let _ = signals.send(SessionSignal::ServerIconFetched {
                epoch,
                server_id,
                icon_id,
                result,
            });
        });
    }

    pub(super) fn handle_server_icon_fetched(
        &mut self,
        epoch: u64,
        server_id: String,
        icon_id: u32,
        result: Result<Vec<u8>, SessionError>,
    ) {
        if epoch != self.connection_epoch
            || self.active_server_id.as_deref() != Some(server_id.as_str())
            || self.media.active_server_icon_id != Some(icon_id)
        {
            return;
        }
        self.media.fetching_server_icon = None;
        match result {
            Ok(bytes) => {
                match self.media.icons.upsert_server_icon_in_memory(
                    &server_id,
                    icon_id,
                    bytes.clone(),
                ) {
                    Ok(index) => {
                        self.media.icon_disk.save_server_icon(
                            self.store_path.clone(),
                            server_id.clone(),
                            bytes.clone(),
                            index,
                        );
                    }
                    Err(error) => {
                        self.emit(SessionEvent::Log {
                            level: "warn".into(),
                            message: format!("failed to save the server icon cache: {error}"),
                        });
                    }
                }
                self.emit(SessionEvent::ServerIconUpdated {
                    server_id,
                    bytes: Some(bytes),
                });
            }
            Err(error) => {
                if !matches!(error, SessionError::NotConnected) {
                    self.emit(SessionEvent::Log {
                        level: "warn".into(),
                        message: format!("failed to fetch server icon {icon_id}: {error}"),
                    });
                }
            }
        }
    }

    pub(super) fn sync_avatar_hashes_from_clients(&mut self, clients: &[ClientInfo]) {
        let mut by_uid: HashMap<&str, Option<String>> = HashMap::new();
        for client in clients {
            let Some(uid) = client.uid.as_deref().filter(|uid| !uid.is_empty()) else {
                continue;
            };
            let next = client.avatar_hash.as_ref().filter(|s| !s.is_empty());
            by_uid
                .entry(uid)
                .and_modify(|current| {
                    if current.is_none()
                        && let Some(hash) = next
                    {
                        *current = Some(hash.clone());
                    }
                })
                .or_insert_with(|| next.cloned());
        }
        for (uid, hash) in by_uid {
            self.record_avatar_hash(uid, hash, false);
        }
    }

    pub(super) fn sync_avatar_hash_from_join(&mut self, uid: &str, avatar_hash: Option<String>) {
        tracing::debug!(
            target: "session",
            uid,
            avatar_hash = ?avatar_hash,
            "client joined with avatar flag"
        );
        self.record_avatar_hash(uid, avatar_hash, true);
    }

    pub(super) fn sync_avatar_hash_from_update(&mut self, uid: &str, avatar_hash: Option<String>) {
        self.record_avatar_hash(uid, avatar_hash, true);
    }

    pub(super) fn record_avatar_hash(
        &mut self,
        uid: &str,
        next: Option<String>,
        emit_on_initial_some: bool,
    ) {
        if self
            .media
            .record_avatar_hash(uid, next, emit_on_initial_some)
        {
            if let Some(server_id) = self.active_server_id.clone() {
                self.media.avatar_disk.remove_uid(
                    self.store_path.clone(),
                    server_id,
                    uid.to_owned(),
                );
            }
            self.emit_ui_avatar_updated(uid.to_owned());
        }
    }

    pub(super) fn fetch_avatar(
        &mut self,
        uid: String,
        reply: oneshot::Sender<Result<Option<Vec<u8>>, SessionError>>,
    ) {
        let Some(server_id) = self.active_server_id.clone() else {
            let _ = reply.send(Err(SessionError::NotConnected));
            return;
        };
        let avatar_hash = match self.media.avatar_hash(&uid) {
            Some(None) => {
                let _ = reply.send(Ok(None));
                return;
            }
            Some(Some(hash)) => Some(hash.clone()),
            None => None,
        };
        if self.media.avatar_negative_cache.contains(&uid) {
            let _ = reply.send(Ok(None));
            return;
        }
        if let Some(err) = self
            .media
            .active_avatar_cooldown_error(&uid, tokio::time::Instant::now())
        {
            let _ = reply.send(Err(err));
            return;
        }
        let remote_path = match tsclient_rs::avatar_file_name(&uid) {
            Ok(path) => path,
            Err(err) => {
                let _ = reply.send(Err(SessionError::Transfer(err.to_string())));
                return;
            }
        };
        if avatar_hash.is_none() {
            self.media.avatars_fetched_without_hash.insert(uid.clone());
        }
        let epoch = self.connection_epoch;
        let revision = self.media.avatar_revision(&uid);
        let key = (epoch, server_id.clone(), uid.clone(), revision);
        if !self.media.register_avatar_waiter(key, reply) {
            return;
        }
        let signals = self.signals.clone();
        self.media.avatar_disk.load_hit(
            self.store_path.clone(),
            server_id.clone(),
            uid.clone(),
            avatar_hash.clone(),
            move |bytes| {
                let _ = signals.send(SessionSignal::AvatarDiskLoaded(AvatarDiskLoad {
                    epoch,
                    server_id,
                    uid,
                    revision,
                    avatar_hash,
                    remote_path,
                    bytes,
                }));
            },
        );
    }

    pub(super) fn handle_avatar_disk_loaded(&mut self, load: AvatarDiskLoad) {
        let AvatarDiskLoad {
            epoch,
            server_id,
            uid,
            revision,
            avatar_hash,
            remote_path,
            bytes,
        } = load;
        let key = (epoch, server_id.clone(), uid.clone(), revision);
        if epoch != self.connection_epoch
            || self.active_server_id.as_deref() != Some(server_id.as_str())
        {
            self.media.fail_avatar_waiters(&key);
            return;
        }
        if self.media.avatar_revision(&uid) != revision {
            if let Some(waiters) = self.media.take_in_flight_avatar(&key) {
                for reply in waiters {
                    self.fetch_avatar(uid.clone(), reply);
                }
            }
            return;
        }
        if let Some(bytes) = bytes {
            self.media.avatar_cooldowns.remove(&uid);
            if self.self_uid_from_snapshot().as_deref() == Some(uid.as_str()) {
                self.media
                    .avatar_disk
                    .save_self_snapshot(self.store_path.clone(), bytes.clone());
            }
            if let Some(waiters) = self.media.take_in_flight_avatar(&key) {
                for reply in waiters {
                    let _ = reply.send(Ok(Some(bytes.clone())));
                }
            }
            return;
        }
        if !self.media.has_in_flight_avatar(&key) {
            return;
        }
        self.dispatch_avatar_remote_attempt(
            epoch,
            server_id,
            uid,
            revision,
            avatar_hash,
            remote_path,
            0,
        );
    }

    #[allow(clippy::too_many_arguments)]
    pub(super) fn dispatch_avatar_remote_attempt(
        &mut self,
        epoch: u64,
        server_id: String,
        uid: String,
        revision: u64,
        avatar_hash: Option<String>,
        remote_path: String,
        attempt: u8,
    ) {
        let (tx, rx) = oneshot::channel();
        self.media.enqueue_image(&remote_path, tx, 0);
        let signals = self.signals.clone();
        tokio::task::spawn_local(async move {
            let result = match rx.await {
                Ok(result) => result,
                Err(_) => Err(ImageFetchError::Permanent(SessionError::NotConnected)),
            };
            let _ = signals.send(SessionSignal::AvatarFetched(AvatarFetchOutcome {
                epoch,
                server_id,
                uid,
                revision,
                avatar_hash,
                remote_path,
                attempt,
                result,
            }));
        });
    }

    pub(super) fn handle_avatar_fetched(&mut self, outcome: AvatarFetchOutcome) {
        let AvatarFetchOutcome {
            epoch,
            server_id,
            uid,
            revision,
            avatar_hash,
            remote_path,
            attempt,
            result,
        } = outcome;
        let key = (epoch, server_id.clone(), uid.clone(), revision);
        if !self.media.has_in_flight_avatar(&key) {
            return;
        }
        if epoch != self.connection_epoch
            || self.active_server_id.as_deref() != Some(server_id.as_str())
        {
            self.media.fail_avatar_waiters(&key);
            return;
        }
        if self.media.avatar_revision(&uid) != revision {
            if let Some(waiters) = self.media.take_in_flight_avatar(&key) {
                for reply in waiters {
                    self.fetch_avatar(uid.clone(), reply);
                }
            }
            return;
        }
        if let Err(ImageFetchError::Transient(ref reason)) = result
            && reason.is_prompt_retryable()
            && attempt < MAX_AVATAR_TRANSIENT_RETRIES
        {
            let signals = self.signals.clone();
            tokio::task::spawn_local(async move {
                tokio::time::sleep(AVATAR_TRANSIENT_RETRY_DELAY).await;
                let _ = signals.send(SessionSignal::RetryAvatarFetch(AvatarRetry {
                    epoch,
                    server_id,
                    uid,
                    revision,
                    avatar_hash,
                    remote_path,
                    attempt: attempt + 1,
                }));
            });
            return;
        }
        let Some(waiters) = self.media.take_in_flight_avatar(&key) else {
            return;
        };
        match result {
            Ok(bytes) => {
                self.media.avatar_cooldowns.remove(&uid);
                if self.self_uid_from_snapshot().as_deref() == Some(uid.as_str()) {
                    self.media
                        .avatar_disk
                        .save_self_snapshot(self.store_path.clone(), bytes.clone());
                }
                self.media.avatar_disk.save(
                    self.store_path.clone(),
                    server_id,
                    uid,
                    avatar_hash,
                    bytes.clone(),
                );
                for reply in waiters {
                    let _ = reply.send(Ok(Some(bytes.clone())));
                }
            }
            Err(ImageFetchError::NotFound(_) | ImageFetchError::PermissionDenied(_)) => {
                self.media.mark_avatar_not_found(uid);
                for reply in waiters {
                    let _ = reply.send(Ok(None));
                }
            }
            Err(error @ (ImageFetchError::Transient(_) | ImageFetchError::Permanent(_))) => {
                let error = error.into_session_error();
                if !matches!(error, SessionError::NotConnected) {
                    self.media.record_avatar_failure_cooldown(
                        &uid,
                        &error,
                        tokio::time::Instant::now(),
                    );
                    self.emit(SessionEvent::Log {
                        level: "warn".into(),
                        message: format!("failed to fetch avatar for {uid}: {error}"),
                    });
                }
                for reply in waiters {
                    let _ = reply.send(Err(clone_image_error(&error)));
                }
            }
        }
    }

    pub(super) fn handle_retry_avatar_fetch(&mut self, retry: AvatarRetry) {
        let AvatarRetry {
            epoch,
            server_id,
            uid,
            revision,
            avatar_hash,
            remote_path,
            attempt,
        } = retry;
        let key = (epoch, server_id.clone(), uid.clone(), revision);
        if !self.media.has_in_flight_avatar(&key) {
            return;
        }
        if epoch != self.connection_epoch
            || self.active_server_id.as_deref() != Some(server_id.as_str())
        {
            self.media.fail_avatar_waiters(&key);
            return;
        }
        if self.media.avatar_revision(&uid) != revision {
            if let Some(waiters) = self.media.take_in_flight_avatar(&key) {
                for reply in waiters {
                    self.fetch_avatar(uid.clone(), reply);
                }
            }
            return;
        }
        self.dispatch_avatar_remote_attempt(
            epoch,
            server_id,
            uid,
            revision,
            avatar_hash,
            remote_path,
            attempt,
        );
    }

    pub(super) fn start_next_image(&mut self) {
        if !self.media.can_start_next_image() {
            return;
        }
        let Some(pending) = self.media.pop_next_image() else {
            return;
        };
        let client = match self.connected() {
            Ok(client) => client,
            Err(error) => {
                let _ = pending.reply.send(Err(ImageFetchError::Permanent(error)));
                return;
            }
        };
        let use_s3 = matches!(
            TransferTransport::for_capabilities(&client.server_capabilities()),
            TransferTransport::S3
        );
        let tcp_host = if use_s3 {
            None
        } else {
            let host = (|| {
                let target = self
                    .transfer_target
                    .as_ref()
                    .ok_or(SessionError::NotConnected)?;
                proto::check_transfer_host(target, &target.host)?;
                Ok::<_, SessionError>(target.host.clone())
            })();
            match host {
                Ok(host) => Some(host),
                Err(error) => {
                    let _ = pending.reply.send(Err(ImageFetchError::Permanent(error)));
                    return;
                }
            }
        };
        let remote_path = pending.remote_path;
        let path = remote_path.clone();
        self.media.set_active_image(ActiveImage {
            remote_path,
            reply: pending.reply,
            preempt_retries: pending.preempt_retries,
            negotiation: Box::pin(async move {
                if use_s3 {
                    let info = tokio::time::timeout(
                        Duration::from_secs(5),
                        tsclient_rs::init_s3_file_download(
                            &client,
                            0,
                            &path,
                            &tsclient_rs::S3FileOptions {
                                password: None,
                                timeout_ms: Some(5_000),
                            },
                        ),
                    )
                    .await
                    .map_err(|_| ImageFetchError::Transient(ImageTransientReason::Timeout))?
                    .map_err(classify_image_protocol_error)?;
                    validate_s3_presigned_url(&info.url).map_err(ImageFetchError::Permanent)?;
                    return Ok(NegotiatedImage::S3 { info });
                }
                let host =
                    tcp_host.ok_or(ImageFetchError::Permanent(SessionError::NotConnected))?;
                let info = tokio::time::timeout(
                    Duration::from_secs(5),
                    tsclient_rs::init_file_download(
                        &client,
                        0,
                        &path,
                        &tsclient_rs::FileDownloadOptions {
                            password: None,
                            seek_position: 0,
                            timeout_ms: Some(5_000),
                        },
                    ),
                )
                .await
                .map_err(|_| ImageFetchError::Transient(ImageTransientReason::Timeout))?
                .map_err(classify_image_protocol_error)?;
                validate_port(info.port).map_err(ImageFetchError::Permanent)?;
                if info.size == 0 || info.size > MAX_SERVER_IMAGE_BYTES as u64 {
                    return Err(ImageFetchError::Permanent(SessionError::Transfer(
                        "image size must be between 1 byte and 1 MiB".into(),
                    )));
                }
                Ok(NegotiatedImage::Tcp { host, info })
            }),
        });
    }

    pub(super) fn finish_server_image(
        &self,
        negotiated: Result<NegotiatedImage, ImageFetchError>,
        reply: oneshot::Sender<Result<Vec<u8>, ImageFetchError>>,
    ) {
        let negotiated = match negotiated {
            Ok(value) => value,
            Err(error) => {
                let _ = reply.send(Err(error));
                return;
            }
        };
        let epoch = self.connection_epoch;
        let disconnect_rx = self.disconnect_rx.clone();
        // 仅数据面（TCP 或 S3 HTTP）离开 actor；控制面协商仍在命令队列中串行执行。
        tokio::task::spawn_local(async move {
            let abort = AbortSignal::new();
            let abort_on_disconnect = abort.clone();
            let download = async {
                match negotiated {
                    NegotiatedImage::Tcp { host, info } => {
                        let mut bytes = Vec::with_capacity(info.size as usize);
                        tsclient_rs::download_file_data(&host, &info, &mut bytes)
                            .await
                            .map_err(classify_image_protocol_error)?;
                        Ok(bytes)
                    }
                    NegotiatedImage::S3 { info } => {
                        let mut writer = LimitedVecWriter::new(MAX_SERVER_IMAGE_BYTES);
                        let options = tsclient_rs::S3DownloadDataOptions {
                            seek_position: 0,
                            transfer: tsclient_rs::S3TransferOptions {
                                http_client: Some(crate::downloads::s3_http_client()),
                                signal: Some(abort.clone()),
                                on_progress: None,
                            },
                        };
                        tsclient_rs::download_s3_file_data(&info, &mut writer, &options)
                            .await
                            .map_err(classify_image_protocol_error)?;
                        if writer.buf.is_empty() || writer.buf.len() > MAX_SERVER_IMAGE_BYTES {
                            return Err(ImageFetchError::Permanent(SessionError::Transfer(
                                "image size must be between 1 byte and 1 MiB".into(),
                            )));
                        }
                        Ok(writer.buf)
                    }
                }
            };
            let outcome = tokio::select! {
                biased;
                _ = wait_for_epoch_change(disconnect_rx, epoch) => {
                    abort_on_disconnect.abort();
                    Err(ImageFetchError::Permanent(SessionError::NotConnected))
                }
                res = tokio::time::timeout(Duration::from_secs(20), download) => {
                    res.unwrap_or(Err(ImageFetchError::Transient(ImageTransientReason::Timeout)))
                }
            };
            let _ = reply.send(outcome);
        });
    }

    pub(super) async fn upload_file(
        &mut self,
        local_path: String,
        remote_path: String,
        channel_id: u64,
        password: Option<String>,
        overwrite: bool,
    ) -> Result<u64, SessionError> {
        let result = self
            .upload_file_inner(local_path, remote_path, channel_id, password, overwrite)
            .await;
        if let Err(error) = &result {
            tracing::warn!(
                target: "session",
                op = "upload_file",
                channel_id,
                error = %error,
                "file upload could not start"
            );
        }
        result
    }

    async fn upload_file_inner(
        &mut self,
        local_path: String,
        remote_path: String,
        channel_id: u64,
        password: Option<String>,
        overwrite: bool,
    ) -> Result<u64, SessionError> {
        crate::channel_tools::remote_file_path(&remote_path)?;
        if channel_id == 0 {
            return Err(SessionError::NotInChannel);
        }
        let client = self.connected()?;
        let use_s3 = matches!(
            TransferTransport::for_capabilities(&client.server_capabilities()),
            TransferTransport::S3
        );
        let tcp_host = if use_s3 {
            None
        } else {
            let target = self
                .transfer_target
                .as_ref()
                .ok_or(SessionError::NotConnected)?;
            proto::check_transfer_host(target, &target.host)?;
            Some(target.host.clone())
        };

        let file = tokio::fs::File::open(&local_path).await.map_err(|err| {
            SessionError::Transfer(format!("failed to open the local file: {err}"))
        })?;
        let meta = file.metadata().await.map_err(|err| {
            SessionError::Transfer(format!("failed to read the file size: {err}"))
        })?;
        if !meta.is_file() {
            return Err(SessionError::Transfer(
                "local path is not a regular file".into(),
            ));
        }
        let size = meta.len();
        let clean_password = self.media.resolved_channel_password(channel_id, password);

        if use_s3 {
            if !overwrite {
                let existing = tsclient_rs::list_s3_files(
                    &client,
                    channel_id,
                    &tsclient_rs::S3FileOptions {
                        password: clean_password.clone(),
                        timeout_ms: Some(10_000),
                    },
                )
                .await
                .map_err(crate::channel_tools::file_protocol_error)?;
                if existing.iter().any(|entry| entry.path == remote_path) {
                    return Err(SessionError::FileAlreadyExists);
                }
            }
            let info = tsclient_rs::init_s3_file_upload(
                &client,
                channel_id,
                &remote_path,
                size,
                &tsclient_rs::S3FileOptions {
                    password: clean_password.clone(),
                    timeout_ms: None,
                },
            )
            .await
            .map_err(|err| {
                let mapped = crate::channel_tools::file_protocol_error(err);
                if matches!(mapped, SessionError::ChannelPasswordRequired) {
                    self.media.clear_channel_password(channel_id);
                }
                mapped
            })?;
            validate_s3_presigned_url(&info.url)?;
            self.media
                .record_channel_password(channel_id, clean_password.as_deref());

            let id = self.next_transfer_id;
            self.next_transfer_id = self.next_transfer_id.wrapping_add(1);
            let (abort, abort_guard) = self.media.register_transfer_abort(id, None);
            self.emit(SessionEvent::TransferStarted {
                id,
                direction: TransferDirection::Upload,
                remote_path: remote_path.clone(),
                total: size,
            });
            tracing::info!(
                target: "session",
                transfer_id = id,
                channel_id,
                bytes = size,
                transport = "s3",
                "file upload started"
            );

            let events = self.events.clone();
            let signals = self.signals.clone();
            let epoch = self.connection_epoch;
            let disconnect_rx = self.disconnect_rx.clone();
            let transfer_guard = ActiveTransferGuard::enter(&self.active_transfers);
            let started = Instant::now();
            tokio::task::spawn_local(async move {
                let _transfer_guard = transfer_guard;
                let client = crate::downloads::s3_http_client();
                match run_s3_upload(
                    &client,
                    &info,
                    file,
                    id,
                    events.clone(),
                    epoch,
                    disconnect_rx,
                    abort.clone(),
                )
                .await
                {
                    Ok(etag) => {
                        tracing::info!(
                            target: "session",
                            transfer_id = id,
                            channel_id,
                            bytes = size,
                            transport = "s3",
                            elapsed_ms = started.elapsed().as_millis() as u64,
                            "S3 upload data sent"
                        );
                        let _ = signals.send(SessionSignal::CompleteS3Upload {
                            epoch,
                            id,
                            info,
                            password: clean_password,
                            etag,
                            abort,
                        });
                        drop(abort_guard);
                    }
                    Err(err) => {
                        drop(abort_guard);
                        let cancelled = matches!(err, SessionError::TransferCancelled);
                        if cancelled {
                            tracing::debug!(
                                target: "session",
                                transfer_id = id,
                                transport = "s3",
                                "file upload cancelled"
                            );
                        } else {
                            tracing::warn!(
                                target: "session",
                                transfer_id = id,
                                channel_id,
                                transport = "s3",
                                elapsed_ms = started.elapsed().as_millis() as u64,
                                error = %err,
                                "S3 upload failed"
                            );
                        }
                        let _ = events.send(SessionEvent::TransferFinished {
                            id,
                            error: (!cancelled).then(|| err.to_string()),
                            cancelled,
                        });
                    }
                }
            });
            return Ok(id);
        }

        let host = tcp_host.ok_or(SessionError::NotConnected)?;
        let info = tsclient_rs::init_file_upload(
            &client,
            channel_id,
            &remote_path,
            size,
            &tsclient_rs::FileUploadOptions {
                password: clean_password.clone(),
                overwrite,
                resume: false,
                timeout_ms: None,
            },
        )
        .await
        .map_err(|err| {
            let mapped = crate::channel_tools::file_protocol_error(err);
            if matches!(mapped, SessionError::ChannelPasswordRequired) {
                self.media.clear_channel_password(channel_id);
            }
            mapped
        })?;
        validate_port(info.port)?;
        self.media
            .record_channel_password(channel_id, clean_password.as_deref());

        let id = self.next_transfer_id;
        self.next_transfer_id = self.next_transfer_id.wrapping_add(1);
        let (abort, abort_guard) = self
            .media
            .register_transfer_abort(id, Some(info.server_file_transfer_id));
        self.emit(SessionEvent::TransferStarted {
            id,
            direction: TransferDirection::Upload,
            remote_path: remote_path.clone(),
            total: size,
        });
        tracing::info!(
            target: "session",
            transfer_id = id,
            channel_id,
            bytes = size,
            transport = "tcp",
            "file upload started"
        );

        let events = self.events.clone();
        let signals = self.signals.clone();
        let epoch = self.connection_epoch;
        let disconnect_rx = self.disconnect_rx.clone();
        let transfer_guard = ActiveTransferGuard::enter(&self.active_transfers);
        let started = Instant::now();
        tokio::task::spawn_local(async move {
            let _transfer_guard = transfer_guard;
            let _abort_guard = abort_guard;
            let outcome = run_tcp_upload(
                &host,
                &info,
                file,
                id,
                events.clone(),
                epoch,
                disconnect_rx,
                abort,
            )
            .await;
            let _ = signals.send(SessionSignal::TransferFinishedCleanup { id });
            let cancelled = matches!(outcome, Err(SessionError::TransferCancelled));
            let elapsed_ms = started.elapsed().as_millis() as u64;
            match &outcome {
                Ok(()) => tracing::info!(
                    target: "session",
                    transfer_id = id,
                    channel_id,
                    bytes = size,
                    transport = "tcp",
                    elapsed_ms,
                    "file upload completed"
                ),
                Err(SessionError::TransferCancelled) => tracing::debug!(
                    target: "session",
                    transfer_id = id,
                    transport = "tcp",
                    "file upload cancelled"
                ),
                Err(error) => tracing::warn!(
                    target: "session",
                    transfer_id = id,
                    channel_id,
                    transport = "tcp",
                    elapsed_ms,
                    error = %error,
                    "TCP upload failed"
                ),
            }
            let _ = events.send(SessionEvent::TransferFinished {
                id,
                error: if cancelled {
                    None
                } else {
                    outcome.err().map(|err| err.to_string())
                },
                cancelled,
            });
        });
        Ok(id)
    }

    pub(super) async fn handle_complete_s3_upload(
        &mut self,
        epoch: u64,
        id: u64,
        info: tsclient_rs::S3FileUploadInfo,
        password: Option<String>,
        etag: Option<String>,
        abort: AbortSignal,
    ) {
        if abort.is_aborted() || self.media.is_transfer_aborted(id) {
            tracing::debug!(
                target: "session",
                transfer_id = id,
                "S3 upload cancelled before completion"
            );
            let _ = self.events.send(SessionEvent::TransferFinished {
                id,
                error: None,
                cancelled: true,
            });
            return;
        }
        let channel_id = info.channel_id;
        let bytes = info.size;
        let error = if epoch != self.connection_epoch {
            Some(SessionError::NotConnected.to_string())
        } else if let Some(client) = self.client.as_ref() {
            tsclient_rs::complete_s3_file_upload(
                client,
                &info,
                &tsclient_rs::CompleteS3UploadOptions {
                    password,
                    etag,
                    timeout_ms: None,
                },
            )
            .await
            .err()
            .map(|err| crate::channel_tools::file_protocol_error(err).to_string())
        } else {
            Some(SessionError::NotConnected.to_string())
        };
        match &error {
            None => tracing::info!(
                target: "session",
                transfer_id = id,
                channel_id,
                bytes,
                transport = "s3",
                "file upload completed"
            ),
            Some(error) => tracing::warn!(
                target: "session",
                transfer_id = id,
                channel_id,
                transport = "s3",
                error = %error,
                "S3 upload completion failed"
            ),
        }
        let _ = self.events.send(SessionEvent::TransferFinished {
            id,
            error,
            cancelled: false,
        });
    }

    pub(super) async fn download_file(
        &mut self,
        remote_path: String,
        local_path: String,
        channel_id: u64,
        password: Option<String>,
    ) -> Result<u64, SessionError> {
        let result = self
            .download_file_inner(remote_path, local_path, channel_id, password)
            .await;
        if let Err(error) = &result {
            tracing::warn!(
                target: "session",
                op = "download_file",
                channel_id,
                error = %error,
                "file download could not start"
            );
        }
        result
    }

    async fn download_file_inner(
        &mut self,
        remote_path: String,
        local_path: String,
        channel_id: u64,
        password: Option<String>,
    ) -> Result<u64, SessionError> {
        crate::channel_tools::remote_file_path(&remote_path)?;
        if PathBuf::from(&local_path)
            .try_exists()
            .map_err(|error| SessionError::Transfer(error.to_string()))?
        {
            return Err(SessionError::Transfer("destination already exists".into()));
        }
        if channel_id == 0 {
            return Err(SessionError::NotInChannel);
        }
        let client = self.connected()?;
        let use_s3 = matches!(
            TransferTransport::for_capabilities(&client.server_capabilities()),
            TransferTransport::S3
        );
        let clean_password = self.media.resolved_channel_password(channel_id, password);

        if use_s3 {
            let info = tsclient_rs::init_s3_file_download(
                &client,
                channel_id,
                &remote_path,
                &tsclient_rs::S3FileOptions {
                    password: clean_password.clone(),
                    timeout_ms: None,
                },
            )
            .await
            .map_err(|err| {
                let mapped = crate::channel_tools::file_protocol_error(err);
                if matches!(mapped, SessionError::ChannelPasswordRequired) {
                    self.media.clear_channel_password(channel_id);
                }
                mapped
            })?;
            validate_s3_presigned_url(&info.url)?;
            self.media
                .record_channel_password(channel_id, clean_password.as_deref());

            let id = self.next_transfer_id;
            self.next_transfer_id = self.next_transfer_id.wrapping_add(1);
            let (abort, abort_guard) = self.media.register_transfer_abort(id, None);
            self.emit(SessionEvent::TransferStarted {
                id,
                direction: TransferDirection::Download,
                remote_path: remote_path.clone(),
                total: 0,
            });
            tracing::info!(
                target: "session",
                transfer_id = id,
                channel_id,
                transport = "s3",
                "file download started"
            );
            let events = self.events.clone();
            let epoch = self.connection_epoch;
            let current = Arc::clone(&self.epoch);
            let transfer_guard = ActiveTransferGuard::enter(&self.active_transfers);
            tokio::task::spawn_local(async move {
                let _transfer_guard = transfer_guard;
                let _abort_guard = abort_guard;
                let outcome = crate::downloads::receive_s3(
                    info,
                    PathBuf::from(local_path),
                    id,
                    events.clone(),
                    epoch,
                    current,
                    abort,
                )
                .await;
                let cancelled = matches!(outcome, Err(SessionError::TransferCancelled));
                let _ = events.send(SessionEvent::TransferFinished {
                    id,
                    error: if cancelled {
                        None
                    } else {
                        outcome.err().map(|error| error.to_string())
                    },
                    cancelled,
                });
            });
            return Ok(id);
        }

        let target = self
            .transfer_target
            .as_ref()
            .ok_or(SessionError::NotConnected)?;
        proto::check_transfer_host(target, &target.host)?;

        let info: FileDownloadInfo = tsclient_rs::init_file_download(
            &client,
            channel_id,
            &remote_path,
            &tsclient_rs::FileDownloadOptions {
                password: clean_password.clone(),
                seek_position: 0,
                timeout_ms: None,
            },
        )
        .await
        .map_err(|err| {
            let mapped = crate::channel_tools::file_protocol_error(err);
            if matches!(mapped, SessionError::ChannelPasswordRequired) {
                self.media.clear_channel_password(channel_id);
            }
            mapped
        })?;
        validate_port(info.port)?;
        self.media
            .record_channel_password(channel_id, clean_password.as_deref());

        let id = self.next_transfer_id;
        self.next_transfer_id = self.next_transfer_id.wrapping_add(1);
        let (abort, abort_guard) = self
            .media
            .register_transfer_abort(id, Some(info.server_file_transfer_id));
        self.emit(SessionEvent::TransferStarted {
            id,
            direction: TransferDirection::Download,
            remote_path: remote_path.clone(),
            total: info.size,
        });
        tracing::info!(
            target: "session",
            transfer_id = id,
            channel_id,
            bytes = info.size,
            transport = "tcp",
            "file download started"
        );
        let events = self.events.clone();
        let signals = self.signals.clone();
        let host = target.host.clone();
        let epoch = self.connection_epoch;
        let current = Arc::clone(&self.epoch);
        let transfer_guard = ActiveTransferGuard::enter(&self.active_transfers);
        tokio::task::spawn_local(async move {
            let _transfer_guard = transfer_guard;
            let _abort_guard = abort_guard;
            let outcome = crate::downloads::receive(
                host,
                info,
                PathBuf::from(local_path),
                id,
                events.clone(),
                epoch,
                current,
                abort,
            )
            .await;
            let _ = signals.send(SessionSignal::TransferFinishedCleanup { id });
            let cancelled = matches!(outcome, Err(SessionError::TransferCancelled));
            let _ = events.send(SessionEvent::TransferFinished {
                id,
                error: if cancelled {
                    None
                } else {
                    outcome.err().map(|error| error.to_string())
                },
                cancelled,
            });
        });
        Ok(id)
    }

    pub(super) async fn cancel_transfer(&mut self, id: u64) -> Result<(), SessionError> {
        let server_transfer_id = self.media.abort_transfer(id);
        tracing::info!(target: "session", transfer_id = id, "file transfer cancelled by user");
        if let Some(sftid) = server_transfer_id
            && let Ok(client) = self.connected()
            && let Err(error) = tsclient_rs::stop_file_transfer(
                &client,
                sftid,
                &tsclient_rs::FileTransferStopOptions {
                    remove_partial_file: true,
                    timeout_ms: Some(3_000),
                },
            )
            .await
        {
            tracing::debug!(
                target: "session",
                transfer_id = id,
                error = %error,
                "stop_file_transfer notification failed"
            );
        }
        Ok(())
    }

    pub(super) async fn create_directory(
        &mut self,
        channel_id: u64,
        path: String,
        password: Option<String>,
    ) -> Result<(), SessionError> {
        let client = self
            .connected()
            .inspect_err(|error| warn_file_op("create_directory", channel_id, error))?;
        let clean_password = self.media.resolved_channel_password(channel_id, password);
        let result = crate::channel_tools::create_directory(
            &client,
            channel_id,
            &path,
            clean_password.as_deref().unwrap_or(""),
        )
        .await;
        match &result {
            Ok(()) => {
                tracing::info!(target: "session", channel_id, "channel directory created");
                self.media
                    .record_channel_password(channel_id, clean_password.as_deref());
            }
            Err(error @ SessionError::ChannelPasswordRequired) => {
                self.media.clear_channel_password(channel_id);
                warn_file_op("create_directory", channel_id, error);
            }
            Err(error) => warn_file_op("create_directory", channel_id, error),
        }
        result
    }

    pub(super) async fn inspect_directory(
        &mut self,
        channel_id: u64,
        path: String,
        password: Option<String>,
    ) -> Result<crate::DirectorySummaryView, SessionError> {
        let client = self
            .connected()
            .inspect_err(|error| warn_file_op("inspect_directory", channel_id, error))?;
        let clean_password = self.media.resolved_channel_password(channel_id, password);
        let result = crate::channel_tools::inspect_directory(
            &client,
            channel_id,
            &path,
            clean_password.as_deref().unwrap_or(""),
        )
        .await;
        match &result {
            Ok(_) => self
                .media
                .record_channel_password(channel_id, clean_password.as_deref()),
            Err(error @ SessionError::ChannelPasswordRequired) => {
                self.media.clear_channel_password(channel_id);
                warn_file_op("inspect_directory", channel_id, error);
            }
            Err(error) => warn_file_op("inspect_directory", channel_id, error),
        }
        result
    }

    pub(super) async fn rename_file(
        &mut self,
        channel_id: u64,
        old_path: String,
        new_path: String,
        is_directory: bool,
        password: Option<String>,
    ) -> Result<crate::BatchFileOperationView, SessionError> {
        let client = self
            .connected()
            .inspect_err(|error| warn_file_op("rename_file", channel_id, error))?;
        let clean_password = self.media.resolved_channel_password(channel_id, password);
        let is_s3_dir = is_directory && client.server_capabilities().supports_s3();
        let batch_progress = if is_s3_dir {
            let id = self.next_transfer_id;
            self.next_transfer_id = self.next_transfer_id.wrapping_add(1);
            let (abort, guard) = self.media.register_transfer_abort(id, None);
            self.emit(SessionEvent::TransferStarted {
                id,
                direction: TransferDirection::Upload,
                remote_path: old_path.clone(),
                total: 0,
            });
            Some((id, abort, guard))
        } else {
            None
        };
        let events = self.events.clone();
        let result = crate::channel_tools::rename_entry(
            &client,
            channel_id,
            &old_path,
            &new_path,
            is_directory,
            clean_password.as_deref().unwrap_or(""),
            batch_progress.as_ref().map(|(_, abort, _)| abort),
            |done, total| {
                if let Some((id, _, _)) = &batch_progress {
                    let _ = events.send(SessionEvent::TransferProgress {
                        id: *id,
                        transferred: done,
                        total,
                    });
                }
            },
        )
        .await;
        if let Some((id, _, guard)) = batch_progress {
            drop(guard);
            let (cancelled, error) = match &result {
                Ok(summary) => (
                    summary.cancelled,
                    (summary.failed > 0).then(|| format!("{} items failed", summary.failed)),
                ),
                Err(err) => (false, Some(err.to_string())),
            };
            self.emit(SessionEvent::TransferFinished {
                id,
                error,
                cancelled,
            });
        }
        match &result {
            Ok(_) => self
                .media
                .record_channel_password(channel_id, clean_password.as_deref()),
            Err(error @ SessionError::ChannelPasswordRequired) => {
                self.media.clear_channel_password(channel_id);
                warn_file_op("rename_file", channel_id, error);
            }
            Err(error) => warn_file_op("rename_file", channel_id, error),
        }
        result
    }

    pub(super) async fn delete_file(
        &mut self,
        channel_id: u64,
        path: String,
        is_directory: bool,
        password: Option<String>,
    ) -> Result<crate::BatchFileOperationView, SessionError> {
        let client = self
            .connected()
            .inspect_err(|error| warn_file_op("delete_file", channel_id, error))?;
        let clean_password = self.media.resolved_channel_password(channel_id, password);
        let is_s3_dir = is_directory && client.server_capabilities().supports_s3();
        let batch_progress = if is_s3_dir {
            let id = self.next_transfer_id;
            self.next_transfer_id = self.next_transfer_id.wrapping_add(1);
            let (abort, guard) = self.media.register_transfer_abort(id, None);
            self.emit(SessionEvent::TransferStarted {
                id,
                direction: TransferDirection::Upload,
                remote_path: path.clone(),
                total: 0,
            });
            Some((id, abort, guard))
        } else {
            None
        };
        let events = self.events.clone();
        let result = crate::channel_tools::delete_entry(
            &client,
            channel_id,
            &path,
            is_directory,
            clean_password.as_deref().unwrap_or(""),
            batch_progress.as_ref().map(|(_, abort, _)| abort),
            |done, total| {
                if let Some((id, _, _)) = &batch_progress {
                    let _ = events.send(SessionEvent::TransferProgress {
                        id: *id,
                        transferred: done,
                        total,
                    });
                }
            },
        )
        .await;
        if let Some((id, _, guard)) = batch_progress {
            drop(guard);
            let (cancelled, error) = match &result {
                Ok(summary) => (
                    summary.cancelled,
                    (summary.failed > 0).then(|| format!("{} items failed", summary.failed)),
                ),
                Err(err) => (false, Some(err.to_string())),
            };
            self.emit(SessionEvent::TransferFinished {
                id,
                error,
                cancelled,
            });
        }
        match &result {
            Ok(_) => self
                .media
                .record_channel_password(channel_id, clean_password.as_deref()),
            Err(error @ SessionError::ChannelPasswordRequired) => {
                self.media.clear_channel_password(channel_id);
                warn_file_op("delete_file", channel_id, error);
            }
            Err(error) => warn_file_op("delete_file", channel_id, error),
        }
        result
    }

    /// 将聊天图片上传至当前所在频道的文件区（TS6 S3 自动走 S3，否则走 TCP）。
    pub(super) async fn upload_channel_image(
        &mut self,
        channel_id: u64,
        bytes: Vec<u8>,
        password: Option<String>,
    ) -> Result<String, SessionError> {
        let size = bytes.len();
        let result = self
            .upload_channel_image_inner(channel_id, bytes, password)
            .await;
        if let Err(error) = &result {
            tracing::warn!(
                target: "session",
                op = "upload_channel_image",
                channel_id,
                bytes = size,
                error = %error,
                "channel image upload failed"
            );
        }
        result
    }

    async fn upload_channel_image_inner(
        &mut self,
        channel_id: u64,
        bytes: Vec<u8>,
        password: Option<String>,
    ) -> Result<String, SessionError> {
        let client = self.connected()?;
        if channel_id == 0 || channel_id != self.self_channel_id {
            return Err(SessionError::NotInChannel);
        }
        if bytes.is_empty() {
            return Err(SessionError::ImageUnsupportedFormat);
        }
        if bytes.len() > crate::media::MAX_IMAGE_BYTES {
            return Err(SessionError::ImageTooLarge {
                max_bytes: crate::media::MAX_IMAGE_BYTES as u64,
            });
        }
        let Some((mime, ext)) = crate::media::raster_image_format(&bytes) else {
            return Err(SessionError::ImageUnsupportedFormat);
        };

        let filename = crate::media::generate_chat_image_filename(ext);
        let clean_password = self.media.resolved_channel_password(channel_id, password);
        let use_s3 = matches!(
            TransferTransport::for_capabilities(&client.server_capabilities()),
            TransferTransport::S3
        );
        let size = bytes.len() as u64;

        let remote_path = if use_s3 {
            let remote_path = format!("{}/{filename}", crate::media::CHANNEL_IMAGES_SUBDIR);
            let info = tsclient_rs::init_s3_file_upload(
                &client,
                channel_id,
                &remote_path,
                size,
                &tsclient_rs::S3FileOptions {
                    password: clean_password.clone(),
                    timeout_ms: Some(15_000),
                },
            )
            .await
            .map_err(|err| {
                let mapped = crate::channel_tools::file_protocol_error(err);
                if matches!(mapped, SessionError::ChannelPasswordRequired) {
                    self.media.clear_channel_password(channel_id);
                }
                mapped
            })?;
            validate_s3_presigned_url(&info.url)?;
            self.media
                .record_channel_password(channel_id, clean_password.as_deref());

            let http = crate::downloads::s3_http_client();
            let epoch = self.connection_epoch;
            let disconnect_rx = self.disconnect_rx.clone();
            let response = tokio::select! {
                biased;
                _ = wait_for_epoch_change(disconnect_rx, epoch) => {
                    return Err(SessionError::NotConnected);
                }
                res = tokio::time::timeout(
                    Duration::from_secs(60),
                    http.put(&info.url)
                        .header(reqwest::header::CONTENT_TYPE, mime)
                        .header(reqwest::header::CONTENT_LENGTH, size.to_string())
                        .body(bytes.clone())
                        .send(),
                ) => match res {
                    Ok(Ok(response)) => response,
                    Ok(Err(err)) => return Err(s3_upload_error(&info.path, &err)),
                    Err(_) => return Err(SessionError::Timeout),
                }
            };
            if !response.status().is_success() {
                let status = response.status().as_u16();
                return Err(match status {
                    401 | 403 => SessionError::FilePermissionDenied,
                    413 | 507 => SessionError::FileQuotaExceeded,
                    _ => SessionError::Transfer(format!(
                        "storage refused the image upload with HTTP {status}"
                    )),
                });
            }
            let etag = response
                .headers()
                .get(reqwest::header::ETAG)
                .and_then(|value| value.to_str().ok())
                .map(ToOwned::to_owned);
            tsclient_rs::complete_s3_file_upload(
                &client,
                &info,
                &tsclient_rs::CompleteS3UploadOptions {
                    password: clean_password,
                    etag,
                    timeout_ms: Some(15_000),
                },
            )
            .await
            .map_err(crate::channel_tools::file_protocol_error)?;
            remote_path
        } else {
            let target = self
                .transfer_target
                .as_ref()
                .ok_or(SessionError::NotConnected)?;
            proto::check_transfer_host(target, &target.host)?;
            let host = target.host.clone();

            let dir_state = match self.media.channel_image_dirs.get(&channel_id).copied() {
                Some(cached) => cached,
                None => {
                    let mkdir_res = tsclient_rs::create_directory(
                        &client,
                        channel_id,
                        crate::media::CHANNEL_IMAGES_SUBDIR,
                        &tsclient_rs::FileOptions {
                            password: clean_password.clone(),
                            timeout_ms: Some(10_000),
                        },
                    )
                    .await;
                    match mkdir_res {
                        Ok(()) => {
                            self.media
                                .channel_image_dirs
                                .insert(channel_id, ChannelImageDirState::SubdirReady);
                            ChannelImageDirState::SubdirReady
                        }
                        Err(err)
                            if err.is_server_error_code(
                                tsclient_rs::ErrorCode::FileAlreadyExists,
                            ) =>
                        {
                            self.media
                                .channel_image_dirs
                                .insert(channel_id, ChannelImageDirState::SubdirReady);
                            ChannelImageDirState::SubdirReady
                        }
                        Err(err)
                            if err.is_server_error_code(
                                tsclient_rs::ErrorCode::FileInvalidPermissions,
                            ) || err.is_server_error_code(
                                tsclient_rs::ErrorCode::PermissionsClientInsufficient,
                            ) || err.is_server_error_code(
                                tsclient_rs::ErrorCode::PermissionsInsufficientGroupPower,
                            ) || err.is_server_error_code(
                                tsclient_rs::ErrorCode::PermissionsInsufficientPermissionPower,
                            ) || err
                                .is_server_error_code(tsclient_rs::ErrorCode::Permissions) =>
                        {
                            tracing::info!(
                                target: "session",
                                channel_id,
                                "no permission to create the images subdirectory, uploading to the channel root"
                            );
                            self.media
                                .channel_image_dirs
                                .insert(channel_id, ChannelImageDirState::FallbackRoot);
                            ChannelImageDirState::FallbackRoot
                        }
                        Err(err) => {
                            let mapped = crate::channel_tools::file_protocol_error(err);
                            if matches!(mapped, SessionError::ChannelPasswordRequired) {
                                self.media.clear_channel_password(channel_id);
                            }
                            return Err(mapped);
                        }
                    }
                }
            };

            let remote_path = match dir_state {
                ChannelImageDirState::SubdirReady => {
                    format!("{}/{filename}", crate::media::CHANNEL_IMAGES_SUBDIR)
                }
                ChannelImageDirState::FallbackRoot => format!("/{filename}"),
            };

            let info = tsclient_rs::init_file_upload(
                &client,
                channel_id,
                &remote_path,
                size,
                &tsclient_rs::FileUploadOptions {
                    password: clean_password.clone(),
                    overwrite: false,
                    resume: false,
                    timeout_ms: Some(15_000),
                },
            )
            .await
            .map_err(|err| {
                let mapped = crate::channel_tools::file_protocol_error(err);
                if matches!(mapped, SessionError::ChannelPasswordRequired) {
                    self.media.clear_channel_password(channel_id);
                }
                mapped
            })?;
            validate_port(info.port)?;
            self.media
                .record_channel_password(channel_id, clean_password.as_deref());

            let abort = AbortSignal::new();
            let options = tsclient_rs::FileTransferOptions {
                signal: Some(abort.clone()),
                ..Default::default()
            };
            let epoch = self.connection_epoch;
            let disconnect_rx = self.disconnect_rx.clone();
            let cursor = std::io::Cursor::new(bytes.clone());
            tokio::select! {
                biased;
                _ = wait_for_epoch_change(disconnect_rx, epoch) => {
                    abort.abort();
                    return Err(SessionError::NotConnected);
                }
                res = tokio::time::timeout(
                    Duration::from_secs(60),
                    tsclient_rs::upload_file_data_with_options(&host, &info, cursor, &options),
                ) => match res {
                    Ok(Ok(())) => {}
                    Ok(Err(err)) => return Err(crate::channel_tools::file_protocol_error(err)),
                    Err(_) => {
                        abort.abort();
                        return Err(SessionError::Timeout);
                    }
                }
            }
            remote_path
        };

        if let Some(server_id) = self.active_server_id.clone() {
            self.media.channel_image_disk.save(
                self.store_path.clone(),
                server_id,
                channel_id,
                remote_path.clone(),
                bytes,
            );
        }
        tracing::info!(
            target: "session",
            channel_id,
            bytes = size,
            transport = if use_s3 { "s3" } else { "tcp" },
            "channel image uploaded"
        );
        crate::media::format_tsfile_uri(channel_id, &remote_path)
    }

    /// 按 `(server_id, channel_id, remote_path)` 单飞合并并带磁盘缓存与并发上限拉取频道图片。
    pub(super) fn fetch_channel_image(
        &mut self,
        channel_id: u64,
        remote_path: String,
        reply: oneshot::Sender<Result<Vec<u8>, SessionError>>,
    ) {
        if channel_id == 0 {
            log_channel_image_failure(
                "fetch_channel_image",
                channel_id,
                &SessionError::FileInvalidPath,
            );
            let _ = reply.send(Err(SessionError::FileInvalidPath));
            return;
        }
        let decoded_path = match crate::media::decode_channel_image_path(&remote_path) {
            Ok(path) => path,
            Err(err) => {
                log_channel_image_failure("fetch_channel_image", channel_id, &err);
                let _ = reply.send(Err(err));
                return;
            }
        };
        let Some(server_id) = self.active_server_id.clone() else {
            log_channel_image_failure(
                "fetch_channel_image",
                channel_id,
                &SessionError::NotConnected,
            );
            let _ = reply.send(Err(SessionError::NotConnected));
            return;
        };
        if self.client.is_none() {
            log_channel_image_failure(
                "fetch_channel_image",
                channel_id,
                &SessionError::NotConnected,
            );
            let _ = reply.send(Err(SessionError::NotConnected));
            return;
        }
        let epoch = self.connection_epoch;
        let key = (epoch, server_id.clone(), channel_id, decoded_path.clone());
        if let Some(waiters) = self.media.in_flight_channel_images.get_mut(&key) {
            waiters.push(reply);
            return;
        }
        self.media.in_flight_channel_images.insert(key, vec![reply]);

        let signals = self.signals.clone();
        let store_path = self.store_path.clone();
        let disk_server_id = server_id.clone();
        let disk_path = decoded_path.clone();
        self.media.channel_image_disk.load(
            store_path,
            disk_server_id,
            channel_id,
            disk_path,
            move |bytes| {
                let _ = signals.send(SessionSignal::ChannelImageDiskLoaded {
                    epoch,
                    server_id,
                    channel_id,
                    remote_path: decoded_path,
                    bytes,
                });
            },
        );
    }

    pub(super) async fn handle_channel_image_disk_loaded(
        &mut self,
        epoch: u64,
        server_id: String,
        channel_id: u64,
        remote_path: String,
        bytes: Option<Vec<u8>>,
    ) {
        let key = (epoch, server_id.clone(), channel_id, remote_path.clone());
        if !self.media.in_flight_channel_images.contains_key(&key) {
            return;
        }
        if epoch != self.connection_epoch
            || self.active_server_id.as_deref() != Some(server_id.as_str())
        {
            self.finish_channel_image_waiters(&key, Err(SessionError::NotConnected));
            return;
        }
        if let Some(bytes) = bytes {
            self.finish_channel_image_waiters(&key, Ok(bytes));
            return;
        }
        if self.media.pending_channel_images.len() >= MAX_PENDING_CHANNEL_IMAGES {
            tracing::warn!(
                target: "session",
                channel_id,
                limit = MAX_PENDING_CHANNEL_IMAGES,
                "channel image request queue is full"
            );
            self.finish_channel_image_waiters(
                &key,
                Err(SessionError::Transfer(
                    "channel image request queue is full".into(),
                )),
            );
            return;
        }
        self.media
            .pending_channel_images
            .push_back(PendingChannelImage {
                epoch,
                server_id,
                channel_id,
                remote_path,
            });
        self.pump_channel_image_downloads().await;
    }

    pub(super) async fn pump_channel_image_downloads(&mut self) {
        while self.media.active_channel_image_downloads < MAX_CONCURRENT_CHANNEL_IMAGE_DOWNLOADS {
            let Some(request) = self.media.pending_channel_images.pop_front() else {
                break;
            };
            let key = (
                request.epoch,
                request.server_id.clone(),
                request.channel_id,
                request.remote_path.clone(),
            );
            if !self.media.in_flight_channel_images.contains_key(&key) {
                continue;
            }
            if request.epoch != self.connection_epoch
                || self.active_server_id.as_deref() != Some(request.server_id.as_str())
            {
                self.finish_channel_image_waiters(&key, Err(SessionError::NotConnected));
                continue;
            }
            let Ok(client) = self.connected() else {
                self.finish_channel_image_waiters(&key, Err(SessionError::NotConnected));
                continue;
            };

            let password = self
                .media
                .channel_passwords
                .get(&request.channel_id)
                .cloned();
            let use_s3 = matches!(
                TransferTransport::for_capabilities(&client.server_capabilities()),
                TransferTransport::S3
            );

            let negotiated = if use_s3 {
                match tsclient_rs::init_s3_file_download(
                    &client,
                    request.channel_id,
                    &request.remote_path,
                    &tsclient_rs::S3FileOptions {
                        password,
                        timeout_ms: Some(10_000),
                    },
                )
                .await
                {
                    Ok(info) => match validate_s3_presigned_url(&info.url) {
                        Ok(()) => Ok(NegotiatedImage::S3 { info }),
                        Err(err) => Err(err),
                    },
                    Err(err) => {
                        let mapped = crate::channel_tools::file_protocol_error(err);
                        if matches!(mapped, SessionError::ChannelPasswordRequired) {
                            self.media.clear_channel_password(request.channel_id);
                        }
                        Err(mapped)
                    }
                }
            } else {
                match self.transfer_target.as_ref() {
                    None => Err(SessionError::NotConnected),
                    Some(target) => match proto::check_transfer_host(target, &target.host) {
                        Err(err) => Err(err.into()),
                        Ok(()) => {
                            let host = target.host.clone();
                            match tsclient_rs::init_file_download(
                                &client,
                                request.channel_id,
                                &request.remote_path,
                                &tsclient_rs::FileDownloadOptions {
                                    password,
                                    seek_position: 0,
                                    timeout_ms: Some(10_000),
                                },
                            )
                            .await
                            {
                                Ok(info) => {
                                    // 第一阶段体积限制：建连前校验 ftinitdownload 声明大小。
                                    if info.size == 0
                                        || info.size > crate::media::MAX_IMAGE_BYTES as u64
                                    {
                                        let _ = tsclient_rs::stop_file_transfer(
                                            &client,
                                            info.server_file_transfer_id,
                                            &tsclient_rs::FileTransferStopOptions {
                                                remove_partial_file: false,
                                                timeout_ms: Some(2_000),
                                            },
                                        )
                                        .await;
                                        Err(if info.size == 0 {
                                            SessionError::ImageUnsupportedFormat
                                        } else {
                                            SessionError::ImageTooLarge {
                                                max_bytes: crate::media::MAX_IMAGE_BYTES as u64,
                                            }
                                        })
                                    } else if let Err(err) = validate_port(info.port) {
                                        Err(err)
                                    } else {
                                        Ok(NegotiatedImage::Tcp { host, info })
                                    }
                                }
                                Err(err) => {
                                    let mapped = crate::channel_tools::file_protocol_error(err);
                                    if matches!(mapped, SessionError::ChannelPasswordRequired) {
                                        self.media.clear_channel_password(request.channel_id);
                                    }
                                    Err(mapped)
                                }
                            }
                        }
                    },
                }
            };

            let negotiated = match negotiated {
                Ok(n) => n,
                Err(err) => {
                    log_channel_image_failure("negotiate_channel_image", request.channel_id, &err);
                    self.finish_channel_image_waiters(&key, Err(err));
                    continue;
                }
            };

            self.media.active_channel_image_downloads += 1;
            let signals = self.signals.clone();
            let disconnect_rx = self.disconnect_rx.clone();
            let epoch = request.epoch;
            let server_id = request.server_id;
            let channel_id = request.channel_id;
            let remote_path = request.remote_path;
            tokio::task::spawn_local(async move {
                let abort = AbortSignal::new();
                let abort_on_disconnect = abort.clone();
                let download = async {
                    let mut writer = LimitedVecWriter::new(crate::media::MAX_IMAGE_BYTES);
                    match negotiated {
                        NegotiatedImage::Tcp { host, info } => {
                            let options = tsclient_rs::FileTransferOptions {
                                signal: Some(abort.clone()),
                                ..Default::default()
                            };
                            tsclient_rs::download_file_data_with_options(
                                &host,
                                &info,
                                &mut writer,
                                &options,
                            )
                            .await
                            .map_err(|err| {
                                if writer.buf.len() >= crate::media::MAX_IMAGE_BYTES {
                                    SessionError::ImageTooLarge {
                                        max_bytes: crate::media::MAX_IMAGE_BYTES as u64,
                                    }
                                } else {
                                    crate::channel_tools::file_protocol_error(err)
                                }
                            })?;
                        }
                        NegotiatedImage::S3 { info } => {
                            let options = tsclient_rs::S3DownloadDataOptions {
                                seek_position: 0,
                                transfer: tsclient_rs::S3TransferOptions {
                                    http_client: Some(crate::downloads::s3_http_client()),
                                    signal: Some(abort.clone()),
                                    on_progress: None,
                                },
                            };
                            tsclient_rs::download_s3_file_data(&info, &mut writer, &options)
                                .await
                                .map_err(|err| {
                                    if writer.buf.len() >= crate::media::MAX_IMAGE_BYTES {
                                        SessionError::ImageTooLarge {
                                            max_bytes: crate::media::MAX_IMAGE_BYTES as u64,
                                        }
                                    } else {
                                        crate::channel_tools::file_protocol_error(err)
                                    }
                                })?;
                        }
                    }
                    if writer.buf.is_empty() {
                        return Err(SessionError::ImageUnsupportedFormat);
                    }
                    if writer.buf.len() > crate::media::MAX_IMAGE_BYTES {
                        return Err(SessionError::ImageTooLarge {
                            max_bytes: crate::media::MAX_IMAGE_BYTES as u64,
                        });
                    }
                    if !crate::media::is_supported_raster_image(&writer.buf) {
                        return Err(SessionError::ImageUnsupportedFormat);
                    }
                    Ok(writer.buf)
                };
                let result = tokio::select! {
                    biased;
                    _ = wait_for_epoch_change(disconnect_rx, epoch) => {
                        abort_on_disconnect.abort();
                        Err(SessionError::NotConnected)
                    }
                    res = tokio::time::timeout(Duration::from_secs(30), download) => {
                        match res {
                            Ok(outcome) => outcome,
                            Err(_) => {
                                abort_on_disconnect.abort();
                                Err(SessionError::Timeout)
                            }
                        }
                    }
                };
                let _ = signals.send(SessionSignal::ChannelImageDownloaded {
                    epoch,
                    server_id,
                    channel_id,
                    remote_path,
                    result,
                });
            });
        }
    }

    pub(super) async fn handle_channel_image_downloaded(
        &mut self,
        epoch: u64,
        server_id: String,
        channel_id: u64,
        remote_path: String,
        result: Result<Vec<u8>, SessionError>,
    ) {
        if epoch == self.connection_epoch {
            self.media.active_channel_image_downloads =
                self.media.active_channel_image_downloads.saturating_sub(1);
        }
        let key = (epoch, server_id.clone(), channel_id, remote_path.clone());
        if epoch != self.connection_epoch
            || self.active_server_id.as_deref() != Some(server_id.as_str())
        {
            self.finish_channel_image_waiters(&key, Err(SessionError::NotConnected));
            return;
        }
        if let Err(error) = &result {
            log_channel_image_failure("download_channel_image", channel_id, error);
        }
        if let Ok(ref bytes) = result {
            self.media.channel_image_disk.save(
                self.store_path.clone(),
                server_id,
                channel_id,
                remote_path,
                bytes.clone(),
            );
        }
        self.finish_channel_image_waiters(&key, result);
        self.pump_channel_image_downloads().await;
    }

    fn finish_channel_image_waiters(
        &mut self,
        key: &ChannelImageFetchKey,
        result: Result<Vec<u8>, SessionError>,
    ) {
        let Some(waiters) = self.media.in_flight_channel_images.remove(key) else {
            return;
        };
        match result {
            Ok(bytes) => {
                for reply in waiters {
                    let _ = reply.send(Ok(bytes.clone()));
                }
            }
            Err(error) => {
                for reply in waiters {
                    let _ = reply.send(Err(clone_image_error(&error)));
                }
            }
        }
    }

    pub(super) async fn upload_avatar(&mut self, bytes: Vec<u8>) -> Result<(), SessionError> {
        let size = bytes.len();
        let result = self.upload_avatar_inner(bytes).await;
        if let Err(error) = &result {
            tracing::warn!(
                target: "session",
                op = "upload_avatar",
                bytes = size,
                error = %error,
                "avatar upload failed"
            );
        }
        result
    }

    async fn upload_avatar_inner(&mut self, bytes: Vec<u8>) -> Result<(), SessionError> {
        let client = self.connected()?;
        if !crate::media::is_supported_avatar_image(&bytes) {
            return Err(SessionError::AvatarUnsupportedFormat);
        }
        let limit =
            crate::channel_tools::avatar_size_limit(&client, self.directory.channel_tools_mut())
                .await;
        crate::media::validate_avatar_size(bytes.len(), limit)?;
        let uid = self.self_uid(&client).await?;
        let max_size = known_avatar_limit(limit).map(|value| value as usize);
        let md5 = if client.server_capabilities().supports_s3() {
            let options = tsclient_rs::S3AvatarOptions {
                max_size,
                uid: Some(uid.clone()),
                timeout_ms: None,
                transfer: tsclient_rs::S3TransferOptions {
                    http_client: Some(crate::downloads::s3_http_client()),
                    ..Default::default()
                },
            };
            match tsclient_rs::upload_s3_avatar(&client, &bytes, &options).await {
                Ok(md5) => md5,
                Err(error) => {
                    self.emit(SessionEvent::Log {
                        level: "warn".into(),
                        message: format!("S3 avatar upload failed: {error}"),
                    });
                    return Err(classify_avatar_error(error, limit));
                }
            }
        } else {
            let host = {
                let target = self
                    .transfer_target
                    .as_ref()
                    .ok_or(SessionError::NotConnected)?;
                let client_host = client.host();
                let transfer_host = if client_host.is_empty() {
                    target.host.clone()
                } else {
                    client_host
                };
                proto::check_transfer_host(target, &transfer_host)
                    .map_err(|_| SessionError::AvatarUnavailable)?;
                transfer_host
            };
            let options = tsclient_rs::AvatarTransferOptions {
                host: Some(host),
                max_size,
                uid: Some(uid.clone()),
                ..Default::default()
            };
            match tsclient_rs::upload_avatar(&client, &bytes, &options).await {
                Ok(md5) => md5,
                Err(error) => {
                    self.emit(SessionEvent::Log {
                        level: "warn".into(),
                        message: format!("avatar upload failed: {error}"),
                    });
                    return Err(classify_avatar_error(error, limit));
                }
            }
        };
        tracing::info!(
            target: "session",
            bytes = bytes.len(),
            transport = if client.server_capabilities().supports_s3() { "s3" } else { "tcp" },
            "avatar uploaded"
        );
        self.apply_avatar_upload(&uid, md5, bytes);
        Ok(())
    }

    pub(super) async fn delete_avatar(&mut self) -> Result<(), SessionError> {
        let result = self.delete_avatar_inner().await;
        if let Err(error) = &result {
            tracing::warn!(
                target: "session",
                op = "delete_avatar",
                error = %error,
                "avatar delete failed"
            );
        }
        result
    }

    async fn delete_avatar_inner(&mut self) -> Result<(), SessionError> {
        let client = self.connected()?;
        let uid = self.self_uid(&client).await?;
        if client.server_capabilities().supports_s3() {
            let options = tsclient_rs::S3AvatarOptions {
                uid: Some(uid.clone()),
                ..Default::default()
            };
            if let Err(error) = tsclient_rs::remove_s3_avatar(&client, &options).await {
                self.emit(SessionEvent::Log {
                    level: "warn".into(),
                    message: format!("S3 avatar delete failed: {error}"),
                });
                return Err(classify_avatar_error(error, None));
            }
        } else if let Err(error) = tsclient_rs::remove_avatar(&client).await {
            self.emit(SessionEvent::Log {
                level: "warn".into(),
                message: format!("avatar delete failed: {error}"),
            });
            return Err(classify_avatar_error(error, None));
        }
        tracing::info!(
            target: "session",
            transport = if client.server_capabilities().supports_s3() { "s3" } else { "tcp" },
            "avatar deleted"
        );
        self.apply_avatar_delete(&uid);
        Ok(())
    }

    fn self_uid_from_snapshot(&self) -> Option<String> {
        let self_id = self.self_client_id?;
        self.directory.snapshot_client_uid(self_id)
    }

    async fn self_uid(&mut self, client: &Client) -> Result<String, SessionError> {
        let client_uid = client.uid();
        if !client_uid.is_empty() && tsclient_rs::avatar_file_name(&client_uid).is_ok() {
            return Ok(client_uid);
        }
        let Some(self_id) = self.self_client_id else {
            return Err(SessionError::AvatarUnavailable);
        };
        if let Some(uid) = self.directory.snapshot_client_uid(self_id)
            && tsclient_rs::avatar_file_name(&uid).is_ok()
        {
            return Ok(uid);
        }
        let info = match tsclient_rs::get_client_info(client, self_id).await {
            Ok(info) => info,
            Err(error) => {
                self.emit(SessionEvent::Log {
                    level: "warn".into(),
                    message: format!("failed to resolve the avatar client uid: {error}"),
                });
                return Err(SessionError::AvatarUnavailable);
            }
        };
        let uid = info
            .get("client_unique_identifier")
            .cloned()
            .unwrap_or_default();
        if uid.is_empty() || tsclient_rs::avatar_file_name(&uid).is_err() {
            return Err(SessionError::AvatarUnavailable);
        }
        Ok(uid)
    }

    fn apply_avatar_upload(&mut self, uid: &str, md5: String, bytes: Vec<u8>) {
        // 上传已确认成功，负缓存与冷却不应再阻止读取。
        self.media.clear_avatar_failure_state(uid);
        let unchanged = matches!(self.media.avatar_hash(uid), Some(Some(hash)) if hash == &md5);
        if unchanged {
            // 同图重传时 hash 不变，仍要清旧缓存并广播一次让 UI 重新读取新写入的缓存。
            if let Some(server_id) = self.active_server_id.clone() {
                self.media.avatar_disk.remove_uid(
                    self.store_path.clone(),
                    server_id,
                    uid.to_owned(),
                );
            }
            self.media.bump_avatar_revision(uid);
            self.emit_ui_avatar_updated(uid.to_owned());
        } else {
            // 先应用 hash 让 record_avatar_hash 清旧缓存并广播；再入队 save，
            // 磁盘队列顺序为 remove -> save，后续 load_hit 能命中新图。
            self.record_avatar_hash(uid, Some(md5.clone()), true);
        }
        self.media
            .avatar_disk
            .save_self_snapshot(self.store_path.clone(), bytes.clone());
        if let Some(server_id) = self.active_server_id.clone() {
            self.media.avatar_disk.save(
                self.store_path.clone(),
                server_id,
                uid.to_owned(),
                Some(md5),
                bytes,
            );
        }
    }

    fn apply_avatar_delete(&mut self, uid: &str) {
        // 删除结果已由服务器确认，负缓存与冷却不应再阻止后续读取。
        self.media.clear_avatar_failure_state(uid);
        self.media
            .avatar_disk
            .clear_self_snapshot(self.store_path.clone());
        self.record_avatar_hash(uid, None, true);
    }
}

/// 频道文件管理命令失败统一落盘：返回 `Err` 前必记 WARN，前端无法记录。
fn warn_file_op(op: &'static str, channel_id: u64, error: &SessionError) {
    tracing::warn!(target: "session", op, channel_id, error = %error, "channel file operation failed");
}

/// 频道图片失败统一落盘：断线与取消属预期降级记 DEBUG，其余 WARN。
fn log_channel_image_failure(stage: &'static str, channel_id: u64, error: &SessionError) {
    if matches!(
        error,
        SessionError::NotConnected | SessionError::TransferCancelled
    ) {
        tracing::debug!(target: "session", stage, channel_id, error = %error, "channel image request dropped");
    } else {
        tracing::warn!(target: "session", stage, channel_id, error = %error, "channel image request failed");
    }
}

fn known_avatar_limit(limit: Option<i32>) -> Option<u64> {
    match limit {
        Some(value) if value > 0 => Some((value as u64).min(crate::media::MAX_AVATAR_BYTES as u64)),
        _ => None,
    }
}

fn classify_avatar_error(error: tsclient_rs::Error, limit: Option<i32>) -> SessionError {
    if let tsclient_rs::Error::S3Transfer(ref s3_err) = error {
        return match s3_err.status {
            Some(401 | 403) => SessionError::AvatarPermissionDenied,
            Some(413) => SessionError::AvatarTooLarge {
                max_bytes: known_avatar_limit(limit),
            },
            _ => SessionError::AvatarUnavailable,
        };
    }
    match error.error_code() {
        Some(tsclient_rs::ErrorCode::PermissionInvalidSize) => SessionError::AvatarTooLarge {
            max_bytes: known_avatar_limit(limit),
        },
        Some(
            tsclient_rs::ErrorCode::PermissionsClientInsufficient
            | tsclient_rs::ErrorCode::FileInvalidPermissions
            | tsclient_rs::ErrorCode::Permissions,
        ) => SessionError::AvatarPermissionDenied,
        _ => SessionError::AvatarUnavailable,
    }
}

/// 流式 S3 上传的单块读取上限，避免把大文件整份读入内存。
const S3_UPLOAD_CHUNK_BYTES: usize = 64 * 1024;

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

#[derive(Debug)]
struct S3UploadFileError(std::io::Error);

impl std::fmt::Display for S3UploadFileError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{}", self.0)
    }
}

impl std::error::Error for S3UploadFileError {
    fn source(&self) -> Option<&(dyn std::error::Error + 'static)> {
        Some(&self.0)
    }
}

struct S3UploadStream {
    file: tokio::fs::File,
    id: u64,
    expected_size: u64,
    transferred: u64,
    last_emit_bytes: u64,
    last_emit_at: Instant,
    events: broadcast::Sender<SessionEvent>,
    scratch: Vec<u8>,
    finished: bool,
}

impl S3UploadStream {
    fn new(
        file: tokio::fs::File,
        id: u64,
        expected_size: u64,
        events: broadcast::Sender<SessionEvent>,
    ) -> Self {
        Self {
            file,
            id,
            expected_size,
            transferred: 0,
            last_emit_bytes: 0,
            last_emit_at: Instant::now(),
            events,
            scratch: Vec::new(),
            finished: false,
        }
    }

    fn maybe_emit(&mut self) {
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
            total: self.expected_size,
        });
    }
}

impl futures_core::Stream for S3UploadStream {
    type Item = Result<Vec<u8>, S3UploadFileError>;

    fn poll_next(self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<Option<Self::Item>> {
        let this = self.get_mut();
        if this.finished {
            return Poll::Ready(None);
        }
        if this.transferred == this.expected_size {
            let mut probe = [0u8; 1];
            let mut read_buf = ReadBuf::new(&mut probe);
            return match Pin::new(&mut this.file).poll_read(cx, &mut read_buf) {
                Poll::Pending => Poll::Pending,
                Poll::Ready(Err(err)) => {
                    this.finished = true;
                    Poll::Ready(Some(Err(S3UploadFileError(err))))
                }
                Poll::Ready(Ok(())) => {
                    this.finished = true;
                    if !read_buf.filled().is_empty() {
                        Poll::Ready(Some(Err(S3UploadFileError(std::io::Error::new(
                            std::io::ErrorKind::InvalidData,
                            "local file grew beyond the signed S3 upload size",
                        )))))
                    } else {
                        Poll::Ready(None)
                    }
                }
            };
        }

        let remaining = this.expected_size - this.transferred;
        let chunk_cap = if remaining <= S3_UPLOAD_CHUNK_BYTES as u64 {
            // 末块多探读 1 字节，若文件在流式上传途中增大，在提交完 Content-Length 之前立即拦截。
            usize::try_from(remaining)
                .unwrap_or(S3_UPLOAD_CHUNK_BYTES)
                .saturating_add(1)
        } else {
            S3_UPLOAD_CHUNK_BYTES
        };
        if this.scratch.len() != chunk_cap {
            this.scratch.resize(chunk_cap, 0);
        }
        let mut read_buf = ReadBuf::new(&mut this.scratch[..chunk_cap]);
        match Pin::new(&mut this.file).poll_read(cx, &mut read_buf) {
            Poll::Pending => Poll::Pending,
            Poll::Ready(Err(err)) => {
                this.finished = true;
                Poll::Ready(Some(Err(S3UploadFileError(err))))
            }
            Poll::Ready(Ok(())) => {
                let n = read_buf.filled().len();
                if n == 0 {
                    this.finished = true;
                    return Poll::Ready(Some(Err(S3UploadFileError(std::io::Error::new(
                        std::io::ErrorKind::UnexpectedEof,
                        "local file ended before the signed S3 upload size",
                    )))));
                }
                if (n as u64) > remaining {
                    this.finished = true;
                    return Poll::Ready(Some(Err(S3UploadFileError(std::io::Error::new(
                        std::io::ErrorKind::InvalidData,
                        "local file grew beyond the signed S3 upload size",
                    )))));
                }
                this.transferred = this.transferred.saturating_add(n as u64);
                this.maybe_emit();
                Poll::Ready(Some(Ok(this.scratch[..n].to_vec())))
            }
        }
    }
}

fn s3_upload_error(path: &str, err: &reqwest::Error) -> SessionError {
    if err.is_timeout() {
        return SessionError::Transfer(format!("the upload of {path} timed out"));
    }
    let mut source = std::error::Error::source(err);
    while let Some(cause) = source {
        if let Some(file_err) = cause.downcast_ref::<S3UploadFileError>() {
            return SessionError::Transfer(format!(
                "failed to read the local file for {path}: {file_err}"
            ));
        }
        source = cause.source();
    }
    // 绝不直接回显 reqwest::Error 字符串，防止在日志或错误事件中泄漏预签名 URL。
    SessionError::Transfer(format!(
        "the upload of {path} got no answer from the storage"
    ))
}

#[allow(clippy::too_many_arguments)]
pub(super) async fn run_s3_upload(
    client: &reqwest::Client,
    info: &tsclient_rs::S3FileUploadInfo,
    file: tokio::fs::File,
    id: u64,
    events: broadcast::Sender<SessionEvent>,
    epoch: u64,
    disconnect_rx: watch::Receiver<u64>,
    abort: AbortSignal,
) -> Result<Option<String>, SessionError> {
    if abort.is_aborted() {
        return Err(SessionError::TransferCancelled);
    }
    let actual_size = file
        .metadata()
        .await
        .map_err(|err| {
            SessionError::Transfer(format!(
                "failed to read the local file for {}: {err}",
                info.path
            ))
        })?
        .len();
    if actual_size != info.size {
        return Err(SessionError::Transfer(format!(
            "the upload of {} is signed for {} bytes and the file is {} bytes",
            info.path, info.size, actual_size
        )));
    }
    let stream = S3UploadStream::new(file, id, info.size, events.clone());
    let request = client
        .put(&info.url)
        .header(reqwest::header::CONTENT_LENGTH, info.size.to_string())
        .body(reqwest::Body::wrap_stream(stream));
    let response = tokio::select! {
        biased;
        _ = wait_for_epoch_change(disconnect_rx, epoch) => {
            return Err(SessionError::NotConnected);
        }
        () = abort.wait_for_abort() => {
            return Err(SessionError::TransferCancelled);
        }
        res = request.send() => res.map_err(|err| s3_upload_error(&info.path, &err))?,
    };
    if !response.status().is_success() {
        return Err(SessionError::Transfer(format!(
            "storage refused the upload of {} with HTTP {}",
            info.path,
            response.status().as_u16()
        )));
    }
    let etag = response
        .headers()
        .get(reqwest::header::ETAG)
        .and_then(|value| value.to_str().ok())
        .map(ToOwned::to_owned);
    let _ = events.send(SessionEvent::TransferProgress {
        id,
        transferred: info.size,
        total: info.size,
    });
    Ok(etag)
}

#[allow(clippy::too_many_arguments)]
pub(super) async fn run_tcp_upload(
    host: &str,
    info: &tsclient_rs::FileUploadInfo,
    file: tokio::fs::File,
    id: u64,
    events: broadcast::Sender<SessionEvent>,
    epoch: u64,
    disconnect_rx: watch::Receiver<u64>,
    abort: AbortSignal,
) -> Result<(), SessionError> {
    if abort.is_aborted() {
        return Err(SessionError::TransferCancelled);
    }
    let reader = ProgressReader::new(file, id, info.size, events);
    let options = tsclient_rs::FileTransferOptions {
        signal: Some(abort.clone()),
        ..Default::default()
    };
    tokio::select! {
        biased;
        _ = wait_for_epoch_change(disconnect_rx, epoch) => {
            abort.abort();
            Err(SessionError::NotConnected)
        }
        () = abort.wait_for_abort() => Err(SessionError::TransferCancelled),
        res = tsclient_rs::upload_file_data_with_options(host, info, reader, &options) => {
            res.map_err(|err| {
                if abort.is_aborted() {
                    SessionError::TransferCancelled
                } else {
                    crate::channel_tools::file_protocol_error(err)
                }
            })
        }
    }
}

/// 上传进度读取器：每 256KiB 或 200ms 发一次进度。
pub(super) struct ProgressReader {
    inner: tokio::fs::File,
    id: u64,
    total: u64,
    transferred: u64,
    last_emit_bytes: u64,
    last_emit_at: Instant,
    events: broadcast::Sender<SessionEvent>,
}

impl ProgressReader {
    pub(super) fn new(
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

    fn maybe_emit(&mut self) {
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

impl AsyncRead for ProgressReader {
    fn poll_read(
        self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: &mut ReadBuf<'_>,
    ) -> Poll<std::io::Result<()>> {
        let this = self.get_mut();
        let before = buf.filled().len();
        let poll = Pin::new(&mut this.inner).poll_read(cx, buf);
        if let Poll::Ready(Ok(())) = &poll {
            let read = buf.filled().len() - before;
            this.transferred += read as u64;
            this.maybe_emit();
        }
        poll
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::actor::test_support::*;

    const SELF_AVATAR_PNG: [u8; 16] = [
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44,
        0x52,
    ];

    fn install_self_client(actor: &mut Actor, uid: &str) {
        actor.self_client_id = Some(1);
        actor.directory.set_snapshot_for_test(
            Vec::new(),
            vec![ClientView::from(ClientInfo {
                uid: Some(uid.to_string()),
                ..client_info(1, 5, "Self")
            })],
        );
    }

    #[tokio::test]
    async fn active_download_is_cancelled_promptly_on_disconnect() {
        tokio::task::LocalSet::new()
            .run_until(async {
                let mut actor = audio_actor();
                let (reply, rx) = oneshot::channel();
                let info = FileDownloadInfo {
                    client_file_transfer_id: 1,
                    server_file_transfer_id: 1,
                    file_transfer_key: "key".into(),
                    port: 30033,
                    size: 100,
                    seek_position: 0,
                    ip: None,
                };
                actor.finish_server_image(
                    Ok(NegotiatedImage::Tcp {
                        host: "127.0.0.1".into(),
                        info,
                    }),
                    reply,
                );
                // 立即失效
                actor.invalidate_handlers();
                let outcome = tokio::time::timeout(Duration::from_millis(200), rx)
                    .await
                    .expect("should not hang for 20 seconds")
                    .expect("channel not dropped");
                assert!(matches!(
                    outcome,
                    Err(ImageFetchError::Permanent(SessionError::NotConnected))
                ));
            })
            .await;
    }

    #[tokio::test]
    async fn image_queue_is_bounded_and_invalidated_with_the_connection() {
        let mut actor = audio_actor();
        let client = Client::new(
            tsclient_rs::generateIdentity(0),
            "127.0.0.1:9987".into(),
            "test".into(),
            Default::default(),
        );
        actor.client = Some(Arc::new(client));
        actor.transfer_target = Some(ServerTarget {
            host: "127.0.0.1".into(),
            port: 9987,
        });
        let mut replies = Vec::new();
        for _ in 0..32 {
            let (reply, result) = oneshot::channel();
            actor.media.enqueue_image("/avatar_test", reply, 0);
            replies.push(result);
        }
        let (reply, result) = oneshot::channel();
        actor.media.enqueue_image("/avatar_test", reply, 0);
        assert!(matches!(
            result.await.unwrap(),
            Err(ImageFetchError::Transient(ImageTransientReason::QueueFull))
        ));
        actor.invalidate_handlers();
        assert!(actor.media.pending_images.is_empty());
        for result in replies {
            assert!(matches!(
                result.await.unwrap(),
                Err(ImageFetchError::Permanent(SessionError::NotConnected))
            ));
        }
    }

    #[test]
    fn avatar_paths_use_tsclient_rs_for_ts3_and_ts6_uids() {
        let ts3_uid =
            base64::engine::general_purpose::STANDARD.encode((0_u8..20).collect::<Vec<_>>());
        assert_eq!(
            tsclient_rs::avatar_file_name(&ts3_uid).unwrap(),
            "/avatar_aaabacadaeafagahaiajakalamanaoapbabbbcbd"
        );
        let ts6_uid =
            base64::engine::general_purpose::STANDARD.encode((0_u8..32).collect::<Vec<_>>());
        assert_eq!(
            tsclient_rs::avatar_file_name(&ts6_uid).unwrap(),
            "/avatar_aaabacadaeafagahaiajakalamanaoapbabbbcbdbebfbgbhbibjbkblbmbnbobp"
        );
        for invalid in ["", "../avatar", "https://example.com/a.png", "YQ=="] {
            assert!(tsclient_rs::avatar_file_name(invalid).is_err());
        }
    }

    #[tokio::test]
    async fn upload_reader_preserves_exact_payload() {
        use tokio::io::AsyncReadExt;

        let dir = std::env::temp_dir().join("flspeak-transfer-payload-test");
        let path = dir.join("payload.bin");
        let _ = tokio::fs::remove_dir_all(&dir).await;
        tokio::fs::create_dir_all(&dir).await.unwrap();
        tokio::fs::write(&path, b"hello").await.unwrap();

        let file = tokio::fs::File::open(&path).await.unwrap();
        let (events, _) = broadcast::channel(8);
        let mut reader = ProgressReader::new(file, 1, 5, events);
        let mut output = Vec::new();
        reader.read_to_end(&mut output).await.unwrap();

        assert_eq!(output, b"hello");

        let _ = tokio::fs::remove_dir_all(&dir).await;
    }

    #[tokio::test]
    async fn server_icon_cache_dedupes_fetches_and_clears_on_zero_icon_id() {
        tokio::task::LocalSet::new()
            .run_until(async {
                let temp = std::env::temp_dir().join(format!(
                    "flspeak-actor-server-icon-{:x}",
                    rand::random::<u64>()
                ));
                let _ = std::fs::create_dir_all(&temp);
                let mut actor = audio_actor();
                actor.store_path = temp.join("preferences.json");
                let mut events = actor.events.subscribe();
                actor.active_server_id = Some("127.0.0.1:9987".into());

                // 模拟首次收到有效服务器图标 id 触发入队并完成下载
                actor.sync_server_icon("127.0.0.1:9987".into(), Some(12345));
                assert_eq!(
                    actor.media.fetching_server_icon,
                    Some((actor.connection_epoch, "127.0.0.1:9987".into(), 12345))
                );
                assert_eq!(actor.media.pending_images.len(), 1);
                let pending = actor.media.pending_images.pop_front().unwrap();
                assert_eq!(pending.remote_path, "/icon_12345");
                let _ = pending.reply.send(Ok(vec![137, 80, 78, 71]));
                let signal = actor.signal_rx.recv().await.unwrap();
                actor.handle_signal(signal).await;

                assert!(actor.media.fetching_server_icon.is_none());
                assert_eq!(
                    actor.media.icons.server_icon_id("127.0.0.1:9987"),
                    Some(12345)
                );

                // 重复收到相同 icon_id 不重复入队
                actor.sync_server_icon("127.0.0.1:9987".into(), Some(12345));
                assert!(actor.media.pending_images.is_empty());

                // 收到 None 时保留已有缓存
                actor.sync_server_icon("127.0.0.1:9987".into(), None);
                assert!(actor.media.icons.server_icon_id("127.0.0.1:9987").is_some());

                // 收到 Some(0) 时清除缓存并广播清除事件
                actor
                    .handle_signal(SessionSignal::ServerInfoUpdated {
                        epoch: actor.connection_epoch,
                        icon_id: Some(0),
                    })
                    .await;
                assert!(actor.media.icons.server_icon_id("127.0.0.1:9987").is_none());
                assert!(
                    crate::media::IconCache::load(&actor.store_path, &["127.0.0.1:9987"])
                        .is_empty()
                );

                let updates: Vec<(String, Option<Vec<u8>>)> =
                    std::iter::from_fn(|| events.try_recv().ok())
                        .filter_map(|ev| match ev {
                            SessionEvent::ServerIconUpdated { server_id, bytes } => {
                                Some((server_id, bytes))
                            }
                            _ => None,
                        })
                        .collect();
                assert_eq!(
                    updates,
                    vec![
                        ("127.0.0.1:9987".into(), Some(vec![137, 80, 78, 71])),
                        ("127.0.0.1:9987".into(), None),
                    ]
                );
                actor.media.icon_disk.flush().await;

                let _ = std::fs::remove_dir_all(&temp);
            })
            .await;
    }

    #[tokio::test]
    async fn channel_icon_cache_dedupes_in_flight_and_serves_disk_hits_per_server() {
        tokio::task::LocalSet::new()
            .run_until(async {
                let temp = std::env::temp_dir().join(format!(
                    "flspeak-actor-channel-icon-{:x}",
                    rand::random::<u64>()
                ));
                let _ = std::fs::create_dir_all(&temp);
                let mut actor = audio_actor();
                actor.store_path = temp.join("preferences.json");
                actor.active_server_id = Some("a.example:9987".into());

                // 未命中时并发请求同一 (server_id, icon_id) 只入队一次
                let (reply_a, rx_a) = oneshot::channel();
                let (reply_b, rx_b) = oneshot::channel();
                actor.fetch_channel_icon(777, reply_a);
                actor.fetch_channel_icon(777, reply_b);
                let disk_signal = actor.signal_rx.recv().await.unwrap();
                actor.handle_signal(disk_signal).await;
                assert_eq!(actor.media.pending_images.len(), 1);
                let pending = actor.media.pending_images.pop_front().unwrap();
                assert_eq!(pending.remote_path, "/icon_777");
                let _ = pending.reply.send(Ok(vec![1, 2, 3, 4]));
                let signal = actor.signal_rx.recv().await.unwrap();
                actor.handle_signal(signal).await;

                assert_eq!(rx_a.await.unwrap().unwrap(), vec![1, 2, 3, 4]);
                assert_eq!(rx_b.await.unwrap().unwrap(), vec![1, 2, 3, 4]);

                // 同服再次请求经异步磁盘队列直接命中磁盘缓存，不再入队网络拉取
                let (reply_hit, rx_hit) = oneshot::channel();
                actor.fetch_channel_icon(777, reply_hit);
                let hit_signal = actor.signal_rx.recv().await.unwrap();
                actor.handle_signal(hit_signal).await;
                assert!(actor.media.pending_images.is_empty());
                assert_eq!(rx_hit.await.unwrap().unwrap(), vec![1, 2, 3, 4]);

                // 切服后相同 icon_id 不串图，重新入队拉取
                actor.active_server_id = Some("b.example:9987".into());
                let (reply_other, rx_other) = oneshot::channel();
                actor.fetch_channel_icon(777, reply_other);
                let other_disk_signal = actor.signal_rx.recv().await.unwrap();
                actor.handle_signal(other_disk_signal).await;
                assert_eq!(actor.media.pending_images.len(), 1);
                let pending_other = actor.media.pending_images.pop_front().unwrap();
                let _ = pending_other.reply.send(Ok(vec![9, 9, 9]));
                let signal_other = actor.signal_rx.recv().await.unwrap();
                actor.handle_signal(signal_other).await;
                assert_eq!(rx_other.await.unwrap().unwrap(), vec![9, 9, 9]);
                actor.media.icon_disk.flush().await;

                let _ = std::fs::remove_dir_all(&temp);
            })
            .await;
    }

    struct StallFirstFtInit {
        started: Arc<tokio::sync::Notify>,
        calls: Arc<std::sync::atomic::AtomicUsize>,
    }

    impl tsclient_rs::CommandMiddleware for StallFirstFtInit {
        fn wrap(&self, _: TestCommandHandler) -> TestCommandHandler {
            let started = Arc::clone(&self.started);
            let calls = Arc::clone(&self.calls);
            Arc::new(move |command| {
                let started = Arc::clone(&started);
                let calls = Arc::clone(&calls);
                Box::pin(async move {
                    if command.starts_with("ftinitdownload ")
                        && calls.fetch_add(1, Ordering::SeqCst) == 0
                    {
                        started.notify_one();
                        tokio::time::sleep(Duration::from_millis(300)).await;
                    }
                    Err(tsclient_rs::Error::ServerError {
                        id: "2568".into(),
                        server_message: "denied".into(),
                        extra_message: None,
                    })
                })
            })
        }
    }

    #[tokio::test]
    async fn icon_negotiation_requeues_when_preempted_by_control_command() {
        tokio::task::LocalSet::new()
            .run_until(async {
                let started = Arc::new(tokio::sync::Notify::new());
                let calls = Arc::new(std::sync::atomic::AtomicUsize::new(0));
                let client = Client::new(
                    tsclient_rs::generateIdentity(0),
                    "127.0.0.1:9987".into(),
                    "test".into(),
                    tsclient_rs::ClientOptions {
                        command_middleware: vec![Box::new(StallFirstFtInit {
                            started: Arc::clone(&started),
                            calls: Arc::clone(&calls),
                        })],
                        ..Default::default()
                    },
                );
                client.mark_connected();
                let temp = std::env::temp_dir().join(format!(
                    "flspeak-actor-icon-requeue-{:x}",
                    rand::random::<u64>()
                ));
                let _ = std::fs::create_dir_all(&temp);
                let mut actor = audio_actor();
                actor.store_path = temp.join("preferences.json");
                actor.client = Some(Arc::new(client));
                actor.active_server_id = Some("127.0.0.1:9987".into());
                actor.transfer_target = Some(ServerTarget {
                    host: "127.0.0.1".into(),
                    port: 9987,
                });
                let (commands, rx) = mpsc::unbounded_channel();
                let task = tokio::task::spawn_local(async move {
                    actor.run(rx).await;
                });

                let (reply, result) = oneshot::channel();
                commands
                    .send(SessionCommand::FetchIcon {
                        icon_id: 777,
                        reply,
                    })
                    .unwrap();
                started.notified().await;

                // 控制命令抢占后，图标协商被重新入队而不是直接失败。
                let (ptt_reply, ptt_rx) = oneshot::channel();
                commands
                    .send(SessionCommand::SetPttMode {
                        enabled: true,
                        reply: ptt_reply,
                    })
                    .unwrap();
                tokio::time::timeout(Duration::from_millis(100), ptt_rx)
                    .await
                    .unwrap()
                    .unwrap()
                    .unwrap();

                let icon_err = tokio::time::timeout(Duration::from_secs(1), result)
                    .await
                    .unwrap()
                    .unwrap()
                    .unwrap_err();
                assert!(
                    matches!(icon_err, SessionError::Protocol(ref msg) if msg.contains("denied")),
                    "expected second attempt protocol error after requeue, got {icon_err:?}"
                );
                assert_eq!(calls.load(Ordering::SeqCst), 2);

                commands.send(SessionCommand::Shutdown).unwrap();
                task.await.unwrap();
                let _ = std::fs::remove_dir_all(&temp);
            })
            .await;
    }

    #[tokio::test]
    async fn avatar_fetch_skips_transfer_when_hash_is_explicitly_none() {
        tokio::task::LocalSet::new()
            .run_until(async {
                let mut actor = audio_actor();
                actor.active_server_id = Some("a.example:9987".into());
                let ts3_uid = base64::engine::general_purpose::STANDARD.encode([1u8; 20]);
                let ts6_uid = base64::engine::general_purpose::STANDARD.encode([2u8; 32]);

                actor.handle_view_snapshot(
                    Vec::new(),
                    vec![
                        ClientInfo {
                            uid: Some(ts3_uid.clone()),
                            avatar_hash: None,
                            ..client_info(2, 5, "NoAvatar3")
                        },
                        ClientInfo {
                            uid: Some(ts6_uid.clone()),
                            avatar_hash: None,
                            ..client_info(3, 5, "NoAvatar6")
                        },
                    ],
                );

                for uid in [ts3_uid, ts6_uid] {
                    let (reply, rx) = oneshot::channel();
                    actor.fetch_avatar(uid, reply);
                    assert!(actor.media.pending_images.is_empty());
                    assert_eq!(rx.await.unwrap().unwrap(), None);
                }
            })
            .await;
    }

    #[tokio::test]
    async fn avatar_fetch_coalesces_misses_and_serves_disk_hits_for_hashed_and_unhashed_paths() {
        tokio::task::LocalSet::new()
            .run_until(async {
                let temp = std::env::temp_dir().join(format!(
                    "flspeak-actor-avatar-cache-{:x}",
                    rand::random::<u64>()
                ));
                let _ = std::fs::create_dir_all(&temp);
                let mut actor = audio_actor();
                actor.store_path = temp.join("preferences.json");
                actor.active_server_id = Some("a.example:9987".into());

                let ts6_uid = base64::engine::general_purpose::STANDARD.encode([7u8; 32]);
                let fallback_uid = base64::engine::general_purpose::STANDARD.encode([8u8; 20]);

                actor.handle_view_snapshot(
                    Vec::new(),
                    vec![ClientInfo {
                        uid: Some(ts6_uid.clone()),
                        avatar_hash: Some("hash_v1".into()),
                        ..client_info(2, 5, "Ts6Peer")
                    }],
                );

                // 未命中时并发请求合并为一次远程下载，并带 32 字节 UID 路径
                let (reply_a, rx_a) = oneshot::channel();
                let (reply_b, rx_b) = oneshot::channel();
                actor.fetch_avatar(ts6_uid.clone(), reply_a);
                actor.fetch_avatar(ts6_uid.clone(), reply_b);
                actor.media.avatar_disk.flush().await;
                let disk_signal = actor.signal_rx.recv().await.unwrap();
                actor.handle_signal(disk_signal).await;

                assert_eq!(actor.media.pending_images.len(), 1);
                let pending = actor.media.pending_images.pop_front().unwrap();
                assert_eq!(
                    pending.remote_path,
                    tsclient_rs::avatar_file_name(&ts6_uid).unwrap()
                );
                let _ = pending.reply.send(Ok(vec![10, 20, 30]));
                let fetched_signal = actor.signal_rx.recv().await.unwrap();
                actor.handle_signal(fetched_signal).await;
                actor.media.avatar_disk.flush().await;

                assert_eq!(rx_a.await.unwrap().unwrap(), Some(vec![10, 20, 30]));
                assert_eq!(rx_b.await.unwrap().unwrap(), Some(vec![10, 20, 30]));

                // 同服再次请求直接命中磁盘缓存，不再发起传输
                let (reply_hit, rx_hit) = oneshot::channel();
                actor.fetch_avatar(ts6_uid.clone(), reply_hit);
                actor.media.avatar_disk.flush().await;
                let hit_signal = actor.signal_rx.recv().await.unwrap();
                actor.handle_signal(hit_signal).await;
                assert!(actor.media.pending_images.is_empty());
                assert_eq!(rx_hit.await.unwrap().unwrap(), Some(vec![10, 20, 30]));

                // 未知 hash 时退回无 hash 路径落盘并命中
                let (reply_fb, rx_fb) = oneshot::channel();
                actor.fetch_avatar(fallback_uid.clone(), reply_fb);
                actor.media.avatar_disk.flush().await;
                let fb_disk_signal = actor.signal_rx.recv().await.unwrap();
                actor.handle_signal(fb_disk_signal).await;
                let fb_pending = actor.media.pending_images.pop_front().unwrap();
                let _ = fb_pending.reply.send(Ok(vec![55, 66]));
                let fb_fetched = actor.signal_rx.recv().await.unwrap();
                actor.handle_signal(fb_fetched).await;
                actor.media.avatar_disk.flush().await;
                assert_eq!(rx_fb.await.unwrap().unwrap(), Some(vec![55, 66]));
                assert_eq!(
                    crate::media::load_avatar_hit(
                        &actor.store_path,
                        "a.example:9987",
                        &fallback_uid,
                        None
                    ),
                    Some(vec![55, 66])
                );

                let _ = std::fs::remove_dir_all(&temp);
            })
            .await;
    }

    #[tokio::test]
    async fn avatar_hash_changes_invalidate_disk_cache_and_emit_events() {
        tokio::task::LocalSet::new()
            .run_until(async {
                let temp = std::env::temp_dir().join(format!(
                    "flspeak-actor-avatar-events-{:x}",
                    rand::random::<u64>()
                ));
                let _ = std::fs::create_dir_all(&temp);
                let mut actor = audio_actor();
                actor.store_path = temp.join("preferences.json");
                actor.active_server_id = Some("a.example:9987".into());
                let mut events = actor.events.subscribe();

                let uid = base64::engine::general_purpose::STANDARD.encode([3u8; 20]);
                crate::media::save_avatar(
                    &actor.store_path,
                    "a.example:9987",
                    &uid,
                    Some("h1"),
                    &[1],
                )
                .unwrap();

                let drain_avatar_updates =
                    |rx: &mut broadcast::Receiver<SessionEvent>| -> Vec<String> {
                        std::iter::from_fn(|| rx.try_recv().ok())
                            .filter_map(|event| match event {
                                SessionEvent::AvatarUpdated { uid } => Some(uid),
                                _ => None,
                            })
                            .collect()
                    };

                // 1. 首次快照建立已知 hash，不误触发 AvatarUpdated
                actor.handle_view_snapshot(
                    Vec::new(),
                    vec![ClientInfo {
                        uid: Some(uid.clone()),
                        avatar_hash: Some("h1".into()),
                        ..client_info(2, 5, "Alice")
                    }],
                );
                assert!(drain_avatar_updates(&mut events).is_empty());

                // 2. 仅昵称变化（Patch::Unchanged 以及同值 Patch::Set("h1")）均不清理缓存、不触发事件
                actor
                    .handle_signal(SessionSignal::ClientUpdated {
                        epoch: actor.connection_epoch,
                        event: Box::new(tsclient_rs::ClientUpdatedEvent {
                            id: 2,
                            changes: tsclient_rs::ClientChanges {
                                nickname: Some("Alice2".into()),
                                avatar_hash: tsclient_rs::Patch::Unchanged,
                                ..Default::default()
                            },
                            current: Some(ClientInfo {
                                uid: Some(uid.clone()),
                                avatar_hash: Some("h1".into()),
                                ..client_info(2, 5, "Alice2")
                            }),
                            invoker_id: 0,
                            invoker_name: String::new(),
                            invoker_uid: String::new(),
                        }),
                    })
                    .await;
                actor
                    .handle_signal(SessionSignal::ClientUpdated {
                        epoch: actor.connection_epoch,
                        event: Box::new(tsclient_rs::ClientUpdatedEvent {
                            id: 2,
                            changes: tsclient_rs::ClientChanges {
                                avatar_hash: tsclient_rs::Patch::Set("h1".into()),
                                ..Default::default()
                            },
                            current: Some(ClientInfo {
                                uid: Some(uid.clone()),
                                avatar_hash: Some("h1".into()),
                                ..client_info(2, 5, "Alice2")
                            }),
                            invoker_id: 0,
                            invoker_name: String::new(),
                            invoker_uid: String::new(),
                        }),
                    })
                    .await;
                assert!(drain_avatar_updates(&mut events).is_empty());
                assert_eq!(
                    crate::media::load_avatar_hit(
                        &actor.store_path,
                        "a.example:9987",
                        &uid,
                        Some("h1")
                    ),
                    Some(vec![1])
                );

                // 3. hash 从 h1 变为 h2：清理旧磁盘缓存并广播 AvatarUpdated
                actor
                    .handle_signal(SessionSignal::ClientUpdated {
                        epoch: actor.connection_epoch,
                        event: Box::new(tsclient_rs::ClientUpdatedEvent {
                            id: 2,
                            changes: tsclient_rs::ClientChanges {
                                avatar_hash: tsclient_rs::Patch::Set("h2".into()),
                                ..Default::default()
                            },
                            current: Some(ClientInfo {
                                uid: Some(uid.clone()),
                                avatar_hash: Some("h2".into()),
                                ..client_info(2, 5, "Alice2")
                            }),
                            invoker_id: 0,
                            invoker_name: String::new(),
                            invoker_uid: String::new(),
                        }),
                    })
                    .await;
                actor.media.avatar_disk.flush().await;
                assert_eq!(drain_avatar_updates(&mut events), vec![uid.clone()]);
                assert_eq!(
                    crate::media::load_avatar_hit(
                        &actor.store_path,
                        "a.example:9987",
                        &uid,
                        Some("h1")
                    ),
                    None
                );

                // 4. 写入新 h2 后通过 ClientUpdated(Patch::Clear) 清空为 None：清理 h2 磁盘缓存并广播 AvatarUpdated
                crate::media::save_avatar(
                    &actor.store_path,
                    "a.example:9987",
                    &uid,
                    Some("h2"),
                    &[2],
                )
                .unwrap();
                actor
                    .handle_signal(SessionSignal::ClientUpdated {
                        epoch: actor.connection_epoch,
                        event: Box::new(tsclient_rs::ClientUpdatedEvent {
                            id: 2,
                            changes: tsclient_rs::ClientChanges {
                                avatar_hash: tsclient_rs::Patch::Clear,
                                ..Default::default()
                            },
                            current: Some(ClientInfo {
                                uid: Some(uid.clone()),
                                avatar_hash: None,
                                ..client_info(2, 5, "Alice2")
                            }),
                            invoker_id: 0,
                            invoker_name: String::new(),
                            invoker_uid: String::new(),
                        }),
                    })
                    .await;
                actor.media.avatar_disk.flush().await;
                assert_eq!(drain_avatar_updates(&mut events), vec![uid.clone()]);
                assert_eq!(
                    crate::media::load_avatar_hit(
                        &actor.store_path,
                        "a.example:9987",
                        &uid,
                        Some("h2")
                    ),
                    None
                );

                // 5. ClientJoined 从 None 新增为 h3：触发 AvatarUpdated
                actor
                    .handle_signal(SessionSignal::ClientJoined {
                        epoch: actor.connection_epoch,
                        client: ClientView::from(ClientInfo {
                            uid: Some(uid.clone()),
                            avatar_hash: Some("h3".into()),
                            ..client_info(9, 5, "Alice")
                        }),
                        avatar_hash: Some("h3".into()),
                    })
                    .await;
                assert_eq!(drain_avatar_updates(&mut events), vec![uid]);

                let _ = std::fs::remove_dir_all(&temp);
            })
            .await;
    }

    #[tokio::test]
    async fn avatar_join_records_flag_and_hash_join_emits() {
        let mut actor = audio_actor();
        let mut events = actor.events.subscribe();

        let unknown_uid = "KqXRNkJgnzjGFbp0GTCPJN1ODJY=";
        actor.sync_avatar_hash_from_join(unknown_uid, None);
        assert_eq!(actor.media.avatar_hashes.get(unknown_uid), Some(&None));
        assert!(events.try_recv().is_err());

        actor.sync_avatar_hash_from_join("hashed-uid", Some("hash".into()));
        assert_eq!(
            actor.media.avatar_hashes.get("hashed-uid"),
            Some(&Some("hash".into()))
        );
        assert!(matches!(
            events.try_recv(),
            Ok(SessionEvent::AvatarUpdated { uid }) if uid == "hashed-uid"
        ));
    }

    #[tokio::test]
    async fn avatar_upload_preseed_writes_new_hash_and_same_hash_echo_is_noop() {
        tokio::task::LocalSet::new()
            .run_until(async {
                let temp = std::env::temp_dir().join(format!(
                    "flspeak-actor-avatar-upload-{:x}",
                    rand::random::<u64>()
                ));
                let _ = std::fs::create_dir_all(&temp);
                let mut actor = audio_actor();
                actor.store_path = temp.join("preferences.json");
                actor.active_server_id = Some("a.example:9987".into());
                let mut events = actor.events.subscribe();
                let uid = "avatar-uid";
                let md5 = "0123456789abcdef0123456789abcdef";
                actor.media.avatar_negative_cache.insert(uid.to_string());

                actor.apply_avatar_upload(uid, md5.into(), vec![7, 8, 9]);
                actor.media.avatar_disk.flush().await;
                assert!(!actor.media.avatar_negative_cache.contains(uid));

                assert_eq!(
                    crate::media::load_avatar_hit(
                        &actor.store_path,
                        "a.example:9987",
                        uid,
                        Some(md5)
                    ),
                    Some(vec![7, 8, 9])
                );
                assert!(matches!(
                    events.try_recv(),
                    Ok(SessionEvent::AvatarUpdated { uid: ref updated }) if updated == uid
                ));

                // 服务器回显相同 hash：不重复广播，也不删除刚写入的缓存
                actor.record_avatar_hash(uid, Some(md5.into()), true);
                actor.media.avatar_disk.flush().await;
                assert!(events.try_recv().is_err());
                assert_eq!(
                    crate::media::load_avatar_hit(
                        &actor.store_path,
                        "a.example:9987",
                        uid,
                        Some(md5)
                    ),
                    Some(vec![7, 8, 9])
                );

                // 显式重传同一张图仍刷新一次 UI
                actor.apply_avatar_upload(uid, md5.into(), vec![7, 8, 9]);
                actor.media.avatar_disk.flush().await;
                assert!(matches!(
                    events.try_recv(),
                    Ok(SessionEvent::AvatarUpdated { uid: ref updated }) if updated == uid
                ));

                let _ = std::fs::remove_dir_all(&temp);
            })
            .await;
    }

    #[tokio::test]
    async fn avatar_upload_preseed_is_visible_to_the_next_disk_load() {
        tokio::task::LocalSet::new()
            .run_until(async {
                let temp = std::env::temp_dir().join(format!(
                    "flspeak-actor-avatar-order-{:x}",
                    rand::random::<u64>()
                ));
                let _ = std::fs::create_dir_all(&temp);
                let mut actor = audio_actor();
                actor.store_path = temp.join("preferences.json");
                actor.active_server_id = Some("a.example:9987".into());
                let uid = "avatar-uid";
                let md5 = "0123456789abcdef0123456789abcdef";

                actor.apply_avatar_upload(uid, md5.into(), vec![1, 2, 3]);

                // 不等待 flush：remove -> save 必须排在这次 load 之前。
                let (tx, rx) = oneshot::channel();
                actor.media.avatar_disk.load_hit(
                    actor.store_path.clone(),
                    "a.example:9987".into(),
                    uid.into(),
                    Some(md5.into()),
                    move |bytes| {
                        let _ = tx.send(bytes);
                    },
                );
                assert_eq!(rx.await.unwrap(), Some(vec![1, 2, 3]));

                let _ = std::fs::remove_dir_all(&temp);
            })
            .await;
    }

    #[tokio::test]
    async fn avatar_delete_preseed_clears_cache_and_is_idempotent() {
        tokio::task::LocalSet::new()
            .run_until(async {
                let temp = std::env::temp_dir().join(format!(
                    "flspeak-actor-avatar-delete-{:x}",
                    rand::random::<u64>()
                ));
                let _ = std::fs::create_dir_all(&temp);
                let mut actor = audio_actor();
                actor.store_path = temp.join("preferences.json");
                actor.active_server_id = Some("a.example:9987".into());
                let mut events = actor.events.subscribe();
                let uid = "avatar-uid";
                let md5 = "0123456789abcdef0123456789abcdef";

                actor.apply_avatar_upload(uid, md5.into(), vec![4, 5]);
                actor.media.avatar_disk.flush().await;
                let _ = events.try_recv();
                actor.media.avatar_negative_cache.insert(uid.to_string());

                actor.apply_avatar_delete(uid);
                actor.media.avatar_disk.flush().await;
                assert!(matches!(
                    events.try_recv(),
                    Ok(SessionEvent::AvatarUpdated { uid: ref updated }) if updated == uid
                ));
                assert!(!actor.media.avatar_negative_cache.contains(uid));
                assert_eq!(
                    crate::media::load_avatar_hit(
                        &actor.store_path,
                        "a.example:9987",
                        uid,
                        Some(md5)
                    ),
                    None
                );

                actor.apply_avatar_delete(uid);
                actor.media.avatar_disk.flush().await;
                assert!(events.try_recv().is_err());

                let _ = std::fs::remove_dir_all(&temp);
            })
            .await;
    }

    #[tokio::test]
    async fn self_avatar_upload_saves_snapshot_and_delete_clears_it() {
        tokio::task::LocalSet::new()
            .run_until(async {
                let temp = std::env::temp_dir().join(format!(
                    "flspeak-actor-self-avatar-upload-{:x}",
                    rand::random::<u64>()
                ));
                let _ = std::fs::create_dir_all(&temp);
                let mut actor = audio_actor();
                actor.store_path = temp.join("preferences.json");
                actor.active_server_id = Some("a.example:9987".into());
                let uid = "self-avatar-uid";

                actor.apply_avatar_upload(
                    uid,
                    "0123456789abcdef0123456789abcdef".into(),
                    SELF_AVATAR_PNG.to_vec(),
                );
                actor.media.avatar_disk.flush().await;
                assert_eq!(
                    crate::media::load_self_avatar_snapshot(&actor.store_path),
                    Some(SELF_AVATAR_PNG.to_vec())
                );

                actor.apply_avatar_delete(uid);
                actor.media.avatar_disk.flush().await;
                assert_eq!(
                    crate::media::load_self_avatar_snapshot(&actor.store_path),
                    None
                );

                let _ = std::fs::remove_dir_all(&temp);
            })
            .await;
    }

    #[tokio::test]
    async fn fetched_self_avatar_updates_snapshot_and_disconnect_keeps_it() {
        tokio::task::LocalSet::new()
            .run_until(async {
                let temp = std::env::temp_dir().join(format!(
                    "flspeak-actor-self-avatar-fetch-{:x}",
                    rand::random::<u64>()
                ));
                let _ = std::fs::create_dir_all(&temp);
                let mut actor = audio_actor();
                actor.store_path = temp.join("preferences.json");
                actor.active_server_id = Some("a.example:9987".into());
                let uid = "self-avatar-uid";
                install_self_client(&mut actor, uid);

                let (reply, rx) = oneshot::channel();
                actor.media.in_flight_avatars.insert(
                    (
                        actor.connection_epoch,
                        "a.example:9987".into(),
                        uid.into(),
                        0,
                    ),
                    vec![reply],
                );
                actor.handle_avatar_fetched(AvatarFetchOutcome {
                    epoch: actor.connection_epoch,
                    server_id: "a.example:9987".into(),
                    uid: uid.into(),
                    revision: 0,
                    avatar_hash: Some("h1".into()),
                    remote_path: "/avatar_self".into(),
                    attempt: 0,
                    result: Ok(SELF_AVATAR_PNG.to_vec()),
                });
                actor.media.avatar_disk.flush().await;
                assert_eq!(rx.await.unwrap().unwrap(), Some(SELF_AVATAR_PNG.to_vec()));
                assert_eq!(
                    crate::media::load_self_avatar_snapshot(&actor.store_path),
                    Some(SELF_AVATAR_PNG.to_vec())
                );

                actor.media.reset_avatar_session_state();
                actor.media.avatar_disk.flush().await;
                assert_eq!(
                    crate::media::load_self_avatar_snapshot(&actor.store_path),
                    Some(SELF_AVATAR_PNG.to_vec())
                );

                let _ = std::fs::remove_dir_all(&temp);
            })
            .await;
    }

    #[tokio::test]
    async fn self_avatar_disk_hit_writes_snapshot_and_missing_fetch_keeps_it() {
        tokio::task::LocalSet::new()
            .run_until(async {
                let temp = std::env::temp_dir().join(format!(
                    "flspeak-actor-self-avatar-hit-{:x}",
                    rand::random::<u64>()
                ));
                let _ = std::fs::create_dir_all(&temp);
                let mut actor = audio_actor();
                actor.store_path = temp.join("preferences.json");
                actor.active_server_id = Some("a.example:9987".into());
                let uid = "self-avatar-uid";
                install_self_client(&mut actor, uid);

                let (reply, rx) = oneshot::channel();
                actor.media.in_flight_avatars.insert(
                    (
                        actor.connection_epoch,
                        "a.example:9987".into(),
                        uid.into(),
                        0,
                    ),
                    vec![reply],
                );
                actor.handle_avatar_disk_loaded(AvatarDiskLoad {
                    epoch: actor.connection_epoch,
                    server_id: "a.example:9987".into(),
                    uid: uid.into(),
                    revision: 0,
                    avatar_hash: Some("h1".into()),
                    remote_path: "/avatar_self".into(),
                    bytes: Some(SELF_AVATAR_PNG.to_vec()),
                });
                actor.media.avatar_disk.flush().await;
                assert_eq!(rx.await.unwrap().unwrap(), Some(SELF_AVATAR_PNG.to_vec()));
                assert_eq!(
                    crate::media::load_self_avatar_snapshot(&actor.store_path),
                    Some(SELF_AVATAR_PNG.to_vec())
                );

                let (reply, rx) = oneshot::channel();
                actor.media.in_flight_avatars.insert(
                    (
                        actor.connection_epoch,
                        "a.example:9987".into(),
                        uid.into(),
                        0,
                    ),
                    vec![reply],
                );
                actor.handle_avatar_fetched(AvatarFetchOutcome {
                    epoch: actor.connection_epoch,
                    server_id: "a.example:9987".into(),
                    uid: uid.into(),
                    revision: 0,
                    avatar_hash: Some("h1".into()),
                    remote_path: "/avatar_self".into(),
                    attempt: 0,
                    result: Err(ImageFetchError::NotFound("gone".into())),
                });
                actor.media.avatar_disk.flush().await;
                assert!(rx.await.unwrap().unwrap().is_none());
                assert_eq!(
                    crate::media::load_self_avatar_snapshot(&actor.store_path),
                    Some(SELF_AVATAR_PNG.to_vec())
                );

                let _ = std::fs::remove_dir_all(&temp);
            })
            .await;
    }

    #[test]
    fn avatar_error_codes_map_to_typed_session_errors() {
        let server_error = |id: &str| tsclient_rs::Error::ServerError {
            id: id.to_string(),
            server_message: "refused".to_string(),
            extra_message: None,
        };

        assert!(matches!(
            classify_avatar_error(server_error("2565"), Some(200_000)),
            SessionError::AvatarTooLarge {
                max_bytes: Some(200_000)
            }
        ));
        assert!(matches!(
            classify_avatar_error(server_error("2565"), None),
            SessionError::AvatarTooLarge { max_bytes: None }
        ));
        for id in ["2568", "2049", "2572"] {
            assert!(matches!(
                classify_avatar_error(server_error(id), None),
                SessionError::AvatarPermissionDenied
            ));
        }
        assert!(matches!(
            classify_avatar_error(server_error("524"), None),
            SessionError::AvatarUnavailable
        ));
    }

    struct AvatarErrorMiddleware {
        code: Arc<std::sync::Mutex<Option<String>>>,
        calls: Arc<std::sync::atomic::AtomicUsize>,
    }

    impl tsclient_rs::CommandMiddleware for AvatarErrorMiddleware {
        fn wrap(&self, _: TestCommandHandler) -> TestCommandHandler {
            let code = Arc::clone(&self.code);
            let calls = Arc::clone(&self.calls);
            Arc::new(move |command| {
                let code = Arc::clone(&code);
                let calls = Arc::clone(&calls);
                Box::pin(async move {
                    if command.starts_with("ftinitdownload ") {
                        calls.fetch_add(1, Ordering::SeqCst);
                        let error_id = code.lock().unwrap().clone();
                        return match error_id {
                            Some(id) => Err(tsclient_rs::Error::ServerError {
                                id,
                                server_message: "server failure".into(),
                                extra_message: None,
                            }),
                            None => Err(tsclient_rs::Error::CommandTimeout {
                                command: "ftinitdownload".into(),
                            }),
                        };
                    }
                    Ok(())
                })
            })
        }
    }

    #[tokio::test]
    async fn avatar_negative_cache_classifies_errors_and_clears_on_update_or_reconnect() {
        tokio::task::LocalSet::new()
            .run_until(async {
                let temp = std::env::temp_dir().join(format!(
                    "flspeak-actor-avatar-neg-{:x}",
                    rand::random::<u64>()
                ));
                let _ = std::fs::create_dir_all(&temp);
                let code = Arc::new(std::sync::Mutex::new(Some("2051".to_string())));
                let calls = Arc::new(std::sync::atomic::AtomicUsize::new(0));
                let client = Client::new(
                    tsclient_rs::generateIdentity(0),
                    "127.0.0.1:9987".into(),
                    "test".into(),
                    tsclient_rs::ClientOptions {
                        command_middleware: vec![Box::new(AvatarErrorMiddleware {
                            code: Arc::clone(&code),
                            calls: Arc::clone(&calls),
                        })],
                        ..Default::default()
                    },
                );
                client.mark_connected();

                let mut actor = audio_actor();
                actor.store_path = temp.join("preferences.json");
                actor.active_server_id = Some("127.0.0.1:9987".into());
                actor.client = Some(Arc::new(client));
                actor.transfer_target = Some(ServerTarget {
                    host: "127.0.0.1".into(),
                    port: 9987,
                });

                let (commands, rx) = mpsc::unbounded_channel();
                let task = tokio::task::spawn_local(async move {
                    actor.run(rx).await;
                });

                let uid_not_found = base64::engine::general_purpose::STANDARD.encode([10u8; 20]);
                let uid_invalid_path = base64::engine::general_purpose::STANDARD.encode([11u8; 20]);
                let uid_perm = base64::engine::general_purpose::STANDARD.encode([12u8; 32]);
                let uid_file_perm = base64::engine::general_purpose::STANDARD.encode([14u8; 20]);
                let uid_generic_perm = base64::engine::general_purpose::STANDARD.encode([15u8; 20]);
                let uid_transient = base64::engine::general_purpose::STANDARD.encode([13u8; 20]);

                // 2051 (FileNotFound) 命中负缓存并返回 Ok(None)
                let (reply, res) = oneshot::channel();
                commands
                    .send(SessionCommand::FetchAvatar {
                        uid: uid_not_found.clone(),
                        reply,
                    })
                    .unwrap();
                assert_eq!(res.await.unwrap().unwrap(), None);
                assert_eq!(calls.load(Ordering::SeqCst), 1);

                // 二次拉取命中内存负缓存，不发起任何 ftinitdownload
                let (reply, res) = oneshot::channel();
                commands
                    .send(SessionCommand::FetchAvatar {
                        uid: uid_not_found.clone(),
                        reply,
                    })
                    .unwrap();
                assert_eq!(res.await.unwrap().unwrap(), None);
                assert_eq!(calls.load(Ordering::SeqCst), 1);

                // 2054 (FileInvalidPath) 与 2568 (PermissionsClientInsufficient) 同样进入负缓存
                *code.lock().unwrap() = Some("2054".into());
                let (reply, res) = oneshot::channel();
                commands
                    .send(SessionCommand::FetchAvatar {
                        uid: uid_invalid_path.clone(),
                        reply,
                    })
                    .unwrap();
                assert_eq!(res.await.unwrap().unwrap(), None);
                assert_eq!(calls.load(Ordering::SeqCst), 2);

                *code.lock().unwrap() = Some("2568".into());
                let (reply, res) = oneshot::channel();
                commands
                    .send(SessionCommand::FetchAvatar {
                        uid: uid_perm.clone(),
                        reply,
                    })
                    .unwrap();
                assert_eq!(res.await.unwrap().unwrap(), None);
                assert_eq!(calls.load(Ordering::SeqCst), 3);

                *code.lock().unwrap() = Some("2049".into());
                let (reply, res) = oneshot::channel();
                commands
                    .send(SessionCommand::FetchAvatar {
                        uid: uid_file_perm.clone(),
                        reply,
                    })
                    .unwrap();
                assert_eq!(res.await.unwrap().unwrap(), None);
                assert_eq!(calls.load(Ordering::SeqCst), 4);

                *code.lock().unwrap() = Some("2572".into());
                let (reply, res) = oneshot::channel();
                commands
                    .send(SessionCommand::FetchAvatar {
                        uid: uid_generic_perm.clone(),
                        reply,
                    })
                    .unwrap();
                assert_eq!(res.await.unwrap().unwrap(), None);
                assert_eq!(calls.load(Ordering::SeqCst), 5);

                // 瞬态超时错误不进入负缓存，向调用方返回 Err 并受服务端/Actor 30 秒冷却保护。
                *code.lock().unwrap() = None;
                let (reply, res) = oneshot::channel();
                commands
                    .send(SessionCommand::FetchAvatar {
                        uid: uid_transient.clone(),
                        reply,
                    })
                    .unwrap();
                assert!(matches!(res.await.unwrap(), Err(SessionError::Timeout)));
                assert_eq!(calls.load(Ordering::SeqCst), 6);

                let (reply, res) = oneshot::channel();
                commands
                    .send(SessionCommand::FetchAvatar {
                        uid: uid_transient.clone(),
                        reply,
                    })
                    .unwrap();
                assert!(matches!(res.await.unwrap(), Err(SessionError::Timeout)));
                assert_eq!(calls.load(Ordering::SeqCst), 6);

                // 不应落盘任何负缓存文件
                assert!(!temp.join("avatars").exists());

                // 收到 avatar_hash 更新后，负缓存被清除并广播 AvatarUpdated
                commands.send(SessionCommand::Shutdown).unwrap();
                task.await.unwrap();

                // 用独立 Actor 验证更新事件与重连清除负缓存
                let mut actor = audio_actor();
                actor.active_server_id = Some("127.0.0.1:9987".into());
                let mut events = actor.events.subscribe();
                actor
                    .media
                    .avatar_negative_cache
                    .insert(uid_not_found.clone());
                actor.media.avatar_negative_cache.insert(uid_perm.clone());

                actor
                    .handle_signal(SessionSignal::ClientUpdated {
                        epoch: actor.connection_epoch,
                        event: Box::new(tsclient_rs::ClientUpdatedEvent {
                            id: 4,
                            changes: tsclient_rs::ClientChanges {
                                avatar_hash: tsclient_rs::Patch::Set("fresh_hash".into()),
                                ..Default::default()
                            },
                            current: Some(ClientInfo {
                                uid: Some(uid_not_found.clone()),
                                avatar_hash: Some("fresh_hash".into()),
                                ..client_info(4, 5, "Peer4")
                            }),
                            invoker_id: 0,
                            invoker_name: String::new(),
                            invoker_uid: String::new(),
                        }),
                    })
                    .await;
                assert!(!actor.media.avatar_negative_cache.contains(&uid_not_found));
                assert!(actor.media.avatar_negative_cache.contains(&uid_perm));
                assert!(matches!(
                    events.try_recv(),
                    Ok(SessionEvent::AvatarUpdated { uid: ref updated }) if updated == &uid_not_found
                ));

                // 重连失效清理全部会话级负缓存与状态
                actor.invalidate_handlers();
                assert!(actor.media.avatar_negative_cache.is_empty());
                assert!(actor.media.avatar_cooldowns.is_empty());
                assert!(actor.media.avatar_hashes.is_empty());

                let _ = std::fs::remove_dir_all(&temp);
            })
            .await;
    }

    #[test]
    fn channel_icon_retry_delay_classifies_transient_vs_permanent_and_enforces_cap() {
        for attempt in 0..MAX_CHANNEL_ICON_RETRIES {
            let expected = CHANNEL_ICON_RETRY_STEP * u32::from(attempt + 1);
            assert_eq!(
                channel_icon_retry_delay(
                    attempt,
                    &ImageFetchError::Transient(ImageTransientReason::QueueFull)
                ),
                Some(expected)
            );
            assert_eq!(
                channel_icon_retry_delay(
                    attempt,
                    &ImageFetchError::Transient(ImageTransientReason::Interrupted)
                ),
                Some(expected)
            );
            assert_eq!(
                channel_icon_retry_delay(
                    attempt,
                    &ImageFetchError::Transient(ImageTransientReason::ServerBusy("flood".into()))
                ),
                Some(expected)
            );
        }
        assert_eq!(
            channel_icon_retry_delay(
                MAX_CHANNEL_ICON_RETRIES,
                &ImageFetchError::Transient(ImageTransientReason::QueueFull)
            ),
            None
        );
        assert_eq!(
            channel_icon_retry_delay(
                0,
                &ImageFetchError::Transient(ImageTransientReason::Timeout)
            ),
            None
        );
        assert_eq!(
            channel_icon_retry_delay(0, &ImageFetchError::NotFound("missing".into())),
            None
        );
        assert_eq!(
            channel_icon_retry_delay(0, &ImageFetchError::PermissionDenied("denied".into())),
            None
        );
        assert_eq!(
            channel_icon_retry_delay(
                0,
                &ImageFetchError::Permanent(SessionError::Transfer("truncated".into()))
            ),
            None
        );
    }

    #[tokio::test]
    async fn channel_icon_retries_transient_errors_with_linear_backoff_and_stops_on_permanent_or_cap()
     {
        tokio::task::LocalSet::new()
            .run_until(async {
                let temp = std::env::temp_dir().join(format!(
                    "flspeak-actor-icon-backoff-{:x}",
                    rand::random::<u64>()
                ));
                let _ = std::fs::create_dir_all(&temp);
                let mut actor = audio_actor();
                actor.store_path = temp.join("preferences.json");
                actor.active_server_id = Some("a.example:9987".into());

                // 1. Transient queue-full error schedules attempt 1 after 300ms backoff and then succeeds.
                let (reply, mut rx) = oneshot::channel();
                actor.fetch_channel_icon(101, reply);
                let disk_signal = actor.signal_rx.recv().await.unwrap();
                actor.handle_signal(disk_signal).await;
                let pending = actor.media.pending_images.pop_front().unwrap();
                let _ = pending.reply.send(Err(ImageFetchError::Transient(
                    ImageTransientReason::QueueFull,
                )));
                let signal = actor.signal_rx.recv().await.unwrap();
                actor.handle_signal(signal).await;
                assert!(actor.media.pending_images.is_empty());
                assert!(rx.try_recv().is_err());

                let retry_signal =
                    tokio::time::timeout(Duration::from_millis(800), actor.signal_rx.recv())
                        .await
                        .unwrap()
                        .unwrap();
                assert!(matches!(
                    retry_signal,
                    SessionSignal::RetryChannelIcon {
                        icon_id: 101,
                        attempt: 1,
                        ..
                    }
                ));
                actor.handle_signal(retry_signal).await;
                let pending = actor.media.pending_images.pop_front().unwrap();
                let _ = pending.reply.send(Ok(vec![7, 7, 7]));
                let signal = actor.signal_rx.recv().await.unwrap();
                actor.handle_signal(signal).await;
                assert_eq!(rx.await.unwrap().unwrap(), vec![7, 7, 7]);

                // 2. Permanent errors fail immediately without scheduling retries.
                let (reply_perm, rx_perm) = oneshot::channel();
                actor.fetch_channel_icon(202, reply_perm);
                let disk_signal_perm = actor.signal_rx.recv().await.unwrap();
                actor.handle_signal(disk_signal_perm).await;
                let pending = actor.media.pending_images.pop_front().unwrap();
                let _ = pending
                    .reply
                    .send(Err(ImageFetchError::PermissionDenied("denied".into())));
                let signal = actor.signal_rx.recv().await.unwrap();
                actor.handle_signal(signal).await;
                assert!(rx_perm.await.unwrap().is_err());
                assert!(actor.signal_rx.try_recv().is_err());

                // 3. Reaching MAX_CHANNEL_ICON_RETRIES surfaces the failure instead of scheduling another retry.
                let (reply_cap, rx_cap) = oneshot::channel();
                actor.media.in_flight_channel_icons.insert(
                    (actor.connection_epoch, "a.example:9987".into(), 303),
                    vec![reply_cap],
                );
                actor.handle_channel_icon_fetched(
                    actor.connection_epoch,
                    "a.example:9987".into(),
                    303,
                    MAX_CHANNEL_ICON_RETRIES,
                    Err(ImageFetchError::Transient(
                        ImageTransientReason::ServerBusy("524 flood".into()),
                    )),
                );
                assert!(matches!(
                    rx_cap.await.unwrap(),
                    Err(SessionError::Protocol(msg)) if msg.contains("524 flood")
                ));
                actor.media.icon_disk.flush().await;

                let _ = std::fs::remove_dir_all(&temp);
            })
            .await;
    }

    #[tokio::test]
    async fn avatar_retries_transient_queue_errors_and_enforces_30s_three_attempt_cooldown_cleared_by_update_or_reconnect()
     {
        tokio::task::LocalSet::new()
            .run_until(async {
                let temp = std::env::temp_dir().join(format!(
                    "flspeak-actor-avatar-cooldown-{:x}",
                    rand::random::<u64>()
                ));
                let _ = std::fs::create_dir_all(&temp);
                let mut actor = audio_actor();
                actor.store_path = temp.join("preferences.json");
                actor.active_server_id = Some("a.example:9987".into());

                let uid_transient = base64::engine::general_purpose::STANDARD.encode([21u8; 20]);
                let uid_cooldown = base64::engine::general_purpose::STANDARD.encode([22u8; 20]);

                // 1. Prompt 500ms retry recovers from QueueFull without recording cooldown failures.
                let (reply, mut rx) = oneshot::channel();
                actor.fetch_avatar(uid_transient.clone(), reply);
                actor.media.avatar_disk.flush().await;
                let disk_signal = actor.signal_rx.recv().await.unwrap();
                actor.handle_signal(disk_signal).await;

                let pending = actor.media.pending_images.pop_front().unwrap();
                let _ = pending.reply.send(Err(ImageFetchError::Transient(
                    ImageTransientReason::QueueFull,
                )));
                let fetched = actor.signal_rx.recv().await.unwrap();
                actor.handle_signal(fetched).await;
                assert!(rx.try_recv().is_err());

                let retry_signal =
                    tokio::time::timeout(Duration::from_secs(1), actor.signal_rx.recv())
                        .await
                        .unwrap()
                        .unwrap();
                actor.handle_signal(retry_signal).await;
                let pending = actor.media.pending_images.pop_front().unwrap();
                let _ = pending.reply.send(Ok(vec![11, 22, 33]));
                let fetched = actor.signal_rx.recv().await.unwrap();
                actor.handle_signal(fetched).await;
                assert_eq!(rx.await.unwrap().unwrap(), Some(vec![11, 22, 33]));
                assert!(!actor.media.avatar_cooldowns.contains_key(&uid_transient));

                // 2. Three failure attempts trigger ~30s cooldowns and then stop until AvatarUpdated or reconnect.
                for attempt in 1..=MAX_AVATAR_FAILURE_ATTEMPTS {
                    let (reply, rx) = oneshot::channel();
                    actor.fetch_avatar(uid_cooldown.clone(), reply);
                    actor.media.avatar_disk.flush().await;
                    let disk_signal = actor.signal_rx.recv().await.unwrap();
                    actor.handle_signal(disk_signal).await;
                    let pending = actor.media.pending_images.pop_front().unwrap();
                    let _ = pending.reply.send(Err(ImageFetchError::Transient(
                        ImageTransientReason::Timeout,
                    )));
                    let fetched = actor.signal_rx.recv().await.unwrap();
                    actor.handle_signal(fetched).await;
                    assert!(matches!(rx.await.unwrap(), Err(SessionError::Timeout)));

                    {
                        let cooldown = actor.media.avatar_cooldowns.get(&uid_cooldown).unwrap();
                        assert_eq!(cooldown.attempts, attempt);
                        if attempt < MAX_AVATAR_FAILURE_ATTEMPTS {
                            let remaining = cooldown
                                .retry_not_before
                                .unwrap()
                                .saturating_duration_since(tokio::time::Instant::now());
                            assert!(remaining > Duration::from_secs(20));
                        } else {
                            assert!(cooldown.retry_not_before.is_none());
                        }
                    }

                    // During cooldown (or after attempt 3), immediate fetch returns error without disk/network IO.
                    let (reply_blocked, rx_blocked) = oneshot::channel();
                    actor.fetch_avatar(uid_cooldown.clone(), reply_blocked);
                    assert!(actor.media.pending_images.is_empty());
                    assert!(matches!(
                        rx_blocked.await.unwrap(),
                        Err(SessionError::Timeout)
                    ));

                    if attempt < MAX_AVATAR_FAILURE_ATTEMPTS {
                        actor
                            .media
                            .avatar_cooldowns
                            .get_mut(&uid_cooldown)
                            .unwrap()
                            .retry_not_before =
                            Some(tokio::time::Instant::now() - Duration::from_millis(1));
                    }
                }

                // After 3 attempts, cooldown stays locked permanently until update or reconnect.
                let (reply_locked, rx_locked) = oneshot::channel();
                actor.fetch_avatar(uid_cooldown.clone(), reply_locked);
                assert!(actor.media.pending_images.is_empty());
                assert!(matches!(
                    rx_locked.await.unwrap(),
                    Err(SessionError::Timeout)
                ));

                // AvatarUpdated clears cooldown so the next fetch proceeds cleanly.
                actor
                    .handle_signal(SessionSignal::ClientUpdated {
                        epoch: actor.connection_epoch,
                        event: Box::new(tsclient_rs::ClientUpdatedEvent {
                            id: 4,
                            changes: tsclient_rs::ClientChanges {
                                avatar_hash: tsclient_rs::Patch::Set("fresh_after_cooldown".into()),
                                ..Default::default()
                            },
                            current: Some(ClientInfo {
                                uid: Some(uid_cooldown.clone()),
                                avatar_hash: Some("fresh_after_cooldown".into()),
                                ..client_info(4, 5, "Peer4")
                            }),
                            invoker_id: 0,
                            invoker_name: String::new(),
                            invoker_uid: String::new(),
                        }),
                    })
                    .await;
                assert!(!actor.media.avatar_cooldowns.contains_key(&uid_cooldown));

                let (reply_after_update, rx_after_update) = oneshot::channel();
                actor.fetch_avatar(uid_cooldown.clone(), reply_after_update);
                actor.media.avatar_disk.flush().await;
                let disk_signal = actor.signal_rx.recv().await.unwrap();
                actor.handle_signal(disk_signal).await;
                let pending = actor.media.pending_images.pop_front().unwrap();
                let _ = pending.reply.send(Ok(vec![55]));
                let fetched = actor.signal_rx.recv().await.unwrap();
                actor.handle_signal(fetched).await;
                assert_eq!(rx_after_update.await.unwrap().unwrap(), Some(vec![55]));

                // Reconnect / invalidate_handlers also clears cooldowns.
                actor.media.avatar_cooldowns.insert(
                    uid_cooldown.clone(),
                    AvatarCooldown {
                        attempts: 3,
                        retry_not_before: None,
                        last_error: SessionError::Timeout,
                    },
                );
                actor.invalidate_handlers();
                assert!(actor.media.avatar_cooldowns.is_empty());

                let _ = std::fs::remove_dir_all(&temp);
            })
            .await;
    }

    #[tokio::test]
    async fn media_state_reset_on_disconnect_drains_waiters_and_clears_session_state() {
        let mut media = MediaTransferState::new(&PathBuf::new(), &[]);

        let (active_tx, active_rx) = oneshot::channel();
        media.set_active_image(ActiveImage {
            remote_path: "/icon_1".into(),
            negotiation: Box::pin(std::future::pending()),
            reply: active_tx,
            preempt_retries: 1,
        });
        let (pending_tx, pending_rx) = oneshot::channel();
        media.enqueue_image("/icon_2", pending_tx, 0);
        let (chan_tx, chan_rx) = oneshot::channel();
        assert!(media.register_channel_icon_waiter((1, "srv".into(), 10), chan_tx));
        let (avatar_tx, avatar_rx) = oneshot::channel();
        assert!(media.register_avatar_waiter((1, "srv".into(), "u1".into(), 0), avatar_tx));

        media.active_server_icon_id = Some(42);
        media.fetching_server_icon = Some((1, "srv".into(), 42));
        assert!(media.record_avatar_hash("u1", Some("h1".into()), true));
        media.mark_avatar_not_found("u2".into());
        media.avatars_fetched_without_hash.insert("u3".into());
        media.record_avatar_failure_cooldown(
            "u4",
            &SessionError::Timeout,
            tokio::time::Instant::now(),
        );

        media.reset_on_disconnect();

        assert!(matches!(
            active_rx.await.unwrap(),
            Err(ImageFetchError::Permanent(SessionError::NotConnected))
        ));
        assert!(matches!(
            pending_rx.await.unwrap(),
            Err(ImageFetchError::Permanent(SessionError::NotConnected))
        ));
        assert!(matches!(
            chan_rx.await.unwrap(),
            Err(SessionError::NotConnected)
        ));
        assert!(matches!(
            avatar_rx.await.unwrap(),
            Err(SessionError::NotConnected)
        ));
        assert!(media.active_image.is_none());
        assert!(media.pending_images.is_empty());
        assert!(media.in_flight_channel_icons.is_empty());
        assert!(media.in_flight_avatars.is_empty());
        assert!(media.active_server_icon_id.is_none());
        assert!(media.fetching_server_icon.is_none());
        assert!(media.avatar_hashes.is_empty());
        assert!(media.avatar_negative_cache.is_empty());
        assert!(media.avatar_cooldowns.is_empty());
        assert!(media.avatar_revisions.is_empty());
        assert!(media.avatars_fetched_without_hash.is_empty());
    }

    #[tokio::test]
    async fn media_state_disconnect_and_deep_sleep_reclaim_capacity_without_breaking_avatar_semantics()
     {
        let mut media = MediaTransferState::new(&PathBuf::new(), &[]);
        let now = tokio::time::Instant::now();
        for i in 0..32_u32 {
            let (tx, _rx) = oneshot::channel();
            media.enqueue_image(&format!("/icon_{i}"), tx, 0);
            let (chan_tx, _chan_rx) = oneshot::channel();
            assert!(media.register_channel_icon_waiter((1, "srv".into(), i + 1), chan_tx));
            let uid = format!("uid-{i}");
            let (av_tx, _av_rx) = oneshot::channel();
            assert!(media.register_avatar_waiter((1, "srv".into(), uid.clone(), 0), av_tx));
            assert!(media.record_avatar_hash(&uid, Some(format!("h-{i}")), true));
            media.mark_avatar_not_found(format!("neg-{i}"));
            media.record_avatar_failure_cooldown(&uid, &SessionError::Timeout, now);
            media.avatars_fetched_without_hash.insert(uid);
        }

        assert!(media.pending_images.capacity() >= 32);
        assert!(media.in_flight_channel_icons.capacity() >= 32);
        assert!(media.in_flight_avatars.capacity() >= 32);
        assert!(media.avatar_hashes.capacity() >= 32);
        assert!(media.avatar_negative_cache.capacity() >= 32);
        assert!(media.avatar_cooldowns.capacity() >= 32);
        assert!(media.avatar_revisions.capacity() >= 32);
        assert!(media.avatars_fetched_without_hash.capacity() >= 32);

        media.reset_on_disconnect();
        assert_eq!(media.pending_images.capacity(), 0);
        assert_eq!(media.in_flight_channel_icons.capacity(), 0);
        assert_eq!(media.in_flight_avatars.capacity(), 0);
        assert_eq!(media.avatar_hashes.capacity(), 0);
        assert_eq!(media.avatar_negative_cache.capacity(), 0);
        assert_eq!(media.avatar_cooldowns.capacity(), 0);
        assert_eq!(media.avatar_revisions.capacity(), 0);
        assert_eq!(media.avatars_fetched_without_hash.capacity(), 0);

        // 在线会话进入 DeepSleep：已排空的空闲容器回收容量，而头像版本号、已知哈希与冷却计数严格保留。
        let mut actor = audio_actor();
        for i in 0..16_u32 {
            let (tx, _rx) = oneshot::channel();
            actor.media.enqueue_image(&format!("/q_{i}"), tx, 0);
            let (chan_tx, _chan_rx) = oneshot::channel();
            actor
                .media
                .register_channel_icon_waiter((7, "srv".into(), i + 1), chan_tx);
            let uid = format!("empty-{i}");
            let (av_tx, _av_rx) = oneshot::channel();
            actor
                .media
                .register_avatar_waiter((7, "srv".into(), uid.clone(), 0), av_tx);
            actor.media.avatars_fetched_without_hash.insert(uid);
        }
        actor.media.pending_images.clear();
        actor.media.in_flight_channel_icons.clear();
        actor.media.in_flight_avatars.clear();
        actor.media.avatars_fetched_without_hash.clear();

        assert!(
            actor
                .media
                .record_avatar_hash("uid-keep", Some("hash-v1".into()), true,)
        );
        actor.media.mark_avatar_not_found("uid-neg".into());
        actor
            .media
            .record_avatar_failure_cooldown("uid-cd", &SessionError::Timeout, now);
        actor
            .media
            .record_avatar_failure_cooldown("uid-cd", &SessionError::Timeout, now);

        actor.set_power_mode(PowerMode::DeepSleep);

        assert_eq!(actor.media.pending_images.capacity(), 0);
        assert_eq!(actor.media.in_flight_channel_icons.capacity(), 0);
        assert_eq!(actor.media.in_flight_avatars.capacity(), 0);
        assert_eq!(actor.media.avatars_fetched_without_hash.capacity(), 0);

        assert_eq!(
            actor.media.avatar_hash("uid-keep"),
            Some(&Some("hash-v1".into()))
        );
        assert_eq!(actor.media.avatar_revision("uid-keep"), 1);
        assert!(actor.media.avatar_negative_cache.contains("uid-neg"));
        assert_eq!(
            actor
                .media
                .avatar_cooldowns
                .get("uid-cd")
                .map(|c| c.attempts),
            Some(2)
        );
        assert!(
            actor
                .media
                .active_avatar_cooldown_error("uid-cd", now + Duration::from_secs(1))
                .is_some()
        );

        // 唤醒后重新更新同一头像哈希，版本号仍单调递增。
        actor.set_power_mode(PowerMode::Foreground);
        assert!(
            actor
                .media
                .record_avatar_hash("uid-keep", Some("hash-v2".into()), true,)
        );
        assert_eq!(actor.media.avatar_revision("uid-keep"), 2);

        // 最终断线清空并回收全部会话级头像与队列状态。
        actor.invalidate_handlers();
        assert_eq!(actor.media.avatar_hashes.capacity(), 0);
        assert_eq!(actor.media.avatar_negative_cache.capacity(), 0);
        assert_eq!(actor.media.avatar_cooldowns.capacity(), 0);
        assert_eq!(actor.media.avatar_revisions.capacity(), 0);
    }

    #[tokio::test]
    async fn media_state_image_queue_capacity_and_interrupt_preempt_retries() {
        let mut media = MediaTransferState::new(&PathBuf::new(), &[]);
        let mut rxs = Vec::new();
        for i in 0..IMAGE_QUEUE_CAPACITY {
            let (tx, rx) = oneshot::channel();
            media.enqueue_image(&format!("/img_{i}"), tx, 1);
            rxs.push(rx);
        }
        let (overflow_tx, overflow_rx) = oneshot::channel();
        media.enqueue_image("/img_overflow", overflow_tx, 0);
        assert!(matches!(
            overflow_rx.await.unwrap(),
            Err(ImageFetchError::Transient(ImageTransientReason::QueueFull))
        ));

        let first = media.pop_next_image().unwrap();
        assert_eq!(first.remote_path, "/img_0");
        media.set_active_image(ActiveImage {
            remote_path: first.remote_path,
            negotiation: Box::pin(std::future::pending()),
            reply: first.reply,
            preempt_retries: first.preempt_retries,
        });
        media.interrupt_active_image();
        assert!(media.active_image.is_none());
        assert_eq!(media.pending_images.len(), IMAGE_QUEUE_CAPACITY);

        let requeued = media.pending_images.pop_back().unwrap();
        assert_eq!(requeued.remote_path, "/img_0");
        assert_eq!(requeued.preempt_retries, 0);
        media.set_active_image(ActiveImage {
            remote_path: requeued.remote_path,
            negotiation: Box::pin(std::future::pending()),
            reply: requeued.reply,
            preempt_retries: requeued.preempt_retries,
        });
        media.interrupt_active_image();
        assert!(media.active_image.is_none());
        assert!(matches!(
            rxs.remove(0).await.unwrap(),
            Err(ImageFetchError::Transient(
                ImageTransientReason::Interrupted
            ))
        ));
    }

    #[test]
    fn media_state_avatar_hash_transitions_and_cooldown_progression() {
        let mut media = MediaTransferState::new(&PathBuf::new(), &[]);

        assert!(!media.record_avatar_hash("", Some("h".into()), true));
        assert!(!media.record_avatar_hash("u1", None, true));
        assert_eq!(media.avatar_hash("u1"), Some(&None));
        assert_eq!(media.avatar_revision("u1"), 0);

        assert!(media.record_avatar_hash("u1", Some("h1".into()), false));
        assert_eq!(media.avatar_revision("u1"), 1);
        assert!(!media.record_avatar_hash("u1", Some("h1".into()), true));
        assert_eq!(media.avatar_revision("u1"), 1);

        media.avatars_fetched_without_hash.insert("u2".into());
        assert!(media.record_avatar_hash("u2", None, false));
        assert_eq!(media.avatar_revision("u2"), 1);

        media.mark_avatar_not_found("u3".into());
        assert!(!media.record_avatar_hash("u3", None, false));
        assert!(media.record_avatar_hash("u3", Some("h3".into()), false));
        assert!(!media.avatar_negative_cache.contains("u3"));

        let now = tokio::time::Instant::now();
        media.record_avatar_failure_cooldown("u4", &SessionError::Timeout, now);
        assert!(matches!(
            media.active_avatar_cooldown_error("u4", now + Duration::from_secs(10)),
            Some(SessionError::Timeout)
        ));
        assert!(
            media
                .active_avatar_cooldown_error("u4", now + AVATAR_FAILURE_COOLDOWN)
                .is_none()
        );

        media.record_avatar_failure_cooldown("u4", &SessionError::Timeout, now);
        assert!(matches!(
            media.active_avatar_cooldown_error("u4", now + Duration::from_secs(10)),
            Some(SessionError::Timeout)
        ));

        media.record_avatar_failure_cooldown("u4", &SessionError::Timeout, now);
        assert!(matches!(
            media.active_avatar_cooldown_error("u4", now + Duration::from_secs(3_600)),
            Some(SessionError::Timeout)
        ));
    }

    #[test]
    fn transfer_transport_routes_s3_vs_tcp_from_server_capabilities() {
        let ts3 = tsclient_rs::parse_server_capabilities(&HashMap::from([(
            "virtualserver_version".into(),
            "3.13.7 [Build: 1655727713]".into(),
        )]));
        assert_eq!(
            TransferTransport::for_capabilities(&ts3),
            TransferTransport::Tcp
        );

        let ts6_no_s3 = tsclient_rs::parse_server_capabilities(&HashMap::from([(
            "virtualserver_version".into(),
            "6.0.0-beta3".into(),
        )]));
        assert_eq!(
            TransferTransport::for_capabilities(&ts6_no_s3),
            TransferTransport::Tcp
        );

        let ts6_s3 = tsclient_rs::parse_server_capabilities(&HashMap::from([
            ("virtualserver_version".into(), "6.0.0-beta3".into()),
            (
                "virtualserver_capability_extensions".into(),
                format!("{},other", tsclient_rs::S3_EXTENSION),
            ),
        ]));
        assert_eq!(
            TransferTransport::for_capabilities(&ts6_s3),
            TransferTransport::S3
        );
    }

    #[test]
    fn s3_presigned_url_validation_and_error_classification() {
        assert!(validate_s3_presigned_url("https://s3.example.com/bucket/avatar").is_ok());
        assert!(validate_s3_presigned_url("http://127.0.0.1:9000/bucket/icon_1").is_ok());
        assert!(validate_s3_presigned_url("file:///etc/passwd").is_err());
        assert!(validate_s3_presigned_url("ftp://s3.example.com/file").is_err());

        let forbidden_url = format!(
            "https://files.{}/bucket/object",
            proto::FORBIDDEN_HOST_SUFFIXES[0]
        );
        assert!(matches!(
            validate_s3_presigned_url(&forbidden_url),
            Err(SessionError::Connect(ConnectError::Blocked { .. }))
        ));

        let s3_404 = tsclient_rs::Error::S3Transfer(tsclient_rs::S3TransferError::new(
            tsclient_rs::S3TransferStage::Download,
            "not found",
            Some(404),
            Some("NoSuchKey".into()),
            None,
        ));
        assert!(matches!(
            classify_image_protocol_error(s3_404),
            ImageFetchError::NotFound(_)
        ));

        let s3_403 = tsclient_rs::Error::S3Transfer(tsclient_rs::S3TransferError::new(
            tsclient_rs::S3TransferStage::Download,
            "forbidden",
            Some(403),
            None,
            None,
        ));
        assert!(matches!(
            classify_image_protocol_error(s3_403),
            ImageFetchError::PermissionDenied(_)
        ));

        let s3_503 = tsclient_rs::Error::S3Transfer(tsclient_rs::S3TransferError::new(
            tsclient_rs::S3TransferStage::Download,
            "busy",
            Some(503),
            None,
            None,
        ));
        assert!(matches!(
            classify_image_protocol_error(s3_503),
            ImageFetchError::Transient(ImageTransientReason::ServerBusy(_))
        ));
    }

    #[tokio::test]
    async fn s3_server_image_download_handles_ok_404_and_disconnect() {
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        use tokio::net::TcpListener;

        tokio::task::LocalSet::new()
            .run_until(async {
                let actor = audio_actor();

                // 200 OK returns exact bytes.
                let ok_socket = TcpListener::bind("127.0.0.1:0").await.unwrap();
                let ok_port = ok_socket.local_addr().unwrap().port();
                tokio::spawn(async move {
                    let (mut peer, _) = ok_socket.accept().await.unwrap();
                    let mut req = [0u8; 512];
                    let _ = peer.read(&mut req).await;
                    let resp = format!(
                        "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                        SELF_AVATAR_PNG.len()
                    );
                    peer.write_all(resp.as_bytes()).await.unwrap();
                    peer.write_all(&SELF_AVATAR_PNG).await.unwrap();
                });

                let (reply, rx) = oneshot::channel();
                actor.finish_server_image(
                    Ok(NegotiatedImage::S3 {
                        info: tsclient_rs::S3FileDownloadInfo {
                            channel_id: 0,
                            path: "/icon_1".into(),
                            url: format!("http://127.0.0.1:{ok_port}/icon_1"),
                        },
                    }),
                    reply,
                );
                let bytes = rx.await.unwrap().unwrap();
                assert_eq!(bytes, SELF_AVATAR_PNG);

                // 404 maps to ImageFetchError::NotFound (same as TCP 2051/2054).
                let missing_socket = TcpListener::bind("127.0.0.1:0").await.unwrap();
                let missing_port = missing_socket.local_addr().unwrap().port();
                tokio::spawn(async move {
                    let (mut peer, _) = missing_socket.accept().await.unwrap();
                    let mut req = [0u8; 512];
                    let _ = peer.read(&mut req).await;
                    let resp =
                        "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
                    peer.write_all(resp.as_bytes()).await.unwrap();
                });

                let (reply, rx) = oneshot::channel();
                actor.finish_server_image(
                    Ok(NegotiatedImage::S3 {
                        info: tsclient_rs::S3FileDownloadInfo {
                            channel_id: 0,
                            path: "/avatar_missing".into(),
                            url: format!("http://127.0.0.1:{missing_port}/avatar_missing"),
                        },
                    }),
                    reply,
                );
                assert!(matches!(
                    rx.await.unwrap(),
                    Err(ImageFetchError::NotFound(_))
                ));
            })
            .await;
    }

    #[tokio::test]
    async fn s3_upload_streams_chunks_reports_progress_sanitizes_errors_and_cancels() {
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        use tokio::net::TcpListener;

        let dir = std::env::temp_dir().join(format!(
            "flspeak-s3-stream-upload-{:x}",
            rand::random::<u64>()
        ));
        tokio::fs::create_dir_all(&dir).await.unwrap();
        let file_path = dir.join("payload.bin");
        // 700 KiB spans 11 x 64 KiB stream chunks and crosses multiple 256 KiB progress thresholds.
        let payload: Vec<u8> = (0..(700 * 1024))
            .map(|i| ((i * 31 + 7) & 0xFF) as u8)
            .collect();
        tokio::fs::write(&file_path, &payload).await.unwrap();

        // 1. Streaming PUT succeeds with exact Content-Length, no chunked encoding, incremental progress, and ETag.
        let ok_listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let ok_port = ok_listener.local_addr().unwrap().port();
        let expected_len = payload.len();
        let server_task = tokio::spawn(async move {
            let (mut socket, _) = ok_listener.accept().await.unwrap();
            let mut raw = Vec::new();
            let header_end = loop {
                let mut buf = [0u8; 4096];
                let n = socket.read(&mut buf).await.unwrap();
                assert!(n > 0, "unexpected EOF while reading headers");
                raw.extend_from_slice(&buf[..n]);
                if let Some(pos) = raw.windows(4).position(|w| w == b"\r\n\r\n") {
                    break pos + 4;
                }
            };
            let header_text = String::from_utf8(raw[..header_end].to_vec()).unwrap();
            let header_lower = header_text.to_ascii_lowercase();
            assert!(header_text.starts_with("PUT /upload?"));
            assert!(
                header_lower.contains(&format!("content-length: {expected_len}\r\n")),
                "expected explicit Content-Length header, got:\n{header_text}"
            );
            assert!(
                !header_lower.contains("transfer-encoding:"),
                "S3 presigned PUT must not use chunked Transfer-Encoding:\n{header_text}"
            );

            let mut body = raw[header_end..].to_vec();
            while body.len() < expected_len {
                let mut buf = [0u8; 16 * 1024];
                let n = socket.read(&mut buf).await.unwrap();
                if n == 0 {
                    break;
                }
                body.extend_from_slice(&buf[..n]);
            }
            socket
                .write_all(
                    b"HTTP/1.1 200 OK\r\nETag: \"stream-etag-1\"\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
                )
                .await
                .unwrap();
            body
        });

        let client = crate::downloads::s3_http_client();
        let (events, mut rx) = broadcast::channel(64);
        let (_disconnect_tx, disconnect_rx) = watch::channel(1u64);
        let secret_token = "TOPSECRET_AMZ_SIGNATURE_98765";
        let info = tsclient_rs::S3FileUploadInfo {
            channel_id: 1,
            path: "/big.bin".into(),
            size: payload.len() as u64,
            url: format!("http://127.0.0.1:{ok_port}/upload?X-Amz-Signature={secret_token}"),
        };
        let file = tokio::fs::File::open(&file_path).await.unwrap();
        let etag = run_s3_upload(
            &client,
            &info,
            file,
            42,
            events.clone(),
            1,
            disconnect_rx,
            AbortSignal::new(),
        )
        .await
        .unwrap();
        assert_eq!(etag.as_deref(), Some("\"stream-etag-1\""));
        let received = server_task.await.unwrap();
        assert_eq!(received, payload);

        let progresses: Vec<(u64, u64)> = std::iter::from_fn(|| rx.try_recv().ok())
            .filter_map(|ev| match ev {
                SessionEvent::TransferProgress {
                    id: 42,
                    transferred,
                    total,
                } => Some((transferred, total)),
                _ => None,
            })
            .collect();
        assert!(
            progresses
                .iter()
                .any(|&(done, total)| done > 0 && done < total),
            "streaming upload must emit intermediate progress, got {progresses:?}"
        );
        assert_eq!(
            progresses.last().copied(),
            Some((payload.len() as u64, payload.len() as u64))
        );

        // 2. Signed size mismatch (truncated or grown file) fails pre-flight and mid-stream
        // without leaking the presigned URL.
        for bad_size in [payload.len() as u64 + 64, payload.len() as u64 - 64] {
            let bad_info = tsclient_rs::S3FileUploadInfo {
                channel_id: 1,
                path: "/big.bin".into(),
                size: bad_size,
                url: format!("http://127.0.0.1:9/upload?X-Amz-Signature={secret_token}"),
            };
            let (_tx, rx_epoch) = watch::channel(1u64);
            let file = tokio::fs::File::open(&file_path).await.unwrap();
            let err = run_s3_upload(
                &client,
                &bad_info,
                file,
                43,
                events.clone(),
                1,
                rx_epoch,
                AbortSignal::new(),
            )
            .await
            .unwrap_err();
            let msg = err.to_string();
            assert!(
                !msg.contains(secret_token),
                "error leaked presigned URL: {msg}"
            );

            // Also verify S3UploadStream directly detects mid-stream truncation and growth.
            use futures_core::Stream;
            let stream_file = tokio::fs::File::open(&file_path).await.unwrap();
            let mut stream = S3UploadStream::new(stream_file, 43, bad_size, events.clone());
            let mut saw_err = false;
            loop {
                let next = std::future::poll_fn(|cx| Pin::new(&mut stream).poll_next(cx)).await;
                match next {
                    Some(Ok(_)) => continue,
                    Some(Err(_)) => {
                        saw_err = true;
                        break;
                    }
                    None => break,
                }
            }
            assert!(
                saw_err,
                "S3UploadStream must reject mid-stream mismatch for size={bad_size}"
            );
        }

        // 3. HTTP refusal error never leaks presigned URL.
        let refuse_listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let refuse_port = refuse_listener.local_addr().unwrap().port();
        tokio::spawn(async move {
            let (mut socket, _) = refuse_listener.accept().await.unwrap();
            let mut buf = [0u8; 1024];
            let _ = socket.read(&mut buf).await;
            let _ = socket
                .write_all(
                    b"HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
                )
                .await;
        });
        let refuse_info = tsclient_rs::S3FileUploadInfo {
            channel_id: 1,
            path: "/denied.bin".into(),
            size: 0,
            url: format!("http://127.0.0.1:{refuse_port}/upload?X-Amz-Signature={secret_token}"),
        };
        let empty_path = dir.join("empty.bin");
        tokio::fs::write(&empty_path, b"").await.unwrap();
        let (_tx, rx_epoch) = watch::channel(1u64);
        let empty_file = tokio::fs::File::open(&empty_path).await.unwrap();
        let refuse_err = run_s3_upload(
            &client,
            &refuse_info,
            empty_file,
            44,
            events.clone(),
            1,
            rx_epoch,
            AbortSignal::new(),
        )
        .await
        .unwrap_err();
        let refuse_msg = refuse_err.to_string();
        assert!(refuse_msg.contains("403"), "unexpected error: {refuse_msg}");
        assert!(
            !refuse_msg.contains(secret_token),
            "HTTP error leaked presigned URL: {refuse_msg}"
        );

        // 4. Epoch change (disconnect/server switch) cancels stalled S3 upload promptly.
        let stall_listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let stall_port = stall_listener.local_addr().unwrap().port();
        let (accepted_tx, accepted_rx) = oneshot::channel();
        let stall_server = tokio::spawn(async move {
            let (socket, _) = stall_listener.accept().await.unwrap();
            let _ = accepted_tx.send(());
            tokio::time::sleep(Duration::from_secs(10)).await;
            drop(socket);
        });
        let (disconnect_tx, disconnect_rx) = watch::channel(5u64);
        let stall_info = tsclient_rs::S3FileUploadInfo {
            channel_id: 1,
            path: "/stalled.bin".into(),
            size: payload.len() as u64,
            url: format!("http://127.0.0.1:{stall_port}/upload?X-Amz-Signature={secret_token}"),
        };
        let file = tokio::fs::File::open(&file_path).await.unwrap();
        let upload_task = tokio::spawn({
            let client = client.clone();
            let events = events.clone();
            async move {
                run_s3_upload(
                    &client,
                    &stall_info,
                    file,
                    45,
                    events,
                    5,
                    disconnect_rx,
                    AbortSignal::new(),
                )
                .await
            }
        });
        accepted_rx.await.unwrap();
        disconnect_tx.send(6).unwrap();
        let cancel_res = tokio::time::timeout(Duration::from_millis(500), upload_task)
            .await
            .expect("stalled S3 upload must cancel promptly on disconnect")
            .unwrap();
        assert!(matches!(cancel_res, Err(SessionError::NotConnected)));
        stall_server.abort();

        let _ = tokio::fs::remove_dir_all(&dir).await;
    }

    #[tokio::test]
    async fn tcp_upload_cancels_immediately_on_disconnect_or_server_switch() {
        use tokio::io::AsyncReadExt;
        use tokio::net::TcpListener;

        let dir = std::env::temp_dir().join(format!(
            "flspeak-tcp-upload-cancel-{:x}",
            rand::random::<u64>()
        ));
        tokio::fs::create_dir_all(&dir).await.unwrap();
        let file_path = dir.join("large.bin");
        let payload = vec![0xABu8; 2 * 1024 * 1024];
        tokio::fs::write(&file_path, &payload).await.unwrap();

        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let port = listener.local_addr().unwrap().port();
        let (key_received_tx, key_received_rx) = oneshot::channel();
        let (peer_closed_tx, peer_closed_rx) = oneshot::channel();
        let server_task = tokio::spawn(async move {
            let (mut socket, _) = listener.accept().await.unwrap();
            let mut key = [0u8; 16];
            socket.read_exact(&mut key).await.unwrap();
            assert_eq!(&key, b"0123456789abcdef");
            let _ = key_received_tx.send(());
            // Stop draining until the client aborts and closes the connection.
            let mut probe = [0u8; 1];
            loop {
                match tokio::time::timeout(Duration::from_secs(2), socket.read(&mut probe)).await {
                    Ok(Ok(0)) | Ok(Err(_)) => {
                        let _ = peer_closed_tx.send(true);
                        break;
                    }
                    Ok(Ok(_)) => continue,
                    Err(_) => {
                        let _ = peer_closed_tx.send(false);
                        break;
                    }
                }
            }
        });

        let info = tsclient_rs::FileUploadInfo {
            file_transfer_key: "0123456789abcdef".into(),
            size: payload.len() as u64,
            seek_position: 0,
            client_file_transfer_id: 1,
            server_file_transfer_id: 2,
            port: i32::from(port),
            ip: None,
        };
        let (events, _) = broadcast::channel(32);
        let (disconnect_tx, disconnect_rx) = watch::channel(10u64);
        let file = tokio::fs::File::open(&file_path).await.unwrap();
        let upload_task = tokio::spawn({
            let info = info.clone();
            let events = events.clone();
            async move {
                run_tcp_upload(
                    "127.0.0.1",
                    &info,
                    file,
                    77,
                    events,
                    10,
                    disconnect_rx,
                    AbortSignal::new(),
                )
                .await
            }
        });

        // Wait until TCP transfer is active, then bump connection epoch (disconnect / server switch).
        key_received_rx.await.unwrap();
        disconnect_tx.send(11).unwrap();

        let outcome = tokio::time::timeout(Duration::from_millis(500), upload_task)
            .await
            .expect("TCP upload must cancel immediately on epoch change")
            .unwrap();
        assert!(matches!(outcome, Err(SessionError::NotConnected)));
        assert!(
            tokio::time::timeout(Duration::from_millis(500), peer_closed_rx)
                .await
                .expect("peer should observe socket closure promptly")
                .unwrap()
        );
        server_task.await.unwrap();

        // Pre-changed epoch before upload starts must abort immediately without dialing.
        let (_tx2, pre_changed_rx) = watch::channel(99u64);
        let file2 = tokio::fs::File::open(&file_path).await.unwrap();
        let immediate = run_tcp_upload(
            "127.0.0.1",
            &info,
            file2,
            78,
            events.clone(),
            10,
            pre_changed_rx,
            AbortSignal::new(),
        )
        .await;
        assert!(matches!(immediate, Err(SessionError::NotConnected)));

        // Explicit per-transfer abort returns TransferCancelled without dialing.
        let abort = AbortSignal::new();
        abort.abort();
        let (_tx3, active_rx) = watch::channel(10u64);
        let file3 = tokio::fs::File::open(&file_path).await.unwrap();
        let cancelled =
            run_tcp_upload("127.0.0.1", &info, file3, 79, events, 10, active_rx, abort).await;
        assert!(matches!(cancelled, Err(SessionError::TransferCancelled)));

        let _ = tokio::fs::remove_dir_all(&dir).await;
    }
}
