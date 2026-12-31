//! 命令循环：所有协议操作在这里串行执行。

mod connect;
mod directory;
mod dispatch;
mod messaging;
mod open_protocol;
mod power;
mod signals;
mod snapshot;
mod sound_cues;
mod streams;
mod telemetry;
#[cfg(test)]
pub(crate) mod test_support;
#[cfg(test)]
mod tests_integration;
mod transfers;
mod voice;

use std::cell::RefCell;
use std::collections::{HashMap, HashSet, VecDeque};
use std::path::PathBuf;
use std::rc::Rc;
use std::sync::Arc;
use std::sync::atomic::{AtomicU64, AtomicUsize, Ordering};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use audio::engine::{AudioEvent, AudioStage, VoiceEngine};
use audio::format::{MAX_PACKET_BYTES, VOICE_CODEC, is_supported_codec};
use audio::playback::VoiceFrame;
#[cfg(test)]
use base64::Engine;
use proto::ConnectError;
use server::{ServerError, ServerProfile, ServerRegistry, ServerTarget};
use tokio::sync::{broadcast, mpsc, oneshot, watch};
use tsclient_rs::open_protocol::{OpenProtocolEngine, SendOutcome, SendReceipt, TimerToken};
use tsclient_rs::{
    AbortSignal, ChannelInfo, Client, ClientInfo, Event as ProtocolEvent, Logger,
    PluginCommandEvent,
};

use crate::store;
use crate::streams::{StreamEndReason, StreamView};
use crate::{
    AudioDeviceView, AudioDevicesView, AudioSettings, BotCommandView, ChannelView, ClientType,
    ClientView, MemberAudioOverride, PowerMode, SessionCommand, SessionError, SessionEvent,
    SessionHydrationSnapshot, SessionState, SettingsManager, SoundCuesSettings, TextMessageView,
    VoiceStateView,
};

use connect::{IdentityUpgradeFinish, ReconnectState};
use directory::{ClientFlagsPatch, DirectoryState};
use messaging::DmTypingState;
use open_protocol::*;
use power::PowerSleepState;
use streams::StreamCoordinatorState;
use transfers::*;
use voice::*;

/// `HydrationMirror` 内部共享状态：对大载荷字段（服务器图标、目录、消息）与 Actor 共享 `Arc`，
/// 避免常驻双份堆内存，仅在前端实际调用 `hydrate()` 时物化为 `SessionHydrationSnapshot`。
pub(crate) struct HydrationMirrorState {
    pub(crate) state: SessionState,
    pub(crate) connection_epoch: u64,
    pub(crate) active_server_id: Option<String>,
    pub(crate) servers: Vec<ServerProfile>,
    pub(crate) identities: crate::IdentityListView,
    pub(crate) connected_identity_id: Option<String>,
    pub(crate) server_icons: Vec<(String, Arc<[u8]>)>,
    pub(crate) channels: Option<Arc<Vec<ChannelView>>>,
    pub(crate) clients: Vec<Arc<ClientView>>,
    pub(crate) messages: VecDeque<Arc<TextMessageView>>,
    pub(crate) has_more_history: bool,
    pub(crate) oldest_history_cursor: Option<u64>,
    pub(crate) latest_message_seq: u64,
    pub(crate) voice: VoiceStateView,
    pub(crate) speaking: Vec<i32>,
    pub(crate) self_speaking: bool,
    pub(crate) typing_peers: Vec<crate::TypingPeerView>,
    pub(crate) streams: Vec<StreamView>,
    pub(crate) watching_stream_id: Option<String>,
    pub(crate) network: Option<crate::NetworkTelemetry>,
    pub(crate) identity_upgrade_target: Option<i32>,
    pub(crate) identity_upgrade_identity_id: Option<String>,
    pub(crate) power_mode: PowerMode,
    pub(crate) member_audio: Vec<MemberAudioOverride>,
    pub(crate) sound_cues: SoundCuesSettings,
}

impl HydrationMirrorState {
    fn to_hydration_snapshot(&self, active_transfer_count: u32) -> SessionHydrationSnapshot {
        SessionHydrationSnapshot {
            state: self.state.clone(),
            connection_epoch: self.connection_epoch,
            active_server_id: self.active_server_id.clone(),
            servers: self.servers.clone(),
            secrets_locked: SettingsManager::is_secrets_locked(),
            identities: self.identities.clone(),
            connected_identity_id: self.connected_identity_id.clone(),
            server_icons: self
                .server_icons
                .iter()
                .map(|(server_id, bytes)| crate::ServerIconView {
                    server_id: server_id.clone(),
                    bytes: bytes.to_vec(),
                })
                .collect(),
            channels: self.channels.as_deref().cloned().unwrap_or_default(),
            clients: self.clients.iter().map(|c| c.as_ref().clone()).collect(),
            messages: self.messages.iter().map(|m| m.as_ref().clone()).collect(),
            has_more_history: self.has_more_history,
            oldest_history_cursor: self.oldest_history_cursor,
            latest_message_seq: self.latest_message_seq,
            voice: self.voice.clone(),
            speaking: self.speaking.clone(),
            self_speaking: self.self_speaking,
            typing_peers: self.typing_peers.clone(),
            streams: self.streams.clone(),
            watching_stream_id: self.watching_stream_id.clone(),
            network: self.network.clone(),
            identity_upgrade_target: self.identity_upgrade_target,
            identity_upgrade_identity_id: self.identity_upgrade_identity_id.clone(),
            power_mode: self.power_mode,
            active_transfer_count,
            member_audio: self.member_audio.clone(),
            sound_cues: self.sound_cues.clone(),
        }
    }

    fn to_headless_tray_snapshot(&self) -> crate::HeadlessTraySnapshot {
        crate::HeadlessTraySnapshot {
            connection_epoch: self.connection_epoch,
            state: self.state.clone(),
            active_server_id: self.active_server_id.clone(),
            servers: self.servers.clone(),
            channel_names: self
                .channels
                .as_deref()
                .map(|channels| channels.iter().map(|ch| (ch.id, ch.name.clone())).collect())
                .unwrap_or_default(),
            voice: self.voice.clone(),
        }
    }

    fn shrink_idle(&mut self) {
        self.servers.shrink_to_fit();
        self.server_icons.shrink_to_fit();
        self.clients.shrink_to_fit();
        self.messages.shrink_to_fit();
        self.speaking.shrink_to_fit();
        self.typing_peers.shrink_to_fit();
        self.streams.shrink_to_fit();
        self.member_audio.shrink_to_fit();
    }
}

/// 供 `SessionHandle::hydrate` 无阻塞读取的会话水合镜像。
///
/// 由 Actor 在状态变更与广播事件发出前同步更新，避免 UI 引擎重建时排队等待
/// 后台重连、DNS 解析或慢速协议 `.await`。
pub(crate) struct HydrationMirror {
    snapshot: parking_lot::RwLock<Option<HydrationMirrorState>>,
    ready_tx: watch::Sender<bool>,
    ready_rx: watch::Receiver<bool>,
    active_transfers: Arc<AtomicUsize>,
}

impl HydrationMirror {
    pub(crate) fn new(active_transfers: Arc<AtomicUsize>) -> Self {
        let (ready_tx, ready_rx) = watch::channel(false);
        Self {
            snapshot: parking_lot::RwLock::new(None),
            ready_tx,
            ready_rx,
            active_transfers,
        }
    }

    pub(crate) fn replace(&self, snapshot: HydrationMirrorState) {
        *self.snapshot.write() = Some(snapshot);
        let _ = self.ready_tx.send(true);
    }

    pub(crate) fn update(&self, mutate: impl FnOnce(&mut HydrationMirrorState)) {
        if let Some(snap) = self.snapshot.write().as_mut() {
            mutate(snap);
        }
    }

    pub(crate) fn shrink_on_deep_sleep(&self) {
        if let Some(snap) = self.snapshot.write().as_mut() {
            snap.shrink_idle();
        }
    }

    fn read_live(&self) -> Option<SessionHydrationSnapshot> {
        let guard = self.snapshot.read();
        let state = guard.as_ref()?;
        let active_transfer_count =
            u32::try_from(self.active_transfers.load(Ordering::Relaxed)).unwrap_or(u32::MAX);
        Some(state.to_hydration_snapshot(active_transfer_count))
    }

    fn read_tray_live(&self) -> Option<crate::HeadlessTraySnapshot> {
        let guard = self.snapshot.read();
        let state = guard.as_ref()?;
        Some(state.to_headless_tray_snapshot())
    }

    fn read_active_identity_id_live(&self) -> Option<String> {
        let guard = self.snapshot.read();
        let state = guard.as_ref()?;
        Some(state.identities.active_identity_id.clone())
    }

    async fn read_or_wait_with<T>(
        &self,
        commands: &mpsc::UnboundedSender<SessionCommand>,
        read: impl Fn(&Self) -> Option<T>,
    ) -> Result<T, SessionError> {
        if let Some(snapshot) = read(self) {
            if commands.is_closed() {
                return Err(SessionError::Closed);
            }
            return Ok(snapshot);
        }
        let mut rx = self.ready_rx.clone();
        loop {
            if let Some(snapshot) = read(self) {
                if commands.is_closed() {
                    return Err(SessionError::Closed);
                }
                return Ok(snapshot);
            }
            if commands.is_closed() {
                return Err(SessionError::Closed);
            }
            tokio::select! {
                changed = rx.changed() => {
                    if changed.is_err() {
                        return Err(SessionError::Closed);
                    }
                }
                _ = commands.closed() => {
                    return Err(SessionError::Closed);
                }
            }
        }
    }

