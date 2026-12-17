//! 频道文件上传/下载、目录管理与 S3/TCP 传输进度流。

use tokio::io::{AsyncRead, ReadBuf};

use super::super::*;
use super::*;

impl Actor {
    pub(in crate::actor) async fn upload_file(
        &mut self,
        local_path: String,
        remote_path: String,
        channel_id: u64,
        password: Option<String>,
        overwrite: bool,
    ) -> Result<u64, SessionError> {
        let result = self
            .upload_file_inner(local_path, remote_path, channel_id, password, overwrite)
            .await;
        if let Err(error) = &result {
            tracing::warn!(
                target: "session",
                op = "upload_file",
                channel_id,
                error = %error,
                "file upload could not start"
            );
        }
        result
    }

    async fn upload_file_inner(
        &mut self,
        local_path: String,
        remote_path: String,
        channel_id: u64,
        password: Option<String>,
        overwrite: bool,
    ) -> Result<u64, SessionError> {
        crate::channel_tools::remote_file_path(&remote_path)?;
        if channel_id == 0 {
            return Err(SessionError::NotInChannel);
        }
        let client = self.connected()?;
        let use_s3 = matches!(
            TransferTransport::for_capabilities(&client.server_capabilities()),
            TransferTransport::S3
        );
        let tcp_host = if use_s3 {
            None
        } else {
            let target = self
                .transfer_target
                .as_ref()
                .ok_or(SessionError::NotConnected)?;
            proto::check_transfer_host(target, &target.host)?;
            Some(target.host.clone())
        };

        let file = tokio::fs::File::open(&local_path).await.map_err(|err| {
            SessionError::Transfer(format!("failed to open the local file: {err}"))
        })?;
        let meta = file.metadata().await.map_err(|err| {
            SessionError::Transfer(format!("failed to read the file size: {err}"))
        })?;
        if !meta.is_file() {
            return Err(SessionError::Transfer(
                "local path is not a regular file".into(),
            ));
        }
        let size = meta.len();
        let clean_password = self.media.resolved_channel_password(channel_id, password);

        if use_s3 {
            if !overwrite {
                let existing = tsclient_rs::list_s3_files(
                    &client,
                    channel_id,
                    &tsclient_rs::S3FileOptions {
                        password: clean_password.clone(),
                        timeout_ms: Some(10_000),
                    },
                )
                .await
                .map_err(crate::channel_tools::file_protocol_error)?;
                if existing.iter().any(|entry| entry.path == remote_path) {
                    return Err(SessionError::FileAlreadyExists);
                }
            }
            let info = tsclient_rs::init_s3_file_upload(
                &client,
                channel_id,
                &remote_path,
                size,
                &tsclient_rs::S3FileOptions {
                    password: clean_password.clone(),
                    timeout_ms: None,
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

            let id = self.next_transfer_id;
            self.next_transfer_id = self.next_transfer_id.wrapping_add(1);
            let (abort, abort_guard) = self.media.register_transfer_abort(id, None);
            self.emit(SessionEvent::TransferStarted {
                id,
                direction: TransferDirection::Upload,
                remote_path: remote_path.clone(),
                total: size,
            });
            tracing::info!(
                target: "session",
                transfer_id = id,
                channel_id,
                bytes = size,
                transport = "s3",
                "file upload started"
            );

            let events = self.events.clone();
            let signals = self.signals.clone();
            let epoch = self.connection_epoch;
            let disconnect_rx = self.disconnect_rx.clone();
            let transfer_guard = ActiveTransferGuard::enter(&self.active_transfers);
            let started = Instant::now();
            tokio::task::spawn_local(async move {
                let _transfer_guard = transfer_guard;
                let client = crate::downloads::s3_http_client();
                match run_s3_upload(
                    &client,
                    &info,
                    file,
                    id,
                    events.clone(),
                    epoch,
                    disconnect_rx,
                    abort.clone(),
                )
                .await
                {
                    Ok(etag) => {
                        tracing::info!(
                            target: "session",
                            transfer_id = id,
                            channel_id,
                            bytes = size,
                            transport = "s3",
                            elapsed_ms = started.elapsed().as_millis() as u64,
                            "S3 upload data sent"
                        );
                        let _ = signals.send(SessionSignal::CompleteS3Upload {
                            epoch,
                            id,
                            info,
                            password: clean_password,
                            etag,
                            abort,
                        });
                        drop(abort_guard);
                    }
                    Err(err) => {
                        drop(abort_guard);
                        let cancelled = matches!(err, SessionError::TransferCancelled);
                        if cancelled {
                            tracing::debug!(
                                target: "session",
                                transfer_id = id,
                                transport = "s3",
                                "file upload cancelled"
                            );
                        } else {
                            tracing::warn!(
                                target: "session",
                                transfer_id = id,
                                channel_id,
                                transport = "s3",
                                elapsed_ms = started.elapsed().as_millis() as u64,
                                error = %err,
                                "S3 upload failed"
                            );
                        }
                        let _ = events.send(SessionEvent::TransferFinished {
                            id,
                            error: (!cancelled).then(|| err.to_string()),
                            cancelled,
                        });
                    }
                }
            });
            return Ok(id);
        }

        let host = tcp_host.ok_or(SessionError::NotConnected)?;
        let info = tsclient_rs::init_file_upload(
            &client,
            channel_id,
            &remote_path,
            size,
            &tsclient_rs::FileUploadOptions {
                password: clean_password.clone(),
                overwrite,
                resume: false,
                timeout_ms: None,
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

        let id = self.next_transfer_id;
        self.next_transfer_id = self.next_transfer_id.wrapping_add(1);
        let (abort, abort_guard) = self
            .media
            .register_transfer_abort(id, Some(info.server_file_transfer_id));
        self.emit(SessionEvent::TransferStarted {
            id,
            direction: TransferDirection::Upload,
            remote_path: remote_path.clone(),
            total: size,
        });
        tracing::info!(
            target: "session",
            transfer_id = id,
            channel_id,
            bytes = size,
            transport = "tcp",
            "file upload started"
        );

        let events = self.events.clone();
        let signals = self.signals.clone();
        let epoch = self.connection_epoch;
        let disconnect_rx = self.disconnect_rx.clone();
        let transfer_guard = ActiveTransferGuard::enter(&self.active_transfers);
        let started = Instant::now();
        tokio::task::spawn_local(async move {
            let _transfer_guard = transfer_guard;
            let _abort_guard = abort_guard;
            let outcome = run_tcp_upload(
                &host,
                &info,
                file,
                id,
                events.clone(),
                epoch,
                disconnect_rx,
                abort,
            )
            .await;
            let _ = signals.send(SessionSignal::TransferFinishedCleanup { id });
            let cancelled = matches!(outcome, Err(SessionError::TransferCancelled));
            let elapsed_ms = started.elapsed().as_millis() as u64;
            match &outcome {
                Ok(()) => tracing::info!(
                    target: "session",
                    transfer_id = id,
                    channel_id,
                    bytes = size,
                    transport = "tcp",
                    elapsed_ms,
                    "file upload completed"
                ),
                Err(SessionError::TransferCancelled) => tracing::debug!(
                    target: "session",
                    transfer_id = id,
                    transport = "tcp",
                    "file upload cancelled"
                ),
                Err(error) => tracing::warn!(
                    target: "session",
                    transfer_id = id,
                    channel_id,
                    transport = "tcp",
                    elapsed_ms,
                    error = %error,
                    "TCP upload failed"
                ),
            }
            let _ = events.send(SessionEvent::TransferFinished {
                id,
                error: if cancelled {
                    None
                } else {
                    outcome.err().map(|err| err.to_string())
                },
                cancelled,
            });
        });
        Ok(id)
    }

    pub(in crate::actor) async fn handle_complete_s3_upload(
        &mut self,
        epoch: u64,
        id: u64,
        info: tsclient_rs::S3FileUploadInfo,
        password: Option<String>,
        etag: Option<String>,
        abort: AbortSignal,
    ) {
        if abort.is_aborted() || self.media.is_transfer_aborted(id) {
            tracing::debug!(
                target: "session",
                transfer_id = id,
                "S3 upload cancelled before completion"
            );
            let _ = self.events.send(SessionEvent::TransferFinished {
                id,
                error: None,
                cancelled: true,
            });
            return;
        }
        let channel_id = info.channel_id;
        let bytes = info.size;
        let error = if epoch != self.connection_epoch {
            Some(SessionError::NotConnected.to_string())
        } else if let Some(client) = self.client.as_ref() {
            tsclient_rs::complete_s3_file_upload(
                client,
                &info,
                &tsclient_rs::CompleteS3UploadOptions {
                    password,
                    etag,
                    timeout_ms: None,
                },
            )
            .await
            .err()
            .map(|err| crate::channel_tools::file_protocol_error(err).to_string())
        } else {
            Some(SessionError::NotConnected.to_string())
        };
        match &error {
            None => tracing::info!(
                target: "session",
                transfer_id = id,
                channel_id,
                bytes,
                transport = "s3",
                "file upload completed"
            ),
            Some(error) => tracing::warn!(
                target: "session",
                transfer_id = id,
                channel_id,
                transport = "s3",
                error = %error,
                "S3 upload completion failed"
            ),
        }
        let _ = self.events.send(SessionEvent::TransferFinished {
            id,
            error,
            cancelled: false,
        });
    }

    pub(in crate::actor) async fn download_file(
        &mut self,
        remote_path: String,
        local_path: String,
        channel_id: u64,
        password: Option<String>,
    ) -> Result<u64, SessionError> {
        let result = self
            .download_file_inner(remote_path, local_path, channel_id, password)
            .await;
        if let Err(error) = &result {
            tracing::warn!(
                target: "session",
                op = "download_file",
                channel_id,
                error = %error,
                "file download could not start"
            );
        }
        result
    }

    async fn download_file_inner(
        &mut self,
        remote_path: String,
        local_path: String,
        channel_id: u64,
        password: Option<String>,
    ) -> Result<u64, SessionError> {
        crate::channel_tools::remote_file_path(&remote_path)?;
        if PathBuf::from(&local_path)
            .try_exists()
            .map_err(|error| SessionError::Transfer(error.to_string()))?
        {
            return Err(SessionError::Transfer("destination already exists".into()));
        }
        if channel_id == 0 {
            return Err(SessionError::NotInChannel);
        }
        let client = self.connected()?;
        let use_s3 = matches!(
            TransferTransport::for_capabilities(&client.server_capabilities()),
            TransferTransport::S3
        );
        let clean_password = self.media.resolved_channel_password(channel_id, password);

        if use_s3 {
            let info = tsclient_rs::init_s3_file_download(
                &client,
                channel_id,
                &remote_path,
                &tsclient_rs::S3FileOptions {
                    password: clean_password.clone(),
                    timeout_ms: None,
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

            let id = self.next_transfer_id;
            self.next_transfer_id = self.next_transfer_id.wrapping_add(1);
            let (abort, abort_guard) = self.media.register_transfer_abort(id, None);
            self.emit(SessionEvent::TransferStarted {
                id,
                direction: TransferDirection::Download,
                remote_path: remote_path.clone(),
                total: 0,
            });
            tracing::info!(
                target: "session",
                transfer_id = id,
                channel_id,
                transport = "s3",
                "file download started"
            );
            let events = self.events.clone();
            let epoch = self.connection_epoch;
            let current = Arc::clone(&self.epoch);
            let transfer_guard = ActiveTransferGuard::enter(&self.active_transfers);
            tokio::task::spawn_local(async move {
                let _transfer_guard = transfer_guard;
                let _abort_guard = abort_guard;
                let outcome = crate::downloads::receive_s3(
                    info,
                    PathBuf::from(local_path),
                    id,
                    events.clone(),
                    epoch,
                    current,
                    abort,
                )
                .await;
                let cancelled = matches!(outcome, Err(SessionError::TransferCancelled));
                let _ = events.send(SessionEvent::TransferFinished {
                    id,
                    error: if cancelled {
                        None
                    } else {
                        outcome.err().map(|error| error.to_string())
                    },
                    cancelled,
                });
            });
            return Ok(id);
        }

        let target = self
            .transfer_target
            .as_ref()
            .ok_or(SessionError::NotConnected)?;
        proto::check_transfer_host(target, &target.host)?;

        let info: FileDownloadInfo = tsclient_rs::init_file_download(
            &client,
            channel_id,
            &remote_path,
            &tsclient_rs::FileDownloadOptions {
                password: clean_password.clone(),
                seek_position: 0,
                timeout_ms: None,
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

        let id = self.next_transfer_id;
        self.next_transfer_id = self.next_transfer_id.wrapping_add(1);
        let (abort, abort_guard) = self
            .media
            .register_transfer_abort(id, Some(info.server_file_transfer_id));
        self.emit(SessionEvent::TransferStarted {
            id,
            direction: TransferDirection::Download,
            remote_path: remote_path.clone(),
            total: info.size,
        });
        tracing::info!(
            target: "session",
            transfer_id = id,
            channel_id,
            bytes = info.size,
            transport = "tcp",
            "file download started"
        );
        let events = self.events.clone();
        let signals = self.signals.clone();
        let host = target.host.clone();
        let epoch = self.connection_epoch;
        let current = Arc::clone(&self.epoch);
        let transfer_guard = ActiveTransferGuard::enter(&self.active_transfers);
        tokio::task::spawn_local(async move {
            let _transfer_guard = transfer_guard;
            let _abort_guard = abort_guard;
            let outcome = crate::downloads::receive(
                host,
                info,
                PathBuf::from(local_path),
                id,
                events.clone(),
                epoch,
                current,
                abort,
            )
            .await;
            let _ = signals.send(SessionSignal::TransferFinishedCleanup { id });
            let cancelled = matches!(outcome, Err(SessionError::TransferCancelled));
            let _ = events.send(SessionEvent::TransferFinished {
                id,
                error: if cancelled {
                    None
                } else {
                    outcome.err().map(|error| error.to_string())
                },
                cancelled,
            });
        });
        Ok(id)
    }

    pub(in crate::actor) async fn cancel_transfer(&mut self, id: u64) -> Result<(), SessionError> {
        let server_transfer_id = self.media.abort_transfer(id);
        tracing::info!(target: "session", transfer_id = id, "file transfer cancelled by user");
        if let Some(sftid) = server_transfer_id
            && let Ok(client) = self.connected()
            && let Err(error) = tsclient_rs::stop_file_transfer(
                &client,
                sftid,
                &tsclient_rs::FileTransferStopOptions {
                    remove_partial_file: true,
                    timeout_ms: Some(3_000),
                },
            )
            .await
        {
            tracing::debug!(
                target: "session",
                transfer_id = id,
                error = %error,
                "stop_file_transfer notification failed"
            );
        }
        Ok(())
    }

    pub(in crate::actor) async fn create_directory(
        &mut self,
        channel_id: u64,
        path: String,
        password: Option<String>,
    ) -> Result<(), SessionError> {
        let client = self
            .connected()
            .inspect_err(|error| warn_file_op("create_directory", channel_id, error))?;
        let clean_password = self.media.resolved_channel_password(channel_id, password);
        let result = crate::channel_tools::create_directory(
            &client,
            channel_id,
            &path,
            clean_password.as_deref().unwrap_or(""),
        )
        .await;
        match &result {
            Ok(()) => {
                tracing::info!(target: "session", channel_id, "channel directory created");
                self.media
                    .record_channel_password(channel_id, clean_password.as_deref());
            }
            Err(error @ SessionError::ChannelPasswordRequired) => {
                self.media.clear_channel_password(channel_id);
                warn_file_op("create_directory", channel_id, error);
            }
            Err(error) => warn_file_op("create_directory", channel_id, error),
        }
        result
    }

    pub(in crate::actor) async fn inspect_directory(
        &mut self,
        channel_id: u64,
        path: String,
        password: Option<String>,
    ) -> Result<crate::DirectorySummaryView, SessionError> {
        let client = self
            .connected()
            .inspect_err(|error| warn_file_op("inspect_directory", channel_id, error))?;
        let clean_password = self.media.resolved_channel_password(channel_id, password);
        let result = crate::channel_tools::inspect_directory(
            &client,
            channel_id,
            &path,
            clean_password.as_deref().unwrap_or(""),
        )
        .await;
        match &result {
            Ok(_) => self
                .media
                .record_channel_password(channel_id, clean_password.as_deref()),
            Err(error @ SessionError::ChannelPasswordRequired) => {
                self.media.clear_channel_password(channel_id);
                warn_file_op("inspect_directory", channel_id, error);
            }
            Err(error) => warn_file_op("inspect_directory", channel_id, error),
        }
        result
    }

    pub(in crate::actor) async fn rename_file(
        &mut self,
        channel_id: u64,
        old_path: String,
        new_path: String,
        is_directory: bool,
        password: Option<String>,
    ) -> Result<crate::BatchFileOperationView, SessionError> {
        let client = self
            .connected()
            .inspect_err(|error| warn_file_op("rename_file", channel_id, error))?;
        let clean_password = self.media.resolved_channel_password(channel_id, password);
        let is_s3_dir = is_directory && client.server_capabilities().supports_s3();
        let batch_progress = if is_s3_dir {
            let id = self.next_transfer_id;
            self.next_transfer_id = self.next_transfer_id.wrapping_add(1);
            let (abort, guard) = self.media.register_transfer_abort(id, None);
            self.emit(SessionEvent::TransferStarted {
                id,
                direction: TransferDirection::Upload,
                remote_path: old_path.clone(),
                total: 0,
            });
            Some((id, abort, guard))
        } else {
            None
        };
        let events = self.events.clone();
        let result = crate::channel_tools::rename_entry(
            &client,
            channel_id,
            &old_path,
            &new_path,
            is_directory,
            clean_password.as_deref().unwrap_or(""),
            batch_progress.as_ref().map(|(_, abort, _)| abort),
            |done, total| {
                if let Some((id, _, _)) = &batch_progress {
                    let _ = events.send(SessionEvent::TransferProgress {
                        id: *id,
                        transferred: done,
                        total,
                    });
                }
            },
        )
        .await;
        if let Some((id, _, guard)) = batch_progress {
            drop(guard);
            let (cancelled, error) = match &result {
                Ok(summary) => (
                    summary.cancelled,
                    (summary.failed > 0).then(|| format!("{} items failed", summary.failed)),
                ),
                Err(err) => (false, Some(err.to_string())),
            };
            self.emit(SessionEvent::TransferFinished {
                id,
                error,
                cancelled,
            });
        }
        match &result {
            Ok(_) => self
                .media
                .record_channel_password(channel_id, clean_password.as_deref()),
            Err(error @ SessionError::ChannelPasswordRequired) => {
                self.media.clear_channel_password(channel_id);
                warn_file_op("rename_file", channel_id, error);
            }
            Err(error) => warn_file_op("rename_file", channel_id, error),
        }
        result
    }

    pub(in crate::actor) async fn delete_file(
        &mut self,
        channel_id: u64,
        path: String,
        is_directory: bool,
        password: Option<String>,
    ) -> Result<crate::BatchFileOperationView, SessionError> {
        let client = self
            .connected()
            .inspect_err(|error| warn_file_op("delete_file", channel_id, error))?;
        let clean_password = self.media.resolved_channel_password(channel_id, password);
        let is_s3_dir = is_directory && client.server_capabilities().supports_s3();
        let batch_progress = if is_s3_dir {
            let id = self.next_transfer_id;
            self.next_transfer_id = self.next_transfer_id.wrapping_add(1);
            let (abort, guard) = self.media.register_transfer_abort(id, None);
            self.emit(SessionEvent::TransferStarted {
                id,
                direction: TransferDirection::Upload,
                remote_path: path.clone(),
                total: 0,
            });
            Some((id, abort, guard))
        } else {
            None
        };
        let events = self.events.clone();
        let result = crate::channel_tools::delete_entry(
            &client,
            channel_id,
            &path,
            is_directory,
            clean_password.as_deref().unwrap_or(""),
            batch_progress.as_ref().map(|(_, abort, _)| abort),
            |done, total| {
                if let Some((id, _, _)) = &batch_progress {
                    let _ = events.send(SessionEvent::TransferProgress {
                        id: *id,
                        transferred: done,
                        total,
                    });
                }
            },
        )
        .await;
        if let Some((id, _, guard)) = batch_progress {
            drop(guard);
            let (cancelled, error) = match &result {
                Ok(summary) => (
                    summary.cancelled,
                    (summary.failed > 0).then(|| format!("{} items failed", summary.failed)),
                ),
                Err(err) => (false, Some(err.to_string())),
            };
            self.emit(SessionEvent::TransferFinished {
                id,
                error,
                cancelled,
            });
        }
        match &result {
            Ok(_) => self
                .media
                .record_channel_password(channel_id, clean_password.as_deref()),
            Err(error @ SessionError::ChannelPasswordRequired) => {
                self.media.clear_channel_password(channel_id);
                warn_file_op("delete_file", channel_id, error);
            }
            Err(error) => warn_file_op("delete_file", channel_id, error),
        }
        result
    }
}

/// 流式 S3 上传的单块读取上限，避免把大文件整份读入内存。
const S3_UPLOAD_CHUNK_BYTES: usize = 64 * 1024;

#[derive(Debug)]
pub(super) struct S3UploadFileError(std::io::Error);

impl std::fmt::Display for S3UploadFileError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{}", self.0)
    }
}

impl std::error::Error for S3UploadFileError {
    fn source(&self) -> Option<&(dyn std::error::Error + 'static)> {
        Some(&self.0)
    }
}

pub(super) struct S3UploadStream {
    file: tokio::fs::File,
    id: u64,
    expected_size: u64,
    transferred: u64,
    last_emit_bytes: u64,
    last_emit_at: Instant,
    events: broadcast::Sender<SessionEvent>,
    scratch: Vec<u8>,
    finished: bool,
}

impl S3UploadStream {
    pub(super) fn new(
        file: tokio::fs::File,
        id: u64,
        expected_size: u64,
        events: broadcast::Sender<SessionEvent>,
    ) -> Self {
        Self {
            file,
            id,
            expected_size,
            transferred: 0,
            last_emit_bytes: 0,
            last_emit_at: Instant::now(),
            events,
            scratch: Vec::new(),
            finished: false,
        }
    }

    fn maybe_emit(&mut self) {
        if self.transferred.saturating_sub(self.last_emit_bytes) < TRANSFER_PROGRESS_BYTES
            && self.last_emit_at.elapsed() < TRANSFER_PROGRESS_INTERVAL
        {
            return;
        }
        self.last_emit_bytes = self.transferred;
        self.last_emit_at = Instant::now();
        let _ = self.events.send(SessionEvent::TransferProgress {
            id: self.id,
            transferred: self.transferred,
            total: self.expected_size,
        });
    }
}

impl futures_core::Stream for S3UploadStream {
    type Item = Result<Vec<u8>, S3UploadFileError>;

    fn poll_next(self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<Option<Self::Item>> {
        let this = self.get_mut();
        if this.finished {
            return Poll::Ready(None);
        }
        if this.transferred == this.expected_size {
            let mut probe = [0u8; 1];
            let mut read_buf = ReadBuf::new(&mut probe);
            return match Pin::new(&mut this.file).poll_read(cx, &mut read_buf) {
                Poll::Pending => Poll::Pending,
                Poll::Ready(Err(err)) => {
                    this.finished = true;
                    Poll::Ready(Some(Err(S3UploadFileError(err))))
                }
                Poll::Ready(Ok(())) => {
                    this.finished = true;
                    if !read_buf.filled().is_empty() {
                        Poll::Ready(Some(Err(S3UploadFileError(std::io::Error::new(
                            std::io::ErrorKind::InvalidData,
                            "local file grew beyond the signed S3 upload size",
                        )))))
                    } else {
                        Poll::Ready(None)
                    }
                }
            };
        }

        let remaining = this.expected_size - this.transferred;
        let chunk_cap = if remaining <= S3_UPLOAD_CHUNK_BYTES as u64 {
            // 末块多探读 1 字节，若文件在流式上传途中增大，在提交完 Content-Length 之前立即拦截。
            usize::try_from(remaining)
                .unwrap_or(S3_UPLOAD_CHUNK_BYTES)
                .saturating_add(1)
        } else {
            S3_UPLOAD_CHUNK_BYTES
        };
        if this.scratch.len() != chunk_cap {
            this.scratch.resize(chunk_cap, 0);
        }
        let mut read_buf = ReadBuf::new(&mut this.scratch[..chunk_cap]);
        match Pin::new(&mut this.file).poll_read(cx, &mut read_buf) {
            Poll::Pending => Poll::Pending,
            Poll::Ready(Err(err)) => {
                this.finished = true;
                Poll::Ready(Some(Err(S3UploadFileError(err))))
            }
            Poll::Ready(Ok(())) => {
                let n = read_buf.filled().len();
                if n == 0 {
                    this.finished = true;
                    return Poll::Ready(Some(Err(S3UploadFileError(std::io::Error::new(
                        std::io::ErrorKind::UnexpectedEof,
                        "local file ended before the signed S3 upload size",
                    )))));
                }
                if (n as u64) > remaining {
                    this.finished = true;
                    return Poll::Ready(Some(Err(S3UploadFileError(std::io::Error::new(
                        std::io::ErrorKind::InvalidData,
                        "local file grew beyond the signed S3 upload size",
                    )))));
                }
                this.transferred = this.transferred.saturating_add(n as u64);
                this.maybe_emit();
                Poll::Ready(Some(Ok(this.scratch[..n].to_vec())))
            }
        }
    }
}

pub(super) fn s3_upload_error(path: &str, err: &reqwest::Error) -> SessionError {
    if err.is_timeout() {
        return SessionError::Transfer(format!("the upload of {path} timed out"));
    }
    let mut source = std::error::Error::source(err);
    while let Some(cause) = source {
        if let Some(file_err) = cause.downcast_ref::<S3UploadFileError>() {
            return SessionError::Transfer(format!(
                "failed to read the local file for {path}: {file_err}"
            ));
        }
        source = cause.source();
    }
    // 绝不直接回显 reqwest::Error 字符串，防止在日志或错误事件中泄漏预签名 URL。
    SessionError::Transfer(format!(
        "the upload of {path} got no answer from the storage"
    ))
}

#[allow(clippy::too_many_arguments)]
pub(super) async fn run_s3_upload(
    client: &reqwest::Client,
    info: &tsclient_rs::S3FileUploadInfo,
    file: tokio::fs::File,
    id: u64,
    events: broadcast::Sender<SessionEvent>,
    epoch: u64,
    disconnect_rx: watch::Receiver<u64>,
    abort: AbortSignal,
) -> Result<Option<String>, SessionError> {
    if abort.is_aborted() {
        return Err(SessionError::TransferCancelled);
    }
    let actual_size = file
        .metadata()
        .await
        .map_err(|err| {
            SessionError::Transfer(format!(
                "failed to read the local file for {}: {err}",
                info.path
            ))
        })?
        .len();
    if actual_size != info.size {
        return Err(SessionError::Transfer(format!(
            "the upload of {} is signed for {} bytes and the file is {} bytes",
            info.path, info.size, actual_size
        )));
    }
    let stream = S3UploadStream::new(file, id, info.size, events.clone());
    let request = client
        .put(&info.url)
        .header(reqwest::header::CONTENT_LENGTH, info.size.to_string())
        .body(reqwest::Body::wrap_stream(stream));
    let response = tokio::select! {
        biased;
        _ = wait_for_epoch_change(disconnect_rx, epoch) => {
            return Err(SessionError::NotConnected);
        }
        () = abort.wait_for_abort() => {
            return Err(SessionError::TransferCancelled);
        }
        res = request.send() => res.map_err(|err| s3_upload_error(&info.path, &err))?,
    };
    if !response.status().is_success() {
        return Err(SessionError::Transfer(format!(
            "storage refused the upload of {} with HTTP {}",
            info.path,
            response.status().as_u16()
        )));
    }
    let etag = response
        .headers()
        .get(reqwest::header::ETAG)
        .and_then(|value| value.to_str().ok())
        .map(ToOwned::to_owned);
    let _ = events.send(SessionEvent::TransferProgress {
        id,
        transferred: info.size,
        total: info.size,
    });
    Ok(etag)
}

#[allow(clippy::too_many_arguments)]
pub(super) async fn run_tcp_upload(
    host: &str,
    info: &tsclient_rs::FileUploadInfo,
    file: tokio::fs::File,
    id: u64,
    events: broadcast::Sender<SessionEvent>,
    epoch: u64,
    disconnect_rx: watch::Receiver<u64>,
    abort: AbortSignal,
) -> Result<(), SessionError> {
    if abort.is_aborted() {
        return Err(SessionError::TransferCancelled);
    }
    let reader = ProgressReader::new(file, id, info.size, events);
    let options = tsclient_rs::FileTransferOptions {
        signal: Some(abort.clone()),
        ..Default::default()
    };
    tokio::select! {
        biased;
        _ = wait_for_epoch_change(disconnect_rx, epoch) => {
            abort.abort();
            Err(SessionError::NotConnected)
        }
        () = abort.wait_for_abort() => Err(SessionError::TransferCancelled),
        res = tsclient_rs::upload_file_data_with_options(host, info, reader, &options) => {
            res.map_err(|err| {
                if abort.is_aborted() {
                    SessionError::TransferCancelled
                } else {
                    crate::channel_tools::file_protocol_error(err)
                }
            })
        }
    }
}

/// 上传进度读取器：每 256KiB 或 200ms 发一次进度。
pub(super) struct ProgressReader {
    inner: tokio::fs::File,
    id: u64,
    total: u64,
    transferred: u64,
    last_emit_bytes: u64,
    last_emit_at: Instant,
    events: broadcast::Sender<SessionEvent>,
}

impl ProgressReader {
    pub(super) fn new(
        inner: tokio::fs::File,
        id: u64,
        total: u64,
        events: broadcast::Sender<SessionEvent>,
    ) -> Self {
        Self {
            inner,
            id,
            total,
            transferred: 0,
            last_emit_bytes: 0,
            last_emit_at: Instant::now(),
            events,
        }
    }

    fn maybe_emit(&mut self) {
        if self.transferred.saturating_sub(self.last_emit_bytes) < TRANSFER_PROGRESS_BYTES
            && self.last_emit_at.elapsed() < TRANSFER_PROGRESS_INTERVAL
        {
            return;
        }
        self.last_emit_bytes = self.transferred;
        self.last_emit_at = Instant::now();
        let _ = self.events.send(SessionEvent::TransferProgress {
            id: self.id,
            transferred: self.transferred,
            total: self.total,
        });
    }
}

impl AsyncRead for ProgressReader {
    fn poll_read(
        self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: &mut ReadBuf<'_>,
    ) -> Poll<std::io::Result<()>> {
        let this = self.get_mut();
        let before = buf.filled().len();
        let poll = Pin::new(&mut this.inner).poll_read(cx, buf);
        if let Poll::Ready(Ok(())) = &poll {
            let read = buf.filled().len() - before;
            this.transferred += read as u64;
            this.maybe_emit();
        }
        poll
    }
}
