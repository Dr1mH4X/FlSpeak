//! 频道聊天图片上传、目录解析与并发限流下载。

use super::super::*;
use super::*;

impl Actor {
    /// 将聊天图片上传至当前所在频道的文件区（TS6 S3 自动走 S3，否则走 TCP）。
    pub(in crate::actor) async fn upload_channel_image(
        &mut self,
        channel_id: u64,
        bytes: Vec<u8>,
        password: Option<String>,
        on_progress: Option<crate::media::ProgressCallback>,
    ) -> Result<String, SessionError> {
        let size = bytes.len();
        let result = self
            .upload_channel_image_inner(channel_id, bytes, password, on_progress)
            .await;
        if let Err(error) = &result {
            tracing::warn!(
                target: "session",
                op = "upload_channel_image",
                channel_id,
                bytes = size,
                error = %error,
                "channel image upload failed"
            );
        }
        result
    }

    async fn upload_channel_image_inner(
        &mut self,
        channel_id: u64,
        bytes: Vec<u8>,
        password: Option<String>,
        on_progress: Option<crate::media::ProgressCallback>,
    ) -> Result<String, SessionError> {
        let client = self.connected()?;
        if channel_id == 0 || channel_id != self.self_channel_id {
            return Err(SessionError::NotInChannel);
        }
        if bytes.is_empty() {
            return Err(SessionError::ImageUnsupportedFormat);
        }
        if bytes.len() > crate::media::MAX_IMAGE_BYTES {
            return Err(SessionError::ImageTooLarge {
                max_bytes: crate::media::MAX_IMAGE_BYTES as u64,
            });
        }
        let Some((mime, ext)) = crate::media::raster_image_format(&bytes) else {
            return Err(SessionError::ImageUnsupportedFormat);
        };

        let filename = crate::media::generate_chat_image_filename(ext);
        let clean_password = self.media.resolved_channel_password(channel_id, password);
        let use_s3 = matches!(
            TransferTransport::for_capabilities(&client.server_capabilities()),
            TransferTransport::S3
        );
        let size = bytes.len() as u64;

        let remote_path = if use_s3 {
            let remote_path = format!("{}/{filename}", crate::media::CHANNEL_IMAGES_SUBDIR);
            let info = tsclient_rs::init_s3_file_upload(
                &client,
                channel_id,
                &remote_path,
                size,
                &tsclient_rs::S3FileOptions {
                    password: clean_password.clone(),
                    timeout_ms: Some(15_000),
                },
            )
            .await
            .map_err(|err| {
                let mapped = crate::channel_tools::file_protocol_error(err);
                if matches!(mapped, SessionError::ChannelPasswordRequired) {
                    self.media.clear_channel_password(channel_id);
                }
                mapped
            })?;
            validate_s3_presigned_url(&info.url)?;
            self.media
                .record_channel_password(channel_id, clean_password.as_deref());

            let http = crate::downloads::s3_http_client();
            let epoch = self.connection_epoch;
            let disconnect_rx = self.disconnect_rx.clone();
            let (body, total) = crate::media::chunked_upload_body(bytes.clone(), on_progress);
            let response = tokio::select! {
                biased;
                _ = wait_for_epoch_change(disconnect_rx, epoch) => {
                    return Err(SessionError::NotConnected);
                }
                res = tokio::time::timeout(
                    Duration::from_secs(60),
                    http.put(&info.url)
                        .header(reqwest::header::CONTENT_TYPE, mime)
                        .header(reqwest::header::CONTENT_LENGTH, total.to_string())
                        .body(body)
                        .send(),
                ) => match res {
                    Ok(Ok(response)) => response,
                    Ok(Err(err)) => return Err(s3_upload_error(&info.path, &err)),
                    Err(_) => return Err(SessionError::Timeout),
                }
            };
            if !response.status().is_success() {
                let status = response.status().as_u16();
                return Err(match status {
                    401 | 403 => SessionError::FilePermissionDenied,
                    413 | 507 => SessionError::FileQuotaExceeded,
                    _ => SessionError::Transfer(format!(
                        "storage refused the image upload with HTTP {status}"
                    )),
                });
            }
            let etag = response
                .headers()
                .get(reqwest::header::ETAG)
                .and_then(|value| value.to_str().ok())
                .map(ToOwned::to_owned);
            tsclient_rs::complete_s3_file_upload(
                &client,
                &info,
                &tsclient_rs::CompleteS3UploadOptions {
                    password: clean_password,
                    etag,
                    timeout_ms: Some(15_000),
                },
            )
            .await
            .map_err(crate::channel_tools::file_protocol_error)?;
            remote_path
        } else {
            let target = self
                .transfer_target
                .as_ref()
                .ok_or(SessionError::NotConnected)?;
            proto::check_transfer_host(target, &target.host)?;
            let host = target.host.clone();

            let dir_state = match self.media.channel_image_dirs.get(&channel_id).copied() {
                Some(cached) => cached,
                None => {
                    let mkdir_res = tsclient_rs::create_directory(
                        &client,
                        channel_id,
                        crate::media::CHANNEL_IMAGES_SUBDIR,
                        &tsclient_rs::FileOptions {
                            password: clean_password.clone(),
                            timeout_ms: Some(10_000),
                        },
                    )
                    .await;
                    match mkdir_res {
                        Ok(()) => {
                            self.media
                                .channel_image_dirs
                                .insert(channel_id, ChannelImageDirState::SubdirReady);
                            ChannelImageDirState::SubdirReady
                        }
                        Err(err)
                            if err.is_server_error_code(
                                tsclient_rs::ErrorCode::FileAlreadyExists,
                            ) =>
                        {
                            self.media
                                .channel_image_dirs
                                .insert(channel_id, ChannelImageDirState::SubdirReady);
                            ChannelImageDirState::SubdirReady
                        }
                        Err(err)
                            if err.is_server_error_code(
                                tsclient_rs::ErrorCode::FileInvalidPermissions,
                            ) || err.is_server_error_code(
                                tsclient_rs::ErrorCode::PermissionsClientInsufficient,
                            ) || err.is_server_error_code(
                                tsclient_rs::ErrorCode::PermissionsInsufficientGroupPower,
                            ) || err.is_server_error_code(
                                tsclient_rs::ErrorCode::PermissionsInsufficientPermissionPower,
                            ) || err
                                .is_server_error_code(tsclient_rs::ErrorCode::Permissions) =>
                        {
                            tracing::info!(
                                target: "session",
                                channel_id,
                                "no permission to create the images subdirectory, uploading to the channel root"
                            );
                            self.media
                                .channel_image_dirs
                                .insert(channel_id, ChannelImageDirState::FallbackRoot);
                            ChannelImageDirState::FallbackRoot
                        }
                        Err(err) => {
                            let mapped = crate::channel_tools::file_protocol_error(err);
                            if matches!(mapped, SessionError::ChannelPasswordRequired) {
                                self.media.clear_channel_password(channel_id);
                            }
                            return Err(mapped);
                        }
                    }
                }
            };

            let remote_path = match dir_state {
                ChannelImageDirState::SubdirReady => {
                    format!("{}/{filename}", crate::media::CHANNEL_IMAGES_SUBDIR)
                }
                ChannelImageDirState::FallbackRoot => format!("/{filename}"),
            };

            let info = tsclient_rs::init_file_upload(
                &client,
                channel_id,
                &remote_path,
                size,
                &tsclient_rs::FileUploadOptions {
                    password: clean_password.clone(),
                    overwrite: false,
                    resume: false,
                    timeout_ms: Some(15_000),
                },
            )
            .await
            .map_err(|err| {
                let mapped = crate::channel_tools::file_protocol_error(err);
                if matches!(mapped, SessionError::ChannelPasswordRequired) {
                    self.media.clear_channel_password(channel_id);
                }
                mapped
            })?;
            validate_port(info.port)?;
            self.media
                .record_channel_password(channel_id, clean_password.as_deref());

            let abort = AbortSignal::new();
            let tcp_progress = on_progress.map(|cb| {
                let throttle = std::sync::Mutex::new(crate::media::ProgressThrottle::new());
                Arc::new(move |progress: tsclient_rs::FileTransferProgress| {
                    let mut guard = throttle
                        .lock()
                        .unwrap_or_else(|poisoned| poisoned.into_inner());
                    if guard.should_emit(
                        progress.transferred_bytes,
                        Some(progress.total_bytes),
                        false,
                    ) {
                        drop(guard);
                        cb(progress.transferred_bytes, Some(progress.total_bytes));
                    }
                }) as tsclient_rs::TransferProgressCallback
            });
            let options = tsclient_rs::FileTransferOptions {
                signal: Some(abort.clone()),
                on_progress: tcp_progress,
                ..Default::default()
            };
            let epoch = self.connection_epoch;
            let disconnect_rx = self.disconnect_rx.clone();
            let cursor = std::io::Cursor::new(bytes.clone());
            tokio::select! {
                biased;
                _ = wait_for_epoch_change(disconnect_rx, epoch) => {
                    abort.abort();
                    return Err(SessionError::NotConnected);
                }
                res = tokio::time::timeout(
                    Duration::from_secs(60),
                    tsclient_rs::upload_file_data_with_options(&host, &info, cursor, &options),
                ) => match res {
                    Ok(Ok(())) => {}
                    Ok(Err(err)) => return Err(crate::channel_tools::file_protocol_error(err)),
                    Err(_) => {
                        abort.abort();
                        return Err(SessionError::Timeout);
                    }
                }
            }
            remote_path
        };

        if let Some(server_id) = self.active_server_id.clone() {
            self.media.channel_image_disk.save(
                self.store_path.clone(),
                server_id,
                channel_id,
                remote_path.clone(),
                bytes,
            );
        }
        tracing::info!(
            target: "session",
            channel_id,
            bytes = size,
            transport = if use_s3 { "s3" } else { "tcp" },
            "channel image uploaded"
        );
        crate::media::format_tsfile_uri(channel_id, &remote_path)
    }