    pub(crate) async fn read_or_wait(
        &self,
        commands: &mpsc::UnboundedSender<SessionCommand>,
    ) -> Result<SessionHydrationSnapshot, SessionError> {
        self.read_or_wait_with(commands, Self::read_live).await
    }

    pub(crate) async fn read_tray_or_wait(
        &self,
        commands: &mpsc::UnboundedSender<SessionCommand>,
    ) -> Result<crate::HeadlessTraySnapshot, SessionError> {
        self.read_or_wait_with(commands, Self::read_tray_live).await
    }

    pub(crate) async fn read_active_identity_id_or_wait(
        &self,
        commands: &mpsc::UnboundedSender<SessionCommand>,
    ) -> Result<String, SessionError> {
        self.read_or_wait_with(commands, Self::read_active_identity_id_live)
            .await
    }
}

/// 供 `SessionHandle` 抢占中止在途 `Actor::connect` 的跨线程协作控制块。
///
/// 每次新的手动连接、`disconnect`、`shutdown` 或无头断开都会递增 `generation` 并立即
/// 触发当前在途连接的 `AbortSignal`，避免前端重开后点击断开或切服排队等待 DNS/握手超时。
pub(crate) struct ConnectAbortControl {
    generation: AtomicU64,
    active: parking_lot::Mutex<Option<(u64, Arc<AbortSignal>)>>,
}

pub(crate) struct ConnectAbortGuard {
    control: Option<Arc<ConnectAbortControl>>,
    generation: u64,
    signal: Arc<AbortSignal>,
}

impl ConnectAbortGuard {
    pub(crate) fn signal(&self) -> &AbortSignal {
        &self.signal
    }

    pub(crate) fn is_aborted(&self) -> bool {
        self.signal.is_aborted()
    }
}

impl Drop for ConnectAbortGuard {
    fn drop(&mut self) {
        if let Some(control) = self.control.take() {
            let mut guard = control.active.lock();
            if guard
                .as_ref()
                .is_some_and(|(active_gen, _)| *active_gen == self.generation)
            {
                *guard = None;
            }
        }
    }
}

impl ConnectAbortControl {
    pub(crate) fn new() -> Self {
        Self {
            generation: AtomicU64::new(0),
            active: parking_lot::Mutex::new(None),
        }
    }

    pub(crate) fn begin_connect_request(&self, reason: &'static str) -> u64 {
        let guard = self.active.lock();
        let next = self
            .generation
            .fetch_add(1, Ordering::SeqCst)
            .wrapping_add(1);
        if let Some((_, signal)) = guard.as_ref() {
            signal.abort_with_reason(reason);
        }
        next
    }

    pub(crate) fn abort_all(&self, reason: &'static str) {
        let guard = self.active.lock();
        self.generation.fetch_add(1, Ordering::SeqCst);
        if let Some((_, signal)) = guard.as_ref() {
            signal.abort_with_reason(reason);
        }
    }

    pub(crate) fn current_generation(&self) -> u64 {
        self.generation.load(Ordering::SeqCst)
    }

    pub(crate) fn install(self: &Arc<Self>, expected_generation: u64) -> ConnectAbortGuard {
        let signal = Arc::new(AbortSignal::new());
        let mut guard = self.active.lock();
        if self.generation.load(Ordering::SeqCst) != expected_generation {
            signal.abort_with_reason("connect superseded before start");
            return ConnectAbortGuard {
                control: None,
                generation: expected_generation,
                signal,
            };
        }
        *guard = Some((expected_generation, Arc::clone(&signal)));
        ConnectAbortGuard {
            control: Some(Arc::clone(self)),
            generation: expected_generation,
            signal,
        }
    }
}

/// 音频线程到 actor 的事件队列，溢出时丢的是语音包而不是协议命令。
pub(crate) const AUDIO_EVENT_CAPACITY: usize = 64;

/// 音频设备拓扑变更通知的防抖窗口，合并短时间内的连续热插拔与默认设备切换事件。
const AUDIO_TOPOLOGY_DEBOUNCE: Duration = Duration::from_millis(250);

#[derive(Debug)]
pub(crate) struct StreamJoinResponse {
    pub(super) epoch: u64,
    pub(super) stream_epoch: u64,
    pub(super) stream_id: String,
    pub(super) viewer_clid: i32,
    pub(super) request_token: u64,
    pub(super) accept: bool,
    pub(super) outcome: Result<Option<streams::ViewerPeerHandle>, tsclient_rs::stream::StreamError>,
    pub(super) reply: oneshot::Sender<Result<(), SessionError>>,
}

pub(super) type KeyedAudioInputs = Vec<(AudioDeviceView, String)>;
pub(super) type AudioDeviceEnumeration =
    Result<(KeyedAudioInputs, Vec<AudioDeviceView>), SessionError>;

