//! 命令循环：所有协议操作在这里串行执行。

mod connect;
mod directory;
mod messaging;
mod open_protocol;
mod power;
mod snapshot;
mod streams;
mod telemetry;
#[cfg(test)]
pub(super) mod test_support;
#[cfg(test)]
mod tests_integration;
mod transfers;
mod voice;

use std::cell::RefCell;
use std::collections::{HashMap, VecDeque};
use std::path::PathBuf;
use std::pin::Pin;
use std::rc::Rc;
use std::sync::Arc;
use std::sync::atomic::{AtomicU64, AtomicUsize, Ordering};
use std::task::{Context, Poll};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use audio::engine::{AudioEvent, AudioStage, VoiceEngine};
use audio::format::{MAX_PACKET_BYTES, VOICE_CODEC, is_supported_codec};
use audio::playback::VoiceFrame;
#[cfg(test)]
use base64::Engine;
use proto::ConnectError;
use server::{ServerError, ServerProfile, ServerRegistry, ServerTarget};
use tokio::io::{AsyncRead, ReadBuf};
use tokio::sync::{broadcast, mpsc, oneshot, watch};
use tsclient_rs::open_protocol::{OpenProtocolEngine, SendOutcome, SendReceipt, TimerToken};
use tsclient_rs::{
    AbortSignal, ChannelInfo, Client, ClientInfo, Event as ProtocolEvent, FileDownloadInfo, Logger,
    PluginCommandEvent,
};

use crate::store::{self, identity_path};
use crate::streams::{StreamEndReason, StreamView};
use crate::{
    AudioDeviceView, AudioDevicesView, AudioSettings, BotCommandView, ChannelView, ClientType,
    ClientView, PowerMode, SessionCommand, SessionError, SessionEvent, SessionHydrationSnapshot,
    SessionState, SettingsManager, TextMessageView, TransferDirection, VoiceStateView,
};

use connect::{IdentityUpgradeFinish, ReconnectState, validate_port};
use directory::{ClientFlagsPatch, DirectoryState};
use messaging::DmTypingState;
use open_protocol::*;
use power::PowerSleepState;
use streams::StreamCoordinatorState;
use transfers::*;
use voice::*;

/// 音频线程到 actor 的事件队列，溢出时丢的是语音包而不是协议命令。
pub(crate) const AUDIO_EVENT_CAPACITY: usize = 64;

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
    ClientJoined {
        epoch: u64,
        client: ClientView,
        avatar_hash: Option<String>,
    },
    ClientMoved {
        epoch: u64,
        id: i32,
        channel_id: u64,
    },
    /// ViewStore 就绪或版本推进：触发 Actor 从 `Client::channels()` / `Client::clients()` 同步视图。
    ViewUpdated {
        epoch: u64,
        revision: u64,
    },
    /// 服务端取消了某个频道的订阅（`notifychannelunsubscribed`）。
    ChannelUnsubscribed {
        epoch: u64,
        channel_id: u64,
    },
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
    ChannelDescriptionChanged {
        epoch: u64,
        channel_id: u64,
    },
    /// 服务端频道密码状态变更通知（`notifychannelpasswordchanged`）。
    ChannelPasswordChanged {
        epoch: u64,
        channel_id: u64,
    },
    /// 私聊对端正在输入通知（`notifyclientchatcomposing`）。
    ClientChatComposing {
        epoch: u64,
        client_id: i32,
        uid: String,
    },
    /// 私聊对端关闭私聊通知（`notifyclientchatclosed`）。
    ClientChatClosed {
        epoch: u64,
        client_id: i32,
    },
    /// 成员属性差量或合并快照变更：经 Actor 统一处理头像三态补丁、自身权限组与语音标志。
    ClientUpdated {
        epoch: u64,
        event: Box<tsclient_rs::ClientUpdatedEvent>,
    },
    Disconnected {
        epoch: u64,
        message: String,
        removed: Option<tsclient_rs::RemovedError>,
        banned_connect: bool,
        should_retry: bool,
    },
    Kicked {
        epoch: u64,
        event: tsclient_rs::KickedEvent,
    },
    ClientLeft {
        epoch: u64,
        id: i32,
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
        outcome: Result<tsclient_rs::stream::StreamView, tsclient_rs::stream::StreamError>,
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
        event: tsclient_rs::stream::PublishedStreamEvent,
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
        outcome: Result<tsclient_rs::stream::PublishedStream, tsclient_rs::stream::StreamError>,
        reply: oneshot::Sender<Result<(), SessionError>>,
    },
    /// `JoinRequest::accept` / `deny` 异步响应完成。
    StreamJoinResponseResolved(StreamJoinResponse),
    /// 屏幕共享控制/信令异步网络等待完成回投。
    StreamCommandFinished {
        epoch: u64,
        stream_epoch: u64,
        require_matching_epoch: bool,
        outcome: Result<(), tsclient_rs::stream::StreamError>,
        reply: oneshot::Sender<Result<(), SessionError>>,
    },
    /// `notifyconnectioninfo`：服务器返回自身连接的权威统计。
    ConnectionInfo {
        epoch: u64,
        items: Vec<HashMap<String, String>>,
    },
    /// `initserver` / `notifyserveredited` / `notifyserverupdated` 带来的服务器图标变化。
    ServerInfoUpdated {
        epoch: u64,
        icon_id: Option<u32>,
    },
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
    TransferFinishedCleanup {
        id: u64,
    },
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
    OpenProtocolTimer {
        epoch: u64,
        token: TimerToken,
    },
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
    ReportVoiceFlags {
        epoch: u64,
        seq: u64,
    },
    /// 权限变更通知，经 actor 串行化以支持低占用休眠合并。
    AccessChanged {
        epoch: u64,
    },
    /// 休眠期间跳过了周期目录轮询，唤醒前台后执行一次确定性权威快照同步。
    WakeupDirectorySync {
        epoch: u64,
    },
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
    transfer_target: Option<ServerTarget>,
    dns_resolver: proto::HickoryDnsResolver,
    reconnect: ReconnectState,
    voice_state: VoiceStateView,
    /// 操作者手动设置的离开意图；测试麦克风期间对外有效状态另行叠加。
    manual_away: bool,
    /// 测试麦克风时向服务器声明的离开文案，随界面语言下发。
    mic_test_away_message: String,
    input_device: Option<String>,
    output_device: Option<String>,
    mic_gains: Vec<crate::settings::schema::DeviceMicGain>,
    known_input_keys: HashMap<String, String>,
    default_input_stable_key: Option<String>,
    active_input_stable_key: String,
    input_keys_refresh_gen: u64,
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
    recent_messages: VecDeque<TextMessageView>,
    recent_messages_server_id: Option<String>,
    next_message_seq: u64,
    active_transfers: Arc<AtomicUsize>,
    disconnect_tx: watch::Sender<u64>,
    disconnect_rx: watch::Receiver<u64>,
}

