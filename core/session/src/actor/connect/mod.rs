//! 连接生命周期、重连状态机与身份等级自动升级。

pub(in crate::actor) mod handlers;
mod identities;
mod profiles;
#[cfg(test)]
mod tests;

use super::*;
use handlers::register_handlers;
pub(super) use profiles::build_effective_connect_profile;

const CONNECT_TIMEOUT: Duration = Duration::from_secs(14);
const NICKNAME_LOOKUP_TIMEOUT: Duration = Duration::from_secs(4);
const WELCOME_VIEW_TIMEOUT: Duration = Duration::from_secs(5);

fn build_nickname_http_client() -> Option<reqwest::Client> {
    let (builder, _) = crate::proxy::configure(
        reqwest::Client::builder()
            .connect_timeout(NICKNAME_LOOKUP_TIMEOUT)
            .timeout(NICKNAME_LOOKUP_TIMEOUT),
    );
    match builder.build() {
        Ok(client) => Some(client),
        Err(err) => {
            tracing::warn!(
                target: "session",
                error = %err,
                "failed to build HTTP client for nickname lookup; falling back to default"
            );
            None
        }
    }
}
const DISCONNECT_TIMEOUT: Duration = Duration::from_secs(5);
const ABORT_DISCONNECT_TIMEOUT: Duration = Duration::from_millis(200);
/// 连续握手超时达到这个次数就尝试提升身份等级。
const IDENTITY_TIMEOUTS_BEFORE_UPGRADE: u32 = 3;
const IDENTITY_STEP: i32 = 5;
const IDENTITY_MAX_LEVEL: i32 = 29;
/// 首轮成功会话前最多重试次数；成功连上过之后不限次。
const STARTUP_RECONNECT_LIMIT: u32 = 5;

#[derive(Clone)]
pub(super) struct ConnectTarget {
    pub(super) id: String,
    pub(super) identity_id: String,
    pub(super) nickname: String,
    pub(super) server_password_override: Option<String>,
    pub(super) default_channel_password_override: Option<String>,
    pub(super) skip_default_channel: bool,
}

impl std::fmt::Debug for ConnectTarget {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("ConnectTarget")
            .field("id", &self.id)
            .field("identity_id", &self.identity_id)
            .field("nickname", &self.nickname)
            .field(
                "server_password_override",
                &self.server_password_override.as_ref().map(|_| "[redacted]"),
            )
            .field(
                "default_channel_password_override",
                &self
                    .default_channel_password_override
                    .as_ref()
                    .map(|_| "[redacted]"),
            )
            .field("skip_default_channel", &self.skip_default_channel)
            .finish()
    }
}

impl ConnectTarget {
    #[cfg(test)]
    pub(super) fn simple(id: impl Into<String>, nickname: impl Into<String>) -> Self {
        Self::simple_with_identity(id, "default", nickname)
    }

    #[cfg(test)]
    pub(super) fn simple_with_identity(
        id: impl Into<String>,
        identity_id: impl Into<String>,
        nickname: impl Into<String>,
    ) -> Self {
        Self {
            id: id.into(),
            identity_id: identity_id.into(),
            nickname: nickname.into(),
            server_password_override: None,
            default_channel_password_override: None,
            skip_default_channel: false,
        }
    }

    pub(super) fn from_auth(
        id: impl Into<String>,
        identity_id: impl Into<String>,
        nickname: impl Into<String>,
        options: &crate::ConnectAuthOptions,
    ) -> Self {
        Self {
            id: id.into(),
            identity_id: identity_id.into(),
            nickname: nickname.into(),
            server_password_override: options.server_password.clone().filter(|v| !v.is_empty()),
            default_channel_password_override: options
                .default_channel_password
                .clone()
                .filter(|v| !v.is_empty()),
            skip_default_channel: options.skip_default_channel,
        }
    }

