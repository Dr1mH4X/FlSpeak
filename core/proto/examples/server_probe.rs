//! 可复用的 TeamSpeak 协议探测工具。
//!
//! 复用 `core/server` 与 `core/proto` 的真实地址解析与建连配置，在无音频、无本地档案落盘的
//! 条件下连接目标服务器，对比 `initserver` 被动缓存与 `serverinfo` / `servergetvariables`
//! 主动查询的返回字段，并可选输出目录快照与脱敏后的原始 wire 参数。
//!
//! 运行示例：
//! `just probe ts.example.com`
//! `just probe ts.example.com --json --raw`

use std::collections::{BTreeMap, HashMap};
use std::fmt;
use std::process::ExitCode;
use std::sync::Arc;
use std::time::{Duration, Instant};

use parking_lot::Mutex;
use serde::Serialize;
use server::{SecretUpdate, ServerProfile, ServerProfileOptions, ServerRegistry};
use tokio::task::LocalSet;
use tsclient_rs::open_protocol::{
    BotCommand, BotCommandList, ClientKind, OpenProtocolConfig, OpenProtocolHandle, PeerIdentity,
    WebPanelInfo, encode_panel_ack, sanitize_web_panel,
};
use tsclient_rs::{
    AttemptFailedInfo, ChannelInfo, ClientInfo, ClientTrace, Error as TsError, HandshakeDoneInfo,
    ResolveDoneInfo, ServerCapabilities, SessionStartInfo, ViewServer, WelcomeDoneInfo,
    generate_identity_sync, get_server_info, get_server_variables, noopLogger,
};

const DEFAULT_NICKNAME: &str = "flspeak-probe";
const DEFAULT_IDENTITY_LEVEL: i32 = 8;
const MAX_IDENTITY_LEVEL: i32 = 29;
const DEFAULT_CONNECT_TIMEOUT_SECS: u64 = 15;
const DEFAULT_VIEW_TIMEOUT_SECS: u64 = 5;
const DEFAULT_RPC_TIMEOUT_SECS: u64 = 5;
const NICKNAME_HTTP_TIMEOUT_SECS: u64 = 4;
const DISCONNECT_TIMEOUT: Duration = Duration::from_secs(5);

const ENV_SERVER_PASSWORD: &str = "FLSPEAK_PROBE_SERVER_PASSWORD";
const ENV_CHANNEL_PASSWORD: &str = "FLSPEAK_PROBE_CHANNEL_PASSWORD";
const ENV_PRIVILEGE_KEY: &str = "FLSPEAK_PROBE_PRIVILEGE_KEY";

const USAGE: &str = "\
Usage: server_probe <address> [options]

Probe a live TeamSpeak server using FlSpeak's proto/server stack without touching
audio devices or persisted profiles.

Arguments:
  <address>                     Server address (host, host:port, [ipv6]:port, or nickname)

Options:
  --nickname <name>             Client nickname (default: flspeak-probe)
  --identity-level <0..=29>     Ephemeral identity security level (default: 8)
  --timeout <secs>              Connect timeout in seconds (default: 15)
  --view-timeout <secs>         Initial channel view timeout in seconds (default: 5)
  --rpc-timeout <secs>          Per-RPC timeout in seconds (default: 5)
  --default-channel <channel>   Default channel name, path, or ID
  --channels                    Include channel list in output
  --clients                     Include client list in output
  --raw                         Include redacted raw wire key-value maps
  --no-rpc                      Skip active serverinfo / servergetvariables RPCs
  --announce-panel <url>        Attach OpenProtocol bot announcing ui:web_panel and stay online
  --announce-panel-title <text> Optional panel title for --announce-panel
  --hold <secs>                 Hold time in seconds when --announce-panel is set (default: until Ctrl+C)
  --json                        Emit structured JSON report to stdout
  -h, --help                    Show this help message

Environment variables (preferred over CLI flags for secrets):
  FLSPEAK_PROBE_SERVER_PASSWORD   Server password
  FLSPEAK_PROBE_CHANNEL_PASSWORD  Default channel password
  FLSPEAK_PROBE_PRIVILEGE_KEY     One-shot privilege key
";

#[derive(Clone, PartialEq, Eq)]
struct ProbeConfig {
    address: String,
    nickname: String,
    identity_level: i32,
    connect_timeout: Duration,
    view_timeout: Duration,
    rpc_timeout: Duration,
    default_channel: Option<String>,
    server_password: Option<String>,
    default_channel_password: Option<String>,
    privilege_key: Option<String>,
    include_channels: bool,
    include_clients: bool,
    include_raw: bool,
    skip_rpc: bool,
    json: bool,
    announce_panel: Option<WebPanelInfo>,
    hold_duration: Option<Duration>,
}

impl fmt::Debug for ProbeConfig {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        let redact = |opt: &Option<String>| {
            if opt.as_deref().is_some_and(|v| !v.is_empty()) {
                "[redacted]"
            } else {
                "None"
            }
        };
        f.debug_struct("ProbeConfig")
            .field("address", &self.address)
            .field("nickname", &self.nickname)
            .field("identity_level", &self.identity_level)
            .field("connect_timeout", &self.connect_timeout)
            .field("view_timeout", &self.view_timeout)
            .field("rpc_timeout", &self.rpc_timeout)
            .field("default_channel", &self.default_channel)
            .field("server_password", &redact(&self.server_password))
            .field(
                "default_channel_password",
                &redact(&self.default_channel_password),
            )
            .field("privilege_key", &redact(&self.privilege_key))
            .field("include_channels", &self.include_channels)
            .field("include_clients", &self.include_clients)
            .field("include_raw", &self.include_raw)
            .field("skip_rpc", &self.skip_rpc)
            .field("json", &self.json)
            .field("announce_panel", &self.announce_panel)
            .field("hold_duration", &self.hold_duration)
            .finish()
    }
}

#[derive(Debug, PartialEq, Eq)]
enum ParseOutcome {
    Help,
    Run(Box<ProbeConfig>),
}

