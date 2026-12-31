//! 会话 actor：独占 `Client`，所有协议调用经命令通道串行执行。
//! 编码后的语音包由音频线程回送，仍由 actor 串行调用 `Client::send_voice`。

mod actor;
mod atomic_fs;
mod downloads;
mod events;
pub mod identity;
pub mod logging;
mod media;
mod network;
pub use network::NetworkTelemetry;
pub mod notices;
mod proxy;
pub mod settings;
pub mod sound_cues;
mod store;
mod streams;
mod updates;

pub use identity::{
    IdentityListView, IdentityView, MAX_TS3_INI_BYTES, Ts3IdentityImportPreview,
    is_safe_identity_id,
};

pub use settings::{
    AppSettings, AudioSettings, HotkeyBinding, ImageHostSecrets, ImageUploadMode,
    ImageUploadSettings, MemberAudioOverride, NetworkSettings, ResolvedImageUploadSettings,
    SecretStoreError, SettingsManager, SoundCueEventToggles, SoundCuesSettings, UiSettings,
};
pub use streams::{PublisherSignal, StreamEndReason, StreamView};

mod channel_tools;
pub mod text_format;
pub use audio::{log_debug, log_error, log_info, log_warn};
pub use channel_tools::{
    AccessView, BatchFileOperationView, ChannelFileAccessView, ChannelFileView,
    DirectorySummaryView, GroupKind, KickTarget, MemberGroupView,
};
pub use events::SessionSubscription;

use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::sync::atomic::AtomicBool;
use std::time::Duration;

use serde::{Deserialize, Serialize};
use server::{AddressError, ServerError, ServerProfile};
pub use server::{SecretUpdate, ServerProfileOptions};
use tokio::runtime::Builder;
use tokio::sync::{broadcast, mpsc, oneshot, watch};
use tokio::task::LocalSet;

pub use media::{
    CLOUD_API_ORIGIN, CLOUD_LONG_IMAGE_ASPECT_RATIO, CLOUD_LONG_IMAGE_MAX_PIXELS,
    CLOUD_LONG_IMAGE_MAX_SHORT_EDGE_PX, CLOUD_MAX_EDGE_PX, CLOUD_MAX_IMAGE_BYTES,
    CLOUD_MAX_THUMB_BYTES, CLOUD_PUBLIC_ORIGIN, CLOUD_THUMB_MAX_EDGE_PX, CLOUD_THUMB_WEBP_QUALITY,
    CLOUD_WEBP_QUALITY, CloudImageUploader, CloudQuotaStatus, CloudUploadQuotaSnapshot,
    CloudUploadResult, FetchImageOptions, HttpPutUploader, ImageError, ImageUploader,
    MAX_AVATAR_BYTES, MAX_IMAGE_BYTES, PreparedCloudImage, ProgressCallback, TsServerUploader,
    check_cloud_image_quota, configure_cache_root as configure_media_cache_dir,
    derive_cloud_thumbnail_url, fetch_image, fetch_image_with_options, fetch_image_with_progress,
    load_cached_image, prepare_cloud_image, prepare_cloud_image_with_thumb, upload_cloud_image,
    upload_cloud_image_result_with_progress, upload_cloud_image_with_progress, upload_image,
    upload_image_with_progress, validate_cloud_public_url, validate_image_host,
};
pub use proto::ConnectError;
pub use streams::DEFAULT_MAX_STREAM_VIEWERS;
pub use text_format::{
    MAX_COMMAND_LINE_BYTES, STREAM_OFFER_COMMAND_OVERHEAD_BYTES, stream_offer_fits_command,
    ts_escaped_len,
};
pub use updates::{UpdateError, UpdateState, check_for_updates, force_check_for_updates};

/// 事件广播通道容量，溢出时订阅者收到 Lagged 并跳过旧事件。
pub const EVENT_CHANNEL_CAPACITY: usize = 256;

/// 服务端不支持实时视图时刷新频道/成员快照的兜底间隔。
pub const SNAPSHOT_INTERVAL: Duration = Duration::from_secs(30);

/// 实时视图（`ViewStatus::Live`）正常推送时的低频一致性兜底对齐间隔（5 分钟）。
pub const LIVE_VIEW_SNAPSHOT_INTERVAL: Duration = Duration::from_secs(300);

/// 每台服务器内存热窗口保留的历史消息条数。
pub const HISTORY_LIMIT: usize = 500;

/// 单个磁盘历史分片容纳的消息条数。
pub const HISTORY_SHARD_SIZE: usize = 200;

/// 每台服务器在磁盘上保留的最大分片数（200 × 50 = 10,000 条）。
pub const HISTORY_MAX_SHARDS_PER_SERVER: usize = 50;

/// 首次进服从磁盘加载进内存热窗口的最新消息条数。
pub const HISTORY_INITIAL_LOAD_LIMIT: usize = 100;

/// 非主动断开后的最大重连次数。
pub const RECONNECT_MAX_ATTEMPTS: u32 = 5;

