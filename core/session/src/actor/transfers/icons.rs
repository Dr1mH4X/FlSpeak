//! 服务器图标、频道图标与服务端图片串行下载队列。

use super::super::*;
use super::*;

impl Actor {
    pub(super) fn icon_remote_path(&self, icon_id: u32) -> String {
        let use_s3 = self.client.as_ref().is_some_and(|client| {
            matches!(
                TransferTransport::for_capabilities(&client.server_capabilities()),
                TransferTransport::S3
            )
        });
        if use_s3 {
            tsclient_rs::s3_icon_path(icon_id)
        } else {
            tsclient_rs::classic_icon_path(icon_id)
        }
    }

    pub(in crate::actor) fn fetch_remote_icon(
        &mut self,
        icon_id: u32,
        reply: oneshot::Sender<Result<Vec<u8>, SessionError>>,
    ) {
        if icon_id == 0 {
            let _ = reply.send(Err(SessionError::Transfer(
                "icon id must be nonzero".into(),
            )));
            return;
        }
        let remote_path = self.icon_remote_path(icon_id);
        let (tx, rx) = oneshot::channel();
        self.media.enqueue_image_with_priority(
            &remote_path,
            ImagePriority::High,
            tx,
            ICON_PREEMPT_RETRIES,
        );
        tokio::task::spawn_local(async move {
            let result = match rx.await {
                Ok(outcome) => outcome.map_err(ImageFetchError::into_session_error),
                Err(_) => Err(SessionError::NotConnected),
            };
            let _ = reply.send(result);
        });
    }

    pub(in crate::actor) fn fetch_channel_icon(
        &mut self,
        icon_id: u32,
        reply: oneshot::Sender<Result<Vec<u8>, SessionError>>,
    ) {
        if icon_id == 0 {
            let _ = reply.send(Err(SessionError::Transfer(
                "icon id must be nonzero".into(),
            )));
            return;
        }
        let Some(server_id) = self.active_server_id.clone() else {
            let _ = reply.send(Err(SessionError::NotConnected));
            return;
        };
        let epoch = self.connection_epoch;
        let key = (epoch, server_id.clone(), icon_id);
        if !self.media.register_channel_icon_waiter(key, reply) {
            return;
        }
        let signals = self.signals.clone();
        let store_path = self.store_path.clone();
        let disk_server_id = server_id.clone();
        self.media
            .icon_disk
            .load_channel_icon(store_path, disk_server_id, icon_id, move |bytes| {
                let _ = signals.send(SessionSignal::ChannelIconDiskLoaded {
                    epoch,
                    server_id,
                    icon_id,
                    bytes,
                });
            });
    }

    pub(in crate::actor) fn handle_channel_icon_disk_loaded(
        &mut self,
        epoch: u64,
        server_id: String,
        icon_id: u32,
        bytes: Option<Vec<u8>>,
    ) {
        let key = (epoch, server_id.clone(), icon_id);
        if !self.media.has_in_flight_channel_icon(&key) {
            return;
        }
        if epoch != self.connection_epoch
            || self.active_server_id.as_deref() != Some(server_id.as_str())
        {
            self.media.fail_channel_icon_waiters(&key);
            return;
        }
        if let Some(bytes) = bytes {
            if let Some(waiters) = self.media.take_channel_icon_waiters(&key) {
                for reply in waiters {
                    let _ = reply.send(Ok(bytes.clone()));
                }
            }
            return;
        }
        self.dispatch_channel_icon_attempt(epoch, server_id, icon_id, 0);
    }

    pub(in crate::actor) fn dispatch_channel_icon_attempt(
        &mut self,
        epoch: u64,
        server_id: String,
        icon_id: u32,
        attempt: u8,
    ) {
        let remote_path = self.icon_remote_path(icon_id);
        let (tx, rx) = oneshot::channel();
        self.media
            .enqueue_image(&remote_path, tx, ICON_PREEMPT_RETRIES);
        let signals = self.signals.clone();
        tokio::task::spawn_local(async move {
            let result = match rx.await {
                Ok(result) => result,
                Err(_) => Err(ImageFetchError::Permanent(SessionError::NotConnected)),
            };
            let _ = signals.send(SessionSignal::ChannelIconFetched {
                epoch,
                server_id,
                icon_id,
                attempt,
                result,
            });
        });
    }