#[derive(Debug, PartialEq, Eq)]
struct CliError(String);

impl fmt::Display for CliError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.0)
    }
}

fn parse_args<F>(args: &[String], env_lookup: F) -> Result<ParseOutcome, CliError>
where
    F: Fn(&str) -> Option<String>,
{
    let mut address: Option<String> = None;
    let mut nickname = DEFAULT_NICKNAME.to_string();
    let mut identity_level = DEFAULT_IDENTITY_LEVEL;
    let mut connect_timeout_secs = DEFAULT_CONNECT_TIMEOUT_SECS;
    let mut view_timeout_secs = DEFAULT_VIEW_TIMEOUT_SECS;
    let mut rpc_timeout_secs = DEFAULT_RPC_TIMEOUT_SECS;
    let mut default_channel: Option<String> = None;
    let mut include_channels = false;
    let mut include_clients = false;
    let mut include_raw = false;
    let mut skip_rpc = false;
    let mut json = false;
    let mut announce_panel_url: Option<String> = None;
    let mut announce_panel_title: Option<String> = None;
    let mut hold_secs: Option<u64> = None;

    let mut idx = 0;
    while idx < args.len() {
        let arg = args[idx].as_str();
        match arg {
            "-h" | "--help" => return Ok(ParseOutcome::Help),
            "--channels" => include_channels = true,
            "--clients" => include_clients = true,
            "--raw" => include_raw = true,
            "--no-rpc" => skip_rpc = true,
            "--json" => json = true,
            "--nickname" => {
                idx += 1;
                let value = next_flag_value(args, idx, "--nickname")?;
                if value.trim().is_empty() {
                    return Err(CliError("--nickname must not be empty".into()));
                }
                nickname = value;
            }
            "--identity-level" => {
                idx += 1;
                let raw = next_flag_value(args, idx, "--identity-level")?;
                let parsed = raw
                    .parse::<i32>()
                    .map_err(|_| CliError(format!("invalid --identity-level value: {raw}")))?;
                if !(0..=MAX_IDENTITY_LEVEL).contains(&parsed) {
                    return Err(CliError(format!(
                        "--identity-level must be within 0..={MAX_IDENTITY_LEVEL}, got {parsed}"
                    )));
                }
                identity_level = parsed;
            }
            "--timeout" => {
                idx += 1;
                connect_timeout_secs =
                    parse_positive_secs(&next_flag_value(args, idx, "--timeout")?, "--timeout")?;
            }
            "--view-timeout" => {
                idx += 1;
                view_timeout_secs = parse_positive_secs(
                    &next_flag_value(args, idx, "--view-timeout")?,
                    "--view-timeout",
                )?;
            }
            "--rpc-timeout" => {
                idx += 1;
                rpc_timeout_secs = parse_positive_secs(
                    &next_flag_value(args, idx, "--rpc-timeout")?,
                    "--rpc-timeout",
                )?;
            }
            "--default-channel" => {
                idx += 1;
                let value = next_flag_value(args, idx, "--default-channel")?;
                let trimmed = value.trim();
                default_channel = (!trimmed.is_empty()).then(|| trimmed.to_string());
            }
            "--announce-panel" => {
                idx += 1;
                let value = next_flag_value(args, idx, "--announce-panel")?;
                announce_panel_url = Some(value);
            }
            "--announce-panel-title" => {
                idx += 1;
                let value = next_flag_value(args, idx, "--announce-panel-title")?;
                announce_panel_title = Some(value);
            }
            "--hold" => {
                idx += 1;
                hold_secs = Some(parse_positive_secs(
                    &next_flag_value(args, idx, "--hold")?,
                    "--hold",
                )?);
            }
            other if other.starts_with('-') => {
                return Err(CliError(format!("unknown option: {other}")));
            }
            positional => {
                if address.is_some() {
                    return Err(CliError(format!(
                        "unexpected extra positional argument: {positional}"
                    )));
                }
                address = Some(positional.to_string());
            }
        }
        idx += 1;
    }

    let Some(address) = address else {
        return Err(CliError("missing required <address> argument".into()));
    };

    if announce_panel_title.is_some() && announce_panel_url.is_none() {
        return Err(CliError(
            "--announce-panel-title requires --announce-panel".into(),
        ));
    }

    let announce_panel = match announce_panel_url {
        Some(url) => {
            let mut candidate = WebPanelInfo::new(url);
            if let Some(title) = announce_panel_title {
                candidate = candidate.with_title(title);
            }
            let sanitized = sanitize_web_panel(&candidate)
                .filter(|panel| encode_panel_ack(panel, i32::MAX).is_some())
                .ok_or_else(|| CliError("invalid --announce-panel URL".into()))?;
            Some(sanitized)
        }
        None => None,
    };

    Ok(ParseOutcome::Run(Box::new(ProbeConfig {
        address,
        nickname,
        identity_level,
        connect_timeout: Duration::from_secs(connect_timeout_secs),
        view_timeout: Duration::from_secs(view_timeout_secs),
        rpc_timeout: Duration::from_secs(rpc_timeout_secs),
        default_channel,
        server_password: env_lookup(ENV_SERVER_PASSWORD).filter(|v| !v.is_empty()),
        default_channel_password: env_lookup(ENV_CHANNEL_PASSWORD).filter(|v| !v.is_empty()),
        privilege_key: env_lookup(ENV_PRIVILEGE_KEY).filter(|v| !v.trim().is_empty()),
        include_channels,
        include_clients,
        include_raw,
        skip_rpc,
        json,
        announce_panel,
        hold_duration: hold_secs.map(Duration::from_secs),
    })))
}

fn next_flag_value(args: &[String], idx: usize, flag: &str) -> Result<String, CliError> {
    args.get(idx)
        .cloned()
        .ok_or_else(|| CliError(format!("missing value for {flag}")))
}

