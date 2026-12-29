//! 成员头像同步/拉取与自头像上传/删除。

use super::super::*;
use super::*;

impl Actor {
    pub(in crate::actor) fn sync_avatar_hashes_from_clients(&mut self, clients: &[ClientInfo]) {
        let mut by_uid: HashMap<&str, Option<String>> = HashMap::new();
        for client in clients {
            let Some(uid) = client.uid.as_deref().filter(|uid| !uid.is_empty()) else {
                continue;
            };
            let next = client.avatar_hash.as_ref().filter(|s| !s.is_empty());
            by_uid
                .entry(uid)
                .and_modify(|current| {
                    if current.is_none()
                        && let Some(hash) = next
                    {
                        *current = Some(hash.clone());
                    }
                })
                .or_insert_with(|| next.cloned());
        }
        for (uid, hash) in by_uid {
            self.record_avatar_hash(uid, hash, false);
        }
    }

    pub(in crate::actor) fn sync_avatar_hash_from_join(
        &mut self,
        uid: &str,
        avatar_hash: Option<String>,
    ) {
        tracing::debug!(
            target: "session",
            uid,
            avatar_hash = ?avatar_hash,
            "client joined with avatar flag"
        );
        self.record_avatar_hash(uid, avatar_hash, true);
    }

    pub(in crate::actor) fn sync_avatar_hash_from_update(
        &mut self,
        uid: &str,
        avatar_hash: Option<String>,
    ) {
        self.record_avatar_hash(uid, avatar_hash, true);
    }

    pub(in crate::actor) fn record_avatar_hash(
        &mut self,
        uid: &str,
        next: Option<String>,
        emit_on_initial_some: bool,
    ) {
        if self
            .media
            .record_avatar_hash(uid, next, emit_on_initial_some)
        {
            if let Some(server_id) = self.active_server_id.clone() {
                self.media.avatar_disk.remove_uid(
                    self.store_path.clone(),
                    server_id,
                    uid.to_owned(),
                );
            }
            self.emit_ui_avatar_updated(uid.to_owned());
        }
    }

    pub(in crate::actor) fn fetch_avatar(
        &mut self,
        uid: String,
        reply: oneshot::Sender<Result<Option<Vec<u8>>, SessionError>>,
    ) {
        let Some(server_id) = self.active_server_id.clone() else {
            let _ = reply.send(Err(SessionError::NotConnected));
            return;
        };
        let avatar_hash = match self.media.avatar_hash(&uid) {
            Some(None) => {
                let _ = reply.send(Ok(None));
                return;
            }
            Some(Some(hash)) => Some(hash.clone()),
            None => None,
        };
        if self.media.avatar_negative_cache.contains(&uid) {
            let _ = reply.send(Ok(None));
            return;
        }
        if let Some(err) = self
            .media
            .active_avatar_cooldown_error(&uid, tokio::time::Instant::now())
        {
            let _ = reply.send(Err(err));
            return;
        }
        let use_s3 = self.client.as_ref().is_some_and(|client| {
            matches!(
                TransferTransport::for_capabilities(&client.server_capabilities()),
                TransferTransport::S3
            )
        });
        let remote_path = match if use_s3 {
            tsclient_rs::s3_avatar_path(&uid)
        } else {
            tsclient_rs::classic_avatar_path(&uid)
        } {
            Ok(path) => path,
            Err(err) => {
                let _ = reply.send(Err(SessionError::Transfer(err.to_string())));
                return;
            }
        };
        if avatar_hash.is_none() {
            self.media.avatars_fetched_without_hash.insert(uid.clone());
        }
        let epoch = self.connection_epoch;
        let revision = self.media.avatar_revision(&uid);
        let key = (epoch, server_id.clone(), uid.clone(), revision);
        if !self.media.register_avatar_waiter(key, reply) {
            return;
        }
        let signals = self.signals.clone();
        self.media.avatar_disk.load_hit(
            self.store_path.clone(),
            server_id.clone(),
            uid.clone(),
            avatar_hash.clone(),
            move |bytes| {
                let _ = signals.send(SessionSignal::AvatarDiskLoaded(AvatarDiskLoad {
                    epoch,
                    server_id,
                    uid,
                    revision,
                    avatar_hash,
                    remote_path,
                    bytes,
                }));
            },
        );
    }

