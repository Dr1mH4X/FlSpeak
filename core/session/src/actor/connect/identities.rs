//! 多身份命令处理：创建、改名、切换激活、四重门禁删除与 TS3 `.ini` 预览/导入。

use std::path::PathBuf;

use super::super::*;
use super::profiles::map_secret_store_error;
use crate::identity::{
    IdentityView, ParsedTs3Ini, Ts3IdentityImportPreview, parse_ts3_ini_file,
    resolve_identity_nickname,
};

async fn parse_ts3_ini_async(path: String) -> Result<ParsedTs3Ini, SessionError> {
    let path_buf = PathBuf::from(path);
    let result = tokio::task::spawn_blocking(move || parse_ts3_ini_file(&path_buf))
        .await
        .map_err(|_| SessionError::IdentityImportReadFailed)?;
    Ok(result?)
}

impl Actor {
    pub(in crate::actor) fn is_identity_in_use(&self, id: &str) -> bool {
        if self.active_connection_identity_id.as_deref() == Some(id) {
            return true;
        }
        if !matches!(self.state, SessionState::Disconnected) && self.reconnect.uses_identity(id) {
            return true;
        }
        self.reconnect.upgrade_retry_uses_identity(id)
    }

    pub(in crate::actor) fn mirror_active_nickname_to_settings(&self, nickname: &str) {
        if self.store_path.as_os_str().is_empty() {
            return;
        }
        let mirrored = nickname.to_string();
        if let Err(err) = SettingsManager::update_ui(|ui| {
            ui.nickname = mirrored;
        }) {
            tracing::warn!(
                target: "session",
                error = %err,
                "failed to mirror active identity nickname to UiSettings"
            );
        }
    }

    pub(in crate::actor) fn create_identity(
        &mut self,
        nickname: String,
        set_active: bool,
    ) -> Result<IdentityView, SessionError> {
        let created = self.identities.create_identity(nickname, set_active)?;
        if set_active {
            self.mirror_active_nickname_to_settings(&created.nickname);
        }
        self.emit(SessionEvent::Identities(self.identities.view()));
        tracing::info!(
            target: "session",
            identity_id = %created.id,
            security_level = created.security_level,
            set_active,
            total = self.identities.count(),
            "local identity created"
        );
        Ok(created)
    }

    pub(in crate::actor) async fn rename_identity(
        &mut self,
        id: String,
        nickname: String,
    ) -> Result<IdentityView, SessionError> {
        self.identities.ensure_unlocked()?;
        let normalized = resolve_identity_nickname(&nickname)?;
        if !self.identities.contains(&id) {
            return Err(SessionError::IdentityNotFound(id));
        }

        let online_for_target = self.client.is_some()
            && self.active_connection_identity_id.as_deref() == Some(id.as_str());
        if online_for_target {
            // 在线修改当前会话所用身份昵称时，先发 clientupdate，失败绝不落盘。
            self.send_client_nickname_update(&normalized).await?;
        }

        let updated = self.identities.rename_identity(&id, &normalized)?;
        self.reconnect
            .update_last_nickname_for_identity(&id, &normalized);
        if online_for_target {
            self.apply_local_self_nickname_update(&normalized);
        }
        if self.identities.active_identity_id() == id {
            self.mirror_active_nickname_to_settings(&normalized);
        }
        self.emit(SessionEvent::Identities(self.identities.view()));
        tracing::info!(
            target: "session",
            identity_id = %updated.id,
            online = online_for_target,
            "local identity renamed"
        );
        Ok(updated)
    }

    pub(in crate::actor) fn set_active_identity(&mut self, id: String) -> Result<(), SessionError> {
        let nickname = self.identities.set_active_identity(&id)?;
        self.mirror_active_nickname_to_settings(&nickname);
        self.emit(SessionEvent::Identities(self.identities.view()));
        tracing::info!(
            target: "session",
            active_identity_id = %id,
            "active identity switched"
        );
        Ok(())
    }