    /// 按 `(server_id, channel_id, remote_path)` 单飞合并并带磁盘缓存与并发上限拉取频道图片。
    pub(in crate::actor) fn fetch_channel_image(
        &mut self,
        channel_id: u64,
        remote_path: String,
        on_progress: Option<crate::media::ProgressCallback>,
        reply: oneshot::Sender<Result<Vec<u8>, SessionError>>,
    ) {
        if channel_id == 0 {
            log_channel_image_failure(
                "fetch_channel_image",
                channel_id,
                &SessionError::FileInvalidPath,
            );
            let _ = reply.send(Err(SessionError::FileInvalidPath));
            return;
        }
        let decoded_path = match crate::media::decode_channel_image_path(&remote_path) {
            Ok(path) => path,
            Err(err) => {
                log_channel_image_failure("fetch_channel_image", channel_id, &err);
                let _ = reply.send(Err(err));
                return;
            }
        };
        let Some(server_id) = self.active_server_id.clone() else {
            log_channel_image_failure(
                "fetch_channel_image",
                channel_id,
                &SessionError::NotConnected,
            );
            let _ = reply.send(Err(SessionError::NotConnected));
            return;
        };
        if self.client.is_none() {
            log_channel_image_failure(
                "fetch_channel_image",
                channel_id,
                &SessionError::NotConnected,
            );
            let _ = reply.send(Err(SessionError::NotConnected));
            return;
        }
        let epoch = self.connection_epoch;
        let key = (epoch, server_id.clone(), channel_id, decoded_path.clone());
        if let Some(entry) = self.media.in_flight_channel_images.get_mut(&key) {
            entry.waiters.push(reply);
            if let Some(cb) = on_progress {
                entry
                    .progress
                    .lock()
                    .unwrap_or_else(|poisoned| poisoned.into_inner())
                    .push(cb);
            }
            return;
        }
        let listeners = on_progress.into_iter().collect::<Vec<_>>();
        self.media.in_flight_channel_images.insert(
            key,
            ChannelImageEntry {
                waiters: vec![reply],
                progress: Arc::new(std::sync::Mutex::new(listeners)),
            },
        );

        let signals = self.signals.clone();
        let store_path = self.store_path.clone();
        let disk_server_id = server_id.clone();
        let disk_path = decoded_path.clone();
        self.media.channel_image_disk.load(
            store_path,
            disk_server_id,
            channel_id,
            disk_path,
            move |bytes| {
                let _ = signals.send(SessionSignal::ChannelImageDiskLoaded {
                    epoch,
                    server_id,
                    channel_id,
                    remote_path: decoded_path,
                    bytes,
                });
            },
        );
    }