impl Actor {
    pub(crate) fn new(
        store_path: PathBuf,
        registry: ServerRegistry,
        events: broadcast::Sender<SessionEvent>,
        commands: mpsc::UnboundedSender<SessionCommand>,
        audio: SessionAudio,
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
        let media = MediaTransferState::new(&store_path, &active_server_ids);
        let mut initial_audio = if store_path.as_os_str().is_empty() {
            AudioSettings::default()
        } else {
            SettingsManager::with(|s| s.audio.clone()).unwrap_or_default()
        };
        initial_audio.normalize_mic_gains();
        let initial_input_device = normalize_device_id(initial_audio.input_device_id.clone());
        let initial_output_device = normalize_device_id(initial_audio.output_device_id.clone());
        let initial_active_input_key = match initial_input_device.as_deref() {
            Some(id) => audio::recovery::stable_device_memory_key(id, id, None, None, None),
            None => audio::recovery::DEFAULT_DEVICE_MEMORY_KEY.to_string(),
        };
        let initial_mic_gain_db = initial_audio.mic_gain_for(&initial_active_input_key);
        let initial_mic_gains = initial_audio.mic_gains;
        let _ = voice.set_vad_config(
            initial_audio.vad_threshold,
            initial_audio.vad_hangover_frames,
        );
        let _ = voice.set_noise_suppression(initial_audio.noise_suppression);
        let _ = voice.set_mic_gain_db(initial_mic_gain_db);
        let audio_sync_tx = commands.clone();
        SettingsManager::subscribe_audio(move |audio| {
            audio_sync_tx
                .send(SessionCommand::SyncAudioSettings(audio.clone()))
                .is_ok()
        });
        let initial_voice_state = VoiceStateView {
            mic_gain_db: initial_mic_gain_db,
            ..VoiceStateView::default()
        };
        Self {
            registry,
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
            transfer_target: None,
            dns_resolver: proto::HickoryDnsResolver::new(),
            reconnect: ReconnectState::default(),
            voice_state: initial_voice_state,
            manual_away: false,
            mic_test_away_message: String::new(),
            input_device: initial_input_device,
            output_device: initial_output_device,
            mic_gains: initial_mic_gains,
            known_input_keys: HashMap::new(),
            default_input_stable_key: None,
            active_input_stable_key: initial_active_input_key,
            input_keys_refresh_gen: 0,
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
            next_message_seq: 1,
            active_transfers: Arc::new(AtomicUsize::new(0)),
            disconnect_tx,
            disconnect_rx,
        }
    }

    pub(crate) fn set_fallback_sync_interval(&mut self, interval: Option<Duration>) {
        self.fallback_sync_interval = interval;
    }