    pub(in crate::actor) fn handle_channel_icon_fetched(
        &mut self,
        epoch: u64,
        server_id: String,
        icon_id: u32,
        attempt: u8,
        result: Result<Vec<u8>, ImageFetchError>,
    ) {
        let key = (epoch, server_id.clone(), icon_id);
        if !self.media.has_in_flight_channel_icon(&key) {
            return;
        }
        if epoch != self.connection_epoch
            || self.active_server_id.as_deref() != Some(server_id.as_str())
        {
            self.media.fail_channel_icon_waiters(&key);
            return;
        }
        if let Err(ref err) = result
            && let Some(delay) = channel_icon_retry_delay(attempt, err)
        {
            let wait = if matches!(
                err,
                ImageFetchError::Transient(ImageTransientReason::ServerBusy(_))
            ) {
                delay.max(
                    self.media
                        .pacer
                        .remaining_pause(tokio::time::Instant::now()),
                )
            } else {
                delay
            };
            let signals = self.signals.clone();
            tokio::task::spawn_local(async move {
                tokio::time::sleep(wait).await;
                let _ = signals.send(SessionSignal::RetryChannelIcon {
                    epoch,
                    server_id,
                    icon_id,
                    attempt: attempt + 1,
                });
            });
            return;
        }
        let Some(waiters) = self.media.take_channel_icon_waiters(&key) else {
            return;
        };
        match result {
            Ok(bytes) => {
                self.media.icon_disk.save_channel_icon(
                    self.store_path.clone(),
                    server_id,
                    icon_id,
                    bytes.clone(),
                );
                for reply in waiters {
                    let _ = reply.send(Ok(bytes.clone()));
                }
            }
            Err(error) => {
                let error = error.into_session_error();
                if !matches!(error, SessionError::NotConnected) {
                    self.emit(SessionEvent::Log {
                        level: "warn".into(),
                        message: format!("failed to fetch channel icon {icon_id}: {error}"),
                    });
                }
                for reply in waiters {
                    let _ = reply.send(Err(clone_image_error(&error)));
                }
            }
        }
    }

    pub(in crate::actor) fn handle_retry_channel_icon(
        &mut self,
        epoch: u64,
        server_id: String,
        icon_id: u32,
        attempt: u8,
    ) {
        let key = (epoch, server_id.clone(), icon_id);
        if !self.media.has_in_flight_channel_icon(&key) {
            return;
        }
        if epoch != self.connection_epoch
            || self.active_server_id.as_deref() != Some(server_id.as_str())
        {
            self.media.fail_channel_icon_waiters(&key);
            return;
        }
        self.dispatch_channel_icon_attempt(epoch, server_id, icon_id, attempt);
    }

    pub(in crate::actor) fn sync_server_icon(&mut self, server_id: String, icon_id: Option<u32>) {
        let icon_id = icon_id.filter(|&id| id != 0);
        self.media.active_server_icon_id = icon_id;
        let Some(icon_id) = icon_id else {
            self.media.fetching_server_icon = None;
            let (removed, index) = self.media.icons.clear_server_icon_in_memory(&server_id);
            self.media.icon_disk.clear_server_icon(
                self.store_path.clone(),
                server_id.clone(),
                removed,
                index,
            );
            if removed {
                self.emit(SessionEvent::ServerIconUpdated {
                    server_id,
                    bytes: None,
                });
            }
            return;
        };
        if self.media.icons.has_server_icon(&server_id, icon_id) {
            return;
        }
        if self
            .media
            .fetching_server_icon
            .as_ref()
            .is_some_and(|(epoch, id, icon)| {
                *epoch == self.connection_epoch && id == &server_id && *icon == icon_id
            })
        {
            return;
        }
        let epoch = self.connection_epoch;
        self.media.fetching_server_icon = Some((epoch, server_id.clone(), icon_id));
        let (reply, rx) = oneshot::channel();
        self.fetch_remote_icon(icon_id, reply);
        let signals = self.signals.clone();
        tokio::task::spawn_local(async move {
            let result = match rx.await {
                Ok(result) => result,
                Err(_) => Err(SessionError::NotConnected),
            };
            let _ = signals.send(SessionSignal::ServerIconFetched {
                epoch,
                server_id,
                icon_id,
                result,
            });
        });
    }

