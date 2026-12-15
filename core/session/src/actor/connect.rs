use super::*;

const CONNECT_TIMEOUT: Duration = Duration::from_secs(8);
const WELCOME_VIEW_TIMEOUT: Duration = Duration::from_secs(5);
const DISCONNECT_TIMEOUT: Duration = Duration::from_secs(5);
/// 连续握手超时达到这个次数就尝试提升身份等级。
const IDENTITY_TIMEOUTS_BEFORE_UPGRADE: u32 = 3;
const IDENTITY_STEP: i32 = 5;
const IDENTITY_MAX_LEVEL: i32 = 29;
/// 首轮成功会话前最多重试次数；成功连上过之后不限次。
const STARTUP_RECONNECT_LIMIT: u32 = 5;

#[derive(Debug, Clone)]
pub(super) struct ConnectTarget {
    pub(super) id: String,
    pub(super) nickname: String,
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

    pub(super) fn on_connected(&mut self, id: &str, nickname: &str) {
        self.last_target = Some(ConnectTarget {
            id: id.to_string(),
            nickname: nickname.to_string(),
        });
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
        let retry = tsclient_rs::default_should_retry(err);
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
}

impl Actor {
    pub(super) async fn register(
        &mut self,
        label: String,
        address: String,
    ) -> Result<ServerProfile, SessionError> {
        let mut registry = self.registry.clone();
        let profile = registry.register(&label, &address)?;
        SettingsManager::update(|settings| {
            settings.network.servers = registry.profiles().to_vec();
        })
        .map_err(SessionError::Storage)?;
        self.registry = registry;
        self.emit(SessionEvent::Servers(self.registry.profiles().to_vec()));
        Ok(profile)
    }

    pub(super) async fn remove(&mut self, id: String) -> Result<(), SessionError> {
        let mut registry = self.registry.clone();
        if !registry.remove(&id) {
            return Err(ServerError::NotRegistered(id).into());
        }
        SettingsManager::update(|settings| {
            settings.network.servers = registry.profiles().to_vec();
        })
        .map_err(SessionError::Storage)?;
        self.registry = registry;
        self.emit(SessionEvent::Servers(self.registry.profiles().to_vec()));
        if self.media.remove_server(&self.store_path, &id) {
            self.emit(SessionEvent::ServerIconUpdated {
                server_id: id,
                bytes: None,
            });
        }
        Ok(())
    }

    pub(super) fn update_server(
        &mut self,
        id: String,
        label: String,
        address: String,
    ) -> Result<ServerProfile, SessionError> {
        let mut registry = self.registry.clone();
        let profile = registry.update(&id, &label, &address)?;
        if profile.id != id
            && self.active_server_id.as_deref() == Some(&id)
            && !matches!(self.state, SessionState::Disconnected)
        {
            return Err(SessionError::Protocol(
                "disconnect before changing the server address".into(),
            ));
        }
        SettingsManager::update(|settings| {
            settings.network.servers = registry.profiles().to_vec();
        })
        .map_err(SessionError::Storage)?;
        self.registry = registry;
        self.emit(SessionEvent::Servers(self.registry.profiles().to_vec()));
        if profile.id != id
            && let Some(bytes) = self.media.move_server(&self.store_path, &id, &profile.id)
        {
            self.emit(SessionEvent::ServerIconUpdated {
                server_id: id,
                bytes: None,
            });
            self.emit(SessionEvent::ServerIconUpdated {
                server_id: profile.id.clone(),
                bytes: Some(bytes),
            });
        }
        Ok(profile)
    }