    pub(crate) fn set_transfer_aborts(
        &mut self,
        aborts: Arc<std::sync::Mutex<HashMap<u64, AbortSignal>>>,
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
            if self.media.can_start_next_image() {
                self.start_next_image();
            }

            tokio::select! {
                command = commands.recv() => {
                    match command {
                        Some(SessionCommand::Shutdown) => {
                            self.media.cancel_active_image();
                            break;
                        }
                        Some(command) => {
                            let is_image_request = matches!(
                                command,
                                SessionCommand::FetchAvatar { .. }
                                    | SessionCommand::FetchIcon { .. }
                                    | SessionCommand::FetchChannelImage { .. }
                            );
                            if !is_image_request {
                                self.media.interrupt_active_image();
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
            .is_some_and(|client| client.view_status() == tsclient_rs::ViewStatus::Live);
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

    pub(super) async fn handle(&mut self, command: SessionCommand) -> bool {
        match command {
            SessionCommand::Shutdown => return false,
            SessionCommand::RegisterServer {
                label,
                address,
                options,
                reply,
            } => {
                let _ = reply.send(self.register(label, address, options).await);
            }
            SessionCommand::RemoveServer { id, reply } => {
                let _ = reply.send(self.remove(id).await);
            }
            SessionCommand::UpdateServer {
                id,
                label,
                address,
                options,
                reply,
            } => {
                let _ = reply.send(self.update_server(id, label, address, options));
            }
            SessionCommand::ResetSecretStore { reply } => {
                let _ = reply.send(self.reset_secret_store());
            }
            SessionCommand::ListServers { reply } => {
                let _ = reply.send(self.registry.profiles().to_vec());
            }
            SessionCommand::ListServerIcons { reply } => {
                let _ = reply.send(self.media.list_server_icons());
            }
            SessionCommand::LoadSelfAvatarSnapshot { reply } => {
                let (tx, rx) = oneshot::channel();
                self.media
                    .load_self_avatar_snapshot(self.store_path.clone(), move |bytes| {
                        let _ = tx.send(bytes);
                    });
                tokio::task::spawn_local(async move {
                    match rx.await {
                        Ok(bytes) => {
                            let _ = reply.send(Ok(bytes));
                        }
                        Err(_) => {
                            let _ = reply.send(Err(SessionError::Closed));
                        }
                    }
                });
            }
            SessionCommand::State { reply } => {
                let _ = reply.send(self.state.clone());
            }
            SessionCommand::Connect {
                id,
                nickname,
                options,
                reply,
            } => {
                if self.client.is_none() {
                    self.reconnect.begin_manual_connect(&id);
                }
                let _ = reply.send(self.connect(&id, &nickname, options, false).await);
            }
            SessionCommand::UsePrivilegeKey { token, reply } => {
                let _ = reply.send(self.use_privilege_key(token).await);
            }
            SessionCommand::RetryConnect { generation } => {
                if self.client.is_none()
                    && let Some(target) = self.reconnect.retry_target_for_generation(generation)
                {
                    let auth = target.to_reconnect_auth();
                    let _ = self.connect(&target.id, &target.nickname, auth, true).await;
                }
            }
            SessionCommand::Disconnect { reply } => {
                let _ = reply.send(self.disconnect().await);
            }
            SessionCommand::SendText {
                target_mode,
                target_id,
                message,
                reply,
            } => {
                let _ = reply.send(self.send_text(target_mode, target_id, message).await);
            }
            SessionCommand::SendChatComposing { client_id } => {
                let _ = self.send_chat_composing(client_id).await;
            }
            SessionCommand::ClosePrivateChat { client_id } => {
                let _ = self.close_private_chat(client_id).await;
            }
            SessionCommand::Poke {
                client_id,
                message,
                reply,
            } => {
                let _ = reply.send(self.poke_client(client_id, &message).await);
            }
            SessionCommand::Move {
                client_id,
                channel_id,
                password,
                reply,
            } => {
                let supplied_password = password.clone();
                let result = self.move_to_channel(client_id, channel_id, password).await;
                if result.is_ok() {
                    if self.self_client_id == Some(client_id) {
                        self.media
                            .record_channel_password(channel_id, supplied_password.as_deref());
                    }
                    if self.self_client_id == Some(client_id) && self.self_channel_id != channel_id
                    {
                        self.directory.reset_on_channel_change();
                    }
                    if self.self_client_id == Some(client_id) && channel_id != 0 {
                        self.ensure_channel_subscribed(channel_id).await;
                    }
                    let _ = self.refresh_snapshot(true).await;
                    if self.self_client_id == Some(client_id) && channel_id != 0 {
                        self.open_protocol_self_moved(channel_id);
                    }
                } else if self.self_client_id == Some(client_id)
                    && matches!(result, Err(SessionError::ChannelPasswordRequired))
                {
                    self.media.clear_channel_password(channel_id);
                }
                let _ = reply.send(result);
            }
            SessionCommand::ListChannels { reply } => {
                reply_logged("list_channels", reply, self.list_channels().await);
            }
            SessionCommand::ChannelDescription { channel_id, reply } => {
                if self.client.is_some() {
                    self.ensure_channel_subscribed(channel_id).await;
                }
                let _ = reply.send(self.channel_description(channel_id).await);
            }
            SessionCommand::SubscribeChannel { channel_id, reply } => {
                let result = match self.connected() {
                    Ok(_) => {
                        self.ensure_channel_subscribed(channel_id).await;
                        Ok(())
                    }
                    Err(err) => Err(err),
                };
                reply_logged("subscribe_channel", reply, result);
            }
            SessionCommand::ListClients { reply } => {
                reply_logged("list_clients", reply, self.list_clients().await);
            }
            SessionCommand::RequestSnapshot { reply } => {
                self.directory.reset_permissions();
                reply_logged("request_snapshot", reply, self.refresh_snapshot(true).await);
            }
            SessionCommand::SampleNetwork { reply } => {
                let _ = reply.send(self.sample_network().await);
            }
            SessionCommand::Access { reply } => {
                let result = match self.connected() {
                    Ok(client) => {
                        crate::channel_tools::access(&client, self.directory.channel_tools_mut())
                            .await
                            .map(|mut access| {
                                access.connection_epoch = Some(self.connection_epoch);
                                access
                            })
                    }
                    Err(error) => {
                        log_command_rejected("access", &error);
                        Err(error)
                    }
                };
                let _ = reply.send(result);
            }
            SessionCommand::Kick {
                uid,
                client_id,
                channel_id,
                target,
                reason,
                connection_epoch,
                reply,
            } => {
                let result = if connection_epoch != self.connection_epoch {
                    // 只记目标与理由长度，绝不记录踢出理由原文。
                    tracing::warn!(
                        target: "session",
                        op = "kick",
                        code = "stale_epoch",
                        target_clid = client_id,
                        channel_id,
                        reason_len = reason.len(),
                        command_epoch = connection_epoch,
                        current_epoch = self.connection_epoch,
                        "session command rejected: connection changed"
                    );
                    Err(SessionError::Protocol("connection changed".into()))
                } else {
                    match self.connected() {
                        Ok(client) => {
                            crate::channel_tools::kick(
                                &client,
                                self.directory.channel_tools_mut(),
                                &uid,
                                client_id,
                                channel_id,
                                target,
                                &reason,
                            )
                            .await
                        }
                        Err(error) => {
                            log_command_rejected("kick", &error);
                            Err(error)
                        }
                    }
                };
                let _ = reply.send(result);
            }
            SessionCommand::MemberGroups {
                uid,
                client_id,
                reply,
            } => {
                let result = match self.connected() {
                    Ok(client) => {
                        crate::channel_tools::member_groups(
                            &client,
                            &uid,
                            client_id,
                            self.directory.channel_tools_mut(),
                        )
                        .await
                    }
                    Err(error) => {
                        log_command_rejected("member_groups", &error);
                        Err(error)
                    }
                };
                let _ = reply.send(result);
            }
            SessionCommand::SetMemberGroup {
                uid,
                client_id,
                group_id,
                channel_id,
                kind,
                enabled,
                reply,
            } => {
                let result = match self.connected() {
                    Ok(client) => {
                        crate::channel_tools::set_member_group(
                            &client,
                            (&uid, client_id),
                            group_id,
                            channel_id,
                            kind,
                            enabled,
                            self.directory.channel_tools_mut(),
                        )
                        .await
                    }
                    Err(error) => {
                        log_command_rejected("set_member_group", &error);
                        Err(error)
                    }
                };
                let _ = reply.send(result);
            }
            SessionCommand::ListFiles {
                channel_id,
                path,
                password,
                reply,
            } => {
                let result = match self.connected() {
                    Ok(client) => {
                        self.ensure_channel_subscribed(channel_id).await;
                        let effective_password = self.media.resolved_channel_password(
                            channel_id,
                            (!password.is_empty()).then_some(password),
                        );
                        let listed = crate::channel_tools::files(
                            &client,
                            channel_id,
                            &path,
                            effective_password.as_deref().unwrap_or(""),
                        )
                        .await;
                        match &listed {
                            Ok(_) => self
                                .media
                                .record_channel_password(channel_id, effective_password.as_deref()),
                            Err(SessionError::ChannelPasswordRequired) => {
                                self.media.clear_channel_password(channel_id);
                            }
                            Err(_) => {}
                        }
                        listed
                    }
                    Err(error) => {
                        log_command_rejected("list_files", &error);
                        Err(error)
                    }
                };
                let _ = reply.send(result);
            }
            SessionCommand::SetMuted { muted, reply } => {
                let res = self.apply_muted(muted);
                let ok = res.is_ok();
                reply_logged("set_muted", reply, res);
                if ok {
                    self.request_state_update().await;
                }
            }
            SessionCommand::SetDeafened { deafened, reply } => {
                let res = self.apply_deafened(deafened);
                let ok = res.is_ok();
                reply_logged("set_deafened", reply, res);
                if ok {
                    self.request_state_update().await;
                }
            }
            SessionCommand::SetAway { away, reply } => {
                self.apply_away(away);
                let _ = reply.send(Ok(()));
                self.request_state_update().await;
            }
            SessionCommand::SetMicTest {
                enabled,
                away_message,
                reply,
            } => match self.set_mic_test(enabled, away_message) {
                Ok(report) => {
                    let _ = reply.send(Ok(()));
                    if report {
                        self.request_state_update().await;
                    }
                }
                Err(err) => reply_logged("set_mic_test", reply, Err(err)),
            },
            SessionCommand::SetPttMode { enabled, reply } => {
                reply_logged("set_ptt_mode", reply, self.set_ptt_mode(enabled));
            }
            SessionCommand::SetPttActive { active, reply } => {
                reply_logged("set_ptt_active", reply, self.set_ptt_active(active));
            }
            SessionCommand::CancelIdentityUpgrade { reply } => {
                self.reconnect.cancel_identity_upgrade();
                let _ = reply.send(Ok(()));
            }
            SessionCommand::IdentityUpgradeFinished {
                generation,
                level,
                error,
            } => match self
                .reconnect
                .finish_identity_upgrade(generation, level.is_some())
            {
                IdentityUpgradeFinish::StaleGeneration => return true,
                IdentityUpgradeFinish::Succeeded => {
                    if let Some(level) = level {
                        self.emit(SessionEvent::IdentityUpgraded { level });
                    }
                    self.schedule_reconnect();
                }
                IdentityUpgradeFinish::Failed => {
                    let detail = error.unwrap_or_else(|| "identity upgrade failed".into());
                    crate::log_warn!(error = detail; "identity upgrade failed");
                    self.emit(SessionEvent::Failed {
                        message: crate::notices::SESSION_IDENTITY_UPGRADE_FAILED.into(),
                    });
                    self.schedule_reconnect();
                }
            },
            SessionCommand::SetAutoReconnect { enabled, reply } => {
                self.reconnect.set_auto_reconnect(enabled);
                let _ = reply.send(Ok(()));
            }
            SessionCommand::ListAudioDevices { reply } => {
                self.spawn_list_audio_devices(reply);
            }
            SessionCommand::SetAudioDevices {
                input,
                output,
                reply,
            } => {
                reply_logged(
                    "set_audio_devices",
                    reply,
                    self.set_audio_devices(input, output),
                );
            }
            SessionCommand::SetMicGain {
                gain_db,
                persist,
                reply,
            } => {
                reply_logged("set_mic_gain", reply, self.set_mic_gain(gain_db, persist));
            }
            SessionCommand::SetMicPermitted { granted, reply } => {
                let changed = self.mic_permitted != granted;
                let res = self.set_mic_permitted(granted);
                let ok = res.is_ok();
                reply_logged("set_mic_permitted", reply, res);
                if ok && changed && self.client.is_some() {
                    self.request_state_update().await;
                }
            }
            SessionCommand::UploadFile {
                local_path,
                remote_path,
                channel_id,
                password,
                overwrite,
                reply,
            } => {
                let _ = reply.send(
                    self.upload_file(local_path, remote_path, channel_id, password, overwrite)
                        .await,
                );
            }
            SessionCommand::UploadAvatar { bytes, reply } => {
                let _ = reply.send(self.upload_avatar(bytes).await);
            }
            SessionCommand::DeleteAvatar { reply } => {
                let _ = reply.send(self.delete_avatar().await);
            }
            SessionCommand::FetchIcon { icon_id, reply } => {
                self.fetch_channel_icon(icon_id, reply);
            }
            SessionCommand::FetchAvatar { uid, reply } => {
                self.fetch_avatar(uid, reply);
            }
            SessionCommand::DownloadFile {
                remote_path,
                local_path,
                channel_id,
                password,
                reply,
            } => {
                let _ = reply.send(
                    self.download_file(remote_path, local_path, channel_id, password)
                        .await,
                );
            }
            SessionCommand::CancelTransfer { id, reply } => {
                let _ = reply.send(self.cancel_transfer(id).await);
            }
            SessionCommand::ChannelFileAccess { channel_id, reply } => {
                let result = match self.connected() {
                    Ok(client) => {
                        crate::channel_tools::channel_file_access(
                            &client,
                            self.directory.channel_tools_mut(),
                            channel_id,
                        )
                        .await
                    }
                    Err(error) => {
                        log_command_rejected("channel_file_access", &error);
                        Err(error)
                    }
                };
                let _ = reply.send(result);
            }
            SessionCommand::CreateDirectory {
                channel_id,
                path,
                password,
                reply,
            } => {
                let _ = reply.send(self.create_directory(channel_id, path, password).await);
            }
            SessionCommand::InspectDirectory {
                channel_id,
                path,
                password,
                reply,
            } => {
                let _ = reply.send(self.inspect_directory(channel_id, path, password).await);
            }
            SessionCommand::RenameFile {
                channel_id,
                old_path,
                new_path,
                is_directory,
                password,
                reply,
            } => {
                let _ = reply.send(
                    self.rename_file(channel_id, old_path, new_path, is_directory, password)
                        .await,
                );
            }
            SessionCommand::DeleteFile {
                channel_id,
                path,
                is_directory,
                password,
                reply,
            } => {
                let _ = reply.send(
                    self.delete_file(channel_id, path, is_directory, password)
                        .await,
                );
            }
            SessionCommand::UploadChannelImage {
                channel_id,
                bytes,
                password,
                reply,
            } => {
                let _ = reply.send(self.upload_channel_image(channel_id, bytes, password).await);
            }
            SessionCommand::FetchChannelImage {
                channel_id,
                remote_path,
                reply,
            } => {
                self.fetch_channel_image(channel_id, remote_path, reply);
            }
            SessionCommand::JoinStream {
                stream_id,
                source_clid,
                reply,
            } => {
                let _ = reply.send(self.join_stream(stream_id, source_clid));
            }
            SessionCommand::LeaveStream { stream_id, reply } => {
                self.leave_stream(stream_id, reply);
            }
            SessionCommand::SendStreamAnswer {
                stream_id,
                target_clid,
                sdp,
                reply,
            } => {
                self.send_stream_answer(stream_id, target_clid, sdp, reply);
            }
            SessionCommand::SendStreamIceCandidate {
                stream_id,
                target_clid,
                sdp,
                mid,
                m_line,
                reply,
            } => {
                self.send_stream_ice_candidate(stream_id, target_clid, sdp, mid, m_line, reply);
            }
            SessionCommand::StartScreenShare {
                name,
                audio,
                bitrate,
                viewer_limit,
                reply,
            } => {
                self.start_screen_share(name, audio, bitrate, viewer_limit, reply);
            }
            SessionCommand::StopScreenShare { reply } => {
                self.stop_screen_share(reply);
            }
            SessionCommand::RespondStreamJoinRequest {
                viewer_clid,
                accept,
                offer_sdp,
                reply,
            } => {
                self.respond_stream_join_request(viewer_clid, accept, offer_sdp, reply);
            }
            SessionCommand::SendPublisherIceCandidate {
                viewer_clid,
                sdp,
                mid,
                m_line,
                reply,
            } => {
                self.send_publisher_ice_candidate(viewer_clid, sdp, mid, m_line, reply);
            }
            SessionCommand::KickStreamViewer { viewer_clid, reply } => {
                self.kick_stream_viewer(viewer_clid, reply);
            }
            SessionCommand::QueryPeerIdentity { target_clid, reply } => {
                let _ = reply.send(self.query_peer_identity(target_clid));
            }
            SessionCommand::FetchBotCommands {
                target_clid,
                target_uid,
                reply,
            } => {
                let _ = reply.send(self.fetch_bot_commands(target_clid, &target_uid));
            }
            SessionCommand::SetPowerMode { mode, reply } => {
                self.set_power_mode(mode);
                let _ = reply.send(Ok(()));
            }
            SessionCommand::SyncAudioSettings(mut audio) => {
                if !self.store_path.as_os_str().is_empty()
                    && let Ok((input, output, mic_gains)) = SettingsManager::with(|s| {
                        (
                            s.audio.input_device_id.clone(),
                            s.audio.output_device_id.clone(),
                            s.audio.mic_gains.clone(),
                        )
                    })
                {
                    audio.input_device_id = input;
                    audio.output_device_id = output;
                    audio.mic_gains = mic_gains;
                }
                self.apply_audio_settings(&audio);
            }
            SessionCommand::Hydrate { reply } => {
                let _ = reply.send(self.build_hydration_snapshot());
            }
            SessionCommand::HandleHeadlessHotkey { action, pressed } => {
                self.handle_headless_hotkey(action, pressed).await;
            }
            SessionCommand::HandleHeadlessTrayAction { action } => {
                self.handle_headless_tray_action(action).await;
            }
        }
        true
    }
}

impl Actor {
    pub(super) async fn handle_signal(&mut self, signal: SessionSignal) {
        match signal {
            SessionSignal::TextMessage { epoch, mut message } => {
                if epoch != self.connection_epoch {
                    return;
                }
                self.resolve_text_message_routing(&mut message);
                if message.target_mode == 1 && !message.from_self && message.from_id > 0 {
                    self.clear_dm_typing_peer(message.from_id);
                }
                message.seq = self.alloc_message_seq();
                self.push_recent_message(message.clone());
                if let Some(server_id) = self.active_server_id.clone() {
                    let path = store::history_path(&self.store_path);
                    if let Err(message) = store::append_history(&path, &server_id, &message).await {
                        crate::log_warn!(error = message; "failed to write message history");
                        self.emit(SessionEvent::Failed {
                            message: crate::notices::SESSION_HISTORY_WRITE_FAILED.into(),
                        });
                    }
                }
                self.emit(SessionEvent::TextMessage(message));
            }
            SessionSignal::ClientJoined {
                epoch,
                mut client,
                avatar_hash,
            } => {
                if epoch != self.connection_epoch {
                    return;
                }
                if let Some(prev) = self.directory.known_client_row(client.id) {
                    if client.nickname.is_empty() && !prev.nickname.is_empty() {
                        client.nickname = prev.nickname;
                    }
                    if client.uid.is_empty() && !prev.uid.is_empty() {
                        client.uid = prev.uid;
                    }
                    if client.channel_id == 0 && prev.channel_id != 0 {
                        client.channel_id = prev.channel_id;
                    }
                    if client.talk_power == 0 && prev.talk_power != 0 {
                        client.talk_power = prev.talk_power;
                    }
                    client.input_muted = client.input_muted.or(prev.input_muted);
                    client.output_muted = client.output_muted.or(prev.output_muted);
                    client.output_only_muted = client.output_only_muted.or(prev.output_only_muted);
                    client.has_input_hardware =
                        client.has_input_hardware.or(prev.has_input_hardware);
                    client.has_output_hardware =
                        client.has_output_hardware.or(prev.has_output_hardware);
                    client.away = client.away.or(prev.away);
                    if client.away != Some(false) {
                        client.away_message = client.away_message.or(prev.away_message);
                    }
                    client.is_priority_speaker =
                        client.is_priority_speaker.or(prev.is_priority_speaker);
                    client.is_recording = client.is_recording.or(prev.is_recording);
                    client.icon_id = client.icon_id.or(prev.icon_id);
                    client.channel_group_id = client.channel_group_id.or(prev.channel_group_id);
                    if client.server_groups.is_empty() && !prev.server_groups.is_empty() {
                        client.server_groups = prev.server_groups;
                    }
                    client.country = client.country.or(prev.country);
                    client.is_streaming = client.is_streaming || prev.is_streaming;
                }
                self.sync_avatar_hash_from_join(&client.uid, avatar_hash);
                if Some(client.id) == self.self_client_id {
                    if client.channel_id == 0 && self.self_channel_id != 0 {
                        client.channel_id = self.self_channel_id;
                    }
                    if !client.uid.is_empty() {
                        self.self_uid = Some(client.uid.clone());
                    }
                    self.apply_self_voice_flags_to_row(&mut client);
                }
                let client_id = client.id;
                let client_channel_id = client.channel_id;
                self.open_protocol_peer_joined(client.id, &client.uid);
                self.enrich_client(&mut client);
                self.directory.upsert_client(client.clone());
                self.emit_ui_directory_event(SessionEvent::ClientJoined(client));
                self.record_client_channel(client_id, client_channel_id);
                self.sync_priority_speakers();
                self.sync_streams_view();
            }
            SessionSignal::ClientMoved {
                epoch,
                id,
                channel_id,
            } => {
                if epoch != self.connection_epoch {
                    return;
                }
                let moved_client = self.build_moved_client_view(id, channel_id);
                self.directory.upsert_client(moved_client.clone());
                let snapshot_emitted = if self.self_client_id == Some(id) {
                    self.on_self_moved(channel_id).await
                } else {
                    self.on_stream_peer_moved(id, channel_id);
                    false
                };
                if !snapshot_emitted {
                    self.emit_ui_directory_event(SessionEvent::ClientMoved(moved_client));
                }
                self.sync_priority_speakers();
            }
            SessionSignal::ClientLeft { epoch, id } => {
                if epoch == self.connection_epoch {
                    self.directory.remove_client(id);
                    self.clear_dm_typing_peer(id);
                    self.open_protocol_peer_left(id);
                    self.on_stream_peer_left(id);
                    self.sync_priority_speakers();
                    self.emit_ui_directory_event(SessionEvent::ClientLeft { id });
                }
            }
            SessionSignal::PluginCommand { epoch, event } => {
                if epoch != self.connection_epoch {
                    return;
                }
                self.handle_open_protocol_command(event);
            }
            SessionSignal::StreamsBusEvent { epoch, event } => {
                if epoch == self.connection_epoch {
                    self.handle_streams_bus_event(event);
                }
            }
            SessionSignal::WatchResolved {
                epoch,
                stream_epoch,
                watch_id,
                stream_id,
                outcome,
            } => {
                if epoch == self.connection_epoch && self.streams.matches_epoch(stream_epoch) {
                    self.handle_watch_resolved(watch_id, stream_id, outcome);
                } else if let Ok(view) = outcome
                    && !view.closed()
                {
                    tokio::task::spawn_local(async move {
                        let _ = view.leave().await;
                    });
                }
            }
            SessionSignal::ViewerPeerEvent {
                epoch,
                stream_epoch,
                watch_id,
                stream_id,
                event,
            } => {
                if epoch == self.connection_epoch && self.streams.matches_epoch(stream_epoch) {
                    self.handle_viewer_peer_event(watch_id, stream_id, event);
                }
            }
            SessionSignal::PublishedStreamEvent {
                epoch,
                stream_epoch,
                stream_id,
                event,
            } => {
                if epoch == self.connection_epoch && self.streams.matches_epoch(stream_epoch) {
                    self.handle_published_stream_event(stream_id, event);
                }
            }
            SessionSignal::JoinRequestClosed {
                epoch,
                stream_epoch,
                stream_id,
                viewer_clid,
                token,
                cause,
            } => {
                if epoch == self.connection_epoch && self.streams.matches_epoch(stream_epoch) {
                    self.handle_join_request_closed(stream_id, viewer_clid, token, cause);
                }
            }
            SessionSignal::PublisherPeerEvent {
                epoch,
                stream_epoch,
                stream_id,
                viewer_clid,
                token,
                event,
            } => {
                if epoch == self.connection_epoch && self.streams.matches_epoch(stream_epoch) {
                    self.handle_publisher_peer_event(stream_id, viewer_clid, token, event);
                }
            }
            SessionSignal::StartScreenShareResolved {
                epoch,
                stream_epoch,
                publish_token,
                outcome,
                reply,
            } => {
                self.handle_start_screen_share_resolved(
                    epoch,
                    stream_epoch,
                    publish_token,
                    outcome,
                    reply,
                );
            }
            SessionSignal::StreamJoinResponseResolved(response) => {
                self.handle_stream_join_response_resolved(response);
            }
            SessionSignal::StreamCommandFinished {
                epoch,
                stream_epoch,
                require_matching_epoch,
                outcome,
                reply,
            } => {
                self.handle_stream_command_finished(
                    epoch,
                    stream_epoch,
                    require_matching_epoch,
                    outcome,
                    reply,
                );
            }
            SessionSignal::ConnectionInfo { epoch, items } => {
                if epoch != self.connection_epoch {
                    return;
                }
                let Some(params) = items.iter().find(|item| match self.self_client_id {
                    Some(id) => {
                        item.get("clid").and_then(|value| value.parse::<i32>().ok()) == Some(id)
                    }
                    None => true,
                }) else {
                    return;
                };
                let round_trip = self.client.as_ref().and_then(|client| client.round_trip());
                let packet_loss = self.client.as_ref().and_then(|client| client.packet_loss());
                let Some(monitor) = &mut self.network_monitor else {
                    return;
                };
                monitor.apply_round_trip(round_trip);
                monitor.apply_packet_loss(packet_loss);
                monitor.apply_connection_info(params);
                let telemetry = monitor.snapshot(now_millis());
                self.emit_ui_network(telemetry);
                self.update_adaptive_fec();
            }
            SessionSignal::ViewUpdated { epoch, revision } => {
                if epoch == self.connection_epoch
                    && let Some(client) = self.client.clone()
                    && client.view_status() == tsclient_rs::ViewStatus::Live
                    && self
                        .directory
                        .advance_view_revision(revision.max(client.view_revision()))
                {
                    self.handle_view_snapshot(client.channels(), client.clients());
                }
            }
            SessionSignal::ChannelUnsubscribed { epoch, channel_id } => {
                if epoch == self.connection_epoch {
                    self.directory.remove_subscribed_channel(channel_id);
                }
            }
            SessionSignal::ChannelCreated { epoch, event } => {
                if epoch == self.connection_epoch {
                    self.handle_channel_created(*event);
                }
            }
            SessionSignal::ChannelEdited { epoch, event } => {
                if epoch == self.connection_epoch {
                    self.handle_channel_edited(*event);
                }
            }
            SessionSignal::ChannelMoved { epoch, event } => {
                if epoch == self.connection_epoch {
                    self.handle_channel_moved(event);
                }
            }
            SessionSignal::ChannelDeleted { epoch, event } => {
                if epoch == self.connection_epoch {
                    self.handle_channel_deleted(*event);
                }
            }
            SessionSignal::ChannelDescriptionChanged { epoch, channel_id } => {
                if epoch == self.connection_epoch {
                    self.handle_channel_description_changed(channel_id);
                }
            }
            SessionSignal::ChannelPasswordChanged { epoch, channel_id } => {
                if epoch == self.connection_epoch {
                    self.handle_channel_password_changed(channel_id).await;
                }
            }
            SessionSignal::ClientChatComposing {
                epoch,
                client_id,
                uid,
            } => {
                if epoch == self.connection_epoch {
                    self.handle_client_chat_composing(client_id, uid, Instant::now());
                }
            }
            SessionSignal::ClientChatClosed { epoch, client_id } => {
                if epoch == self.connection_epoch {
                    self.clear_dm_typing_peer(client_id);
                }
            }
            SessionSignal::ClientUpdated { epoch, event } => {
                if epoch != self.connection_epoch {
                    return;
                }
                let id = event.id;
                let is_self = self.self_client_id == Some(id);
                let resolved_uid = event
                    .current
                    .as_ref()
                    .and_then(|c| c.uid.as_deref())
                    .filter(|uid| !uid.is_empty())
                    .or_else(|| {
                        event
                            .changes
                            .uid
                            .value()
                            .map(String::as_str)
                            .filter(|uid| !uid.is_empty())
                    })
                    .map(str::to_string)
                    .or_else(|| self.directory.find_non_empty_client_uid(id))
                    .unwrap_or_default();
                match &event.changes.avatar_hash {
                    tsclient_rs::Patch::Unchanged => {}
                    tsclient_rs::Patch::Clear => {
                        self.sync_avatar_hash_from_update(&resolved_uid, None);
                    }
                    tsclient_rs::Patch::Set(hash) => {
                        self.sync_avatar_hash_from_update(&resolved_uid, Some(hash.clone()));
                    }
                }
                if is_self {
                    if !resolved_uid.is_empty() {
                        self.self_uid = Some(resolved_uid.clone());
                    }
                    match &event.changes.server_groups {
                        tsclient_rs::Patch::Set(groups) => {
                            self.directory.sync_self_server_groups(groups);
                        }
                        tsclient_rs::Patch::Clear => {
                            self.directory.sync_self_server_groups(&[]);
                        }
                        tsclient_rs::Patch::Unchanged => {
                            if let Some(groups) = event
                                .current
                                .as_ref()
                                .and_then(|c| c.server_groups.as_ref())
                            {
                                self.directory.sync_self_server_groups(groups);
                            }
                        }
                    }
                }
                let existing = self.directory.known_client_row(id);
                let mut row = match (event.current, existing) {
                    (Some(current), Some(prev)) => snapshot::merge_client_from_current(
                        ClientView::from(current),
                        &prev,
                        &event.changes,
                        is_self,
                    ),
                    (Some(current), None) => ClientView::from(current),
                    (None, Some(mut prev)) => {
                        snapshot::apply_changes_to_client_view(&mut prev, &event.changes);
                        prev
                    }
                    (None, None) if is_self => {
                        let mut row = ClientView {
                            id,
                            nickname: self
                                .reconnect
                                .last_nickname()
                                .map(str::to_string)
                                .unwrap_or_default(),
                            uid: resolved_uid,
                            channel_id: self.self_channel_id,
                            ..ClientView::default()
                        };
                        snapshot::apply_changes_to_client_view(&mut row, &event.changes);
                        row
                    }
                    (None, None) => return,
                };
                if is_self {
                    let local = self.local_voice_flags();
                    let patch_input_muted = event.changes.input_muted.value().copied();
                    let patch_output_muted = event.changes.output_muted.value().copied();
                    let patch_away = event.changes.away.value().copied();
                    let patch_away_message = match &event.changes.away_message {
                        tsclient_rs::Patch::Set(msg) => Some(msg.as_str()),
                        tsclient_rs::Patch::Clear => Some(""),
                        tsclient_rs::Patch::Unchanged => None,
                    };
                    let resolved = self.voice_report.resolve_self_flags(
                        &local,
                        patch_input_muted,
                        patch_output_muted,
                        patch_away,
                        patch_away_message,
                    );
                    row.input_muted = Some(resolved.input_muted);
                    row.output_muted = Some(resolved.output_muted);
                    row.has_input_hardware = Some(local.input_hardware);
                    row.has_output_hardware = Some(local.output_hardware);
                    row.away = Some(resolved.away);
                    row.away_message = if patch_away.is_some() || patch_away_message.is_some() {
                        // 自身离开文案以合并结果覆盖，清空时下发空串抹掉本地缓存的旧文案。
                        Some(resolved.away_message.clone())
                    } else {
                        resolved.row_away_message()
                    };
                    if patch_away.is_some()
                        && (self.voice_report.dirty_mask & DIRTY_AWAY) == 0
                        && !self.voice_state.testing_mic
                        && self.voice_state.away != resolved.away
                    {
                        self.manual_away = resolved.away;
                        self.voice_state.away = resolved.away;
                        self.emit_voice_state();
                    }
                }
                self.enrich_client(&mut row);
                self.directory.update_existing_client(row.clone());
                self.sync_priority_speakers();
                self.emit_ui_directory_event(SessionEvent::ClientUpdated(row));
            }
            SessionSignal::Disconnected {
                epoch,
                message,
                removed,
                banned_connect,
                should_retry,
            } => {
                if epoch != self.connection_epoch {
                    return;
                }
                if let Some(removed) = removed {
                    if removed.reason_id == 5 || removed.reason_id == 6 {
                        let kind = if removed.reason_id == 6 {
                            crate::KickKind::Ban
                        } else {
                            crate::KickKind::Server
                        };
                        self.on_removed_from_server(
                            kind,
                            removed.invoker_name,
                            removed.reason_msg,
                            removed.ban_duration_ms,
                            message,
                        )
                        .await;
                    } else if !should_retry {
                        self.reconnect.disable_auto_reconnect();
                        self.on_connection_lost(crate::notices::SESSION_KICKED, message, false)
                            .await;
                    } else {
                        self.on_connection_lost(
                            crate::notices::SESSION_CONNECTION_LOST,
                            message,
                            true,
                        )
                        .await;
                    }
                } else if banned_connect {
                    self.on_removed_from_server(
                        crate::KickKind::Ban,
                        String::new(),
                        String::new(),
                        None,
                        message,
                    )
                    .await;
                } else if !should_retry {
                    self.reconnect.disable_auto_reconnect();
                    self.on_connection_lost(crate::notices::SESSION_CONNECT_DENIED, message, false)
                        .await;
                } else {
                    self.on_connection_lost(crate::notices::SESSION_CONNECTION_LOST, message, true)
                        .await;
                }
            }
            SessionSignal::Kicked { epoch, event } => {
                if epoch != self.connection_epoch {
                    return;
                }
                match event.reason_id {
                    4 => {
                        // 频道踢（reason_id=4）仍在服务器内，绝不销毁会话或关闭自动重连。
                        crate::log_warn!(
                            invoker = event.invoker_name,
                            reason = event.reason_msg;
                            "kicked from channel"
                        );
                        self.emit(SessionEvent::Kicked {
                            kind: crate::KickKind::Channel,
                            invoker_name: event.invoker_name,
                            reason: event.reason_msg,
                            ban_duration_ms: None,
                        });
                    }
                    5 | 6 => {
                        let kind = if event.reason_id == 6 {
                            crate::KickKind::Ban
                        } else {
                            crate::KickKind::Server
                        };
                        let detail = format!(
                            "removed by the server (reason {}): {}",
                            event.reason_id, event.reason_msg
                        );
                        self.on_removed_from_server(
                            kind,
                            event.invoker_name,
                            event.reason_msg,
                            event.ban_duration_ms,
                            detail,
                        )
                        .await;
                    }
                    other => {
                        self.reconnect.disable_auto_reconnect();
                        self.on_connection_lost(
                            crate::notices::SESSION_KICKED,
                            format!(
                                "removed by the server (reason {other}): {}",
                                event.reason_msg
                            ),
                            false,
                        )
                        .await;
                    }
                }
            }
            SessionSignal::ServerInfoUpdated { epoch, icon_id } => {
                if epoch == self.connection_epoch
                    && let Some(server_id) = self.active_server_id.clone()
                {
                    self.sync_server_icon(server_id, icon_id);
                }
            }
            SessionSignal::ServerIconFetched {
                epoch,
                server_id,
                icon_id,
                result,
            } => {
                self.handle_server_icon_fetched(epoch, server_id, icon_id, result);
            }
            SessionSignal::ChannelIconDiskLoaded {
                epoch,
                server_id,
                icon_id,
                bytes,
            } => {
                self.handle_channel_icon_disk_loaded(epoch, server_id, icon_id, bytes);
            }
            SessionSignal::ChannelIconFetched {
                epoch,
                server_id,
                icon_id,
                attempt,
                result,
            } => {
                self.handle_channel_icon_fetched(epoch, server_id, icon_id, attempt, result);
            }
            SessionSignal::StartupAudioDevicesLoaded {
                keyed_inputs,
                outputs,
            } => {
                self.reconcile_startup_audio_devices(keyed_inputs, outputs);
            }
            SessionSignal::AudioDevicesListed { result, reply } => {
                self.handle_audio_devices_listed(result, reply);
            }
            SessionSignal::InputDeviceKeysRefreshed {
                generation,
                keyed_inputs,
                clear_default_on_error,
                emit_voice_state,
            } => {
                self.handle_input_device_keys_refreshed(
                    generation,
                    keyed_inputs,
                    clear_default_on_error,
                    emit_voice_state,
                );
            }
            SessionSignal::RetryChannelIcon {
                epoch,
                server_id,
                icon_id,
                attempt,
            } => {
                self.handle_retry_channel_icon(epoch, server_id, icon_id, attempt);
            }
            SessionSignal::AvatarDiskLoaded(load) => {
                self.handle_avatar_disk_loaded(load);
            }
            SessionSignal::AvatarFetched(outcome) => {
                self.handle_avatar_fetched(outcome);
            }
            SessionSignal::RetryAvatarFetch(retry) => {
                self.handle_retry_avatar_fetch(retry);
            }
            SessionSignal::CompleteS3Upload {
                epoch,
                id,
                info,
                password,
                etag,
                abort,
            } => {
                self.handle_complete_s3_upload(epoch, id, info, password, etag, abort)
                    .await;
            }
            SessionSignal::TransferFinishedCleanup { id } => {
                self.media.clear_tcp_transfer_id(id);
            }
            SessionSignal::ChannelImageDiskLoaded {
                epoch,
                server_id,
                channel_id,
                remote_path,
                bytes,
            } => {
                self.handle_channel_image_disk_loaded(
                    epoch,
                    server_id,
                    channel_id,
                    remote_path,
                    bytes,
                )
                .await;
            }
            SessionSignal::ChannelImageDownloaded {
                epoch,
                server_id,
                channel_id,
                remote_path,
                result,
            } => {
                self.handle_channel_image_downloaded(
                    epoch,
                    server_id,
                    channel_id,
                    remote_path,
                    result,
                )
                .await;
            }
            SessionSignal::OpenProtocolTimer { epoch, token } => {
                if epoch != self.connection_epoch {
                    return;
                }
                self.handle_open_protocol_timer(token);
            }
            SessionSignal::OpenProtocolSendResult {
                epoch,
                plugin,
                target_id,
                receipt,
                outcome,
                error,
            } => {
                if epoch != self.connection_epoch {
                    return;
                }
                self.handle_open_protocol_send_result(plugin, target_id, receipt, outcome, error);
            }
            SessionSignal::ReportVoiceFlags { epoch, seq } => {
                if epoch != self.connection_epoch {
                    return;
                }
                self.report_voice_flags_step(VoiceReportMode::Timer { seq })
                    .await;
            }
            SessionSignal::AccessChanged { epoch } => {
                if epoch == self.connection_epoch {
                    self.emit_ui_access_changed();
                }
            }
            SessionSignal::WakeupDirectorySync { epoch } => {
                if epoch == self.connection_epoch {
                    if self.power.is_sleeping() {
                        self.power.mark_directory_poll_skipped();
                    } else {
                        self.media.interrupt_active_image();
                        self.poll_snapshot().await;
                    }
                }
            }
            SessionSignal::AudioControl(event) => {
                if self.handle_audio(event) {
                    self.request_state_update().await;
                }
            }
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
        emit(&self.events, event);
    }

    pub(super) fn build_hydration_snapshot(&self) -> SessionHydrationSnapshot {
        let connected = matches!(self.state, SessionState::Connected { .. });
        let (channels, clients) = if connected {
            let (channels, clients) = self.directory.snapshot_slices();
            (channels.to_vec(), clients.to_vec())
        } else {
            (Vec::new(), Vec::new())
        };
        let (streams, watching_stream_id) = if connected {
            self.streams.last_streams_state()
        } else {
            (Vec::new(), None)
        };
        SessionHydrationSnapshot {
            state: self.state.clone(),
            connection_epoch: self.connection_epoch,
            active_server_id: self.active_server_id.clone(),
            servers: self.registry.profiles().to_vec(),
            secrets_locked: SettingsManager::is_secrets_locked(),
            server_icons: self.media.list_server_icons(),
            channels,
            clients,
            messages: self.recent_messages.iter().cloned().collect(),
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
            power_mode: self.power.mode(),
            active_transfer_count: u32::try_from(self.active_transfers.load(Ordering::Relaxed))
                .unwrap_or(u32::MAX),
        }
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
                    .and_then(|client| client.client(id))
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

/// 协议库错误的稳定日志错误码：服务器错误取其数字 id，其余按类别归并。
pub(super) fn tsclient_error_code(err: &tsclient_rs::Error) -> String {
    match err {
        tsclient_rs::Error::ServerError { id, .. } => id.clone(),
        tsclient_rs::Error::CommandTimeout { .. } => "timeout".into(),
        tsclient_rs::Error::NotConnected => "not_connected".into(),
        _ => "protocol".into(),
    }
}

/// `SessionError` 的稳定日志错误码：已归一化的变体映射回服务器错误号，
/// `Protocol` 文本中带有 `(id=NNNN)` 时提取服务器错误号。
pub(super) fn command_error_code(err: &SessionError) -> String {
    match err {
        SessionError::ChannelPasswordRequired => "781".into(),
        SessionError::ServerPasswordRequired => "1028".into(),
        SessionError::PrivilegeKeyInvalid => "3840".into(),
        SessionError::PrivilegeKeyPermissionDenied => "2568".into(),
        SessionError::Timeout => "timeout".into(),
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
}