    pub(in crate::actor) fn handle_server_icon_fetched(
        &mut self,
        epoch: u64,
        server_id: String,
        icon_id: u32,
        result: Result<Vec<u8>, SessionError>,
    ) {
        if epoch != self.connection_epoch
            || self.active_server_id.as_deref() != Some(server_id.as_str())
            || self.media.active_server_icon_id != Some(icon_id)
        {
            return;
        }
        self.media.fetching_server_icon = None;
        match result {
            Ok(bytes) => {
                match self.media.icons.upsert_server_icon_in_memory(
                    &server_id,
                    icon_id,
                    bytes.clone(),
                ) {
                    Ok(index) => {
                        self.media.icon_disk.save_server_icon(
                            self.store_path.clone(),
                            server_id.clone(),
                            bytes.clone(),
                            index,
                        );
                    }
                    Err(error) => {
                        self.emit(SessionEvent::Log {
                            level: "warn".into(),
                            message: format!("failed to save the server icon cache: {error}"),
                        });
                    }
                }
                self.emit(SessionEvent::ServerIconUpdated {
                    server_id,
                    bytes: Some(bytes),
                });
            }
            Err(error) => {
                if !matches!(error, SessionError::NotConnected) {
                    self.emit(SessionEvent::Log {
                        level: "warn".into(),
                        message: format!("failed to fetch server icon {icon_id}: {error}"),
                    });
                }
            }
        }
    }

    pub(in crate::actor) fn start_next_image(&mut self) {
        let now = tokio::time::Instant::now();
        if !self.media.can_start_next_image(now) {
            return;
        }
        let Some(pending) = self.media.pop_next_image() else {
            return;
        };
        let client = match self.connected() {
            Ok(client) => client,
            Err(error) => {
                let _ = pending.reply.send(Err(ImageFetchError::Permanent(error)));
                return;
            }
        };
        let use_s3 = matches!(
            TransferTransport::for_capabilities(&client.server_capabilities()),
            TransferTransport::S3
        );
        let tcp_host = if use_s3 {
            None
        } else {
            match self.verified_tcp_transfer_host(&client) {
                Ok(host) => Some(host),
                Err(error) => {
                    let _ = pending.reply.send(Err(ImageFetchError::Permanent(error)));
                    return;
                }
            }
        };
        self.media.pacer.record_dispatch(now);
        let remote_path = pending.remote_path;
        let path = remote_path.clone();
        self.media.set_active_image(ActiveImage {
            remote_path,
            priority: pending.priority,
            reply: pending.reply,
            preempt_retries: pending.preempt_retries,
            negotiation: Box::pin(async move {
                if use_s3 {
                    let info = tokio::time::timeout(
                        Duration::from_secs(5),
                        tsclient_rs::init_s3_file_download(
                            &client,
                            0,
                            &path,
                            &tsclient_rs::S3FileOptions {
                                password: None,
                                timeout_ms: Some(5_000),
                                ..Default::default()
                            },
                        ),
                    )
                    .await
                    .map_err(|_| ImageFetchError::Transient(ImageTransientReason::Timeout))?
                    .map_err(classify_image_protocol_error)?;
                    validate_s3_presigned_url(&info.url).map_err(ImageFetchError::Permanent)?;
                    return Ok(NegotiatedImage::S3 { info });
                }
                let host =
                    tcp_host.ok_or(ImageFetchError::Permanent(SessionError::NotConnected))?;
                let info = tokio::time::timeout(
                    Duration::from_secs(5),
                    tsclient_rs::init_file_download(
                        &*client,
                        0,
                        &path,
                        &tsclient_rs::FileDownloadOptions {
                            password: None,
                            seek_position: 0,
                            timeout_ms: Some(5_000),
                            ..Default::default()
                        },
                    ),
                )
                .await
                .map_err(|_| ImageFetchError::Transient(ImageTransientReason::Timeout))?
                .map_err(classify_image_protocol_error)?;
                validate_port(info.port).map_err(ImageFetchError::Permanent)?;
                if info.size == 0 || info.size > MAX_SERVER_IMAGE_BYTES as u64 {
                    return Err(ImageFetchError::Permanent(SessionError::Transfer(
                        "image size must be between 1 byte and 1 MiB".into(),
                    )));
                }
                Ok(NegotiatedImage::Tcp { host, info })
            }),
        });
    }

