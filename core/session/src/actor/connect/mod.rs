//! 连接生命周期、重连状态机与身份等级自动升级。

mod handlers;
mod profiles;
#[cfg(test)]
mod tests;

use super::*;
use handlers::register_handlers;
pub(super) use profiles::build_effective_connect_profile;

const CONNECT_TIMEOUT: Duration = Duration::from_secs(8);
const WELCOME_VIEW_TIMEOUT: Duration = Duration::from_secs(5);
const DISCONNECT_TIMEOUT: Duration = Duration::from_secs(5);
/// 连续握手超时达到这个次数就尝试提升身份等级。
const IDENTITY_TIMEOUTS_BEFORE_UPGRADE: u32 = 3;
const IDENTITY_STEP: i32 = 5;
const IDENTITY_MAX_LEVEL: i32 = 29;
/// 首轮成功会话前最多重试次数；成功连上过之后不限次。
const STARTUP_RECONNECT_LIMIT: u32 = 5;

#[derive(Clone)]
pub(super) struct ConnectTarget {
    pub(super) id: String,
    pub(super) nickname: String,
    pub(super) server_password_override: Option<String>,
    pub(super) default_channel_password_override: Option<String>,
    pub(super) skip_default_channel: bool,
}

impl std::fmt::Debug for ConnectTarget {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("ConnectTarget")
            .field("id", &self.id)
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
        Self {
            id: id.into(),
            nickname: nickname.into(),
            server_password_override: None,
            default_channel_password_override: None,
            skip_default_channel: false,
        }
    }

    pub(super) fn from_auth(
        id: impl Into<String>,
        nickname: impl Into<String>,
        options: &crate::ConnectAuthOptions,
    ) -> Self {
        Self {
            id: id.into(),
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
    Succeeded,
    Failed,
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
    identity_upgrade_target: Option<i32>,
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
            identity_upgrade_target: None,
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
        self.identity_upgrade_target = None;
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
        (self.generation == generation)
            .then(|| self.last_target.clone())
            .flatten()
    }

    #[cfg(test)]
    pub(super) fn on_connected(&mut self, id: &str, nickname: &str) {
        self.on_connected_with_auth(id, nickname, &crate::ConnectAuthOptions::default());
    }

    pub(super) fn on_connected_with_auth(
        &mut self,
        id: &str,
        nickname: &str,
        auth: &crate::ConnectAuthOptions,
    ) {
        self.last_target = Some(ConnectTarget::from_auth(id, nickname, auth));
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
        let retry = !err.is_server_error_code(tsclient_rs::ErrorCode::PrivilegeKeyInvalid)
            && tsclient_rs::default_should_retry(err);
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
        self.identity_upgrade_target = None;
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

    pub(super) fn begin_identity_upgrade(
        &mut self,
        to: i32,
        retry_target: Option<ConnectTarget>,
    ) -> (Arc<AbortSignal>, u64) {
        let signal = Arc::new(AbortSignal::new());
        self.identity_upgrade = Some(Arc::clone(&signal));
        self.identity_upgrading = true;
        self.identity_upgrade_target = Some(to);
        self.upgrade_retry_target = retry_target;
        (signal, self.generation)
    }

    pub(super) fn abort_identity_upgrade_start(&mut self) {
        self.identity_upgrading = false;
        self.identity_upgrade_target = None;
        self.upgrade_retry_target = None;
        self.identity_upgrade = None;
    }

    pub(super) fn cancel_identity_upgrade(&mut self) {
        tracing::info!(
            target: "session",
            upgrading = self.identity_upgrading,
            to = ?self.identity_upgrade_target,
            "identity upgrade cancel requested"
        );
        self.identity_upgrade_target = None;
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
        self.identity_upgrading = false;
        self.identity_upgrade_target = None;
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
        if succeeded {
            self.consecutive_timeouts = 0;
            self.reconnect_attempt = 0;
            if let Some(target) = retry_target {
                self.last_target = Some(target);
            }
            IdentityUpgradeFinish::Succeeded
        } else {
            IdentityUpgradeFinish::Failed
        }
    }

    pub(super) fn last_target_id(&self) -> Option<&str> {
        self.last_target.as_ref().map(|target| target.id.as_str())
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
}

impl Actor {
    pub(super) async fn connect(
        &mut self,
        id: &str,
        nickname: &str,
        options: crate::ConnectAuthOptions,
        reconnecting: bool,
    ) -> Result<(), SessionError> {
        if self.client.is_some() {
            return Err(SessionError::Protocol("already connected".into()));
        }

        let profile = match self.registry.require(id) {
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
                    self.emit(SessionEvent::Denied {
                        message: crate::notices::SESSION_CONNECT_DENIED.into(),
                    });
                    self.schedule_reconnect();
                }
                return Err(err.into());
            }
        };

        let effective_profile = build_effective_connect_profile(&profile, &options, reconnecting);

        let identity = match store::load_identity(&identity_path(&self.store_path)).await {
            Ok(identity) => identity,
            Err(err) => {
                self.reconnect.on_connect_prepare_failed();
                tracing::warn!(
                    target: "session",
                    server_id = %id,
                    reconnecting,
                    error = %err,
                    "connect aborted: failed to load identity"
                );
                return Err(SessionError::Protocol(err));
            }
        };

        let resolved = match proto::resolve_target(&effective_profile, &self.dns_resolver).await {
            Ok(resolved) => resolved,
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
                    if matches!(err, ConnectError::Address(_) | ConnectError::Blocked { .. }) {
                        self.emit(SessionEvent::Denied {
                            message: crate::notices::SESSION_CONNECT_DENIED.into(),
                        });
                    } else {
                        self.emit(SessionEvent::Failed {
                            message: crate::notices::SESSION_CONNECT_FAILED.into(),
                        });
                    }
                    self.schedule_reconnect();
                }
                return Err(err.into());
            }
        };
        if resolved.via_srv {
            self.emit(SessionEvent::Log {
                level: "info".into(),
                message: format!(
                    "SRV {}:{} -> {}:{} ({})",
                    effective_profile.host,
                    effective_profile.port,
                    resolved.target.host,
                    resolved.target.port,
                    resolved.addr
                ),
            });
        } else if !server::is_ip_literal(&resolved.target.host) {
            self.emit(SessionEvent::Log {
                level: "info".into(),
                message: format!(
                    "DNS {}:{} -> {}",
                    resolved.target.host, resolved.target.port, resolved.addr
                ),
            });
        }
        let mut client = match proto::client(
            identity,
            &effective_profile,
            &resolved,
            nickname,
            Arc::clone(&self.logger),
        ) {
            Ok(client) => client,
            Err(err) => {
                self.reconnect.on_connect_prepare_failed();
                self.emit(SessionEvent::Log {
                    level: "warn".into(),
                    message: format!(
                        "connect prepare failed: target={}:{} via_srv={} reconnecting={reconnecting} error={err}",
                        resolved.target.host, resolved.target.port, resolved.via_srv
                    ),
                });
                if reconnecting {
                    if matches!(err, ConnectError::Address(_) | ConnectError::Blocked { .. }) {
                        self.emit(SessionEvent::Denied {
                            message: crate::notices::SESSION_CONNECT_DENIED.into(),
                        });
                    } else {
                        self.emit(SessionEvent::Failed {
                            message: crate::notices::SESSION_CONNECT_FAILED.into(),
                        });
                    }
                    self.schedule_reconnect();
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
        if !reconnecting {
            self.clear_recent_messages();
            self.active_server_id = Some(profile.id.clone());
            self.set_state(SessionState::Connecting);
        }

        tracing::info!(
            target: "session",
            server_id = %profile.id,
            host = %effective_profile.host,
            port = effective_profile.port,
            reconnecting,
            epoch = self.connection_epoch,
            "connecting to server"
        );
        let outcome = tokio::time::timeout(CONNECT_TIMEOUT, client.connect()).await;

        match outcome {
            Ok(Ok(())) => {
                let client_id = client.client_id();
                let channel_id = client.channel_id();
                let client_uid = client.uid();
                let capabilities = client.server_capabilities();
                self.client = Some(Arc::new(client));
                self.network_monitor = Some(crate::network::NetworkMonitor::new());
                self.transfer_target = Some(ServerTarget {
                    host: resolved.addr.ip().to_string(),
                    port: resolved.addr.port(),
                });
                self.self_client_id = Some(client_id);
                self.open_protocol.set_self_client_id(Some(client_id));
                self.self_channel_id = channel_id;
                self.media.record_channel_password(
                    channel_id,
                    effective_profile.default_channel_password.as_deref(),
                );
                self.active_server_id = Some(profile.id.clone());
                self.finalize_connected_profile_secrets(id, &options, reconnecting);
                self.reconnect
                    .on_connected_with_auth(id, nickname, &options);
                self.self_uid = (!client_uid.is_empty()).then_some(client_uid);
                self.voice_report.reset();
                self.voice_report
                    .mark_dirty(DIRTY_ALL, ReportInstant::now());
                self.set_state(SessionState::Connected {
                    client_id,
                    channel_id,
                });
                tracing::info!(
                    target: "session",
                    server_id = %profile.id,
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
                    match tokio::time::timeout(WELCOME_VIEW_TIMEOUT, client.wait_view_ready(None))
                        .await
                    {
                        Ok(Ok(())) => {}
                        Ok(Err(err)) => {
                            self.emit(SessionEvent::Log {
                                level: "warn".into(),
                                message: format!(
                                    "view failed to become ready after connect: {err}"
                                ),
                            });
                        }
                        Err(_) => {
                            self.emit(SessionEvent::Log {
                                level: "warn".into(),
                                message: format!(
                                    "timed out waiting {}s for initial channel view",
                                    WELCOME_VIEW_TIMEOUT.as_secs()
                                ),
                            });
                        }
                    }
                    if let Some(me) = client.self_client() {
                        if let Some(ref groups) = me.server_groups {
                            self.directory.set_self_server_groups(groups);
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
                    let mut info = client.server_info();
                    let need_fetch = info
                        .as_ref()
                        .is_none_or(|i| i.icon_id.is_none() || i.welcome_message.is_empty());
                    if need_fetch && let Ok(fetched) = client.get_server_info().await {
                        info = Some(fetched);
                    }
                    let icon_id = info.as_ref().and_then(|i| i.icon_id);
                    if !reconnecting && let Some(info) = info.as_ref() {
                        welcome_message = Self::build_welcome_message(
                            &profile,
                            &info.welcome_message,
                            now_millis(),
                        );
                    }
                    self.sync_server_icon(profile.id.clone(), icon_id);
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
                self.invalidate_handlers();
                if let Err(disconnect_err) = client.disconnect().await {
                    tracing::warn!(
                        target: "session",
                        server_id = %id,
                        error = %disconnect_err,
                        "failed to close client after connect failure"
                    );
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
                }
                self.emit(SessionEvent::Log {
                    level: "warn".into(),
                    message: format!(
                        "connect failed: target={}:{} addr={} via_srv={} reconnecting={reconnecting} should_retry={should_retry} error={err}",
                        resolved.target.host, resolved.target.port, resolved.addr, resolved.via_srv
                    ),
                });
                if !should_retry {
                    self.active_server_id = None;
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
                    } else if err.is_server_error_code(tsclient_rs::ErrorCode::ConnectFailedBanned)
                    {
                        self.emit(SessionEvent::Kicked {
                            kind: crate::KickKind::Ban,
                            invoker_name: String::new(),
                            reason: String::new(),
                            ban_duration_ms: None,
                        });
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
                    self.clear_recent_messages();
                    self.set_state(SessionState::Disconnected);
                } else {
                    self.emit(SessionEvent::Failed {
                        message: crate::notices::SESSION_CONNECT_FAILED.into(),
                    });
                    self.schedule_reconnect();
                }
                Err(protocol_error(err))
            }
            Err(_) => {
                self.invalidate_handlers();
                if let Err(disconnect_err) = client.disconnect().await {
                    tracing::warn!(
                        target: "session",
                        server_id = %id,
                        error = %disconnect_err,
                        "failed to close client after connect timeout"
                    );
                }
                let should_upgrade_identity = self.reconnect.on_connect_timeout(id);
                self.emit(SessionEvent::Log {
                    level: "warn".into(),
                    message: format!(
                        "connect timed out ({}s): target={}:{} addr={} via_srv={} reconnecting={reconnecting}",
                        CONNECT_TIMEOUT.as_secs(),
                        resolved.target.host,
                        resolved.target.port,
                        resolved.addr,
                        resolved.via_srv
                    ),
                });
                if !reconnecting {
                    self.active_server_id = None;
                    self.clear_recent_messages();
                    self.set_state(SessionState::Disconnected);
                } else {
                    self.emit(SessionEvent::Failed {
                        message: crate::notices::SESSION_CONNECT_TIMEOUT.into(),
                    });
                }
                if should_upgrade_identity {
                    self.start_identity_upgrade(Some(ConnectTarget::from_auth(
                        id, nickname, &options,
                    )))
                    .await;
                } else if reconnecting {
                    self.schedule_reconnect();
                }
                Err(SessionError::Timeout)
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
            self.self_client_id = None;
            self.self_channel_id = 0;
            self.stop_voice();
            self.set_state(SessionState::Disconnected);
            return Ok(());
        };
        self.sync_voice_gate();
        let outcome = tokio::time::timeout(DISCONNECT_TIMEOUT, client.disconnect()).await;
        self.active_server_id = None;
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
            self.clear_recent_messages();
            self.set_state(SessionState::Disconnected);
        }
        self.emit(SessionEvent::Failed {
            message: notice.into(),
        });
    }

    pub(super) async fn start_identity_upgrade(&mut self, retry_target: Option<ConnectTarget>) {
        if self.reconnect.is_identity_upgrading() {
            return;
        }
        let path = identity_path(&self.store_path);
        let identity = match store::load_identity(&path).await {
            Ok(identity) => identity,
            Err(err) => {
                crate::log_warn!(error = err.to_string(); "failed to read identity");
                self.emit(SessionEvent::Failed {
                    message: crate::notices::SESSION_IDENTITY_READ_FAILED.into(),
                });
                self.schedule_reconnect();
                return;
            }
        };
        let from = identity.security_level();
        if from >= IDENTITY_MAX_LEVEL {
            tracing::info!(
                target: "session",
                level = from,
                "identity already at maximum security level; skipping upgrade"
            );
            self.schedule_reconnect();
            return;
        }
        let to = (from + IDENTITY_STEP).min(IDENTITY_MAX_LEVEL);
        let (signal, generation) = self.reconnect.begin_identity_upgrade(to, retry_target);
        tracing::info!(
            target: "session",
            from,
            to,
            generation,
            "identity upgrade started"
        );
        self.emit(SessionEvent::IdentityUpgrade { from, to });

        let commands = self.commands.clone();
        let spawn = std::thread::Builder::new()
            .name("identity-upgrade".into())
            .spawn(move || {
                let started = Instant::now();
                let result = (|| -> Result<i32, String> {
                    let runtime = tokio::runtime::Builder::new_current_thread()
                        .enable_all()
                        .build()
                        .map_err(|err| err.to_string())?;
                    runtime.block_on(async move {
                        let mut identity = identity;
                        identity
                            .upgrade_to_level(to, Some(&signal))
                            .await
                            .map_err(|err| err.to_string())?;
                        store::save_identity_atomic(&path, &identity).await?;
                        Ok(identity.security_level())
                    })
                })();
                let (level, error) = match result {
                    Ok(level) => {
                        tracing::info!(
                            target: "session",
                            level,
                            elapsed_ms = started.elapsed().as_millis() as u64,
                            "identity upgrade finished"
                        );
                        (Some(level), None)
                    }
                    Err(err) => (None, Some(err)),
                };
                let _ = commands.send(SessionCommand::IdentityUpgradeFinished {
                    generation,
                    level,
                    error,
                });
            });
        if let Err(err) = spawn {
            self.reconnect.abort_identity_upgrade_start();
            crate::log_warn!(error = err.to_string(); "failed to start identity upgrade thread");
            self.emit(SessionEvent::Failed {
                message: crate::notices::SESSION_IDENTITY_THREAD_FAILED.into(),
            });
            self.schedule_reconnect();
        }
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
                tracing::info!(
                    target: "session",
                    server_id = ?self.active_server_id,
                    attempt,
                    delay_ms = delay.as_millis() as u64,
                    "reconnect scheduled"
                );
                self.set_state(SessionState::Reconnecting {
                    attempt,
                    delay_ms: delay.as_millis() as u64,
                });

                let commands = self.commands.clone();
                tokio::spawn(async move {
                    tokio::time::sleep(delay).await;
                    let _ = commands.send(SessionCommand::RetryConnect { generation });
                });
            }
        }
    }
    pub(super) async fn teardown(&mut self) {
        self.stop_mic_test_for_teardown();
        self.reconnect.reset_on_disconnect();
        self.invalidate_handlers();
        self.active_server_id = None;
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

    pub(in crate::actor) async fn update_nickname(
        &mut self,
        nickname: String,
    ) -> Result<(), SessionError> {
        let trimmed = nickname.trim();
        if trimmed.is_empty() {
            return Err(SessionError::Protocol("nickname must not be empty".into()));
        }
        let client = self
            .client
            .as_ref()
            .cloned()
            .ok_or(SessionError::NotConnected)?;
        let props = tsclient_rs::ClientUpdateProperties {
            nickname: Some(trimmed.to_owned()),
            ..Default::default()
        };
        let result = match tsclient_rs::update_client(&client, &props).await {
            Ok(()) => Ok(()),
            Err(tsclient_rs::Error::ServerError { ref id, .. }) if id == "0" => Ok(()),
            Err(err) => Err(err),
        };
        if let Err(err) = result {
            tracing::warn!(
                target: "session",
                error = %err,
                "failed to update client nickname"
            );
            return Err(SessionError::Protocol(err.to_string()));
        }
        self.reconnect.update_last_nickname(trimmed);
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
pub(super) fn validate_port(port: i32) -> Result<(), SessionError> {
    if (1..=u16::MAX as i32).contains(&port) {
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