fn parse_positive_secs(raw: &str, flag: &str) -> Result<u64, CliError> {
    let secs = raw
        .parse::<u64>()
        .map_err(|_| CliError(format!("invalid {flag} value: {raw}")))?;
    if secs == 0 {
        return Err(CliError(format!("{flag} must be at least 1 second")));
    }
    Ok(secs)
}

#[derive(Default)]
struct TraceCapture {
    resolve: Option<ResolveTraceReport>,
    handshake: Option<HandshakeTraceReport>,
    session_start_ms: Option<f64>,
    initserver_raw: Option<BTreeMap<String, String>>,
    welcome: Option<WelcomeTraceReport>,
    last_attempt_failed: Option<AttemptFailedReport>,
}

#[derive(Debug, Clone, Serialize)]
struct ResolveTraceReport {
    source: String,
    target: String,
    candidates: Vec<ResolvedCandidateReport>,
    duration_ms: f64,
    #[serde(skip_serializing_if = "Option::is_none")]
    error: Option<String>,
}

#[derive(Debug, Clone, Serialize)]
struct ResolvedCandidateReport {
    addr: String,
    source: Option<String>,
}

#[derive(Debug, Clone, Serialize)]
struct HandshakeTraceReport {
    puzzle_level: u32,
    puzzle_duration_ms: f64,
    resends: u64,
    duration_ms: f64,
}

#[derive(Debug, Clone, Serialize)]
struct WelcomeTraceReport {
    channel_id: u64,
    channels: usize,
    clients: usize,
    duration_ms: f64,
}

#[derive(Debug, Clone, Serialize)]
struct AttemptFailedReport {
    phase: String,
    target: String,
    waiting_for: String,
    error: String,
    duration_ms: f64,
}

#[derive(Debug, Clone, Serialize)]
struct ProbeReport {
    target: TargetReport,
    session: SessionReport,
    server_info: ServerInfoSourcesReport,
    directory: DirectoryReport,
}

#[derive(Debug, Clone, Serialize)]
struct TargetReport {
    input: String,
    normalized_id: String,
    host: String,
    port: u16,
    explicit_port: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    remote_host: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    resolve: Option<ResolveTraceReport>,
    #[serde(skip_serializing_if = "Option::is_none")]
    handshake: Option<HandshakeTraceReport>,
    #[serde(skip_serializing_if = "Option::is_none")]
    session_start_ms: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    welcome: Option<WelcomeTraceReport>,
}

#[derive(Debug, Clone, Serialize)]
struct SessionReport {
    client_id: i32,
    channel_id: u64,
    uid: String,
    nickname: String,
    identity_level: i32,
    view_status: String,
    capabilities: CapabilitiesReport,
}

#[derive(Debug, Clone, Serialize)]
struct CapabilitiesReport {
    family: String,
    version: String,
    major: i64,
    server_id: u64,
    server_uid: String,
    extensions: Vec<String>,
    supports_s3: bool,
    supports_stream_p2p: bool,
    host_message_mode: i32,
}

#[derive(Debug, Clone, Serialize)]
struct ServerInfoSourcesReport {
    /// 建连后立刻从 `Client::server_info()` 读取的被动缓存（仅来自 `initserver`，零额外 RPC）。
    initserver_cache: Option<ServerInfoReport>,
    /// 主动调用 `serverinfo` RPC 的结果。
    #[serde(skip_serializing_if = "Option::is_none")]
    serverinfo_rpc: Option<RpcOutcome<ServerInfoReport>>,
    /// 主动调用 `servergetvariables` RPC 的结果。
    #[serde(skip_serializing_if = "Option::is_none")]
    servergetvariables_rpc: Option<RpcOutcome<ServerInfoReport>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    initserver_raw: Option<BTreeMap<String, String>>,
}

#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
struct ServerInfoReport {
    name: String,
    phonetic_name: String,
    unique_identifier: String,
    version: String,
    platform: String,
    icon_id: Option<u32>,
    welcome_message: String,
    max_clients: Option<u32>,
    reserved_slots: Option<u32>,
    extensions: Vec<String>,
    banner_url: Option<String>,
    banner_image_url: Option<String>,
    host_message: String,
    host_message_mode: Option<i32>,
    raw_key_count: usize,
    #[serde(skip_serializing_if = "Option::is_none")]
    raw: Option<BTreeMap<String, String>>,
}

#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
#[serde(tag = "status", rename_all = "snake_case")]
enum RpcOutcome<T> {
    Ok {
        elapsed_ms: u64,
        data: T,
    },
    Error {
        elapsed_ms: u64,
        #[serde(skip_serializing_if = "Option::is_none")]
        code: Option<String>,
        message: String,
        #[serde(skip_serializing_if = "Option::is_none")]
        failed_permission_id: Option<u32>,
        #[serde(skip_serializing_if = "Option::is_none")]
        failed_permission: Option<String>,
    },
}

#[derive(Debug, Clone, Serialize)]
struct DirectoryReport {
    channel_count: usize,
    client_count: usize,
    server_group_count: usize,
    channel_group_count: usize,
    groups_loaded: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    channels: Option<Vec<ChannelSummary>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    clients: Option<Vec<ClientSummary>>,
}

#[derive(Debug, Clone, Serialize)]
struct ChannelSummary {
    id: u64,
    parent_id: u64,
    order: u64,
    name: String,
    icon_id: Option<u32>,
    password_protected: bool,
}

#[derive(Debug, Clone, Serialize)]
struct ClientSummary {
    id: i32,
    channel_id: u64,
    nickname: String,
    uid: Option<String>,
    talk_power: Option<i32>,
}

const SECRET_SERVER_PARAMS: &[&str] = &[
    "client_server_password",
    "client_default_channel_password",
    "client_default_token",
    "client_key_offset",
];

fn redacted_sorted_map(raw: &HashMap<String, String>) -> BTreeMap<String, String> {
    raw.iter()
        .filter(|(k, _)| !SECRET_SERVER_PARAMS.contains(&k.as_str()))
        .map(|(k, v)| (k.clone(), v.clone()))
        .collect()
}