#[derive(Debug)]
pub(crate) enum SessionSignal {
    TextMessage {
        epoch: u64,
        message: TextMessageView,
    },
    Poked {
        epoch: u64,
        from: String,
        message: String,
    },
    ClientJoined {
        epoch: u64,
        client: Box<ClientView>,
        avatar_hash: Option<String>,
    },
    ClientMoved {
        epoch: u64,
        id: i32,
        channel_id: u64,
    },
    /// ViewStore 就绪或版本推进：触发 Actor 从 `Client::channels()` / `Client::clients()` 同步视图。
    ViewUpdated { epoch: u64, revision: u64 },
    /// 服务端取消了某个频道的订阅（`notifychannelunsubscribed`）。
    ChannelUnsubscribed { epoch: u64, channel_id: u64 },
    /// 服务端实时频道创建通知（`notifychannelcreated`）。
    ChannelCreated {
        epoch: u64,
        event: Box<tsclient_rs::ChannelCreatedEvent>,
    },
    /// 服务端实时频道属性编辑通知（`notifychanneledited`）。
    ChannelEdited {
        epoch: u64,
        event: Box<tsclient_rs::ChannelEditedEvent>,
    },
    /// 服务端实时频道移动/排序通知（`notifychannelmoved`）。
    ChannelMoved {
        epoch: u64,
        event: tsclient_rs::ChannelMovedEvent,
    },
    /// 服务端实时频道删除通知（`notifychanneldeleted`）。
    ChannelDeleted {
        epoch: u64,
        event: Box<tsclient_rs::ChannelDeletedEvent>,
    },
    /// 服务端频道描述变更通知（`notifychanneldescriptionchanged`）。
    ChannelDescriptionChanged { epoch: u64, channel_id: u64 },
    /// 服务端频道密码状态变更通知（`notifychannelpasswordchanged`）。
    ChannelPasswordChanged { epoch: u64, channel_id: u64 },
    /// 私聊对端正在输入通知（`notifyclientchatcomposing`）。
    ClientChatComposing {
        epoch: u64,
        client_id: i32,
        uid: String,
    },
    /// 私聊对端关闭私聊通知（`notifyclientchatclosed`）。
    ClientChatClosed { epoch: u64, client_id: i32 },
    /// 成员属性差量或合并快照变更：经 Actor 统一处理头像三态补丁、自身权限组与语音标志。
    ClientUpdated {
        epoch: u64,
        event: Box<tsclient_rs::ClientUpdatedEvent>,
    },
    /// 成员服务器组增删通知（`notifyservergroupclientadded` / `notifyservergroupclientdeleted`）。
    ClientServerGroupChanged {
        epoch: u64,
        client_id: i32,
        uid: String,
        group_id: u64,
        added: bool,
    },
    /// 成员频道组变更通知（`notifyclientchannelgroupchanged`）。
    ClientChannelGroupChanged {
        epoch: u64,
        client_id: i32,
        channel_id: u64,
        channel_group_id: u64,
        inherited_channel_id: u64,
    },
    Disconnected {
        epoch: u64,
        message: String,
        removed: Option<tsclient_rs::RemovedError>,
        banned_connect: Option<connect::ConnectBanInfo>,
        should_retry: bool,
    },
    Kicked {
        epoch: u64,
        event: tsclient_rs::KickedEvent,
    },
    ClientLeft {
        epoch: u64,
        id: i32,
        previous_is_server_query: Option<bool>,
    },
    PluginCommand {
        epoch: u64,
        event: PluginCommandEvent,
    },
    /// `tsclient_rs::stream::Streams` 总线事件（流启动、更新、结束、观众变更、告警或错误）。
    StreamsBusEvent {
        epoch: u64,
        event: tsclient_rs::stream::StreamsEvent,
    },
    /// `Streams::watch` 异步等待推流端应答完成。
    WatchResolved {
        epoch: u64,
        stream_epoch: u64,
        watch_id: u64,
        stream_id: String,
        outcome: Result<streams::StreamViewHandle, tsclient_rs::stream::StreamError>,
    },
    /// 观看端对端句柄（`tsclient_rs::stream::StreamView`）收到的信令或关闭事件。
    ViewerPeerEvent {
        epoch: u64,
        stream_epoch: u64,
        watch_id: u64,
        stream_id: String,
        event: tsclient_rs::stream::PeerEvent,
    },
    /// 本地发布流收到的观看请求或结束事件。
    PublishedStreamEvent {
        epoch: u64,
        stream_epoch: u64,
        stream_id: String,
        event: streams::PublishedEvent,
    },
    /// 远端观众撤回等待中的加入请求，或发布流因结束而关闭请求。
    JoinRequestClosed {
        epoch: u64,
        stream_epoch: u64,
        stream_id: String,
        viewer_clid: i32,
        token: u64,
        cause: tsclient_rs::stream::JoinRequestCloseCause,
    },
    /// 本地推流单个已接受观众的信令或关闭事件。
    PublisherPeerEvent {
        epoch: u64,
        stream_epoch: u64,
        stream_id: String,
        viewer_clid: i32,
        token: u64,
        event: tsclient_rs::stream::PeerEvent,
    },
    /// `Streams::publish` 异步开启推流完成。
    StartScreenShareResolved {
        epoch: u64,
        stream_epoch: u64,
        publish_token: u64,
        outcome: Result<streams::PublishedStreamHandle, tsclient_rs::stream::StreamError>,
        reply: oneshot::Sender<Result<(), SessionError>>,
    },
    /// `JoinRequest::accept` / `deny` 异步响应完成。
    StreamJoinResponseResolved(StreamJoinResponse),
    /// 屏幕共享控制/信令异步网络等待完成回投。
    StreamCommandFinished(streams::StreamCommandFinish),
    /// `notifyconnectioninfo`：服务器返回自身连接的权威统计。
    ConnectionInfo {
        epoch: u64,
        items: Vec<HashMap<String, String>>,
    },
    /// `initserver` / `notifyserveredited` / `notifyserverupdated` 带来的服务器图标变化。
    ServerInfoUpdated { epoch: u64, icon_id: Option<u32> },
    /// 当前连接的服务器自定义图标下载完成。
    ServerIconFetched {
        epoch: u64,
        server_id: String,
        icon_id: u32,
        result: Result<Vec<u8>, SessionError>,
    },
    /// 频道图标磁盘缓存异步读取完成。
    ChannelIconDiskLoaded {
        epoch: u64,
        server_id: String,
        icon_id: u32,
        bytes: Option<Vec<u8>>,
    },
    /// 当前连接的频道图标下载完成。
    ChannelIconFetched {
        epoch: u64,
        server_id: String,
        icon_id: u32,
        attempt: u8,
        result: Result<Vec<u8>, ImageFetchError>,
    },
    /// 启动阶段异步音频设备枚举完成。
    StartupAudioDevicesLoaded {
        keyed_inputs: Option<KeyedAudioInputs>,
        outputs: Option<Vec<AudioDeviceView>>,
    },
    /// 前端请求音频设备列表的后台枚举完成。
    AudioDevicesListed {
        result: AudioDeviceEnumeration,
        reply: oneshot::Sender<Result<AudioDevicesView, SessionError>>,
    },
    /// 后台刷新输入设备稳定指纹完成。
    InputDeviceKeysRefreshed {
        generation: u64,
        keyed_inputs: Option<KeyedAudioInputs>,
        clear_default_on_error: bool,
        emit_voice_state: bool,
    },
    SoundCueDecoded {
        kind: audio::cues::SoundCueKind,
        source_generation: u64,
        samples: Arc<[f32]>,
        gain: f32,
        bypass_deafen: bool,
    },
    CustomSoundCueImported {
        cue_id: String,
        result: Result<(String, Arc<[f32]>), SessionError>,
        reply: oneshot::Sender<Result<(), SessionError>>,
    },
    /// 频道图标瞬态失败退避到期，准备重新入队尝试。
    RetryChannelIcon {
        epoch: u64,
        server_id: String,
        icon_id: u32,
        attempt: u8,
    },
    /// 头像磁盘缓存异步读取完成。
    AvatarDiskLoaded(AvatarDiskLoad),
    /// 当前连接的头像远程拉取完成。
    AvatarFetched(AvatarFetchOutcome),
    /// 头像瞬态失败退避到期，准备重新入队尝试。
    RetryAvatarFetch(AvatarRetry),
    /// TS6 S3 频道文件上传 HTTP 阶段完成后，回交 Actor 串行发送 `s3ft_upload_done_notification`。
    CompleteS3Upload {
        epoch: u64,
        id: u64,
        info: tsclient_rs::S3FileUploadInfo,
        password: Option<String>,
        etag: Option<String>,
        abort: AbortSignal,
    },
    /// 单次 TCP 传输任务结束后，回交 Actor 清理服务端传输 ID 映射。
    TransferFinishedCleanup { id: u64 },
    /// 频道聊天图片磁盘缓存读取完成。
    ChannelImageDiskLoaded {
        epoch: u64,
        server_id: String,
        channel_id: u64,
        remote_path: String,
        bytes: Option<Vec<u8>>,
    },
    /// 频道聊天图片远端拉取完成。
    ChannelImageDownloaded {
        epoch: u64,
        server_id: String,
        channel_id: u64,
        remote_path: String,
        result: Result<Vec<u8>, SessionError>,
    },
    /// 开放协议延迟定时器触发（去抖尾随广播或失败单次重试）。
    OpenProtocolTimer { epoch: u64, token: TimerToken },
    /// 开放协议非阻塞发送结果回传，用于确认成功、防洪熔断或回滚限流状态。
    OpenProtocolSendResult {
        epoch: u64,
        plugin: &'static str,
        target_id: Option<i32>,
        receipt: SendReceipt,
        outcome: SendOutcome,
        error: Option<String>,
    },
    /// 节流/退避延迟后的自身语音状态上报。
    ReportVoiceFlags { epoch: u64, seq: u64 },
    /// 权限变更通知，经 actor 串行化以支持低占用休眠合并。
    #[cfg(test)]
    AccessChanged { epoch: u64 },
    /// `notifyclientneededpermissions` 推送的单条自身权限更新。
    OwnPermissionUpdated {
        epoch: u64,
        params: HashMap<String, String>,
    },
    /// 休眠期间跳过了周期目录轮询，唤醒前台后执行一次确定性权威快照同步。
    WakeupDirectorySync { epoch: u64 },
    /// 来自音频线程的非上行控制事件（状态/说话人/错误）。
    AudioControl(AudioEvent),
}

pub(crate) struct SessionAudio {
    pub voice: VoiceEngine,
    pub events: mpsc::Receiver<AudioEvent>,
    pub levels: crate::events::LevelPublisher,
    pub enabled: bool,
}

pub(crate) struct Actor {
    registry: ServerRegistry,
    identities: crate::identity::IdentityStore,
    store_path: PathBuf,
    events: broadcast::Sender<SessionEvent>,
    commands: mpsc::UnboundedSender<SessionCommand>,
    signals: mpsc::UnboundedSender<SessionSignal>,
    signal_rx: mpsc::UnboundedReceiver<SessionSignal>,
    audio_events: mpsc::Receiver<AudioEvent>,
    voice: VoiceEngine,
    levels: crate::events::LevelPublisher,
    logger: Arc<dyn Logger>,
    state: SessionState,
    client: Option<Arc<Client>>,
    self_client_id: Option<i32>,
    self_uid: Option<String>,
    self_channel_id: u64,
    active_server_id: Option<String>,
    active_connection_identity_id: Option<String>,
    transfer_target: Option<ServerTarget>,
    reconnect: ReconnectState,
    voice_state: VoiceStateView,
    /// 操作者手动设置的离开意图；测试麦克风期间对外有效状态另行叠加。
    manual_away: bool,
    /// 测试麦克风时向服务器声明的离开文案，随界面语言下发。
    mic_test_away_message: String,
    input_device: Option<String>,
    output_device: Option<String>,
    mic_gains: Vec<crate::settings::schema::DeviceMicGain>,
    member_audio: Vec<MemberAudioOverride>,
    member_audio_dirty: bool,
    last_member_audio_map: Vec<(i32, audio::member_audio::MemberAudioParams)>,
    sound_cues: SoundCuesSettings,
    sound_cues_dirty: bool,
    sound_cue_store: crate::sound_cues::SoundCueStore,
    show_server_query_clients: bool,
    channel_roster_channel_id: u64,
    channel_peers_snapshot: HashSet<i32>,
    #[cfg(test)]
    played_cues: Vec<(audio::cues::SoundCueKind, bool)>,
    known_input_keys: HashMap<String, String>,
    default_input_stable_key: Option<String>,
    active_input_stable_key: String,
    input_keys_refresh_gen: u64,
    audio_topology_debounce_until: Option<tokio::time::Instant>,
    audio_topology_notify_engine: bool,
    mic_gain_dirty: bool,
    capture_active: bool,
    playback_active: bool,
    mic_permitted: bool,
    audio_since: Instant,
    audio_enabled: bool,
    voice_tx_gate: Rc<RefCell<VoiceTxGate>>,
    directory: DirectoryState,
    fallback_sync_interval: Option<Duration>,
    last_directory_sync: Option<Instant>,
    dm_typing: DmTypingState,
    current_codec: i32,
    current_codec_quality: Option<i32>,
    last_priority_speakers: Vec<i32>,
    adaptive_fec: crate::network::AdaptiveFecController,
    last_connection_info_query: Option<Instant>,
    connection_info_denied: bool,
    next_transfer_id: u64,
    connection_epoch: u64,
    epoch: Arc<AtomicU64>,
    streams: StreamCoordinatorState,
    network_monitor: Option<crate::network::NetworkMonitor>,
    last_network_sample_error: Option<Instant>,
    open_protocol: OpenProtocolEngine,
    open_protocol_flood_halted: bool,
    #[cfg(test)]
    open_protocol_outbound_log: Vec<(&'static str, Option<i32>, String)>,
    voice_report: VoiceReportState,
    power: PowerSleepState,
    media: MediaTransferState,
    recent_messages: VecDeque<Arc<TextMessageView>>,
    recent_messages_server_id: Option<String>,
    has_more_history: bool,
    oldest_history_cursor: Option<u64>,
    next_message_seq: u64,
    active_transfers: Arc<AtomicUsize>,
    hydration: Arc<HydrationMirror>,
    connect_abort: Arc<ConnectAbortControl>,
    disconnect_tx: watch::Sender<u64>,
    disconnect_rx: watch::Receiver<u64>,
}

impl Actor {
    #[cfg(test)]
    pub(crate) fn new(
        store_path: PathBuf,
        registry: ServerRegistry,
        events: broadcast::Sender<SessionEvent>,
        commands: mpsc::UnboundedSender<SessionCommand>,
        audio: SessionAudio,
    ) -> Self {
        let active_transfers = Arc::new(AtomicUsize::new(0));
        let hydration = Arc::new(HydrationMirror::new(Arc::clone(&active_transfers)));
        let avatar_disk = Arc::new(crate::media::AvatarDiskQueue::new());
        Self::new_with_shared(
            store_path,
            registry,
            crate::identity::IdentityStore::in_memory_ephemeral(),
            events,
            commands,
            audio,
            avatar_disk,
            hydration,
            active_transfers,
        )
    }

