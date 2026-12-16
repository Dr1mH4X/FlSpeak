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
}

fn map_secret_store_error(err: crate::settings::SecretStoreError) -> SessionError {
    match err {
        crate::settings::SecretStoreError::Locked(reason) => SessionError::SecretsLocked(reason),
        other => SessionError::Storage(other.to_string()),
    }
}

fn warn_server_profile_op(op: &'static str, server_id: Option<&str>, err: &dyn std::fmt::Display) {
    tracing::warn!(
        target: "session",
        operation = op,
        server_id = ?server_id,
        error = %err,
        "server profile operation failed"
    );
}

pub(super) fn build_effective_connect_profile(
    profile: &ServerProfile,
    options: &crate::ConnectAuthOptions,
    reconnecting: bool,
) -> ServerProfile {
    let mut effective = profile.clone();
    if let Some(password) = options
        .server_password
        .as_deref()
        .filter(|value| !value.is_empty())
    {
        effective.server_password = Some(password.to_string());
    }
    if options.skip_default_channel {
        effective.default_channel = None;
        effective.default_channel_password = None;
    } else if let Some(password) = options
        .default_channel_password
        .as_deref()
        .filter(|value| !value.is_empty())
    {
        effective.default_channel_password = Some(password.to_string());
    }
    if reconnecting {
        // 权限密钥是一次性令牌，自动重连绝不重复发送。
        effective.privilege_key = None;
    }
    effective
}

impl Actor {
    pub(super) async fn register(
        &mut self,
        label: String,
        address: String,
        options: server::ServerProfileOptions,
    ) -> Result<ServerProfile, SessionError> {
        let secret_mutated = options.server_password.is_mutating()
            || options.default_channel_password.is_mutating()
            || options.privilege_key.is_mutating();
        let mut registry = self.registry.clone();
        let profile = registry
            .register_with_options(&label, &address, options)
            .inspect_err(|err| warn_server_profile_op("register", None, err))?;
        SettingsManager::save_servers(registry.profiles().to_vec(), secret_mutated)
            .map_err(map_secret_store_error)
            .inspect_err(|err| warn_server_profile_op("register", Some(&profile.id), err))?;
        self.registry = registry;
        self.emit(SessionEvent::Servers(self.registry.profiles().to_vec()));
        tracing::info!(
            target: "session",
            server_id = %profile.id,
            host = %profile.host,
            port = profile.port,
            secret_mutated,
            profiles = self.registry.profiles().len(),
            "server profile registered"
        );
        Ok(profile)
    }