fn summarize_view_server(info: &ViewServer, include_raw: bool) -> ServerInfoReport {
    let sanitized = redacted_sorted_map(&info.raw);
    let extensions = info
        .raw
        .get("virtualserver_capability_extensions")
        .map(|raw| {
            raw.split(',')
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .map(str::to_string)
                .collect()
        })
        .unwrap_or_default();
    ServerInfoReport {
        name: info.name.clone(),
        phonetic_name: info.phonetic_name.clone(),
        unique_identifier: info
            .raw
            .get("virtualserver_unique_identifier")
            .cloned()
            .unwrap_or_default(),
        version: info
            .raw
            .get("virtualserver_version")
            .cloned()
            .unwrap_or_default(),
        platform: info
            .raw
            .get("virtualserver_platform")
            .cloned()
            .unwrap_or_default(),
        icon_id: info.icon_id,
        welcome_message: info.welcome_message.clone(),
        max_clients: info.max_clients.and_then(|v| u32::try_from(v).ok()),
        reserved_slots: info.reserved_slots.and_then(|v| u32::try_from(v).ok()),
        extensions,
        banner_url: info.banner_url.clone(),
        banner_image_url: info.banner_image_url.clone(),
        host_message: info.host_message.clone(),
        host_message_mode: info.host_message_mode.and_then(|v| i32::try_from(v).ok()),
        raw_key_count: sanitized.len(),
        raw: include_raw.then_some(sanitized),
    }
}

fn summarize_server_raw(raw: &HashMap<String, String>, include_raw: bool) -> ServerInfoReport {
    let sanitized = redacted_sorted_map(raw);
    let non_empty = |key: &str| {
        raw.get(key)
            .map(|v| v.trim())
            .filter(|v| !v.is_empty())
            .map(str::to_string)
    };
    let icon_id = raw.get("virtualserver_icon_id").and_then(|v| {
        let parsed = v.parse::<i64>().ok()?;
        let id = if parsed < 0 {
            u32::try_from(parsed + (1i64 << 32)).ok()?
        } else {
            u32::try_from(parsed).ok()?
        };
        (id != 0).then_some(id)
    });
    let extensions = raw
        .get("virtualserver_capability_extensions")
        .map(|s| {
            s.split(',')
                .map(str::trim)
                .filter(|v| !v.is_empty())
                .map(str::to_string)
                .collect()
        })
        .unwrap_or_default();
    ServerInfoReport {
        name: raw.get("virtualserver_name").cloned().unwrap_or_default(),
        phonetic_name: raw
            .get("virtualserver_name_phonetic")
            .cloned()
            .unwrap_or_default(),
        unique_identifier: raw
            .get("virtualserver_unique_identifier")
            .cloned()
            .unwrap_or_default(),
        version: raw
            .get("virtualserver_version")
            .cloned()
            .unwrap_or_default(),
        platform: raw
            .get("virtualserver_platform")
            .cloned()
            .unwrap_or_default(),
        icon_id,
        welcome_message: raw
            .get("virtualserver_welcomemessage")
            .cloned()
            .unwrap_or_default(),
        max_clients: raw
            .get("virtualserver_maxclients")
            .and_then(|v| v.parse::<u32>().ok()),
        reserved_slots: raw
            .get("virtualserver_reserved_slots")
            .and_then(|v| v.parse::<u32>().ok()),
        extensions,
        banner_url: non_empty("virtualserver_hostbanner_url"),
        banner_image_url: non_empty("virtualserver_hostbanner_gfx_url"),
        host_message: raw
            .get("virtualserver_hostmessage")
            .cloned()
            .unwrap_or_default(),
        host_message_mode: raw
            .get("virtualserver_hostmessage_mode")
            .and_then(|v| v.parse::<i32>().ok()),
        raw_key_count: sanitized.len(),
        raw: include_raw.then_some(sanitized),
    }
}

fn summarize_capabilities(caps: &ServerCapabilities) -> CapabilitiesReport {
    CapabilitiesReport {
        family: format!("{:?}", caps.family),
        version: caps.version.clone(),
        major: caps.major,
        server_id: caps.server_id,
        server_uid: caps.server_uid.clone(),
        extensions: caps.extensions.clone(),
        supports_s3: caps.supports_s3(),
        supports_stream_p2p: caps.supports_stream_p2p(),
        host_message_mode: caps.host_message_mode,
    }
}

fn summarize_rpc_error(err: &TsError, elapsed_ms: u64) -> RpcOutcome<ServerInfoReport> {
    match err {
        TsError::ServerError {
            code,
            failed_permission_id,
            failed_permission,
            ..
        } => RpcOutcome::Error {
            elapsed_ms,
            code: Some(code.to_string()),
            message: err.to_string(),
            failed_permission_id: *failed_permission_id,
            failed_permission: failed_permission.clone(),
        },
        other => RpcOutcome::Error {
            elapsed_ms,
            code: None,
            message: other.to_string(),
            failed_permission_id: None,
            failed_permission: None,
        },
    }
}

fn summarize_channel(channel: ChannelInfo) -> ChannelSummary {
    ChannelSummary {
        id: channel.id,
        parent_id: channel.parent_id,
        order: channel.order,
        name: channel.name,
        icon_id: channel.icon_id,
        password_protected: channel.has_password,
    }
}

fn summarize_client(client: ClientInfo) -> ClientSummary {
    ClientSummary {
        id: client.id,
        channel_id: client.channel_id,
        nickname: client.nickname,
        uid: client.uid,
        talk_power: client.talk_power,
    }
}

fn build_profile(config: &ProbeConfig) -> Result<ServerProfile, String> {
    let mut registry = ServerRegistry::new();
    let options = ServerProfileOptions {
        default_channel: config.default_channel.clone(),
        identity_id: None,
        server_password: config
            .server_password
            .clone()
            .map_or(SecretUpdate::Unchanged, SecretUpdate::Set),
        default_channel_password: config
            .default_channel_password
            .clone()
            .map_or(SecretUpdate::Unchanged, SecretUpdate::Set),
        privilege_key: config
            .privilege_key
            .clone()
            .map_or(SecretUpdate::Unchanged, SecretUpdate::Set),
    };
    registry
        .register_with_options("probe", &config.address, options)
        .map_err(|err| format!("invalid server address '{}': {err}", config.address))
}

