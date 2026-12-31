//! Dart 可见的会话 API：只做转发与类型转换，Dart 拿到的类型都在本文件定义。

use std::path::{Path, PathBuf};
use std::sync::Arc;

use flutter_rust_bridge::for_generated::SseCodec;
use flutter_rust_bridge::{BaseAsyncRuntime, frb};
use parking_lot::Mutex;
use proto::ConnectError;
use server::ServerProfile as ServerProfileCore;
use session::{
    AudioDeviceView as CoreAudioDeviceView, BotCommandView as CoreBotCommandView,
    ChannelView as CoreChannelView, ClientType as CoreClientType, ClientView as CoreClientView,
    ConnectAuthOptions as CoreConnectAuthOptions, ConnectPasswordKind as CoreConnectPasswordKind,
    IdentityListView as CoreIdentityListView, IdentityView as CoreIdentityView,
    KickKind as CoreSessionKickKind, MemberAudioOverride as CoreMemberAudioOverrideModel,
    NetworkTelemetry as CoreNetworkTelemetry, PowerMode as CoreSessionPowerMode,
    PublisherSignal as CorePublisherSignal, SecretUpdate as CoreSecretUpdate,
    ServerIconView as CoreServerIconView, ServerProfileOptions as CoreServerProfileOptions,
    SessionError, SessionEvent, SessionHandle, SessionHydrationSnapshot,
    SessionState as SessionStateCore, SoundCueEventToggles as CoreSoundCueEventTogglesModel,
    SoundCuesSettings as CoreSoundCuesSettingsModel, StreamEndReason as CoreStreamEndReason,
    StreamView as CoreStreamView, TextMessageView as CoreTextMessage,
    TransferDirection as SessionTransferDirection,
    Ts3IdentityImportPreview as CoreTs3IdentityImportPreview, TypingPeerView as CoreTypingPeerView,
    WebPanelView as CoreWebPanelView,
};

#[frb]
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct IdentityView {
    pub id: String,
    pub nickname: String,
    pub sha1_uid: String,
    pub sha256_uid: String,
    pub security_level: i32,
    pub created_at: u64,
    #[frb(default = "false")]
    pub corrupted: bool,
}

#[frb]
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct IdentityListView {
    pub active_identity_id: String,
    pub identities: Vec<IdentityView>,
    #[frb(default = "false")]
    pub locked: bool,
}

#[frb]
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Ts3IdentityImportPreviewView {
    pub sha1_uid: String,
    pub sha256_uid: String,
    pub security_level: i32,
    pub suggested_nickname: Option<String>,
    pub duplicate_identity_id: Option<String>,
}

use crate::frb_generated::StreamSink;