    #[allow(clippy::too_many_arguments)]
    pub(crate) fn new_with_shared(
        store_path: PathBuf,
        registry: ServerRegistry,
        identities: crate::identity::IdentityStore,
        events: broadcast::Sender<SessionEvent>,
        commands: mpsc::UnboundedSender<SessionCommand>,
        audio: SessionAudio,
        avatar_disk: Arc<crate::media::AvatarDiskQueue>,
        hydration: Arc<HydrationMirror>,
        active_transfers: Arc<AtomicUsize>,
    ) -> Self {
        let SessionAudio {
            voice,
            events: audio_events,
            levels,
            enabled: audio_enabled,
        } = audio;
        let (signals, signal_rx) = mpsc::unbounded_channel();
        let (disconnect_tx, disconnect_rx) = watch::channel(0);
        let logger: Arc<dyn Logger> = Arc::new(EventLogger {
            events: events.clone(),
        });
        let active_server_ids: Vec<&str> = registry
            .profiles()
            .iter()
            .map(|profile| profile.id.as_str())
            .collect();
        let media =
            MediaTransferState::new_with_avatar_disk(&store_path, &active_server_ids, avatar_disk);
        let audio_sync_tx = commands.clone();
        SettingsManager::subscribe_audio(move |audio| {
            audio_sync_tx
                .send(SessionCommand::SyncAudioSettings(audio.clone()))
                .is_ok()
        });
        let query_sync_tx = commands.clone();
        SettingsManager::subscribe_show_server_query_clients(move |enabled| {
            query_sync_tx
                .send(SessionCommand::ShowServerQueryClientsChanged(enabled))
                .is_ok()
        });
        let (mut initial_audio, initial_show_server_query_clients) = if store_path
            .as_os_str()
            .is_empty()
        {
            (AudioSettings::default(), false)
        } else {
            match SettingsManager::with(|s| (s.audio.clone(), s.ui.show_server_query_clients)) {
                Ok(snapshot) => snapshot,
                Err(err) => {
                    tracing::debug!(
                        target: "session",
                        error = %err,
                        "settings manager unavailable during actor init; falling back to defaults"
                    );
                    (AudioSettings::default(), false)
                }
            }
        };
        initial_audio.normalize_mic_gains();
        initial_audio.normalize_member_audio();
        initial_audio.normalize_sound_cues();
        let initial_input_device = normalize_device_id(initial_audio.input_device_id.clone());
        let initial_output_device = normalize_device_id(initial_audio.output_device_id.clone());
        let initial_active_input_key = match initial_input_device.as_deref() {
            Some(id) => audio::recovery::stable_device_memory_key(id, id, None, None, None),
            None => audio::recovery::DEFAULT_DEVICE_MEMORY_KEY.to_string(),
        };
        let initial_mic_gain_db = initial_audio.mic_gain_for(&initial_active_input_key);
        let initial_mic_gains = initial_audio.mic_gains;
        let initial_member_audio = initial_audio.member_audio;
        let initial_sound_cues = initial_audio.sound_cues;
        let _ = voice.set_vad_config(
            initial_audio.vad_threshold,
            initial_audio.vad_hangover_frames,
        );
        let _ = voice.set_noise_suppression(initial_audio.noise_suppression);
        let _ = voice.set_mic_gain_db(initial_mic_gain_db);
        let initial_voice_state = VoiceStateView {
            mic_gain_db: initial_mic_gain_db,
            ..VoiceStateView::default()
        };
        let actor = Self {
            registry,
            identities,
            store_path,
            events,
            commands,
            signals,
            signal_rx,
            audio_events,
            voice,
            levels,
            logger,
            state: SessionState::Disconnected,
            client: None,
            self_client_id: None,
            self_uid: None,
            self_channel_id: 0,
            active_server_id: None,
            active_connection_identity_id: None,
            transfer_target: None,
            reconnect: ReconnectState::default(),
            voice_state: initial_voice_state,
            manual_away: false,
            mic_test_away_message: String::new(),
            input_device: initial_input_device,
            output_device: initial_output_device,
            mic_gains: initial_mic_gains,
            member_audio: initial_member_audio,
            member_audio_dirty: false,
            last_member_audio_map: Vec::new(),
            sound_cues: initial_sound_cues,
            sound_cues_dirty: false,
            sound_cue_store: crate::sound_cues::SoundCueStore::new(),
            show_server_query_clients: initial_show_server_query_clients,
            channel_roster_channel_id: 0,
            channel_peers_snapshot: HashSet::new(),
            #[cfg(test)]
            played_cues: Vec::new(),
            known_input_keys: HashMap::new(),
            default_input_stable_key: None,
            active_input_stable_key: initial_active_input_key,
            input_keys_refresh_gen: 0,
            audio_topology_debounce_until: None,
            audio_topology_notify_engine: false,
            mic_gain_dirty: false,
            capture_active: false,
            playback_active: false,
            mic_permitted: true,
            audio_since: Instant::now(),
            audio_enabled,
            voice_tx_gate: Rc::new(RefCell::new(VoiceTxGate::default())),
            directory: DirectoryState::default(),
            fallback_sync_interval: Some(crate::LIVE_VIEW_SNAPSHOT_INTERVAL),
            last_directory_sync: None,
            dm_typing: DmTypingState::default(),
            current_codec: VOICE_CODEC,
            current_codec_quality: None,
            last_priority_speakers: Vec::new(),
            adaptive_fec: crate::network::AdaptiveFecController::new(),
            last_connection_info_query: None,
            connection_info_denied: false,
            next_transfer_id: 1,
            connection_epoch: 0,
            epoch: Arc::new(AtomicU64::new(0)),
            streams: StreamCoordinatorState::default(),
            network_monitor: None,
            last_network_sample_error: None,
            open_protocol: new_open_protocol_engine(),
            open_protocol_flood_halted: false,
            #[cfg(test)]
            open_protocol_outbound_log: Vec::new(),
            voice_report: VoiceReportState::default(),
            power: PowerSleepState::default(),
            media,
            recent_messages: VecDeque::new(),
            recent_messages_server_id: None,
            has_more_history: false,
            oldest_history_cursor: None,
            next_message_seq: 1,
            active_transfers,
            hydration,
            connect_abort: Arc::new(ConnectAbortControl::new()),
            disconnect_tx,
            disconnect_rx,
        };
        actor.publish_hydration_snapshot();
        actor
    }

    pub(crate) fn set_connect_abort(&mut self, connect_abort: Arc<ConnectAbortControl>) {
        self.connect_abort = connect_abort;
    }

    pub(crate) fn set_fallback_sync_interval(&mut self, interval: Option<Duration>) {
        self.fallback_sync_interval = interval;
    }

    pub(crate) fn set_transfer_aborts(
        &mut self,
        aborts: Arc<parking_lot::Mutex<HashMap<u64, AbortSignal>>>,
    ) {
        self.media.set_transfer_aborts(aborts);
    }