    pub(in crate::actor) fn finish_server_image(
        &mut self,
        negotiated: Result<NegotiatedImage, ImageFetchError>,
        reply: oneshot::Sender<Result<Vec<u8>, ImageFetchError>>,
    ) {
        let negotiated = match negotiated {
            Ok(value) => {
                self.media.pacer.on_success();
                value
            }
            Err(error) => {
                if matches!(
                    error,
                    ImageFetchError::Transient(ImageTransientReason::ServerBusy(_))
                ) {
                    self.media.pacer.on_flood_524(tokio::time::Instant::now());
                }
                let _ = reply.send(Err(error));
                return;
            }
        };
        let epoch = self.connection_epoch;
        let disconnect_rx = self.disconnect_rx.clone();
        // 仅数据面（TCP 或 S3 HTTP）离开 actor；控制面协商仍在命令队列中串行执行。
        tokio::task::spawn_local(async move {
            let abort = AbortSignal::new();
            let abort_on_disconnect = abort.clone();
            let download = async {
                match negotiated {
                    NegotiatedImage::Tcp { host, info } => {
                        let mut bytes = Vec::with_capacity(info.size as usize);
                        let options = tsclient_rs::FileTransferOptions {
                            signal: Some(abort.clone()),
                            ..Default::default()
                        };
                        tsclient_rs::download_file_data(&host, &info, &mut bytes, &options)
                            .await
                            .map_err(classify_image_protocol_error)?;
                        Ok(bytes)
                    }
                    NegotiatedImage::S3 { info } => {
                        let mut writer = LimitedVecWriter::new(MAX_SERVER_IMAGE_BYTES);
                        let options = tsclient_rs::S3DownloadDataOptions {
                            seek_position: 0,
                            transfer: tsclient_rs::S3TransferOptions {
                                http_client: Some(crate::downloads::s3_http_client()),
                                // URL 已由 validate_s3_presigned_url 校验协议与非空主机，允许局域网或自建 HTTP S3。
                                allow_insecure_http: Some(true),
                                signal: Some(abort.clone()),
                            },
                        };
                        tsclient_rs::download_s3_file_data(&info, &mut writer, &options)
                            .await
                            .map_err(classify_image_protocol_error)?;
                        if writer.buf.is_empty() || writer.buf.len() > MAX_SERVER_IMAGE_BYTES {
                            return Err(ImageFetchError::Permanent(SessionError::Transfer(
                                "image size must be between 1 byte and 1 MiB".into(),
                            )));
                        }
                        Ok(writer.buf)
                    }
                }
            };
            let outcome = tokio::select! {
                biased;
                _ = wait_for_epoch_change(disconnect_rx, epoch) => {
                    abort_on_disconnect.abort();
                    Err(ImageFetchError::Permanent(SessionError::NotConnected))
                }
                res = tokio::time::timeout(Duration::from_secs(20), download) => {
                    res.unwrap_or(Err(ImageFetchError::Transient(ImageTransientReason::Timeout)))
                }
            };
            let _ = reply.send(outcome);
        });
    }
}
