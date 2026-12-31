//! Actor 内部信号与协议事件分发。

use super::*;

impl Actor {
    pub(super) async fn handle_signal(&mut self, signal: SessionSignal) {
        match signal {
            SessionSignal::TextMessage { epoch, mut message } => {
                if epoch != self.connection_epoch {
                    return;
                }
                self.resolve_text_message_routing(&mut message);
                if message.target_mode == 1 && !message.from_self && message.from_id > 0 {
                    self.clear_dm_typing_peer(message.from_id);
                }
                message.seq = self.alloc_message_seq();
                if let Some(server_id) = self.active_server_id.clone() {
                    let path = store::history_path(&self.store_path);
                    match store::append_history(&path, &server_id, &message).await {
                        Ok(cursor) => {
                            message.history_cursor = cursor;
                            if self.oldest_history_cursor.is_none() && cursor > 0 {
                                self.oldest_history_cursor = Some(cursor);
                            }
                        }
                        Err(err) => {
                            crate::log_warn!(error = err; "failed to write message history");
                            self.emit(SessionEvent::Failed {
                                message: crate::notices::SESSION_HISTORY_WRITE_FAILED.into(),
                            });
                        }
                    }
                }
                self.push_recent_message(message.clone());
                let is_incoming_dm = message.target_mode == 1 && !message.from_self;
                self.emit(SessionEvent::TextMessage(message));
                if is_incoming_dm {
                    self.play_cue(audio::cues::SoundCueKind::DmReceive, false, false);
                }
            }
            SessionSignal::Poked {
                epoch,
                from,
                message,
            } => {
                if epoch != self.connection_epoch {
                    return;
                }
                self.emit(SessionEvent::Poked { from, message });
                self.play_cue(audio::cues::SoundCueKind::Poke, false, false);
            }
            SessionSignal::ClientJoined {
                epoch,
                client,
                avatar_hash,
            } => {
                if epoch != self.connection_epoch {
                    return;
                }
                let mut client = *client;
                self.directory.clear_client_group_overrides(client.id);
                let prev = self.directory.known_client_row(client.id);
                let was_visible = prev.as_ref().map(|p| self.is_client_visible(p));
                if let Some(prev) = prev
                    && prev.is_server_query == client.is_server_query
                {
                    let same_identity = (!client.uid.is_empty() && client.uid == prev.uid)
                        || (client.uid.is_empty() && prev.uid.is_empty());
                    let channel_changed = client.channel_id != 0
                        && prev.channel_id != 0
                        && client.channel_id != prev.channel_id;
                    if client.nickname.is_empty() && !prev.nickname.is_empty() {
                        client.nickname = prev.nickname;
                    }
                    if client.uid.is_empty() && !prev.uid.is_empty() {
                        client.uid = prev.uid;
                    }
                    if client.channel_id == 0 && prev.channel_id != 0 {
                        client.channel_id = prev.channel_id;
                    }
                    if client.talk_power == 0 && prev.talk_power != 0 {
                        client.talk_power = prev.talk_power;
                    }
                    client.input_muted = client.input_muted.or(prev.input_muted);
                    client.output_muted = client.output_muted.or(prev.output_muted);
                    client.output_only_muted = client.output_only_muted.or(prev.output_only_muted);
                    client.has_input_hardware =
                        client.has_input_hardware.or(prev.has_input_hardware);
                    client.has_output_hardware =
                        client.has_output_hardware.or(prev.has_output_hardware);
                    client.away = client.away.or(prev.away);
                    if client.away != Some(false) {
                        client.away_message = client.away_message.or(prev.away_message);
                    }
                    client.is_priority_speaker =
                        client.is_priority_speaker.or(prev.is_priority_speaker);
                    client.is_recording = client.is_recording.or(prev.is_recording);
                    client.icon_id = client.icon_id.or(prev.icon_id);
                    if same_identity && !channel_changed && client.channel_group_id.is_none() {
                        client.channel_group_id = prev.channel_group_id;
                        client.channel_group_inherited_channel_id =
                            prev.channel_group_inherited_channel_id;
                    }
                    client.country = client.country.or(prev.country);
                    client.is_streaming = client.is_streaming || prev.is_streaming;
                }
                self.sync_avatar_hash_from_join(&client.uid, avatar_hash);
                if Some(client.id) == self.self_client_id {
                    if client.channel_id == 0 && self.self_channel_id != 0 {
                        client.channel_id = self.self_channel_id;
                    }
                    if !client.uid.is_empty() {
                        self.self_uid = Some(client.uid.clone());
                    }
                    self.apply_self_voice_flags_to_row(&mut client);
                }
                let client_id = client.id;
                let client_channel_id = client.channel_id;
                let visible = self.is_client_visible(&client);
                if was_visible == Some(true) && !visible {
                    self.channel_peers_snapshot.remove(&client_id);
                    self.open_protocol_peer_left(client_id);
                    self.on_stream_peer_left(client_id);
                }
                if !client.is_server_query {
                    self.open_protocol_peer_joined(client.id, &client.uid);
                }
                self.enrich_client(&mut client);
                self.directory.upsert_client(client.clone());
                self.record_client_channel(client_id, client_channel_id);
                self.sync_priority_speakers();
                self.sync_member_audio_overrides();
                self.on_peer_joined_channel(&client);
                if visible {
                    self.emit_ui_directory_event(SessionEvent::ClientJoined(client));
                } else if was_visible == Some(true) {
                    self.emit_ui_directory_event(SessionEvent::ClientLeft { id: client_id });
                }
                self.sync_streams_view();
            }
            SessionSignal::ClientMoved {
                epoch,
                id,
                channel_id,
            } => {
                if epoch != self.connection_epoch {
                    return;
                }
                let moved_client = self.build_moved_client_view(id, channel_id);
                self.directory.upsert_client(moved_client.clone());
                let snapshot_emitted = if self.self_client_id == Some(id) {
                    self.on_self_moved(channel_id).await
                } else {
                    self.on_stream_peer_moved(id, channel_id);
                    self.on_peer_moved_channel(&moved_client);
                    false
                };
                if !snapshot_emitted && self.is_client_visible(&moved_client) {
                    self.emit_ui_directory_event(SessionEvent::ClientMoved(moved_client));
                }
                self.sync_priority_speakers();
                self.sync_member_audio_overrides();
            }
            SessionSignal::ClientLeft {
                epoch,
                id,
                previous_is_server_query,
            } => {
                if epoch == self.connection_epoch {
                    let was_visible = match self.directory.known_client_row(id) {
                        Some(ref row) => self.is_client_visible(row),
                        None => {
                            self.show_server_query_clients
                                || !previous_is_server_query.unwrap_or(false)
                        }
                    };
                    self.directory.clear_client_group_overrides(id);
                    self.directory.remove_client(id);
                    self.clear_dm_typing_peer(id);
                    self.open_protocol_peer_left(id);
                    self.on_stream_peer_left(id);
                    self.on_peer_left_channel(id);
                    self.sync_priority_speakers();
                    self.sync_member_audio_overrides();
                    if was_visible {
                        self.emit_ui_directory_event(SessionEvent::ClientLeft { id });
                    }
                }
            }
            SessionSignal::PluginCommand { epoch, event } => {
                if epoch != self.connection_epoch {
                    return;
                }
                self.handle_open_protocol_command(event);
            }
            SessionSignal::StreamsBusEvent { epoch, event } => {
                if epoch == self.connection_epoch {
                    self.handle_streams_bus_event(event);
                }
            }
            SessionSignal::WatchResolved {
                epoch,
                stream_epoch,
                watch_id,
                stream_id,
                outcome,
            } => {
                if epoch == self.connection_epoch && self.streams.matches_epoch(stream_epoch) {
                    self.handle_watch_resolved(watch_id, stream_id, outcome);
                } else if let Ok(view) = outcome
                    && !view.closed()
                {
                    tokio::task::spawn_local(async move {
                        let _ = view.leave().await;
                    });
                }
            }
            SessionSignal::ViewerPeerEvent {
                epoch,
                stream_epoch,
                watch_id,
                stream_id,
                event,
            } => {
                if epoch == self.connection_epoch && self.streams.matches_epoch(stream_epoch) {
                    self.handle_viewer_peer_event(watch_id, stream_id, event);
                }
            }
            SessionSignal::PublishedStreamEvent {
                epoch,
                stream_epoch,
                stream_id,
                event,
            } => {
                if epoch == self.connection_epoch && self.streams.matches_epoch(stream_epoch) {
                    self.handle_published_stream_event(stream_id, event);
                }
            }
            SessionSignal::JoinRequestClosed {
                epoch,
                stream_epoch,
                stream_id,
                viewer_clid,
                token,
                cause,
            } => {
                if epoch == self.connection_epoch && self.streams.matches_epoch(stream_epoch) {
                    self.handle_join_request_closed(stream_id, viewer_clid, token, cause);
                }
            }
            SessionSignal::PublisherPeerEvent {
                epoch,
                stream_epoch,
                stream_id,
                viewer_clid,
                token,
                event,
            } => {
                if epoch == self.connection_epoch && self.streams.matches_epoch(stream_epoch) {
                    self.handle_publisher_peer_event(stream_id, viewer_clid, token, event);
                }
            }
            SessionSignal::StartScreenShareResolved {
                epoch,
                stream_epoch,
                publish_token,
                outcome,
                reply,
            } => {
                self.handle_start_screen_share_resolved(
                    epoch,
                    stream_epoch,
                    publish_token,
                    outcome,
                    reply,
                );
            }
            SessionSignal::StreamJoinResponseResolved(response) => {
                self.handle_stream_join_response_resolved(response);
            }
            SessionSignal::StreamCommandFinished(finished) => {
                self.handle_stream_command_finished(finished);
            }
            SessionSignal::ConnectionInfo { epoch, items } => {
                if epoch != self.connection_epoch {
                    return;
                }
                let Some(params) = items.iter().find(|item| match self.self_client_id {
                    Some(id) => {
                        item.get("clid").and_then(|value| value.parse::<i32>().ok()) == Some(id)
                    }
                    None => true,
                }) else {
                    return;
                };
                let round_trip = self.client.as_ref().and_then(|client| client.round_trip());
                let packet_loss = self.client.as_ref().and_then(|client| client.packet_loss());
                let Some(monitor) = &mut self.network_monitor else {
                    return;
                };
                monitor.apply_round_trip(round_trip);
                monitor.apply_packet_loss(packet_loss);
                monitor.apply_connection_info(params);
                let telemetry = monitor.snapshot(now_millis());
                self.emit_ui_network(telemetry);
                self.update_adaptive_fec();
            }
            SessionSignal::ViewUpdated { epoch, revision } => {
                if epoch == self.connection_epoch
                    && let Some(client) = self.client.clone()
                {
                    let view = client.view();
                    if view.status() == tsclient_rs::ViewStatus::Live
                        && self
                            .directory
                            .advance_view_revision(revision.max(view.revision()))
                    {
                        self.directory.reset_group_definitions();
                        self.handle_view_snapshot(view.channels(), view.clients());
                    }
                }
            }
            SessionSignal::ChannelUnsubscribed { epoch, channel_id } => {
                if epoch == self.connection_epoch {
                    self.directory.remove_subscribed_channel(channel_id);
                }
            }
            SessionSignal::ChannelCreated { epoch, event } => {
                if epoch == self.connection_epoch {
                    self.handle_channel_created(*event);
                }
            }
            SessionSignal::ChannelEdited { epoch, event } => {
                if epoch == self.connection_epoch {
                    self.handle_channel_edited(*event);
                }
            }
            SessionSignal::ChannelMoved { epoch, event } => {
                if epoch == self.connection_epoch {
                    self.handle_channel_moved(event);
                }
            }
            SessionSignal::ChannelDeleted { epoch, event } => {
                if epoch == self.connection_epoch {
                    self.handle_channel_deleted(*event);
                }
            }
            SessionSignal::ChannelDescriptionChanged { epoch, channel_id } => {
                if epoch == self.connection_epoch {
                    self.handle_channel_description_changed(channel_id);
                }
            }
            SessionSignal::ChannelPasswordChanged { epoch, channel_id } => {
                if epoch == self.connection_epoch {
                    self.handle_channel_password_changed(channel_id).await;
                }
            }
            SessionSignal::ClientChatComposing {
                epoch,
                client_id,
                uid,
            } => {
                if epoch == self.connection_epoch {
                    self.handle_client_chat_composing(client_id, uid, Instant::now());
                }
            }
            SessionSignal::ClientChatClosed { epoch, client_id } => {
                if epoch == self.connection_epoch {
                    self.clear_dm_typing_peer(client_id);
                }
            }
            SessionSignal::ClientUpdated { epoch, event } => {
                if epoch != self.connection_epoch {
                    return;
                }
                let id = event.id;
                let is_self = self.self_client_id == Some(id);
                let current = self.client.as_ref().and_then(|c| c.view().client(id));
                let resolved_uid = current
                    .as_ref()
                    .and_then(|c| c.uid.as_deref())
                    .filter(|uid| !uid.is_empty())
                    .or_else(|| {
                        event
                            .changes
                            .uid
                            .value()
                            .map(String::as_str)
                            .filter(|uid| !uid.is_empty())
                    })
                    .map(str::to_string)
                    .or_else(|| self.directory.find_non_empty_client_uid(id))
                    .unwrap_or_default();
                match &event.changes.avatar_hash {
                    tsclient_rs::Patch::Unchanged => {}
                    tsclient_rs::Patch::Clear => {
                        self.sync_avatar_hash_from_update(&resolved_uid, None);
                    }
                    tsclient_rs::Patch::Set(hash) => {
                        self.sync_avatar_hash_from_update(&resolved_uid, Some(hash.clone()));
                    }
                }
                if !event.changes.server_groups.is_unchanged() {
                    self.directory.clear_server_group_override(id);
                }
                if !event.changes.channel_group_id.is_unchanged() {
                    self.directory.clear_moved_channel_group(id);
                }
                let mut self_access_changed = false;
                if is_self {
                    if !resolved_uid.is_empty() {
                        self.self_uid = Some(resolved_uid.clone());
                    }
                    match &event.changes.server_groups {
                        tsclient_rs::Patch::Set(groups) => {
                            self_access_changed |= self.directory.sync_self_server_groups(groups);
                        }
                        tsclient_rs::Patch::Clear => {
                            self_access_changed |= self.directory.sync_self_server_groups(&[]);
                        }
                        tsclient_rs::Patch::Unchanged => {
                            if self
                                .directory
                                .server_group_override(id, &resolved_uid)
                                .is_none()
                                && let Some(groups) =
                                    current.as_ref().and_then(|c| c.server_groups.as_ref())
                            {
                                self_access_changed |=
                                    self.directory.sync_self_server_groups(groups);
                            }
                        }
                    }
                    match &event.changes.channel_group_id {
                        tsclient_rs::Patch::Set(cgid) => {
                            self_access_changed |=
                                self.directory.sync_self_channel_group(Some(*cgid));
                        }
                        tsclient_rs::Patch::Clear => {
                            self_access_changed |= self.directory.sync_self_channel_group(None);
                        }
                        tsclient_rs::Patch::Unchanged => {
                            let effective_channel = current
                                .as_ref()
                                .map(|c| c.channel_id)
                                .filter(|&cid| cid != 0)
                                .unwrap_or(self.self_channel_id);
                            if !self
                                .directory
                                .is_channel_group_cleared(id, effective_channel)
                                && let Some(cgid) =
                                    current.as_ref().and_then(|c| c.channel_group_id)
                            {
                                self_access_changed |=
                                    self.directory.sync_self_channel_group(Some(cgid));
                            }
                        }
                    }
                }
                let existing = self.directory.known_client_row(id);
                let was_visible = existing.as_ref().map(|prev| self.is_client_visible(prev));
                let mut row = match (current, existing) {
                    (Some(current), Some(prev)) => snapshot::merge_client_from_current(
                        ClientView::from(current),
                        &prev,
                        &event.changes,
                        is_self,
                    ),
                    (Some(current), None) => ClientView::from(current),
                    (None, Some(mut prev)) => {
                        snapshot::apply_changes_to_client_view(&mut prev, &event.changes);
                        prev
                    }
                    (None, None) if is_self => {
                        let mut row = ClientView {
                            id,
                            nickname: self
                                .reconnect
                                .last_nickname()
                                .map(str::to_string)
                                .unwrap_or_default(),
                            uid: resolved_uid,
                            channel_id: self.self_channel_id,
                            ..ClientView::default()
                        };
                        snapshot::apply_changes_to_client_view(&mut row, &event.changes);
                        row
                    }
                    (None, None) => {
                        if self_access_changed {
                            self.emit_ui_access_changed();
                        }
                        return;
                    }
                };
                if event.changes.server_groups.is_unchanged()
                    && let Some(override_groups) =
                        self.directory.server_group_override(id, &row.uid)
                {
                    row.server_groups = override_groups.to_vec();
                }
                if event.changes.channel_group_id.is_unchanged()
                    && self.directory.is_channel_group_cleared(id, row.channel_id)
                {
                    row.channel_group_id = None;
                    row.channel_group_inherited_channel_id = None;
                }
                if is_self {
                    let local = self.local_voice_flags();
                    let patch_input_muted = event.changes.input_muted.value().copied();
                    let patch_output_muted = event.changes.output_muted.value().copied();
                    let patch_away = event.changes.away.value().copied();
                    let patch_away_message = match &event.changes.away_message {
                        tsclient_rs::Patch::Set(msg) => Some(msg.as_str()),
                        tsclient_rs::Patch::Clear => Some(""),
                        tsclient_rs::Patch::Unchanged => None,
                    };
                    let resolved = self.voice_report.resolve_self_flags(
                        &local,
                        patch_input_muted,
                        patch_output_muted,
                        patch_away,
                        patch_away_message,
                    );
                    row.input_muted = Some(resolved.input_muted);
                    row.output_muted = Some(resolved.output_muted);
                    row.has_input_hardware = Some(local.input_hardware);
                    row.has_output_hardware = Some(local.output_hardware);
                    row.away = Some(resolved.away);
                    row.away_message = if patch_away.is_some() || patch_away_message.is_some() {
                        // 自身离开文案以合并结果覆盖，清空时下发空串抹掉本地缓存的旧文案。
                        Some(resolved.away_message.clone())
                    } else {
                        resolved.row_away_message()
                    };
                    if patch_away.is_some()
                        && (self.voice_report.dirty_mask & DIRTY_AWAY) == 0
                        && !self.voice_state.testing_mic
                        && self.voice_state.away != resolved.away
                    {
                        self.manual_away = resolved.away;
                        self.voice_state.away = resolved.away;
                        self.emit_voice_state();
                    }
                }
                self.enrich_client(&mut row);
                let now_visible = self.is_client_visible(&row);
                if was_visible == Some(false) && now_visible {
                    self.directory.upsert_client(row.clone());
                } else {
                    self.directory.update_existing_client(row.clone());
                }
                self.sync_priority_speakers();
                self.sync_member_audio_overrides();
                match (was_visible, now_visible) {
                    (Some(true), true) | (None, true) => {
                        self.emit_ui_directory_event(SessionEvent::ClientUpdated(row));
                    }
                    (Some(true), false) => {
                        self.channel_peers_snapshot.remove(&id);
                        self.open_protocol_peer_left(id);
                        self.on_stream_peer_left(id);
                        self.emit_ui_directory_event(SessionEvent::ClientLeft { id });
                    }
                    (Some(false), true) => {
                        if !row.is_server_query {
                            self.open_protocol_peer_joined(row.id, &row.uid);
                        }
                        if self.self_channel_id != 0
                            && self.channel_roster_channel_id == self.self_channel_id
                        {
                            self.rebuild_channel_peers_silently(self.self_channel_id);
                        }
                        self.emit_ui_directory_event(SessionEvent::ClientJoined(row));
                    }
                    (Some(false), false) | (None, false) => {}
                }
                if self_access_changed {
                    self.emit_ui_access_changed();
                }
            }
            SessionSignal::ClientServerGroupChanged {
                epoch,
                client_id,
                uid,
                group_id,
                added,
            } => {
                if epoch != self.connection_epoch || group_id == 0 {
                    return;
                }
                let view_info = self
                    .client
                    .as_ref()
                    .and_then(|client| client.view().client(client_id));
                let resolved_uid = if !uid.is_empty() {
                    Some(uid)
                } else {
                    view_info
                        .as_ref()
                        .and_then(|info| info.uid.clone())
                        .filter(|value| !value.is_empty())
                        .or_else(|| {
                            (self.self_client_id == Some(client_id))
                                .then(|| self.self_uid.clone())
                                .flatten()
                        })
                };
                let fallback_groups = view_info.and_then(|info| info.server_groups).or_else(|| {
                    (self.self_client_id == Some(client_id))
                        .then(|| self.directory.self_server_groups_owned())
                });
                if let Some(updated_row) = self.directory.apply_client_server_group_change(
                    client_id,
                    resolved_uid.as_deref(),
                    group_id,
                    added,
                    fallback_groups.as_deref(),
                ) {
                    if self.is_client_visible(&updated_row) {
                        self.emit_ui_directory_event(SessionEvent::ClientUpdated(
                            updated_row.clone(),
                        ));
                    }
                    if self.self_client_id == Some(client_id) {
                        self.directory
                            .sync_self_server_groups(&updated_row.server_groups);
                        self.directory.reset_permissions();
                        self.emit_ui_access_changed();
                    }
                } else if self.self_client_id == Some(client_id) {
                    let mut groups = self.directory.self_server_groups_owned();
                    if added {
                        if !groups.contains(&group_id) {
                            groups.push(group_id);
                        }
                    } else {
                        groups.retain(|&g| g != group_id);
                    }
                    self.directory.sync_self_server_groups(&groups);
                    self.directory.reset_permissions();
                    self.emit_ui_access_changed();
                }
            }
            SessionSignal::ClientChannelGroupChanged {
                epoch,
                client_id,
                channel_id,
                channel_group_id,
                inherited_channel_id,
            } => {
                if epoch != self.connection_epoch {
                    return;
                }
                let inherited = channel_group_id != 0
                    && channel_id != 0
                    && inherited_channel_id != 0
                    && inherited_channel_id != channel_id;
                tracing::debug!(
                    target: "session",
                    client_id,
                    channel_id,
                    channel_group_id,
                    inherited_channel_id,
                    inherited,
                    "client channel group changed"
                );
                if let Some(updated_row) = self.directory.apply_client_channel_group_change(
                    client_id,
                    channel_id,
                    channel_group_id,
                    inherited_channel_id,
                ) && self.is_client_visible(&updated_row)
                {
                    self.emit_ui_directory_event(SessionEvent::ClientUpdated(updated_row));
                }
                if self.self_client_id == Some(client_id) {
                    let affects_current_channel = channel_id == 0
                        || self.self_channel_id == 0
                        || channel_id == self.self_channel_id;
                    if affects_current_channel {
                        let next = (channel_group_id != 0).then_some(channel_group_id);
                        self.directory.sync_self_channel_group(next);
                        self.directory.reset_permissions();
                        self.emit_ui_access_changed();
                    }
                }
            }
            SessionSignal::Disconnected {
                epoch,
                message,
                removed,
                banned_connect,
                should_retry,
            } => {
                if epoch != self.connection_epoch {
                    return;
                }
                if let Some(removed) = removed {
                    if removed.reason_id == 5 || removed.reason_id == 6 {
                        let kind = if removed.reason_id == 6 {
                            crate::KickKind::Ban
                        } else {
                            crate::KickKind::Server
                        };
                        self.on_removed_from_server(
                            kind,
                            removed.invoker_name,
                            removed.reason_msg,
                            removed.ban_duration_ms,
                            message,
                        )
                        .await;
                    } else if !should_retry {
                        self.reconnect.disable_auto_reconnect();
                        self.on_connection_lost(crate::notices::SESSION_KICKED, message, false)
                            .await;
                    } else {
                        self.on_connection_lost(
                            crate::notices::SESSION_CONNECTION_LOST,
                            message,
                            true,
                        )
                        .await;
                    }
                } else if let Some(ban) = banned_connect {
                    self.on_removed_from_server(
                        ban.kind,
                        String::new(),
                        String::new(),
                        ban.ban_duration_ms,
                        message,
                    )
                    .await;
                } else if !should_retry {
                    self.reconnect.disable_auto_reconnect();
                    self.on_connection_lost(crate::notices::SESSION_CONNECT_DENIED, message, false)
                        .await;
                } else {
                    self.on_connection_lost(crate::notices::SESSION_CONNECTION_LOST, message, true)
                        .await;
                }
            }
            SessionSignal::Kicked { epoch, event } => {
                if epoch != self.connection_epoch {
                    return;
                }
                match event.reason_id {
                    4 => {
                        // 频道踢（reason_id=4）仍在服务器内，绝不销毁会话或关闭自动重连。
                        tracing::warn!(
                            target: "session",
                            invoker = %event.invoker_name,
                            reason_id = event.reason_id,
                            reason_len = event.reason_msg.len(),
                            "kicked from channel"
                        );
                        self.emit(SessionEvent::Kicked {
                            kind: crate::KickKind::Channel,
                            invoker_name: event.invoker_name,
                            reason: event.reason_msg,
                            ban_duration_ms: None,
                        });
                    }
                    5 | 6 => {
                        let kind = if event.reason_id == 6 {
                            crate::KickKind::Ban
                        } else {
                            crate::KickKind::Server
                        };
                        let detail = connect::format_removed_for_log(
                            event.reason_id,
                            &event.reason_msg,
                            event.ban_duration_ms,
                        );
                        self.on_removed_from_server(
                            kind,
                            event.invoker_name,
                            event.reason_msg,
                            event.ban_duration_ms,
                            detail,
                        )
                        .await;
                    }
                    other => {
                        self.reconnect.disable_auto_reconnect();
                        let detail = connect::format_removed_for_log(
                            other,
                            &event.reason_msg,
                            event.ban_duration_ms,
                        );
                        self.on_connection_lost(crate::notices::SESSION_KICKED, detail, false)
                            .await;
                    }
                }
            }
            SessionSignal::ServerInfoUpdated { epoch, icon_id } => {
                if epoch == self.connection_epoch
                    && let Some(server_id) = self.active_server_id.clone()
                {
                    self.sync_server_icon(server_id, icon_id);
                }
            }
            SessionSignal::ServerIconFetched {
                epoch,
                server_id,
                icon_id,
                result,
            } => {
                self.handle_server_icon_fetched(epoch, server_id, icon_id, result);
            }
            SessionSignal::ChannelIconDiskLoaded {
                epoch,
                server_id,
                icon_id,
                bytes,
            } => {
                self.handle_channel_icon_disk_loaded(epoch, server_id, icon_id, bytes);
            }
            SessionSignal::ChannelIconFetched {
                epoch,
                server_id,
                icon_id,
                attempt,
                result,
            } => {
                self.handle_channel_icon_fetched(epoch, server_id, icon_id, attempt, result);
            }
            SessionSignal::StartupAudioDevicesLoaded {
                keyed_inputs,
                outputs,
            } => {
                self.reconcile_startup_audio_devices(keyed_inputs, outputs);
            }
            SessionSignal::AudioDevicesListed { result, reply } => {
                self.handle_audio_devices_listed(result, reply);
            }
            SessionSignal::InputDeviceKeysRefreshed {
                generation,
                keyed_inputs,
                clear_default_on_error,
                emit_voice_state,
            } => {
                self.handle_input_device_keys_refreshed(
                    generation,
                    keyed_inputs,
                    clear_default_on_error,
                    emit_voice_state,
                );
            }
            SessionSignal::SoundCueDecoded {
                kind,
                source_generation,
                samples,
                gain,
                bypass_deafen,
            } => {
                self.handle_sound_cue_decoded(
                    kind,
                    source_generation,
                    samples,
                    gain,
                    bypass_deafen,
                );
            }
            SessionSignal::CustomSoundCueImported {
                cue_id,
                result,
                reply,
            } => {
                self.handle_custom_sound_cue_imported(cue_id, result, reply);
            }
            SessionSignal::RetryChannelIcon {
                epoch,
                server_id,
                icon_id,
                attempt,
            } => {
                self.handle_retry_channel_icon(epoch, server_id, icon_id, attempt);
            }
            SessionSignal::AvatarDiskLoaded(load) => {
                self.handle_avatar_disk_loaded(load);
            }
            SessionSignal::AvatarFetched(outcome) => {
                self.handle_avatar_fetched(outcome);
            }
            SessionSignal::RetryAvatarFetch(retry) => {
                self.handle_retry_avatar_fetch(retry);
            }
            SessionSignal::CompleteS3Upload {
                epoch,
                id,
                info,
                password,
                etag,
                abort,
            } => {
                self.handle_complete_s3_upload(epoch, id, info, password, etag, abort)
                    .await;
            }
            SessionSignal::TransferFinishedCleanup { id } => {
                self.media.clear_tcp_transfer_id(id);
            }
            SessionSignal::ChannelImageDiskLoaded {
                epoch,
                server_id,
                channel_id,
                remote_path,
                bytes,
            } => {
                self.handle_channel_image_disk_loaded(
                    epoch,
                    server_id,
                    channel_id,
                    remote_path,
                    bytes,
                )
                .await;
            }
            SessionSignal::ChannelImageDownloaded {
                epoch,
                server_id,
                channel_id,
                remote_path,
                result,
            } => {
                self.handle_channel_image_downloaded(
                    epoch,
                    server_id,
                    channel_id,
                    remote_path,
                    result,
                )
                .await;
            }
            SessionSignal::OpenProtocolTimer { epoch, token } => {
                if epoch != self.connection_epoch {
                    return;
                }
                self.handle_open_protocol_timer(token);
            }
            SessionSignal::OpenProtocolSendResult {
                epoch,
                plugin,
                target_id,
                receipt,
                outcome,
                error,
            } => {
                if epoch != self.connection_epoch {
                    return;
                }
                self.handle_open_protocol_send_result(plugin, target_id, receipt, outcome, error);
            }
            SessionSignal::ReportVoiceFlags { epoch, seq } => {
                if epoch != self.connection_epoch {
                    return;
                }
                self.report_voice_flags_step(VoiceReportMode::Timer { seq })
                    .await;
            }
            #[cfg(test)]
            SessionSignal::AccessChanged { epoch } => {
                if epoch == self.connection_epoch {
                    self.directory.reset_permissions();
                    self.emit_ui_access_changed();
                }
            }
            SessionSignal::OwnPermissionUpdated { epoch, params } => {
                if epoch == self.connection_epoch
                    && self.directory.apply_own_permission_notification(&params)
                {
                    self.directory.reset_permissions();
                    self.emit_ui_access_changed();
                }
            }
            SessionSignal::WakeupDirectorySync { epoch } => {
                if epoch == self.connection_epoch {
                    if self.power.is_sleeping() {
                        self.power.mark_directory_poll_skipped();
                    } else {
                        self.media.interrupt_active_image();
                        self.poll_snapshot().await;
                    }
                }
            }
            SessionSignal::AudioControl(event) => {
                if self.handle_audio(event) {
                    self.request_state_update().await;
                }
            }
        }
    }
}
