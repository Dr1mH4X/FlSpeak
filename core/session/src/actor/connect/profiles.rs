//! 服务器档案注册/更新/删除、密钥库重置与权限密钥兑换。

use super::super::*;

pub(super) fn map_secret_store_error(err: crate::settings::SecretStoreError) -> SessionError {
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

pub(in crate::actor) fn build_effective_connect_profile(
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
    pub(in crate::actor) async fn register(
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

    pub(in crate::actor) async fn remove(&mut self, id: String) -> Result<(), SessionError> {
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

    pub(in crate::actor) fn update_server(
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

    pub(in crate::actor) fn reset_secret_store(&mut self) -> Result<(), SessionError> {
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

    pub(in crate::actor) async fn use_privilege_key(
        &mut self,
        token: String,
    ) -> Result<(), SessionError> {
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
        if let Err(err) = tsclient_rs::use_privilege_key(&*client, trimmed, None).await {
            let code = match &err {
                tsclient_rs::Error::ServerError { code, .. } => code.to_string(),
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

    pub(in crate::actor) async fn on_privilege_key_redeemed(&mut self) {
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

    /// 服务器档案备注为空时，用建连后取得的 `virtualserver_name` 自动回填并持久化。
    pub(in crate::actor) fn fill_empty_server_label(
        &mut self,
        id: &str,
        server_name: &str,
    ) -> bool {
        let mut next_registry = self.registry.clone();
        if !next_registry.fill_label_if_empty(id, server_name) {
            return false;
        }
        match SettingsManager::save_servers(next_registry.profiles().to_vec(), false) {
            Ok(()) => {
                self.registry = next_registry;
                self.emit(SessionEvent::Servers(self.registry.profiles().to_vec()));
                tracing::info!(
                    target: "session",
                    server_id = %id,
                    "auto-filled empty server label from virtualserver_name"
                );
                true
            }
            Err(err) => {
                tracing::warn!(
                    target: "session",
                    server_id = %id,
                    error = %err,
                    "failed to persist auto-filled server label"
                );
                false
            }
        }
    }

    pub(in crate::actor) fn finalize_connected_profile_secrets(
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
}