    pub(super) async fn connect(
        &mut self,
        id: &str,
        nickname: &str,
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

        let identity = match store::load_identity(&identity_path(&self.store_path)).await {
            Ok(identity) => identity,
            Err(err) => {
                self.reconnect.on_connect_prepare_failed();
                return Err(SessionError::Protocol(err));
            }
        };

        let resolved = match proto::resolve_target(&profile, &self.dns_resolver).await {
            Ok(resolved) => resolved,
            Err(err) => {
                self.reconnect.on_connect_prepare_failed();
                self.emit(SessionEvent::Log {
                    level: "warn".into(),
                    message: format!(
                        "connect prepare failed: host={}:{} reconnecting={reconnecting} error={err}",
                        profile.host, profile.port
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
                    profile.host,
                    profile.port,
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
            &profile,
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

        let outcome = tokio::time::timeout(CONNECT_TIMEOUT, client.connect()).await;

        match outcome {
            Ok(Ok(())) => {
                let client_id = client.client_id();
                let channel_id = client.channel_id();
                let client_uid = client.uid();
                self.client = Some(Arc::new(client));
                self.network_monitor = Some(crate::network::NetworkMonitor::new());
                self.transfer_target = Some(ServerTarget {
                    host: resolved.addr.ip().to_string(),
                    port: resolved.addr.port(),
                });
                self.self_client_id = Some(client_id);
                self.open_protocol.set_self_client_id(Some(client_id));
                self.self_channel_id = channel_id;
                self.active_server_id = Some(profile.id.clone());
                self.reconnect.on_connected(id, nickname);
                self.self_uid = (!client_uid.is_empty()).then_some(client_uid);
                self.voice_report.reset();
                self.voice_report
                    .mark_dirty(DIRTY_ALL, ReportInstant::now());
                self.set_state(SessionState::Connected {
                    client_id,
                    channel_id,
                });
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
                // 服务器端自己的标志在（重）连后是重置过的，将本地权威语音状态上报。
                self.request_state_update().await;
                self.emit_voice_state();
                self.emit_history(reconnecting).await;
                if let Some(mut welcome) = welcome_message {
                    welcome.seq = self.alloc_message_seq();
                    self.push_recent_message(welcome.clone());
                    self.emit(SessionEvent::TextMessage(welcome));
                }
                Ok(())
            }
            Ok(Err(err)) => {
                self.invalidate_handlers();
                let _ = client.disconnect().await;
                let should_retry = self.reconnect.on_connect_failed(&err);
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
                let _ = client.disconnect().await;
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
                    self.start_identity_upgrade(Some(ConnectTarget {
                        id: id.to_string(),
                        nickname: nickname.to_string(),
                    }))
                    .await;
                } else if reconnecting {
                    self.schedule_reconnect();
                }
                Err(SessionError::Timeout)
            }
        }
    }

    pub(super) async fn disconnect(&mut self) -> Result<(), SessionError> {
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
        self.stop_voice();
        self.set_state(SessionState::Disconnected);
        match outcome {
            Ok(Ok(())) => Ok(()),
            Ok(Err(err)) => Err(SessionError::Protocol(err.to_string())),
            Err(_) => Err(SessionError::Timeout),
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
            self.schedule_reconnect();
            return;
        }
        let to = (from + IDENTITY_STEP).min(IDENTITY_MAX_LEVEL);
        let (signal, generation) = self.reconnect.begin_identity_upgrade(to, retry_target);
        self.emit(SessionEvent::IdentityUpgrade { from, to });

        let commands = self.commands.clone();
        let spawn = std::thread::Builder::new()
            .name("identity-upgrade".into())
            .spawn(move || {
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
                    Ok(level) => (Some(level), None),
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
            let _ = tokio::time::timeout(DISCONNECT_TIMEOUT, client.disconnect()).await;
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
        self.current_codec_quality = None;
        self.reset_adaptive_fec();
        self.clear_priority_speakers();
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
/// 每类事件只注册一个处理器：tsclient-rs 会为每个处理器、每个包 spawn 一个任务。
fn register_handlers(
    client: &Client,
    events: broadcast::Sender<SessionEvent>,
    signals: mpsc::UnboundedSender<SessionSignal>,
    voice: audio::engine::IncomingVoiceSender,
    epoch: u64,
    current: Arc<AtomicU64>,
) {
    let channel = signals.clone();
    let live = Arc::clone(&current);
    client.on_text_message(Arc::new(move |event: ProtocolEvent| {
        if live.load(Ordering::Relaxed) != epoch {
            return;
        }
        if let ProtocolEvent::TextMessage(message) = event {
            let _ = channel.send(SessionSignal::TextMessage {
                epoch,
                message: TextMessageView {
                    seq: 0,
                    from: message.invoker_name,
                    from_uid: message.invoker_uid,
                    from_id: message.invoker_id,
                    message: crate::text_format::bbcode_to_markdown(&message.message),
                    target_mode: message.target_mode,
                    target_id: message.target_id,
                    peer_uid: String::new(),
                    from_self: false,
                    at: now_millis(),
                },
            });
        }
    }));

    let channel = signals.clone();
    let live = Arc::clone(&current);
    client.on_own_permissions_changed(Arc::new(move |_| {
        if live.load(Ordering::Relaxed) == epoch {
            let _ = channel.send(SessionSignal::AccessChanged { epoch });
        }
    }));

    let channel = events.clone();
    let live = Arc::clone(&current);
    client.on_poked(Arc::new(move |event: ProtocolEvent| {
        if live.load(Ordering::Relaxed) != epoch {
            return;
        }
        if let ProtocolEvent::Poked(poke) = event {
            emit(
                &channel,
                SessionEvent::Poked {
                    from: poke.invoker_name,
                    message: poke.message,
                },
            );
        }
    }));

    let channel = signals.clone();
    let live = Arc::clone(&current);
    client.on_client_enter(Arc::new(move |event: ProtocolEvent| {
        if live.load(Ordering::Relaxed) != epoch {
            return;
        }
        if let ProtocolEvent::ClientEnter(ev) = event {
            let avatar_hash = ev.client.avatar_hash.clone();
            let _ = channel.send(SessionSignal::ClientJoined {
                epoch,
                client: ClientView::from(ev.client),
                avatar_hash,
            });
        }
    }));

    let channel = signals.clone();
    let live = Arc::clone(&current);
    client.on_plugin_command(Arc::new(move |event: ProtocolEvent| {
        if live.load(Ordering::Relaxed) != epoch {
            return;
        }
        if let ProtocolEvent::PluginCommand(event) = event {
            let _ = channel.send(SessionSignal::PluginCommand { epoch, event });
        }
    }));

    let left = signals.clone();
    let live = Arc::clone(&current);
    client.on_client_leave(Arc::new(move |event: ProtocolEvent| {
        if live.load(Ordering::Relaxed) != epoch {
            return;
        }
        if let ProtocolEvent::ClientLeave(ev) = event {
            let _ = left.send(SessionSignal::ClientLeft { epoch, id: ev.id });
        }
    }));

    let updated = signals.clone();
    let live = Arc::clone(&current);
    client.on_client_updated(Arc::new(move |event: ProtocolEvent| {
        if live.load(Ordering::Relaxed) != epoch {
            return;
        }
        if let ProtocolEvent::ClientUpdated(ev) = event {
            let _ = updated.send(SessionSignal::ClientUpdated { epoch, event: ev });
        }
    }));

    let moved = signals.clone();
    let live = Arc::clone(&current);
    client.on_client_moved(Arc::new(move |event: ProtocolEvent| {
        if live.load(Ordering::Relaxed) != epoch {
            return;
        }
        if let ProtocolEvent::ClientMoved(info) = event {
            let _ = moved.send(SessionSignal::ClientMoved {
                epoch,
                id: info.id,
                channel_id: info.target_channel_id,
            });
        }
    }));

    let channel = signals.clone();
    let live = Arc::clone(&current);
    client.on_view_ready(Arc::new(move |event: ProtocolEvent| {
        if live.load(Ordering::Relaxed) != epoch {
            return;
        }
        if let ProtocolEvent::ViewReady(ev) = event {
            let _ = channel.send(SessionSignal::ViewUpdated {
                epoch,
                revision: ev.revision,
            });
        }
    }));

    let channel = signals.clone();
    let live = Arc::clone(&current);
    client.on_view_changed(Arc::new(move |event: ProtocolEvent| {
        if live.load(Ordering::Relaxed) != epoch {
            return;
        }
        if let ProtocolEvent::ViewChanged(ev) = event {
            let _ = channel.send(SessionSignal::ViewUpdated {
                epoch,
                revision: ev.revision,
            });
        }
    }));

    let channel = signals.clone();
    let live = Arc::clone(&current);
    client.on_channel_unsubscribed(Arc::new(move |event: ProtocolEvent| {
        if live.load(Ordering::Relaxed) != epoch {
            return;
        }
        if let ProtocolEvent::ChannelUnsubscribed(ev) = event {
            let _ = channel.send(SessionSignal::ChannelUnsubscribed {
                epoch,
                channel_id: ev.channel_id,
            });
        }
    }));

    let channel = signals.clone();
    let live = Arc::clone(&current);
    client.on_server_info_updated(Arc::new(move |event: ProtocolEvent| {
        if live.load(Ordering::Relaxed) != epoch {
            return;
        }
        if let ProtocolEvent::ServerInfoUpdated(info) = event {
            let _ = channel.send(SessionSignal::ServerInfoUpdated {
                epoch,
                icon_id: info.icon_id,
            });
        }
    }));

    let live = Arc::clone(&current);
    client.on_connected(Arc::new(move |event: ProtocolEvent| {
        if live.load(Ordering::Relaxed) != epoch {
            return;
        }
        if let ProtocolEvent::Connected(ev) = event {
            tracing::debug!(
                target: "session",
                reconnected = ev.reconnected,
                "protocol connected"
            );
        }
    }));

    let channel = signals.clone();
    let live = Arc::clone(&current);
    client.on_disconnected(Arc::new(move |event: ProtocolEvent| {
        if live.load(Ordering::Relaxed) != epoch {
            return;
        }
        if let ProtocolEvent::Disconnected(ev) = event {
            let removed = match &ev.error {
                Some(tsclient_rs::Error::Removed(removed)) => Some(removed.clone()),
                _ => None,
            };
            let banned_connect = ev.error.as_ref().is_some_and(|e| {
                e.is_server_error_code(tsclient_rs::ErrorCode::ConnectFailedBanned)
            });
            let should_retry = ev
                .error
                .as_ref()
                .is_none_or(tsclient_rs::default_should_retry);
            tracing::debug!(
                target: "session",
                will_reconnect = ev.will_reconnect,
                should_retry,
                "protocol disconnected"
            );
            let message = ev
                .error
                .map(|err| err.to_string())
                .unwrap_or_else(|| "connection closed".to_string());
            let _ = channel.send(SessionSignal::Disconnected {
                epoch,
                message,
                removed,
                banned_connect,
                should_retry,
            });
        }
    }));

    let channel = signals.clone();
    let live = Arc::clone(&current);
    client.on_kicked(Arc::new(move |event: ProtocolEvent| {
        if live.load(Ordering::Relaxed) != epoch {
            return;
        }
        if let ProtocolEvent::Kicked(ev) = event {
            let _ = channel.send(SessionSignal::Kicked { epoch, event: ev });
        }
    }));

    let channel = signals;
    let live = Arc::clone(&current);
    client.on_raw_notification(Arc::new(move |event: ProtocolEvent| {
        if live.load(Ordering::Relaxed) != epoch {
            return;
        }
        if let ProtocolEvent::RawNotification { name, items } = event
            && name == "notifyconnectioninfo"
        {
            let _ = channel.send(SessionSignal::ConnectionInfo { epoch, items });
        }
    }));

    let latest_voice_session = Arc::new(AtomicU64::new(0));
    client.on_voice_data(Arc::new(move |event: ProtocolEvent| {
        if current.load(Ordering::Relaxed) != epoch {
            return;
        }
        if let ProtocolEvent::VoiceData(data) = event {
            if !accept_voice_session(&latest_voice_session, data.session) {
                return;
            }
            let is_end_of_stream = data.data.is_empty();
            voice.send(VoiceFrame {
                client_id: data.client_id,
                codec: data.codec,
                seq: data.seq,
                received_at: data.received_at,
                is_end_of_stream,
                data: data.data.to_vec(),
            });
        }
    }));
}

pub(super) fn accept_voice_session(latest: &AtomicU64, session: u64) -> bool {
    latest.fetch_max(session, Ordering::Relaxed) <= session
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::actor::test_support::*;

    #[test]
    fn editing_an_active_address_requires_disconnect_before_persistence() {
        let mut actor = audio_actor();
        let original = actor
            .registry
            .register("Original", "a.example.com")
            .unwrap();
        actor.active_server_id = Some(original.id.clone());
        actor.state = SessionState::Connected {
            client_id: 1,
            channel_id: 1,
        };
        assert!(matches!(
            actor.update_server(original.id.clone(), "New".into(), "b.example.com".into()),
            Err(SessionError::Protocol(_))
        ));
        assert_eq!(actor.registry.profiles(), &[original]);
    }

    #[tokio::test]
    async fn failed_registry_writes_reject_the_operation_and_preserve_memory() {
        let _guard = crate::settings::manager::TEST_SETTINGS_LOCK.lock().await;
        for operation in ["add", "remove", "edit"] {
            let root = std::env::temp_dir().join(format!(
                "flspeak-registry-operation-{:x}",
                rand::random::<u64>()
            ));
            let path = root.join("preferences.json");
            tokio::fs::create_dir_all(&path).await.unwrap();
            tokio::fs::write(path.join("keep"), b"preserve")
                .await
                .unwrap();
            let mut actor = audio_actor();
            let _ = SettingsManager::init(path.clone());
            actor.store_path = path;
            let original = actor
                .registry
                .register("Original", "a.example.com")
                .unwrap();
            let mut events = actor.events.subscribe();
            let rejected = match operation {
                "remove" => actor.remove(original.id.clone()).await.is_err(),
                "edit" => actor
                    .update_server(
                        original.id.clone(),
                        "Renamed".into(),
                        "b.example.com".into(),
                    )
                    .is_err(),
                _ => actor
                    .register("New".into(), "b.example.com".into())
                    .await
                    .is_err(),
            };
            let profiles = actor.registry.profiles().to_vec();
            let emitted = events.try_recv().is_ok();
            tokio::fs::remove_dir_all(&root).await.unwrap();
            assert!(rejected);
            assert_eq!(profiles, vec![original]);
            assert!(!emitted);
        }
    }

    #[test]
    fn reconnect_backoff_starts_fast_then_backs_off() {
        assert_eq!(reconnect_delay(1), Duration::from_secs(1));
        assert_eq!(reconnect_delay(2), Duration::from_secs(2));
        assert_eq!(reconnect_delay(3), Duration::from_secs(4));
        assert_eq!(reconnect_delay(4), Duration::from_secs(15));
        assert_eq!(reconnect_delay(5), Duration::from_secs(30));
        assert_eq!(reconnect_delay(6), Duration::from_secs(60));
        assert_eq!(reconnect_delay(7), Duration::from_secs(120));
        assert_eq!(reconnect_delay(20), Duration::from_secs(300));
    }

    #[test]
    fn reconnect_state_startup_limit_and_post_connect_unlimited() {
        let mut state = ReconnectState::default();
        assert!(state.auto_reconnect);
        assert!(!state.ever_connected);
        assert_eq!(state.plan_reconnect(), ReconnectPlan::Skip);

        state.last_target = Some(ConnectTarget {
            id: "srv1".into(),
            nickname: "Alice".into(),
        });
        for expected in 1..=STARTUP_RECONNECT_LIMIT {
            assert_eq!(
                state.plan_reconnect(),
                ReconnectPlan::Schedule {
                    attempt: expected,
                    delay: reconnect_delay(expected),
                    generation: 0,
                }
            );
        }
        assert_eq!(state.plan_reconnect(), ReconnectPlan::Exhausted);
        assert!(!state.auto_reconnect);
        assert_eq!(state.plan_reconnect(), ReconnectPlan::Skip);

        state.auto_reconnect = true;
        state.on_connected("srv1", "Alice");
        assert!(state.ever_connected);
        assert_eq!(state.reconnect_attempt, 0);
        assert_eq!(state.consecutive_timeouts, 0);
        assert_eq!(state.last_nickname(), Some("Alice"));

        for expected in 1..=10 {
            assert_eq!(
                state.plan_reconnect(),
                ReconnectPlan::Schedule {
                    attempt: expected,
                    delay: reconnect_delay(expected),
                    generation: 0,
                }
            );
        }
    }

    #[test]
    fn reconnect_state_timeout_threshold_and_identity_upgrade_lifecycle() {
        let mut state = ReconnectState::default();
        state.on_connected("srv1", "Alice");

        assert!(!state.on_connect_timeout("srv1"));
        assert!(!state.on_connect_timeout("srv1"));
        assert!(state.on_connect_failed(&tsclient_rs::Error::ConnectionTimeout));
        assert_eq!(state.consecutive_timeouts, 0);

        assert!(!state.on_connect_timeout("srv1"));
        assert!(!state.on_connect_timeout("srv1"));
        assert!(state.on_connect_timeout("srv1"));

        let (signal, gen1) = state.begin_identity_upgrade(13, None);
        assert!(state.is_identity_upgrading());
        assert_eq!(state.identity_upgrade_target(), Some(13));
        assert!(!state.can_schedule_reconnect(true));
        assert_eq!(state.plan_reconnect(), ReconnectPlan::Skip);

        state.cancel_identity_upgrade();
        assert!(signal.is_aborted());
        assert_eq!(state.identity_upgrade_target(), None);

        assert_eq!(
            state.finish_identity_upgrade(gen1 + 1, true),
            IdentityUpgradeFinish::StaleGeneration
        );
        assert!(!state.is_identity_upgrading());
        assert_eq!(state.identity_upgrade_target(), None);
        assert_eq!(state.consecutive_timeouts, IDENTITY_TIMEOUTS_BEFORE_UPGRADE);

        let (_signal2, gen2) = state.begin_identity_upgrade(18, None);
        assert_eq!(state.identity_upgrade_target(), Some(18));
        assert_eq!(
            state.finish_identity_upgrade(gen2, false),
            IdentityUpgradeFinish::Failed
        );
        assert_eq!(state.identity_upgrade_target(), None);
        assert_eq!(state.consecutive_timeouts, IDENTITY_TIMEOUTS_BEFORE_UPGRADE);

        let (_signal3, gen3) = state.begin_identity_upgrade(23, None);
        assert_eq!(state.identity_upgrade_target(), Some(23));
        state.reconnect_attempt = 3;
        assert_eq!(
            state.finish_identity_upgrade(gen3, true),
            IdentityUpgradeFinish::Succeeded
        );
        assert_eq!(state.identity_upgrade_target(), None);
        assert_eq!(state.consecutive_timeouts, 0);
        assert_eq!(state.reconnect_attempt, 0);
    }

    #[test]
    fn reconnect_state_reset_manual_connect_and_auto_reconnect() {
        let mut state = ReconnectState::default();
        state.on_connected("srv1", "Bob");
        state.on_connect_timeout("srv1");
        state.reconnect_attempt = 2;
        let (signal, old_gen) = state.begin_identity_upgrade(13, None);

        state.reset_on_disconnect();
        assert!(signal.is_aborted());
        assert!(!state.auto_reconnect);
        assert!(!state.is_identity_upgrading());
        assert_eq!(state.identity_upgrade_target(), None);
        assert_eq!(state.reconnect_attempt, 0);
        assert_eq!(state.consecutive_timeouts, 0);
        assert!(state.last_nickname().is_none());
        assert!(state.ever_connected);
        assert_ne!(state.generation, old_gen);
        assert!(!state.can_schedule_reconnect(true));

        let (manual_signal, _) = state.begin_identity_upgrade(18, None);
        state.reconnect_attempt = 4;
        state.on_connect_timeout("srv1");
        state.begin_manual_connect("srv1");
        assert!(manual_signal.is_aborted());
        assert!(state.auto_reconnect);
        assert!(!state.is_identity_upgrading());
        assert_eq!(state.identity_upgrade_target(), None);
        assert_eq!(state.reconnect_attempt, 0);
        assert_eq!(state.consecutive_timeouts, 0);

        state.on_connected("srv2", "Carol");
        state.reconnect_attempt = 3;
        let connected_gen = state.generation;
        assert!(state.retry_target_for_generation(connected_gen).is_some());

        state.set_auto_reconnect(false);
        assert!(!state.auto_reconnect);
        assert!(state.retry_target_for_generation(connected_gen).is_none());
        assert!(!state.can_schedule_reconnect(true));

        state.set_auto_reconnect(true);
        assert!(state.auto_reconnect);
        assert_eq!(state.reconnect_attempt, 0);
        assert!(state.can_schedule_reconnect(true));
        assert!(!state.can_schedule_reconnect(false));
    }

    #[test]
    fn reconnect_state_reuses_default_should_retry_for_permanent_vs_transient_errors() {
        let permanent_errors = vec![
            tsclient_rs::Error::InvalidAddress(tsclient_rs::InvalidAddressError::new(
                "bad-host", "invalid",
            )),
            tsclient_rs::Error::PuzzleTooHard(tsclient_rs::PuzzleTooHardError::new(30, 8)),
            tsclient_rs::Error::Removed(tsclient_rs::RemovedError {
                reason_id: 5,
                reason_msg: "kicked".into(),
                invoker_name: "Admin".into(),
                ban_duration_ms: None,
            }),
            tsclient_rs::Error::Removed(tsclient_rs::RemovedError {
                reason_id: 6,
                reason_msg: "banned".into(),
                invoker_name: "Admin".into(),
                ban_duration_ms: Some(60_000),
            }),
            tsclient_rs::Error::ServerError {
                id: "1028".into(),
                server_message: "invalid server password".into(),
                extra_message: None,
            },
            tsclient_rs::Error::ServerError {
                id: "781".into(),
                server_message: "invalid channel password".into(),
                extra_message: None,
            },
            tsclient_rs::Error::ServerError {
                id: "2568".into(),
                server_message: "insufficient client permissions".into(),
                extra_message: None,
            },
            tsclient_rs::Error::ServerError {
                id: "3329".into(),
                server_message: "connection failed, you are banned".into(),
                extra_message: None,
            },
        ];

        for err in &permanent_errors {
            let mut state = ReconnectState::default();
            state.on_connected("srv", "Alice");
            assert!(
                !state.on_connect_failed(err),
                "permanent error {err:?} should stop auto-reconnect"
            );
            assert!(!state.can_schedule_reconnect(true));
        }

        let transient_errors = vec![
            tsclient_rs::Error::ConnectionTimeout,
            tsclient_rs::Error::ConnectionStalled,
            tsclient_rs::Error::Removed(tsclient_rs::RemovedError {
                reason_id: 7,
                reason_msg: "server stopped".into(),
                invoker_name: String::new(),
                ban_duration_ms: None,
            }),
            tsclient_rs::Error::ServerError {
                id: "521".into(),
                server_message: "too many slots hosted".into(),
                extra_message: None,
            },
        ];

        for err in &transient_errors {
            let mut state = ReconnectState::default();
            state.on_connected("srv", "Alice");
            assert!(
                state.on_connect_failed(err),
                "transient error {err:?} should allow auto-reconnect"
            );
            assert!(state.can_schedule_reconnect(true));
        }
    }

    #[test]
    fn accept_voice_session_drops_packets_from_older_sessions() {
        let latest = AtomicU64::new(0);
        assert!(accept_voice_session(&latest, 0));
        assert!(accept_voice_session(&latest, 1));
        assert!(accept_voice_session(&latest, 1));
        assert!(!accept_voice_session(&latest, 0));
        assert!(accept_voice_session(&latest, 3));
        assert!(!accept_voice_session(&latest, 2));
        assert!(accept_voice_session(&latest, 3));
    }

    #[test]
    fn manual_connect_consecutive_timeouts_trigger_upgrade_and_promote_retry_target() {
        let mut state = ReconnectState::default();

        // 3 consecutive manual connects to the same server accumulate timeouts and trigger upgrade.
        state.begin_manual_connect("srv1:9987");
        assert!(!state.on_connect_timeout("srv1:9987"));
        state.begin_manual_connect("srv1:9987");
        assert!(!state.on_connect_timeout("srv1:9987"));
        state.begin_manual_connect("srv1:9987");
        assert!(state.on_connect_timeout("srv1:9987"));

        let target = ConnectTarget {
            id: "srv1:9987".into(),
            nickname: "Alice".into(),
        };
        let (_signal, upgrade_gen) = state.begin_identity_upgrade(13, Some(target));
        assert_eq!(
            state.finish_identity_upgrade(upgrade_gen, true),
            IdentityUpgradeFinish::Succeeded
        );
        assert_eq!(state.last_target_id(), Some("srv1:9987"));
        assert_eq!(state.last_nickname(), Some("Alice"));
        assert!(matches!(
            state.plan_reconnect(),
            ReconnectPlan::Schedule { attempt: 1, .. }
        ));

        // Switching to a different server resets timeout streak and clears previous target.
        state.begin_manual_connect("srv1:9987");
        assert!(!state.on_connect_timeout("srv1:9987"));
        assert!(!state.on_connect_timeout("srv1:9987"));
        state.begin_manual_connect("srv2:9987");
        assert_eq!(state.consecutive_timeouts, 0);
        assert_eq!(state.last_target_id(), None);
        assert!(!state.on_connect_timeout("srv2:9987"));
        assert!(!state.on_connect_timeout("srv2:9987"));
        assert!(state.on_connect_timeout("srv2:9987"));

        // Prepare failure (e.g. DNS error) breaks the consecutive timeout streak.
        state.begin_manual_connect("srv3:9987");
        assert!(!state.on_connect_timeout("srv3:9987"));
        assert!(!state.on_connect_timeout("srv3:9987"));
        state.on_connect_prepare_failed();
        assert_eq!(state.consecutive_timeouts, 0);
        assert!(!state.on_connect_timeout("srv3:9987"));

        // Cancelling a manual-connect identity upgrade must not promote retry target or auto-reconnect.
        let mut cancel_state = ReconnectState::default();
        for expected in [false, false, true] {
            cancel_state.begin_manual_connect("srv4:9987");
            assert_eq!(cancel_state.on_connect_timeout("srv4:9987"), expected);
        }
        let (signal, gen_cancel) = cancel_state.begin_identity_upgrade(
            13,
            Some(ConnectTarget {
                id: "srv4:9987".into(),
                nickname: "Bob".into(),
            }),
        );
        cancel_state.cancel_identity_upgrade();
        assert!(signal.is_aborted());
        assert_eq!(
            cancel_state.finish_identity_upgrade(gen_cancel, false),
            IdentityUpgradeFinish::Failed
        );
        assert_eq!(cancel_state.last_target_id(), None);
        assert_eq!(cancel_state.plan_reconnect(), ReconnectPlan::Skip);
    }

    #[tokio::test]
    async fn schedule_reconnect_restores_active_server_id_after_manual_upgrade() {
        let mut actor = audio_actor();
        for expected in [false, false, true] {
            actor.reconnect.begin_manual_connect("srv1:9987");
            assert_eq!(actor.reconnect.on_connect_timeout("srv1:9987"), expected);
        }
        let (_signal, upgrade_gen) = actor.reconnect.begin_identity_upgrade(
            13,
            Some(ConnectTarget {
                id: "srv1:9987".into(),
                nickname: "Alice".into(),
            }),
        );
        assert_eq!(
            actor.reconnect.finish_identity_upgrade(upgrade_gen, true),
            IdentityUpgradeFinish::Succeeded
        );
        actor.active_server_id = None;
        actor.schedule_reconnect();
        assert_eq!(actor.active_server_id.as_deref(), Some("srv1:9987"));
        assert!(matches!(
            actor.state,
            SessionState::Reconnecting { attempt: 1, .. }
        ));
    }
}