fn build_trace(capture: Arc<Mutex<TraceCapture>>) -> ClientTrace {
    let on_resolve = Arc::clone(&capture);
    let on_handshake = Arc::clone(&capture);
    let on_session = Arc::clone(&capture);
    let on_welcome = Arc::clone(&capture);
    let on_failed = capture;

    ClientTrace {
        resolve_done: Some(Arc::new(move |info: &ResolveDoneInfo| {
            on_resolve.lock().resolve = Some(ResolveTraceReport {
                source: info.source.clone(),
                target: info.target.clone(),
                candidates: info
                    .candidates
                    .iter()
                    .map(|candidate| ResolvedCandidateReport {
                        addr: candidate.addr.clone(),
                        source: candidate.source.clone(),
                    })
                    .collect(),
                duration_ms: info.duration_ms,
                error: info.error.as_ref().map(ToString::to_string),
            });
        })),
        handshake_done: Some(Arc::new(move |info: &HandshakeDoneInfo| {
            on_handshake.lock().handshake = Some(HandshakeTraceReport {
                puzzle_level: info.puzzle_level,
                puzzle_duration_ms: info.puzzle_duration_ms,
                resends: info.resends,
                duration_ms: info.duration_ms,
            });
        })),
        session_start: Some(Arc::new(move |info: &SessionStartInfo| {
            let mut guard = on_session.lock();
            guard.session_start_ms = Some(info.duration_ms);
            guard.initserver_raw = Some(redacted_sorted_map(&info.init_server));
        })),
        welcome_done: Some(Arc::new(move |info: &WelcomeDoneInfo| {
            on_welcome.lock().welcome = Some(WelcomeTraceReport {
                channel_id: info.channel_id,
                channels: info.channels,
                clients: info.clients,
                duration_ms: info.duration_ms,
            });
        })),
        attempt_failed: Some(Arc::new(move |info: &AttemptFailedInfo| {
            on_failed.lock().last_attempt_failed = Some(AttemptFailedReport {
                phase: info.phase.to_string(),
                target: info.target.clone(),
                waiting_for: info.waiting_for.clone(),
                error: info.error.to_string(),
                duration_ms: info.duration_ms,
            });
        })),
        ..ClientTrace::default()
    }
}

async fn run_probe(config: &ProbeConfig) -> Result<ProbeReport, String> {
    let profile = build_profile(config)?;
    let identity = generate_identity_sync(
        u32::try_from(config.identity_level)
            .map_err(|_| format!("invalid identity level {}", config.identity_level))?,
    )
    .map_err(|err| format!("failed to generate ephemeral identity: {err}"))?;

    let http_client = reqwest::Client::builder()
        .connect_timeout(Duration::from_secs(NICKNAME_HTTP_TIMEOUT_SECS))
        .timeout(Duration::from_secs(NICKNAME_HTTP_TIMEOUT_SECS))
        .build()
        .ok();
    let capture = Arc::new(Mutex::new(TraceCapture::default()));
    let mut client = proto::client_with_trace(
        identity,
        &profile,
        &config.nickname,
        Arc::new(noopLogger),
        http_client,
        Some(build_trace(Arc::clone(&capture))),
    )
    .map_err(|err| format!("failed to prepare client: {err}"))?;

    let _open_protocol = config.announce_panel.as_ref().map(|panel| {
        let op_config = OpenProtocolConfig::new(PeerIdentity::new(
            ClientKind::Bot,
            "FlSpeakProbe",
            env!("CARGO_PKG_VERSION"),
        ))
        .with_server_announce_on_join(true)
        .with_commands(
            BotCommandList::new(vec![
                BotCommand::new("skip", "Skip current track"),
                BotCommand::new("play", "Play requested track").with_args("<query>"),
            ])
            .with_prefix("!"),
        )
        .with_web_panel(panel.clone());
        OpenProtocolHandle::attach(&client, op_config)
    });

    let connect_result = tokio::time::timeout(config.connect_timeout, client.connect()).await;
    match connect_result {
        Ok(Ok(())) => {}
        Ok(Err(err)) => {
            let _ = tokio::time::timeout(DISCONNECT_TIMEOUT, client.disconnect()).await;
            let detail = capture
                .lock()
                .last_attempt_failed
                .as_ref()
                .map(|failed| {
                    format!(
                        " (phase={}, target={}, waiting_for={})",
                        failed.phase, failed.target, failed.waiting_for
                    )
                })
                .unwrap_or_default();
            return Err(format!("connect failed: {err}{detail}"));
        }
        Err(_) => {
            let _ = tokio::time::timeout(DISCONNECT_TIMEOUT, client.disconnect()).await;
            return Err(format!(
                "connect timed out after {}s",
                config.connect_timeout.as_secs()
            ));
        }
    }

    let view = client.view();
    match tokio::time::timeout(config.view_timeout, view.when_ready(None)).await {
        Ok(Ok(())) => {}
        Ok(Err(err)) => eprintln!("warning: view.when_ready failed: {err}"),
        Err(_) => eprintln!(
            "warning: view.when_ready timed out after {}s",
            config.view_timeout.as_secs()
        ),
    }

    // 在主动发出任何 RPC 前先读取 `initserver` 产生的本地缓存快照，验证零额外请求能否拿到字段。
    let server_snapshot = view.server();
    let initserver_cache = (!server_snapshot.raw.is_empty())
        .then(|| summarize_view_server(&server_snapshot, config.include_raw));

    let (serverinfo_rpc, servergetvariables_rpc) = if config.skip_rpc {
        (None, None)
    } else {
        let serverinfo = probe_rpc(
            config.rpc_timeout,
            get_server_info(&client, None),
            config.include_raw,
        )
        .await;
        let servervars = probe_rpc(
            config.rpc_timeout,
            get_server_variables(&client, None),
            config.include_raw,
        )
        .await;
        (Some(serverinfo), Some(servervars))
    };

    let channels = view.channels();
    let clients = view.clients();
    let server_groups = view.server_groups();
    let channel_groups = view.channel_groups();
    let groups_loaded = view.groups_loaded();
    let capabilities = summarize_capabilities(&client.server_capabilities());
    let nickname = view
        .self_client()
        .map(|me| me.nickname)
        .unwrap_or_else(|| config.nickname.clone());
    let session = SessionReport {
        client_id: client.client_id(),
        channel_id: client.channel_id(),
        uid: client.uid(),
        nickname,
        identity_level: config.identity_level,
        view_status: format!("{:?}", view.status()),
        capabilities,
    };
    let remote_host = client.remote_host();

    if let Some(ref panel) = config.announce_panel {
        match config.hold_duration {
            Some(duration) => {
                eprintln!(
                    "open-protocol bot announcing web panel ({}) for {}s...",
                    panel.url,
                    duration.as_secs()
                );
                tokio::time::sleep(duration).await;
            }
            None => {
                eprintln!(
                    "open-protocol bot announcing web panel ({}); press Ctrl+C to stop...",
                    panel.url
                );
                std::future::pending::<()>().await;
            }
        }
    }

    match tokio::time::timeout(DISCONNECT_TIMEOUT, client.disconnect()).await {
        Ok(Ok(())) => {}
        Ok(Err(err)) => eprintln!("warning: disconnect returned error: {err}"),
        Err(_) => eprintln!(
            "warning: disconnect timed out after {}s",
            DISCONNECT_TIMEOUT.as_secs()
        ),
    }

    let explicit_port = profile.has_explicit_port();
    let trace = capture.lock();
    let target_report = TargetReport {
        input: config.address.clone(),
        normalized_id: profile.id,
        host: profile.host,
        port: profile.port,
        explicit_port,
        remote_host,
        resolve: trace.resolve.clone(),
        handshake: trace.handshake.clone(),
        session_start_ms: trace.session_start_ms,
        welcome: trace.welcome.clone(),
    };
    let server_info = ServerInfoSourcesReport {
        initserver_cache,
        serverinfo_rpc,
        servergetvariables_rpc,
        initserver_raw: config
            .include_raw
            .then(|| trace.initserver_raw.clone())
            .flatten(),
    };
    let directory = DirectoryReport {
        channel_count: channels.len(),
        client_count: clients.len(),
        server_group_count: server_groups.len(),
        channel_group_count: channel_groups.len(),
        groups_loaded,
        channels: config
            .include_channels
            .then(|| channels.into_iter().map(summarize_channel).collect()),
        clients: config
            .include_clients
            .then(|| clients.into_iter().map(summarize_client).collect()),
    };

    Ok(ProbeReport {
        target: target_report,
        session,
        server_info,
        directory,
    })
}