    pub(crate) async fn run(&mut self, mut commands: mpsc::UnboundedReceiver<SessionCommand>) {
        let mut snapshots = tokio::time::interval(crate::SNAPSHOT_INTERVAL);
        snapshots.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
        // interval 的第一次 tick 立即就绪；消费掉，避免刚启动就发空快照。
        snapshots.tick().await;

        let mut fec_telemetry = tokio::time::interval(telemetry::FEC_TELEMETRY_INTERVAL);
        fec_telemetry.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
        fec_telemetry.tick().await;

        let mut dm_typing_sweep = tokio::time::interval(messaging::DM_TYPING_SWEEP_INTERVAL);
        dm_typing_sweep.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
        dm_typing_sweep.tick().await;

        self.sync_voice_gate();
        self.schedule_startup_audio_devices();
        let (_, dummy_rx) = mpsc::channel(1);
        let mut audio_rx = std::mem::replace(&mut self.audio_events, dummy_rx);
        let (stop_audio_tx, mut stop_audio_rx) = oneshot::channel::<()>();
        let audio_gate = Rc::clone(&self.voice_tx_gate);
        let audio_signals = self.signals.clone();
        // 在同一个单线程 LocalSet 上独立泵取 audio_events，避免慢速网络 .await 阻塞语音发送。
        let audio_pump = tokio::task::spawn_local(async move {
            loop {
                tokio::select! {
                    biased;
                    _ = &mut stop_audio_rx => break,
                    event = audio_rx.recv() => match event {
                        Some(AudioEvent::Outbound { codec, data, produced_at }) => {
                            audio_gate.borrow_mut().dispatch_outbound(
                                codec,
                                data,
                                produced_at,
                                Instant::now(),
                            );
                        }
                        Some(other) => {
                            let _ = audio_signals.send(SessionSignal::AudioControl(other));
                        }
                        None => break,
                    }
                }
            }
        });

        loop {
            let now = tokio::time::Instant::now();
            if self.media.can_start_next_image(now) {
                self.start_next_image();
            }
            let pacer_deadline = self.media.next_pacer_deadline(now);
            let audio_topology_deadline = self.audio_topology_debounce_until;

            tokio::select! {
                command = commands.recv() => {
                    match command {
                        Some(SessionCommand::Shutdown) => {
                            self.media.cancel_active_image();
                            break;
                        }
                        Some(command) => {
                            let skip_image_interrupt = matches!(
                                command,
                                SessionCommand::FetchAvatar { .. }
                                    | SessionCommand::FetchIcon { .. }
                                    | SessionCommand::FetchChannelImage { .. }
                                    | SessionCommand::NotifyAudioDevicesChanged
                            );
                            if !skip_image_interrupt {
                                self.media.interrupt_active_image();
                                self.media.pacer.defer_for_interactive(tokio::time::Instant::now());
                            }
                            if !self.handle(command).await {
                                break;
                            }
                        }
                        None => {
                            self.media.cancel_active_image();
                            break;
                        }
                    }
                }
                signal = self.signal_rx.recv() => {
                    if let Some(signal) = signal {
                        self.handle_signal(signal).await;
                    }
                }
                result = self.media.poll_active_image() => {
                    let reply = self.media.take_active_image_reply();
                    self.finish_server_image(result, reply);
                }
                _ = snapshots.tick() => {
                    self.handle_snapshot_tick().await;
                }
                _ = fec_telemetry.tick() => {
                    self.handle_fec_telemetry_tick().await;
                }
                _ = dm_typing_sweep.tick() => {
                    self.sweep_expired_dm_typing(Instant::now());
                }
                _ = async {
                    match pacer_deadline {
                        Some(deadline) => tokio::time::sleep_until(deadline).await,
                        None => std::future::pending::<()>().await,
                    }
                } => {
                    self.pump_channel_image_downloads().await;
                }
                _ = async {
                    match audio_topology_deadline {
                        Some(deadline) => tokio::time::sleep_until(deadline).await,
                        None => std::future::pending::<()>().await,
                    }
                } => {
                    self.audio_topology_debounce_until = None;
                    self.handle_audio_devices_topology_changed();
                }
            }
        }
        let _ = stop_audio_tx.send(());
        let _ = audio_pump.await;
        self.teardown().await;
    }

    pub(super) async fn handle_snapshot_tick(&mut self) {
        if !matches!(self.state, SessionState::Connected { .. }) {
            return;
        }
        let Some(fallback_interval) = self.fallback_sync_interval else {
            return;
        };
        if self.power.is_sleeping() {
            self.power.mark_directory_poll_skipped();
            return;
        }
        let view_live = self
            .client
            .as_ref()
            .is_some_and(|client| client.view().status() == tsclient_rs::ViewStatus::Live);
        if view_live {
            let now = Instant::now();
            if let Some(last) = self.last_directory_sync
                && now.saturating_duration_since(last) < fallback_interval
            {
                return;
            }
            self.media.interrupt_active_image();
            self.poll_fallback_snapshot().await;
        } else {
            self.media.interrupt_active_image();
            self.poll_snapshot().await;
        }
    }
}

impl Actor {
    pub(super) fn connected(&self) -> Result<Arc<Client>, SessionError> {
        self.client.clone().ok_or(SessionError::NotConnected)
    }
    pub(super) fn set_state(&mut self, state: SessionState) {
        self.state = state.clone();
        self.apply_level_scope(self.level_scope());
        self.sync_voice_gate();
        self.emit(SessionEvent::State {
            state,
            connection_epoch: self.connection_epoch,
            connected_identity_id: self.active_connection_identity_id.clone(),
        });
        // 测试麦克风期间连上或断开服务器时，对外有效的离开状态随之切换。
        if self.refresh_effective_away() {
            self.emit_voice_state();
        }
    }
    pub(super) fn emit_voice_state(&self) {
        self.sync_voice_gate();
        self.emit(SessionEvent::Voice(self.voice_state.clone()));
    }

    pub(super) fn emit(&self, event: SessionEvent) {
        self.sync_hydration_for_event(&event);
        emit(&self.events, event);
    }

    pub(crate) fn publish_hydration_snapshot(&self) {
        self.hydration.replace(self.build_hydration_mirror_state());
    }

    pub(in crate::actor) fn is_client_visible(&self, client: &ClientView) -> bool {
        self.show_server_query_clients || !client.is_server_query
    }

    pub(in crate::actor) fn visible_clients(&self, clients: &[ClientView]) -> Vec<ClientView> {
        if self.show_server_query_clients {
            return clients.to_vec();
        }
        clients
            .iter()
            .filter(|client| self.is_client_visible(client))
            .cloned()
            .collect()
    }

    pub(in crate::actor) fn visible_client_arcs(
        &self,
        clients: &[Arc<ClientView>],
    ) -> Vec<Arc<ClientView>> {
        if self.show_server_query_clients {
            return clients.to_vec();
        }
        clients
            .iter()
            .filter(|client| self.is_client_visible(client))
            .cloned()
            .collect()
    }

    pub(in crate::actor) fn visible_clients_equal(
        &self,
        prev: &[Arc<ClientView>],
        next: &[ClientView],
    ) -> bool {
        prev.iter()
            .map(Arc::as_ref)
            .filter(|client| self.is_client_visible(client))
            .eq(next.iter().filter(|client| self.is_client_visible(client)))
    }

    pub(in crate::actor) fn set_show_server_query_clients(&mut self, enabled: bool) {
        if self.show_server_query_clients == enabled {
            return;
        }
        self.show_server_query_clients = enabled;
        tracing::info!(
            target: "session",
            enabled,
            "updated show_server_query_clients"
        );
        if self.self_channel_id != 0 && self.channel_roster_channel_id == self.self_channel_id {
            self.rebuild_channel_peers_silently(self.self_channel_id);
        }
        if matches!(self.state, SessionState::Connected { .. })
            && let Some((channels, clients)) = self.directory.snapshot_clone()
        {
            self.emit_ui_snapshot(channels, clients, false);
        }
    }

    pub(super) fn sync_hydration_directory(&self) {
        if !matches!(self.state, SessionState::Connected { .. }) {
            self.hydration.update(|snap| {
                snap.channels = None;
                snap.clients.clear();
                snap.clients.shrink_to_fit();
            });
            return;
        }
        if let Some((channels, clients)) = self.directory.snapshot_arcs() {
            let visible = self.visible_client_arcs(&clients);
            self.hydration.update(|snap| {
                snap.channels = Some(channels);
                snap.clients = visible;
            });
        }
    }

    pub(super) fn sync_hydration_channels(&self) {
        if !matches!(self.state, SessionState::Connected { .. }) {
            self.hydration.update(|snap| {
                snap.channels = None;
                snap.clients.clear();
                snap.clients.shrink_to_fit();
            });
            return;
        }
        if let Some(channels) = self.directory.snapshot_channels_arc() {
            self.hydration.update(|snap| {
                snap.channels = Some(channels);
            });
        }
    }

    pub(super) fn sync_hydration_directory_event(&self, event: &SessionEvent) {
        if !matches!(self.state, SessionState::Connected { .. }) {
            self.hydration.update(|snap| {
                snap.channels = None;
                snap.clients.clear();
                snap.clients.shrink_to_fit();
            });
            return;
        }
        match event {
            SessionEvent::ClientJoined(client) | SessionEvent::ClientMoved(client) => {
                if !self.is_client_visible(client) {
                    self.hydration.update(|snap| {
                        snap.clients.retain(|existing| existing.id != client.id);
                    });
                } else if let Some(shared) = self.directory.snapshot_client_arc(client.id) {
                    self.hydration.update(|snap| {
                        snapshot::upsert_sorted_client_arc(&mut snap.clients, shared);
                    });
                }
            }
            SessionEvent::ClientUpdated(client) => {
                if !self.is_client_visible(client) {
                    self.hydration.update(|snap| {
                        snap.clients.retain(|existing| existing.id != client.id);
                    });
                } else if let Some(shared) = self.directory.snapshot_client_arc(client.id) {
                    let mut updated = false;
                    self.hydration.update(|snap| {
                        updated = snapshot::update_existing_sorted_client_arc(
                            &mut snap.clients,
                            Arc::clone(&shared),
                        );
                    });
                    if !updated {
                        self.sync_hydration_directory();
                    }
                }
            }
            SessionEvent::ClientLeft { id } => {
                self.hydration.update(|snap| {
                    snap.clients.retain(|client| client.id != *id);
                });
            }
            SessionEvent::Channels { .. } => {
                self.sync_hydration_channels();
            }
            _ => {
                self.sync_hydration_directory();
            }
        }
    }