    pub(in crate::actor) fn handle_avatar_disk_loaded(&mut self, load: AvatarDiskLoad) {
        let AvatarDiskLoad {
            epoch,
            server_id,
            uid,
            revision,
            avatar_hash,
            remote_path,
            bytes,
        } = load;
        let key = (epoch, server_id.clone(), uid.clone(), revision);
        if epoch != self.connection_epoch
            || self.active_server_id.as_deref() != Some(server_id.as_str())
        {
            self.media.fail_avatar_waiters(&key);
            return;
        }
        if self.media.avatar_revision(&uid) != revision {
            if let Some(waiters) = self.media.take_in_flight_avatar(&key) {
                for reply in waiters {
                    self.fetch_avatar(uid.clone(), reply);
                }
            }
            return;
        }
        if let Some(bytes) = bytes {
            self.media.avatar_cooldowns.remove(&uid);
            if self.self_uid_from_snapshot().as_deref() == Some(uid.as_str())
                && let Some(identity_id) = self.active_connection_identity_id.clone()
            {
                self.media.avatar_disk.save_self_snapshot(
                    self.store_path.clone(),
                    identity_id,
                    bytes.clone(),
                );
            }
            if let Some(waiters) = self.media.take_in_flight_avatar(&key) {
                for reply in waiters {
                    let _ = reply.send(Ok(Some(bytes.clone())));
                }
            }
            return;
        }
        if !self.media.has_in_flight_avatar(&key) {
            return;
        }
        self.dispatch_avatar_remote_attempt(
            epoch,
            server_id,
            uid,
            revision,
            avatar_hash,
            remote_path,
            0,
        );
    }

    #[allow(clippy::too_many_arguments)]
    pub(in crate::actor) fn dispatch_avatar_remote_attempt(
        &mut self,
        epoch: u64,
        server_id: String,
        uid: String,
        revision: u64,
        avatar_hash: Option<String>,
        remote_path: String,
        attempt: u8,
    ) {
        let (tx, rx) = oneshot::channel();
        self.media
            .enqueue_image_with_priority(&remote_path, ImagePriority::Low, tx, 0);
        let signals = self.signals.clone();
        tokio::task::spawn_local(async move {
            let result = match rx.await {
                Ok(result) => result,
                Err(_) => Err(ImageFetchError::Permanent(SessionError::NotConnected)),
            };
            let _ = signals.send(SessionSignal::AvatarFetched(AvatarFetchOutcome {
                epoch,
                server_id,
                uid,
                revision,
                avatar_hash,
                remote_path,
                attempt,
                result,
            }));
        });
    }