async fn probe_rpc<F>(timeout: Duration, fut: F, include_raw: bool) -> RpcOutcome<ServerInfoReport>
where
    F: std::future::Future<Output = Result<HashMap<String, String>, TsError>>,
{
    let started = Instant::now();
    match tokio::time::timeout(timeout, fut).await {
        Ok(Ok(raw)) => RpcOutcome::Ok {
            elapsed_ms: started.elapsed().as_millis() as u64,
            data: summarize_server_raw(&raw, include_raw),
        },
        Ok(Err(err)) => summarize_rpc_error(&err, started.elapsed().as_millis() as u64),
        Err(_) => RpcOutcome::Error {
            elapsed_ms: started.elapsed().as_millis() as u64,
            code: None,
            message: format!("rpc timed out after {}s", timeout.as_secs()),
            failed_permission_id: None,
            failed_permission: None,
        },
    }
}

fn format_text_report(report: &ProbeReport) -> String {
    let mut out = String::new();
    let _ = fmt::Write::write_fmt(
        &mut out,
        format_args!(
            "=== Target ===\n\
             input:         {}\n\
             normalized:    {} (explicit_port={})\n\
             remote_host:   {}\n",
            report.target.input,
            report.target.normalized_id,
            report.target.explicit_port,
            report.target.remote_host.as_deref().unwrap_or("<none>"),
        ),
    );
    if let Some(ref resolve) = report.target.resolve {
        let _ = fmt::Write::write_fmt(
            &mut out,
            format_args!(
                "resolved:      {} via {} ({:.1}ms)\n",
                resolve.target, resolve.source, resolve.duration_ms
            ),
        );
    }
    if let Some(ref handshake) = report.target.handshake {
        let _ = fmt::Write::write_fmt(
            &mut out,
            format_args!(
                "handshake:     puzzle_level={} ({:.1}ms, resends={}, total={:.1}ms)\n",
                handshake.puzzle_level,
                handshake.puzzle_duration_ms,
                handshake.resends,
                handshake.duration_ms
            ),
        );
    }
    if let Some(ms) = report.target.session_start_ms {
        let _ = fmt::Write::write_fmt(&mut out, format_args!("initserver:    {ms:.1}ms\n"));
    }
    if let Some(ref welcome) = report.target.welcome {
        let _ = fmt::Write::write_fmt(
            &mut out,
            format_args!(
                "welcome_view:  channel_id={} channels={} clients={} ({:.1}ms)\n",
                welcome.channel_id, welcome.channels, welcome.clients, welcome.duration_ms
            ),
        );
    }

    let caps = &report.session.capabilities;
    let _ = fmt::Write::write_fmt(
        &mut out,
        format_args!(
            "\n=== Session & Capabilities ===\n\
             client_id:     {} (channel_id={}, nickname={})\n\
             identity:      level={} uid={}\n\
             view_status:   {}\n\
             server_family: {} (version={}, server_id={})\n\
             extensions:    {} (s3={}, stream_p2p={})\n",
            report.session.client_id,
            report.session.channel_id,
            report.session.nickname,
            report.session.identity_level,
            report.session.uid,
            report.session.view_status,
            caps.family,
            caps.version,
            caps.server_id,
            if caps.extensions.is_empty() {
                "<none>".to_string()
            } else {
                caps.extensions.join(", ")
            },
            caps.supports_s3,
            caps.supports_stream_p2p,
        ),
    );

    out.push_str("\n=== Server Info (initserver cache, zero extra RPC) ===\n");
    match &report.server_info.initserver_cache {
        Some(info) => write_server_info_block(&mut out, info),
        None => out.push_str("  <none>\n"),
    }

    if let Some(ref outcome) = report.server_info.serverinfo_rpc {
        out.push_str("\n=== RPC: serverinfo ===\n");
        write_rpc_outcome_block(&mut out, outcome);
    }
    if let Some(ref outcome) = report.server_info.servergetvariables_rpc {
        out.push_str("\n=== RPC: servergetvariables ===\n");
        write_rpc_outcome_block(&mut out, outcome);
    }

    if let Some(ref raw) = report.server_info.initserver_raw {
        out.push_str("\n=== Raw initserver parameters (redacted) ===\n");
        for (key, value) in raw {
            let _ = fmt::Write::write_fmt(&mut out, format_args!("  {key} = {value:?}\n"));
        }
    }

    let _ = fmt::Write::write_fmt(
        &mut out,
        format_args!(
            "\n=== Directory ===\n\
             channels:       {}\n\
             clients:        {}\n\
             server_groups:  {}\n\
             channel_groups: {}\n\
             groups_loaded:  {}\n",
            report.directory.channel_count,
            report.directory.client_count,
            report.directory.server_group_count,
            report.directory.channel_group_count,
            report.directory.groups_loaded,
        ),
    );

    if let Some(ref channels) = report.directory.channels {
        out.push_str("\n--- Channels ---\n");
        for channel in channels {
            let _ = fmt::Write::write_fmt(
                &mut out,
                format_args!(
                    "  cid={} pid={} order={} name={:?} icon_id={:?} password={:?}\n",
                    channel.id,
                    channel.parent_id,
                    channel.order,
                    channel.name,
                    channel.icon_id,
                    channel.password_protected
                ),
            );
        }
    }

    if let Some(ref clients) = report.directory.clients {
        out.push_str("\n--- Clients ---\n");
        for client in clients {
            let _ = fmt::Write::write_fmt(
                &mut out,
                format_args!(
                    "  clid={} cid={} nickname={:?} talk_power={:?}\n",
                    client.id, client.channel_id, client.nickname, client.talk_power
                ),
            );
        }
    }

    out
}