    fn sync_hydration_for_event(&self, event: &SessionEvent) {
        match event {
            SessionEvent::State { .. } => {
                self.publish_hydration_snapshot();
            }
            SessionEvent::Servers(servers) => {
                let servers = servers.clone();
                let server_icons = self.media.list_server_icon_arcs();
                self.hydration.update(|snap| {
                    snap.servers = servers;
                    snap.server_icons = server_icons;
                });
            }
            SessionEvent::Identities(identities) => {
                let identities = identities.clone();
                self.hydration.update(|snap| {
                    snap.identities = identities;
                });
            }
            SessionEvent::ServerIconUpdated { .. } => {
                let server_icons = self.media.list_server_icon_arcs();
                self.hydration.update(|snap| {
                    snap.server_icons = server_icons;
                });
            }
            SessionEvent::Snapshot { .. } => {
                self.sync_hydration_directory();
            }
            SessionEvent::Channels { .. } => {
                self.sync_hydration_channels();
            }
            SessionEvent::ClientJoined(_)
            | SessionEvent::ClientLeft { .. }
            | SessionEvent::ClientMoved(_)
            | SessionEvent::ClientUpdated(_) => {
                self.sync_hydration_directory_event(event);
            }
            SessionEvent::History { .. } => {
                let messages = self.recent_messages.clone();
                let has_more = self.has_more_history;
                let oldest = self.oldest_history_cursor;
                let latest_seq = self.next_message_seq.saturating_sub(1);
                self.hydration.update(|snap| {
                    snap.messages = messages;
                    snap.has_more_history = has_more;
                    snap.oldest_history_cursor = oldest;
                    snap.latest_message_seq = latest_seq;
                });
            }
            SessionEvent::TextMessage(msg) => {
                let shared_msg = self
                    .recent_messages
                    .back()
                    .filter(|last| {
                        last.seq == msg.seq && last.at == msg.at && last.message == msg.message
                    })
                    .cloned()
                    .unwrap_or_else(|| Arc::new(msg.clone()));
                let has_more = self.has_more_history;
                let oldest = self.oldest_history_cursor;
                let latest_seq = self.next_message_seq.saturating_sub(1);
                self.hydration.update(|snap| {
                    while snap.messages.len() >= crate::HISTORY_LIMIT {
                        snap.messages.pop_front();
                    }
                    snap.messages.push_back(shared_msg);
                    snap.has_more_history = has_more;
                    snap.oldest_history_cursor = oldest;
                    snap.latest_message_seq = latest_seq;
                });
            }
            SessionEvent::Voice(voice) => {
                let voice = voice.clone();
                let self_speaking = self.power.latest_self_speaking() && self.voice_gate_open();
                self.hydration.update(|snap| {
                    snap.voice = voice;
                    snap.self_speaking = self_speaking;
                });
            }
            SessionEvent::MemberAudioChanged(overrides) => {
                let overrides = overrides.clone();
                self.hydration.update(|snap| {
                    snap.member_audio = overrides;
                });
            }
            SessionEvent::SoundCuesChanged(cues) => {
                let cues = cues.clone();
                self.hydration.update(|snap| {
                    snap.sound_cues = cues;
                });
            }
            SessionEvent::Speaking { client_ids } => {
                let speaking = if matches!(self.state, SessionState::Connected { .. }) {
                    client_ids.clone()
                } else {
                    Vec::new()
                };
                self.hydration.update(|snap| {
                    snap.speaking = speaking;
                });
            }
            SessionEvent::SelfSpeaking { speaking } => {
                let speaking = *speaking && self.voice_gate_open();
                self.hydration.update(|snap| {
                    snap.self_speaking = speaking;
                });
            }
            SessionEvent::Typing { peers } => {
                let peers = if matches!(self.state, SessionState::Connected { .. }) {
                    peers.clone()
                } else {
                    Vec::new()
                };
                self.hydration.update(|snap| {
                    snap.typing_peers = peers;
                });
            }
            SessionEvent::Streams { streams, watching } => {
                let (streams, watching) = if matches!(self.state, SessionState::Connected { .. }) {
                    (streams.clone(), watching.clone())
                } else {
                    (Vec::new(), None)
                };
                self.hydration.update(|snap| {
                    snap.streams = streams;
                    snap.watching_stream_id = watching;
                });
            }
            SessionEvent::Network(telemetry) => {
                let telemetry =
                    matches!(self.state, SessionState::Connected { .. }).then(|| telemetry.clone());
                self.hydration.update(|snap| {
                    snap.network = telemetry;
                });
            }
            SessionEvent::IdentityUpgrade { .. } | SessionEvent::IdentityUpgraded { .. } => {
                let target = self.reconnect.identity_upgrade_target();
                let identity_id = self
                    .reconnect
                    .identity_upgrade_identity_id()
                    .map(str::to_string);
                self.hydration.update(|snap| {
                    snap.identity_upgrade_target = target;
                    snap.identity_upgrade_identity_id = identity_id;
                });
            }
            SessionEvent::SecretsStoreState { .. }
            | SessionEvent::ConnectPasswordRequired { .. }
            | SessionEvent::AvatarUpdated { .. }
            | SessionEvent::ChannelDescriptionsInvalidated { .. }
            | SessionEvent::Poked { .. }
            | SessionEvent::Kicked { .. }
            | SessionEvent::AudioDevicesReset { .. }
            | SessionEvent::AudioDevicesChanged
            | SessionEvent::Levels { .. }
            | SessionEvent::TransferStarted { .. }
            | SessionEvent::TransferProgress { .. }
            | SessionEvent::TransferFinished { .. }
            | SessionEvent::StreamOffer { .. }
            | SessionEvent::StreamIceCandidate { .. }
            | SessionEvent::StreamEnded { .. }
            | SessionEvent::ScreenSharePublished { .. }
            | SessionEvent::ScreenShareStopped
            | SessionEvent::StreamViewerJoinRequested { .. }
            | SessionEvent::PublisherSignalReceived { .. }
            | SessionEvent::StreamViewerLeft { .. }
            | SessionEvent::AccessChanged
            | SessionEvent::Log { .. }
            | SessionEvent::Denied { .. }
            | SessionEvent::Failed { .. } => {}
        }
    }

    fn build_hydration_mirror_state(&self) -> HydrationMirrorState {
        let connected = matches!(self.state, SessionState::Connected { .. });
        let (channels, clients) = if connected {
            match self.directory.snapshot_arcs() {
                Some((channels, clients)) => (Some(channels), self.visible_client_arcs(&clients)),
                None => (None, Vec::new()),
            }
        } else {
            (None, Vec::new())
        };
        let (streams, watching_stream_id) = if connected {
            self.streams.last_streams_state()
        } else {
            (Vec::new(), None)
        };
        HydrationMirrorState {
            state: self.state.clone(),
            connection_epoch: self.connection_epoch,
            active_server_id: self.active_server_id.clone(),
            servers: self.registry.profiles().to_vec(),
            identities: self.identities.view(),
            connected_identity_id: self.active_connection_identity_id.clone(),
            server_icons: self.media.list_server_icon_arcs(),
            channels,
            clients,
            messages: self.recent_messages.clone(),
            has_more_history: self.has_more_history,
            oldest_history_cursor: self.oldest_history_cursor,
            latest_message_seq: self.next_message_seq.saturating_sub(1),
            voice: self.voice_state.clone(),
            speaking: if connected {
                self.power.latest_talkers().to_vec()
            } else {
                Vec::new()
            },
            self_speaking: self.power.latest_self_speaking() && self.voice_gate_open(),
            typing_peers: if connected {
                self.dm_typing.active_peers_at(Instant::now())
            } else {
                Vec::new()
            },
            streams,
            watching_stream_id,
            network: if connected {
                self.network_monitor
                    .as_ref()
                    .map(|monitor| monitor.snapshot(now_millis()))
            } else {
                None
            },
            identity_upgrade_target: self.reconnect.identity_upgrade_target(),
            identity_upgrade_identity_id: self
                .reconnect
                .identity_upgrade_identity_id()
                .map(str::to_string),
            power_mode: self.power.mode(),
            member_audio: self.member_audio.clone(),
            sound_cues: self.sound_cues.clone(),
        }
    }

    pub(super) fn build_hydration_snapshot(&self) -> SessionHydrationSnapshot {
        let active_transfer_count =
            u32::try_from(self.active_transfers.load(Ordering::Relaxed)).unwrap_or(u32::MAX);
        self.build_hydration_mirror_state()
            .to_hydration_snapshot(active_transfer_count)
    }

    fn apply_self_voice_flags_to_row(&mut self, row: &mut ClientView) {
        let local = self.local_voice_flags();
        let resolved = self.voice_report.resolve_self_flags(
            &local,
            row.input_muted,
            row.output_muted,
            row.away,
            row.away_message.as_deref(),
        );
        row.input_muted = Some(resolved.input_muted);
        row.output_muted = Some(resolved.output_muted);
        row.has_input_hardware = Some(local.input_hardware);
        row.has_output_hardware = Some(local.output_hardware);
        row.away = Some(resolved.away);
        row.away_message = resolved.row_away_message();
    }