    pub(in crate::actor) async fn handle_channel_image_disk_loaded(
        &mut self,
        epoch: u64,
        server_id: String,
        channel_id: u64,
        remote_path: String,
        bytes: Option<Vec<u8>>,
    ) {
        let key = (epoch, server_id.clone(), channel_id, remote_path.clone());
        if !self.media.in_flight_channel_images.contains_key(&key) {
            return;
        }
        if epoch != self.connection_epoch
            || self.active_server_id.as_deref() != Some(server_id.as_str())
        {
            self.finish_channel_image_waiters(&key, Err(SessionError::NotConnected));
            return;
        }
        if let Some(bytes) = bytes {
            self.finish_channel_image_waiters(&key, Ok(bytes));
            return;
        }
        if self.media.pending_channel_images.len() >= MAX_PENDING_CHANNEL_IMAGES {
            tracing::warn!(
                target: "session",
                channel_id,
                limit = MAX_PENDING_CHANNEL_IMAGES,
                "channel image request queue is full"
            );
            self.finish_channel_image_waiters(
                &key,
                Err(SessionError::Transfer(
                    "channel image request queue is full".into(),
                )),
            );
            return;
        }
        self.media
            .pending_channel_images
            .push_back(PendingChannelImage {
                epoch,
                server_id,
                channel_id,
                remote_path,
                flood_retries: 0,
            });
        self.pump_channel_image_downloads().await;
    }