    pub(super) fn to_reconnect_auth(&self) -> crate::ConnectAuthOptions {
        crate::ConnectAuthOptions {
            server_password: self.server_password_override.clone(),
            default_channel_password: self.default_channel_password_override.clone(),
            skip_default_channel: self.skip_default_channel,
            save_server_password: false,
            save_default_channel_password: false,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(super) enum ReconnectPlan {
    Skip,
    Exhausted,
    Schedule {
        attempt: u32,
        delay: Duration,
        generation: u64,
    },
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(super) enum IdentityUpgradeFinish {
    StaleGeneration,
    Cancelled,
    Succeeded,
    Failed { retry: bool },
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(super) enum IdentityUpgradeStart {
    Started,
    AlreadyMaxLevel,
    FailedToStart,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct ConnectBanInfo {
    pub(crate) kind: crate::KickKind,
    pub(crate) ban_duration_ms: Option<u64>,
}

/// 从 TeamSpeak 封禁/防洪附加文本中提取重试时长（如 `you may retry in 300 seconds`、`retry in 5272ms`）。
pub(super) fn parse_retry_duration_ms(text: &str) -> Option<u64> {
    let lower = text.to_ascii_lowercase();
    let after = lower
        .split_once("retry in ")
        .map(|(_, rest)| rest)
        .unwrap_or(lower.as_str());
    let bytes = after.as_bytes();
    let mut idx = 0;
    while idx < bytes.len() && !bytes[idx].is_ascii_digit() {
        idx += 1;
    }
    let start = idx;
    while idx < bytes.len() && bytes[idx].is_ascii_digit() {
        idx += 1;
    }
    if start == idx {
        return None;
    }
    let value: u64 = after[start..idx].parse().ok()?;
    if value == 0 {
        return None;
    }
    let tail = &after[idx..];
    let has_space = tail.as_bytes().first().is_some_and(u8::is_ascii_whitespace);
    let unit = tail
        .trim_start()
        .split(|c: char| !c.is_ascii_alphabetic())
        .next()
        .unwrap_or("");
    let factor = match unit {
        "ms" | "msec" | "msecs" | "millisecond" | "milliseconds" => 1,
        "sec" | "secs" | "second" | "seconds" => 1_000,
        "min" | "mins" | "minute" | "minutes" => 60_000,
        "hr" | "hrs" | "hour" | "hours" => 3_600_000,
        "day" | "days" => 86_400_000,
        "s" if !has_space => 1_000,
        "m" if !has_space => 60_000,
        "h" if !has_space => 3_600_000,
        "d" if !has_space => 86_400_000,
        _ => return None,
    };
    Some(value.saturating_mul(factor))
}

/// 在日志脱敏之前检查服务端封禁错误原文，区分防洪临时限流（`3329` 含 `flood` 或 `3331`）与常规封禁。
pub(in crate::actor) fn classify_connect_ban(err: &tsclient_rs::Error) -> Option<ConnectBanInfo> {
    let tsclient_rs::Error::ServerError {
        server_message,
        extra_message,
        ..
    } = err
    else {
        return None;
    };
    let is_3329 = err.is_server_error_code(tsclient_rs::ErrorCode::ConnectFailedBanned);
    let is_3331 = err.is_server_error_code(tsclient_rs::ErrorCode::BanFlooding);
    if !is_3329 && !is_3331 {
        return None;
    }
    let ban_duration_ms = extra_message
        .as_deref()
        .and_then(parse_retry_duration_ms)
        .or_else(|| parse_retry_duration_ms(server_message));
    let has_flood = is_3331
        || server_message.to_ascii_lowercase().contains("flood")
        || extra_message
            .as_deref()
            .is_some_and(|extra| extra.to_ascii_lowercase().contains("flood"));
    Some(ConnectBanInfo {
        kind: if has_flood {
            crate::KickKind::FloodBan
        } else {
            crate::KickKind::Ban
        },
        ban_duration_ms,
    })
}

pub(super) fn should_retry_connect_error(err: &tsclient_rs::Error) -> bool {
    !err.is_server_error_code(tsclient_rs::ErrorCode::PrivilegeKeyInvalid)
        && !err.is_server_error_code(tsclient_rs::ErrorCode::ServerModalQuit)
        && !err.is_server_error_code(tsclient_rs::ErrorCode::ClientCouldNotValidateIdentity)
        && !err.is_server_error_code(tsclient_rs::ErrorCode::ParameterInvalidSize)
        && tsclient_rs::default_client_should_retry(err)
}

fn parse_wire_server_icon_id(raw: &str) -> Option<u32> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return None;
    }
    let parsed = trimmed.parse::<i64>().ok()?;
    let id = if parsed < 0 {
        u32::try_from(parsed + (1i64 << 32)).ok()?
    } else {
        u32::try_from(parsed).ok()?
    };
    (id != 0).then_some(id)
}

/// 剥离踢出/封禁理由原文的日志格式化器，仅保留结构化元信息以遵守敏感信息日志红线。
pub(in crate::actor) fn format_removed_for_log(
    reason_id: i32,
    reason_msg: &str,
    ban_duration_ms: Option<u64>,
) -> String {
    let reason_len = reason_msg.len();
    match ban_duration_ms {
        Some(ms) => format!(
            "removed by server (reason_id={reason_id}, reason_len={reason_len}, ban_duration_ms={ms})"
        ),
        None => format!("removed by server (reason_id={reason_id}, reason_len={reason_len})"),
    }
}

/// 协议错误写入日志前的安全格式化器，避免 `RemovedError` 与封禁 `ServerError` 携带理由原文。
pub(in crate::actor) fn format_protocol_error_for_log(err: &tsclient_rs::Error) -> String {
    match err {
        tsclient_rs::Error::Removed(removed) => format_removed_for_log(
            removed.reason_id,
            &removed.reason_msg,
            removed.ban_duration_ms,
        ),
        tsclient_rs::Error::ServerError {
            code,
            server_message,
            extra_message,
            ..
        } => {
            if let Some(ban) = classify_connect_ban(err) {
                let extra_len = extra_message.as_deref().map_or(0, str::len);
                let flood = ban.kind == crate::KickKind::FloodBan;
                match ban.ban_duration_ms {
                    Some(ms) => format!(
                        "server error (id={code}, msg={server_message}, extra_len={extra_len}, flood={flood}, ban_duration_ms={ms})"
                    ),
                    None => format!(
                        "server error (id={code}, msg={server_message}, extra_len={extra_len}, flood={flood})"
                    ),
                }
            } else {
                err.to_string()
            }
        }
        other => other.to_string(),
    }
}

/// 断线自动重连与握手超时触发的身份安全等级升级状态。
pub(super) struct ReconnectState {
    last_target: Option<ConnectTarget>,
    timeout_target_id: Option<String>,
    upgrade_retry_target: Option<ConnectTarget>,
    generation: u64,
    reconnect_attempt: u32,
    auto_reconnect: bool,
    ever_connected: bool,
    consecutive_timeouts: u32,
    identity_upgrade: Option<Arc<AbortSignal>>,
    identity_upgrading: bool,
    identity_upgrade_cancelled: bool,
    retry_on_upgrade_failure: bool,
    identity_upgrade_target: Option<i32>,
    identity_upgrade_identity_id: Option<String>,
    #[cfg(test)]
    pub(super) identity_max_level_override: Option<i32>,
}

impl Default for ReconnectState {
    fn default() -> Self {
        Self {
            last_target: None,
            timeout_target_id: None,
            upgrade_retry_target: None,
            generation: 0,
            reconnect_attempt: 0,
            auto_reconnect: true,
            ever_connected: false,
            consecutive_timeouts: 0,
            identity_upgrade: None,
            identity_upgrading: false,
            identity_upgrade_cancelled: false,
            retry_on_upgrade_failure: false,
            identity_upgrade_target: None,
            identity_upgrade_identity_id: None,
            #[cfg(test)]
            identity_max_level_override: None,
        }
    }
}

impl ReconnectState {
    pub(super) fn begin_manual_connect(&mut self, id: &str) {
        let was_upgrading = self.identity_upgrading || self.identity_upgrade.is_some();
        let same_target = self.timeout_target_id.as_deref() == Some(id);
        self.generation = self.generation.wrapping_add(1);
        if let Some(signal) = self.identity_upgrade.take() {
            signal.abort();
        }
        self.identity_upgrading = false;
        self.identity_upgrade_cancelled = false;
        self.retry_on_upgrade_failure = false;
        self.identity_upgrade_target = None;
        self.identity_upgrade_identity_id = None;
        self.upgrade_retry_target = None;
        self.auto_reconnect = true;
        self.reconnect_attempt = 0;
        if self
            .last_target
            .as_ref()
            .is_some_and(|target| target.id != id)
        {
            self.last_target = None;
        }
        // 仅在打断进行中的身份升级或切换目标服务器时清零超时计数；
        // 对同一服务器连续手动连接超时必须累计，才能触发自动升级身份安全等级。
        if was_upgrading || !same_target {
            self.consecutive_timeouts = 0;
        }
        self.timeout_target_id = Some(id.to_string());
    }

    pub(super) fn retry_target_for_generation(&self, generation: u64) -> Option<ConnectTarget> {
        (self.generation == generation && self.auto_reconnect && !self.identity_upgrading)
            .then(|| self.last_target.clone())
            .flatten()
    }

    #[cfg(test)]
    pub(super) fn on_connected(&mut self, id: &str, nickname: &str) {
        self.on_connected_with_auth(
            id,
            "default",
            nickname,
            &crate::ConnectAuthOptions::default(),
        );
    }

    pub(super) fn on_connected_with_auth(
        &mut self,
        id: &str,
        identity_id: &str,
        nickname: &str,
        auth: &crate::ConnectAuthOptions,
    ) {
        self.last_target = Some(ConnectTarget::from_auth(id, identity_id, nickname, auth));
        self.timeout_target_id = Some(id.to_string());
        self.upgrade_retry_target = None;
        self.reconnect_attempt = 0;
        self.consecutive_timeouts = 0;
        self.ever_connected = true;
    }

    pub(super) fn on_connect_prepare_failed(&mut self) {
        self.consecutive_timeouts = 0;
    }

    pub(super) fn on_connect_failed(&mut self, err: &tsclient_rs::Error) -> bool {
        self.consecutive_timeouts = 0;
        let retry = should_retry_connect_error(err);
        if !retry {
            self.auto_reconnect = false;
        }
        retry
    }

    pub(super) fn on_connect_timeout(&mut self, id: &str) -> bool {
        if self.timeout_target_id.as_deref() != Some(id) {
            self.timeout_target_id = Some(id.to_string());
            self.consecutive_timeouts = 0;
        }
        self.consecutive_timeouts = self.consecutive_timeouts.saturating_add(1);
        self.consecutive_timeouts >= IDENTITY_TIMEOUTS_BEFORE_UPGRADE
    }

    pub(super) fn reset_on_disconnect(&mut self) {
        self.auto_reconnect = false;
        self.last_target = None;
        self.timeout_target_id = None;
        self.upgrade_retry_target = None;
        if let Some(signal) = self.identity_upgrade.take() {
            signal.abort();
        }
        self.identity_upgrading = false;
        self.identity_upgrade_cancelled = false;
        self.retry_on_upgrade_failure = false;
        self.identity_upgrade_target = None;
        self.identity_upgrade_identity_id = None;
        self.reconnect_attempt = 0;
        self.consecutive_timeouts = 0;
        self.generation = self.generation.wrapping_add(1);
    }

    pub(super) fn disable_auto_reconnect(&mut self) {
        self.auto_reconnect = false;
    }

    pub(super) fn set_auto_reconnect(&mut self, enabled: bool) {
        self.auto_reconnect = enabled;
        self.generation = self.generation.wrapping_add(1);
        if enabled {
            self.reconnect_attempt = 0;
        }
        tracing::info!(
            target: "session",
            enabled,
            generation = self.generation,
            "auto reconnect toggled"
        );
    }

    pub(super) fn can_schedule_reconnect(&self, allow_reconnect: bool) -> bool {
        allow_reconnect
            && self.auto_reconnect
            && self.last_target.is_some()
            && !self.identity_upgrading
    }

    pub(super) fn plan_reconnect(&mut self) -> ReconnectPlan {
        if !self.auto_reconnect || self.last_target.is_none() || self.identity_upgrading {
            return ReconnectPlan::Skip;
        }
        if !self.ever_connected && self.reconnect_attempt >= STARTUP_RECONNECT_LIMIT {
            self.auto_reconnect = false;
            return ReconnectPlan::Exhausted;
        }
        self.reconnect_attempt = self.reconnect_attempt.saturating_add(1);
        ReconnectPlan::Schedule {
            attempt: self.reconnect_attempt,
            delay: reconnect_delay(self.reconnect_attempt),
            generation: self.generation,
        }
    }

    pub(super) fn is_identity_upgrading(&self) -> bool {
        self.identity_upgrading
    }

    pub(super) fn identity_upgrade_target(&self) -> Option<i32> {
        self.identity_upgrade_target
    }

    pub(super) fn identity_upgrade_identity_id(&self) -> Option<&str> {
        self.identity_upgrade_identity_id.as_deref()
    }

    pub(super) fn begin_identity_upgrade(
        &mut self,
        identity_id: String,
        to: i32,
        retry_target: Option<ConnectTarget>,
        retry_on_failure: bool,
    ) -> (Arc<AbortSignal>, u64) {
        self.generation = self.generation.wrapping_add(1);
        let signal = Arc::new(AbortSignal::new());
        self.identity_upgrade = Some(Arc::clone(&signal));
        self.identity_upgrading = true;
        self.identity_upgrade_cancelled = false;
        self.retry_on_upgrade_failure = retry_on_failure;
        self.identity_upgrade_target = Some(to);
        self.identity_upgrade_identity_id = Some(identity_id);
        self.upgrade_retry_target = retry_target;
        (signal, self.generation)
    }

    pub(super) fn abort_identity_upgrade_start(&mut self) {
        self.identity_upgrading = false;
        self.identity_upgrade_cancelled = false;
        self.retry_on_upgrade_failure = false;
        self.identity_upgrade_target = None;
        self.identity_upgrade_identity_id = None;
        self.upgrade_retry_target = None;
        self.identity_upgrade = None;
    }

    pub(super) fn cancel_identity_upgrade(&mut self) {
        tracing::info!(
            target: "session",
            upgrading = self.identity_upgrading,
            identity_id = ?self.identity_upgrade_identity_id,
            to = ?self.identity_upgrade_target,
            "identity upgrade cancel requested"
        );
        if self.identity_upgrading {
            self.identity_upgrade_cancelled = true;
        }
        self.retry_on_upgrade_failure = false;
        self.identity_upgrade_target = None;
        self.identity_upgrade_identity_id = None;
        self.upgrade_retry_target = None;
        if let Some(signal) = self.identity_upgrade.as_ref() {
            signal.abort();
        }
    }

    pub(super) fn finish_identity_upgrade(
        &mut self,
        generation: u64,
        succeeded: bool,
    ) -> IdentityUpgradeFinish {
        let retry_target = self.upgrade_retry_target.take();
        let was_cancelled = std::mem::take(&mut self.identity_upgrade_cancelled);
        let retry_on_failure = std::mem::take(&mut self.retry_on_upgrade_failure);
        self.identity_upgrading = false;
        self.identity_upgrade_target = None;
        self.identity_upgrade_identity_id = None;
        self.identity_upgrade = None;
        if generation != self.generation {
            tracing::debug!(
                target: "session",
                generation,
                current = self.generation,
                succeeded,
                "identity upgrade result discarded (stale generation)"
            );
            return IdentityUpgradeFinish::StaleGeneration;
        }
        if was_cancelled {
            return IdentityUpgradeFinish::Cancelled;
        }
        if succeeded {
            self.consecutive_timeouts = 0;
            self.reconnect_attempt = 0;
            if let Some(target) = retry_target {
                self.last_target = Some(target);
            }
            IdentityUpgradeFinish::Succeeded
        } else {
            IdentityUpgradeFinish::Failed {
                retry: retry_on_failure,
            }
        }
    }

    pub(super) fn last_target_id(&self) -> Option<&str> {
        self.last_target.as_ref().map(|target| target.id.as_str())
    }

    pub(super) fn last_target_identity_id(&self) -> Option<&str> {
        self.last_target
            .as_ref()
            .map(|target| target.identity_id.as_str())
    }

    pub(super) fn uses_identity(&self, identity_id: &str) -> bool {
        self.last_target
            .as_ref()
            .is_some_and(|target| target.identity_id == identity_id)
    }

    pub(super) fn upgrade_retry_uses_identity(&self, identity_id: &str) -> bool {
        self.upgrade_retry_target
            .as_ref()
            .is_some_and(|target| target.identity_id == identity_id)
    }

    pub(super) fn last_nickname(&self) -> Option<&str> {
        self.last_target
            .as_ref()
            .map(|target| target.nickname.as_str())
    }

    pub(super) fn update_last_nickname(&mut self, nickname: &str) {
        if let Some(target) = &mut self.last_target {
            target.nickname = nickname.to_owned();
        }
    }

    pub(super) fn update_last_nickname_for_identity(&mut self, identity_id: &str, nickname: &str) {
        if let Some(target) = &mut self.last_target
            && target.identity_id == identity_id
        {
            target.nickname = nickname.to_owned();
        }
        if let Some(target) = &mut self.upgrade_retry_target
            && target.identity_id == identity_id
        {
            target.nickname = nickname.to_owned();
        }
    }
}

pub(super) struct ConnectAttemptContext<'a> {
    pub(super) id: &'a str,
    pub(super) identity_id: &'a str,
    pub(super) nickname: &'a str,
    pub(super) options: &'a crate::ConnectAuthOptions,
    pub(super) effective_profile: &'a ServerProfile,
    pub(super) reconnecting: bool,
    pub(super) remote_host: Option<String>,
}

impl Actor {
    pub(super) fn abandon_reconnect_to_disconnected(&mut self) {
        self.reconnect.reset_on_disconnect();
        self.active_server_id = None;
        self.active_connection_identity_id = None;
        self.clear_recent_messages();
        if !matches!(self.state, SessionState::Disconnected) {
            self.set_state(SessionState::Disconnected);
        }
    }

    async fn finish_aborted_connect(
        &mut self,
        id: &str,
        reconnecting: bool,
        mut pending_client: Option<Client>,
    ) -> SessionError {
        if reconnecting {
            self.reconnect.reset_on_disconnect();
        } else {
            self.reconnect.on_connect_prepare_failed();
        }
        let attached_client = self.client.take();
        if pending_client.is_some() || attached_client.is_some() {
            self.invalidate_handlers();
        }
        if let Some(client) = pending_client.take() {
            let _ = tokio::time::timeout(ABORT_DISCONNECT_TIMEOUT, client.disconnect()).await;
        }
        if let Some(client) = attached_client {
            self.sync_voice_gate();
            let _ = tokio::time::timeout(ABORT_DISCONNECT_TIMEOUT, client.disconnect()).await;
        }
        self.active_server_id = None;
        self.active_connection_identity_id = None;
        self.self_client_id = None;
        self.self_channel_id = 0;
        self.clear_recent_messages();
        self.stop_voice();
        if !matches!(self.state, SessionState::Disconnected) {
            self.set_state(SessionState::Disconnected);
        }
        tracing::info!(
            target: "session",
            server_id = %id,
            reconnecting,
            "connect cancelled"
        );
        SessionError::ConnectCancelled
    }

    pub(super) async fn handle_connect_failure(
        &mut self,
        attempt: ConnectAttemptContext<'_>,
        err: tsclient_rs::Error,
    ) -> SessionError {
        let ConnectAttemptContext {
            id,
            identity_id,
            nickname,
            options,
            effective_profile,
            reconnecting,
            remote_host,
        } = attempt;
        let connect_ban = classify_connect_ban(&err);
        let error_detail = format_protocol_error_for_log(&err);
        if err.is_server_error_code(tsclient_rs::ErrorCode::ClientCouldNotValidateIdentity) {
            self.reconnect.on_connect_prepare_failed();
            self.emit(SessionEvent::Log {
                level: "warn".into(),
                message: format!(
                    "connect failed: target={}:{} remote_host={remote_host:?} reconnecting={reconnecting} should_retry=false error={error_detail}",
                    effective_profile.host, effective_profile.port
                ),
            });
            if !reconnecting {
                self.active_server_id = None;
                self.active_connection_identity_id = None;
                self.clear_recent_messages();
                self.set_state(SessionState::Disconnected);
            }
            return match self
                .start_identity_upgrade(
                    identity_id.to_string(),
                    Some(ConnectTarget::from_auth(id, identity_id, nickname, options)),
                    false,
                )
                .await
            {
                IdentityUpgradeStart::Started => SessionError::IdentityUpgradeStarted,
                IdentityUpgradeStart::AlreadyMaxLevel => {
                    self.abandon_reconnect_to_disconnected();
                    self.emit(SessionEvent::Denied {
                        message: crate::notices::SESSION_CONNECT_DENIED.into(),
                    });
                    SessionError::ConnectRejected
                }
                IdentityUpgradeStart::FailedToStart => {
                    self.abandon_reconnect_to_disconnected();
                    SessionError::ConnectRejected
                }
            };
        }

        let should_retry = self.reconnect.on_connect_failed(&err);
        if err.is_server_error_code(tsclient_rs::ErrorCode::PrivilegeKeyInvalid) {
            tracing::warn!(
                target: "session",
                server_id = %id,
                code = 3840,
                reconnecting,
                "connect aborted: privilege key rejected"
            );
        } else if err.is_server_error_code(tsclient_rs::ErrorCode::ServerModalQuit) {
            tracing::warn!(
                target: "session",
                server_id = %id,
                code = 1036,
                reconnecting,
                "connect aborted: server modal quit"
            );
        }
        self.emit(SessionEvent::Log {
            level: "warn".into(),
            message: format!(
                "connect failed: target={}:{} remote_host={remote_host:?} reconnecting={reconnecting} should_retry={should_retry} error={error_detail}",
                effective_profile.host, effective_profile.port
            ),
        });
        if !should_retry {
            self.active_server_id = None;
            self.active_connection_identity_id = None;
            self.clear_recent_messages();
            self.set_state(SessionState::Disconnected);
            if let tsclient_rs::Error::Removed(ref removed) = err
                && (removed.reason_id == 5 || removed.reason_id == 6)
            {
                let kind = if removed.reason_id == 6 {
                    crate::KickKind::Ban
                } else {
                    crate::KickKind::Server
                };
                self.emit(SessionEvent::Kicked {
                    kind,
                    invoker_name: removed.invoker_name.clone(),
                    reason: removed.reason_msg.clone(),
                    ban_duration_ms: removed.ban_duration_ms,
                });
                return SessionError::ConnectRejected;
            } else if let Some(ban) = connect_ban {
                self.emit(SessionEvent::Kicked {
                    kind: ban.kind,
                    invoker_name: String::new(),
                    reason: String::new(),
                    ban_duration_ms: ban.ban_duration_ms,
                });
                return SessionError::ConnectRejected;
            } else if err.is_server_error_code(tsclient_rs::ErrorCode::ParameterInvalidSize) {
                tracing::warn!(
                    target: "session",
                    server_id = %id,
                    code = 1541,
                    reconnecting,
                    "connect aborted: invalid parameter size"
                );
                self.reconnect.reset_on_disconnect();
                self.emit(SessionEvent::Denied {
                    message: crate::notices::SESSION_INVALID_PARAMETER_SIZE.into(),
                });
                return SessionError::ConnectRejected;
            } else if err.is_server_error_code(tsclient_rs::ErrorCode::ServerModalQuit) {
                self.reconnect.reset_on_disconnect();
                self.emit(SessionEvent::Denied {
                    message: crate::notices::SESSION_CONNECT_DENIED.into(),
                });
                return SessionError::ConnectRejected;
            } else if reconnecting
                && err.is_server_error_code(tsclient_rs::ErrorCode::ServerInvalidPassword)
            {
                tracing::warn!(
                    target: "session",
                    server_id = %id,
                    code = 1028,
                    "reconnect abandoned: server password rejected"
                );
                self.reconnect.reset_on_disconnect();
                self.emit(SessionEvent::ConnectPasswordRequired {
                    server_id: id.to_string(),
                    kind: crate::ConnectPasswordKind::Server,
                });
            } else if reconnecting
                && err.is_server_error_code(tsclient_rs::ErrorCode::ChannelInvalidPassword)
            {
                tracing::warn!(
                    target: "session",
                    server_id = %id,
                    code = 781,
                    "reconnect abandoned: default channel password rejected"
                );
                self.reconnect.reset_on_disconnect();
                self.emit(SessionEvent::ConnectPasswordRequired {
                    server_id: id.to_string(),
                    kind: crate::ConnectPasswordKind::DefaultChannel,
                });
            } else if reconnecting {
                self.emit(SessionEvent::Denied {
                    message: crate::notices::SESSION_CONNECT_DENIED.into(),
                });
            }
        } else if !reconnecting {
            self.active_server_id = None;
            self.active_connection_identity_id = None;
            self.clear_recent_messages();
            self.set_state(SessionState::Disconnected);
        } else {
            self.emit(SessionEvent::Failed {
                message: crate::notices::SESSION_CONNECT_FAILED.into(),
            });
            self.schedule_reconnect();
        }
        match protocol_error(err) {
            SessionError::Protocol(message) => {
                SessionError::Connect(ConnectError::Protocol(message))
            }
            other => other,
        }
    }

    pub(super) async fn handle_connect_timeout(
        &mut self,
        attempt: ConnectAttemptContext<'_>,
    ) -> SessionError {
        let ConnectAttemptContext {
            id,
            identity_id,
            nickname,
            options,
            effective_profile,
            reconnecting,
            remote_host,
        } = attempt;
        let should_upgrade_identity = self.reconnect.on_connect_timeout(id);
        self.emit(SessionEvent::Log {
            level: "warn".into(),
            message: format!(
                "connect timed out ({}s): target={}:{} remote_host={remote_host:?} reconnecting={reconnecting}",
                CONNECT_TIMEOUT.as_secs(),
                effective_profile.host,
                effective_profile.port,
            ),
        });
        if !reconnecting {
            self.active_server_id = None;
            self.active_connection_identity_id = None;
            self.clear_recent_messages();
            self.set_state(SessionState::Disconnected);
        }
        if should_upgrade_identity {
            return match self
                .start_identity_upgrade(
                    identity_id.to_string(),
                    Some(ConnectTarget::from_auth(id, identity_id, nickname, options)),
                    reconnecting,
                )
                .await
            {
                IdentityUpgradeStart::Started => SessionError::IdentityUpgradeStarted,
                IdentityUpgradeStart::FailedToStart => SessionError::ConnectRejected,
                IdentityUpgradeStart::AlreadyMaxLevel => {
                    if reconnecting {
                        self.emit(SessionEvent::Failed {
                            message: crate::notices::SESSION_CONNECT_TIMEOUT.into(),
                        });
                    }
                    SessionError::Timeout
                }
            };
        }
        if reconnecting {
            self.emit(SessionEvent::Failed {
                message: crate::notices::SESSION_CONNECT_TIMEOUT.into(),
            });
            self.schedule_reconnect();
        }
        SessionError::Timeout
    }

    pub(super) async fn connect(
        &mut self,
        id: &str,
        nickname: &str,
        options: crate::ConnectAuthOptions,
        reconnecting: bool,
        pinned_identity_id: Option<String>,
        abort_generation: u64,
    ) -> Result<(), SessionError> {
        if self.client.is_some() {
            tracing::warn!(
                target: "session",
                server_id = %id,
                active_server_id = ?self.active_server_id,
                reconnecting,
                code = "already_connected",
                "connect rejected: already connected"
            );
            return Err(SessionError::Protocol("already connected".into()));
        }

        let connect_guard = self.connect_abort.install(abort_generation);
        if connect_guard.is_aborted() {
            return Err(self.finish_aborted_connect(id, reconnecting, None).await);
        }

        let mut profile = match self.registry.require(id) {
            Ok(profile) => profile.clone(),
            Err(err) => {
                self.reconnect.on_connect_prepare_failed();
                self.emit(SessionEvent::Log {
                    level: "warn".into(),
                    message: format!(
                        "connect denied: id={id} reconnecting={reconnecting} error={err}"
                    ),
                });
                if reconnecting {
                    self.abandon_reconnect_to_disconnected();
                    self.emit(SessionEvent::Denied {
                        message: crate::notices::SESSION_CONNECT_DENIED.into(),
                    });
                }
                return Err(err.into());
            }
        };

        let nickname = match server::validate_client_nickname(nickname) {
            Ok(valid) => valid,
            Err(err) => {
                self.reconnect.on_connect_prepare_failed();
                tracing::warn!(
                    target: "session",
                    server_id = %id,
                    reconnecting,
                    code = "1541",
                    error = %err,
                    "connect rejected: invalid nickname length"
                );
                if reconnecting {
                    self.abandon_reconnect_to_disconnected();
                    self.emit(SessionEvent::Denied {
                        message: crate::notices::SESSION_INVALID_PARAMETER_SIZE.into(),
                    });
                }
                return Err(SessionError::InvalidParameterSize);
            }
        };

        let effective_profile = build_effective_connect_profile(&profile, &options, reconnecting);

        if let Err(err) = self.identities.ensure_unlocked() {
            self.reconnect.on_connect_prepare_failed();
            tracing::warn!(
                target: "session",
                server_id = %id,
                reconnecting,
                code = "identity_store_locked",
                error = %err,
                "connect aborted: identity store is locked"
            );
            if reconnecting {
                self.abandon_reconnect_to_disconnected();
                self.emit(SessionEvent::Failed {
                    message: crate::notices::SESSION_IDENTITY_READ_FAILED.into(),
                });
            }
            return Err(err);
        }

        // 解析建连目标身份：重连严格钉死发起时的 identity_id；新连接优先档案绑定，缺失告警回退激活身份。
        let resolved_identity_id = if let Some(pinned) = pinned_identity_id {
            pinned
        } else if let Some(bound_id) = profile.identity_id.as_deref() {
            if self.identities.contains(bound_id) {
                bound_id.to_string()
            } else {
                let fallback = self.identities.active_identity_id().to_string();
                tracing::warn!(
                    target: "session",
                    server_id = %id,
                    bound_identity_id = %bound_id,
                    fallback_identity_id = %fallback,
                    "bound server identity is missing; falling back to active identity"
                );
                fallback
            }
        } else {
            self.identities.active_identity_id().to_string()
        };

        let identity = match self.identities.get_identity(&resolved_identity_id) {
            Ok(identity) => identity,
            Err(crate::identity::IdentityLookupError::Corrupted) => {
                self.reconnect.on_connect_prepare_failed();
                tracing::warn!(
                    target: "session",
                    server_id = %id,
                    identity_id = %resolved_identity_id,
                    reconnecting,
                    code = "identity_corrupted",
                    "connect aborted: target identity key is corrupted"
                );
                if reconnecting {
                    self.abandon_reconnect_to_disconnected();
                    self.emit(SessionEvent::Failed {
                        message: crate::notices::SESSION_IDENTITY_READ_FAILED.into(),
                    });
                }
                return Err(SessionError::IdentityCorrupted(resolved_identity_id));
            }
            Err(crate::identity::IdentityLookupError::NotFound) => {
                self.reconnect.on_connect_prepare_failed();
                tracing::warn!(
                    target: "session",
                    server_id = %id,
                    identity_id = %resolved_identity_id,
                    reconnecting,
                    code = "identity_not_found",
                    "connect aborted: target identity does not exist"
                );
                if reconnecting {
                    self.abandon_reconnect_to_disconnected();
                    self.emit(SessionEvent::Failed {
                        message: crate::notices::SESSION_IDENTITY_READ_FAILED.into(),
                    });
                }
                return Err(SessionError::IdentityNotFound(resolved_identity_id));
            }
        };

        if connect_guard.is_aborted() {
            return Err(self.finish_aborted_connect(id, reconnecting, None).await);
        }

        let mut client = match proto::client(
            identity,
            &effective_profile,
            nickname,
            Arc::clone(&self.logger),
            build_nickname_http_client(),
        ) {
            Ok(client) => client,
            Err(err) => {
                self.reconnect.on_connect_prepare_failed();
                self.emit(SessionEvent::Log {
                    level: "warn".into(),
                    message: format!(
                        "connect prepare failed: host={}:{} reconnecting={reconnecting} error={err}",
                        effective_profile.host, effective_profile.port
                    ),
                });
                if reconnecting {
                    if matches!(err, ConnectError::Address(_)) {
                        self.abandon_reconnect_to_disconnected();
                        self.emit(SessionEvent::Denied {
                            message: crate::notices::SESSION_CONNECT_DENIED.into(),
                        });
                    } else {
                        self.emit(SessionEvent::Failed {
                            message: crate::notices::SESSION_CONNECT_FAILED.into(),
                        });
                        self.schedule_reconnect();
                    }
                }
                return Err(err.into());
            }
        };

        self.directory.reset_on_disconnect();
        self.media.reset_on_disconnect();
        self.streams
            .reset_on_disconnect(StreamEndReason::Disconnected, &self.events);
        self.connection_epoch = self.connection_epoch.wrapping_add(1);
        self.epoch.store(self.connection_epoch, Ordering::SeqCst);
        let _ = self.disconnect_tx.send(self.connection_epoch);
        register_handlers(
            &client,
            self.events.clone(),
            self.signals.clone(),
            self.voice.incoming_sender(),
            self.connection_epoch,
            Arc::clone(&self.epoch),
        );
        self.init_stream_session(&client);
        self.active_connection_identity_id = Some(resolved_identity_id.clone());
        if !reconnecting {
            self.clear_recent_messages();
            self.active_server_id = Some(profile.id.clone());
            self.set_state(SessionState::Connecting);
        }

        tracing::info!(
            target: "session",
            server_id = %profile.id,
            identity_id = %resolved_identity_id,
            host = %effective_profile.host,
            port = effective_profile.port,
            reconnecting,
            epoch = self.connection_epoch,
            "connecting to server"
        );
        let outcome = tokio::time::timeout(
            CONNECT_TIMEOUT,
            client.connect_with_signal(Some(connect_guard.signal())),
        )
        .await;

        if connect_guard.is_aborted() {
            return Err(self
                .finish_aborted_connect(id, reconnecting, Some(client))
                .await);
        }

        match outcome {
            Ok(Ok(())) => {
                let client_id = client.client_id();
                let channel_id = client.channel_id();
                let client_uid = client.uid();
                let capabilities = client.server_capabilities();
                let connected_host = client
                    .remote_host()
                    .filter(|host| !host.is_empty())
                    .unwrap_or_else(|| effective_profile.host.clone());
                self.client = Some(Arc::new(client));
                self.network_monitor = Some(crate::network::NetworkMonitor::new());
                self.transfer_target = Some(ServerTarget {
                    host: connected_host.clone(),
                    port: effective_profile.port,
                });
                self.self_client_id = Some(client_id);
                self.open_protocol.set_self_client_id(Some(client_id));
                self.self_channel_id = channel_id;
                self.media.record_channel_password(
                    channel_id,
                    effective_profile.default_channel_password.as_deref(),
                );
                self.active_server_id = Some(profile.id.clone());
                self.active_connection_identity_id = Some(resolved_identity_id.clone());
                self.finalize_connected_profile_secrets(id, &options, reconnecting);
                self.reconnect.on_connected_with_auth(
                    id,
                    &resolved_identity_id,
                    nickname,
                    &options,
                );
                self.self_uid = (!client_uid.is_empty()).then_some(client_uid);
                self.voice_report.reset();
                self.voice_report
                    .mark_dirty(DIRTY_ALL, ReportInstant::now());
                self.set_state(SessionState::Connected {
                    client_id,
                    channel_id,
                    screen_share_supported: capabilities.supports_stream_p2p(),
                });
                tracing::info!(
                    target: "session",
                    server_id = %profile.id,
                    identity_id = %resolved_identity_id,
                    remote_host = %connected_host,
                    client_id,
                    channel_id,
                    epoch = self.connection_epoch,
                    reconnecting,
                    server_family = ?capabilities.family,
                    s3 = capabilities.supports_s3(),
                    stream_p2p = capabilities.supports_stream_p2p(),
                    "handshake completed"
                );
                if let Some(client) = self.client.clone() {
                    let view = client.view();
                    match tokio::time::timeout(
                        WELCOME_VIEW_TIMEOUT,
                        view.when_ready(Some(connect_guard.signal())),
                    )
                    .await
                    {
                        Ok(Ok(())) => {}
                        Ok(Err(_)) if connect_guard.is_aborted() => {
                            return Err(self.finish_aborted_connect(id, reconnecting, None).await);
                        }
                        Ok(Err(err)) => {
                            self.emit(SessionEvent::Log {
                                level: "warn".into(),
                                message: format!(
                                    "view failed to become ready after connect: {err}"
                                ),
                            });
                        }
                        Err(_) => {
                            if connect_guard.is_aborted() {
                                return Err(self
                                    .finish_aborted_connect(id, reconnecting, None)
                                    .await);
                            }
                            self.emit(SessionEvent::Log {
                                level: "warn".into(),
                                message: format!(
                                    "timed out waiting {}s for initial channel view",
                                    WELCOME_VIEW_TIMEOUT.as_secs()
                                ),
                            });
                        }
                    }
                    if connect_guard.is_aborted() {
                        return Err(self.finish_aborted_connect(id, reconnecting, None).await);
                    }
                    if let Some(me) = view.self_client() {
                        if let Some(ref groups) = me.server_groups {
                            self.directory.set_self_server_groups(groups);
                        }
                        if let Some(cgid) = me.channel_group_id {
                            self.directory.set_self_channel_group(Some(cgid));
                        }
                        if let Some(ref uid) = me.uid
                            && !uid.is_empty()
                        {
                            self.self_uid = Some(uid.clone());
                        }
                    }
                    if client.status() == tsclient_rs::ClientStatus::Connected {
                        self.subscribe_all_channels().await;
                    }
                }
                if let Err(err) = self.refresh_snapshot(true).await {
                    self.emit(SessionEvent::Log {
                        level: "warn".into(),
                        message: err.to_string(),
                    });
                }
                let mut welcome_message = None;
                if let Some(client) = self.client.clone() {
                    let server = client.view().server();
                    let mut server_name = server.name;
                    let mut server_icon_id = server.icon_id;
                    let mut server_welcome = server.welcome_message;
                    let mut has_server_info = !server.raw.is_empty();
                    let need_fetch = server_name.trim().is_empty()
                        || server_icon_id.is_none()
                        || server_welcome.is_empty();
                    if need_fetch {
                        let fetched = match tsclient_rs::get_server_info(&*client, None).await {
                            Ok(raw) => Some(raw),
                            Err(_) if server_name.trim().is_empty() => {
                                tsclient_rs::get_server_variables(&*client, None).await.ok()
                            }
                            Err(_) => None,
                        };
                        if let Some(raw) = fetched {
                            has_server_info = true;
                            if let Some(name) = raw.get("virtualserver_name") {
                                server_name = name.clone();
                            }
                            if let Some(welcome) = raw.get("virtualserver_welcomemessage") {
                                server_welcome = welcome.clone();
                            }
                            if let Some(raw_icon) = raw.get("virtualserver_icon_id") {
                                server_icon_id = parse_wire_server_icon_id(raw_icon);
                            }
                        }
                    }
                    if connect_guard.is_aborted() {
                        return Err(self.finish_aborted_connect(id, reconnecting, None).await);
                    }
                    if has_server_info {
                        if self.fill_empty_server_label(&profile.id, &server_name)
                            && let Ok(updated) = self.registry.require(&profile.id)
                        {
                            profile = updated.clone();
                        }
                        if !reconnecting {
                            welcome_message = Self::build_welcome_message(
                                &profile,
                                &server_welcome,
                                now_millis(),
                            );
                        }
                        self.sync_server_icon(profile.id.clone(), server_icon_id);
                    }
                }
                if connect_guard.is_aborted() {
                    return Err(self.finish_aborted_connect(id, reconnecting, None).await);
                }
                self.open_protocol_connected(client_id, self.self_channel_id);
                self.start_voice();
                self.play_cue(audio::cues::SoundCueKind::Connect, false, false);
                // 服务器端自己的标志在（重）连后是重置过的，将本地权威语音状态上报。
                self.request_state_update().await;
                self.emit_voice_state();
                self.emit_history(reconnecting).await;
                if let Some(mut welcome) = welcome_message {
                    welcome.seq = self.alloc_message_seq();
                    self.push_recent_message(welcome.clone());
                    self.emit(SessionEvent::TextMessage(welcome));
                }
                self.media.pacer.on_connected(tokio::time::Instant::now());
                Ok(())
            }
            Ok(Err(err)) => {
                let remote_host = client.remote_host();
                self.invalidate_handlers();
                match tokio::time::timeout(DISCONNECT_TIMEOUT, client.disconnect()).await {
                    Ok(Ok(())) => {}
                    Ok(Err(disconnect_err)) => {
                        tracing::warn!(
                            target: "session",
                            server_id = %id,
                            error = %disconnect_err,
                            "failed to close client after connect failure"
                        );
                    }
                    Err(_) => {
                        tracing::warn!(
                            target: "session",
                            server_id = %id,
                            timeout_secs = DISCONNECT_TIMEOUT.as_secs(),
                            "timed out closing client after connect failure"
                        );
                    }
                }
                Err(self
                    .handle_connect_failure(
                        ConnectAttemptContext {
                            id,
                            identity_id: &resolved_identity_id,
                            nickname,
                            options: &options,
                            effective_profile: &effective_profile,
                            reconnecting,
                            remote_host,
                        },
                        err,
                    )
                    .await)
            }
            Err(_) => {
                let remote_host = client.remote_host();
                self.invalidate_handlers();
                match tokio::time::timeout(DISCONNECT_TIMEOUT, client.disconnect()).await {
                    Ok(Ok(())) => {}
                    Ok(Err(disconnect_err)) => {
                        tracing::warn!(
                            target: "session",
                            server_id = %id,
                            error = %disconnect_err,
                            "failed to close client after connect timeout"
                        );
                    }
                    Err(_) => {
                        tracing::warn!(
                            target: "session",
                            server_id = %id,
                            timeout_secs = DISCONNECT_TIMEOUT.as_secs(),
                            "timed out closing client after connect timeout"
                        );
                    }
                }
                Err(self
                    .handle_connect_timeout(ConnectAttemptContext {
                        id,
                        identity_id: &resolved_identity_id,
                        nickname,
                        options: &options,
                        effective_profile: &effective_profile,
                        reconnecting,
                        remote_host,
                    })
                    .await)
            }
        }
    }

    pub(super) async fn disconnect(&mut self) -> Result<(), SessionError> {
        tracing::info!(
            target: "session",
            server_id = ?self.active_server_id,
            connected = self.client.is_some(),
            "disconnect requested"
        );
        self.reconnect.reset_on_disconnect();
        self.invalidate_handlers();
        self.network_monitor = None;
        self.clear_recent_messages();
        self.current_codec = VOICE_CODEC;
        let Some(client) = self.client.take() else {
            self.active_server_id = None;
            self.active_connection_identity_id = None;
            self.self_client_id = None;
            self.self_channel_id = 0;
            self.stop_voice();
            self.set_state(SessionState::Disconnected);
            return Ok(());
        };
        self.sync_voice_gate();
        let outcome = tokio::time::timeout(DISCONNECT_TIMEOUT, client.disconnect()).await;
        self.active_server_id = None;
        self.active_connection_identity_id = None;
        self.self_client_id = None;
        self.self_channel_id = 0;
        self.play_cue(audio::cues::SoundCueKind::Disconnect, false, false);
        self.stop_voice();
        self.set_state(SessionState::Disconnected);
        match outcome {
            Ok(Ok(())) => {
                tracing::info!(target: "session", "disconnected from server");
                Ok(())
            }
            Ok(Err(err)) => {
                tracing::warn!(
                    target: "session",
                    error = %err,
                    "client disconnect returned an error"
                );
                Err(SessionError::Protocol(err.to_string()))
            }
            Err(_) => {
                tracing::warn!(
                    target: "session",
                    timeout_s = DISCONNECT_TIMEOUT.as_secs(),
                    "client disconnect timed out"
                );
                Err(SessionError::Timeout)
            }
        }
    }
    pub(super) async fn on_removed_from_server(
        &mut self,
        kind: crate::KickKind,
        invoker_name: String,
        reason: String,
        ban_duration_ms: Option<u64>,
        detail: String,
    ) {
        if self.client.is_none() {
            return;
        }
        crate::log_warn!(message = detail; "removed from server");
        self.reconnect.disable_auto_reconnect();
        self.invalidate_handlers();
        self.network_monitor = None;
        self.clear_recent_messages();
        self.client = None;
        self.sync_voice_gate();
        self.active_server_id = None;
        self.active_connection_identity_id = None;
        self.self_client_id = None;
        self.self_channel_id = 0;
        self.current_codec = VOICE_CODEC;
        self.play_cue(audio::cues::SoundCueKind::Disconnect, false, false);
        self.stop_voice();
        self.set_state(SessionState::Disconnected);
        self.emit(SessionEvent::Kicked {
            kind,
            invoker_name,
            reason,
            ban_duration_ms,
        });
    }

    pub(super) async fn on_connection_lost(
        &mut self,
        notice: &'static str,
        detail: String,
        allow_reconnect: bool,
    ) {
        if self.client.is_none() {
            return;
        }
        crate::log_warn!(message = detail; "connection ended");
        self.invalidate_handlers();
        self.network_monitor = None;
        self.client = None;
        self.sync_voice_gate();
        self.self_client_id = None;
        self.self_channel_id = 0;
        self.current_codec = VOICE_CODEC;
        self.play_cue(audio::cues::SoundCueKind::Disconnect, false, false);
        self.stop_voice();
        let will_reconnect = self.reconnect.can_schedule_reconnect(allow_reconnect);
        if will_reconnect {
            self.schedule_reconnect();
        } else {
            self.active_server_id = None;
            self.active_connection_identity_id = None;
            self.clear_recent_messages();
            self.set_state(SessionState::Disconnected);
        }
        self.emit(SessionEvent::Failed {
            message: notice.into(),
        });
    }

    pub(super) async fn start_identity_upgrade(
        &mut self,
        identity_id: String,
        retry_target: Option<ConnectTarget>,
        allow_reconnect_without_upgrade: bool,
    ) -> IdentityUpgradeStart {
        if self.reconnect.is_identity_upgrading() {
            return IdentityUpgradeStart::Started;
        }
        if self.identities.is_locked() {
            tracing::warn!(
                target: "session",
                identity_id = %identity_id,
                code = "identity_store_locked",
                "failed to start identity upgrade: store is locked"
            );
            self.emit(SessionEvent::Failed {
                message: crate::notices::SESSION_IDENTITY_READ_FAILED.into(),
            });
            if matches!(self.state, SessionState::Reconnecting { .. }) {
                self.abandon_reconnect_to_disconnected();
            }
            return IdentityUpgradeStart::FailedToStart;
        }
        let identity = match self.identities.get_identity(&identity_id) {
            Ok(identity) => identity,
            Err(err) => {
                tracing::warn!(
                    target: "session",
                    identity_id = %identity_id,
                    error = ?err,
                    "failed to read target identity for upgrade"
                );
                self.emit(SessionEvent::Failed {
                    message: crate::notices::SESSION_IDENTITY_READ_FAILED.into(),
                });
                if matches!(self.state, SessionState::Reconnecting { .. }) {
                    self.abandon_reconnect_to_disconnected();
                }
                return IdentityUpgradeStart::FailedToStart;
            }
        };
        let from = identity.security_level() as i32;
        #[cfg(test)]
        let max_level = self
            .reconnect
            .identity_max_level_override
            .unwrap_or(IDENTITY_MAX_LEVEL);
        #[cfg(not(test))]
        let max_level = IDENTITY_MAX_LEVEL;
        if from >= max_level {
            tracing::info!(
                target: "session",
                identity_id = %identity_id,
                level = from,
                "identity already at maximum security level; skipping upgrade"
            );
            if allow_reconnect_without_upgrade {
                self.schedule_reconnect();
            }
            return IdentityUpgradeStart::AlreadyMaxLevel;
        }
        let to = (from + IDENTITY_STEP).min(max_level);
        let (signal, generation) = self.reconnect.begin_identity_upgrade(
            identity_id.clone(),
            to,
            retry_target,
            allow_reconnect_without_upgrade,
        );
        tracing::info!(
            target: "session",
            identity_id = %identity_id,
            from,
            to,
            generation,
            "identity upgrade started"
        );
        self.emit(SessionEvent::IdentityUpgrade {
            identity_id: identity_id.clone(),
            from,
            to,
        });

        let commands = self.commands.clone();
        let worker_identity_id = identity_id.clone();
        let spawn = std::thread::Builder::new()
            .name("identity-upgrade".into())
            .spawn(move || {
                let started = Instant::now();
                // 后台线程只做 PoW 计算，绝不直接写盘；结果回交 Actor 独占校验代次并串行落盘。
                let result = (|| -> Result<tsclient_rs::Identity, String> {
                    let runtime = tokio::runtime::Builder::new_current_thread()
                        .enable_all()
                        .build()
                        .map_err(|err| err.to_string())?;
                    let target = u32::try_from(to).map_err(|err| err.to_string())?;
                    runtime.block_on(async move {
                        identity
                            .upgrade_to_level(target, Some(&signal))
                            .await
                            .map_err(|err| err.to_string())
                    })
                })();
                let (upgraded, error) = match result {
                    Ok(upgraded) => {
                        tracing::info!(
                            target: "session",
                            identity_id = %worker_identity_id,
                            level = upgraded.security_level(),
                            elapsed_ms = started.elapsed().as_millis() as u64,
                            "identity upgrade calculation finished"
                        );
                        (Some(upgraded), None)
                    }
                    Err(err) => (None, Some(err)),
                };
                let _ = commands.send(SessionCommand::IdentityUpgradeFinished {
                    generation,
                    identity_id: worker_identity_id,
                    upgraded,
                    error,
                });
            });
        if let Err(err) = spawn {
            self.reconnect.abort_identity_upgrade_start();
            self.hydration.update(|snap| {
                snap.identity_upgrade_target = None;
                snap.identity_upgrade_identity_id = None;
            });
            crate::log_warn!(error = err.to_string(); "failed to start identity upgrade thread");
            self.emit(SessionEvent::Failed {
                message: crate::notices::SESSION_IDENTITY_THREAD_FAILED.into(),
            });
            if allow_reconnect_without_upgrade {
                self.schedule_reconnect();
            } else if matches!(self.state, SessionState::Reconnecting { .. }) {
                self.abandon_reconnect_to_disconnected();
            }
            return IdentityUpgradeStart::FailedToStart;
        }
        IdentityUpgradeStart::Started
    }

    pub(super) fn schedule_reconnect(&mut self) {
        match self.reconnect.plan_reconnect() {
            ReconnectPlan::Skip => {}
            ReconnectPlan::Exhausted => {
                tracing::warn!(
                    target: "session",
                    server_id = ?self.active_server_id,
                    limit = STARTUP_RECONNECT_LIMIT,
                    "startup reconnect limit reached; giving up"
                );
                self.active_server_id = None;
                self.active_connection_identity_id = None;
                self.clear_recent_messages();
                self.set_state(SessionState::Disconnected);
                self.emit(SessionEvent::Failed {
                    message: crate::notices::SESSION_RECONNECT_EXHAUSTED.into(),
                });
            }
            ReconnectPlan::Schedule {
                attempt,
                delay,
                generation,
            } => {
                if self.active_server_id.is_none() {
                    self.active_server_id = self.reconnect.last_target_id().map(str::to_string);
                }
                if self.active_connection_identity_id.is_none() {
                    self.active_connection_identity_id =
                        self.reconnect.last_target_identity_id().map(str::to_string);
                }
                tracing::info!(
                    target: "session",
                    server_id = ?self.active_server_id,
                    identity_id = ?self.active_connection_identity_id,
                    attempt,
                    delay_ms = delay.as_millis() as u64,
                    "reconnect scheduled"
                );
                self.set_state(SessionState::Reconnecting {
                    attempt,
                    delay_ms: delay.as_millis() as u64,
                });

                let commands = self.commands.clone();
                let abort_generation = self.connect_abort.current_generation();
                tokio::spawn(async move {
                    tokio::time::sleep(delay).await;
                    let _ = commands.send(SessionCommand::RetryConnect {
                        generation,
                        abort_generation,
                    });
                });
            }
        }
    }
    pub(super) async fn teardown(&mut self) {
        self.stop_mic_test_for_teardown();
        self.reconnect.reset_on_disconnect();
        self.invalidate_handlers();
        self.active_server_id = None;
        self.active_connection_identity_id = None;
        self.clear_recent_messages();
        if let Some(client) = self.client.take() {
            tracing::info!(target: "session", "tearing down active connection");
            match tokio::time::timeout(DISCONNECT_TIMEOUT, client.disconnect()).await {
                Ok(Ok(())) => {}
                Ok(Err(err)) => tracing::warn!(
                    target: "session",
                    error = %err,
                    "client disconnect failed during teardown"
                ),
                Err(_) => tracing::warn!(
                    target: "session",
                    timeout_s = DISCONNECT_TIMEOUT.as_secs(),
                    "client disconnect timed out during teardown"
                ),
            }
        }
        self.stop_voice();
        self.current_codec = VOICE_CODEC;
        self.set_state(SessionState::Disconnected);
    }
    pub(super) fn invalidate_handlers(&mut self) {
        self.media.reset_on_disconnect();
        self.audio_since = Instant::now();
        // 旧连接的电平立即作废；测试麦克风仍在进行时改用测试代次继续推送。
        self.apply_level_scope(self.mic_test_level_scope());
        self.transfer_target = None;
        self.network_monitor = None;
        self.last_network_sample_error = None;
        self.last_connection_info_query = None;
        self.connection_info_denied = false;
        self.last_directory_sync = None;
        self.clear_dm_typing();
        self.current_codec_quality = None;
        self.reset_adaptive_fec();
        self.clear_priority_speakers();
        self.channel_roster_channel_id = 0;
        self.channel_peers_snapshot.clear();
        self.last_member_audio_map.clear();
        self.open_protocol.reset(Instant::now());
        self.open_protocol_flood_halted = false;
        self.voice_report.reset();
        self.power.reset_on_disconnect();
        self.directory.reset_on_disconnect();
        self.self_uid = None;
        self.streams
            .reset_on_disconnect(StreamEndReason::Disconnected, &self.events);
        self.connection_epoch = self.connection_epoch.wrapping_add(1);
        self.epoch.store(self.connection_epoch, Ordering::SeqCst);
        let _ = self.disconnect_tx.send(self.connection_epoch);
    }

    pub(super) async fn send_client_nickname_update(
        &self,
        trimmed: &str,
    ) -> Result<(), SessionError> {
        let client = self
            .client
            .as_ref()
            .cloned()
            .ok_or(SessionError::NotConnected)?;
        let props = tsclient_rs::ClientUpdateProperties {
            nickname: Some(trimmed.to_owned()),
            ..Default::default()
        };
        let result = match tsclient_rs::update_client(&*client, &props, None).await {
            Ok(()) => Ok(()),
            Err(tsclient_rs::Error::ServerError { code: 0, .. }) => Ok(()),
            Err(err) => Err(err),
        };
        if let Err(err) = result {
            let error_detail = format_protocol_error_for_log(&err);
            tracing::warn!(
                target: "session",
                error = %error_detail,
                "failed to update client nickname"
            );
            if err.is_server_error_code(tsclient_rs::ErrorCode::ParameterInvalidSize) {
                return Err(SessionError::InvalidParameterSize);
            }
            return Err(protocol_error(err));
        }
        Ok(())
    }

    pub(super) fn apply_local_self_nickname_update(&mut self, trimmed: &str) {
        if let Some(id) = self.self_client_id {
            let mut row = self
                .directory
                .known_client_row(id)
                .unwrap_or_else(|| ClientView {
                    id,
                    uid: self.self_uid.clone().unwrap_or_default(),
                    channel_id: self.self_channel_id,
                    ..ClientView::default()
                });
            row.nickname = trimmed.to_owned();
            self.enrich_client(&mut row);
            self.directory.update_existing_client(row.clone());
            self.emit_ui_directory_event(SessionEvent::ClientUpdated(row));
        }
    }

    pub(in crate::actor) async fn update_nickname(
        &mut self,
        nickname: String,
    ) -> Result<(), SessionError> {
        let trimmed = match server::validate_client_nickname(&nickname) {
            Ok(valid) => valid,
            Err(err) => {
                tracing::warn!(
                    target: "session",
                    code = "1541",
                    error = %err,
                    "nickname update rejected: invalid length"
                );
                return Err(SessionError::InvalidParameterSize);
            }
        };
        self.send_client_nickname_update(trimmed).await?;
        self.reconnect.update_last_nickname(trimmed);
        self.apply_local_self_nickname_update(trimmed);

        if let Some(identity_id) = self.active_connection_identity_id.clone()
            && !self.identities.is_locked()
            && self.identities.contains(&identity_id)
        {
            match self.identities.rename_identity(&identity_id, trimmed) {
                Ok(_) => {
                    if self.identities.active_identity_id() == identity_id {
                        self.mirror_active_nickname_to_settings(trimmed);
                    }
                    self.emit(SessionEvent::Identities(self.identities.view()));
                }
                Err(err) => {
                    tracing::warn!(
                        target: "session",
                        identity_id = %identity_id,
                        error = %err,
                        "online nickname updated on server but failed to persist to identity store"
                    );
                }
            }
        }
        tracing::info!(
            target: "session",
            identity_id = ?self.active_connection_identity_id,
            "online client nickname updated"
        );
        Ok(())
    }
}

pub(super) fn reconnect_delay(attempt: u32) -> Duration {
    match attempt {
        1 => Duration::from_secs(1),
        2 => Duration::from_secs(2),
        3 => Duration::from_secs(4),
        4 => Duration::from_secs(15),
        5 => Duration::from_secs(30),
        6 => Duration::from_secs(60),
        7 => Duration::from_secs(120),
        _ => Duration::from_secs(300),
    }
}
pub(super) fn validate_port(port: u16) -> Result<(), SessionError> {
    if port >= 1 {
        Ok(())
    } else {
        Err(SessionError::Transfer(format!(
            "server sent an invalid port: {port}"
        )))
    }
}

pub(super) fn accept_voice_session(latest: &AtomicU64, session: u64) -> bool {
    latest.fetch_max(session, Ordering::Relaxed) <= session
}