    pub(in crate::actor) fn handle_avatar_fetched(&mut self, outcome: AvatarFetchOutcome) {
        let AvatarFetchOutcome {
            epoch,
            server_id,
            uid,
            revision,
            avatar_hash,
            remote_path,
            attempt,
            result,
        } = outcome;
        let key = (epoch, server_id.clone(), uid.clone(), revision);
        if !self.media.has_in_flight_avatar(&key) {
            return;
        }
        if epoch != self.connection_epoch
            || self.active_server_id.as_deref() != Some(server_id.as_str())
        {
            self.media.fail_avatar_waiters(&key);
            return;
        }
        if self.media.avatar_revision(&uid) != revision {
            if let Some(waiters) = self.media.take_in_flight_avatar(&key) {
                for reply in waiters {
                    self.fetch_avatar(uid.clone(), reply);
                }
            }
            return;
        }
        if let Err(ImageFetchError::Transient(ref reason)) = result
            && reason.is_prompt_retryable()
            && attempt < MAX_AVATAR_TRANSIENT_RETRIES
        {
            let wait = if matches!(reason, ImageTransientReason::ServerBusy(_)) {
                AVATAR_TRANSIENT_RETRY_DELAY.max(
                    self.media
                        .pacer
                        .remaining_pause(tokio::time::Instant::now()),
                )
            } else {
                AVATAR_TRANSIENT_RETRY_DELAY
            };
            let signals = self.signals.clone();
            tokio::task::spawn_local(async move {
                tokio::time::sleep(wait).await;
                let _ = signals.send(SessionSignal::RetryAvatarFetch(AvatarRetry {
                    epoch,
                    server_id,
                    uid,
                    revision,
                    avatar_hash,
                    remote_path,
                    attempt: attempt + 1,
                }));
            });
            return;
        }
        let Some(waiters) = self.media.take_in_flight_avatar(&key) else {
            return;
        };
        match result {
            Ok(bytes) => {
                self.media.avatar_cooldowns.remove(&uid);
                if self.self_uid_from_snapshot().as_deref() == Some(uid.as_str())
                    && let Some(identity_id) = self.active_connection_identity_id.clone()
                {
                    self.media.avatar_disk.save_self_snapshot(
                        self.store_path.clone(),
                        identity_id,
                        bytes.clone(),
                    );
                }
                self.media.avatar_disk.save(
                    self.store_path.clone(),
                    server_id,
                    uid,
                    avatar_hash,
                    bytes.clone(),
                );
                for reply in waiters {
                    let _ = reply.send(Ok(Some(bytes.clone())));
                }
            }
            Err(ImageFetchError::NotFound(_) | ImageFetchError::PermissionDenied(_)) => {
                self.media.mark_avatar_not_found(uid);
                for reply in waiters {
                    let _ = reply.send(Ok(None));
                }
            }
            Err(error @ (ImageFetchError::Transient(_) | ImageFetchError::Permanent(_))) => {
                let error = error.into_session_error();
                if !matches!(error, SessionError::NotConnected) {
                    self.media.record_avatar_failure_cooldown(
                        &uid,
                        &error,
                        tokio::time::Instant::now(),
                    );
                    self.emit(SessionEvent::Log {
                        level: "warn".into(),
                        message: format!("failed to fetch avatar for {uid}: {error}"),
                    });
                }
                for reply in waiters {
                    let _ = reply.send(Err(clone_image_error(&error)));
                }
            }
        }
    }

    pub(in crate::actor) fn handle_retry_avatar_fetch(&mut self, retry: AvatarRetry) {
        let AvatarRetry {
            epoch,
            server_id,
            uid,
            revision,
            avatar_hash,
            remote_path,
            attempt,
        } = retry;
        let key = (epoch, server_id.clone(), uid.clone(), revision);
        if !self.media.has_in_flight_avatar(&key) {
            return;
        }
        if epoch != self.connection_epoch
            || self.active_server_id.as_deref() != Some(server_id.as_str())
        {
            self.media.fail_avatar_waiters(&key);
            return;
        }
        if self.media.avatar_revision(&uid) != revision {
            if let Some(waiters) = self.media.take_in_flight_avatar(&key) {
                for reply in waiters {
                    self.fetch_avatar(uid.clone(), reply);
                }
            }
            return;
        }
        self.dispatch_avatar_remote_attempt(
            epoch,
            server_id,
            uid,
            revision,
            avatar_hash,
            remote_path,
            attempt,
        );
    }

    pub(in crate::actor) async fn upload_avatar(
        &mut self,
        bytes: Vec<u8>,
    ) -> Result<(), SessionError> {
        let size = bytes.len();
        let result = self.upload_avatar_inner(bytes).await;
        if let Err(error) = &result {
            tracing::warn!(
                target: "session",
                op = "upload_avatar",
                bytes = size,
                error = %error,
                "avatar upload failed"
            );
        }
        result
    }