#[frb]
#[derive(Debug, Clone)]
pub struct ServerProfileView {
    pub id: String,
    pub label: String,
    pub host: String,
    pub port: u16,
    #[frb(default = "false")]
    pub explicit_port: bool,
    pub identity_id: Option<String>,
    pub default_channel: Option<String>,
    #[frb(default = "false")]
    pub has_server_password: bool,
    #[frb(default = "false")]
    pub has_default_channel_password: bool,
    #[frb(default = "false")]
    pub has_privilege_key: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum SecretUpdateView {
    Unchanged,
    Clear,
    Set { value: String },
}

#[frb]
#[derive(Debug, Clone)]
pub struct ServerProfileOptionsView {
    pub default_channel: Option<String>,
    pub identity_id: Option<String>,
    pub server_password: Option<SecretUpdateView>,
    pub default_channel_password: Option<SecretUpdateView>,
    pub privilege_key: Option<SecretUpdateView>,
}

#[frb]
#[derive(Debug, Clone)]
pub struct ConnectAuthOptionsView {
    pub server_password: Option<String>,
    pub default_channel_password: Option<String>,
    #[frb(default = "false")]
    pub skip_default_channel: bool,
    #[frb(default = "false")]
    pub save_server_password: bool,
    #[frb(default = "false")]
    pub save_default_channel_password: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ConnectPasswordKindView {
    Server,
    DefaultChannel,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TypingPeerView {
    pub client_id: i32,
    pub uid: String,
}

#[derive(Debug, Clone)]
pub struct ServerIconView {
    pub server_id: String,
    pub bytes: Vec<u8>,
}

#[derive(Debug, Clone)]
pub struct ChannelView {
    pub icon_id: Option<u32>,
    pub id: u64,
    pub parent_id: u64,
    pub order: Option<u64>,
    pub name: String,
    pub description: String,
    pub max_clients: Option<u16>,
    pub max_clients_limited: Option<bool>,
    pub password_protected: Option<bool>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum ClientType {
    #[default]
    Standard,
    FlSpeak,
    Bot,
    Custom,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct BotCommandView {
    pub name: String,
    pub args: String,
    pub desc: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct WebPanelView {
    pub url: String,
    pub title: Option<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CoreKickKind {
    Channel,
    Server,
    Ban,
    FloodBan,
}

#[frb]
#[derive(Debug, Clone)]
pub struct ClientView {
    pub id: i32,
    pub nickname: String,
    pub uid: String,
    pub channel_id: u64,
    /// 说话权重，用于频道内成员排序。
    #[frb(default = "0")]
    pub talk_power: i32,
    /// 麦克风静音（服务器回显）；目录快照没带标志时为 null。
    pub input_muted: Option<bool>,
    /// 扬声器静音（服务器回显）。
    pub output_muted: Option<bool>,
    /// 仅禁听（服务器回显）。
    pub output_only_muted: Option<bool>,
    /// 麦克风硬件可用状态（服务器回显）。
    pub has_input_hardware: Option<bool>,
    /// 扬声器硬件可用状态（服务器回显）。
    pub has_output_hardware: Option<bool>,
    /// 离开状态（服务器回显）。
    pub away: Option<bool>,
    /// 离开时留下的说明文字。
    pub away_message: Option<String>,
    /// 是否为优先发言人。
    pub is_priority_speaker: Option<bool>,
    /// 是否正在录制。
    pub is_recording: Option<bool>,
    /// 客户端自定义图标 ID。
    pub icon_id: Option<u32>,
    /// 当前所在频道的频道组 ID。
    pub channel_group_id: Option<u64>,
    /// 频道组继承来源频道 ID；未继承时为空。
    pub channel_group_inherited_channel_id: Option<u64>,
    /// 客户端所属服务器组 ID 列表。
    #[frb(default = "const []")]
    pub server_groups: Vec<u64>,
    /// 客户端国家/地区代码。
    pub country: Option<String>,
    #[frb(default = "false")]
    pub is_streaming: bool,
    /// 是否为 TeamSpeak ServerQuery 客户端（`client_type == 1`）。
    #[frb(default = "false")]
    pub is_server_query: bool,
    #[frb(default = "ClientType.standard")]
    pub client_type: ClientType,
    pub app_name: Option<String>,
    pub app_version: Option<String>,
    #[frb(default = "const []")]
    pub capabilities: Vec<String>,
    #[frb(default = "const []")]
    pub bot_commands: Vec<BotCommandView>,
    #[frb(default = "false")]
    pub bot_commands_loaded: bool,
    pub bot_command_prefix: Option<String>,
    pub web_panel: Option<WebPanelView>,
}

#[frb]
#[derive(Debug, Clone)]
pub struct CoreMessage {
    #[frb(default = "0")]
    pub seq: u64,
    #[frb(default = "0")]
    pub history_cursor: u64,
    pub from: String,
    pub from_uid: String,
    pub from_id: i32,
    pub message: String,
    pub target_mode: i32,
    pub target_id: u64,
    /// 私聊对话的另一方 UID；频道与服务器广播为空。
    pub peer_uid: String,
    #[frb(default = "false")]
    pub from_self: bool,
    pub at: u64,
}

#[frb]
#[derive(Debug, Clone)]
pub struct CoreVoiceState {
    pub muted: bool,
    pub deafened: bool,
    pub away: bool,
    pub ptt_mode: bool,
    pub ptt_active: bool,
    pub input_ready: bool,
    pub output_ready: bool,
    pub message: Option<String>,
    /// 是否正在测试麦克风。
    #[frb(default = "false")]
    pub testing_mic: bool,
    /// 当前生效输入设备的麦克风增益（dB，范围 -20..=20）。
    #[frb(default = "0")]
    pub mic_gain_db: i32,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreMemberAudioOverride {
    pub uid: String,
    pub volume_offset_percent: i32,
    pub muted: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreSoundCueEventToggles {
    pub connection: bool,
    pub channel: bool,
    pub poke: bool,
    pub direct_message: bool,
    pub microphone: bool,
    pub speaker: bool,
    pub screen_share: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreSoundCueCustomFile {
    pub cue_id: String,
    pub filename: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreSoundCuesSettings {
    pub enabled: bool,
    pub volume_percent: u32,
    pub events: CoreSoundCueEventToggles,
    pub custom_files: Vec<CoreSoundCueCustomFile>,
}

#[derive(Debug, Clone)]
pub struct CoreBuiltinSoundCueAsset {
    pub cue_id: String,
    pub bytes: Vec<u8>,
}

#[derive(Debug, Clone)]
pub struct NetworkTelemetry {
    pub round_trip_ms: Option<f64>,
    pub jitter_ms: Option<f64>,
    pub recent_failure_percent: f64,
    pub probes_sent: u64,
    pub probes_failed: u64,
    pub connected_seconds: u64,
    pub loss_in_percent: Option<f64>,
    pub loss_out_percent: Option<f64>,
    pub sampled_at: u64,
}

#[derive(Debug, Clone)]
pub struct AudioDeviceView {
    pub id: String,
    pub name: String,
    pub is_default: bool,
}

#[derive(Debug, Clone)]
pub struct AudioDevicesView {
    pub inputs: Vec<AudioDeviceView>,
    pub outputs: Vec<AudioDeviceView>,
    pub current_input_id: Option<String>,
    pub current_output_id: Option<String>,
}

#[derive(Debug, Clone)]
pub enum CoreTransferDirection {
    Upload,
    Download,
}

#[derive(Debug, Clone)]
pub struct StreamView {
    pub id: String,
    pub client_id: i32,
    pub name: String,
    pub has_audio: bool,
}

#[derive(Debug, Clone, Copy)]
pub enum StreamEndReason {
    SourceStopped,
    SourceLeft,
    SourceMoved,
    SelfMoved,
    Disconnected,
    Removed,
    Rejected,
    Left,
}

#[derive(Debug, Clone)]
pub enum PublisherSignal {
    Answer {
        sdp: String,
    },
    IceCandidate {
        sdp: String,
        mid: Option<String>,
        m_line: Option<i32>,
    },
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CorePowerMode {
    Foreground,
    ShallowSleep,
    DeepSleep,
}

#[frb]
#[derive(Debug, Clone)]
pub enum CoreSessionState {
    Disconnected,
    Connecting,
    Connected {
        client_id: i32,
        channel_id: u64,
        #[frb(default = "false")]
        screen_share_supported: bool,
    },
    Reconnecting {
        attempt: u32,
        delay_ms: u64,
    },
}

#[frb]
#[derive(Debug, Clone)]
pub struct CoreHistoryPage {
    pub messages: Vec<CoreMessage>,
    pub has_more: bool,
    pub oldest_cursor: Option<u64>,
}

/// 送往 Dart 的事件。语音帧不走这里，它在 Rust 侧直接进音频后端。
#[frb]
#[derive(Debug, Clone)]
pub enum CoreEvent {
    Network {
        telemetry: NetworkTelemetry,
    },
    AccessChanged,
    State {
        state: CoreSessionState,
        connected_identity_id: Option<String>,
    },
    Servers {
        profiles: Vec<ServerProfileView>,
    },
    /// 本地多身份列表快照更新（切换、新建、导入、改名、删除、升级或锁定）。
    Identities {
        list: IdentityListView,
    },
    /// 本地凭据库锁定状态（密钥不可用或解密失败时为 `true`，阻断凭据写入直到用户重置）。
    SecretsStoreState {
        locked: bool,
    },
    /// 自动重连遇到服务器密码或默认频道密码失效，需中止重连并转交前端弹窗输入。
    ConnectPasswordRequired {
        server_id: String,
        kind: ConnectPasswordKindView,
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
    /// 纯频道目录增量同步事件，不触发权限探针缓存失效。
    Channels {
        channels: Vec<ChannelView>,
    },
    /// 指定频道描述缓存失效（描述被编辑或整棵子树被删除）。
    ChannelDescriptionsInvalidated {
        channel_ids: Vec<u64>,
    },
    /// 私聊正在输入中的活跃对端列表（按 `client_id` 排序）。
    Typing {
        peers: Vec<TypingPeerView>,
    },
    History {
        messages: Vec<CoreMessage>,
        #[frb(default = "false")]
        has_more: bool,
        oldest_cursor: Option<u64>,
    },
    TextMessage {
        #[frb(default = "0")]
        seq: u64,
        #[frb(default = "0")]
        history_cursor: u64,
        from: String,
        from_uid: String,
        from_id: i32,
        message: String,
        target_mode: i32,
        target_id: u64,
        /// 私聊对话的另一方 UID；频道与服务器广播为空。
        peer_uid: String,
        #[frb(default = "false")]
        from_self: bool,
        at: u64,
    },
    Poked {
        from: String,
        message: String,
    },
    ClientJoined {
        client: ClientView,
    },
    ClientLeft {
        id: i32,
    },
    ClientMoved {
        client: ClientView,
    },
    /// 某个客户端（含自己）的合并后完整成员视图更新。
    ClientUpdated {
        client: ClientView,
    },
    /// 本端被踢出频道、踢出服务器或被封禁。
    Kicked {
        kind: CoreKickKind,
        invoker_name: String,
        reason: String,
        ban_duration_ms: Option<u64>,
    },
    Voice {
        state: CoreVoiceState,
    },
    /// Authoritative list of UID-keyed local volume/mute overrides.
    MemberAudioChanged {
        overrides: Vec<CoreMemberAudioOverride>,
    },
    /// Updated sound cues configuration.
    SoundCuesChanged {
        settings: CoreSoundCuesSettings,
    },
    /// 指定的音频设备已不可用，后端已自动回退到系统默认设备。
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
        mic: f64,
        received: f64,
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
        direction: CoreTransferDirection,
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
        #[frb(default = "false")]
        cancelled: bool,
    },
    Streams {
        streams: Vec<StreamView>,
        watching: Option<String>,
    },
    StreamOffer {
        stream_id: String,
        source_client_id: i32,
        sdp: String,
    },
    StreamIceCandidate {
        stream_id: String,
        source_client_id: i32,
        sdp: String,
        mid: Option<String>,
        m_line: Option<i32>,
    },
    StreamEnded {
        stream_id: String,
        reason: StreamEndReason,
    },
    ScreenSharePublished {
        stream_id: String,
    },
    ScreenShareStopped,
    StreamViewerJoinRequested {
        stream_id: String,
        viewer_clid: i32,
    },
    PublisherSignalReceived {
        stream_id: String,
        viewer_clid: i32,
        signal: PublisherSignal,
    },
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

#[derive(Debug, Clone)]
pub enum CoreError {
    /// 地址为空或格式非法。
    InvalidAddress {
        message: String,
    },
    /// 图片地址被 SSRF 防护拒绝（环回、私网或本地保留域名）。
    BlockedAddress {
        message: String,
    },
    /// 建连或协议层失败。
    Connection {
        message: String,
    },
    /// 建连或协议操作超时。
    Timeout {
        message: String,
    },
    /// 建连已被主动取消。
    ConnectCancelled,
    /// 连接被服务器明确拒绝（详细原因已通过独立会话事件推送）。
    ConnectRejected,
    /// 已转入身份安全等级提升流程，由升级进度事件与横幅接管提示。
    IdentityUpgradeStarted,
    /// 参数或昵称长度不符合协议要求（本地校验或 TS 错误码 `1541`）。
    InvalidParameterSize,
    /// 服务器要求密码或密码错误（TS 错误码 `1028`）。
    ServerPasswordRequired {
        message: String,
    },
    ChannelPasswordRequired {
        message: String,
    },
    /// 权限密钥无效或已被使用（TS 错误码 `3840`）。
    PrivilegeKeyInvalid {
        message: String,
    },
    /// 当前无权限使用权限密钥（TS 错误码 `2568`）。
    PrivilegeKeyPermissionDenied {
        message: String,
    },
    /// 本地加密凭据库锁定（读取/解密失败），必须经用户确认重置后才可再次写入凭据。
    SecretsLocked {
        message: String,
    },
    /// 本地身份目录或旧版身份文件损坏，已锁定写入并保留原文件供恢复。
    IdentityStoreLocked {
        message: String,
    },
    /// 指定的本地身份不存在。
    IdentityNotFound,
    /// 指定的本地身份密钥文件缺失或损坏。
    IdentityCorrupted,
    /// 导入的 TS3 身份公钥已存在于本地，拒绝覆盖。
    IdentityAlreadyExists {
        existing_id: String,
    },
    /// 该身份正在被当前连接或重连会话使用，无法删除。
    IdentityInUse,
    /// 至少保留一份本地身份，无法删除唯一身份。
    IdentityIsLast,
    /// 该身份正在提升安全等级，无法删除。
    IdentityUpgrading,
    /// 待导入的 TS3 `.ini` 文件超过单文件字节上限。
    IdentityImportTooLarge {
        max_bytes: u64,
    },
    /// 待导入的 TS3 `.ini` 文件格式无效、密钥损坏或公钥校验不通过。
    IdentityImportInvalid,
    /// 待导入的 TS3 `.ini` 文件无法读取或不是常规文件。
    IdentityImportReadFailed,
    /// 头像超过客户端或服务器上限。
    AvatarTooLarge {
        max_bytes: Option<u64>,
    },
    /// 当前服务器不允许修改头像。
    AvatarPermissionDenied,
    /// 图片不是 PNG / JPEG / GIF / WebP。
    AvatarUnsupportedFormat,
    /// 头像操作暂时不可用（未连接、传输失败或服务器未响应）。
    AvatarUnavailable,
    /// 聊天图片超过大小上限。
    ImageTooLarge {
        max_bytes: u64,
    },
    /// 聊天图片不是受支持的 PNG / JPEG / GIF / WebP 格式。
    ImageUnsupportedFormat,
    /// 外部图片未命中本地缓存且不在自动加载白名单内，需用户确认后才可联网加载。
    ExternalImageConfirmationRequired,
    /// 云图床兑换码无效或格式错误。
    CloudCdkInvalid,
    /// 云图床兑换码已过期。
    CloudCdkExpired,
    /// 云图床兑换码已被停用。
    CloudCdkBlocked,
    /// 云图床月度配额已用尽。
    CloudQuotaExceeded {
        resets_at: Option<u64>,
    },
    /// 云图床单日共享设备 IP 数量已达上限。
    CloudDailyIpLimit {
        resets_at: Option<u64>,
    },
    /// 上传图片未通过安全策略检查。
    CloudContentBlocked,
    /// 目标文件或目录已存在。
    FileAlreadyExists,
    /// 远端文件或目录不存在。
    FileNotFound,
    /// 当前无权执行该频道文件操作。
    FilePermissionDenied,
    /// 文件传输超出服务器或客户端配额。
    FileQuotaExceeded,
    /// 远端文件路径或名称非法。
    FileInvalidPath,
    /// 当前服务器不支持屏幕共享。
    ScreenShareUnsupported,
    /// 当前服务器不支持该操作（如 S3 模式创建空目录）。
    OperationUnsupported,
    /// 当前无权限执行该操作（TS 错误码 `2568` 或本地权限校验拒绝）。
    PermissionDenied,
    /// 目标成员已离线、频道已变更或身份不再匹配。
    MemberUnavailable,
    /// 目标权限组不可用或不可直接修改。
    GroupUnavailable,
    /// 已连接状态下协议操作失败（非建连或断连错误）。
    OperationFailed,
    /// 文件传输已被用户主动取消。
    TransferCancelled,
    /// 自定义提示音文件超过大小上限。
    SoundCueTooLarge {
        max_bytes: u64,
    },
    /// 自定义提示音超过时长上限。
    SoundCueTooLong {
        max_secs: u32,
    },
    /// 自定义提示音格式不受支持或文件无效。
    SoundCueUnsupportedFormat,
    /// 桥自身的问题。
    Internal {
        message: String,
    },
}

#[frb]
#[derive(Debug, Clone)]
pub struct AccessView {
    pub member_add_power: Option<i32>,
    pub member_remove_power: Option<i32>,
    pub kick_channel_power: Option<i32>,
    pub kick_server_power: Option<i32>,
    #[frb(default = "false")]
    pub can_manage_members: bool,
    #[frb(default = "false")]
    pub can_kick_channel: bool,
    #[frb(default = "false")]
    pub can_kick_server: bool,
    pub connection_epoch: Option<u64>,
}
#[derive(Debug, Clone)]
pub enum KickTarget {
    Channel,
    Server,
}
#[derive(Debug, Clone)]
pub enum GroupKind {
    Server,
    Channel,
}
#[frb]
#[derive(Debug, Clone)]
pub struct MemberGroupView {
    pub channel_id: u64,
    pub id: u64,
    pub name: String,
    pub kind: GroupKind,
    pub member: bool,
    pub can_add: bool,
    pub can_remove: bool,
    #[frb(default = "true")]
    pub persistent: bool,
    #[frb(default = "false")]
    pub inherited: bool,
    pub inherited_channel_id: Option<u64>,
    #[frb(default = "0")]
    pub sort_id: i32,
    #[frb(default = "0")]
    pub icon_id: u32,
}
#[derive(Debug, Clone)]
pub struct ChannelFileView {
    pub name: String,
    pub path: String,
    pub directory: bool,
    pub size: u64,
}

#[frb]
#[derive(Debug, Clone)]
pub struct ChannelFileAccessView {
    #[frb(default = "false")]
    pub supports_create_directory: bool,
    #[frb(default = "false")]
    pub can_browse: bool,
    #[frb(default = "false")]
    pub can_upload: bool,
    #[frb(default = "false")]
    pub can_download: bool,
    #[frb(default = "false")]
    pub can_create_directory: bool,
    #[frb(default = "false")]
    pub can_rename: bool,
    #[frb(default = "false")]
    pub can_delete: bool,
}

#[frb]
#[derive(Debug, Clone)]
pub struct DirectorySummaryView {
    #[frb(default = "0")]
    pub file_count: u64,
    #[frb(default = "0")]
    pub total_bytes: u64,
    #[frb(default = "false")]
    pub is_s3: bool,
}

#[frb]
#[derive(Debug, Clone)]
pub struct BatchFileOperationView {
    #[frb(default = "0")]
    pub succeeded: u32,
    #[frb(default = "0")]
    pub failed: u32,
    #[frb(default = "false")]
    pub cancelled: bool,
    #[frb(default = "const []")]
    pub failed_paths: Vec<String>,
}

#[frb]
#[derive(Debug, Clone)]
pub struct ChatDraftEntryView {
    pub server_id: Option<String>,
    pub channel_id: u64,
    /// `ChatScope` 协议范围：1 = 私聊，2 = 本频道，3 = 整个服务器。
    pub scope: i32,
    pub recipient_uid: Option<String>,
    pub recipient_id: Option<i32>,
    pub text: String,
    #[frb(default = "-1")]
    pub selection_base: i32,
    #[frb(default = "-1")]
    pub selection_extent: i32,
}

#[frb]
#[derive(Debug, Clone)]
pub struct SelectedMemberContextView {
    pub server_id: Option<String>,
    pub client_id: i32,
    pub uid: String,
    pub snapshot: ClientView,
    pub selection_epoch: u64,
}

#[frb]
#[derive(Debug, Clone)]
pub struct UiTransientContextView {
    pub selected_channel_server_id: Option<String>,
    pub selected_channel_id: Option<u64>,
    pub selected_member: Option<SelectedMemberContextView>,
    /// 工作区主区域活动页签：`"chat"` / `"media"` / `"files"` / `"details"`。
    pub main_tab: String,
    /// `ChatScope` 协议范围：1 = 私聊，2 = 本频道，3 = 整个服务器。
    pub chat_scope: i32,
    pub direct_recipient_uid: Option<String>,
    pub direct_recipient_id: Option<i32>,
    /// 未读消息所属范围（如 2 = 本频道，3 = 整个服务器）。
    pub unread_scopes: Vec<i32>,
    pub unread_peers: Vec<String>,
    pub last_seen_message_seq: u64,
    /// 仅存纯文本输入草稿（最多保留 32 条，不存图片字节）。
    pub text_drafts: Vec<ChatDraftEntryView>,
    #[frb(default = "false")]
    pub network_panel_pinned: bool,
}

#[frb]
#[derive(Debug, Clone)]
pub struct SessionHydrationView {
    pub state: CoreSessionState,
    pub connection_epoch: u64,
    pub active_server_id: Option<String>,
    pub servers: Vec<ServerProfileView>,
    #[frb(default = "false")]
    pub secrets_locked: bool,
    pub identities: IdentityListView,
    pub connected_identity_id: Option<String>,
    pub server_icons: Vec<ServerIconView>,
    pub channels: Vec<ChannelView>,
    pub clients: Vec<ClientView>,
    pub messages: Vec<CoreMessage>,
    #[frb(default = "false")]
    pub has_more_history: bool,
    pub oldest_history_cursor: Option<u64>,
    pub latest_message_seq: u64,
    pub voice: CoreVoiceState,
    pub speaking: Vec<i32>,
    pub self_speaking: bool,
    #[frb(default = "const []")]
    pub typing_peers: Vec<TypingPeerView>,
    pub streams: Vec<StreamView>,
    pub watching_stream_id: Option<String>,
    pub network: Option<NetworkTelemetry>,
    pub identity_upgrade_target: Option<i32>,
    pub identity_upgrade_identity_id: Option<String>,
    pub power_mode: CorePowerMode,
    pub active_transfer_count: u32,
    pub ui_context: Option<UiTransientContextView>,
    #[frb(default = "const []")]
    pub member_audio: Vec<CoreMemberAudioOverride>,
    pub sound_cues: CoreSoundCuesSettings,
}

/// Dart 侧持有的核心句柄。
#[frb(opaque)]
pub struct CoreSession {
    handle: Arc<SessionHandle>,
    events_cancel: Mutex<Option<tokio::sync::watch::Sender<bool>>>,
    persistent: bool,
}

impl Drop for CoreSession {
    fn drop(&mut self) {
        self.cancel_events();
    }
}

impl From<session::AccessView> for AccessView {
    fn from(access: session::AccessView) -> Self {
        Self {
            member_add_power: access.member_add_power,
            member_remove_power: access.member_remove_power,
            kick_channel_power: access.kick_channel_power,
            kick_server_power: access.kick_server_power,
            can_manage_members: access.can_manage_members,
            can_kick_channel: access.can_kick_channel,
            can_kick_server: access.can_kick_server,
            connection_epoch: access.connection_epoch,
        }
    }
}

impl CoreSession {
    fn cancel_events(&self) {
        let sender = self.events_cancel.lock().take();
        if let Some(tx) = sender {
            let _ = tx.send(true);
        }
        if self.persistent {
            crate::persistent::cancel_view_events();
        }
    }

    #[cfg(test)]
    pub(crate) fn subscribe_for_test(&self) -> session::SessionSubscription {
        self.handle.subscribe()
    }

    #[frb(sync)]
    pub fn new(store_path: String, audio_enabled: Option<bool>) -> Result<CoreSession, CoreError> {
        Ok(CoreSession {
            handle: Arc::new(SessionHandle::spawn_with_options(
                PathBuf::from(store_path),
                session::SessionOptions {
                    audio: audio_enabled.unwrap_or(true),
                    ..session::SessionOptions::default()
                },
            )?),
            events_cancel: Mutex::new(None),
            persistent: false,
        })
    }

    /// 附着或初始化常驻持久化会话；视图卸载后句柄槽位仍保留在 Rust 侧。
    #[frb(sync)]
    pub fn attach_or_init(
        store_path: String,
        audio_enabled: Option<bool>,
    ) -> Result<CoreSession, CoreError> {
        let handle = crate::persistent::attach_or_init(
            PathBuf::from(store_path),
            audio_enabled.unwrap_or(true),
        )?;
        Ok(CoreSession {
            handle,
            events_cancel: Mutex::new(None),
            persistent: true,
        })
    }

    /// 主动解除当前前端视图事件转发，不停止后台持久化会话。
    #[frb(sync)]
    pub fn detach_view(&self) {
        self.cancel_events();
    }

    /// 引擎进入无头卸载前暂存纯文本 UI 上下文（草稿上限 32 条）。
    #[frb(sync)]
    pub fn save_ui_context(&self, context: UiTransientContextView) {
        let mut context = context;
        if context.text_drafts.len() > crate::persistent::MAX_TEXT_DRAFTS {
            let excess = context.text_drafts.len() - crate::persistent::MAX_TEXT_DRAFTS;
            context.text_drafts.drain(..excess);
        }
        if self.persistent {
            crate::persistent::save_ui_context(context);
        }
    }

    /// 单次往返拉取完整会话快照并消费暂存的 UI 瞬态上下文。
    pub async fn hydrate(&self) -> Result<SessionHydrationView, CoreError> {
        let snapshot = self.handle.hydrate().await?;
        let ui_context = if self.persistent {
            crate::persistent::take_ui_context()
        } else {
            None
        };
        Ok(SessionHydrationView::from_snapshot(snapshot, ui_context))
    }

    /// 订阅事件流。
    ///
    /// 可通过 `detach_view()` / 丢弃句柄立即唤醒退出，或在 `shutdown()` 之后随广播关闭收尾。
    pub fn events(&self, sink: StreamSink<CoreEvent, SseCodec>) -> Result<(), CoreError> {
        let (cancel_tx, mut cancel_rx) = tokio::sync::watch::channel(false);
        if self.persistent {
            crate::persistent::register_view_events_cancel(cancel_tx.clone());
        }
        {
            let mut guard = self.events_cancel.lock();
            if let Some(prev) = guard.replace(cancel_tx) {
                let _ = prev.send(true);
            }
        }
        let mut events = self.handle.subscribe();
        super::FLUTTER_RUST_BRIDGE_HANDLER
            .async_runtime()
            .spawn(async move {
                loop {
                    tokio::select! {
                        biased;
                        changed = cancel_rx.changed() => {
                            if changed.is_err() || *cancel_rx.borrow() {
                                break;
                            }
                        }
                        recv = events.recv() => match recv {
                            Ok(event) => {
                                if sink.add(CoreEvent::from(event)).is_err() {
                                    break;
                                }
                            }
                            Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => continue,
                            Err(tokio::sync::broadcast::error::RecvError::Closed) => break,
                        }
                    }
                }
            });
        Ok(())
    }

    pub async fn list_servers(&self) -> Result<Vec<ServerProfileView>, CoreError> {
        let profiles = self.handle.list_servers().await?;
        Ok(profiles.into_iter().map(ServerProfileView::from).collect())
    }

    pub async fn list_server_icons(&self) -> Result<Vec<ServerIconView>, CoreError> {
        let icons = self.handle.list_server_icons().await?;
        Ok(icons.into_iter().map(ServerIconView::from).collect())
    }

    /// 录入服务器。地址在这里解析并登记，连接目标只能来自档案。
    pub async fn register_server(
        &self,
        label: String,
        address: String,
        options: Option<ServerProfileOptionsView>,
    ) -> Result<ServerProfileView, CoreError> {
        let profile = self
            .handle
            .register_server_with_options(
                label,
                address,
                options
                    .map(CoreServerProfileOptions::from)
                    .unwrap_or_default(),
            )
            .await?;
        Ok(ServerProfileView::from(profile))
    }

    pub async fn remove_server(&self, id: String) -> Result<(), CoreError> {
        Ok(self.handle.remove_server(id).await?)
    }

    pub async fn update_server(
        &self,
        id: String,
        label: String,
        address: String,
        options: Option<ServerProfileOptionsView>,
    ) -> Result<ServerProfileView, CoreError> {
        Ok(self
            .handle
            .update_server_with_options(
                id,
                label,
                address,
                options
                    .map(CoreServerProfileOptions::from)
                    .unwrap_or_default(),
            )
            .await?
            .into())
    }

    /// 归档受损凭据文件并重建本地加密凭据库（用户显式确认后调用）。
    pub async fn reset_secret_store(&self) -> Result<(), CoreError> {
        Ok(self.handle.reset_secret_store().await?)
    }

    pub async fn state(&self) -> Result<CoreSessionState, CoreError> {
        Ok(self.handle.state().await?.into())
    }

    pub async fn connect(
        &self,
        id: String,
        nickname: String,
        options: Option<ConnectAuthOptionsView>,
    ) -> Result<(), CoreError> {
        if self.persistent {
            crate::persistent::note_connecting_server(&self.handle, &id);
        }
        Ok(self
            .handle
            .connect_with_options(
                id,
                nickname,
                options
                    .map(CoreConnectAuthOptions::from)
                    .unwrap_or_default(),
            )
            .await?)
    }

    /// 在已连接状态下兑换权限密钥。
    pub async fn use_privilege_key(&self, token: String) -> Result<(), CoreError> {
        Ok(self.handle.use_privilege_key(token).await?)
    }

    pub async fn disconnect(&self) -> Result<(), CoreError> {
        Ok(self.handle.disconnect().await?)
    }

    pub async fn load_history_page(
        &self,
        target_mode: Option<i32>,
        target_id: Option<u64>,
        peer_uid: Option<String>,
        before_cursor: Option<u64>,
        limit: u32,
    ) -> Result<CoreHistoryPage, CoreError> {
        let page = self
            .handle
            .load_history_page(
                target_mode,
                target_id,
                peer_uid,
                before_cursor,
                limit as usize,
            )
            .await?;
        Ok(CoreHistoryPage {
            messages: page.messages.into_iter().map(CoreMessage::from).collect(),
            has_more: page.has_more,
            oldest_cursor: page.oldest_cursor,
        })
    }

    pub async fn clear_history(&self) -> Result<(), CoreError> {
        Ok(self.handle.clear_history().await?)
    }

    pub async fn clear_media_cache(&self) -> Result<(), CoreError> {
        Ok(self.handle.clear_media_cache().await?)
    }

    pub async fn update_nickname(&self, nickname: String) -> Result<(), CoreError> {
        Ok(self.handle.update_nickname(nickname).await?)
    }

    pub async fn send_text(
        &self,
        target_mode: i32,
        target_id: u64,
        message: String,
    ) -> Result<(), CoreError> {
        Ok(self
            .handle
            .send_text(target_mode, target_id, message)
            .await?)
    }

    /// 向私聊对端发送正在输入状态（`clientchatcomposing`），忽略未连接或协议拒绝。
    pub fn send_chat_composing(&self, client_id: i32) -> Result<(), CoreError> {
        Ok(self.handle.send_chat_composing(client_id)?)
    }

    /// 向私聊对端发送关闭私聊状态（`clientchatclosed`），忽略未连接或协议拒绝。
    pub fn close_private_chat(&self, client_id: i32) -> Result<(), CoreError> {
        Ok(self.handle.close_private_chat(client_id)?)
    }

    pub async fn poke(&self, client_id: i32, message: String) -> Result<(), CoreError> {
        Ok(self.handle.poke(client_id, message).await?)
    }

    pub async fn move_to_channel(
        &self,
        client_id: i32,
        channel_id: u64,
        password: Option<String>,
    ) -> Result<(), CoreError> {
        Ok(self
            .handle
            .move_to_channel(client_id, channel_id, password)
            .await?)
    }

    pub async fn list_channels(&self) -> Result<Vec<ChannelView>, CoreError> {
        let channels = self.handle.list_channels().await?;
        Ok(channels.into_iter().map(ChannelView::from).collect())
    }

    pub async fn channel_description(&self, channel_id: u64) -> Result<String, CoreError> {
        Ok(self.handle.channel_description(channel_id).await?)
    }

    pub async fn list_clients(&self) -> Result<Vec<ClientView>, CoreError> {
        let clients = self.handle.list_clients().await?;
        Ok(clients.into_iter().map(ClientView::from).collect())
    }

    /// 在按需订阅模式下订阅聚焦的频道（全服订阅已开启时为空操作）。
    pub async fn subscribe_channel(&self, channel_id: u64) -> Result<(), CoreError> {
        Ok(self.handle.subscribe_channel(channel_id).await?)
    }

    /// 主动拉一次频道/成员快照；平时由实时频道通知与 5 分钟低频校对同步。
    pub async fn request_snapshot(&self) -> Result<(), CoreError> {
        Ok(self.handle.request_snapshot().await?)
    }

    /// 遥测面板打开时按需查询自身连接统计；关闭面板后调用方停止轮询。
    pub async fn sample_network(&self) -> Result<(), CoreError> {
        Ok(self.handle.sample_network().await?)
    }

    pub async fn set_muted(&self, muted: bool) -> Result<(), CoreError> {
        Ok(self.handle.set_muted(muted).await?)
    }

    pub async fn set_deafened(&self, deafened: bool) -> Result<(), CoreError> {
        Ok(self.handle.set_deafened(deafened).await?)
    }

    pub async fn set_away(&self, away: bool) -> Result<(), CoreError> {
        Ok(self.handle.set_away(away).await?)
    }

    /// 开关测试麦克风；`away_message` 为当前语言的离开文案，测试中切换语言时再次下发。
    pub async fn set_mic_test(
        &self,
        enabled: bool,
        away_message: Option<String>,
    ) -> Result<(), CoreError> {
        Ok(self.handle.set_mic_test(enabled, away_message).await?)
    }

    pub async fn set_ptt_mode(&self, enabled: bool) -> Result<(), CoreError> {
        Ok(self.handle.set_ptt_mode(enabled).await?)
    }

    pub async fn set_ptt_active(&self, active: bool) -> Result<(), CoreError> {
        Ok(self.handle.set_ptt_active(active).await?)
    }

    pub async fn cancel_identity_upgrade(&self) -> Result<(), CoreError> {
        Ok(self.handle.cancel_identity_upgrade().await?)
    }

    pub async fn set_auto_reconnect(&self, enabled: bool) -> Result<(), CoreError> {
        Ok(self.handle.set_auto_reconnect(enabled).await?)
    }

    pub async fn list_audio_devices(&self) -> Result<AudioDevicesView, CoreError> {
        Ok(self.handle.list_audio_devices().await?.into())
    }

    pub async fn set_audio_devices(
        &self,
        input: Option<String>,
        output: Option<String>,
    ) -> Result<(), CoreError> {
        Ok(self.handle.set_audio_devices(input, output).await?)
    }

    /// 通知后端系统音频设备拓扑已变化（如 Android 音频路由或外设热插拔回调）。
    #[frb(sync)]
    pub fn notify_audio_devices_changed(&self) {
        self.handle.notify_audio_devices_changed();
    }

    pub async fn set_mic_gain(&self, gain_db: i32, persist: bool) -> Result<(), CoreError> {
        Ok(self.handle.set_mic_gain(gain_db, persist).await?)
    }

    pub async fn set_member_audio(
        &self,
        uid: String,
        volume_offset_percent: i32,
        muted: bool,
        persist: bool,
    ) -> Result<(), CoreError> {
        Ok(self
            .handle
            .set_member_audio(uid, volume_offset_percent, muted, persist)
            .await?)
    }

    pub async fn register_builtin_sound_cues(
        &self,
        assets: Vec<CoreBuiltinSoundCueAsset>,
    ) -> Result<(), CoreError> {
        let converted = assets
            .into_iter()
            .map(|asset| (asset.cue_id, asset.bytes))
            .collect();
        Ok(self.handle.register_builtin_sound_cues(converted).await?)
    }

    pub async fn set_sound_cues_config(
        &self,
        config: CoreSoundCuesSettings,
        persist: bool,
    ) -> Result<(), CoreError> {
        Ok(self
            .handle
            .set_sound_cues_config(config.into(), persist)
            .await?)
    }

    pub async fn set_custom_sound_cue(
        &self,
        cue_id: String,
        source_path: String,
    ) -> Result<(), CoreError> {
        Ok(self
            .handle
            .set_custom_sound_cue(cue_id, source_path)
            .await?)
    }

    pub async fn clear_custom_sound_cue(&self, cue_id: String) -> Result<(), CoreError> {
        Ok(self.handle.clear_custom_sound_cue(cue_id).await?)
    }

    pub async fn preview_sound_cue(&self, cue_id: String) -> Result<(), CoreError> {
        Ok(self.handle.preview_sound_cue(cue_id).await?)
    }

    pub async fn set_microphone_permission(&self, granted: bool) -> Result<(), CoreError> {
        Ok(self.handle.set_mic_permitted(granted).await?)
    }

    pub async fn upload_file(
        &self,
        local_path: String,
        remote_path: String,
        channel_id: u64,
        password: Option<String>,
        overwrite: bool,
    ) -> Result<u64, CoreError> {
        Ok(self
            .handle
            .upload_file(local_path, remote_path, channel_id, password, overwrite)
            .await?)
    }

    pub async fn fetch_icon(&self, icon_id: u32) -> Result<Vec<u8>, CoreError> {
        Ok(self.handle.fetch_icon(icon_id).await?)
    }

    pub async fn fetch_avatar(&self, uid: String) -> Result<Option<Vec<u8>>, CoreError> {
        Ok(self.handle.fetch_avatar(uid).await?)
    }

    pub async fn load_self_avatar_snapshot(
        &self,
        identity_id: Option<String>,
    ) -> Result<Option<Vec<u8>>, CoreError> {
        Ok(self.handle.load_self_avatar_snapshot(identity_id).await?)
    }

    pub async fn list_identities(&self) -> Result<IdentityListView, CoreError> {
        Ok(self.handle.list_identities().await?.into())
    }

    pub async fn create_identity(
        &self,
        nickname: String,
        set_active: bool,
    ) -> Result<IdentityView, CoreError> {
        Ok(self
            .handle
            .create_identity(nickname, set_active)
            .await?
            .into())
    }

    pub async fn rename_identity(
        &self,
        id: String,
        nickname: String,
    ) -> Result<IdentityView, CoreError> {
        Ok(self.handle.rename_identity(id, nickname).await?.into())
    }

    pub async fn set_active_identity(&self, id: String) -> Result<(), CoreError> {
        Ok(self.handle.set_active_identity(id).await?)
    }

    pub async fn delete_identity(&self, id: String) -> Result<(), CoreError> {
        Ok(self.handle.delete_identity(id).await?)
    }

    pub async fn preview_ts3_identity_import(
        &self,
        path: String,
    ) -> Result<Ts3IdentityImportPreviewView, CoreError> {
        Ok(self.handle.preview_ts3_identity_import(path).await?.into())
    }

    pub async fn import_ts3_identity(
        &self,
        path: String,
        nickname: Option<String>,
        set_active: bool,
    ) -> Result<IdentityView, CoreError> {
        Ok(self
            .handle
            .import_ts3_identity(path, nickname, set_active)
            .await?
            .into())
    }

    pub async fn upload_avatar(&self, bytes: Vec<u8>) -> Result<(), CoreError> {
        self.handle
            .upload_avatar(bytes)
            .await
            .map_err(map_avatar_error)
    }

    pub async fn delete_avatar(&self) -> Result<(), CoreError> {
        self.handle.delete_avatar().await.map_err(map_avatar_error)
    }

    pub async fn access(&self) -> Result<AccessView, CoreError> {
        Ok(self.handle.access().await?.into())
    }
    pub async fn kick(
        &self,
        uid: String,
        client_id: i32,
        channel_id: u64,
        target: KickTarget,
        reason: String,
        connection_epoch: u64,
    ) -> Result<(), CoreError> {
        self.handle
            .kick(
                uid,
                client_id,
                channel_id,
                match target {
                    KickTarget::Channel => session::KickTarget::Channel,
                    KickTarget::Server => session::KickTarget::Server,
                },
                reason,
                connection_epoch,
            )
            .await?;
        Ok(())
    }
    pub async fn member_groups(
        &self,
        uid: String,
        client_id: i32,
    ) -> Result<Vec<MemberGroupView>, CoreError> {
        Ok(self
            .handle
            .member_groups(uid, client_id)
            .await?
            .into_iter()
            .map(|g| MemberGroupView {
                channel_id: g.channel_id,
                id: g.id,
                name: g.name,
                kind: match g.kind {
                    session::GroupKind::Server => GroupKind::Server,
                    session::GroupKind::Channel => GroupKind::Channel,
                },
                member: g.member,
                can_add: g.can_add,
                can_remove: g.can_remove,
                persistent: g.persistent,
                inherited: g.inherited,
                inherited_channel_id: g.inherited_channel_id,
                sort_id: g.sort_id,
                icon_id: g.icon_id,
            })
            .collect())
    }
    pub async fn set_member_group(
        &self,
        uid: String,
        client_id: i32,
        group_id: u64,
        channel_id: u64,
        kind: GroupKind,
        enabled: bool,
    ) -> Result<(), CoreError> {
        self.handle
            .set_member_group(
                uid,
                client_id,
                group_id,
                channel_id,
                match kind {
                    GroupKind::Server => session::GroupKind::Server,
                    GroupKind::Channel => session::GroupKind::Channel,
                },
                enabled,
            )
            .await?;
        Ok(())
    }
    pub async fn list_files(
        &self,
        channel_id: u64,
        path: String,
        password: Option<String>,
    ) -> Result<Vec<ChannelFileView>, CoreError> {
        Ok(self
            .handle
            .list_files(channel_id, path, password.unwrap_or_default())
            .await?
            .into_iter()
            .map(|f| ChannelFileView {
                name: f.name,
                path: f.path,
                directory: f.directory,
                size: f.size,
            })
            .collect())
    }

    pub async fn download_file(
        &self,
        remote_path: String,
        local_path: String,
        channel_id: u64,
        password: Option<String>,
    ) -> Result<u64, CoreError> {
        Ok(self
            .handle
            .download_file(remote_path, local_path, channel_id, password)
            .await?)
    }

    pub async fn cancel_transfer(&self, id: u64) -> Result<(), CoreError> {
        Ok(self.handle.cancel_transfer(id).await?)
    }

    pub async fn channel_file_access(
        &self,
        channel_id: u64,
    ) -> Result<ChannelFileAccessView, CoreError> {
        let access = self.handle.channel_file_access(channel_id).await?;
        Ok(ChannelFileAccessView {
            supports_create_directory: access.supports_create_directory,
            can_browse: access.can_browse,
            can_upload: access.can_upload,
            can_download: access.can_download,
            can_create_directory: access.can_create_directory,
            can_rename: access.can_rename,
            can_delete: access.can_delete,
        })
    }

    pub async fn create_directory(
        &self,
        channel_id: u64,
        path: String,
        password: Option<String>,
    ) -> Result<(), CoreError> {
        Ok(self
            .handle
            .create_directory(channel_id, path, password)
            .await?)
    }

    pub async fn inspect_directory(
        &self,
        channel_id: u64,
        path: String,
        password: Option<String>,
    ) -> Result<DirectorySummaryView, CoreError> {
        let summary = self
            .handle
            .inspect_directory(channel_id, path, password)
            .await?;
        Ok(DirectorySummaryView {
            file_count: summary.file_count,
            total_bytes: summary.total_bytes,
            is_s3: summary.is_s3,
        })
    }

    pub async fn rename_file(
        &self,
        channel_id: u64,
        old_path: String,
        new_path: String,
        is_directory: bool,
        password: Option<String>,
    ) -> Result<BatchFileOperationView, CoreError> {
        let result = self
            .handle
            .rename_file(channel_id, old_path, new_path, is_directory, password)
            .await?;
        Ok(BatchFileOperationView {
            succeeded: result.succeeded,
            failed: result.failed,
            cancelled: result.cancelled,
            failed_paths: result.failed_paths,
        })
    }

    pub async fn delete_file(
        &self,
        channel_id: u64,
        path: String,
        is_directory: bool,
        password: Option<String>,
    ) -> Result<BatchFileOperationView, CoreError> {
        let result = self
            .handle
            .delete_file(channel_id, path, is_directory, password)
            .await?;
        Ok(BatchFileOperationView {
            succeeded: result.succeeded,
            failed: result.failed,
            cancelled: result.cancelled,
            failed_paths: result.failed_paths,
        })
    }

    pub async fn upload_channel_image(
        &self,
        channel_id: u64,
        bytes: Vec<u8>,
        password: Option<String>,
    ) -> Result<String, CoreError> {
        Ok(self
            .handle
            .upload_channel_image(channel_id, bytes, password)
            .await?)
    }

    pub async fn fetch_channel_image(
        &self,
        channel_id: u64,
        remote_path: String,
    ) -> Result<Vec<u8>, CoreError> {
        Ok(self
            .handle
            .fetch_channel_image(channel_id, remote_path)
            .await?)
    }

    /// 流式上传频道聊天图片并推送字节进度。
    pub fn upload_channel_image_stream(
        &self,
        channel_id: u64,
        bytes: Vec<u8>,
        password: Option<String>,
        sink: StreamSink<CoreImageTransferEvent, SseCodec>,
    ) -> Result<(), CoreError> {
        let handle = Arc::clone(&self.handle);
        let progress = image_progress_callback(sink.clone());
        super::FLUTTER_RUST_BRIDGE_HANDLER
            .async_runtime()
            .spawn(async move {
                match handle
                    .upload_channel_image_with_progress(channel_id, bytes, password, Some(progress))
                    .await
                {
                    Ok(url) => {
                        let _ = sink.add(CoreImageTransferEvent::Uploaded {
                            url,
                            cloud_quota: None,
                        });
                    }
                    Err(err) => {
                        let _ = sink.add(CoreImageTransferEvent::Failed {
                            error: CoreError::from(err),
                        });
                    }
                }
            });
        Ok(())
    }

    /// 流式下载频道聊天图片并推送字节进度。
    pub fn fetch_channel_image_stream(
        &self,
        channel_id: u64,
        remote_path: String,
        sink: StreamSink<CoreImageTransferEvent, SseCodec>,
    ) -> Result<(), CoreError> {
        let handle = Arc::clone(&self.handle);
        let progress = image_progress_callback(sink.clone());
        super::FLUTTER_RUST_BRIDGE_HANDLER
            .async_runtime()
            .spawn(async move {
                match handle
                    .fetch_channel_image_with_progress(channel_id, remote_path, Some(progress))
                    .await
                {
                    Ok(bytes) => {
                        let _ = sink.add(CoreImageTransferEvent::Downloaded { bytes });
                    }
                    Err(err) => {
                        let _ = sink.add(CoreImageTransferEvent::Failed {
                            error: CoreError::from(err),
                        });
                    }
                }
            });
        Ok(())
    }

    pub async fn join_stream(&self, stream_id: String, source_clid: i32) -> Result<(), CoreError> {
        Ok(self.handle.join_stream(stream_id, source_clid).await?)
    }

    pub async fn leave_stream(&self, stream_id: String) -> Result<(), CoreError> {
        Ok(self.handle.leave_stream(stream_id).await?)
    }

    pub async fn send_stream_answer(
        &self,
        stream_id: String,
        target_clid: i32,
        sdp: String,
    ) -> Result<(), CoreError> {
        Ok(self
            .handle
            .send_stream_answer(stream_id, target_clid, sdp)
            .await?)
    }

    pub async fn send_stream_ice_candidate(
        &self,
        stream_id: String,
        target_clid: i32,
        sdp: String,
        mid: Option<String>,
        m_line: Option<i32>,
    ) -> Result<(), CoreError> {
        Ok(self
            .handle
            .send_stream_ice_candidate(stream_id, target_clid, sdp, mid, m_line)
            .await?)
    }

    pub async fn start_screen_share(
        &self,
        name: String,
        audio: bool,
        bitrate: u32,
        viewer_limit: u32,
    ) -> Result<(), CoreError> {
        Ok(self
            .handle
            .start_screen_share(name, audio, bitrate, viewer_limit)
            .await?)
    }

    pub async fn stop_screen_share(&self) -> Result<(), CoreError> {
        Ok(self.handle.stop_screen_share().await?)
    }

    pub async fn respond_stream_join_request(
        &self,
        viewer_clid: i32,
        accept: bool,
        offer_sdp: String,
    ) -> Result<(), CoreError> {
        Ok(self
            .handle
            .respond_stream_join_request(viewer_clid, accept, offer_sdp)
            .await?)
    }

    pub async fn send_publisher_ice_candidate(
        &self,
        viewer_clid: i32,
        sdp: String,
        mid: Option<String>,
        m_line: Option<i32>,
    ) -> Result<(), CoreError> {
        Ok(self
            .handle
            .send_publisher_ice_candidate(viewer_clid, sdp, mid, m_line)
            .await?)
    }

    pub async fn kick_stream_viewer(&self, viewer_clid: i32) -> Result<(), CoreError> {
        Ok(self.handle.kick_stream_viewer(viewer_clid).await?)
    }

    pub async fn query_peer_identity(&self, target_clid: i32) -> Result<(), CoreError> {
        Ok(self.handle.query_peer_identity(target_clid).await?)
    }

    pub async fn fetch_bot_commands(
        &self,
        target_clid: i32,
        target_uid: String,
    ) -> Result<(), CoreError> {
        Ok(self
            .handle
            .fetch_bot_commands(target_clid, target_uid)
            .await?)
    }

    pub async fn fetch_web_panel(
        &self,
        target_clid: i32,
        target_uid: String,
    ) -> Result<(), CoreError> {
        Ok(self.handle.fetch_web_panel(target_clid, target_uid).await?)
    }

    pub async fn set_power_mode(&self, mode: CorePowerMode) -> Result<(), CoreError> {
        if self.persistent {
            Ok(crate::persistent::set_power_mode(&self.handle, mode.into()).await?)
        } else {
            Ok(self.handle.set_power_mode(mode.into()).await?)
        }
    }

    pub async fn shutdown(&self) -> Result<(), CoreError> {
        Ok(self.handle.shutdown().await?)
    }
}

/// 聊天图片上传/下载流式事件：节流字节进度、最终结果与结构化错误。
///
/// FRB 2.x 的 `StreamSink<_, SseCodec>::add_error` 固定以 `AnyhowException`（UTF-8 字符串）
/// 解码，因此失败必须经 `sink.add` 传回 `CoreError` 变体，避免丢失类型信息。
#[derive(Debug, Clone)]
pub enum CoreImageTransferEvent {
    Progress {
        transferred: u64,
        total: Option<u64>,
    },
    Uploaded {
        url: String,
        cloud_quota: Option<CloudUploadQuotaView>,
    },
    Downloaded {
        bytes: Vec<u8>,
    },
    Failed {
        error: CoreError,
    },
}

fn image_progress_callback(
    sink: StreamSink<CoreImageTransferEvent, SseCodec>,
) -> session::ProgressCallback {
    Arc::new(move |transferred, total| {
        let _ = sink.add(CoreImageTransferEvent::Progress { transferred, total });
    })
}

/// 仅从本地磁盘缓存读取第三方图片字节，未命中或无效时返回 `None`，不发起任何网络请求。
pub async fn load_cached_image(url: String) -> Option<Vec<u8>> {
    session::load_cached_image(&url).await
}

/// 抓取第三方图片 URL。`ts.file.myts` 附件不经过这里。
pub async fn fetch_image(
    url: String,
    allow_untrusted_network: bool,
    bypass_negative_cache: bool,
) -> Result<Vec<u8>, CoreError> {
    let options = session::FetchImageOptions {
        allow_untrusted_network,
        bypass_negative_cache,
    };
    Ok(session::fetch_image_with_options(&url, options, None).await?)
}

/// 流式抓取第三方图片 URL 并推送字节进度。
pub fn fetch_image_stream(
    url: String,
    allow_untrusted_network: bool,
    bypass_negative_cache: bool,
    sink: StreamSink<CoreImageTransferEvent, SseCodec>,
) -> Result<(), CoreError> {
    let progress = image_progress_callback(sink.clone());
    let options = session::FetchImageOptions {
        allow_untrusted_network,
        bypass_negative_cache,
    };
    super::FLUTTER_RUST_BRIDGE_HANDLER
        .async_runtime()
        .spawn(async move {
            match session::fetch_image_with_options(&url, options, Some(progress)).await {
                Ok(bytes) => {
                    let _ = sink.add(CoreImageTransferEvent::Downloaded { bytes });
                }
                Err(err) => {
                    let _ = sink.add(CoreImageTransferEvent::Failed {
                        error: CoreError::from(err),
                    });
                }
            }
        });
    Ok(())
}

/// 聊天图片上传模式。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CoreImageUploadMode {
    TsServer,
    FlspeakCloud,
    CustomHttpPut,
}

impl From<session::ImageUploadMode> for CoreImageUploadMode {
    fn from(mode: session::ImageUploadMode) -> Self {
        match mode {
            session::ImageUploadMode::TsServer => Self::TsServer,
            session::ImageUploadMode::FlspeakCloud => Self::FlspeakCloud,
            session::ImageUploadMode::CustomHttpPut => Self::CustomHttpPut,
        }
    }
}

impl From<CoreImageUploadMode> for session::ImageUploadMode {
    fn from(mode: CoreImageUploadMode) -> Self {
        match mode {
            CoreImageUploadMode::TsServer => Self::TsServer,
            CoreImageUploadMode::FlspeakCloud => Self::FlspeakCloud,
            CoreImageUploadMode::CustomHttpPut => Self::CustomHttpPut,
        }
    }
}

/// 跨 FFI 传递的图片上传设置（非敏感配置与受保护凭据的统一视图）。
#[derive(Clone, PartialEq, Eq)]
pub struct CoreImageUploadSettings {
    pub mode: CoreImageUploadMode,
    pub mode_explicit: bool,
    pub http_put_upload_base: Option<String>,
    pub http_put_public_base: Option<String>,
    pub http_put_token: Option<String>,
    pub cloud_cdk: Option<String>,
}

impl std::fmt::Debug for CoreImageUploadSettings {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        let mark = |opt: &Option<String>| {
            if opt.as_deref().is_some_and(|v| !v.is_empty()) {
                "[redacted]"
            } else {
                "None"
            }
        };
        f.debug_struct("CoreImageUploadSettings")
            .field("mode", &self.mode)
            .field("mode_explicit", &self.mode_explicit)
            .field("http_put_upload_base", &self.http_put_upload_base)
            .field("http_put_public_base", &self.http_put_public_base)
            .field("http_put_token", &mark(&self.http_put_token))
            .field("cloud_cdk", &mark(&self.cloud_cdk))
            .finish()
    }
}

impl From<session::ResolvedImageUploadSettings> for CoreImageUploadSettings {
    fn from(settings: session::ResolvedImageUploadSettings) -> Self {
        Self {
            mode: settings.mode.into(),
            mode_explicit: settings.mode_explicit,
            http_put_upload_base: settings.http_put_upload_base,
            http_put_public_base: settings.http_put_public_base,
            http_put_token: settings.http_put_token,
            cloud_cdk: settings.cloud_cdk,
        }
    }
}

impl From<CoreImageUploadSettings> for session::ResolvedImageUploadSettings {
    fn from(settings: CoreImageUploadSettings) -> Self {
        Self {
            mode: settings.mode.into(),
            mode_explicit: settings.mode_explicit,
            http_put_upload_base: settings.http_put_upload_base,
            http_put_public_base: settings.http_put_public_base,
            http_put_token: settings.http_put_token,
            cloud_cdk: settings.cloud_cdk,
        }
    }
}

/// 从内存快照读取当前图片上传设置（零磁盘 IO、零钥匙串访问）。
#[frb(sync)]
pub fn get_image_upload_settings() -> Result<CoreImageUploadSettings, CoreError> {
    session::SettingsManager::get_image_upload_settings()
        .map(CoreImageUploadSettings::from)
        .map_err(|e| CoreError::Internal {
            message: format!("get_image_upload_settings failed: {e}"),
        })
}

/// 原子保存图片上传设置：凭据写入 `SecretStore`，非敏感字段写入 `preferences.json`。
pub async fn save_image_upload_settings(
    settings: CoreImageUploadSettings,
) -> Result<CoreImageUploadSettings, CoreError> {
    let resolved: session::ResolvedImageUploadSettings = settings.into();
    let saved = tokio::task::spawn_blocking(move || {
        session::SettingsManager::save_image_upload_settings(resolved)
    })
    .await
    .map_err(|e| CoreError::Internal {
        message: format!("save_image_upload_settings join failed: {e}"),
    })?
    .map_err(|e| match e {
        session::SecretStoreError::Locked(message) => CoreError::SecretsLocked { message },
        other => CoreError::Internal {
            message: format!("save_image_upload_settings failed: {other}"),
        },
    })?;
    Ok(saved.into())
}

pub fn validate_image_host(upload_base: String, public_base: String) -> Result<(), CoreError> {
    Ok(session::validate_image_host(&upload_base, &public_base)?)
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CloudImageQuotaView {
    pub status: String,
    pub expires_at: u64,
    pub period_resets_at: u64,
    pub monthly_quota_bytes: u64,
    pub used_bytes: u64,
    pub max_single_bytes: u64,
    pub daily_ip_used: u32,
    pub daily_ip_limit: u32,
    pub daily_ip_resets_at: u64,
}

impl From<session::CloudQuotaStatus> for CloudImageQuotaView {
    fn from(status: session::CloudQuotaStatus) -> Self {
        Self {
            status: status.status,
            expires_at: status.expires_at,
            period_resets_at: status.period_resets_at,
            monthly_quota_bytes: status.monthly_quota_bytes,
            used_bytes: status.used_bytes,
            max_single_bytes: status.max_single_bytes,
            daily_ip_used: status.daily_ip_used,
            daily_ip_limit: status.daily_ip_limit,
            daily_ip_resets_at: status.daily_ip_resets_at,
        }
    }
}

/// 单次云图床上传完成后服务端附带的最新滚动配额快照。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CloudUploadQuotaView {
    pub used_bytes: u64,
    pub monthly_quota_bytes: u64,
    pub period_resets_at: u64,
    pub daily_ip_used: u32,
    pub daily_ip_limit: u32,
    pub daily_ip_resets_at: u64,
}

impl From<session::CloudUploadQuotaSnapshot> for CloudUploadQuotaView {
    fn from(quota: session::CloudUploadQuotaSnapshot) -> Self {
        Self {
            used_bytes: quota.used_bytes,
            monthly_quota_bytes: quota.monthly_quota_bytes,
            period_resets_at: quota.period_resets_at,
            daily_ip_used: quota.daily_ip_used,
            daily_ip_limit: quota.daily_ip_limit,
            daily_ip_resets_at: quota.daily_ip_resets_at,
        }
    }
}

pub async fn upload_image(
    upload_base: String,
    public_base: String,
    token: Option<String>,
    bytes: Vec<u8>,
) -> Result<String, CoreError> {
    Ok(session::upload_image(&upload_base, &public_base, token.as_deref(), bytes).await?)
}

/// 流式上传图片至自定义 HTTP PUT 图床并推送字节进度。
pub fn upload_image_stream(
    upload_base: String,
    public_base: String,
    token: Option<String>,
    bytes: Vec<u8>,
    sink: StreamSink<CoreImageTransferEvent, SseCodec>,
) -> Result<(), CoreError> {
    let progress = image_progress_callback(sink.clone());
    super::FLUTTER_RUST_BRIDGE_HANDLER
        .async_runtime()
        .spawn(async move {
            match session::upload_image_with_progress(
                &upload_base,
                &public_base,
                token.as_deref(),
                bytes,
                Some(progress),
            )
            .await
            {
                Ok(url) => {
                    let _ = sink.add(CoreImageTransferEvent::Uploaded {
                        url,
                        cloud_quota: None,
                    });
                }
                Err(err) => {
                    let _ = sink.add(CoreImageTransferEvent::Failed {
                        error: CoreError::from(err),
                    });
                }
            }
        });
    Ok(())
}

/// 使用云图床兑换码预处理并上传聊天图片。
pub async fn upload_cloud_image(cdk: String, bytes: Vec<u8>) -> Result<String, CoreError> {
    Ok(session::upload_cloud_image(&cdk, bytes).await?)
}

/// 流式预处理并上传图片至云图床，推送字节进度。
pub fn upload_cloud_image_stream(
    cdk: String,
    bytes: Vec<u8>,
    sink: StreamSink<CoreImageTransferEvent, SseCodec>,
) -> Result<(), CoreError> {
    let progress = image_progress_callback(sink.clone());
    super::FLUTTER_RUST_BRIDGE_HANDLER
        .async_runtime()
        .spawn(async move {
            match session::upload_cloud_image_result_with_progress(&cdk, bytes, Some(progress))
                .await
            {
                Ok(result) => {
                    let _ = sink.add(CoreImageTransferEvent::Uploaded {
                        url: result.url,
                        cloud_quota: result.quota.map(CloudUploadQuotaView::from),
                    });
                }
                Err(err) => {
                    let _ = sink.add(CoreImageTransferEvent::Failed {
                        error: CoreError::from(err),
                    });
                }
            }
        });
    Ok(())
}

/// 查询云图床兑换码状态、有效期与滚动配额。
pub async fn check_cloud_image_quota(cdk: String) -> Result<CloudImageQuotaView, CoreError> {
    Ok(session::check_cloud_image_quota(&cdk).await?.into())
}

impl From<session::ImageError> for CoreError {
    fn from(err: session::ImageError) -> Self {
        match err {
            session::ImageError::InvalidUrl(_) => CoreError::InvalidAddress {
                message: err.to_string(),
            },
            session::ImageError::BlockedAddress(_) => CoreError::BlockedAddress {
                message: err.to_string(),
            },
            session::ImageError::TooLarge => CoreError::ImageTooLarge {
                max_bytes: session::MAX_IMAGE_BYTES as u64,
            },
            session::ImageError::UnsupportedContent(_) => CoreError::ImageUnsupportedFormat,
            session::ImageError::ConfirmationRequired => {
                CoreError::ExternalImageConfirmationRequired
            }
            _ => CoreError::Connection {
                message: err.to_string(),
            },
        }
    }
}

impl From<CorePowerMode> for CoreSessionPowerMode {
    fn from(mode: CorePowerMode) -> Self {
        match mode {
            CorePowerMode::Foreground => Self::Foreground,
            CorePowerMode::ShallowSleep => Self::ShallowSleep,
            CorePowerMode::DeepSleep => Self::DeepSleep,
        }
    }
}

impl From<CoreSessionPowerMode> for CorePowerMode {
    fn from(mode: CoreSessionPowerMode) -> Self {
        match mode {
            CoreSessionPowerMode::Foreground => Self::Foreground,
            CoreSessionPowerMode::ShallowSleep => Self::ShallowSleep,
            CoreSessionPowerMode::DeepSleep => Self::DeepSleep,
        }
    }
}

impl From<CoreNetworkTelemetry> for NetworkTelemetry {
    fn from(telemetry: CoreNetworkTelemetry) -> Self {
        Self {
            round_trip_ms: telemetry.round_trip_ms,
            jitter_ms: telemetry.jitter_ms,
            recent_failure_percent: telemetry.recent_failure_percent,
            probes_sent: telemetry.probes_sent,
            probes_failed: telemetry.probes_failed,
            connected_seconds: telemetry.connected_seconds,
            loss_in_percent: telemetry.loss_in_percent,
            loss_out_percent: telemetry.loss_out_percent,
            sampled_at: telemetry.sampled_at,
        }
    }
}

impl SessionHydrationView {
    fn from_snapshot(
        snapshot: SessionHydrationSnapshot,
        ui_context: Option<UiTransientContextView>,
    ) -> Self {
        Self {
            state: snapshot.state.into(),
            connection_epoch: snapshot.connection_epoch,
            active_server_id: snapshot.active_server_id,
            servers: snapshot
                .servers
                .into_iter()
                .map(ServerProfileView::from)
                .collect(),
            secrets_locked: snapshot.secrets_locked,
            identities: snapshot.identities.into(),
            connected_identity_id: snapshot.connected_identity_id,
            server_icons: snapshot
                .server_icons
                .into_iter()
                .map(ServerIconView::from)
                .collect(),
            channels: snapshot
                .channels
                .into_iter()
                .map(ChannelView::from)
                .collect(),
            clients: snapshot.clients.into_iter().map(ClientView::from).collect(),
            messages: snapshot
                .messages
                .into_iter()
                .map(CoreMessage::from)
                .collect(),
            has_more_history: snapshot.has_more_history,
            oldest_history_cursor: snapshot.oldest_history_cursor,
            latest_message_seq: snapshot.latest_message_seq,
            voice: snapshot.voice.into(),
            speaking: snapshot.speaking,
            self_speaking: snapshot.self_speaking,
            typing_peers: snapshot
                .typing_peers
                .into_iter()
                .map(TypingPeerView::from)
                .collect(),
            streams: snapshot.streams.into_iter().map(StreamView::from).collect(),
            watching_stream_id: snapshot.watching_stream_id,
            network: snapshot.network.map(NetworkTelemetry::from),
            identity_upgrade_target: snapshot.identity_upgrade_target,
            identity_upgrade_identity_id: snapshot.identity_upgrade_identity_id,
            power_mode: snapshot.power_mode.into(),
            active_transfer_count: snapshot.active_transfer_count,
            ui_context,
            member_audio: snapshot
                .member_audio
                .into_iter()
                .map(CoreMemberAudioOverride::from)
                .collect(),
            sound_cues: snapshot.sound_cues.into(),
        }
    }
}

impl From<CoreIdentityView> for IdentityView {
    fn from(view: CoreIdentityView) -> Self {
        Self {
            id: view.id,
            nickname: view.nickname,
            sha1_uid: view.sha1_uid,
            sha256_uid: view.sha256_uid,
            security_level: view.security_level,
            created_at: view.created_at,
            corrupted: view.corrupted,
        }
    }
}

impl From<CoreIdentityListView> for IdentityListView {
    fn from(list: CoreIdentityListView) -> Self {
        Self {
            active_identity_id: list.active_identity_id,
            identities: list
                .identities
                .into_iter()
                .map(IdentityView::from)
                .collect(),
            locked: list.locked,
        }
    }
}

impl From<CoreTs3IdentityImportPreview> for Ts3IdentityImportPreviewView {
    fn from(preview: CoreTs3IdentityImportPreview) -> Self {
        Self {
            sha1_uid: preview.sha1_uid,
            sha256_uid: preview.sha256_uid,
            security_level: preview.security_level,
            suggested_nickname: preview.suggested_nickname,
            duplicate_identity_id: preview.duplicate_identity_id,
        }
    }
}

impl From<ServerProfileCore> for ServerProfileView {
    fn from(profile: ServerProfileCore) -> Self {
        let has_server_password = profile.has_server_password();
        let has_default_channel_password = profile.has_default_channel_password();
        let has_privilege_key = profile.has_privilege_key();
        Self {
            id: profile.id,
            label: profile.label,
            host: profile.host,
            port: profile.port,
            explicit_port: profile.explicit_port,
            identity_id: profile.identity_id,
            default_channel: profile.default_channel,
            has_server_password,
            has_default_channel_password,
            has_privilege_key,
        }
    }
}

impl From<SecretUpdateView> for CoreSecretUpdate {
    fn from(update: SecretUpdateView) -> Self {
        match update {
            SecretUpdateView::Unchanged => CoreSecretUpdate::Unchanged,
            SecretUpdateView::Clear => CoreSecretUpdate::Clear,
            SecretUpdateView::Set { value } => CoreSecretUpdate::Set(value),
        }
    }
}

impl From<ServerProfileOptionsView> for CoreServerProfileOptions {
    fn from(options: ServerProfileOptionsView) -> Self {
        Self {
            default_channel: options.default_channel,
            identity_id: options.identity_id,
            server_password: options
                .server_password
                .map(CoreSecretUpdate::from)
                .unwrap_or(CoreSecretUpdate::Unchanged),
            default_channel_password: options
                .default_channel_password
                .map(CoreSecretUpdate::from)
                .unwrap_or(CoreSecretUpdate::Unchanged),
            privilege_key: options
                .privilege_key
                .map(CoreSecretUpdate::from)
                .unwrap_or(CoreSecretUpdate::Unchanged),
        }
    }
}

impl From<ConnectAuthOptionsView> for CoreConnectAuthOptions {
    fn from(options: ConnectAuthOptionsView) -> Self {
        Self {
            server_password: options.server_password,
            default_channel_password: options.default_channel_password,
            skip_default_channel: options.skip_default_channel,
            save_server_password: options.save_server_password,
            save_default_channel_password: options.save_default_channel_password,
        }
    }
}

impl From<CoreConnectPasswordKind> for ConnectPasswordKindView {
    fn from(kind: CoreConnectPasswordKind) -> Self {
        match kind {
            CoreConnectPasswordKind::Server => Self::Server,
            CoreConnectPasswordKind::DefaultChannel => Self::DefaultChannel,
        }
    }
}

impl From<CoreTypingPeerView> for TypingPeerView {
    fn from(peer: CoreTypingPeerView) -> Self {
        Self {
            client_id: peer.client_id,
            uid: peer.uid,
        }
    }
}

impl From<CoreServerIconView> for ServerIconView {
    fn from(view: CoreServerIconView) -> Self {
        Self {
            server_id: view.server_id,
            bytes: view.bytes,
        }
    }
}

impl From<CoreChannelView> for ChannelView {
    fn from(view: CoreChannelView) -> Self {
        Self {
            icon_id: view.icon_id,
            id: view.id,
            parent_id: view.parent_id,
            order: view.order,
            name: view.name,
            description: view.description,
            max_clients: view.max_clients,
            max_clients_limited: view.max_clients_limited,
            password_protected: view.password_protected,
        }
    }
}

impl From<CoreClientType> for ClientType {
    fn from(kind: CoreClientType) -> Self {
        match kind {
            CoreClientType::Standard => ClientType::Standard,
            CoreClientType::FlSpeak => ClientType::FlSpeak,
            CoreClientType::Bot => ClientType::Bot,
            CoreClientType::Custom => ClientType::Custom,
        }
    }
}

impl From<CoreBotCommandView> for BotCommandView {
    fn from(cmd: CoreBotCommandView) -> Self {
        Self {
            name: cmd.name,
            args: cmd.args,
            desc: cmd.desc,
        }
    }
}

impl From<CoreWebPanelView> for WebPanelView {
    fn from(panel: CoreWebPanelView) -> Self {
        Self {
            url: panel.url,
            title: panel.title,
        }
    }
}

impl From<CoreSessionKickKind> for CoreKickKind {
    fn from(kind: CoreSessionKickKind) -> Self {
        match kind {
            CoreSessionKickKind::Channel => Self::Channel,
            CoreSessionKickKind::Server => Self::Server,
            CoreSessionKickKind::Ban => Self::Ban,
            CoreSessionKickKind::FloodBan => Self::FloodBan,
        }
    }
}

impl From<CoreClientView> for ClientView {
    fn from(view: CoreClientView) -> Self {
        Self {
            id: view.id,
            nickname: view.nickname,
            uid: view.uid,
            channel_id: view.channel_id,
            talk_power: view.talk_power,
            input_muted: view.input_muted,
            output_muted: view.output_muted,
            output_only_muted: view.output_only_muted,
            has_input_hardware: view.has_input_hardware,
            has_output_hardware: view.has_output_hardware,
            away: view.away,
            away_message: view.away_message,
            is_priority_speaker: view.is_priority_speaker,
            is_recording: view.is_recording,
            icon_id: view.icon_id,
            channel_group_id: view.channel_group_id,
            channel_group_inherited_channel_id: view.channel_group_inherited_channel_id,
            server_groups: view.server_groups,
            country: view.country,
            is_streaming: view.is_streaming,
            is_server_query: view.is_server_query,
            client_type: view.client_type.into(),
            app_name: view.app_name,
            app_version: view.app_version,
            capabilities: view.capabilities,
            bot_commands: view
                .bot_commands
                .into_iter()
                .map(BotCommandView::from)
                .collect(),
            bot_commands_loaded: view.bot_commands_loaded,
            bot_command_prefix: view.bot_command_prefix,
            web_panel: view.web_panel.map(WebPanelView::from),
        }
    }
}

impl From<CoreTextMessage> for CoreMessage {
    fn from(message: CoreTextMessage) -> Self {
        Self {
            seq: message.seq,
            history_cursor: message.history_cursor,
            from: message.from,
            from_uid: message.from_uid,
            from_id: message.from_id,
            message: message.message,
            target_mode: message.target_mode,
            target_id: message.target_id,
            peer_uid: message.peer_uid,
            from_self: message.from_self,
            at: message.at,
        }
    }
}

impl From<SessionStateCore> for CoreSessionState {
    fn from(state: SessionStateCore) -> Self {
        match state {
            SessionStateCore::Disconnected => CoreSessionState::Disconnected,
            SessionStateCore::Connecting => CoreSessionState::Connecting,
            SessionStateCore::Connected {
                client_id,
                channel_id,
                screen_share_supported,
            } => CoreSessionState::Connected {
                client_id,
                channel_id,
                screen_share_supported,
            },
            SessionStateCore::Reconnecting { attempt, delay_ms } => {
                CoreSessionState::Reconnecting { attempt, delay_ms }
            }
        }
    }
}

impl From<SessionTransferDirection> for CoreTransferDirection {
    fn from(direction: SessionTransferDirection) -> Self {
        match direction {
            SessionTransferDirection::Upload => CoreTransferDirection::Upload,
            SessionTransferDirection::Download => CoreTransferDirection::Download,
        }
    }
}

impl From<CoreStreamView> for StreamView {
    fn from(view: CoreStreamView) -> Self {
        Self {
            id: view.id,
            client_id: view.client_id,
            name: view.name,
            has_audio: view.has_audio,
        }
    }
}

impl From<CoreStreamEndReason> for StreamEndReason {
    fn from(reason: CoreStreamEndReason) -> Self {
        match reason {
            CoreStreamEndReason::SourceStopped => StreamEndReason::SourceStopped,
            CoreStreamEndReason::SourceLeft => StreamEndReason::SourceLeft,
            CoreStreamEndReason::SourceMoved => StreamEndReason::SourceMoved,
            CoreStreamEndReason::SelfMoved => StreamEndReason::SelfMoved,
            CoreStreamEndReason::Disconnected => StreamEndReason::Disconnected,
            CoreStreamEndReason::Removed => StreamEndReason::Removed,
            CoreStreamEndReason::Rejected => StreamEndReason::Rejected,
            CoreStreamEndReason::Left => StreamEndReason::Left,
        }
    }
}

impl From<CorePublisherSignal> for PublisherSignal {
    fn from(signal: CorePublisherSignal) -> Self {
        match signal {
            CorePublisherSignal::Answer { sdp } => PublisherSignal::Answer { sdp },
            CorePublisherSignal::IceCandidate { sdp, mid, m_line } => {
                PublisherSignal::IceCandidate { sdp, mid, m_line }
            }
        }
    }
}

impl From<CoreMemberAudioOverrideModel> for CoreMemberAudioOverride {
    fn from(entry: CoreMemberAudioOverrideModel) -> Self {
        Self {
            uid: entry.uid,
            volume_offset_percent: entry.volume_offset_percent,
            muted: entry.muted,
        }
    }
}

impl From<CoreSoundCueEventTogglesModel> for CoreSoundCueEventToggles {
    fn from(events: CoreSoundCueEventTogglesModel) -> Self {
        Self {
            connection: events.connection,
            channel: events.channel,
            poke: events.poke,
            direct_message: events.direct_message,
            microphone: events.microphone,
            speaker: events.speaker,
            screen_share: events.screen_share,
        }
    }
}

impl From<CoreSoundCueEventToggles> for CoreSoundCueEventTogglesModel {
    fn from(events: CoreSoundCueEventToggles) -> Self {
        Self {
            connection: events.connection,
            channel: events.channel,
            poke: events.poke,
            direct_message: events.direct_message,
            microphone: events.microphone,
            speaker: events.speaker,
            screen_share: events.screen_share,
        }
    }
}

impl From<CoreSoundCuesSettingsModel> for CoreSoundCuesSettings {
    fn from(settings: CoreSoundCuesSettingsModel) -> Self {
        Self {
            enabled: settings.enabled,
            volume_percent: settings.volume_percent,
            events: settings.events.into(),
            custom_files: settings
                .custom_files
                .into_iter()
                .map(|(cue_id, filename)| CoreSoundCueCustomFile { cue_id, filename })
                .collect(),
        }
    }
}

impl From<CoreSoundCuesSettings> for CoreSoundCuesSettingsModel {
    fn from(settings: CoreSoundCuesSettings) -> Self {
        Self {
            enabled: settings.enabled,
            volume_percent: settings.volume_percent,
            events: settings.events.into(),
            custom_files: settings
                .custom_files
                .into_iter()
                .map(|entry| (entry.cue_id, entry.filename))
                .collect(),
        }
    }
}

impl From<session::VoiceStateView> for CoreVoiceState {
    fn from(state: session::VoiceStateView) -> Self {
        Self {
            muted: state.muted,
            deafened: state.deafened,
            away: state.away,
            ptt_mode: state.ptt_mode,
            ptt_active: state.ptt_active,
            input_ready: state.input_ready,
            output_ready: state.output_ready,
            message: state.message,
            testing_mic: state.testing_mic,
            mic_gain_db: state.mic_gain_db,
        }
    }
}

impl From<CoreAudioDeviceView> for AudioDeviceView {
    fn from(device: CoreAudioDeviceView) -> Self {
        Self {
            id: device.id,
            name: device.name,
            is_default: device.is_default,
        }
    }
}

impl From<session::AudioDevicesView> for AudioDevicesView {
    fn from(devices: session::AudioDevicesView) -> Self {
        Self {
            inputs: devices.inputs.into_iter().map(Into::into).collect(),
            outputs: devices.outputs.into_iter().map(Into::into).collect(),
            current_input_id: devices.current_input_id,
            current_output_id: devices.current_output_id,
        }
    }
}

impl From<SessionEvent> for CoreEvent {
    fn from(event: SessionEvent) -> Self {
        match event {
            SessionEvent::Network(telemetry) => CoreEvent::Network {
                telemetry: telemetry.into(),
            },
            SessionEvent::AccessChanged => CoreEvent::AccessChanged,
            SessionEvent::State {
                state,
                connected_identity_id,
                ..
            } => CoreEvent::State {
                state: state.into(),
                connected_identity_id,
            },
            SessionEvent::Servers(profiles) => CoreEvent::Servers {
                profiles: profiles.into_iter().map(ServerProfileView::from).collect(),
            },
            SessionEvent::Identities(list) => CoreEvent::Identities { list: list.into() },
            SessionEvent::SecretsStoreState { locked } => CoreEvent::SecretsStoreState { locked },
            SessionEvent::ConnectPasswordRequired { server_id, kind } => {
                CoreEvent::ConnectPasswordRequired {
                    server_id,
                    kind: kind.into(),
                }
            }
            SessionEvent::ServerIconUpdated { server_id, bytes } => {
                CoreEvent::ServerIconUpdated { server_id, bytes }
            }
            SessionEvent::AvatarUpdated { uid } => CoreEvent::AvatarUpdated { uid },
            SessionEvent::Snapshot { channels, clients } => CoreEvent::Snapshot {
                channels: channels.into_iter().map(ChannelView::from).collect(),
                clients: clients.into_iter().map(ClientView::from).collect(),
            },
            SessionEvent::Channels { channels } => CoreEvent::Channels {
                channels: channels.into_iter().map(ChannelView::from).collect(),
            },
            SessionEvent::ChannelDescriptionsInvalidated { channel_ids } => {
                CoreEvent::ChannelDescriptionsInvalidated { channel_ids }
            }
            SessionEvent::Typing { peers } => CoreEvent::Typing {
                peers: peers.into_iter().map(TypingPeerView::from).collect(),
            },
            SessionEvent::History {
                messages,
                has_more,
                oldest_cursor,
            } => CoreEvent::History {
                messages: messages.into_iter().map(CoreMessage::from).collect(),
                has_more,
                oldest_cursor,
            },
            SessionEvent::TextMessage(message) => CoreEvent::TextMessage {
                seq: message.seq,
                history_cursor: message.history_cursor,
                from: message.from,
                from_uid: message.from_uid,
                from_id: message.from_id,
                message: message.message,
                target_mode: message.target_mode,
                target_id: message.target_id,
                peer_uid: message.peer_uid,
                from_self: message.from_self,
                at: message.at,
            },
            SessionEvent::Poked { from, message } => CoreEvent::Poked { from, message },
            SessionEvent::ClientJoined(client) => CoreEvent::ClientJoined {
                client: client.into(),
            },
            SessionEvent::ClientLeft { id } => CoreEvent::ClientLeft { id },
            SessionEvent::ClientMoved(client) => CoreEvent::ClientMoved {
                client: client.into(),
            },
            SessionEvent::ClientUpdated(client) => CoreEvent::ClientUpdated {
                client: client.into(),
            },
            SessionEvent::Kicked {
                kind,
                invoker_name,
                reason,
                ban_duration_ms,
            } => CoreEvent::Kicked {
                kind: kind.into(),
                invoker_name,
                reason,
                ban_duration_ms,
            },
            SessionEvent::Voice(state) => CoreEvent::Voice {
                state: state.into(),
            },
            SessionEvent::MemberAudioChanged(overrides) => CoreEvent::MemberAudioChanged {
                overrides: overrides
                    .into_iter()
                    .map(CoreMemberAudioOverride::from)
                    .collect(),
            },
            SessionEvent::SoundCuesChanged(settings) => CoreEvent::SoundCuesChanged {
                settings: settings.into(),
            },
            SessionEvent::AudioDevicesReset { input, output } => {
                CoreEvent::AudioDevicesReset { input, output }
            }
            SessionEvent::AudioDevicesChanged => CoreEvent::AudioDevicesChanged,
            SessionEvent::Speaking { client_ids } => CoreEvent::Speaking { client_ids },
            SessionEvent::SelfSpeaking { speaking } => CoreEvent::SelfSpeaking { speaking },
            SessionEvent::Levels { mic, received } => CoreEvent::Levels {
                mic: mic as f64,
                received: received as f64,
            },
            SessionEvent::IdentityUpgrade {
                identity_id,
                from,
                to,
            } => CoreEvent::IdentityUpgrade {
                identity_id,
                from,
                to,
            },
            SessionEvent::IdentityUpgraded { identity_id, level } => {
                CoreEvent::IdentityUpgraded { identity_id, level }
            }
            SessionEvent::TransferStarted {
                id,
                direction,
                remote_path,
                total,
            } => CoreEvent::TransferStarted {
                id,
                direction: direction.into(),
                remote_path,
                total,
            },
            SessionEvent::TransferProgress {
                id,
                transferred,
                total,
            } => CoreEvent::TransferProgress {
                id,
                transferred,
                total,
            },
            SessionEvent::TransferFinished {
                id,
                error,
                cancelled,
            } => CoreEvent::TransferFinished {
                id,
                error,
                cancelled,
            },
            SessionEvent::Streams { streams, watching } => CoreEvent::Streams {
                streams: streams.into_iter().map(StreamView::from).collect(),
                watching,
            },
            SessionEvent::StreamOffer {
                stream_id,
                source_client_id,
                sdp,
            } => CoreEvent::StreamOffer {
                stream_id,
                source_client_id,
                sdp,
            },
            SessionEvent::StreamIceCandidate {
                stream_id,
                source_client_id,
                sdp,
                mid,
                m_line,
            } => CoreEvent::StreamIceCandidate {
                stream_id,
                source_client_id,
                sdp,
                mid,
                m_line,
            },
            SessionEvent::StreamEnded { stream_id, reason } => CoreEvent::StreamEnded {
                stream_id,
                reason: reason.into(),
            },
            SessionEvent::ScreenSharePublished { stream_id } => {
                CoreEvent::ScreenSharePublished { stream_id }
            }
            SessionEvent::ScreenShareStopped => CoreEvent::ScreenShareStopped,
            SessionEvent::StreamViewerJoinRequested {
                stream_id,
                viewer_clid,
            } => CoreEvent::StreamViewerJoinRequested {
                stream_id,
                viewer_clid,
            },
            SessionEvent::PublisherSignalReceived {
                stream_id,
                viewer_clid,
                signal,
            } => CoreEvent::PublisherSignalReceived {
                stream_id,
                viewer_clid,
                signal: signal.into(),
            },
            SessionEvent::StreamViewerLeft {
                stream_id,
                viewer_clid,
            } => CoreEvent::StreamViewerLeft {
                stream_id,
                viewer_clid,
            },
            SessionEvent::Log { level, message } => CoreEvent::Log { level, message },
            SessionEvent::Denied { message } => CoreEvent::Denied { message },
            SessionEvent::Failed { message } => CoreEvent::Failed { message },
        }
    }
}

fn map_avatar_error(err: SessionError) -> CoreError {
    match err {
        SessionError::NotConnected | SessionError::Closed => CoreError::AvatarUnavailable,
        other => other.into(),
    }
}

impl From<SessionError> for CoreError {
    fn from(err: SessionError) -> Self {
        match err {
            SessionError::Server(server::ServerError::Address(_))
            | SessionError::Address(_)
            | SessionError::Connect(ConnectError::Address(_)) => CoreError::InvalidAddress {
                message: err.to_string(),
            },
            SessionError::ServerPasswordRequired => CoreError::ServerPasswordRequired {
                message: err.to_string(),
            },
            SessionError::Timeout => CoreError::Timeout {
                message: err.to_string(),
            },
            SessionError::ConnectCancelled => CoreError::ConnectCancelled,
            SessionError::ConnectRejected => CoreError::ConnectRejected,
            SessionError::IdentityUpgradeStarted => CoreError::IdentityUpgradeStarted,
            SessionError::InvalidParameterSize => CoreError::InvalidParameterSize,
            SessionError::ChannelPasswordRequired => CoreError::ChannelPasswordRequired {
                message: err.to_string(),
            },
            SessionError::PrivilegeKeyInvalid => CoreError::PrivilegeKeyInvalid {
                message: err.to_string(),
            },
            SessionError::PrivilegeKeyPermissionDenied => CoreError::PrivilegeKeyPermissionDenied {
                message: err.to_string(),
            },
            SessionError::SecretsLocked(message) => CoreError::SecretsLocked { message },
            SessionError::IdentityStoreLocked(message) => {
                CoreError::IdentityStoreLocked { message }
            }
            SessionError::IdentityNotFound(_) => CoreError::IdentityNotFound,
            SessionError::IdentityCorrupted(_) => CoreError::IdentityCorrupted,
            SessionError::IdentityAlreadyExists { existing_id } => {
                CoreError::IdentityAlreadyExists { existing_id }
            }
            SessionError::IdentityInUse => CoreError::IdentityInUse,
            SessionError::IdentityIsLast => CoreError::IdentityIsLast,
            SessionError::IdentityUpgrading => CoreError::IdentityUpgrading,
            SessionError::IdentityImportTooLarge { max_bytes } => {
                CoreError::IdentityImportTooLarge { max_bytes }
            }
            SessionError::IdentityImportInvalid => CoreError::IdentityImportInvalid,
            SessionError::IdentityImportReadFailed => CoreError::IdentityImportReadFailed,
            SessionError::AvatarTooLarge { max_bytes } => CoreError::AvatarTooLarge { max_bytes },
            SessionError::AvatarPermissionDenied => CoreError::AvatarPermissionDenied,
            SessionError::AvatarUnsupportedFormat => CoreError::AvatarUnsupportedFormat,
            SessionError::AvatarUnavailable => CoreError::AvatarUnavailable,
            SessionError::ImageTooLarge { max_bytes } => CoreError::ImageTooLarge { max_bytes },
            SessionError::ImageUnsupportedFormat => CoreError::ImageUnsupportedFormat,
            SessionError::CloudCdkInvalid => CoreError::CloudCdkInvalid,
            SessionError::CloudCdkExpired => CoreError::CloudCdkExpired,
            SessionError::CloudCdkBlocked => CoreError::CloudCdkBlocked,
            SessionError::CloudQuotaExceeded { resets_at } => {
                CoreError::CloudQuotaExceeded { resets_at }
            }
            SessionError::CloudDailyIpLimit { resets_at } => {
                CoreError::CloudDailyIpLimit { resets_at }
            }
            SessionError::CloudContentBlocked => CoreError::CloudContentBlocked,
            SessionError::FileAlreadyExists => CoreError::FileAlreadyExists,
            SessionError::FileNotFound => CoreError::FileNotFound,
            SessionError::FilePermissionDenied => CoreError::FilePermissionDenied,
            SessionError::FileQuotaExceeded => CoreError::FileQuotaExceeded,
            SessionError::FileInvalidPath => CoreError::FileInvalidPath,
            SessionError::OperationUnsupported => CoreError::OperationUnsupported,
            SessionError::PermissionDenied { .. } => CoreError::PermissionDenied,
            SessionError::MemberUnavailable => CoreError::MemberUnavailable,
            SessionError::GroupUnavailable => CoreError::GroupUnavailable,
            SessionError::CannotKickSelf
            | SessionError::Protocol(_)
            | SessionError::NotInChannel => CoreError::OperationFailed,
            SessionError::ScreenShareUnsupported => CoreError::ScreenShareUnsupported,
            SessionError::TransferCancelled => CoreError::TransferCancelled,
            SessionError::SoundCueTooLarge { max_bytes } => CoreError::SoundCueTooLarge {
                max_bytes: max_bytes as u64,
            },
            SessionError::SoundCueTooLong { max_secs } => CoreError::SoundCueTooLong {
                max_secs: u32::try_from(max_secs).unwrap_or(u32::MAX),
            },
            SessionError::SoundCueUnsupportedFormat(_) => CoreError::SoundCueUnsupportedFormat,
            SessionError::Closed | SessionError::Spawn(_) | SessionError::Storage(_) => {
                CoreError::Internal {
                    message: err.to_string(),
                }
            }
            _ => CoreError::Connection {
                message: err.to_string(),
            },
        }
    }
}

impl From<ConnectError> for CoreError {
    fn from(err: ConnectError) -> Self {
        match err {
            ConnectError::Address(_) => CoreError::InvalidAddress {
                message: err.to_string(),
            },
            ConnectError::TransferHostMismatch { .. } | ConnectError::Protocol(_) => {
                CoreError::Connection {
                    message: err.to_string(),
                }
            }
        }
    }
}

/// 初始化全局设置单例（幂等，兼容 Flutter Hot Restart 与无头重建），并可选登记 OS 媒体缓存目录。
#[frb(sync)]
pub fn init_settings(store_path: String, cache_dir: Option<String>) -> Result<(), CoreError> {
    let store_path_buf = PathBuf::from(store_path);
    session::SettingsManager::ensure_initialized(store_path_buf.clone()).map_err(|e| {
        CoreError::Internal {
            message: format!("init_settings failed: {e}"),
        }
    })?;
    if let Some(dir) = cache_dir.filter(|d| !d.trim().is_empty()) {
        if let Some(data_dir) = store_path_buf
            .parent()
            .filter(|p| !p.as_os_str().is_empty())
        {
            session::configure_media_cache_dir(data_dir.to_path_buf(), PathBuf::from(dir.trim()));
        }
    }
    Ok(())
}

/// 初始化全局日志（幂等，兼容 Flutter Hot Restart）。
pub fn init_logging(log_dir: String) -> Result<(), CoreError> {
    session::logging::init(Path::new(&log_dir)).map_err(|e| CoreError::Internal {
        message: format!("init_logging failed: {e}"),
    })
}

/// 释放日志 worker，把队列写完；应用退出前调用。
pub fn shutdown_logging() -> Result<(), CoreError> {
    session::logging::shutdown();
    Ok(())
}

/// 运行期热更新后端日志筛选等级（debug / info / warning / error）。
pub fn set_log_level(level: String) -> Result<(), CoreError> {
    let parsed: session::logging::LogLevel = level.parse().map_err(|e| CoreError::Internal {
        message: format!("set_log_level failed: {e}"),
    })?;
    session::logging::set_level(parsed);
    Ok(())
}

/// 获取当前设置的完整 JSON 字符串。
#[frb(sync)]
pub fn get_settings_json() -> Result<String, CoreError> {
    session::SettingsManager::get_json().map_err(|e| CoreError::Internal {
        message: format!("get_settings_json failed: {e}"),
    })
}

/// 查询当前是否已有活跃的桌面持久化会话。
#[frb(sync)]
pub fn has_persistent_session() -> bool {
    crate::persistent::has_persistent_session()
}

/// 关闭并清理桌面持久化会话槽位。
pub async fn shutdown_persistent_session() -> Result<(), CoreError> {
    crate::persistent::shutdown_persistent_session_async().await;
    Ok(())
}

/// 局部更新 UI 设置（确保不覆盖 servers 与其他配置）。
#[frb(sync)]
pub fn update_ui_settings_json(json: String) -> Result<(), CoreError> {
    session::SettingsManager::update_ui_from_json(&json).map_err(|e| CoreError::Internal {
        message: format!("update_ui_settings_json failed: {e}"),
    })?;
    crate::persistent::notify_tray_changed_if_headless();
    Ok(())
}

/// 局部更新音频设置。
#[frb(sync)]
pub fn update_audio_settings_json(json: String) -> Result<(), CoreError> {
    session::SettingsManager::update_audio_from_json(&json).map_err(|e| CoreError::Internal {
        message: format!("update_audio_settings_json failed: {e}"),
    })
}

/// 异步原子保存前端 UI 与可选音频降噪偏好，避免在 Flutter UI 线程同步 fsync。
pub async fn save_preferences_json(
    ui_json: String,
    noise_suppression: Option<bool>,
) -> Result<String, CoreError> {
    let saved_json = tokio::task::spawn_blocking(move || {
        session::SettingsManager::update_preferences_from_json(&ui_json, noise_suppression)
    })
    .await
    .map_err(|e| CoreError::Internal {
        message: format!("save_preferences_json join failed: {e}"),
    })?
    .map_err(|e| CoreError::Internal {
        message: format!("save_preferences_json failed: {e}"),
    })?;
    crate::persistent::notify_tray_changed_if_headless();
    Ok(saved_json)
}

/// 同步 Android 当前活跃网络的 DNS 服务器 IP 列表（用于 SRV 与 A 记录解析）。
#[frb(sync)]
pub fn set_android_dns_servers(servers: Vec<String>) {
    proto::set_android_dns_servers(&servers);
}

/// 计算字符串按 TeamSpeak 命令行转义后的字节长度。
#[frb(sync)]
pub fn ts_escaped_len(text: String) -> u64 {
    session::ts_escaped_len(&text) as u64
}

/// 判断屏幕共享 SDP Offer 转义后是否可放入单条 TeamSpeak 命令（9150 字节预算）。
#[frb(sync)]
pub fn stream_offer_fits_command(sdp: String) -> bool {
    session::stream_offer_fits_command(&sdp)
}

/// 客户端头像大小安全上限（字节）。
#[frb(sync)]
pub fn max_avatar_bytes() -> u64 {
    session::MAX_AVATAR_BYTES as u64
}

/// 待导入的 TS3 `.ini` 身份文件大小上限（字节）。
#[frb(sync)]
pub fn max_ts3_identity_import_bytes() -> u64 {
    session::MAX_TS3_INI_BYTES as u64
}

/// 聊天图片大小安全上限（字节）。
#[frb(sync)]
pub fn max_chat_image_bytes() -> u64 {
    session::MAX_IMAGE_BYTES as u64
}

/// 云图床单张聊天图片上传上限（字节）。
#[frb(sync)]
pub fn max_cloud_chat_image_bytes() -> u64 {
    session::CLOUD_MAX_IMAGE_BYTES as u64
}

/// 每个会话在内存与本地历史中保留的最大聊天消息条数。
#[frb(sync)]
pub fn history_limit() -> u64 {
    session::HISTORY_LIMIT as u64
}

/// 屏幕共享发布端默认最大并发观众数。
#[frb(sync)]
pub fn default_max_stream_viewers() -> u32 {
    session::DEFAULT_MAX_STREAM_VIEWERS
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn client_joined_moved_and_updated_mappings_preserve_full_client_view() {
        let core_client = session::ClientView {
            id: 7,
            nickname: "Streamer".into(),
            uid: "uid-7".into(),
            channel_id: 5,
            talk_power: 75,
            is_streaming: true,
            is_server_query: true,
            input_muted: Some(true),
            output_muted: Some(false),
            output_only_muted: Some(true),
            has_input_hardware: Some(false),
            has_output_hardware: Some(true),
            away: Some(true),
            away_message: Some("BRB".into()),
            is_priority_speaker: Some(true),
            is_recording: Some(false),
            icon_id: Some(42),
            channel_group_id: Some(8),
            channel_group_inherited_channel_id: Some(3),
            server_groups: vec![6, 9],
            country: Some("US".into()),
            client_type: session::ClientType::Standard,
            app_name: Some("FlSpeak".into()),
            app_version: Some("1.0".into()),
            capabilities: vec!["ui:web_panel".into()],
            bot_commands: Vec::new(),
            bot_commands_loaded: false,
            bot_command_prefix: None,
            web_panel: Some(session::WebPanelView {
                url: "https://panel.example.com".into(),
                title: Some("Bot Panel".into()),
            }),
        };
        let joined = SessionEvent::ClientJoined(core_client.clone());
        assert!(matches!(
            CoreEvent::from(joined),
            CoreEvent::ClientJoined { client }
                if client.id == 7
                    && client.channel_id == 5
                    && client.talk_power == 75
                    && client.is_streaming
                    && client.is_server_query
                    && client.input_muted == Some(true)
                    && client.output_only_muted == Some(true)
                    && client.has_input_hardware == Some(false)
                    && client.has_output_hardware == Some(true)
                    && client.is_priority_speaker == Some(true)
                    && client.is_recording == Some(false)
                    && client.icon_id == Some(42)
                    && client.channel_group_id == Some(8)
                    && client.web_panel
                        == Some(WebPanelView {
                            url: "https://panel.example.com".into(),
                            title: Some("Bot Panel".into()),
                        })
                    && client.server_groups == vec![6, 9]
                    && client.country.as_deref() == Some("US")
                    && client.away_message.as_deref() == Some("BRB")
        ));

        let moved = SessionEvent::ClientMoved(core_client.clone());
        assert!(matches!(
            CoreEvent::from(moved),
            CoreEvent::ClientMoved { client }
                if client.id == 7
                    && client.channel_id == 5
                    && client.is_streaming
                    && client.away == Some(true)
        ));

        let updated = SessionEvent::ClientUpdated(core_client);
        assert!(matches!(
            CoreEvent::from(updated),
            CoreEvent::ClientUpdated { client }
                if client.id == 7
                    && client.talk_power == 75
                    && client.output_only_muted == Some(true)
                    && client.has_input_hardware == Some(false)
                    && client.server_groups == vec![6, 9]
        ));

        let kicked = SessionEvent::Kicked {
            kind: session::KickKind::Ban,
            invoker_name: "Admin".into(),
            reason: "spam".into(),
            ban_duration_ms: Some(60_000),
        };
        assert!(matches!(
            CoreEvent::from(kicked),
            CoreEvent::Kicked {
                kind: CoreKickKind::Ban,
                invoker_name,
                reason,
                ban_duration_ms: Some(60_000),
            } if invoker_name == "Admin" && reason == "spam"
        ));
        let flood_kicked = SessionEvent::Kicked {
            kind: session::KickKind::FloodBan,
            invoker_name: String::new(),
            reason: String::new(),
            ban_duration_ms: Some(300_000),
        };
        assert!(matches!(
            CoreEvent::from(flood_kicked),
            CoreEvent::Kicked {
                kind: CoreKickKind::FloodBan,
                ban_duration_ms: Some(300_000),
                ..
            }
        ));
    }

    #[test]
    fn text_message_and_audio_devices_preserve_new_fields() {
        let text = CoreTextMessage {
            seq: 7,
            history_cursor: 99,
            from: "Me".into(),
            from_uid: "self-uid".into(),
            from_id: 1,
            message: "hi".into(),
            target_mode: 2,
            target_id: 3,
            peer_uid: String::new(),
            from_self: true,
            at: 42,
        };
        let mapped = CoreMessage::from(text.clone());
        assert_eq!(mapped.seq, 7);
        assert_eq!(mapped.history_cursor, 99);
        assert!(mapped.from_self);
        assert!(matches!(
            CoreEvent::from(SessionEvent::TextMessage(text)),
            CoreEvent::TextMessage {
                seq: 7,
                history_cursor: 99,
                from_self: true,
                ..
            }
        ));

        let devices = AudioDevicesView::from(session::AudioDevicesView {
            inputs: Vec::new(),
            outputs: Vec::new(),
            current_input_id: Some("mic-1".into()),
            current_output_id: Some("spk-2".into()),
        });
        assert_eq!(devices.current_input_id.as_deref(), Some("mic-1"));
        assert_eq!(devices.current_output_id.as_deref(), Some("spk-2"));
    }

    #[test]
    fn avatar_updated_mapping_preserves_uid() {
        let updated = SessionEvent::AvatarUpdated {
            uid: "KqXRNkJgnzjGFbp0GTCPJN1ODJY=".into(),
        };
        assert!(matches!(
            CoreEvent::from(updated),
            CoreEvent::AvatarUpdated { uid } if uid == "KqXRNkJgnzjGFbp0GTCPJN1ODJY="
        ));
    }

    #[test]
    fn avatar_errors_map_to_dedicated_core_errors() {
        assert!(matches!(
            CoreError::from(SessionError::AvatarTooLarge {
                max_bytes: Some(200_000)
            }),
            CoreError::AvatarTooLarge {
                max_bytes: Some(200_000)
            }
        ));
        assert!(matches!(
            CoreError::from(SessionError::AvatarPermissionDenied),
            CoreError::AvatarPermissionDenied
        ));
        assert!(matches!(
            CoreError::from(SessionError::AvatarUnsupportedFormat),
            CoreError::AvatarUnsupportedFormat
        ));
        assert!(matches!(
            CoreError::from(SessionError::AvatarUnavailable),
            CoreError::AvatarUnavailable
        ));
        assert!(matches!(
            map_avatar_error(SessionError::NotConnected),
            CoreError::AvatarUnavailable
        ));
    }

    #[test]
    fn access_view_mapping_preserves_precomputed_capabilities() {
        let mapped = AccessView::from(session::AccessView {
            member_add_power: Some(50),
            member_remove_power: Some(0),
            kick_channel_power: Some(25),
            kick_server_power: Some(0),
            can_manage_members: false,
            can_kick_channel: true,
            can_kick_server: false,
            connection_epoch: Some(9),
        });
        assert!(!mapped.can_manage_members);
        assert!(mapped.can_kick_channel);
        assert!(!mapped.can_kick_server);
        assert_eq!(mapped.connection_epoch, Some(9));
    }

    #[test]
    fn image_errors_and_constants_map_to_dedicated_ffi_contracts() {
        assert!(matches!(
            CoreError::from(session::ImageError::TooLarge),
            CoreError::ImageTooLarge {
                max_bytes: 20_971_520
            }
        ));
        assert!(matches!(
            CoreError::from(session::ImageError::UnsupportedContent(
                "image/svg+xml".into()
            )),
            CoreError::ImageUnsupportedFormat
        ));
        assert!(matches!(
            CoreError::from(session::ImageError::ConfirmationRequired),
            CoreError::ExternalImageConfirmationRequired
        ));
        assert_eq!(max_avatar_bytes(), 1_048_576);
        assert_eq!(max_chat_image_bytes(), 20_971_520);
        assert_eq!(max_cloud_chat_image_bytes(), 5_242_880);
        assert!(matches!(
            CoreError::from(SessionError::CloudCdkInvalid),
            CoreError::CloudCdkInvalid
        ));
        assert!(matches!(
            CoreError::from(SessionError::CloudCdkExpired),
            CoreError::CloudCdkExpired
        ));
        assert!(matches!(
            CoreError::from(SessionError::CloudCdkBlocked),
            CoreError::CloudCdkBlocked
        ));
        assert!(matches!(
            CoreError::from(SessionError::CloudQuotaExceeded {
                resets_at: Some(1_900_000_000)
            }),
            CoreError::CloudQuotaExceeded {
                resets_at: Some(1_900_000_000)
            }
        ));
        assert!(matches!(
            CoreError::from(SessionError::CloudDailyIpLimit {
                resets_at: Some(1_899_999_999)
            }),
            CoreError::CloudDailyIpLimit {
                resets_at: Some(1_899_999_999)
            }
        ));
        assert!(matches!(
            CoreError::from(SessionError::CloudContentBlocked),
            CoreError::CloudContentBlocked
        ));
        let quota_view = CloudImageQuotaView::from(session::CloudQuotaStatus {
            status: "active".into(),
            expires_at: 2_000_000_000,
            period_resets_at: 1_900_000_000,
            monthly_quota_bytes: 2_147_483_648,
            used_bytes: 512,
            max_single_bytes: 5_242_880,
            daily_ip_used: 3,
            daily_ip_limit: 5,
            daily_ip_resets_at: 1_899_999_999,
        });
        assert_eq!(quota_view.status, "active");
        assert_eq!(quota_view.used_bytes, 512);
        assert_eq!(quota_view.max_single_bytes, 5_242_880);
        assert_eq!(quota_view.daily_ip_used, 3);
        assert_eq!(quota_view.daily_ip_limit, 5);
        assert_eq!(quota_view.daily_ip_resets_at, 1_899_999_999);
        let core_image_settings =
            CoreImageUploadSettings::from(session::ResolvedImageUploadSettings {
                mode: session::ImageUploadMode::FlspeakCloud,
                mode_explicit: true,
                http_put_upload_base: Some("https://upload.example.com/".into()),
                http_put_public_base: Some("https://images.example.com/".into()),
                http_put_token: Some("tok-secret".into()),
                cloud_cdk: Some("cdk-secret".into()),
            });
        let redacted = format!("{core_image_settings:?}");
        assert!(!redacted.contains("tok-secret"));
        assert!(!redacted.contains("cdk-secret"));
        assert!(redacted.contains("[redacted]"));
        let round_tripped: session::ResolvedImageUploadSettings =
            core_image_settings.clone().into();
        assert_eq!(
            CoreImageUploadSettings::from(round_tripped),
            core_image_settings
        );
        assert_eq!(history_limit(), 500);
        assert_eq!(default_max_stream_viewers(), 0);
        assert_eq!(ts_escaped_len("a b\x07".into()), 5);

        // 9150-byte command line budget minus 160 bytes of fixed command overhead leaves
        // 8990 escaped bytes for the SDP; CR/LF each expand from 1 to 2 bytes on the wire.
        let max_escaped_fixture = format!("{}\r\n", "a".repeat(8_986));
        assert_eq!(ts_escaped_len(max_escaped_fixture.clone()), 8_990);
        assert!(stream_offer_fits_command(max_escaped_fixture));
        let oversized_fixture = format!("{}\r\n", "a".repeat(8_987));
        assert_eq!(ts_escaped_len(oversized_fixture.clone()), 8_991);
        assert!(!stream_offer_fits_command(oversized_fixture));

        // Spaces expand from 1 to 2 escaped bytes: 4496 spaces exceed the 8990-byte budget.
        assert!(stream_offer_fits_command(" ".repeat(4_495)));
        assert!(!stream_offer_fits_command(" ".repeat(4_496)));
    }

    fn unique_test_dir(prefix: &str) -> PathBuf {
        static COUNTER: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);
        let seq = COUNTER.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
        std::env::temp_dir().join(format!("{prefix}-{}-{seq}", std::process::id()))
    }

    #[tokio::test]
    async fn persistent_session_attach_and_drop_cycles_keep_actor_alive_until_shutdown() {
        let _guard = crate::persistent::TEST_PERSISTENT_LOCK.lock().await;
        shutdown_persistent_session().await.unwrap();
        assert!(!has_persistent_session());

        let dir = unique_test_dir("flspeak-persistent-lifecycle");
        let _ = tokio::fs::remove_dir_all(&dir).await;
        tokio::fs::create_dir_all(&dir).await.unwrap();
        let store_path = dir.join("preferences.json");

        let session1 =
            CoreSession::attach_or_init(store_path.to_string_lossy().into_owned(), Some(false))
                .unwrap();
        assert!(has_persistent_session());
        let mut retained_events = session1.handle.subscribe();

        let created = session1
            .register_server("Home".into(), "ts.example.com:9987".into(), None)
            .await
            .unwrap();
        session1.detach_view();
        drop(session1);

        assert!(has_persistent_session());
        // 视图卸载后广播订阅仍保持存活，未收到 Closed。
        assert!(matches!(
            tokio::time::timeout(std::time::Duration::from_millis(50), retained_events.recv())
                .await,
            Err(_) | Ok(Ok(_))
        ));

        // 传入不同目录路径应显式报错，防止静默混用会话槽位。
        let mismatch = CoreSession::attach_or_init(
            dir.join("other/preferences.json")
                .to_string_lossy()
                .into_owned(),
            Some(false),
        );
        assert!(matches!(mismatch, Err(CoreError::Internal { .. })));

        // 再次附着同一路径仍复用同一个运行中的 actor。
        let session2 =
            CoreSession::attach_or_init(store_path.to_string_lossy().into_owned(), Some(false))
                .unwrap();
        let servers = session2.list_servers().await.unwrap();
        assert_eq!(servers.len(), 1);
        assert_eq!(servers[0].id, created.id);
        drop(session2);

        shutdown_persistent_session().await.unwrap();
        assert!(!has_persistent_session());

        tokio::time::timeout(std::time::Duration::from_secs(2), async {
            loop {
                match retained_events.recv().await {
                    Err(tokio::sync::broadcast::error::RecvError::Closed) => break,
                    Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) | Ok(_) => {}
                }
            }
        })
        .await
        .unwrap();

        let _ = tokio::fs::remove_dir_all(&dir).await;
    }

    #[tokio::test]
    async fn standalone_core_session_drop_triggers_shutdown_cleanly() {
        let _guard = crate::persistent::TEST_PERSISTENT_LOCK.lock().await;
        let dir = unique_test_dir("flspeak-standalone-drop");
        let _ = tokio::fs::remove_dir_all(&dir).await;
        tokio::fs::create_dir_all(&dir).await.unwrap();
        let session = CoreSession::new(
            dir.join("preferences.json").to_string_lossy().into_owned(),
            Some(false),
        )
        .unwrap();
        let mut events = session.handle.subscribe();
        session.list_servers().await.unwrap();
        drop(session);

        tokio::time::timeout(std::time::Duration::from_secs(2), async {
            loop {
                match events.recv().await {
                    Err(tokio::sync::broadcast::error::RecvError::Closed) => break,
                    Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) | Ok(_) => {}
                }
            }
        })
        .await
        .unwrap();

        let _ = tokio::fs::remove_dir_all(&dir).await;
    }

    #[tokio::test]
    async fn hydrate_returns_snapshot_and_consumes_ui_context_with_draft_cap() {
        let _guard = crate::persistent::TEST_PERSISTENT_LOCK.lock().await;
        shutdown_persistent_session().await.unwrap();

        let dir = unique_test_dir("flspeak-hydrate-context");
        let _ = tokio::fs::remove_dir_all(&dir).await;
        tokio::fs::create_dir_all(&dir).await.unwrap();
        let store_path = dir.join("preferences.json");

        let session =
            CoreSession::attach_or_init(store_path.to_string_lossy().into_owned(), Some(false))
                .unwrap();
        session
            .register_server("Guild".into(), "guild.example.com:9987".into(), None)
            .await
            .unwrap();
        session
            .set_power_mode(CorePowerMode::DeepSleep)
            .await
            .unwrap();

        let drafts: Vec<ChatDraftEntryView> = (0..40)
            .map(|idx| ChatDraftEntryView {
                server_id: Some("guild.example.com:9987".into()),
                channel_id: idx as u64 + 1,
                scope: 2,
                recipient_uid: None,
                recipient_id: None,
                text: format!("draft-{idx}"),
                selection_base: 0,
                selection_extent: 5,
            })
            .collect();

        session.save_ui_context(UiTransientContextView {
            selected_channel_server_id: Some("guild.example.com:9987".into()),
            selected_channel_id: Some(9),
            selected_member: None,
            main_tab: "chat".into(),
            chat_scope: 2,
            direct_recipient_uid: None,
            direct_recipient_id: None,
            unread_scopes: vec![3],
            unread_peers: vec!["peer-uid".into()],
            last_seen_message_seq: 4,
            text_drafts: drafts,
            network_panel_pinned: true,
        });

        let hydrated = session.hydrate().await.unwrap();
        assert_eq!(hydrated.servers.len(), 1);
        assert_eq!(hydrated.servers[0].label, "Guild");
        assert_eq!(hydrated.power_mode, CorePowerMode::DeepSleep);
        assert_eq!(hydrated.latest_message_seq, 0);
        let ctx = hydrated.ui_context.expect("ui_context should be returned");
        assert_eq!(ctx.selected_channel_id, Some(9));
        assert_eq!(ctx.main_tab, "chat");
        assert_eq!(ctx.unread_scopes, vec![3]);
        assert_eq!(ctx.unread_peers, vec!["peer-uid"]);
        assert!(ctx.network_panel_pinned);
        assert_eq!(ctx.text_drafts.len(), 32);
        assert_eq!(ctx.text_drafts[0].text, "draft-8");
        assert_eq!(ctx.text_drafts[31].text, "draft-39");

        // 第二次 hydrate 时瞬态上下文已被消费。
        let second = session.hydrate().await.unwrap();
        assert!(second.ui_context.is_none());

        shutdown_persistent_session().await.unwrap();
        let _ = tokio::fs::remove_dir_all(&dir).await;
    }

    #[test]
    fn server_profile_new_events_and_auth_errors_map_with_minimal_exposure() {
        let profile = ServerProfileCore {
            id: "s1".into(),
            label: "Home".into(),
            host: "ts.example.com".into(),
            port: 9987,
            explicit_port: false,
            server_password: Some("secret-server".into()),
            default_channel: Some("Lobby/Raid".into()),
            default_channel_password: None,
            privilege_key: Some("TOKEN-123".into()),
            ..ServerProfileCore::default()
        };
        let view = ServerProfileView::from(profile);
        assert!(!view.explicit_port);
        assert_eq!(view.default_channel.as_deref(), Some("Lobby/Raid"));
        assert!(view.has_server_password);
        assert!(!view.has_default_channel_password);
        assert!(view.has_privilege_key);

        assert!(matches!(
            CoreError::from(SessionError::ServerPasswordRequired),
            CoreError::ServerPasswordRequired { .. }
        ));
        assert!(matches!(
            CoreError::from(SessionError::PrivilegeKeyInvalid),
            CoreError::PrivilegeKeyInvalid { .. }
        ));
        assert!(matches!(
            CoreError::from(SessionError::PrivilegeKeyPermissionDenied),
            CoreError::PrivilegeKeyPermissionDenied { .. }
        ));
        assert!(matches!(
            CoreError::from(SessionError::SecretsLocked("locked".into())),
            CoreError::SecretsLocked { message } if message == "locked"
        ));
        assert!(matches!(
            CoreError::from(SessionError::Timeout),
            CoreError::Timeout { .. }
        ));
        assert!(matches!(
            CoreError::from(SessionError::ConnectCancelled),
            CoreError::ConnectCancelled
        ));
        assert!(matches!(
            CoreError::from(SessionError::ConnectRejected),
            CoreError::ConnectRejected
        ));
        assert!(matches!(
            CoreError::from(SessionError::IdentityUpgradeStarted),
            CoreError::IdentityUpgradeStarted
        ));
        assert!(matches!(
            CoreError::from(SessionError::InvalidParameterSize),
            CoreError::InvalidParameterSize
        ));
        assert!(matches!(
            CoreError::from(SessionError::ScreenShareUnsupported),
            CoreError::ScreenShareUnsupported
        ));
        assert!(matches!(
            CoreSessionState::from(SessionStateCore::Connected {
                client_id: 4,
                channel_id: 9,
                screen_share_supported: true,
            }),
            CoreSessionState::Connected {
                client_id: 4,
                channel_id: 9,
                screen_share_supported: true,
            }
        ));
        assert!(matches!(
            CoreSessionState::from(SessionStateCore::Connected {
                client_id: 4,
                channel_id: 9,
                screen_share_supported: false,
            }),
            CoreSessionState::Connected {
                client_id: 4,
                channel_id: 9,
                screen_share_supported: false,
            }
        ));

        assert!(matches!(
            CoreEvent::from(SessionEvent::SecretsStoreState { locked: true }),
            CoreEvent::SecretsStoreState { locked: true }
        ));
        assert!(matches!(
            CoreEvent::from(SessionEvent::ConnectPasswordRequired {
                server_id: "s1".into(),
                kind: CoreConnectPasswordKind::DefaultChannel,
            }),
            CoreEvent::ConnectPasswordRequired {
                server_id,
                kind: ConnectPasswordKindView::DefaultChannel,
            } if server_id == "s1"
        ));
        assert!(matches!(
            CoreEvent::from(SessionEvent::Channels {
                channels: Vec::new(),
            }),
            CoreEvent::Channels { channels } if channels.is_empty()
        ));
        assert!(matches!(
            CoreEvent::from(SessionEvent::ChannelDescriptionsInvalidated {
                channel_ids: vec![10, 11],
            }),
            CoreEvent::ChannelDescriptionsInvalidated { channel_ids } if channel_ids == vec![10, 11]
        ));
        assert!(matches!(
            CoreEvent::from(SessionEvent::Typing {
                peers: vec![CoreTypingPeerView {
                    client_id: 9,
                    uid: "u9".into(),
                }],
            }),
            CoreEvent::Typing { peers } if peers.len() == 1 && peers[0].client_id == 9
        ));
    }

    #[test]
    fn identity_dtos_events_errors_and_constants_map_cleanly() {
        assert_eq!(max_ts3_identity_import_bytes(), 65_536);

        let profile = ServerProfileCore {
            id: "s1".into(),
            label: "Work".into(),
            host: "work.example.com".into(),
            port: 9987,
            identity_id: Some("id-work".into()),
            ..ServerProfileCore::default()
        };
        let profile_view = ServerProfileView::from(profile);
        assert_eq!(profile_view.identity_id.as_deref(), Some("id-work"));

        let core_opts = CoreServerProfileOptions::from(ServerProfileOptionsView {
            default_channel: Some("Ops".into()),
            identity_id: Some("id-work".into()),
            server_password: None,
            default_channel_password: None,
            privilege_key: None,
        });
        assert_eq!(core_opts.identity_id.as_deref(), Some("id-work"));

        let list = CoreIdentityListView {
            active_identity_id: "default".into(),
            identities: vec![CoreIdentityView {
                id: "default".into(),
                nickname: "MainUser".into(),
                sha1_uid: "sha1==".into(),
                sha256_uid: "sha256==".into(),
                security_level: 16,
                created_at: 123_456,
                corrupted: false,
            }],
            locked: false,
        };
        assert!(matches!(
            CoreEvent::from(SessionEvent::Identities(list.clone())),
            CoreEvent::Identities { list: mapped }
                if mapped.active_identity_id == "default"
                    && mapped.identities.len() == 1
                    && mapped.identities[0].security_level == 16
                    && !mapped.locked
        ));
        assert!(matches!(
            CoreEvent::from(SessionEvent::State {
                state: SessionStateCore::Connecting,
                connection_epoch: 3,
                connected_identity_id: Some("id-work".into()),
            }),
            CoreEvent::State {
                state: CoreSessionState::Connecting,
                connected_identity_id: Some(id),
            } if id == "id-work"
        ));
        assert!(matches!(
            CoreEvent::from(SessionEvent::IdentityUpgrade {
                identity_id: "id-work".into(),
                from: 8,
                to: 13,
            }),
            CoreEvent::IdentityUpgrade {
                identity_id,
                from: 8,
                to: 13,
            } if identity_id == "id-work"
        ));
        assert!(matches!(
            CoreEvent::from(SessionEvent::IdentityUpgraded {
                identity_id: "id-work".into(),
                level: 13,
            }),
            CoreEvent::IdentityUpgraded {
                identity_id,
                level: 13,
            } if identity_id == "id-work"
        ));

        let preview = Ts3IdentityImportPreviewView::from(CoreTs3IdentityImportPreview {
            sha1_uid: "s1==".into(),
            sha256_uid: "s256==".into(),
            security_level: 22,
            suggested_nickname: Some("Veteran".into()),
            duplicate_identity_id: Some("default".into()),
        });
        assert_eq!(preview.security_level, 22);
        assert_eq!(preview.suggested_nickname.as_deref(), Some("Veteran"));
        assert_eq!(preview.duplicate_identity_id.as_deref(), Some("default"));

        assert!(matches!(
            CoreError::from(SessionError::IdentityStoreLocked("corrupt".into())),
            CoreError::IdentityStoreLocked { message } if message == "corrupt"
        ));
        assert!(matches!(
            CoreError::from(SessionError::IdentityNotFound("x".into())),
            CoreError::IdentityNotFound
        ));
        assert!(matches!(
            CoreError::from(SessionError::IdentityCorrupted("x".into())),
            CoreError::IdentityCorrupted
        ));
        assert!(matches!(
            CoreError::from(SessionError::IdentityAlreadyExists {
                existing_id: "default".into()
            }),
            CoreError::IdentityAlreadyExists { existing_id } if existing_id == "default"
        ));
        assert!(matches!(
            CoreError::from(SessionError::IdentityInUse),
            CoreError::IdentityInUse
        ));
        assert!(matches!(
            CoreError::from(SessionError::IdentityIsLast),
            CoreError::IdentityIsLast
        ));
        assert!(matches!(
            CoreError::from(SessionError::IdentityUpgrading),
            CoreError::IdentityUpgrading
        ));
        assert!(matches!(
            CoreError::from(SessionError::IdentityImportTooLarge { max_bytes: 65_536 }),
            CoreError::IdentityImportTooLarge { max_bytes: 65_536 }
        ));
        assert!(matches!(
            CoreError::from(SessionError::IdentityImportInvalid),
            CoreError::IdentityImportInvalid
        ));
        assert!(matches!(
            CoreError::from(SessionError::IdentityImportReadFailed),
            CoreError::IdentityImportReadFailed
        ));
    }

    #[test]
    fn permission_errors_and_connection_errors_map_to_distinct_core_errors() {
        assert!(matches!(
            CoreError::from(SessionError::PermissionDenied {
                permission: Some("i_client_kick_from_server_power".into()),
                permission_id: Some(132),
            }),
            CoreError::PermissionDenied
        ));
        assert!(matches!(
            CoreError::from(SessionError::MemberUnavailable),
            CoreError::MemberUnavailable
        ));
        assert!(matches!(
            CoreError::from(SessionError::CannotKickSelf),
            CoreError::OperationFailed
        ));
        assert!(matches!(
            CoreError::from(SessionError::GroupUnavailable),
            CoreError::GroupUnavailable
        ));
        assert!(matches!(
            CoreError::from(SessionError::Protocol("unexpected server rejection".into())),
            CoreError::OperationFailed
        ));
        // Actual connection errors must remain CoreError::Connection.
        assert!(matches!(
            CoreError::from(SessionError::NotConnected),
            CoreError::Connection { .. }
        ));
        assert!(matches!(
            CoreError::from(SessionError::Connect(ConnectError::Protocol(
                "handshake failed".into()
            ))),
            CoreError::Connection { .. }
        ));
    }
}