fn write_server_info_block(out: &mut String, info: &ServerInfoReport) {
    let _ = fmt::Write::write_fmt(
        out,
        format_args!(
            "  virtualserver_name:     {:?}\n\
             \x20 phonetic_name:          {:?}\n\
             \x20 unique_identifier:      {:?}\n\
             \x20 version / platform:     {:?} / {:?}\n\
             \x20 icon_id:                {:?}\n\
             \x20 max_clients / reserved: {:?} / {:?}\n\
             \x20 welcome_message:        {:?}\n\
             \x20 raw_key_count:          {}\n",
            info.name,
            info.phonetic_name,
            info.unique_identifier,
            info.version,
            info.platform,
            info.icon_id,
            info.max_clients,
            info.reserved_slots,
            info.welcome_message,
            info.raw_key_count,
        ),
    );
    if let Some(ref raw) = info.raw {
        out.push_str("  raw:\n");
        for (key, value) in raw {
            let _ = fmt::Write::write_fmt(out, format_args!("    {key} = {value:?}\n"));
        }
    }
}

fn write_rpc_outcome_block(out: &mut String, outcome: &RpcOutcome<ServerInfoReport>) {
    match outcome {
        RpcOutcome::Ok { elapsed_ms, data } => {
            let _ = fmt::Write::write_fmt(out, format_args!("  status: ok ({elapsed_ms}ms)\n"));
            write_server_info_block(out, data);
        }
        RpcOutcome::Error {
            elapsed_ms,
            code,
            message,
            failed_permission_id,
            failed_permission,
        } => {
            let _ = fmt::Write::write_fmt(
                out,
                format_args!(
                    "  status: error ({elapsed_ms}ms)\n\
                     \x20 code:   {:?}\n\
                     \x20 detail: {}\n",
                    code, message
                ),
            );
            if failed_permission_id.is_some() || failed_permission.is_some() {
                let _ = fmt::Write::write_fmt(
                    out,
                    format_args!(
                        "  failed_permission: {:?} (id={:?})\n",
                        failed_permission, failed_permission_id
                    ),
                );
            }
        }
    }
}

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let config = match parse_args(&args, |key| std::env::var(key).ok()) {
        Ok(ParseOutcome::Help) => {
            print!("{USAGE}");
            return ExitCode::SUCCESS;
        }
        Ok(ParseOutcome::Run(config)) => config,
        Err(err) => {
            eprintln!("error: {err}\n\n{USAGE}");
            return ExitCode::from(2);
        }
    };

    // tsclient-rs 建连 future 非 Send，需在单线程 Tokio runtime + LocalSet 上串行驱动。
    let runtime = match tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
    {
        Ok(rt) => rt,
        Err(err) => {
            eprintln!("error: failed to start async runtime: {err}");
            return ExitCode::FAILURE;
        }
    };

    let local = LocalSet::new();
    match runtime.block_on(local.run_until(run_probe(&config))) {
        Ok(report) => {
            if config.json {
                match serde_json::to_string_pretty(&report) {
                    Ok(serialized) => println!("{serialized}"),
                    Err(err) => {
                        eprintln!("error: failed to serialize JSON report: {err}");
                        return ExitCode::FAILURE;
                    }
                }
            } else {
                print!("{}", format_text_report(&report));
            }
            ExitCode::SUCCESS
        }
        Err(err) => {
            eprintln!("error: {err}");
            ExitCode::FAILURE
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn vec_args(items: &[&str]) -> Vec<String> {
        items.iter().map(|s| (*s).to_string()).collect()
    }

    #[test]
    fn parse_args_accepts_minimal_and_full_options_and_redacts_debug() {
        let parsed = parse_args(&vec_args(&["ts.example.com"]), |_| None).unwrap();
        let ParseOutcome::Run(cfg) = parsed else {
            panic!("expected Run");
        };
        assert_eq!(cfg.address, "ts.example.com");
        assert_eq!(cfg.nickname, DEFAULT_NICKNAME);
        assert_eq!(cfg.identity_level, DEFAULT_IDENTITY_LEVEL);
        assert!(!cfg.json);
        assert!(!cfg.include_raw);
        assert!(!cfg.skip_rpc);

        let full = parse_args(
            &vec_args(&[
                "ts.example.com:10005",
                "--nickname",
                "custom",
                "--identity-level",
                "16",
                "--timeout",
                "20",
                "--view-timeout",
                "8",
                "--rpc-timeout",
                "6",
                "--default-channel",
                "  Lobby  ",
                "--channels",
                "--clients",
                "--raw",
                "--no-rpc",
                "--json",
            ]),
            |key| match key {
                ENV_SERVER_PASSWORD => Some("top-secret-pw".into()),
                ENV_CHANNEL_PASSWORD => Some("chan-secret".into()),
                ENV_PRIVILEGE_KEY => Some("priv-token".into()),
                _ => None,
            },
        )
        .unwrap();
        let ParseOutcome::Run(cfg) = full else {
            panic!("expected Run");
        };
        assert_eq!(cfg.address, "ts.example.com:10005");
        assert_eq!(cfg.nickname, "custom");
        assert_eq!(cfg.identity_level, 16);
        assert_eq!(cfg.connect_timeout, Duration::from_secs(20));
        assert_eq!(cfg.view_timeout, Duration::from_secs(8));
        assert_eq!(cfg.rpc_timeout, Duration::from_secs(6));
        assert_eq!(cfg.default_channel.as_deref(), Some("Lobby"));
        assert!(cfg.include_channels);
        assert!(cfg.include_clients);
        assert!(cfg.include_raw);
        assert!(cfg.skip_rpc);
        assert!(cfg.json);

        let debug = format!("{cfg:?}");
        assert!(!debug.contains("top-secret-pw"));
        assert!(!debug.contains("chan-secret"));
        assert!(!debug.contains("priv-token"));
        assert!(debug.contains("[redacted]"));
    }

    #[test]
    fn parse_args_rejects_invalid_invocations_and_supports_help() {
        assert_eq!(
            parse_args(&vec_args(&["--help"]), |_| None),
            Ok(ParseOutcome::Help)
        );
        assert!(parse_args(&vec_args(&[]), |_| None).is_err());
        assert!(parse_args(&vec_args(&["a.example", "b.example"]), |_| None).is_err());
        assert!(parse_args(&vec_args(&["a.example", "--unknown"]), |_| None).is_err());
        assert!(
            parse_args(&vec_args(&["a.example", "--identity-level", "30"]), |_| {
                None
            })
            .is_err()
        );
        assert!(parse_args(&vec_args(&["a.example", "--timeout", "0"]), |_| None).is_err());
        assert!(parse_args(&vec_args(&["a.example", "--nickname", "  "]), |_| None).is_err());
        assert!(
            parse_args(
                &vec_args(&["a.example", "--announce-panel", "javascript:alert(1)"]),
                |_| None
            )
            .is_err()
        );
        assert!(
            parse_args(
                &vec_args(&["a.example", "--announce-panel-title", "Panel"]),
                |_| None
            )
            .is_err()
        );
        assert!(parse_args(&vec_args(&["a.example", "--hold", "0"]), |_| None).is_err());

        let parsed_panel = parse_args(
            &vec_args(&[
                "a.example",
                "--announce-panel",
                "HTTPS://panel.example.com/bot",
                "--announce-panel-title",
                "Probe Panel",
                "--hold",
                "30",
            ]),
            |_| None,
        )
        .unwrap();
        let ParseOutcome::Run(cfg) = parsed_panel else {
            panic!("expected Run");
        };
        assert_eq!(
            cfg.announce_panel,
            Some(WebPanelInfo::new("https://panel.example.com/bot").with_title("Probe Panel"))
        );
        assert_eq!(cfg.hold_duration, Some(Duration::from_secs(30)));
    }

    #[test]
    fn redacted_sorted_map_strips_secret_initserver_keys() {
        let mut raw = HashMap::new();
        raw.insert("virtualserver_name".into(), "Demo TS".into());
        raw.insert("client_server_password".into(), "secret-hash".into());
        raw.insert("client_default_token".into(), "token-123".into());
        raw.insert("virtualserver_platform".into(), "Linux".into());

        let sanitized = redacted_sorted_map(&raw);
        assert_eq!(
            sanitized.keys().cloned().collect::<Vec<_>>(),
            vec![
                "virtualserver_name".to_string(),
                "virtualserver_platform".to_string()
            ]
        );
    }

    #[test]
    fn summarize_rpc_error_preserves_server_error_code_and_permission() {
        let err = TsError::ServerError {
            code: 2568,
            server_message: "insufficient client permissions".into(),
            extra_message: None,
            failed_permission_id: Some(12),
            failed_permission: Some("b_virtualserver_info_view".into()),
        };
        let outcome = summarize_rpc_error(&err, 42);
        let json = serde_json::to_value(&outcome).unwrap();
        assert_eq!(json["status"], "error");
        assert_eq!(json["elapsed_ms"], 42);
        assert_eq!(json["code"], "2568");
        assert_eq!(json["failed_permission_id"], 12);
        assert_eq!(json["failed_permission"], "b_virtualserver_info_view");
    }
}