    fn build_moved_client_view(&mut self, id: i32, channel_id: u64) -> ClientView {
        let mut client = self
            .directory
            .known_client_row(id)
            .or_else(|| {
                self.client
                    .as_ref()
                    .and_then(|client| client.view().client(id))
                    .map(ClientView::from)
            })
            .unwrap_or_else(|| ClientView {
                id,
                nickname: if Some(id) == self.self_client_id {
                    self.reconnect
                        .last_nickname()
                        .map(str::to_string)
                        .unwrap_or_default()
                } else {
                    String::new()
                },
                uid: if Some(id) == self.self_client_id {
                    self.self_uid.clone().unwrap_or_default()
                } else {
                    String::new()
                },
                channel_id,
                ..ClientView::default()
            });
        if client.channel_id != channel_id {
            client.channel_group_id = None;
            client.channel_group_inherited_channel_id = None;
            self.directory
                .note_client_moved_channel_cleared(id, channel_id);
        }
        client.channel_id = channel_id;
        if Some(id) == self.self_client_id {
            self.apply_self_voice_flags_to_row(&mut client);
        }
        self.enrich_client(&mut client);
        client
    }
}
pub(super) fn protocol_error(err: tsclient_rs::Error) -> SessionError {
    crate::channel_tools::protocol_error(err)
}

/// 协议库错误的稳定日志错误码：服务器错误取其数字 code，其余按类别归并。
pub(super) fn tsclient_error_code(err: &tsclient_rs::Error) -> String {
    match err {
        tsclient_rs::Error::ServerError { code, .. } => code.to_string(),
        tsclient_rs::Error::CommandTimeout { .. } => "timeout".into(),
        tsclient_rs::Error::NotConnected(_) => "not_connected".into(),
        _ => "protocol".into(),
    }
}

/// `SessionError` 的稳定日志错误码：已归一化的变体映射回服务器错误号，
/// `Protocol` 文本中带有 `(id=NNNN)` 时提取服务器错误号。
pub(crate) fn command_error_code(err: &SessionError) -> String {
    match err {
        SessionError::ChannelPasswordRequired => "781".into(),
        SessionError::ServerPasswordRequired => "1028".into(),
        SessionError::PrivilegeKeyInvalid => "3840".into(),
        SessionError::PrivilegeKeyPermissionDenied => "2568".into(),
        SessionError::PermissionDenied { .. } => "2568".into(),
        SessionError::MemberUnavailable => "member_unavailable".into(),
        SessionError::CannotKickSelf => "cannot_kick_self".into(),
        SessionError::GroupUnavailable => "group_unavailable".into(),
        SessionError::Timeout => "timeout".into(),
        SessionError::ConnectCancelled => "cancelled".into(),
        SessionError::ConnectRejected => "rejected".into(),
        SessionError::IdentityUpgradeStarted => "identity_upgrade_started".into(),
        SessionError::IdentityStoreLocked(_) => "identity_store_locked".into(),
        SessionError::IdentityNotFound(_) => "identity_not_found".into(),
        SessionError::IdentityCorrupted(_) => "identity_corrupted".into(),
        SessionError::IdentityAlreadyExists { .. } => "identity_already_exists".into(),
        SessionError::IdentityInUse => "identity_in_use".into(),
        SessionError::IdentityIsLast => "identity_is_last".into(),
        SessionError::IdentityUpgrading => "identity_upgrading".into(),
        SessionError::IdentityImportTooLarge { .. } => "identity_import_too_large".into(),
        SessionError::IdentityImportInvalid => "identity_import_invalid".into(),
        SessionError::IdentityImportReadFailed => "identity_import_read_failed".into(),
        SessionError::InvalidParameterSize => "1541".into(),
        SessionError::NotConnected => "not_connected".into(),
        SessionError::Closed => "closed".into(),
        SessionError::Protocol(text) => text
            .rsplit_once("(id=")
            .and_then(|(_, rest)| rest.strip_suffix(')'))
            .filter(|id| !id.is_empty() && id.bytes().all(|b| b.is_ascii_digit()))
            .map_or_else(|| "protocol".into(), str::to_string),
        _ => "error".into(),
    }
}

/// 命令处理器向 FFI 回送失败前统一落一条 WARN；成功结果原样转发。
fn reply_logged<T>(
    op: &'static str,
    reply: oneshot::Sender<Result<T, SessionError>>,
    result: Result<T, SessionError>,
) {
    if let Err(err) = &result {
        log_command_rejected(op, err);
    }
    let _ = reply.send(result);
}

/// 命令在分派层被拒绝（未连接、连接代次过期等）时落一条 WARN；
/// 协议调用本身的失败由各处理器或 `channel_tools` 记录，避免重复。
fn log_command_rejected(op: &'static str, err: &SessionError) {
    tracing::warn!(
        target: "session",
        op,
        code = command_error_code(err),
        error = %err,
        "session command failed"
    );
}

pub(super) fn now_millis() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|duration| duration.as_millis() as u64)
        .unwrap_or(0)
}

pub(super) fn emit(events: &broadcast::Sender<SessionEvent>, event: SessionEvent) {
    if let SessionEvent::Poked { message, .. } = &event {
        // 戳一戳正文与发送者昵称不入日志，只记录正文长度。
        tracing::info!(target: "session", message_len = message.len(), "received poke");
    }
    if let SessionEvent::Log { level, message } = &event {
        match level.as_str() {
            "error" => tracing::error!(target: "session", "{message}"),
            "warn" => tracing::warn!(target: "session", "{message}"),
            "debug" => tracing::debug!(target: "session", "{message}"),
            "trace" => tracing::trace!(target: "session", "{message}"),
            _ => tracing::info!(target: "session", "{message}"),
        }
        if matches!(level.as_str(), "debug" | "trace") {
            return;
        }
    }
    // 没有订阅者时事件直接丢弃，actor 不因此停下。
    let _ = events.send(event);
}

pub(super) struct EventLogger {
    pub(super) events: broadcast::Sender<SessionEvent>,
}

impl EventLogger {
    fn log(&self, level: &str, message: &str) {
        match level {
            "error" => tracing::error!(target: "tsclient", message = message),
            "warn" => tracing::warn!(target: "tsclient", message = message),
            "debug" => tracing::debug!(target: "tsclient", message = message),
            "trace" => tracing::trace!(target: "tsclient", message = message),
            _ => tracing::info!(target: "tsclient", message = message),
        }
        if matches!(level, "debug" | "trace") {
            return;
        }
        let _ = self.events.send(SessionEvent::Log {
            level: level.to_string(),
            message: message.to_string(),
        });
    }
}

impl Logger for EventLogger {
    fn debug(&self, msg: &str, _args: &[&dyn std::fmt::Display]) {
        self.log("debug", msg);
    }

    fn info(&self, msg: &str, _args: &[&dyn std::fmt::Display]) {
        self.log("info", msg);
    }

    fn warn(&self, msg: &str, _args: &[&dyn std::fmt::Display]) {
        self.log("warn", msg);
    }