    pub(in crate::actor) fn delete_identity(&mut self, id: String) -> Result<(), SessionError> {
        // 门禁 1：锁定或缺失
        self.identities.ensure_unlocked()?;
        if !self.identities.contains(&id) {
            return Err(SessionError::IdentityNotFound(id));
        }
        // 门禁 2：唯一身份禁止删除
        if self.identities.count() <= 1 {
            return Err(SessionError::IdentityIsLast);
        }
        // 门禁 3：正在执行安全等级提升（须先于使用中检查，避免 upgrade_retry_target 误归类为 IdentityInUse）
        if self.reconnect.identity_upgrade_identity_id() == Some(id.as_str()) {
            return Err(SessionError::IdentityUpgrading);
        }
        // 门禁 4：正在被活跃连接、连接中或重连中会话使用
        if self.is_identity_in_use(&id) {
            return Err(SessionError::IdentityInUse);
        }

        // 先提交身份删除，确保 index.json 写盘失败时不破坏既有服务器绑定。
        let switched_nickname = self.identities.delete_identity(&id)?;

        // 身份已提交删除后，再解除绑定该身份的服务器档案（secret_mutated = false，密钥库锁定时也放行）。
        // 若保存失败仅记 WARN，不阻塞已提交的身份删除（建连时对缺失绑定有告警回退兜底）。
        let mut next_registry = self.registry.clone();
        let unbound_servers = next_registry.clear_identity_binding(&id);
        let mut servers_updated = false;
        if unbound_servers {
            if self.store_path.as_os_str().is_empty() {
                self.registry = next_registry;
                servers_updated = true;
            } else {
                match SettingsManager::save_servers(next_registry.profiles().to_vec(), false) {
                    Ok(()) => {
                        self.registry = next_registry;
                        servers_updated = true;
                    }
                    Err(err) => {
                        let mapped = map_secret_store_error(err);
                        tracing::warn!(
                            target: "session",
                            deleted_identity_id = %id,
                            code = command_error_code(&mapped),
                            error = %mapped,
                            "identity deleted but failed to persist cleared server bindings"
                        );
                    }
                }
            }
        }

        if let Some(nickname) = switched_nickname {
            self.mirror_active_nickname_to_settings(&nickname);
        }
        self.media
            .clear_self_avatar_snapshot(self.store_path.clone(), id.clone());
        if servers_updated {
            self.emit(SessionEvent::Servers(self.registry.profiles().to_vec()));
        }
        self.emit(SessionEvent::Identities(self.identities.view()));
        tracing::info!(
            target: "session",
            deleted_identity_id = %id,
            unbound_servers,
            servers_updated,
            remaining = self.identities.count(),
            active_identity_id = %self.identities.active_identity_id(),
            "local identity deleted"
        );
        Ok(())
    }

    pub(in crate::actor) async fn preview_ts3_identity_import(
        &self,
        path: String,
    ) -> Result<Ts3IdentityImportPreview, SessionError> {
        let parsed = parse_ts3_ini_async(path).await?;
        let preview = self.identities.preview_ts3_import(&parsed);
        tracing::info!(
            target: "session",
            security_level = preview.security_level,
            duplicate = preview.duplicate_identity_id.is_some(),
            "TS3 identity import previewed"
        );
        Ok(preview)
    }

    pub(in crate::actor) async fn import_ts3_identity(
        &mut self,
        path: String,
        nickname: Option<String>,
        set_active: bool,
    ) -> Result<IdentityView, SessionError> {
        self.identities.ensure_unlocked()?;
        let parsed = parse_ts3_ini_async(path).await?;
        let imported = self
            .identities
            .import_identity(parsed, nickname, set_active)?;
        if set_active {
            self.mirror_active_nickname_to_settings(&imported.nickname);
        }
        self.emit(SessionEvent::Identities(self.identities.view()));
        tracing::info!(
            target: "session",
            identity_id = %imported.id,
            security_level = imported.security_level,
            set_active,
            total = self.identities.count(),
            "TS3 identity imported"
        );
        Ok(imported)
    }
}