    pub(in crate::actor) async fn pump_channel_image_downloads(&mut self) {
        while self.media.active_channel_image_downloads < MAX_CONCURRENT_CHANNEL_IMAGE_DOWNLOADS {
            let now = tokio::time::Instant::now();
            if !self.media.pacer.can_dispatch(now) {
                break;
            }
            let Some(request) = self.media.pending_channel_images.pop_front() else {
                break;
            };
            let key = (
                request.epoch,
                request.server_id.clone(),
                request.channel_id,
                request.remote_path.clone(),
            );
            if !self.media.in_flight_channel_images.contains_key(&key) {
                continue;
            }
            if request.epoch != self.connection_epoch
                || self.active_server_id.as_deref() != Some(request.server_id.as_str())
            {
                self.finish_channel_image_waiters(&key, Err(SessionError::NotConnected));
                continue;
            }
            let Ok(client) = self.connected() else {
                self.finish_channel_image_waiters(&key, Err(SessionError::NotConnected));
                continue;
            };

            let password = self
                .media
                .channel_passwords
                .get(&request.channel_id)
                .cloned();
            let use_s3 = matches!(
                TransferTransport::for_capabilities(&client.server_capabilities()),
                TransferTransport::S3
            );

            let negotiated = if use_s3 {
                self.media.pacer.record_dispatch(now);
                match tsclient_rs::init_s3_file_download(
                    &client,
                    request.channel_id,
                    &request.remote_path,
                    &tsclient_rs::S3FileOptions {
                        password,
                        timeout_ms: Some(10_000),
                    },
                )
                .await
                {
                    Ok(info) => match validate_s3_presigned_url(&info.url) {
                        Ok(()) => Ok(NegotiatedImage::S3 { info }),
                        Err(err) => Err((err, false)),
                    },
                    Err(err) => {
                        let is_flood = is_ts_flood_error(&err);
                        let mapped = crate::channel_tools::file_protocol_error(err);
                        if matches!(mapped, SessionError::ChannelPasswordRequired) {
                            self.media.clear_channel_password(request.channel_id);
                        }
                        Err((mapped, is_flood))
                    }
                }
            } else {
                match self.transfer_target.as_ref() {
                    None => Err((SessionError::NotConnected, false)),
                    Some(target) => match proto::check_transfer_host(target, &target.host) {
                        Err(err) => Err((err.into(), false)),
                        Ok(()) => {
                            let host = target.host.clone();
                            self.media.pacer.record_dispatch(now);
                            match tsclient_rs::init_file_download(
                                &client,
                                request.channel_id,
                                &request.remote_path,
                                &tsclient_rs::FileDownloadOptions {
                                    password,
                                    seek_position: 0,
                                    timeout_ms: Some(10_000),
                                },
                            )
                            .await
                            {
                                Ok(info) => {
                                    // 第一阶段体积限制：建连前校验 ftinitdownload 声明大小。
                                    if info.size == 0
                                        || info.size > crate::media::MAX_IMAGE_BYTES as u64
                                    {
                                        let _ = tsclient_rs::stop_file_transfer(
                                            &client,
                                            info.server_file_transfer_id,
                                            &tsclient_rs::FileTransferStopOptions {
                                                remove_partial_file: false,
                                                timeout_ms: Some(2_000),
                                            },
                                        )
                                        .await;
                                        Err((
                                            if info.size == 0 {
                                                SessionError::ImageUnsupportedFormat
                                            } else {
                                                SessionError::ImageTooLarge {
                                                    max_bytes: crate::media::MAX_IMAGE_BYTES as u64,
                                                }
                                            },
                                            false,
                                        ))
                                    } else if let Err(err) = validate_port(info.port) {
                                        Err((err, false))
                                    } else {
                                        Ok(NegotiatedImage::Tcp { host, info })
                                    }
                                }
                                Err(err) => {
                                    let is_flood = is_ts_flood_error(&err);
                                    let mapped = crate::channel_tools::file_protocol_error(err);
                                    if matches!(mapped, SessionError::ChannelPasswordRequired) {
                                        self.media.clear_channel_password(request.channel_id);
                                    }
                                    Err((mapped, is_flood))
                                }
                            }
                        }
                    },
                }
            };

            let negotiated = match negotiated {
                Ok(n) => {
                    self.media.pacer.on_success();
                    n
                }
                Err((err, is_flood)) => {
                    if is_flood {
                        self.media.pacer.on_flood_524(tokio::time::Instant::now());
                        if request.flood_retries < MAX_CHANNEL_IMAGE_FLOOD_RETRIES {
                            self.media
                                .pending_channel_images
                                .push_front(PendingChannelImage {
                                    flood_retries: request.flood_retries + 1,
                                    ..request
                                });
                            break;
                        }
                    }
                    log_channel_image_failure("negotiate_channel_image", request.channel_id, &err);
                    self.finish_channel_image_waiters(&key, Err(err));
                    continue;
                }
            };

            self.media.active_channel_image_downloads += 1;
            let progress_listeners = self
                .media
                .in_flight_channel_images
                .get(&key)
                .map(|entry| Arc::clone(&entry.progress))
                .unwrap_or_else(|| Arc::new(std::sync::Mutex::new(Vec::new())));
            let signals = self.signals.clone();
            let disconnect_rx = self.disconnect_rx.clone();
            let epoch = request.epoch;
            let server_id = request.server_id;
            let channel_id = request.channel_id;
            let remote_path = request.remote_path;
            tokio::task::spawn_local(async move {
                let abort = AbortSignal::new();
                let abort_on_disconnect = abort.clone();
                let fanout: crate::media::ProgressCallback = Arc::new(move |transferred, total| {
                    let callbacks = progress_listeners
                        .lock()
                        .unwrap_or_else(|poisoned| poisoned.into_inner())
                        .clone();
                    for cb in callbacks {
                        cb(transferred, total);
                    }
                });
                let download = async {
                    let mut writer = match &negotiated {
                        NegotiatedImage::Tcp { info, .. } => LimitedVecWriter::with_progress(
                            crate::media::MAX_IMAGE_BYTES,
                            Some(info.size),
                            Some(Arc::clone(&fanout)),
                        ),
                        NegotiatedImage::S3 { .. } => {
                            LimitedVecWriter::new(crate::media::MAX_IMAGE_BYTES)
                        }
                    };
                    match negotiated {
                        NegotiatedImage::Tcp { host, info } => {
                            let options = tsclient_rs::FileTransferOptions {
                                signal: Some(abort.clone()),
                                ..Default::default()
                            };
                            tsclient_rs::download_file_data_with_options(
                                &host,
                                &info,
                                &mut writer,
                                &options,
                            )
                            .await
                            .map_err(|err| {
                                if writer.buf.len() >= crate::media::MAX_IMAGE_BYTES {
                                    SessionError::ImageTooLarge {
                                        max_bytes: crate::media::MAX_IMAGE_BYTES as u64,
                                    }
                                } else {
                                    crate::channel_tools::file_protocol_error(err)
                                }
                            })?;
                        }
                        NegotiatedImage::S3 { info } => {
                            let s3_throttle =
                                std::sync::Mutex::new(crate::media::ProgressThrottle::new());
                            let s3_progress: tsclient_rs::TransferProgressCallback =
                                Arc::new(move |progress: tsclient_rs::FileTransferProgress| {
                                    let mut guard = s3_throttle
                                        .lock()
                                        .unwrap_or_else(|poisoned| poisoned.into_inner());
                                    if guard.should_emit(
                                        progress.transferred_bytes,
                                        Some(progress.total_bytes),
                                        false,
                                    ) {
                                        drop(guard);
                                        fanout(
                                            progress.transferred_bytes,
                                            Some(progress.total_bytes),
                                        );
                                    }
                                });
                            let options = tsclient_rs::S3DownloadDataOptions {
                                seek_position: 0,
                                transfer: tsclient_rs::S3TransferOptions {
                                    http_client: Some(crate::downloads::s3_http_client()),
                                    signal: Some(abort.clone()),
                                    on_progress: Some(s3_progress),
                                },
                            };
                            tsclient_rs::download_s3_file_data(&info, &mut writer, &options)
                                .await
                                .map_err(|err| {
                                    if writer.buf.len() >= crate::media::MAX_IMAGE_BYTES {
                                        SessionError::ImageTooLarge {
                                            max_bytes: crate::media::MAX_IMAGE_BYTES as u64,
                                        }
                                    } else {
                                        crate::channel_tools::file_protocol_error(err)
                                    }
                                })?;
                        }
                    }
                    if writer.buf.is_empty() {
                        return Err(SessionError::ImageUnsupportedFormat);
                    }
                    if writer.buf.len() > crate::media::MAX_IMAGE_BYTES {
                        return Err(SessionError::ImageTooLarge {
                            max_bytes: crate::media::MAX_IMAGE_BYTES as u64,
                        });
                    }
                    if !crate::media::is_supported_raster_image(&writer.buf) {
                        return Err(SessionError::ImageUnsupportedFormat);
                    }
                    Ok(writer.buf)
                };
                let result = tokio::select! {
                    biased;
                    _ = wait_for_epoch_change(disconnect_rx, epoch) => {
                        abort_on_disconnect.abort();
                        Err(SessionError::NotConnected)
                    }
                    res = tokio::time::timeout(Duration::from_secs(30), download) => {
                        match res {
                            Ok(outcome) => outcome,
                            Err(_) => {
                                abort_on_disconnect.abort();
                                Err(SessionError::Timeout)
                            }
                        }
                    }
                };
                let _ = signals.send(SessionSignal::ChannelImageDownloaded {
                    epoch,
                    server_id,
                    channel_id,
                    remote_path,
                    result,
                });
            });
        }
    }