    fn error(&self, msg: &str, _args: &[&dyn std::fmt::Display]) {
        self.log("error", msg);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn debug_and_trace_logs_do_not_cross_ffi_broadcast_channel() {
        let (events, mut rx) = broadcast::channel(16);
        let logger = EventLogger {
            events: events.clone(),
        };

        logger.log("debug", "suppressed tsclient debug");
        logger.log("trace", "suppressed tsclient trace");
        emit(
            &events,
            SessionEvent::Log {
                level: "debug".into(),
                message: "suppressed actor debug".into(),
            },
        );
        emit(
            &events,
            SessionEvent::Log {
                level: "trace".into(),
                message: "suppressed actor trace".into(),
            },
        );
        assert!(rx.try_recv().is_err());

        logger.log("info", "allowed tsclient info");
        emit(
            &events,
            SessionEvent::Log {
                level: "warn".into(),
                message: "allowed actor warn".into(),
            },
        );
        emit(
            &events,
            SessionEvent::Log {
                level: "error".into(),
                message: "allowed actor error".into(),
            },
        );

        let received: Vec<(String, String)> = std::iter::from_fn(|| rx.try_recv().ok())
            .filter_map(|ev| match ev {
                SessionEvent::Log { level, message } => Some((level, message)),
                _ => None,
            })
            .collect();
        assert_eq!(
            received,
            vec![
                ("info".into(), "allowed tsclient info".into()),
                ("warn".into(), "allowed actor warn".into()),
                ("error".into(), "allowed actor error".into()),
            ]
        );
    }

    #[tokio::test]
    async fn connect_abort_control_cancels_active_and_supersedes_stale_generation() {
        let control = Arc::new(ConnectAbortControl::new());
        let first_gen = control.begin_connect_request("connect A");
        let first_guard = control.install(first_gen);
        assert!(!first_guard.is_aborted());

        let second_gen = control.begin_connect_request("connect B");
        assert!(first_guard.is_aborted());
        // Stale generation installed after superseding is immediately aborted.
        let stale_guard = control.install(first_gen);
        assert!(stale_guard.is_aborted());

        let second_guard = control.install(second_gen);
        assert!(!second_guard.is_aborted());
        // Dropping first_guard must not clear second_guard's active slot.
        drop(first_guard);

        let wait_task = {
            let signal = Arc::clone(&second_guard.signal);
            tokio::spawn(async move {
                signal.wait_for_abort().await;
            })
        };
        control.abort_all("disconnect");
        tokio::time::timeout(Duration::from_millis(200), wait_task)
            .await
            .expect("abort_all must wake wait_for_abort immediately")
            .unwrap();
        assert!(second_guard.is_aborted());
    }

    #[test]
    fn hydration_mirror_directory_events_patch_incrementally_in_deep_sleep() {
        let mut actor = test_support::audio_actor();
        actor.set_state(SessionState::Connected {
            client_id: 1,
            channel_id: 10,
            screen_share_supported: false,
        });
        let ch10 = ChannelView {
            icon_id: None,
            id: 10,
            parent_id: 0,
            order: Some(0),
            name: "Lobby".into(),
            description: String::new(),
            max_clients: None,
            max_clients_limited: None,
            password_protected: Some(false),
        };
        let c1 = ClientView {
            id: 1,
            nickname: "Alice".into(),
            channel_id: 10,
            talk_power: 50,
            ..ClientView::default()
        };
        actor.commit_snapshot(vec![ch10], vec![c1], true);

        actor.set_power_mode(PowerMode::DeepSleep);

        let c2 = ClientView {
            id: 2,
            nickname: "Bob".into(),
            channel_id: 10,
            talk_power: 100,
            ..ClientView::default()
        };
        actor.directory.upsert_client(c2.clone());
        actor.emit_ui_directory_event(SessionEvent::ClientJoined(c2));

        let snap = actor.hydration.read_live().unwrap();
        assert_eq!(snap.clients.len(), 2);
        // Sorted by talk_power descending: Bob(100) then Alice(50).
        assert_eq!(snap.clients[0].id, 2);
        assert_eq!(snap.clients[1].id, 1);

        let mut c2_updated = snap.clients[0].clone();
        c2_updated.nickname = "Bobby".into();
        c2_updated.talk_power = 10;
        actor.directory.update_existing_client(c2_updated.clone());
        actor.emit_ui_directory_event(SessionEvent::ClientUpdated(c2_updated));

        let snap = actor.hydration.read_live().unwrap();
        assert_eq!(snap.clients[0].id, 1);
        assert_eq!(snap.clients[1].id, 2);
        assert_eq!(snap.clients[1].nickname, "Bobby");

        let ch10_renamed = ChannelView {
            icon_id: None,
            id: 10,
            parent_id: 0,
            order: Some(0),
            name: "Renamed".into(),
            description: String::new(),
            max_clients: None,
            max_clients_limited: None,
            password_protected: Some(false),
        };
        let emitted_channels = actor
            .directory
            .commit_channels_only(vec![ch10_renamed])
            .unwrap();
        actor.emit_ui_channels(emitted_channels, false);

        let snap = actor.hydration.read_live().unwrap();
        assert_eq!(snap.channels[0].name, "Renamed");
        assert_eq!(snap.clients.len(), 2);

        actor.directory.remove_client(2);
        actor.emit_ui_directory_event(SessionEvent::ClientLeft { id: 2 });
        let snap = actor.hydration.read_live().unwrap();
        assert_eq!(snap.clients.len(), 1);
        assert_eq!(snap.clients[0].id, 1);
    }

    #[test]
    fn hydration_mirror_shares_directory_and_messages_arcs_and_serves_lightweight_tray_snapshot() {
        let mut actor = test_support::audio_actor();
        actor.set_state(SessionState::Connected {
            client_id: 1,
            channel_id: 10,
            screen_share_supported: false,
        });
        let ch10 = ChannelView {
            icon_id: None,
            id: 10,
            parent_id: 0,
            order: Some(0),
            name: "Lobby".into(),
            description: "a".repeat(4096),
            max_clients: None,
            max_clients_limited: None,
            password_protected: Some(false),
        };
        let c1 = ClientView {
            id: 1,
            nickname: "Alice".into(),
            channel_id: 10,
            ..ClientView::default()
        };
        actor.commit_snapshot(vec![ch10], vec![c1], true);

        let msg = TextMessageView {
            seq: actor.alloc_message_seq(),
            history_cursor: 1,
            from: "Alice".into(),
            from_uid: "alice".into(),
            from_id: 1,
            message: "hello".into(),
            target_mode: 2,
            target_id: 10,
            peer_uid: String::new(),
            from_self: false,
            at: 100,
        };
        actor.push_recent_message(msg.clone());
        actor.emit(SessionEvent::TextMessage(msg));

        let (dir_channels, dir_clients) = actor.directory.snapshot_arcs().unwrap();
        {
            let guard = actor.hydration.snapshot.read();
            let state = guard.as_ref().unwrap();
            assert!(Arc::ptr_eq(state.channels.as_ref().unwrap(), &dir_channels));
            assert_eq!(state.clients.len(), 1);
            assert!(Arc::ptr_eq(&state.clients[0], &dir_clients[0]));
            assert_eq!(state.messages.len(), 1);
            assert!(Arc::ptr_eq(&state.messages[0], &actor.recent_messages[0]));
        }

        let tray = actor.hydration.read_tray_live().unwrap();
        assert_eq!(tray.channel_names, vec![(10, "Lobby".to_string())]);
    }

    #[test]
    fn single_client_directory_updates_preserve_untouched_client_arcs_without_full_clone() {
        let mut actor = test_support::audio_actor();
        actor.self_client_id = Some(1);
        actor.self_channel_id = 10;
        actor.set_state(SessionState::Connected {
            client_id: 1,
            channel_id: 10,
            screen_share_supported: false,
        });
        let ch10 = ChannelView {
            icon_id: None,
            id: 10,
            parent_id: 0,
            order: Some(0),
            name: "Lobby".into(),
            description: String::new(),
            max_clients: None,
            max_clients_limited: None,
            password_protected: Some(false),
        };
        let alice = ClientView {
            id: 1,
            uid: "alice-uid".into(),
            nickname: "Alice".into(),
            channel_id: 10,
            talk_power: 50,
            ..ClientView::default()
        };
        let bob = ClientView {
            id: 2,
            uid: "bob-uid".into(),
            nickname: "Bob".into(),
            channel_id: 10,
            talk_power: 40,
            ..ClientView::default()
        };
        let charlie = ClientView {
            id: 3,
            uid: "charlie-uid".into(),
            nickname: "Charlie".into(),
            channel_id: 10,
            talk_power: 30,
            ..ClientView::default()
        };
        actor.commit_snapshot(vec![ch10], vec![alice, bob, charlie], true);

        let alice_arc = actor.directory.snapshot_client_arc(1).unwrap();
        let charlie_arc = actor.directory.snapshot_client_arc(3).unwrap();

        let assert_shared_unchanged = |actor: &Actor, id: i32, expected: &Arc<ClientView>| {
            let dir_arc = actor.directory.snapshot_client_arc(id).unwrap();
            assert!(Arc::ptr_eq(&dir_arc, expected));
            let guard = actor.hydration.snapshot.read();
            let mirror_arc = guard
                .as_ref()
                .unwrap()
                .clients
                .iter()
                .find(|c| c.id == id)
                .unwrap();
            assert!(Arc::ptr_eq(mirror_arc, expected));
        };

        assert_shared_unchanged(&actor, 1, &alice_arc);
        assert_shared_unchanged(&actor, 3, &charlie_arc);

        // 1. ClientJoined in Foreground keeps Alice & Charlie Arcs untouched.
        let dave = ClientView {
            id: 4,
            uid: "dave-uid".into(),
            nickname: "Dave".into(),
            channel_id: 10,
            talk_power: 60,
            ..ClientView::default()
        };
        actor.directory.upsert_client(dave.clone());
        actor.emit_ui_directory_event(SessionEvent::ClientJoined(dave));
        assert_shared_unchanged(&actor, 1, &alice_arc);
        assert_shared_unchanged(&actor, 3, &charlie_arc);

        // 2. ClientMoved in DeepSleep keeps Alice & Charlie Arcs untouched.
        actor.set_power_mode(PowerMode::DeepSleep);
        let mut dave_moved = actor.directory.known_client_row(4).unwrap();
        dave_moved.channel_id = 20;
        actor.directory.upsert_client(dave_moved.clone());
        actor.emit_ui_directory_event(SessionEvent::ClientMoved(dave_moved));
        assert_shared_unchanged(&actor, 1, &alice_arc);
        assert_shared_unchanged(&actor, 3, &charlie_arc);

        // 3. ClientUpdated on Bob keeps Alice & Charlie Arcs untouched and shares Bob's new Arc.
        let mut bob_updated = actor.directory.known_client_row(2).unwrap();
        bob_updated.nickname = "Bobby".into();
        bob_updated.talk_power = 90;
        actor.directory.update_existing_client(bob_updated.clone());
        actor.emit_ui_directory_event(SessionEvent::ClientUpdated(bob_updated));
        assert_shared_unchanged(&actor, 1, &alice_arc);
        assert_shared_unchanged(&actor, 3, &charlie_arc);
        let bob_new_arc = actor.directory.snapshot_client_arc(2).unwrap();
        assert_shared_unchanged(&actor, 2, &bob_new_arc);

        // 4. Local voice flag update on Alice keeps Bob & Charlie Arcs untouched.
        actor.apply_muted(true).unwrap();
        assert_shared_unchanged(&actor, 2, &bob_new_arc);
        assert_shared_unchanged(&actor, 3, &charlie_arc);
        let alice_muted_arc = actor.directory.snapshot_client_arc(1).unwrap();
        assert!(!Arc::ptr_eq(&alice_muted_arc, &alice_arc));
        assert_eq!(alice_muted_arc.input_muted, Some(true));
        assert_shared_unchanged(&actor, 1, &alice_muted_arc);

        // 5. ClientLeft on Dave keeps Alice, Bob & Charlie Arcs untouched.
        actor.directory.remove_client(4);
        actor.emit_ui_directory_event(SessionEvent::ClientLeft { id: 4 });
        assert_shared_unchanged(&actor, 1, &alice_muted_arc);
        assert_shared_unchanged(&actor, 2, &bob_new_arc);
        assert_shared_unchanged(&actor, 3, &charlie_arc);

        // hydrate() materializes the exact sorted Vec<ClientView>.
        let hydrated = actor.hydration.read_live().unwrap();
        assert_eq!(
            hydrated.clients.iter().map(|c| c.id).collect::<Vec<_>>(),
            vec![2, 1, 3]
        );
        assert_eq!(hydrated.clients[0].nickname, "Bobby");
        assert_eq!(hydrated.clients[1].input_muted, Some(true));
    }
}