    async fn upload_avatar_inner(&mut self, bytes: Vec<u8>) -> Result<(), SessionError> {
        let client = self.connected()?;
        if !crate::media::is_supported_avatar_image(&bytes) {
            return Err(SessionError::AvatarUnsupportedFormat);
        }
        let limit =
            crate::channel_tools::avatar_size_limit(&client, self.directory.channel_tools_mut())
                .await;
        crate::media::validate_avatar_size(bytes.len(), limit)?;
        let uid = self.self_uid(&client).await?;
        let max_size = known_avatar_limit(limit).map(|value| value as usize);
        let md5 = if client.server_capabilities().supports_s3() {
            let options = tsclient_rs::S3AvatarOptions {
                uid: Some(uid.clone()),
                timeout_ms: None,
                transfer: tsclient_rs::S3TransferOptions {
                    http_client: Some(crate::downloads::s3_http_client()),
                    // 允许 TS6 服务器配置局域网或本地 HTTP S3 存储；客户端已禁用重定向。
                    allow_insecure_http: Some(true),
                    ..Default::default()
                },
            };
            match tsclient_rs::upload_s3_avatar(&client, &bytes, &options).await {
                Ok(md5) => md5,
                Err(error) => {
                    self.emit(SessionEvent::Log {
                        level: "warn".into(),
                        message: format!("S3 avatar upload failed: {error}"),
                    });
                    return Err(classify_avatar_error(error, limit));
                }
            }
        } else {
            let host = {
                let target = self
                    .transfer_target
                    .as_ref()
                    .ok_or(SessionError::NotConnected)?;
                let transfer_host = client
                    .remote_host()
                    .filter(|host| !host.is_empty())
                    .unwrap_or_else(|| target.host.clone());
                if let Err(error) = proto::check_transfer_host(target, &transfer_host) {
                    tracing::warn!(
                        target: "session",
                        expected = %target.host,
                        actual = %transfer_host,
                        error = %error,
                        "self avatar upload rejected: transfer host mismatch"
                    );
                    return Err(SessionError::AvatarUnavailable);
                }
                transfer_host
            };
            let options = tsclient_rs::AvatarTransferOptions {
                host: Some(host),
                max_size,
                uid: Some(uid.clone()),
                ..Default::default()
            };
            match tsclient_rs::upload_avatar(&client, &bytes, &options).await {
                Ok(md5) => md5,
                Err(error) => {
                    self.emit(SessionEvent::Log {
                        level: "warn".into(),
                        message: format!("avatar upload failed: {error}"),
                    });
                    return Err(classify_avatar_error(error, limit));
                }
            }
        };
        tracing::info!(
            target: "session",
            bytes = bytes.len(),
            transport = if client.server_capabilities().supports_s3() { "s3" } else { "tcp" },
            "avatar uploaded"
        );
        self.apply_avatar_upload(&uid, md5, bytes);
        Ok(())
    }

    pub(in crate::actor) async fn delete_avatar(&mut self) -> Result<(), SessionError> {
        let result = self.delete_avatar_inner().await;
        if let Err(error) = &result {
            tracing::warn!(
                target: "session",
                op = "delete_avatar",
                error = %error,
                "avatar delete failed"
            );
        }
        result
    }

    async fn delete_avatar_inner(&mut self) -> Result<(), SessionError> {
        let client = self.connected()?;
        let uid = self.self_uid(&client).await?;
        if client.server_capabilities().supports_s3() {
            let options = tsclient_rs::S3AvatarOptions {
                uid: Some(uid.clone()),
                ..Default::default()
            };
            if let Err(error) = tsclient_rs::remove_s3_avatar(&client, &options).await {
                self.emit(SessionEvent::Log {
                    level: "warn".into(),
                    message: format!("S3 avatar delete failed: {error}"),
                });
                return Err(classify_avatar_error(error, None));
            }
        } else if let Err(error) = tsclient_rs::remove_avatar(&client).await {
            self.emit(SessionEvent::Log {
                level: "warn".into(),
                message: format!("avatar delete failed: {error}"),
            });
            return Err(classify_avatar_error(error, None));
        }
        tracing::info!(
            target: "session",
            transport = if client.server_capabilities().supports_s3() { "s3" } else { "tcp" },
            "avatar deleted"
        );
        self.apply_avatar_delete(&uid);
        Ok(())
    }

    fn self_uid_from_snapshot(&self) -> Option<String> {
        let self_id = self.self_client_id?;
        self.directory.snapshot_client_uid(self_id)
    }

