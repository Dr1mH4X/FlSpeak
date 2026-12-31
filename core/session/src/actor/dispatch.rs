//! Actor 命令分发入口。

use super::*;

impl Actor {
    pub(super) async fn handle(&mut self, command: SessionCommand) -> bool {
        match command {
            SessionCommand::Shutdown => return false,
            SessionCommand::RegisterServer {
                label,
                address,
                options,
                reply,
            } => {
                let _ = reply.send(self.register(label, address, options).await);
            }
            SessionCommand::RemoveServer { id, reply } => {
                let _ = reply.send(self.remove(id).await);
            }
            SessionCommand::UpdateServer {
                id,
                label,
                address,
                options,
                reply,
            } => {
                let _ = reply.send(self.update_server(id, label, address, options));
            }
            SessionCommand::ResetSecretStore { reply } => {
                let _ = reply.send(self.reset_secret_store());
            }
            SessionCommand::ListServers { reply } => {
                let _ = reply.send(self.registry.profiles().to_vec());
            }
            SessionCommand::ListServerIcons { reply } => {
                let _ = reply.send(self.media.list_server_icons());
            }
            SessionCommand::LoadSelfAvatarSnapshot { identity_id, reply } => {
                let resolved_id = match identity_id
                    .as_deref()
                    .map(str::trim)
                    .filter(|id| !id.is_empty())
                {
                    Some(id) => id.to_string(),
                    None => self.identities.active_identity_id().to_string(),
                };
                if !crate::identity::is_safe_identity_id(&resolved_id) {
                    let _ = reply.send(Ok(None));
                    return true;
                }
                let (tx, rx) = oneshot::channel();
                self.media.load_self_avatar_snapshot(
                    self.store_path.clone(),
                    resolved_id,
                    move |bytes| {
                        let _ = tx.send(bytes);
                    },
                );
                tokio::task::spawn_local(async move {
                    match rx.await {
                        Ok(bytes) => {
                            let _ = reply.send(Ok(bytes));
                        }
                        Err(_) => {
                            let err = SessionError::Closed;
                            log_command_rejected("load_self_avatar_snapshot", &err);
                            let _ = reply.send(Err(err));
                        }
                    }
                });
            }
            SessionCommand::ListIdentities { reply } => {
                let _ = reply.send(self.identities.view());
            }
            SessionCommand::CreateIdentity {
                nickname,
                set_active,
                reply,
            } => {
                reply_logged(
                    "create_identity",
                    reply,
                    self.create_identity(nickname, set_active),
                );
            }
            SessionCommand::RenameIdentity {
                id,
                nickname,
                reply,
            } => {
                reply_logged(
                    "rename_identity",
                    reply,
                    self.rename_identity(id, nickname).await,
                );
            }
            SessionCommand::SetActiveIdentity { id, reply } => {
                reply_logged("set_active_identity", reply, self.set_active_identity(id));
            }
            SessionCommand::DeleteIdentity { id, reply } => {
                reply_logged("delete_identity", reply, self.delete_identity(id));
            }
            SessionCommand::PreviewTs3IdentityImport { path, reply } => {
                reply_logged(
                    "preview_ts3_identity_import",
                    reply,
                    self.preview_ts3_identity_import(path).await,
                );
            }
            SessionCommand::ImportTs3Identity {
                path,
                nickname,
                set_active,
                reply,
            } => {
                reply_logged(
                    "import_ts3_identity",
                    reply,
                    self.import_ts3_identity(path, nickname, set_active).await,
                );
            }
            SessionCommand::State { reply } => {
                let _ = reply.send(self.state.clone());
            }
            SessionCommand::Connect {
                id,
                nickname,
                options,
                abort_generation,
                reply,
            } => {
                if self.client.is_none() {
                    self.reconnect.begin_manual_connect(&id);
                }
                let _ = reply.send(
                    self.connect(&id, &nickname, options, false, None, abort_generation)
                        .await,
                );
            }
            SessionCommand::UsePrivilegeKey { token, reply } => {
                let _ = reply.send(self.use_privilege_key(token).await);
            }
            SessionCommand::RetryConnect {
                generation,
                abort_generation,
            } => {
                if self.client.is_none()
                    && let Some(target) = self.reconnect.retry_target_for_generation(generation)
                {
                    let auth = target.to_reconnect_auth();
                    let _ = self
                        .connect(
                            &target.id,
                            &target.nickname,
                            auth,
                            true,
                            Some(target.identity_id.clone()),
                            abort_generation,
                        )
                        .await;
                }
            }
            SessionCommand::Disconnect { reply } => {
                let _ = reply.send(self.disconnect().await);
            }
            SessionCommand::SendText {
                target_mode,
                target_id,
                message,
                reply,
            } => {
                let _ = reply.send(self.send_text(target_mode, target_id, message).await);
            }
            SessionCommand::SendChatComposing { client_id } => {
                let _ = self.send_chat_composing(client_id).await;
            }
            SessionCommand::ClosePrivateChat { client_id } => {
                let _ = self.close_private_chat(client_id).await;
            }
            SessionCommand::Poke {
                client_id,
                message,
                reply,
            } => {
                let _ = reply.send(self.poke_client(client_id, &message).await);
            }
            SessionCommand::Move {
                client_id,
                channel_id,
                password,
                reply,
            } => {
                let supplied_password = password.clone();
                let result = self.move_to_channel(client_id, channel_id, password).await;
                if result.is_ok() {
                    if self.self_client_id == Some(client_id) {
                        self.media
                            .record_channel_password(channel_id, supplied_password.as_deref());
                    }
                    if self.self_client_id == Some(client_id) && self.self_channel_id != channel_id
                    {
                        self.directory.reset_on_channel_change();
                    }
                    if self.self_client_id == Some(client_id) && channel_id != 0 {
                        self.ensure_channel_subscribed(channel_id).await;
                    }
                    let _ = self.refresh_snapshot(true).await;
                    if self.self_client_id == Some(client_id) && channel_id != 0 {
                        self.open_protocol_self_moved(channel_id);
                    }
                } else if self.self_client_id == Some(client_id)
                    && matches!(result, Err(SessionError::ChannelPasswordRequired))
                {
                    self.media.clear_channel_password(channel_id);
                }
                let _ = reply.send(result);
            }
            SessionCommand::ListChannels { reply } => {
                reply_logged("list_channels", reply, self.list_channels().await);
            }
            SessionCommand::ChannelDescription { channel_id, reply } => {
                if self.client.is_some() {
                    self.ensure_channel_subscribed(channel_id).await;
                }
                let _ = reply.send(self.channel_description(channel_id).await);
            }
            SessionCommand::SubscribeChannel { channel_id, reply } => {
                let result = match self.connected() {
                    Ok(_) => {
                        self.ensure_channel_subscribed(channel_id).await;
                        Ok(())
                    }
                    Err(err) => Err(err),
                };
                reply_logged("subscribe_channel", reply, result);
            }
            SessionCommand::ListClients { reply } => {
                reply_logged("list_clients", reply, self.list_clients().await);
            }
            SessionCommand::RequestSnapshot { reply } => {
                self.directory.reset_permissions();
                reply_logged("request_snapshot", reply, self.refresh_snapshot(true).await);
            }
            SessionCommand::SampleNetwork { reply } => {
                let _ = reply.send(self.sample_network().await);
            }
            SessionCommand::Access { reply } => {
                let result = match self.connected() {
                    Ok(client) => {
                        crate::channel_tools::access(&client, self.directory.channel_tools_mut())
                            .await
                            .map(|mut access| {
                                access.connection_epoch = Some(self.connection_epoch);
                                access
                            })
                    }
                    Err(error) => {
                        log_command_rejected("access", &error);
                        Err(error)
                    }
                };
                let _ = reply.send(result);
            }
            SessionCommand::Kick {
                uid,
                client_id,
                channel_id,
                target,
                reason,
                connection_epoch,
                reply,
            } => {
                let result = if connection_epoch != self.connection_epoch {
                    // 只记目标与理由长度，绝不记录踢出理由原文。
                    tracing::warn!(
                        target: "session",
                        op = "kick",
                        code = "stale_epoch",
                        target_clid = client_id,
                        channel_id,
                        reason_len = reason.len(),
                        command_epoch = connection_epoch,
                        current_epoch = self.connection_epoch,
                        "session command rejected: connection changed"
                    );
                    Err(SessionError::Protocol("connection changed".into()))
                } else {
                    match self.connected() {
                        Ok(client) => {
                            let directory_row = self.directory.known_client_row(client_id);
                            crate::channel_tools::kick(
                                &client,
                                self.directory.channel_tools_mut(),
                                crate::channel_tools::KickRequest {
                                    member: crate::channel_tools::MemberLookup {
                                        uid: &uid,
                                        client_id,
                                        directory_row: directory_row.as_ref(),
                                        channel_group_cleared: false,
                                    },
                                    channel_id,
                                    target,
                                    reason: &reason,
                                },
                            )
                            .await
                        }
                        Err(error) => {
                            log_command_rejected("kick", &error);
                            Err(error)
                        }
                    }
                };
                let _ = reply.send(result);
            }
            SessionCommand::MemberGroups {
                uid,
                client_id,
                reply,
            } => {
                let result = match self.connected() {
                    Ok(client) => {
                        let directory_row = self.directory.known_client_row(client_id);
                        let channel_group_cleared = directory_row.as_ref().is_some_and(|row| {
                            self.directory
                                .is_channel_group_cleared(client_id, row.channel_id)
                        });
                        crate::channel_tools::member_groups(
                            &client,
                            crate::channel_tools::MemberLookup {
                                uid: &uid,
                                client_id,
                                directory_row: directory_row.as_ref(),
                                channel_group_cleared,
                            },
                            self.directory.channel_tools_mut(),
                        )
                        .await
                    }
                    Err(error) => {
                        log_command_rejected("member_groups", &error);
                        Err(error)
                    }
                };
                let _ = reply.send(result);
            }
            SessionCommand::SetMemberGroup {
                uid,
                client_id,
                group_id,
                channel_id,
                kind,
                enabled,
                reply,
            } => {
                let result = match self.connected() {
                    Ok(client) => {
                        let directory_row = self.directory.known_client_row(client_id);
                        let channel_group_cleared = directory_row.as_ref().is_some_and(|row| {
                            self.directory
                                .is_channel_group_cleared(client_id, row.channel_id)
                        });
                        crate::channel_tools::set_member_group(
                            &client,
                            crate::channel_tools::MemberGroupChange {
                                member: crate::channel_tools::MemberLookup {
                                    uid: &uid,
                                    client_id,
                                    directory_row: directory_row.as_ref(),
                                    channel_group_cleared,
                                },
                                group_id,
                                channel_id,
                                kind,
                                enabled,
                            },
                            self.directory.channel_tools_mut(),
                        )
                        .await
                    }
                    Err(error) => {
                        log_command_rejected("set_member_group", &error);
                        Err(error)
                    }
                };
                let _ = reply.send(result);
            }
            SessionCommand::ListFiles {
                channel_id,
                path,
                password,
                reply,
            } => {
                let result = match self.connected() {
                    Ok(client) => {
                        self.ensure_channel_subscribed(channel_id).await;
                        let effective_password = self.media.resolved_channel_password(
                            channel_id,
                            (!password.is_empty()).then_some(password),
                        );
                        let listed = crate::channel_tools::files(
                            &client,
                            channel_id,
                            &path,
                            effective_password.as_deref().unwrap_or(""),
                        )
                        .await;
                        match &listed {
                            Ok(_) => self
                                .media
                                .record_channel_password(channel_id, effective_password.as_deref()),
                            Err(SessionError::ChannelPasswordRequired) => {
                                self.media.clear_channel_password(channel_id);
                            }
                            Err(_) => {}
                        }
                        listed
                    }
                    Err(error) => {
                        log_command_rejected("list_files", &error);
                        Err(error)
                    }
                };
                let _ = reply.send(result);
            }
            SessionCommand::SetMuted { muted, reply } => {
                let res = self.apply_muted(muted);
                let ok = res.is_ok();
                reply_logged("set_muted", reply, res);
                if ok {
                    self.request_state_update().await;
                }
            }
            SessionCommand::SetDeafened { deafened, reply } => {
                let res = self.apply_deafened(deafened);
                let ok = res.is_ok();
                reply_logged("set_deafened", reply, res);
                if ok {
                    self.request_state_update().await;
                }
            }
            SessionCommand::SetAway { away, reply } => {
                self.apply_away(away);
                let _ = reply.send(Ok(()));
                self.request_state_update().await;
            }
            SessionCommand::SetMicTest {
                enabled,
                away_message,
                reply,
            } => match self.set_mic_test(enabled, away_message) {
                Ok(report) => {
                    let _ = reply.send(Ok(()));
                    if report {
                        self.request_state_update().await;
                    }
                }
                Err(err) => reply_logged("set_mic_test", reply, Err(err)),
            },
            SessionCommand::SetPttMode { enabled, reply } => {
                reply_logged("set_ptt_mode", reply, self.set_ptt_mode(enabled));
            }
            SessionCommand::SetPttActive { active, reply } => {
                reply_logged("set_ptt_active", reply, self.set_ptt_active(active));
            }
            SessionCommand::CancelIdentityUpgrade { reply } => {
                self.reconnect.cancel_identity_upgrade();
                self.hydration.update(|snap| {
                    snap.identity_upgrade_target = None;
                    snap.identity_upgrade_identity_id = None;
                });
                if matches!(self.state, SessionState::Reconnecting { .. }) {
                    self.reconnect.disable_auto_reconnect();
                    self.active_server_id = None;
                    self.active_connection_identity_id = None;
                    self.clear_recent_messages();
                    self.set_state(SessionState::Disconnected);
                }
                let _ = reply.send(Ok(()));
            }
            SessionCommand::IdentityUpgradeFinished {
                generation,
                identity_id,
                upgraded,
                error,
            } => match self
                .reconnect
                .finish_identity_upgrade(generation, upgraded.is_some())
            {
                IdentityUpgradeFinish::StaleGeneration => return true,
                IdentityUpgradeFinish::Cancelled => {
                    self.hydration.update(|snap| {
                        snap.identity_upgrade_target = None;
                        snap.identity_upgrade_identity_id = None;
                    });
                    tracing::info!(
                        target: "session",
                        generation,
                        identity_id = %identity_id,
                        "identity upgrade cancelled"
                    );
                    if matches!(self.state, SessionState::Reconnecting { .. }) {
                        self.reconnect.disable_auto_reconnect();
                        self.active_server_id = None;
                        self.active_connection_identity_id = None;
                        self.clear_recent_messages();
                        self.set_state(SessionState::Disconnected);
                    }
                }
                IdentityUpgradeFinish::Succeeded => {
                    self.hydration.update(|snap| {
                        snap.identity_upgrade_target = None;
                        snap.identity_upgrade_identity_id = None;
                    });
                    if let Some(upgraded_identity) = upgraded {
                        match self
                            .identities
                            .commit_upgraded_identity(&identity_id, upgraded_identity)
                        {
                            Ok(level) => {
                                tracing::info!(
                                    target: "session",
                                    identity_id = %identity_id,
                                    level,
                                    "identity upgrade persisted"
                                );
                                self.emit(SessionEvent::IdentityUpgraded { identity_id, level });
                                self.emit(SessionEvent::Identities(self.identities.view()));
                                self.schedule_reconnect();
                            }
                            Err(err) => {
                                tracing::warn!(
                                    target: "session",
                                    identity_id = %identity_id,
                                    code = command_error_code(&err),
                                    error = %err,
                                    "failed to persist upgraded identity"
                                );
                                self.emit(SessionEvent::Failed {
                                    message: crate::notices::SESSION_IDENTITY_UPGRADE_FAILED.into(),
                                });
                                if matches!(self.state, SessionState::Reconnecting { .. }) {
                                    self.abandon_reconnect_to_disconnected();
                                }
                            }
                        }
                    } else if matches!(self.state, SessionState::Reconnecting { .. }) {
                        self.abandon_reconnect_to_disconnected();
                    }
                }
                IdentityUpgradeFinish::Failed { retry } => {
                    self.hydration.update(|snap| {
                        snap.identity_upgrade_target = None;
                        snap.identity_upgrade_identity_id = None;
                    });
                    let detail = error.unwrap_or_else(|| "identity upgrade failed".into());
                    crate::log_warn!(
                        identity_id = identity_id.as_str(),
                        error = detail;
                        "identity upgrade failed"
                    );
                    self.emit(SessionEvent::Failed {
                        message: crate::notices::SESSION_IDENTITY_UPGRADE_FAILED.into(),
                    });
                    if retry {
                        self.schedule_reconnect();
                    } else if matches!(self.state, SessionState::Reconnecting { .. }) {
                        self.abandon_reconnect_to_disconnected();
                    }
                }
            },
            SessionCommand::SetAutoReconnect { enabled, reply } => {
                self.reconnect.set_auto_reconnect(enabled);
                let _ = reply.send(Ok(()));
            }
            SessionCommand::ListAudioDevices { reply } => {
                self.spawn_list_audio_devices(reply);
            }
            SessionCommand::SetAudioDevices {
                input,
                output,
                reply,
            } => {
                reply_logged(
                    "set_audio_devices",
                    reply,
                    self.set_audio_devices(input, output),
                );
            }
            SessionCommand::NotifyAudioDevicesChanged => {
                self.schedule_audio_topology_changed(true);
            }
            SessionCommand::SetMicGain {
                gain_db,
                persist,
                reply,
            } => {
                reply_logged("set_mic_gain", reply, self.set_mic_gain(gain_db, persist));
            }
            SessionCommand::SetMemberAudio {
                uid,
                volume_offset_percent,
                muted,
                persist,
                reply,
            } => {
                reply_logged(
                    "set_member_audio",
                    reply,
                    self.set_member_audio(uid, volume_offset_percent, muted, persist),
                );
            }
            SessionCommand::RegisterBuiltinSoundCues { assets, reply } => {
                self.register_builtin_sound_cues(assets);
                let _ = reply.send(Ok(()));
            }
            SessionCommand::SetSoundCuesConfig {
                config,
                persist,
                reply,
            } => {
                reply_logged(
                    "set_sound_cues_config",
                    reply,
                    self.set_sound_cues_config(config, persist),
                );
            }
            SessionCommand::SetCustomSoundCue {
                cue_id,
                source_path,
                reply,
            } => {
                self.spawn_set_custom_sound_cue(cue_id, source_path, reply);
            }
            SessionCommand::ClearCustomSoundCue { cue_id, reply } => {
                reply_logged(
                    "clear_custom_sound_cue",
                    reply,
                    self.clear_custom_sound_cue(cue_id),
                );
            }
            SessionCommand::PreviewSoundCue { cue_id, reply } => {
                reply_logged("preview_sound_cue", reply, self.preview_sound_cue(cue_id));
            }
            SessionCommand::SetMicPermitted { granted, reply } => {
                let changed = self.mic_permitted != granted;
                let res = self.set_mic_permitted(granted);
                let ok = res.is_ok();
                reply_logged("set_mic_permitted", reply, res);
                if ok && changed && self.client.is_some() {
                    self.request_state_update().await;
                }
            }
            SessionCommand::UploadFile {
                local_path,
                remote_path,
                channel_id,
                password,
                overwrite,
                reply,
            } => {
                let _ = reply.send(
                    self.upload_file(local_path, remote_path, channel_id, password, overwrite)
                        .await,
                );
            }
            SessionCommand::UploadAvatar { bytes, reply } => {
                let _ = reply.send(self.upload_avatar(bytes).await);
            }
            SessionCommand::DeleteAvatar { reply } => {
                let _ = reply.send(self.delete_avatar().await);
            }
            SessionCommand::FetchIcon { icon_id, reply } => {
                self.fetch_channel_icon(icon_id, reply);
            }
            SessionCommand::FetchAvatar { uid, reply } => {
                self.fetch_avatar(uid, reply);
            }
            SessionCommand::DownloadFile {
                remote_path,
                local_path,
                channel_id,
                password,
                reply,
            } => {
                let _ = reply.send(
                    self.download_file(remote_path, local_path, channel_id, password)
                        .await,
                );
            }
            SessionCommand::CancelTransfer { id, reply } => {
                let _ = reply.send(self.cancel_transfer(id).await);
            }
            SessionCommand::ChannelFileAccess { channel_id, reply } => {
                let result = match self.connected() {
                    Ok(client) => {
                        let self_row = self
                            .self_client_id
                            .and_then(|id| self.directory.known_client_row(id));
                        let self_channel_id = self.self_channel_id;
                        let self_channel_group_cleared = self.self_client_id.is_some_and(|id| {
                            self.directory.is_channel_group_cleared(id, self_channel_id)
                        });
                        crate::channel_tools::channel_file_access(
                            &client,
                            self.directory.channel_tools_mut(),
                            channel_id,
                            self_channel_id,
                            self_row.as_ref(),
                            self_channel_group_cleared,
                        )
                        .await
                    }
                    Err(error) => {
                        log_command_rejected("channel_file_access", &error);
                        Err(error)
                    }
                };
                let _ = reply.send(result);
            }
            SessionCommand::CreateDirectory {
                channel_id,
                path,
                password,
                reply,
            } => {
                let _ = reply.send(self.create_directory(channel_id, path, password).await);
            }
            SessionCommand::InspectDirectory {
                channel_id,
                path,
                password,
                reply,
            } => {
                let _ = reply.send(self.inspect_directory(channel_id, path, password).await);
            }
            SessionCommand::RenameFile {
                channel_id,
                old_path,
                new_path,
                is_directory,
                password,
                reply,
            } => {
                let _ = reply.send(
                    self.rename_file(channel_id, old_path, new_path, is_directory, password)
                        .await,
                );
            }
            SessionCommand::DeleteFile {
                channel_id,
                path,
                is_directory,
                password,
                reply,
            } => {
                let _ = reply.send(
                    self.delete_file(channel_id, path, is_directory, password)
                        .await,
                );
            }
            SessionCommand::UploadChannelImage {
                channel_id,
                bytes,
                password,
                on_progress,
                reply,
            } => {
                let _ = reply.send(
                    self.upload_channel_image(channel_id, bytes, password, on_progress)
                        .await,
                );
            }
            SessionCommand::FetchChannelImage {
                channel_id,
                remote_path,
                on_progress,
                reply,
            } => {
                self.fetch_channel_image(channel_id, remote_path, on_progress, reply);
            }
            SessionCommand::JoinStream {
                stream_id,
                source_clid,
                reply,
            } => {
                let _ = reply.send(self.join_stream(stream_id, source_clid));
            }
            SessionCommand::LeaveStream { stream_id, reply } => {
                self.leave_stream(stream_id, reply);
            }
            SessionCommand::SendStreamAnswer {
                stream_id,
                target_clid,
                sdp,
                reply,
            } => {
                self.send_stream_answer(stream_id, target_clid, sdp, reply);
            }
            SessionCommand::SendStreamIceCandidate {
                stream_id,
                target_clid,
                sdp,
                mid,
                m_line,
                reply,
            } => {
                self.send_stream_ice_candidate(stream_id, target_clid, sdp, mid, m_line, reply);
            }
            SessionCommand::StartScreenShare {
                name,
                audio,
                bitrate,
                viewer_limit,
                reply,
            } => {
                self.start_screen_share(name, audio, bitrate, viewer_limit, reply);
            }
            SessionCommand::StopScreenShare { reply } => {
                self.stop_screen_share(reply);
            }
            SessionCommand::RespondStreamJoinRequest {
                viewer_clid,
                accept,
                offer_sdp,
                reply,
            } => {
                self.respond_stream_join_request(viewer_clid, accept, offer_sdp, reply);
            }
            SessionCommand::SendPublisherIceCandidate {
                viewer_clid,
                sdp,
                mid,
                m_line,
                reply,
            } => {
                self.send_publisher_ice_candidate(viewer_clid, sdp, mid, m_line, reply);
            }
            SessionCommand::KickStreamViewer { viewer_clid, reply } => {
                self.kick_stream_viewer(viewer_clid, reply);
            }
            SessionCommand::QueryPeerIdentity { target_clid, reply } => {
                let _ = reply.send(self.query_peer_identity(target_clid));
            }
            SessionCommand::FetchBotCommands {
                target_clid,
                target_uid,
                reply,
            } => {
                let _ = reply.send(self.fetch_bot_commands(target_clid, &target_uid));
            }
            SessionCommand::FetchWebPanel {
                target_clid,
                target_uid,
                reply,
            } => {
                let _ = reply.send(self.fetch_web_panel(target_clid, &target_uid));
            }
            SessionCommand::SetPowerMode { mode, reply } => {
                self.set_power_mode(mode);
                let _ = reply.send(Ok(()));
            }
            SessionCommand::SyncAudioSettings(mut audio) => {
                if !self.store_path.as_os_str().is_empty()
                    && let Ok((input, output, mic_gains, member_audio, sound_cues)) =
                        SettingsManager::with(|s| {
                            (
                                s.audio.input_device_id.clone(),
                                s.audio.output_device_id.clone(),
                                s.audio.mic_gains.clone(),
                                s.audio.member_audio.clone(),
                                s.audio.sound_cues.clone(),
                            )
                        })
                {
                    audio.input_device_id = input;
                    audio.output_device_id = output;
                    audio.mic_gains = mic_gains;
                    audio.member_audio = member_audio;
                    audio.sound_cues = sound_cues;
                }
                self.apply_audio_settings(&audio);
            }
            SessionCommand::ShowServerQueryClientsChanged(enabled) => {
                self.set_show_server_query_clients(enabled);
            }
            SessionCommand::Hydrate { reply } => {
                let _ = reply.send(self.build_hydration_snapshot());
            }
            SessionCommand::HandleHeadlessHotkey { action, pressed } => {
                self.handle_headless_hotkey(action, pressed).await;
            }
            SessionCommand::HandleHeadlessTrayAction { action } => {
                self.handle_headless_tray_action(action).await;
            }
            SessionCommand::LoadHistoryPage {
                target_mode,
                target_id,
                peer_uid,
                before_cursor,
                limit,
                reply,
            } => {
                let _ = reply.send(
                    self.load_history_page(target_mode, target_id, peer_uid, before_cursor, limit)
                        .await,
                );
            }
            SessionCommand::ClearHistory { reply } => {
                let _ = reply.send(self.clear_history().await);
            }
            SessionCommand::ClearMediaCache { reply } => {
                let result = self
                    .media
                    .clear_media_cache(&self.store_path)
                    .await
                    .map_err(|err| {
                        tracing::warn!(
                            target: "session",
                            error = %err,
                            "failed to clear media cache"
                        );
                        SessionError::Storage(err)
                    });
                if result.is_ok() {
                    tracing::info!(target: "session", "media cache cleared");
                }
                let _ = reply.send(result);
            }
            SessionCommand::UpdateNickname { nickname, reply } => {
                reply_logged(
                    "update_nickname",
                    reply,
                    self.update_nickname(nickname).await,
                );
            }
        }
        true
    }
}