    pub(super) async fn remove(&mut self, id: String) -> Result<(), SessionError> {
        let mut registry = self.registry.clone();
        if !registry.remove(&id) {
            let err = ServerError::NotRegistered(id.clone());
            warn_server_profile_op("remove", Some(&id), &err);
            return Err(err.into());
        }
        SettingsManager::save_servers(registry.profiles().to_vec(), false)
            .map_err(map_secret_store_error)
            .inspect_err(|err| warn_server_profile_op("remove", Some(&id), err))?;
        self.registry = registry;
        self.emit(SessionEvent::Servers(self.registry.profiles().to_vec()));
        let icon_removed = self.media.remove_server(&self.store_path, &id);
        tracing::info!(
            target: "session",
            server_id = %id,
            icon_removed,
            profiles = self.registry.profiles().len(),
            "server profile removed"
        );
        if icon_removed {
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
        options: server::ServerProfileOptions,
    ) -> Result<ServerProfile, SessionError> {
        let secret_mutated = options.server_password.is_mutating()
            || options.default_channel_password.is_mutating()
            || options.privilege_key.is_mutating();
        let mut registry = self.registry.clone();
        let profile = registry
            .update_with_options(&id, &label, &address, options)
            .inspect_err(|err| warn_server_profile_op("update", Some(&id), err))?;
        if profile.id != id
            && self.active_server_id.as_deref() == Some(&id)
            && !matches!(self.state, SessionState::Disconnected)
        {
            let err =
                SessionError::Protocol("disconnect before changing the server address".into());
            warn_server_profile_op("update", Some(&id), &err);
            return Err(err);
        }
        SettingsManager::save_servers(registry.profiles().to_vec(), secret_mutated)
            .map_err(map_secret_store_error)
            .inspect_err(|err| warn_server_profile_op("update", Some(&id), err))?;
        self.registry = registry;
        self.emit(SessionEvent::Servers(self.registry.profiles().to_vec()));
        let moved_icon = if profile.id != id {
            self.media.move_server(&self.store_path, &id, &profile.id)
        } else {
            None
        };
        tracing::info!(
            target: "session",
            server_id = %id,
            new_server_id = %profile.id,
            address_changed = profile.id != id,
            host = %profile.host,
            port = profile.port,
            secret_mutated,
            icon_moved = moved_icon.is_some(),
            "server profile updated"
        );
        if let Some(bytes) = moved_icon {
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

    pub(super) fn reset_secret_store(&mut self) -> Result<(), SessionError> {
        let stripped = SettingsManager::reset_secret_store()
            .map_err(map_secret_store_error)
            .inspect_err(|err| warn_server_profile_op("reset_secret_store", None, err))?;
        tracing::info!(
            target: "session",
            profiles = stripped.len(),
            "secret store reset; stored credentials cleared"
        );
        self.registry = server::ServerRegistry::from_profiles(stripped);
        self.emit(SessionEvent::Servers(self.registry.profiles().to_vec()));
        self.emit(SessionEvent::SecretsStoreState { locked: false });
        Ok(())
    }

    pub(super) async fn use_privilege_key(&mut self, token: String) -> Result<(), SessionError> {
        let trimmed = token.trim();
        if trimmed.is_empty() {
            tracing::warn!(
                target: "session",
                code = 3840,
                "privilege key rejected: empty token"
            );
            return Err(SessionError::PrivilegeKeyInvalid);
        }
        let client = self.connected()?;
        if let Err(err) = tsclient_rs::use_privilege_key(&client, trimmed).await {
            let code = match &err {
                tsclient_rs::Error::ServerError { id, .. } => id.clone(),
                _ => "network".to_string(),
            };
            tracing::warn!(
                target: "session",
                server_id = ?self.active_server_id,
                code = %code,
                error = %err,
                "privilege key rejected"
            );
            return Err(crate::channel_tools::privilege_key_error(err));
        }
        tracing::info!(
            target: "session",
            server_id = ?self.active_server_id,
            "privilege key redeemed"
        );
        self.on_privilege_key_redeemed().await;
        Ok(())
    }

    pub(super) async fn on_privilege_key_redeemed(&mut self) {
        self.directory.reset_permissions();
        self.emit(SessionEvent::AccessChanged);
        if let Err(err) = self.refresh_snapshot(true).await {
            self.emit(SessionEvent::Log {
                level: "warn".into(),
                message: format!(
                    "failed to refresh directory after privilege key redemption: {err}"
                ),
            });
        }
    }

    pub(super) fn finalize_connected_profile_secrets(
        &mut self,
        id: &str,
        options: &crate::ConnectAuthOptions,
        reconnecting: bool,
    ) {
        if reconnecting {
            return;
        }
        let Ok(current) = self.registry.require(id) else {
            return;
        };
        let clear_pk = current.has_privilege_key();
        let save_server_pw = options.save_server_password
            && options
                .server_password
                .as_deref()
                .is_some_and(|v| !v.is_empty());
        let save_channel_pw = !options.skip_default_channel
            && options.save_default_channel_password
            && options
                .default_channel_password
                .as_deref()
                .is_some_and(|v| !v.is_empty());
        if !clear_pk && !save_server_pw && !save_channel_pw {
            return;
        }

        let spw_update = if save_server_pw {
            options
                .server_password
                .clone()
                .map_or(server::SecretUpdate::Unchanged, server::SecretUpdate::Set)
        } else {
            server::SecretUpdate::Unchanged
        };
        let cpw_update = if save_channel_pw {
            options
                .default_channel_password
                .clone()
                .map_or(server::SecretUpdate::Unchanged, server::SecretUpdate::Set)
        } else {
            server::SecretUpdate::Unchanged
        };
        let pk_update = if clear_pk {
            server::SecretUpdate::Clear
        } else {
            server::SecretUpdate::Unchanged
        };

        let mut next_registry = self.registry.clone();
        if next_registry
            .apply_secret_update(id, &spw_update, &cpw_update, &pk_update)
            .is_err()
        {
            return;
        }

        match SettingsManager::save_servers(next_registry.profiles().to_vec(), true) {
            Ok(()) => {
                self.registry = next_registry;
                self.emit(SessionEvent::Servers(self.registry.profiles().to_vec()));
            }
            Err(err) => {
                self.emit(SessionEvent::Log {
                    level: "warn".into(),
                    message: format!("failed to persist post-connect credential update: {err}"),
                });
                if clear_pk {
                    let _ = self.registry.apply_secret_update(
                        id,
                        &server::SecretUpdate::Unchanged,
                        &server::SecretUpdate::Unchanged,
                        &server::SecretUpdate::Clear,
                    );
                    self.emit(SessionEvent::Servers(self.registry.profiles().to_vec()));
                }
            }
        }
    }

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
            tracing::info!(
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
            tracing::info!(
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

    let channel = signals.clone();
    let live = Arc::clone(&current);
    client.on_channel_created(Arc::new(move |event: ProtocolEvent| {
        if live.load(Ordering::Relaxed) != epoch {
            return;
        }
        if let ProtocolEvent::ChannelCreated(ev) = event {
            let _ = channel.send(SessionSignal::ChannelCreated { epoch, event: ev });
        }
    }));

    let channel = signals.clone();
    let live = Arc::clone(&current);
    client.on_channel_edited(Arc::new(move |event: ProtocolEvent| {
        if live.load(Ordering::Relaxed) != epoch {
            return;
        }
        if let ProtocolEvent::ChannelEdited(ev) = event {
            let _ = channel.send(SessionSignal::ChannelEdited { epoch, event: ev });
        }
    }));

    let channel = signals.clone();
    let live = Arc::clone(&current);
    client.on_channel_moved(Arc::new(move |event: ProtocolEvent| {
        if live.load(Ordering::Relaxed) != epoch {
            return;
        }
        if let ProtocolEvent::ChannelMoved(ev) = event {
            let _ = channel.send(SessionSignal::ChannelMoved { epoch, event: ev });
        }
    }));

    let channel = signals.clone();
    let live = Arc::clone(&current);
    client.on_channel_deleted(Arc::new(move |event: ProtocolEvent| {
        if live.load(Ordering::Relaxed) != epoch {
            return;
        }
        if let ProtocolEvent::ChannelDeleted(ev) = event {
            let _ = channel.send(SessionSignal::ChannelDeleted { epoch, event: ev });
        }
    }));

    let channel = signals.clone();
    let live = Arc::clone(&current);
    client.on_channel_description_changed(Arc::new(move |event: ProtocolEvent| {
        if live.load(Ordering::Relaxed) != epoch {
            return;
        }
        if let ProtocolEvent::ChannelDescriptionChanged(ev) = event {
            let _ = channel.send(SessionSignal::ChannelDescriptionChanged {
                epoch,
                channel_id: ev.channel_id,
            });
        }
    }));

    let channel = signals.clone();
    let live = Arc::clone(&current);
    client.on_channel_password_changed(Arc::new(move |event: ProtocolEvent| {
        if live.load(Ordering::Relaxed) != epoch {
            return;
        }
        if let ProtocolEvent::ChannelPasswordChanged(ev) = event {
            let _ = channel.send(SessionSignal::ChannelPasswordChanged {
                epoch,
                channel_id: ev.channel_id,
            });
        }
    }));

    let channel = signals.clone();
    let live = Arc::clone(&current);
    client.on_client_chat_composing(Arc::new(move |event: ProtocolEvent| {
        if live.load(Ordering::Relaxed) != epoch {
            return;
        }
        if let ProtocolEvent::ClientChatComposing(ev) = event {
            let _ = channel.send(SessionSignal::ClientChatComposing {
                epoch,
                client_id: ev.client_id,
                uid: ev.uid,
            });
        }
    }));

    let channel = signals.clone();
    let live = Arc::clone(&current);
    client.on_client_chat_closed(Arc::new(move |event: ProtocolEvent| {
        if live.load(Ordering::Relaxed) != epoch {
            return;
        }
        if let ProtocolEvent::ClientChatClosed(ev) = event {
            let _ = channel.send(SessionSignal::ClientChatClosed {
                epoch,
                client_id: ev.client_id,
            });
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
            actor.update_server(
                original.id.clone(),
                "New".into(),
                "b.example.com".into(),
                server::ServerProfileOptions::default(),
            ),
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
            tokio::fs::create_dir_all(&root).await.unwrap();
            SettingsManager::init(path.clone()).unwrap();
            tokio::fs::remove_file(&path).await.unwrap();
            tokio::fs::create_dir_all(&path).await.unwrap();
            tokio::fs::write(path.join("keep"), b"preserve")
                .await
                .unwrap();
            let mut actor = audio_actor();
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
                        server::ServerProfileOptions::default(),
                    )
                    .is_err(),
                _ => actor
                    .register(
                        "New".into(),
                        "b.example.com".into(),
                        server::ServerProfileOptions::default(),
                    )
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

        state.last_target = Some(ConnectTarget::simple("srv1", "Alice"));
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

        let target = ConnectTarget::simple("srv1:9987", "Alice");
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
        let (signal, gen_cancel) = cancel_state
            .begin_identity_upgrade(13, Some(ConnectTarget::simple("srv4:9987", "Bob")));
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
        let (_signal, upgrade_gen) = actor
            .reconnect
            .begin_identity_upgrade(13, Some(ConnectTarget::simple("srv1:9987", "Alice")));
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

    #[test]
    fn effective_connect_profile_preserves_sequential_overrides_and_drops_token_on_reconnect() {
        let profile = ServerProfile {
            id: "ts.example.com:9987".into(),
            label: "Clan".into(),
            host: "ts.example.com".into(),
            port: 9987,
            server_password: Some("old-spw".into()),
            default_channel: Some("VIP".into()),
            default_channel_password: Some("old-cpw".into()),
            privilege_key: Some("ONE-SHOT-TOKEN".into()),
            ..ServerProfile::default()
        };

        // 1028 后紧接着 781 重试时，必须同时保留 server_password 与 default_channel_password 覆盖。
        let sequential = crate::ConnectAuthOptions {
            server_password: Some("new-spw".into()),
            default_channel_password: Some("new-cpw".into()),
            skip_default_channel: false,
            save_server_password: true,
            save_default_channel_password: true,
        };
        let eff = build_effective_connect_profile(&profile, &sequential, false);
        assert_eq!(eff.server_password.as_deref(), Some("new-spw"));
        assert_eq!(eff.default_channel.as_deref(), Some("VIP"));
        assert_eq!(eff.default_channel_password.as_deref(), Some("new-cpw"));
        assert_eq!(eff.privilege_key.as_deref(), Some("ONE-SHOT-TOKEN"));

        // 781 选择“跳过默认频道”时，仍保留上一步输入的 server_password。
        let skip_ch = crate::ConnectAuthOptions {
            server_password: Some("new-spw".into()),
            skip_default_channel: true,
            ..Default::default()
        };
        let eff_skip = build_effective_connect_profile(&profile, &skip_ch, false);
        assert_eq!(eff_skip.server_password.as_deref(), Some("new-spw"));
        assert_eq!(eff_skip.default_channel, None);
        assert_eq!(eff_skip.default_channel_password, None);

        // 自动重连绝不重发 privilege_key。
        let eff_reconn = build_effective_connect_profile(&profile, &sequential, true);
        assert_eq!(eff_reconn.privilege_key, None);
        assert_eq!(eff_reconn.server_password.as_deref(), Some("new-spw"));

        // 3840 无效权限密钥也必须中止自动重连。
        let mut rstate = ReconnectState::default();
        rstate.on_connected("srv", "Alice");
        assert!(!rstate.on_connect_failed(&tsclient_rs::Error::ServerError {
            id: "3840".into(),
            server_message: "invalid privilege key".into(),
            extra_message: None,
        }));
        assert!(!rstate.can_schedule_reconnect(true));
    }

    #[tokio::test]
    async fn finalize_connected_profile_secrets_clears_privilege_key_and_saves_opted_in_passwords()
    {
        let _guard = crate::settings::manager::TEST_SETTINGS_LOCK.lock().await;
        let dir = std::env::temp_dir().join(format!(
            "flspeak-post-connect-secrets-{:x}",
            rand::random::<u64>()
        ));
        let path = dir.join("preferences.json");
        std::fs::create_dir_all(&dir).unwrap();
        SettingsManager::init(path.clone()).unwrap();

        let mut actor = audio_actor();
        actor.store_path = path.clone();
        let created = actor
            .register(
                "Clan".into(),
                "clan.example.com".into(),
                server::ServerProfileOptions {
                    default_channel: Some("Lobby".into()),
                    privilege_key: server::SecretUpdate::Set("TOKEN-ONCE".into()),
                    ..Default::default()
                },
            )
            .await
            .unwrap();
        assert!(created.has_privilege_key());
        assert!(!created.has_server_password());

        // 连接成功后：自动清除一次性 privilege_key，并将用户勾选保存的密码持久化。
        let opts = crate::ConnectAuthOptions {
            server_password: Some("entered-spw".into()),
            default_channel_password: Some("entered-cpw".into()),
            skip_default_channel: false,
            save_server_password: true,
            save_default_channel_password: false,
        };
        actor.finalize_connected_profile_secrets(&created.id, &opts, false);

        let updated = actor.registry.require(&created.id).unwrap();
        assert!(!updated.has_privilege_key());
        assert_eq!(updated.server_password.as_deref(), Some("entered-spw"));
        assert_eq!(updated.default_channel_password, None);

        let persisted = SettingsManager::with(|s| s.network.servers.clone()).unwrap();
        assert!(!persisted[0].has_privilege_key());
        assert_eq!(persisted[0].server_password.as_deref(), Some("entered-spw"));
        assert_eq!(persisted[0].default_channel_password, None);

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[tokio::test]
    async fn use_privilege_key_sends_command_maps_errors_and_emits_access_changed() {
        use std::sync::Mutex;

        struct TokenMiddleware {
            seen: Arc<Mutex<Vec<String>>>,
            error_id: Arc<Mutex<Option<&'static str>>>,
        }

        impl tsclient_rs::CommandMiddleware for TokenMiddleware {
            fn wrap(&self, _next: TestCommandHandler) -> TestCommandHandler {
                let seen = Arc::clone(&self.seen);
                let error_id = Arc::clone(&self.error_id);
                Arc::new(move |cmd: String| {
                    let seen = Arc::clone(&seen);
                    let error_id = Arc::clone(&error_id);
                    Box::pin(async move {
                        seen.lock().unwrap().push(cmd);
                        if let Some(id) = *error_id.lock().unwrap() {
                            return Err(tsclient_rs::Error::ServerError {
                                id: id.into(),
                                server_message: "mock error".into(),
                                extra_message: None,
                            });
                        }
                        Ok(())
                    })
                })
            }
        }

        let seen = Arc::new(Mutex::new(Vec::new()));
        let error_id = Arc::new(Mutex::new(None));
        let mw = TokenMiddleware {
            seen: Arc::clone(&seen),
            error_id: Arc::clone(&error_id),
        };
        let identity = tsclient_rs::generateIdentity(8);
        let client = tsclient_rs::Client::new(
            identity,
            "127.0.0.1:9987".into(),
            "Alice".into(),
            tsclient_rs::ClientOptions {
                command_middleware: vec![Box::new(mw)],
                ..Default::default()
            },
        );

        let mut actor = audio_actor();
        actor.client = Some(Arc::new(client));
        let mut events = actor.events.subscribe();

        // 空密钥立即本地拒绝，不发命令。
        assert!(matches!(
            actor.use_privilege_key("   ".into()).await,
            Err(SessionError::PrivilegeKeyInvalid)
        ));
        assert!(seen.lock().unwrap().is_empty());

        // 3840 -> PrivilegeKeyInvalid 且发送经过 trim 的 privilegekeyuse 命令。
        *error_id.lock().unwrap() = Some("3840");
        assert!(matches!(
            actor.use_privilege_key("  BAD-TOKEN  ".into()).await,
            Err(SessionError::PrivilegeKeyInvalid)
        ));
        assert!(
            seen.lock()
                .unwrap()
                .iter()
                .any(|c| c.starts_with("privilegekeyuse token=BAD-TOKEN "))
        );

        // 2568 -> PrivilegeKeyPermissionDenied
        *error_id.lock().unwrap() = Some("2568");
        assert!(matches!(
            actor.use_privilege_key("DENIED-TOKEN".into()).await,
            Err(SessionError::PrivilegeKeyPermissionDenied)
        ));

        // 兑换成功后：重置权限缓存并派发 AccessChanged。
        actor.directory.set_channel_list_allowed(false);
        actor.on_privilege_key_redeemed().await;
        let mut saw_access = false;
        while let Ok(evt) = events.try_recv() {
            if matches!(evt, SessionEvent::AccessChanged) {
                saw_access = true;
            }
        }
        assert!(saw_access);
    }
}