    pub(in crate::actor) async fn handle_channel_image_downloaded(
        &mut self,
        epoch: u64,
        server_id: String,
        channel_id: u64,
        remote_path: String,
        result: Result<Vec<u8>, SessionError>,
    ) {
        if epoch == self.connection_epoch {
            self.media.active_channel_image_downloads =
                self.media.active_channel_image_downloads.saturating_sub(1);
        }
        let key = (epoch, server_id.clone(), channel_id, remote_path.clone());
        if epoch != self.connection_epoch
            || self.active_server_id.as_deref() != Some(server_id.as_str())
        {
            self.finish_channel_image_waiters(&key, Err(SessionError::NotConnected));
            return;
        }
        if let Err(error) = &result {
            log_channel_image_failure("download_channel_image", channel_id, error);
        }
        if let Ok(ref bytes) = result {
            self.media.channel_image_disk.save(
                self.store_path.clone(),
                server_id,
                channel_id,
                remote_path,
                bytes.clone(),
            );
        }
        self.finish_channel_image_waiters(&key, result);
        self.pump_channel_image_downloads().await;
    }

    fn finish_channel_image_waiters(
        &mut self,
        key: &ChannelImageFetchKey,
        result: Result<Vec<u8>, SessionError>,
    ) {
        let Some(entry) = self.media.in_flight_channel_images.remove(key) else {
            return;
        };
        match result {
            Ok(bytes) => {
                for reply in entry.waiters {
                    let _ = reply.send(Ok(bytes.clone()));
                }
            }
            Err(error) => {
                for reply in entry.waiters {
                    let _ = reply.send(Err(clone_image_error(&error)));
                }
            }
        }
    }
}

/// 频道图片失败统一落盘：断线与取消属预期降级记 DEBUG，其余 WARN。
fn log_channel_image_failure(stage: &'static str, channel_id: u64, error: &SessionError) {
    if matches!(
        error,
        SessionError::NotConnected | SessionError::TransferCancelled
    ) {
        tracing::debug!(target: "session", stage, channel_id, error = %error, "channel image request dropped");
    } else {
        tracing::warn!(target: "session", stage, channel_id, error = %error, "channel image request failed");
    }
}