/// 前端表面可见性驱动的后端运行档位：控制视觉高频事件、周期轮询与跨频道探测降载，
/// 不影响语音采集/编解码/播放、协议心跳、重连、聊天落盘与本机推流。
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum PowerMode {
    #[default]
    Foreground,
    ShallowSleep,
    DeepSleep,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub enum SessionState {
    Disconnected,
    Connecting,
    Connected {
        client_id: i32,
        channel_id: u64,
        #[serde(default)]
        screen_share_supported: bool,
    },
    Reconnecting {
        attempt: u32,
        delay_ms: u64,
    },
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct TextMessageView {
    /// 实时消息单调递增序号（历史回放与旧记录为 0）。
    #[serde(default, skip_serializing)]
    pub seq: u64,
    /// 磁盘分片游标（`(shard_id << 20) | line_index`，未落盘记录为 0）。
    #[serde(default, skip_serializing)]
    pub history_cursor: u64,
    pub from: String,
    pub from_uid: String,
    /// 发送者的客户端 id。私聊回复需要它；历史回放/旧记录缺失时为 0。
    pub from_id: i32,
    pub message: String,
    pub target_mode: i32,
    pub target_id: u64,
    /// 私聊对话的另一方 UID；频道消息与服务器广播为空。
    ///
    /// 私聊按 UID 归类：客户端 id 每次连接都会变，历史消息也要能回到原对话。
    pub peer_uid: String,
    /// 消息是否由本端自己发出。
    #[serde(default)]
    pub from_self: bool,
    /// Unix 毫秒。历史回放需要原始时间，不能由 UI 收到时再取 `now()`。
    pub at: u64,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ChannelView {
    pub icon_id: Option<u32>,
    pub id: u64,
    pub parent_id: u64,
    /// TeamSpeak 的同级排序位置；频道标志不可读时为空。
    pub order: Option<u64>,
    pub name: String,
    pub description: String,
    pub max_clients: Option<u16>,
    pub max_clients_limited: Option<bool>,
    pub password_protected: Option<bool>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
pub enum ClientType {
    #[default]
    Standard,
    FlSpeak,
    Bot,
    Custom,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct BotCommandView {
    pub name: String,
    #[serde(default)]
    pub args: String,
    #[serde(default)]
    pub desc: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct WebPanelView {
    pub url: String,
    #[serde(default)]
    pub title: Option<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum KickKind {
    Channel,
    Server,
    Ban,
    /// 连接过于频繁触发服务端防洪保护的临时限流。
    FloodBan,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct ClientView {
    pub id: i32,
    pub nickname: String,
    pub uid: String,
    pub channel_id: u64,
    /// 说话权重，用于频道内成员排序。
    pub talk_power: i32,
    /// 麦克风静音（服务器回显的 `client_input_muted`）；快照没带该标志时为空。
    pub input_muted: Option<bool>,
    /// 扬声器静音（服务器回显的 `client_output_muted`）。
    pub output_muted: Option<bool>,
    /// 仅禁听（服务器回显的 `client_outputonly_muted`）。
    pub output_only_muted: Option<bool>,
    /// 麦克风硬件可用状态（服务器回显的 `client_input_hardware`）。
    pub has_input_hardware: Option<bool>,
    /// 扬声器硬件可用状态（服务器回显的 `client_output_hardware`）。
    pub has_output_hardware: Option<bool>,
    /// 离开状态（服务器回显的 `client_away`）。
    pub away: Option<bool>,
    /// 离开时留下的说明文字。
    pub away_message: Option<String>,
    /// 是否为优先发言人（`client_is_priority_speaker`）。
    pub is_priority_speaker: Option<bool>,
    /// 是否正在录制（`client_is_recording`）。
    pub is_recording: Option<bool>,
    /// 客户端自定义图标 ID（`client_icon_id`）。
    pub icon_id: Option<u32>,
    /// 当前所在频道的频道组 ID（`client_channel_group_id`）。
    pub channel_group_id: Option<u64>,
    /// 频道组继承来源频道 ID（`client_channel_group_inherited_channel_id`）；未继承或为 0 时为空。
    pub channel_group_inherited_channel_id: Option<u64>,
    /// 客户端所属服务器组 ID 列表（`client_servergroups`）。
    pub server_groups: Vec<u64>,
    /// 客户端国家/地区代码（`client_country`）。
    pub country: Option<String>,
    /// 该成员当前是否在开播屏幕共享（服务端 `client_is_streaming`）。
    pub is_streaming: bool,
    /// 是否为 TeamSpeak ServerQuery 客户端（`client_type == 1`）。
    pub is_server_query: bool,
    pub client_type: ClientType,
    pub app_name: Option<String>,
    pub app_version: Option<String>,
    pub capabilities: Vec<String>,
    pub bot_commands: Vec<BotCommandView>,
    pub bot_commands_loaded: bool,
    pub bot_command_prefix: Option<String>,
    pub web_panel: Option<WebPanelView>,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct VoiceStateView {
    pub muted: bool,
    pub deafened: bool,
    pub away: bool,
    pub ptt_mode: bool,
    pub ptt_active: bool,
    pub input_ready: bool,
    pub output_ready: bool,
    pub message: Option<String>,
    /// 是否正在测试麦克风（本地回环试听，不向服务器发送语音）。
    pub testing_mic: bool,
    /// 当前生效输入设备的麦克风增益（dB，范围 -20..=20）。
    pub mic_gain_db: i32,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AudioDeviceView {
    pub id: String,
    pub name: String,
    pub is_default: bool,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct AudioDevicesView {
    pub inputs: Vec<AudioDeviceView>,
    pub outputs: Vec<AudioDeviceView>,
    pub current_input_id: Option<String>,
    pub current_output_id: Option<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum TransferDirection {
    Upload,
    Download,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ServerIconView {
    pub server_id: String,
    pub bytes: Vec<u8>,
}

/// 建连阶段的一次性认证覆盖参数（密码绝不输出到 `Debug`）。
#[derive(Clone, Default, PartialEq, Eq)]
pub struct ConnectAuthOptions {
    pub server_password: Option<String>,
    pub default_channel_password: Option<String>,
    pub skip_default_channel: bool,
    pub save_server_password: bool,
    pub save_default_channel_password: bool,
}

impl std::fmt::Debug for ConnectAuthOptions {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        let redact = |opt: &Option<String>| {
            if opt.as_deref().is_some_and(|v| !v.is_empty()) {
                "[redacted]"
            } else {
                "None"
            }
        };
        f.debug_struct("ConnectAuthOptions")
            .field("server_password", &redact(&self.server_password))
            .field(
                "default_channel_password",
                &redact(&self.default_channel_password),
            )
            .field("skip_default_channel", &self.skip_default_channel)
            .field("save_server_password", &self.save_server_password)
            .field(
                "save_default_channel_password",
                &self.save_default_channel_password,
            )
            .finish()
    }
}

/// 建连或自动重连被服务端拒绝时需要补录的密码类型。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ConnectPasswordKind {
    Server,
    DefaultChannel,
}

/// 正在向本端输入私聊消息的对端在线客户端（以 `client_id` 为主键，附带 `uid`）。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TypingPeerView {
    pub client_id: i32,
    pub uid: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HistoryPageView {
    pub messages: Vec<TextMessageView>,
    pub has_more: bool,
    pub oldest_cursor: Option<u64>,
}

/// 前端引擎重建时单次往返恢复完整状态所需的零 IO 会话快照。
#[derive(Debug, Clone)]
pub struct SessionHydrationSnapshot {
    pub state: SessionState,
    pub connection_epoch: u64,
    pub active_server_id: Option<String>,
    pub servers: Vec<ServerProfile>,
    pub secrets_locked: bool,
    pub identities: IdentityListView,
    pub connected_identity_id: Option<String>,
    pub server_icons: Vec<ServerIconView>,
    pub channels: Vec<ChannelView>,
    pub clients: Vec<ClientView>,
    pub messages: Vec<TextMessageView>,
    pub has_more_history: bool,
    pub oldest_history_cursor: Option<u64>,
    pub latest_message_seq: u64,
    pub voice: VoiceStateView,
    pub speaking: Vec<i32>,
    pub self_speaking: bool,
    pub typing_peers: Vec<TypingPeerView>,
    pub streams: Vec<StreamView>,
    pub watching_stream_id: Option<String>,
    pub network: Option<NetworkTelemetry>,
    pub identity_upgrade_target: Option<i32>,
    pub identity_upgrade_identity_id: Option<String>,
    pub power_mode: PowerMode,
    pub active_transfer_count: u32,
    pub member_audio: Vec<MemberAudioOverride>,
    pub sound_cues: SoundCuesSettings,
}

/// 无头托盘镜像同步所需的轻量快照，不含图标字节、成员列表、聊天历史与频道描述。
#[derive(Debug, Clone)]
pub struct HeadlessTraySnapshot {
    pub connection_epoch: u64,
    pub state: SessionState,
    pub active_server_id: Option<String>,
    pub servers: Vec<ServerProfile>,
    pub channel_names: Vec<(u64, String)>,
    pub voice: VoiceStateView,
}

/// 无头后台模式下的桌面全局快捷键动作。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum HeadlessHotkeyAction {
    PushToTalk,
    ToggleMic,
    ToggleSpeaker,
    ToggleAway,
    ToggleVoiceMode,
    Disconnect,
}

/// 无头后台模式下系统托盘菜单触发的会话动作。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum HeadlessTrayAction {
    ToggleMic,
    ToggleSpeaker,
    ToggleAway,
    Disconnect,
}

#[derive(Debug, Clone)]
pub enum SessionEvent {
    Network(NetworkTelemetry),
    State {
        state: SessionState,
        connection_epoch: u64,
        connected_identity_id: Option<String>,
    },
    Servers(Vec<ServerProfile>),
    /// 本地多身份列表权威快照变更（创建、导入、切换、改名、删除、升级或锁定）。
    Identities(IdentityListView),
    /// 本地加密凭据库锁定状态变更（启动解密失败为 `true`，归档重置解锁后为 `false`）。
    SecretsStoreState {
        locked: bool,
    },
    /// 自动重连阶段遇到服务器密码（1028）或默认频道密码（781）错误，已中止重连等待交互输入。
    ConnectPasswordRequired {
        server_id: String,
        kind: ConnectPasswordKind,
    },
    ServerIconUpdated {
        server_id: String,
        bytes: Option<Vec<u8>>,
    },
    AvatarUpdated {
        uid: String,
    },
    Snapshot {
        channels: Vec<ChannelView>,
        clients: Vec<ClientView>,
    },
    /// 纯频道目录实时增量更新（创建/编辑/移动/删除/密码变更）；不触发权限重查。
    Channels {
        channels: Vec<ChannelView>,
    },
    /// 指定频道（或被删除频道整棵子树）的简介缓存已失效，前端应按 `channel_id` 清理/重拉。
    ChannelDescriptionsInvalidated {
        channel_ids: Vec<u64>,
    },
    /// 私聊“对方正在输入”活跃在线客户端列表（以 `client_id` 为主键）。
    Typing {
        peers: Vec<TypingPeerView>,
    },
    History {
        messages: Vec<TextMessageView>,
        has_more: bool,
        oldest_cursor: Option<u64>,
    },
    TextMessage(TextMessageView),
    AccessChanged,
    Poked {
        from: String,
        message: String,
    },
    ClientJoined(ClientView),
    ClientLeft {
        id: i32,
    },
    ClientMoved(ClientView),
    /// 某个客户端（含自己）的合并后完整成员视图更新。
    ClientUpdated(ClientView),
    /// 本端被踢出频道、踢出服务器或被封禁。
    Kicked {
        kind: KickKind,
        invoker_name: String,
        reason: String,
        ban_duration_ms: Option<u64>,
    },
    Voice(VoiceStateView),
    /// 本地成员音量与静音覆盖列表变更（权威完整快照，含 LRU 淘汰结果）。
    MemberAudioChanged(Vec<MemberAudioOverride>),
    /// 本地事件提示音配置变更。
    SoundCuesChanged(SoundCuesSettings),
    /// 指定的输入或输出音频设备失效，已回退到系统默认设备。
    AudioDevicesReset {
        input: bool,
        output: bool,
    },
    /// 系统音频设备列表或默认路由发生拓扑变化，前端按需刷新设备列表。
    AudioDevicesChanged,
    Speaking {
        client_ids: Vec<i32>,
    },
    SelfSpeaking {
        speaking: bool,
    },
    /// 本端采集与远端混音电平（0–1），50Hz。
    Levels {
        mic: f32,
        received: f32,
    },
    IdentityUpgrade {
        identity_id: String,
        from: i32,
        to: i32,
    },
    IdentityUpgraded {
        identity_id: String,
        level: i32,
    },
    TransferStarted {
        id: u64,
        direction: TransferDirection,
        remote_path: String,
        total: u64,
    },
    TransferProgress {
        id: u64,
        transferred: u64,
        total: u64,
    },
    TransferFinished {
        id: u64,
        error: Option<String>,
        cancelled: bool,
    },
    /// 当前频道的屏幕共享目录或观看状态变了；`watching` 是正在观看的流 id。
    Streams {
        streams: Vec<StreamView>,
        watching: Option<String>,
    },
    /// 推流者发来的 SDP Offer。
    StreamOffer {
        stream_id: String,
        source_client_id: i32,
        sdp: String,
    },
    /// 推流者发来的 ICE 候选；`sdp` 是候选行（TS6 线上字段名）。
    StreamIceCandidate {
        stream_id: String,
        source_client_id: i32,
        sdp: String,
        mid: Option<String>,
        m_line: Option<i32>,
    },
    /// 正在观看的流结束；随后的 `Streams` 事件里 `watching` 为空。
    StreamEnded {
        stream_id: String,
        reason: StreamEndReason,
    },
    /// 本地屏幕共享已在服务器注册并拿到 `stream_id`。
    ScreenSharePublished {
        stream_id: String,
    },
    /// 本地屏幕共享推流已停止（主动停止、服务器中止、切频道或断线）。
    ScreenShareStopped,
    /// 远端观众请求加入本地屏幕共享。
    StreamViewerJoinRequested {
        stream_id: String,
        viewer_clid: i32,
    },
    /// 收到本地推流观众发来的 WebRTC Answer 或 ICE 候选。
    PublisherSignalReceived {
        stream_id: String,
        viewer_clid: i32,
        signal: PublisherSignal,
    },
    /// 本地推流的某个观众已离开或被移出。
    StreamViewerLeft {
        stream_id: String,
        viewer_clid: i32,
    },
    Log {
        level: String,
        message: String,
    },
    Denied {
        message: String,
    },
    Failed {
        message: String,
    },
}

pub enum SessionCommand {
    RegisterServer {
        label: String,
        address: String,
        options: ServerProfileOptions,
        reply: oneshot::Sender<Result<ServerProfile, SessionError>>,
    },
    RemoveServer {
        id: String,
        reply: oneshot::Sender<Result<(), SessionError>>,
    },
    UpdateServer {
        id: String,
        label: String,
        address: String,
        options: ServerProfileOptions,
        reply: oneshot::Sender<Result<ServerProfile, SessionError>>,
    },
    ResetSecretStore {
        reply: oneshot::Sender<Result<(), SessionError>>,
    },
    ListServers {
        reply: oneshot::Sender<Vec<ServerProfile>>,
    },
    ListServerIcons {
        reply: oneshot::Sender<Vec<ServerIconView>>,
    },
    LoadSelfAvatarSnapshot {
        identity_id: Option<String>,
        reply: oneshot::Sender<Result<Option<Vec<u8>>, SessionError>>,
    },
    ListIdentities {
        reply: oneshot::Sender<IdentityListView>,
    },
    CreateIdentity {
        nickname: String,
        set_active: bool,
        reply: oneshot::Sender<Result<IdentityView, SessionError>>,
    },
    RenameIdentity {
        id: String,
        nickname: String,
        reply: oneshot::Sender<Result<IdentityView, SessionError>>,
    },
    SetActiveIdentity {
        id: String,
        reply: oneshot::Sender<Result<(), SessionError>>,
    },
    DeleteIdentity {
        id: String,
        reply: oneshot::Sender<Result<(), SessionError>>,
    },
    PreviewTs3IdentityImport {
        path: String,
        reply: oneshot::Sender<Result<Ts3IdentityImportPreview, SessionError>>,
    },
    ImportTs3Identity {
        path: String,
        nickname: Option<String>,
        set_active: bool,
        reply: oneshot::Sender<Result<IdentityView, SessionError>>,
    },
    State {
        reply: oneshot::Sender<SessionState>,
    },
    Connect {
        id: String,
        nickname: String,
        options: ConnectAuthOptions,
        abort_generation: u64,
        reply: oneshot::Sender<Result<(), SessionError>>,
    },
    UsePrivilegeKey {
        token: String,
        reply: oneshot::Sender<Result<(), SessionError>>,
    },
    RetryConnect {
        generation: u64,
        abort_generation: u64,
    },
    Disconnect {
        reply: oneshot::Sender<Result<(), SessionError>>,
    },
    SendText {
        target_mode: i32,
        target_id: u64,
        message: String,
        reply: oneshot::Sender<Result<(), SessionError>>,
    },
    SendChatComposing {
        client_id: i32,
    },
    ClosePrivateChat {
        client_id: i32,
    },
    Poke {
        client_id: i32,
        message: String,
        reply: oneshot::Sender<Result<(), SessionError>>,
    },
    Move {
        client_id: i32,
        channel_id: u64,
        password: Option<String>,
        reply: oneshot::Sender<Result<(), SessionError>>,
    },
    ListChannels {
        reply: oneshot::Sender<Result<Vec<ChannelView>, SessionError>>,
    },
    ChannelDescription {
        channel_id: u64,
        reply: oneshot::Sender<Result<String, SessionError>>,
    },
    SubscribeChannel {
        channel_id: u64,
        reply: oneshot::Sender<Result<(), SessionError>>,
    },
    ListClients {
        reply: oneshot::Sender<Result<Vec<ClientView>, SessionError>>,
    },
    RequestSnapshot {
        reply: oneshot::Sender<Result<(), SessionError>>,
    },
    SampleNetwork {
        reply: oneshot::Sender<Result<(), SessionError>>,
    },
    SetMuted {
        muted: bool,
        reply: oneshot::Sender<Result<(), SessionError>>,
    },
    SetDeafened {
        deafened: bool,
        reply: oneshot::Sender<Result<(), SessionError>>,
    },
    SetAway {
        away: bool,
        reply: oneshot::Sender<Result<(), SessionError>>,
    },
    /// 开关测试麦克风；`away_message` 为当前语言的离开文案，测试中再次下发用于切换语言。
    SetMicTest {
        enabled: bool,
        away_message: Option<String>,
        reply: oneshot::Sender<Result<(), SessionError>>,
    },
    SetPttMode {
        enabled: bool,
        reply: oneshot::Sender<Result<(), SessionError>>,
    },
    SetPttActive {
        active: bool,
        reply: oneshot::Sender<Result<(), SessionError>>,
    },
    CancelIdentityUpgrade {
        reply: oneshot::Sender<Result<(), SessionError>>,
    },
    IdentityUpgradeFinished {
        generation: u64,
        identity_id: String,
        upgraded: Option<tsclient_rs::Identity>,
        error: Option<String>,
    },
    SetAutoReconnect {
        enabled: bool,
        reply: oneshot::Sender<Result<(), SessionError>>,
    },
    ListAudioDevices {
        reply: oneshot::Sender<Result<AudioDevicesView, SessionError>>,
    },
    SetAudioDevices {
        input: Option<String>,
        output: Option<String>,
        reply: oneshot::Sender<Result<(), SessionError>>,
    },
    NotifyAudioDevicesChanged,
    SetMicGain {
        gain_db: i32,
        persist: bool,
        reply: oneshot::Sender<Result<(), SessionError>>,
    },
    SetMemberAudio {
        uid: String,
        volume_offset_percent: i32,
        muted: bool,
        persist: bool,
        reply: oneshot::Sender<Result<(), SessionError>>,
    },
    RegisterBuiltinSoundCues {
        assets: Vec<(String, Vec<u8>)>,
        reply: oneshot::Sender<Result<(), SessionError>>,
    },
    SetSoundCuesConfig {
        config: SoundCuesSettings,
        persist: bool,
        reply: oneshot::Sender<Result<(), SessionError>>,
    },
    SetCustomSoundCue {
        cue_id: String,
        source_path: String,
        reply: oneshot::Sender<Result<(), SessionError>>,
    },
    ClearCustomSoundCue {
        cue_id: String,
        reply: oneshot::Sender<Result<(), SessionError>>,
    },
    PreviewSoundCue {
        cue_id: String,
        reply: oneshot::Sender<Result<(), SessionError>>,
    },
    SetMicPermitted {
        granted: bool,
        reply: oneshot::Sender<Result<(), SessionError>>,
    },
    UploadFile {
        local_path: String,
        remote_path: String,
        channel_id: u64,
        password: Option<String>,
        overwrite: bool,
        reply: oneshot::Sender<Result<u64, SessionError>>,
    },
    UploadAvatar {
        bytes: Vec<u8>,
        reply: oneshot::Sender<Result<(), SessionError>>,
    },
    DeleteAvatar {
        reply: oneshot::Sender<Result<(), SessionError>>,
    },
    DownloadFile {
        remote_path: String,
        local_path: String,
        channel_id: u64,
        password: Option<String>,
        reply: oneshot::Sender<Result<u64, SessionError>>,
    },
    CancelTransfer {
        id: u64,
        reply: oneshot::Sender<Result<(), SessionError>>,
    },
    ChannelFileAccess {
        channel_id: u64,
        reply: oneshot::Sender<Result<ChannelFileAccessView, SessionError>>,
    },
    CreateDirectory {
        channel_id: u64,
        path: String,
        password: Option<String>,
        reply: oneshot::Sender<Result<(), SessionError>>,
    },
    InspectDirectory {
        channel_id: u64,
        path: String,
        password: Option<String>,
        reply: oneshot::Sender<Result<DirectorySummaryView, SessionError>>,
    },
    RenameFile {
        channel_id: u64,
        old_path: String,
        new_path: String,
        is_directory: bool,
        password: Option<String>,
        reply: oneshot::Sender<Result<BatchFileOperationView, SessionError>>,
    },
    DeleteFile {
        channel_id: u64,
        path: String,
        is_directory: bool,
        password: Option<String>,
        reply: oneshot::Sender<Result<BatchFileOperationView, SessionError>>,
    },
    UploadChannelImage {
        channel_id: u64,
        bytes: Vec<u8>,
        password: Option<String>,
        on_progress: Option<ProgressCallback>,
        reply: oneshot::Sender<Result<String, SessionError>>,
    },
    FetchChannelImage {
        channel_id: u64,
        remote_path: String,
        on_progress: Option<ProgressCallback>,
        reply: oneshot::Sender<Result<Vec<u8>, SessionError>>,
    },
    FetchIcon {
        icon_id: u32,
        reply: oneshot::Sender<Result<Vec<u8>, SessionError>>,
    },
    FetchAvatar {
        uid: String,
        reply: oneshot::Sender<Result<Option<Vec<u8>>, SessionError>>,
    },
    Access {
        reply: oneshot::Sender<Result<AccessView, SessionError>>,
    },
    Kick {
        uid: String,
        client_id: i32,
        channel_id: u64,
        target: KickTarget,
        reason: String,
        connection_epoch: u64,
        reply: oneshot::Sender<Result<(), SessionError>>,
    },
    MemberGroups {
        uid: String,
        client_id: i32,
        reply: oneshot::Sender<Result<Vec<MemberGroupView>, SessionError>>,
    },
    SetMemberGroup {
        uid: String,
        client_id: i32,
        group_id: u64,
        channel_id: u64,
        kind: GroupKind,
        enabled: bool,
        reply: oneshot::Sender<Result<(), SessionError>>,
    },
    ListFiles {
        channel_id: u64,
        path: String,
        password: String,
        reply: oneshot::Sender<Result<Vec<ChannelFileView>, SessionError>>,
    },
    JoinStream {
        stream_id: String,
        source_clid: i32,
        reply: oneshot::Sender<Result<(), SessionError>>,
    },
    LeaveStream {
        stream_id: String,
        reply: oneshot::Sender<Result<(), SessionError>>,
    },
    SendStreamAnswer {
        stream_id: String,
        target_clid: i32,
        sdp: String,
        reply: oneshot::Sender<Result<(), SessionError>>,
    },
    SendStreamIceCandidate {
        stream_id: String,
        target_clid: i32,
        sdp: String,
        mid: Option<String>,
        m_line: Option<i32>,
        reply: oneshot::Sender<Result<(), SessionError>>,
    },
    StartScreenShare {
        name: String,
        audio: bool,
        bitrate: u32,
        viewer_limit: u32,
        reply: oneshot::Sender<Result<(), SessionError>>,
    },
    StopScreenShare {
        reply: oneshot::Sender<Result<(), SessionError>>,
    },
    RespondStreamJoinRequest {
        viewer_clid: i32,
        accept: bool,
        offer_sdp: String,
        reply: oneshot::Sender<Result<(), SessionError>>,
    },
    SendPublisherIceCandidate {
        viewer_clid: i32,
        sdp: String,
        mid: Option<String>,
        m_line: Option<i32>,
        reply: oneshot::Sender<Result<(), SessionError>>,
    },
    KickStreamViewer {
        viewer_clid: i32,
        reply: oneshot::Sender<Result<(), SessionError>>,
    },
    QueryPeerIdentity {
        target_clid: i32,
        reply: oneshot::Sender<Result<(), SessionError>>,
    },
    FetchBotCommands {
        target_clid: i32,
        target_uid: String,
        reply: oneshot::Sender<Result<(), SessionError>>,
    },
    FetchWebPanel {
        target_clid: i32,
        target_uid: String,
        reply: oneshot::Sender<Result<(), SessionError>>,
    },
    SetPowerMode {
        mode: PowerMode,
        reply: oneshot::Sender<Result<(), SessionError>>,
    },
    SyncAudioSettings(AudioSettings),
    ShowServerQueryClientsChanged(bool),
    Hydrate {
        reply: oneshot::Sender<SessionHydrationSnapshot>,
    },
    HandleHeadlessHotkey {
        action: HeadlessHotkeyAction,
        pressed: bool,
    },
    HandleHeadlessTrayAction {
        action: HeadlessTrayAction,
    },
    LoadHistoryPage {
        target_mode: Option<i32>,
        target_id: Option<u64>,
        peer_uid: Option<String>,
        before_cursor: Option<u64>,
        limit: usize,
        reply: oneshot::Sender<Result<HistoryPageView, SessionError>>,
    },
    ClearHistory {
        reply: oneshot::Sender<Result<(), SessionError>>,
    },
    ClearMediaCache {
        reply: oneshot::Sender<Result<(), SessionError>>,
    },
    UpdateNickname {
        nickname: String,
        reply: oneshot::Sender<Result<(), SessionError>>,
    },
    Shutdown,
}

#[derive(Debug, thiserror::Error)]
pub enum SessionError {
    #[error(transparent)]
    Server(#[from] ServerError),

    #[error(transparent)]
    Address(#[from] AddressError),

    #[error(transparent)]
    Connect(#[from] ConnectError),

    #[error(transparent)]
    Audio(#[from] audio::AudioError),

    #[error("{0}")]
    Protocol(String),

    #[error("{0}")]
    Transfer(String),

    #[error("failed to save the profile: {0}")]
    Storage(String),

    #[error("session actor has stopped")]
    Closed,

    #[error("connection timed out")]
    Timeout,

    #[error("connect cancelled")]
    ConnectCancelled,

    #[error("connection rejected by server")]
    ConnectRejected,

    #[error("identity security level upgrade started")]
    IdentityUpgradeStarted,

    #[error("parameter size is invalid (nickname must be 3-30 characters)")]
    InvalidParameterSize,

    #[error("not connected to a server")]
    NotConnected,

    #[error("insufficient permission (permission={permission:?}, permid={permission_id:?})")]
    PermissionDenied {
        permission: Option<String>,
        permission_id: Option<u32>,
    },

    #[error("member is unavailable or changed channel")]
    MemberUnavailable,

    #[error("cannot kick yourself")]
    CannotKickSelf,

    #[error("group is unavailable")]
    GroupUnavailable,

    #[error("incorrect server password or password required")]
    ServerPasswordRequired,

    #[error("incorrect channel password or password required")]
    ChannelPasswordRequired,

    #[error("invalid or already used privilege key")]
    PrivilegeKeyInvalid,

    #[error("insufficient permission to redeem privilege key")]
    PrivilegeKeyPermissionDenied,

    #[error("local secret store is locked: {0}")]
    SecretsLocked(String),

    #[error("local identity store is locked: {0}")]
    IdentityStoreLocked(String),

    #[error("identity {0} not found")]
    IdentityNotFound(String),

    #[error("identity {0} key file is missing or corrupted")]
    IdentityCorrupted(String),

    #[error("identity already exists locally as {existing_id}")]
    IdentityAlreadyExists { existing_id: String },

    #[error("identity is currently in use by an active or reconnecting session")]
    IdentityInUse,

    #[error("cannot delete the last remaining local identity")]
    IdentityIsLast,

    #[error("identity security level upgrade is currently in progress")]
    IdentityUpgrading,

    #[error("TS3 identity file exceeds size limit ({max_bytes} bytes)")]
    IdentityImportTooLarge { max_bytes: u64 },

    #[error("TS3 identity file is invalid or corrupted")]
    IdentityImportInvalid,

    #[error("failed to read TS3 identity file")]
    IdentityImportReadFailed,

    #[error("not in a channel")]
    NotInChannel,

    #[error("file already exists")]
    FileAlreadyExists,

    #[error("file not found")]
    FileNotFound,

    #[error("insufficient file permission")]
    FilePermissionDenied,

    #[error("file transfer quota exceeded")]
    FileQuotaExceeded,

    #[error("invalid remote file path")]
    FileInvalidPath,

    #[error("operation is not supported by this server")]
    OperationUnsupported,

    #[error("file transfer cancelled")]
    TransferCancelled,

    #[error("image exceeds size limit ({max_bytes} bytes)")]
    ImageTooLarge { max_bytes: u64 },

    #[error("unsupported image format")]
    ImageUnsupportedFormat,

    #[error("invalid cloud image redemption code")]
    CloudCdkInvalid,

    #[error("cloud image redemption code has expired")]
    CloudCdkExpired,

    #[error("cloud image redemption code has been disabled")]
    CloudCdkBlocked,

    #[error("cloud image monthly quota exceeded")]
    CloudQuotaExceeded { resets_at: Option<u64> },

    #[error("cloud image daily device IP limit reached")]
    CloudDailyIpLimit { resets_at: Option<u64> },

    #[error("cloud image upload rejected by safety policy")]
    CloudContentBlocked,

    #[error("avatar is too large (limit: {max_bytes:?})")]
    AvatarTooLarge { max_bytes: Option<u64> },

    #[error("insufficient permission to change the avatar")]
    AvatarPermissionDenied,

    #[error("unsupported avatar image format")]
    AvatarUnsupportedFormat,

    #[error("avatar operation is unavailable")]
    AvatarUnavailable,

    #[error("server does not support screen sharing")]
    ScreenShareUnsupported,

    #[error("screen share: {0}")]
    Stream(String),

    #[error("sound cue exceeds size limit ({max_bytes} bytes)")]
    SoundCueTooLarge { max_bytes: usize },

    #[error("sound cue exceeds maximum duration ({max_secs} seconds)")]
    SoundCueTooLong { max_secs: usize },

    #[error("unsupported sound cue format: {0}")]
    SoundCueUnsupportedFormat(String),

    #[error("actor thread failed to start: {0}")]
    Spawn(String),
}

impl From<identity::Ts3IniError> for SessionError {
    fn from(err: identity::Ts3IniError) -> Self {
        match err {
            identity::Ts3IniError::TooLarge { max_bytes } => SessionError::IdentityImportTooLarge {
                max_bytes: max_bytes as u64,
            },
            identity::Ts3IniError::UnreadableFile => SessionError::IdentityImportReadFailed,
            identity::Ts3IniError::InvalidUtf8
            | identity::Ts3IniError::InvalidFormat
            | identity::Ts3IniError::InvalidKey => SessionError::IdentityImportInvalid,
        }
    }
}

/// 会话启动选项。集成测试可以关掉音频或关闭定时兜底轮询以独立验证实时事件。
#[derive(Debug, Clone, Copy)]
pub struct SessionOptions {
    pub audio: bool,
    pub fallback_sync_interval: Option<Duration>,
}

impl Default for SessionOptions {
    fn default() -> Self {
        Self {
            audio: true,
            fallback_sync_interval: Some(LIVE_VIEW_SNAPSHOT_INTERVAL),
        }
    }
}

/// 会话句柄。
#[derive(Clone)]
pub struct SessionHandle {
    commands: mpsc::UnboundedSender<SessionCommand>,
    events: broadcast::Sender<SessionEvent>,
    levels: watch::Receiver<audio::level::LevelReading>,
    levels_active: Arc<AtomicBool>,
    store_path: PathBuf,
    transfer_aborts:
        Arc<parking_lot::Mutex<std::collections::HashMap<u64, tsclient_rs::AbortSignal>>>,
    avatar_disk: Arc<media::AvatarDiskQueue>,
    hydration: Arc<actor::HydrationMirror>,
    connect_abort: Arc<actor::ConnectAbortControl>,
}

impl SessionHandle {
    /// 在独占线程上启动 actor。
    ///
    /// tsclient-rs 在建连等路径上跨 `.await` 持 `std::sync::Mutex`（crate 级 allow 了
    /// `await_holding_lock`），这些 future 不是 `Send`，放进普通 `tokio::spawn` 会直接
    /// 编译不过。actor 因此跑在独占线程的 current-thread runtime + `LocalSet` 上，
    /// 协议层怎么持锁都不会传导到调用方。
    pub fn spawn(store_path: PathBuf) -> Result<Self, SessionError> {
        Self::spawn_with_options(store_path, SessionOptions::default())
    }

    /// 带选项启动；`audio=false` 时不打开任何音频设备，供集成测试使用。
    pub fn spawn_with_options(
        store_path: PathBuf,
        options: SessionOptions,
    ) -> Result<Self, SessionError> {
        logging::install_panic_hook();
        let (commands, command_rx) = mpsc::unbounded_channel();
        let (events, _) = broadcast::channel(EVENT_CHANNEL_CAPACITY);
        let (audio_events, audio_rx) = mpsc::channel(actor::AUDIO_EVENT_CAPACITY);
        let (level_publisher, levels, levels_active) = events::level_channel();
        let audio_levels = level_publisher.clone();
        let voice = audio::engine::VoiceEngine::spawn(
            move |event| {
                let _ = audio_events.try_send(event);
            },
            move |reading| {
                audio_levels.publish(reading);
            },
        )?;

        let transfer_aborts = Arc::new(parking_lot::Mutex::new(std::collections::HashMap::new()));
        let actor_transfer_aborts = Arc::clone(&transfer_aborts);
        let active_transfers = Arc::new(std::sync::atomic::AtomicUsize::new(0));
        let hydration = Arc::new(actor::HydrationMirror::new(Arc::clone(&active_transfers)));
        let actor_hydration = Arc::clone(&hydration);
        let avatar_disk = Arc::new(media::AvatarDiskQueue::new());
        let actor_avatar_disk = Arc::clone(&avatar_disk);
        let connect_abort = Arc::new(actor::ConnectAbortControl::new());
        let actor_connect_abort = Arc::clone(&connect_abort);
        let handle = Self {
            commands: commands.clone(),
            events: events.clone(),
            levels,
            levels_active,
            store_path: store_path.clone(),
            transfer_aborts,
            avatar_disk,
            hydration,
            connect_abort,
        };

        std::thread::Builder::new()
            .name("session".into())
            .spawn(move || {
                let runtime = match Builder::new_current_thread().enable_all().build() {
                    Ok(runtime) => runtime,
                    Err(err) => {
                        eprintln!("actor runtime failed to start: {err}");
                        let _ = events.send(SessionEvent::Failed {
                            message: notices::SESSION_ACTOR_START_FAILED.into(),
                        });
                        return;
                    }
                };
                LocalSet::new().block_on(&runtime, async move {
                    let history_path = store::history_path(&store_path);
                    let max_disk_messages =
                        HISTORY_SHARD_SIZE.saturating_mul(HISTORY_MAX_SHARDS_PER_SERVER);
                    if let Err(message) =
                        store::compact_history(&history_path, max_disk_messages).await
                    {
                        eprintln!("failed to compact message history: {message}");
                        let _ = events.send(SessionEvent::Failed {
                            message: notices::SESSION_HISTORY_COMPACT_FAILED.into(),
                        });
                    }
                    if let Err(message) = SettingsManager::ensure_initialized(store_path.clone()) {
                        eprintln!("failed to load settings: {message}");
                        let _ = events.send(SessionEvent::Failed {
                            message: notices::SESSION_SETTINGS_LOAD_FAILED.into(),
                        });
                        return;
                    }
                    let servers =
                        SettingsManager::with(|s| s.network.servers.clone()).unwrap_or_default();
                    let legacy_nickname = SettingsManager::with(|s| s.ui.nickname.clone())
                        .unwrap_or_else(|_| UiSettings::DEFAULT_NICKNAME.to_string());
                    let identities = identity::IdentityStore::open(&store_path, &legacy_nickname);
                    if !identities.is_locked()
                        && let Some(active_nick) = identities.active_nickname()
                        && active_nick != legacy_nickname
                    {
                        let mirrored = active_nick.to_string();
                        if let Err(err) = SettingsManager::update_ui(|ui| {
                            ui.nickname = mirrored;
                        }) {
                            tracing::warn!(
                                target: "session",
                                error = %err,
                                "failed to mirror active identity nickname to preferences on startup"
                            );
                        }
                    }
                    let registry = server::ServerRegistry::from_profiles(servers);
                    let _ = events.send(SessionEvent::Servers(registry.profiles().to_vec()));
                    let _ = events.send(SessionEvent::Identities(identities.view()));
                    if identities.is_locked() {
                        let _ = events.send(SessionEvent::Failed {
                            message: notices::SESSION_IDENTITY_STORE_LOCKED.into(),
                        });
                    }
                    if SettingsManager::is_secrets_locked() {
                        let _ = events.send(SessionEvent::SecretsStoreState { locked: true });
                        let _ = events.send(SessionEvent::Failed {
                            message: notices::SESSION_SECRETS_LOCKED.into(),
                        });
                    }
                    let mut actor = actor::Actor::new_with_shared(
                        store_path,
                        registry,
                        identities,
                        events,
                        commands,
                        actor::SessionAudio {
                            voice,
                            events: audio_rx,
                            levels: level_publisher,
                            enabled: options.audio,
                        },
                        actor_avatar_disk,
                        actor_hydration,
                        active_transfers,
                    );
                    actor.set_transfer_aborts(actor_transfer_aborts);
                    actor.set_connect_abort(actor_connect_abort);
                    actor.set_fallback_sync_interval(options.fallback_sync_interval);
                    actor.run(command_rx).await;
                });
            })
            .map_err(|err| SessionError::Spawn(err.to_string()))?;

        Ok(handle)
    }

    pub fn subscribe(&self) -> SessionSubscription {
        SessionSubscription::new(
            self.events.subscribe(),
            self.levels.clone(),
            Arc::clone(&self.levels_active),
        )
    }

    /// 仅订阅会话事件广播（不含 50 Hz 电平合并），供无头托盘镜像等轻量监听使用。
    pub fn subscribe_events(&self) -> broadcast::Receiver<SessionEvent> {
        self.events.subscribe()
    }

    /// 检查 actor 命令通道是否已关闭。
    pub fn is_closed(&self) -> bool {
        self.commands.is_closed()
    }

    pub fn store_path(&self) -> &Path {
        &self.store_path
    }

    pub async fn register_server(
        &self,
        label: String,
        address: String,
    ) -> Result<ServerProfile, SessionError> {
        self.register_server_with_options(label, address, ServerProfileOptions::default())
            .await
    }

    pub async fn register_server_with_options(
        &self,
        label: String,
        address: String,
        options: ServerProfileOptions,
    ) -> Result<ServerProfile, SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::RegisterServer {
            label,
            address,
            options,
            reply,
        })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn remove_server(&self, id: String) -> Result<(), SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::RemoveServer { id, reply })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn update_server(
        &self,
        id: String,
        label: String,
        address: String,
    ) -> Result<ServerProfile, SessionError> {
        let existing = self.list_servers().await?.into_iter().find(|p| p.id == id);
        let existing_channel = existing.as_ref().and_then(|p| p.default_channel.clone());
        let existing_identity_id = existing.and_then(|p| p.identity_id);
        self.update_server_with_options(
            id,
            label,
            address,
            ServerProfileOptions {
                default_channel: existing_channel,
                identity_id: existing_identity_id,
                ..ServerProfileOptions::default()
            },
        )
        .await
    }

    pub async fn update_server_with_options(
        &self,
        id: String,
        label: String,
        address: String,
        options: ServerProfileOptions,
    ) -> Result<ServerProfile, SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::UpdateServer {
            id,
            label,
            address,
            options,
            reply,
        })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn reset_secret_store(&self) -> Result<(), SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::ResetSecretStore { reply })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn list_servers(&self) -> Result<Vec<ServerProfile>, SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::ListServers { reply })?;
        rx.await.map_err(|_| SessionError::Closed)
    }

    pub async fn list_server_icons(&self) -> Result<Vec<ServerIconView>, SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::ListServerIcons { reply })?;
        rx.await.map_err(|_| SessionError::Closed)
    }

    pub async fn load_self_avatar_snapshot(
        &self,
        identity_id: Option<String>,
    ) -> Result<Option<Vec<u8>>, SessionError> {
        let log_failure = |reason: &str, err: &SessionError| {
            tracing::warn!(
                target: "session",
                op = "load_self_avatar_snapshot",
                identity_id = ?identity_id,
                code = actor::command_error_code(err),
                reason,
                error = %err,
                "failed to load self avatar snapshot"
            );
        };
        if self.commands.is_closed() {
            let err = SessionError::Closed;
            log_failure("command channel closed", &err);
            return Err(err);
        }
        let resolved_id = match identity_id
            .as_deref()
            .map(str::trim)
            .filter(|id| !id.is_empty())
        {
            Some(id) => id.to_string(),
            None => match self
                .hydration
                .read_active_identity_id_or_wait(&self.commands)
                .await
            {
                Ok(id) => id,
                Err(err) => {
                    log_failure("active identity lookup failed", &err);
                    return Err(err);
                }
            },
        };
        if !identity::is_safe_identity_id(&resolved_id) {
            return Ok(None);
        }
        let (tx, rx) = oneshot::channel();
        self.avatar_disk
            .load_self_snapshot(self.store_path.clone(), resolved_id, move |bytes| {
                let _ = tx.send(bytes);
            });
        rx.await.map_err(|_| {
            let err = SessionError::Closed;
            log_failure("avatar disk worker dropped reply", &err);
            err
        })
    }

    pub async fn list_identities(&self) -> Result<IdentityListView, SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::ListIdentities { reply })?;
        rx.await.map_err(|_| SessionError::Closed)
    }

    pub async fn create_identity(
        &self,
        nickname: String,
        set_active: bool,
    ) -> Result<IdentityView, SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::CreateIdentity {
            nickname,
            set_active,
            reply,
        })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn rename_identity(
        &self,
        id: String,
        nickname: String,
    ) -> Result<IdentityView, SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::RenameIdentity {
            id,
            nickname,
            reply,
        })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn set_active_identity(&self, id: String) -> Result<(), SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::SetActiveIdentity { id, reply })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn delete_identity(&self, id: String) -> Result<(), SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::DeleteIdentity { id, reply })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn preview_ts3_identity_import(
        &self,
        path: String,
    ) -> Result<Ts3IdentityImportPreview, SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::PreviewTs3IdentityImport { path, reply })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn import_ts3_identity(
        &self,
        path: String,
        nickname: Option<String>,
        set_active: bool,
    ) -> Result<IdentityView, SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::ImportTs3Identity {
            path,
            nickname,
            set_active,
            reply,
        })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn state(&self) -> Result<SessionState, SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::State { reply })?;
        rx.await.map_err(|_| SessionError::Closed)
    }

    pub async fn connect(&self, id: String, nickname: String) -> Result<(), SessionError> {
        self.connect_with_options(id, nickname, ConnectAuthOptions::default())
            .await
    }

    pub async fn connect_with_options(
        &self,
        id: String,
        nickname: String,
        options: ConnectAuthOptions,
    ) -> Result<(), SessionError> {
        let abort_generation = self
            .connect_abort
            .begin_connect_request("superseded by new connect");
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::Connect {
            id,
            nickname,
            options,
            abort_generation,
            reply,
        })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn use_privilege_key(&self, token: String) -> Result<(), SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::UsePrivilegeKey { token, reply })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn disconnect(&self) -> Result<(), SessionError> {
        self.connect_abort.abort_all("disconnect requested");
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::Disconnect { reply })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn send_text(
        &self,
        target_mode: i32,
        target_id: u64,
        message: String,
    ) -> Result<(), SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::SendText {
            target_mode,
            target_id,
            message,
            reply,
        })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub fn send_chat_composing(&self, client_id: i32) -> Result<(), SessionError> {
        self.send(SessionCommand::SendChatComposing { client_id })
    }

    pub fn close_private_chat(&self, client_id: i32) -> Result<(), SessionError> {
        self.send(SessionCommand::ClosePrivateChat { client_id })
    }

    pub async fn poke(&self, client_id: i32, message: String) -> Result<(), SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::Poke {
            client_id,
            message,
            reply,
        })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn move_to_channel(
        &self,
        client_id: i32,
        channel_id: u64,
        password: Option<String>,
    ) -> Result<(), SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::Move {
            client_id,
            channel_id,
            password,
            reply,
        })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn list_channels(&self) -> Result<Vec<ChannelView>, SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::ListChannels { reply })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn channel_description(&self, channel_id: u64) -> Result<String, SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::ChannelDescription { channel_id, reply })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn subscribe_channel(&self, channel_id: u64) -> Result<(), SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::SubscribeChannel { channel_id, reply })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn list_clients(&self) -> Result<Vec<ClientView>, SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::ListClients { reply })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn request_snapshot(&self) -> Result<(), SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::RequestSnapshot { reply })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    /// 只在遥测面板打开时调用：向服务器查询自身连接统计。
    pub async fn sample_network(&self) -> Result<(), SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::SampleNetwork { reply })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn set_muted(&self, muted: bool) -> Result<(), SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::SetMuted { muted, reply })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn set_deafened(&self, deafened: bool) -> Result<(), SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::SetDeafened { deafened, reply })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn set_away(&self, away: bool) -> Result<(), SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::SetAway { away, reply })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn set_mic_test(
        &self,
        enabled: bool,
        away_message: Option<String>,
    ) -> Result<(), SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::SetMicTest {
            enabled,
            away_message,
            reply,
        })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn set_ptt_mode(&self, enabled: bool) -> Result<(), SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::SetPttMode { enabled, reply })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn set_ptt_active(&self, active: bool) -> Result<(), SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::SetPttActive { active, reply })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn cancel_identity_upgrade(&self) -> Result<(), SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::CancelIdentityUpgrade { reply })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn set_auto_reconnect(&self, enabled: bool) -> Result<(), SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::SetAutoReconnect { enabled, reply })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn list_audio_devices(&self) -> Result<AudioDevicesView, SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::ListAudioDevices { reply })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn set_audio_devices(
        &self,
        input: Option<String>,
        output: Option<String>,
    ) -> Result<(), SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::SetAudioDevices {
            input,
            output,
            reply,
        })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    /// 通知后端系统音频设备拓扑已变化（非阻塞，忽略已关闭的命令通道）。
    pub fn notify_audio_devices_changed(&self) {
        let _ = self
            .commands
            .send(SessionCommand::NotifyAudioDevicesChanged);
    }

    pub async fn set_mic_gain(&self, gain_db: i32, persist: bool) -> Result<(), SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::SetMicGain {
            gain_db,
            persist,
            reply,
        })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn set_member_audio(
        &self,
        uid: String,
        volume_offset_percent: i32,
        muted: bool,
        persist: bool,
    ) -> Result<(), SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::SetMemberAudio {
            uid,
            volume_offset_percent,
            muted,
            persist,
            reply,
        })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn register_builtin_sound_cues(
        &self,
        assets: Vec<(String, Vec<u8>)>,
    ) -> Result<(), SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::RegisterBuiltinSoundCues { assets, reply })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn set_sound_cues_config(
        &self,
        config: SoundCuesSettings,
        persist: bool,
    ) -> Result<(), SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::SetSoundCuesConfig {
            config,
            persist,
            reply,
        })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn set_custom_sound_cue(
        &self,
        cue_id: String,
        source_path: String,
    ) -> Result<(), SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::SetCustomSoundCue {
            cue_id,
            source_path,
            reply,
        })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn clear_custom_sound_cue(&self, cue_id: String) -> Result<(), SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::ClearCustomSoundCue { cue_id, reply })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn preview_sound_cue(&self, cue_id: String) -> Result<(), SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::PreviewSoundCue { cue_id, reply })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn set_mic_permitted(&self, granted: bool) -> Result<(), SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::SetMicPermitted { granted, reply })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn upload_file(
        &self,
        local_path: String,
        remote_path: String,
        channel_id: u64,
        password: Option<String>,
        overwrite: bool,
    ) -> Result<u64, SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::UploadFile {
            local_path,
            remote_path,
            channel_id,
            password,
            overwrite,
            reply,
        })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn upload_avatar(&self, bytes: Vec<u8>) -> Result<(), SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::UploadAvatar { bytes, reply })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn delete_avatar(&self) -> Result<(), SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::DeleteAvatar { reply })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn access(&self) -> Result<AccessView, SessionError> {
        let (reply, response) = oneshot::channel();
        self.send(SessionCommand::Access { reply })?;
        response.await.map_err(|_| SessionError::Closed)?
    }
    pub async fn kick(
        &self,
        uid: String,
        client_id: i32,
        channel_id: u64,
        target: KickTarget,
        reason: String,
        connection_epoch: u64,
    ) -> Result<(), SessionError> {
        let (reply, response) = oneshot::channel();
        self.send(SessionCommand::Kick {
            uid,
            client_id,
            channel_id,
            target,
            reason,
            connection_epoch,
            reply,
        })?;
        response.await.map_err(|_| SessionError::Closed)?
    }
    pub async fn member_groups(
        &self,
        uid: String,
        client_id: i32,
    ) -> Result<Vec<MemberGroupView>, SessionError> {
        let (reply, response) = oneshot::channel();
        self.send(SessionCommand::MemberGroups {
            uid,
            client_id,
            reply,
        })?;
        response.await.map_err(|_| SessionError::Closed)?
    }
    pub async fn set_member_group(
        &self,
        uid: String,
        client_id: i32,
        group_id: u64,
        channel_id: u64,
        kind: GroupKind,
        enabled: bool,
    ) -> Result<(), SessionError> {
        let (reply, response) = oneshot::channel();
        self.send(SessionCommand::SetMemberGroup {
            uid,
            client_id,
            group_id,
            channel_id,
            kind,
            enabled,
            reply,
        })?;
        response.await.map_err(|_| SessionError::Closed)?
    }
    pub async fn list_files(
        &self,
        channel_id: u64,
        path: String,
        password: String,
    ) -> Result<Vec<ChannelFileView>, SessionError> {
        let (reply, response) = oneshot::channel();
        self.send(SessionCommand::ListFiles {
            channel_id,
            path,
            password,
            reply,
        })?;
        response.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn download_file(
        &self,
        remote_path: String,
        local_path: String,
        channel_id: u64,
        password: Option<String>,
    ) -> Result<u64, SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::DownloadFile {
            remote_path,
            local_path,
            channel_id,
            password,
            reply,
        })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn cancel_transfer(&self, id: u64) -> Result<(), SessionError> {
        if let Some(signal) = self.transfer_aborts.lock().get(&id) {
            signal.abort();
        }
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::CancelTransfer { id, reply })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn channel_file_access(
        &self,
        channel_id: u64,
    ) -> Result<ChannelFileAccessView, SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::ChannelFileAccess { channel_id, reply })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn create_directory(
        &self,
        channel_id: u64,
        path: String,
        password: Option<String>,
    ) -> Result<(), SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::CreateDirectory {
            channel_id,
            path,
            password,
            reply,
        })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn inspect_directory(
        &self,
        channel_id: u64,
        path: String,
        password: Option<String>,
    ) -> Result<DirectorySummaryView, SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::InspectDirectory {
            channel_id,
            path,
            password,
            reply,
        })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn rename_file(
        &self,
        channel_id: u64,
        old_path: String,
        new_path: String,
        is_directory: bool,
        password: Option<String>,
    ) -> Result<BatchFileOperationView, SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::RenameFile {
            channel_id,
            old_path,
            new_path,
            is_directory,
            password,
            reply,
        })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn delete_file(
        &self,
        channel_id: u64,
        path: String,
        is_directory: bool,
        password: Option<String>,
    ) -> Result<BatchFileOperationView, SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::DeleteFile {
            channel_id,
            path,
            is_directory,
            password,
            reply,
        })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn upload_channel_image(
        &self,
        channel_id: u64,
        bytes: Vec<u8>,
        password: Option<String>,
    ) -> Result<String, SessionError> {
        self.upload_channel_image_with_progress(channel_id, bytes, password, None)
            .await
    }

    pub async fn upload_channel_image_with_progress(
        &self,
        channel_id: u64,
        bytes: Vec<u8>,
        password: Option<String>,
        on_progress: Option<ProgressCallback>,
    ) -> Result<String, SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::UploadChannelImage {
            channel_id,
            bytes,
            password,
            on_progress,
            reply,
        })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn fetch_channel_image(
        &self,
        channel_id: u64,
        remote_path: String,
    ) -> Result<Vec<u8>, SessionError> {
        self.fetch_channel_image_with_progress(channel_id, remote_path, None)
            .await
    }

    pub async fn fetch_channel_image_with_progress(
        &self,
        channel_id: u64,
        remote_path: String,
        on_progress: Option<ProgressCallback>,
    ) -> Result<Vec<u8>, SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::FetchChannelImage {
            channel_id,
            remote_path,
            on_progress,
            reply,
        })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn fetch_icon(&self, icon_id: u32) -> Result<Vec<u8>, SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::FetchIcon { icon_id, reply })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    /// 申请观看当前频道里的一路屏幕共享；Offer 随后经 `StreamOffer` 事件送达。
    pub async fn join_stream(
        &self,
        stream_id: String,
        source_clid: i32,
    ) -> Result<(), SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::JoinStream {
            stream_id,
            source_clid,
            reply,
        })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn leave_stream(&self, stream_id: String) -> Result<(), SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::LeaveStream { stream_id, reply })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn send_stream_answer(
        &self,
        stream_id: String,
        target_clid: i32,
        sdp: String,
    ) -> Result<(), SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::SendStreamAnswer {
            stream_id,
            target_clid,
            sdp,
            reply,
        })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn send_stream_ice_candidate(
        &self,
        stream_id: String,
        target_clid: i32,
        sdp: String,
        mid: Option<String>,
        m_line: Option<i32>,
    ) -> Result<(), SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::SendStreamIceCandidate {
            stream_id,
            target_clid,
            sdp,
            mid,
            m_line,
            reply,
        })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn start_screen_share(
        &self,
        name: String,
        audio: bool,
        bitrate: u32,
        viewer_limit: u32,
    ) -> Result<(), SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::StartScreenShare {
            name,
            audio,
            bitrate,
            viewer_limit,
            reply,
        })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn stop_screen_share(&self) -> Result<(), SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::StopScreenShare { reply })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn respond_stream_join_request(
        &self,
        viewer_clid: i32,
        accept: bool,
        offer_sdp: String,
    ) -> Result<(), SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::RespondStreamJoinRequest {
            viewer_clid,
            accept,
            offer_sdp,
            reply,
        })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn send_publisher_ice_candidate(
        &self,
        viewer_clid: i32,
        sdp: String,
        mid: Option<String>,
        m_line: Option<i32>,
    ) -> Result<(), SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::SendPublisherIceCandidate {
            viewer_clid,
            sdp,
            mid,
            m_line,
            reply,
        })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn kick_stream_viewer(&self, viewer_clid: i32) -> Result<(), SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::KickStreamViewer { viewer_clid, reply })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn fetch_avatar(&self, uid: String) -> Result<Option<Vec<u8>>, SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::FetchAvatar { uid, reply })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn query_peer_identity(&self, target_clid: i32) -> Result<(), SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::QueryPeerIdentity { target_clid, reply })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn fetch_bot_commands(
        &self,
        target_clid: i32,
        target_uid: String,
    ) -> Result<(), SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::FetchBotCommands {
            target_clid,
            target_uid,
            reply,
        })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn fetch_web_panel(
        &self,
        target_clid: i32,
        target_uid: String,
    ) -> Result<(), SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::FetchWebPanel {
            target_clid,
            target_uid,
            reply,
        })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    /// 切换后端运行档位：进入浅/深休眠后关停高频视觉事件与非必要后台轮询，
    /// 恢复前台后由 actor 确定性补齐权威快照与说话状态。
    pub async fn set_power_mode(&self, mode: PowerMode) -> Result<(), SessionError> {
        let rx = self.enqueue_power_mode(mode)?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    /// 非阻塞入队省电模式切换命令，供调用方在锁内保证与无头切换之间的严格入队顺序。
    pub fn enqueue_power_mode(
        &self,
        mode: PowerMode,
    ) -> Result<oneshot::Receiver<Result<(), SessionError>>, SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::SetPowerMode { mode, reply })?;
        Ok(rx)
    }

    /// 采集当前完整会话快照，供前端引擎重建后单次往返恢复状态。
    ///
    /// 直接读取 Actor 维护的水合镜像，避免排队阻塞在后台重连或网络协议 `.await` 后方。
    pub async fn hydrate(&self) -> Result<SessionHydrationSnapshot, SessionError> {
        if self.commands.is_closed() {
            return Err(SessionError::Closed);
        }
        self.hydration.read_or_wait(&self.commands).await
    }

    /// 采集无头托盘镜像所需的轻量快照，避免深休眠期克隆完整水合快照。
    pub async fn headless_tray_snapshot(&self) -> Result<HeadlessTraySnapshot, SessionError> {
        if self.commands.is_closed() {
            return Err(SessionError::Closed);
        }
        self.hydration.read_tray_or_wait(&self.commands).await
    }

    /// 无头模式下以非阻塞方式派发全局快捷键动作。
    pub fn dispatch_headless_hotkey(&self, action: HeadlessHotkeyAction, pressed: bool) -> bool {
        if action == HeadlessHotkeyAction::Disconnect && pressed {
            self.connect_abort.abort_all("headless hotkey disconnect");
        }
        self.commands
            .send(SessionCommand::HandleHeadlessHotkey { action, pressed })
            .is_ok()
    }

    /// 无头模式下以非阻塞方式派发系统托盘会话动作。
    pub fn dispatch_headless_tray_action(&self, action: HeadlessTrayAction) -> bool {
        if action == HeadlessTrayAction::Disconnect {
            self.connect_abort.abort_all("headless tray disconnect");
        }
        self.commands
            .send(SessionCommand::HandleHeadlessTrayAction { action })
            .is_ok()
    }

    pub async fn load_history_page(
        &self,
        target_mode: Option<i32>,
        target_id: Option<u64>,
        peer_uid: Option<String>,
        before_cursor: Option<u64>,
        limit: usize,
    ) -> Result<HistoryPageView, SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::LoadHistoryPage {
            target_mode,
            target_id,
            peer_uid,
            before_cursor,
            limit,
            reply,
        })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn clear_history(&self) -> Result<(), SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::ClearHistory { reply })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn clear_media_cache(&self) -> Result<(), SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::ClearMediaCache { reply })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    pub async fn update_nickname(&self, nickname: String) -> Result<(), SessionError> {
        let (reply, rx) = oneshot::channel();
        self.send(SessionCommand::UpdateNickname { nickname, reply })?;
        rx.await.map_err(|_| SessionError::Closed)?
    }

    /// 请求关闭 actor；订阅在连接与音频线程收尾后结束。
    pub async fn shutdown(&self) -> Result<(), SessionError> {
        self.connect_abort.abort_all("session shutdown");
        self.send(SessionCommand::Shutdown)
    }

    fn send(&self, command: SessionCommand) -> Result<(), SessionError> {
        self.commands
            .send(command)
            .map_err(|_| SessionError::Closed)
    }
}