    async fn self_uid(&mut self, client: &Client) -> Result<String, SessionError> {
        let client_uid = client.uid();
        if !client_uid.is_empty() && tsclient_rs::avatar_file_name(&client_uid).is_ok() {
            return Ok(client_uid);
        }
        let Some(self_id) = self.self_client_id else {
            return Err(SessionError::AvatarUnavailable);
        };
        if let Some(uid) = self.directory.snapshot_client_uid(self_id)
            && tsclient_rs::avatar_file_name(&uid).is_ok()
        {
            return Ok(uid);
        }
        let info = match tsclient_rs::get_client_info(client, self_id).await {
            Ok(info) => info,
            Err(error) => {
                self.emit(SessionEvent::Log {
                    level: "warn".into(),
                    message: format!("failed to resolve the avatar client uid: {error}"),
                });
                return Err(SessionError::AvatarUnavailable);
            }
        };
        let uid = info
            .get("client_unique_identifier")
            .cloned()
            .unwrap_or_default();
        if uid.is_empty() || tsclient_rs::avatar_file_name(&uid).is_err() {
            return Err(SessionError::AvatarUnavailable);
        }
        Ok(uid)
    }

    pub(super) fn apply_avatar_upload(&mut self, uid: &str, md5: String, bytes: Vec<u8>) {
        // 上传已确认成功，负缓存与冷却不应再阻止读取。
        self.media.clear_avatar_failure_state(uid);
        let unchanged = matches!(self.media.avatar_hash(uid), Some(Some(hash)) if hash == &md5);
        if unchanged {
            // 同图重传时 hash 不变，仍要清旧缓存并广播一次让 UI 重新读取新写入的缓存。
            if let Some(server_id) = self.active_server_id.clone() {
                self.media.avatar_disk.remove_uid(
                    self.store_path.clone(),
                    server_id,
                    uid.to_owned(),
                );
            }
            self.media.bump_avatar_revision(uid);
            self.emit_ui_avatar_updated(uid.to_owned());
        } else {
            // 先应用 hash 让 record_avatar_hash 清旧缓存并广播；再入队 save，
            // 磁盘队列顺序为 remove -> save，后续 load_hit 能命中新图。
            self.record_avatar_hash(uid, Some(md5.clone()), true);
        }
        if let Some(identity_id) = self.active_connection_identity_id.clone() {
            self.media.avatar_disk.save_self_snapshot(
                self.store_path.clone(),
                identity_id,
                bytes.clone(),
            );
        }
        if let Some(server_id) = self.active_server_id.clone() {
            self.media.avatar_disk.save(
                self.store_path.clone(),
                server_id,
                uid.to_owned(),
                Some(md5),
                bytes,
            );
        }
    }

    pub(super) fn apply_avatar_delete(&mut self, uid: &str) {
        // 删除结果已由服务器确认，负缓存与冷却不应再阻止后续读取。
        self.media.clear_avatar_failure_state(uid);
        if let Some(identity_id) = self.active_connection_identity_id.clone() {
            self.media
                .avatar_disk
                .clear_self_snapshot(self.store_path.clone(), identity_id);
        }
        self.record_avatar_hash(uid, None, true);
    }
}

fn known_avatar_limit(limit: Option<i32>) -> Option<u64> {
    match limit {
        Some(value) if value > 0 => Some((value as u64).min(crate::media::MAX_AVATAR_BYTES as u64)),
        _ => None,
    }
}

pub(super) fn classify_avatar_error(error: tsclient_rs::Error, limit: Option<i32>) -> SessionError {
    if let tsclient_rs::Error::S3Transfer(ref s3_err) = error {
        return match s3_err.status {
            Some(401 | 403) => SessionError::AvatarPermissionDenied,
            Some(413) => SessionError::AvatarTooLarge {
                max_bytes: known_avatar_limit(limit),
            },
            _ => SessionError::AvatarUnavailable,
        };
    }
    match error.error_code() {
        Some(tsclient_rs::ErrorCode::PermissionInvalidSize) => SessionError::AvatarTooLarge {
            max_bytes: known_avatar_limit(limit),
        },
        Some(
            tsclient_rs::ErrorCode::PermissionsClientInsufficient
            | tsclient_rs::ErrorCode::FileInvalidPermissions
            | tsclient_rs::ErrorCode::Permissions,
        ) => SessionError::AvatarPermissionDenied,
        _ => SessionError::AvatarUnavailable,
    }
}