impl Drop for SessionHandle {
    fn drop(&mut self) {
        let _ = self.commands.send(SessionCommand::Shutdown);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn explicit_shutdown_and_dropping_the_handle_both_close_subscriptions() {
        for explicit in [true, false] {
            let root = std::env::temp_dir().join(format!(
                "flspeak-subscription-close-{:x}",
                rand::random::<u64>()
            ));
            tokio::fs::create_dir_all(&root).await.unwrap();
            let handle = SessionHandle::spawn_with_options(
                root.join("preferences.json"),
                SessionOptions {
                    audio: false,
                    ..SessionOptions::default()
                },
            )
            .unwrap();
            handle.list_servers().await.unwrap();
            let mut events = handle.subscribe();
            let retained = if explicit {
                handle.shutdown().await.unwrap();
                Some(handle)
            } else {
                drop(handle);
                None
            };
            tokio::time::timeout(Duration::from_secs(2), async {
                loop {
                    match events.recv().await {
                        Err(broadcast::error::RecvError::Closed) => break,
                        Err(broadcast::error::RecvError::Lagged(_)) | Ok(_) => {}
                    }
                }
            })
            .await
            .unwrap();
            drop(retained);
            tokio::fs::remove_dir_all(root).await.unwrap();
        }
    }

    #[tokio::test]
    async fn invalid_registry_stops_startup_without_exposing_an_empty_writable_registry() {
        let dir = std::env::temp_dir().join(format!(
            "flspeak-invalid-registry-{:x}",
            rand::random::<u64>()
        ));
        tokio::fs::create_dir_all(&dir).await.unwrap();
        let path = dir.join("preferences.json");
        tokio::fs::write(&path, b"{invalid registry").await.unwrap();
        let handle = SessionHandle::spawn_with_options(
            path.clone(),
            SessionOptions {
                audio: false,
                ..SessionOptions::default()
            },
        )
        .unwrap();
        let result = tokio::time::timeout(Duration::from_secs(2), handle.list_servers())
            .await
            .unwrap();
        assert!(result.is_err());
        assert_eq!(tokio::fs::read(&path).await.unwrap(), b"{invalid registry");
        drop(handle);
        tokio::fs::remove_dir_all(&dir).await.unwrap();
    }

    #[tokio::test]
    async fn session_spawns_and_shuts_down_without_a_server() {
        let dir = std::env::temp_dir().join("flspeak-session-spawn-test");
        let _ = tokio::fs::remove_dir_all(&dir).await;
        let handle = SessionHandle::spawn(dir.join("preferences.json")).expect("session spawn");
        assert!(matches!(
            handle.state().await.expect("state"),
            SessionState::Disconnected
        ));
        handle.shutdown().await.expect("shutdown");
        tokio::time::sleep(Duration::from_millis(50)).await;
        let _ = tokio::fs::remove_dir_all(&dir).await;
    }
    #[tokio::test]
    async fn kick_rejects_another_connection_before_any_protocol_operation() {
        let dir = std::env::temp_dir().join(format!("flspeak-kick-test-{}", rand::random::<u64>()));
        let handle = SessionHandle::spawn_with_options(
            dir.join("preferences.json"),
            SessionOptions {
                audio: false,
                ..SessionOptions::default()
            },
        )
        .unwrap();
        assert!(
            matches!(handle.kick("peer".into(), 2, 5, KickTarget::Server, String::new(), u64::MAX).await, Err(SessionError::Protocol(message)) if message == "connection changed")
        );
        assert!(matches!(
            handle
                .kick("peer".into(), 2, 5, KickTarget::Channel, String::new(), 0)
                .await,
            Err(SessionError::NotConnected)
        ));
        handle.shutdown().await.unwrap();
        let _ = tokio::fs::remove_dir_all(dir).await;
    }

    #[tokio::test]
    async fn hydrate_and_load_self_avatar_do_not_block_behind_actor_connect() {
        let dir = std::env::temp_dir().join(format!(
            "flspeak-hydrate-nonblocking-{:x}",
            rand::random::<u64>()
        ));
        tokio::fs::create_dir_all(&dir).await.unwrap();
        let store_path = dir.join("preferences.json");

        // Pre-populate a valid PNG self-avatar snapshot on disk.
        let png_bytes = vec![
            0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48,
            0x44, 0x52,
        ];
        media::save_self_avatar_snapshot(&store_path, "default", &png_bytes).unwrap();

        // Local silent UDP socket: accepts UDP packets and never replies, holding Actor::connect
        // inside its 8s handshake timeout.
        let silent_udp = tokio::net::UdpSocket::bind("127.0.0.1:0").await.unwrap();
        let port = silent_udp.local_addr().unwrap().port();

        let handle = SessionHandle::spawn_with_options(
            store_path.clone(),
            SessionOptions {
                audio: false,
                fallback_sync_interval: None,
            },
        )
        .unwrap();

        let profile = handle
            .register_server("Silent".into(), format!("127.0.0.1:{port}"))
            .await
            .unwrap();
        let mut events = handle.subscribe_events();

        let connect_handle = handle.clone();
        let server_id = profile.id.clone();
        let connect_task = tokio::spawn(async move {
            let _ = connect_handle.connect(server_id, "Probe".into()).await;
        });

        // Wait until Actor enters Connecting and is actively awaiting client.connect().
        tokio::time::timeout(Duration::from_secs(3), async {
            loop {
                match events.recv().await {
                    Ok(SessionEvent::State {
                        state: SessionState::Connecting,
                        ..
                    }) => break,
                    Ok(_) => {}
                    Err(_) => panic!("event stream closed before Connecting"),
                }
            }
        })
        .await
        .expect("actor should transition to Connecting");

        // While Actor is occupied in the 8s connect timeout, both hydrate() and
        // load_self_avatar_snapshot() must complete immediately without queuing behind Actor.
        let snapshot = tokio::time::timeout(Duration::from_millis(500), handle.hydrate())
            .await
            .expect("hydrate must not block behind in-flight connect")
            .unwrap();
        assert!(matches!(snapshot.state, SessionState::Connecting));
        assert_eq!(
            snapshot.active_server_id.as_deref(),
            Some(profile.id.as_str())
        );
        assert_eq!(snapshot.servers.len(), 1);

        let loaded_avatar = tokio::time::timeout(
            Duration::from_millis(500),
            handle.load_self_avatar_snapshot(None),
        )
        .await
        .expect("load_self_avatar_snapshot must not block behind in-flight connect")
        .unwrap();
        assert_eq!(loaded_avatar.as_deref(), Some(png_bytes.as_slice()));

        connect_task.abort();
        drop(handle);
        drop(silent_udp);
        let _ = tokio::fs::remove_dir_all(dir).await;
    }

    #[tokio::test]
    async fn disconnect_aborts_in_flight_connect_immediately() {
        let dir = std::env::temp_dir().join(format!(
            "flspeak-connect-abort-disconnect-{:x}",
            rand::random::<u64>()
        ));
        tokio::fs::create_dir_all(&dir).await.unwrap();
        let store_path = dir.join("preferences.json");

        let silent_udp = tokio::net::UdpSocket::bind("127.0.0.1:0").await.unwrap();
        let port = silent_udp.local_addr().unwrap().port();

        let handle = Arc::new(
            SessionHandle::spawn_with_options(
                store_path,
                SessionOptions {
                    audio: false,
                    fallback_sync_interval: None,
                },
            )
            .unwrap(),
        );
        let profile = handle
            .register_server("Silent".into(), format!("127.0.0.1:{port}"))
            .await
            .unwrap();
        let mut events = handle.subscribe_events();

        let connect_task = {
            let handle = Arc::clone(&handle);
            let server_id = profile.id.clone();
            tokio::spawn(async move { handle.connect(server_id, "Probe".into()).await })
        };

        tokio::time::timeout(Duration::from_secs(3), async {
            loop {
                match events.recv().await {
                    Ok(SessionEvent::State {
                        state: SessionState::Connecting,
                        ..
                    }) => break,
                    Ok(_) => {}
                    Err(_) => panic!("event stream closed before Connecting"),
                }
            }
        })
        .await
        .expect("actor should enter Connecting");

        let started = std::time::Instant::now();
        tokio::time::timeout(Duration::from_secs(2), handle.disconnect())
            .await
            .expect("disconnect must abort in-flight connect well before 8s timeout")
            .unwrap();
        assert!(started.elapsed() < Duration::from_secs(2));

        let connect_res = tokio::time::timeout(Duration::from_secs(1), connect_task)
            .await
            .expect("cancelled connect future must resolve immediately")
            .unwrap();
        assert!(matches!(connect_res, Err(SessionError::ConnectCancelled)));

        let snap = handle.hydrate().await.unwrap();
        assert!(matches!(snap.state, SessionState::Disconnected));
        assert!(snap.active_server_id.is_none());

        handle.shutdown().await.unwrap();
        drop(silent_udp);
        let _ = tokio::fs::remove_dir_all(dir).await;
    }

    #[tokio::test]
    async fn new_connect_aborts_in_flight_connect_and_switches_server_immediately() {
        let dir = std::env::temp_dir().join(format!(
            "flspeak-connect-abort-switch-{:x}",
            rand::random::<u64>()
        ));
        tokio::fs::create_dir_all(&dir).await.unwrap();
        let store_path = dir.join("preferences.json");

        let silent_a = tokio::net::UdpSocket::bind("127.0.0.1:0").await.unwrap();
        let silent_b = tokio::net::UdpSocket::bind("127.0.0.1:0").await.unwrap();
        let port_a = silent_a.local_addr().unwrap().port();
        let port_b = silent_b.local_addr().unwrap().port();

        let handle = Arc::new(
            SessionHandle::spawn_with_options(
                store_path,
                SessionOptions {
                    audio: false,
                    fallback_sync_interval: None,
                },
            )
            .unwrap(),
        );
        let server_a = handle
            .register_server("ServerA".into(), format!("127.0.0.1:{port_a}"))
            .await
            .unwrap();
        let server_b = handle
            .register_server("ServerB".into(), format!("127.0.0.1:{port_b}"))
            .await
            .unwrap();
        let mut events = handle.subscribe_events();

        let connect_a = {
            let handle = Arc::clone(&handle);
            let id = server_a.id.clone();
            tokio::spawn(async move { handle.connect(id, "Probe".into()).await })
        };

        tokio::time::timeout(Duration::from_secs(3), async {
            loop {
                match events.recv().await {
                    Ok(SessionEvent::State {
                        state: SessionState::Connecting,
                        ..
                    }) => break,
                    Ok(_) => {}
                    Err(_) => panic!("event stream closed before ServerA Connecting"),
                }
            }
        })
        .await
        .expect("actor should enter Connecting for ServerA");

        let connect_b = {
            let handle = Arc::clone(&handle);
            let id = server_b.id.clone();
            tokio::spawn(async move { handle.connect(id, "Probe".into()).await })
        };

        let res_a = tokio::time::timeout(Duration::from_secs(2), connect_a)
            .await
            .expect("ServerA connect must be aborted immediately by ServerB connect")
            .unwrap();
        assert!(matches!(res_a, Err(SessionError::ConnectCancelled)));

        // Wait for Actor to start connecting to ServerB.
        tokio::time::timeout(Duration::from_secs(2), async {
            loop {
                let snap = handle.hydrate().await.unwrap();
                if matches!(snap.state, SessionState::Connecting)
                    && snap.active_server_id.as_deref() == Some(server_b.id.as_str())
                {
                    break;
                }
                tokio::time::sleep(Duration::from_millis(10)).await;
            }
        })
        .await
        .expect("actor should immediately transition to Connecting for ServerB");

        tokio::time::timeout(Duration::from_secs(2), handle.disconnect())
            .await
            .expect("disconnect should abort ServerB promptly")
            .unwrap();
        let res_b = tokio::time::timeout(Duration::from_secs(1), connect_b)
            .await
            .unwrap()
            .unwrap();
        assert!(matches!(res_b, Err(SessionError::ConnectCancelled)));

        handle.shutdown().await.unwrap();
        drop(silent_a);
        drop(silent_b);
        let _ = tokio::fs::remove_dir_all(dir).await;
    }
}
