//! 频道/成员列表拉取、订阅维护、快照刷新与实时频道变更事件。

use super::super::snapshot::*;
use super::super::*;
use super::*;

impl Actor {
    pub(in crate::actor) async fn list_channels(
        &mut self,
    ) -> Result<Vec<ChannelView>, SessionError> {
        let client = self.connected()?;
        let channels = self.read_channel_directory(&client, false, false).await?;
        Ok(order_channel_views(channels))
    }

    pub(in crate::actor) async fn list_clients(&mut self) -> Result<Vec<ClientView>, SessionError> {
        let client = self.connected()?;
        let (mut rows, _) = self.read_clients(&client).await?;
        self.enrich_clients(&mut rows);
        rows.retain(|row| self.is_client_visible(row));
        sort_clients(&mut rows);
        Ok(rows)
    }

    /// 成员列表：全服订阅且视图就绪时直接零 IO 读 `ViewStore`；按需订阅降级时按权限调用
    /// `list_clients` 并与 `ViewStore` 合并，再保证自己这一行可信。
    /// 返回 `(成员列表, 是否仅来自内存目录视图)`。
    pub(in crate::actor) async fn read_clients(
        &mut self,
        client: &Arc<Client>,
    ) -> Result<(Vec<ClientView>, bool), SessionError> {
        let view = client.view();
        let view_live = view.status() == tsclient_rs::ViewStatus::Live;
        let view_clients = view.clients();
        if !view_clients.is_empty() {
            self.sync_avatar_hashes_from_clients(&view_clients);
        }
        if self.directory.subscribed_all_channels() && view_live {
            let mut rows: Vec<ClientView> =
                view_clients.into_iter().map(ClientView::from).collect();
            self.directory.overlay_view_store_overrides(&mut rows);
            self.ensure_self_row(client, &mut rows).await;
            return Ok((rows, true));
        }
        if self.directory.client_list_allowed() == Some(false) {
            if !view_live && view_clients.is_empty() {
                return Err(SessionError::Protocol(
                    "member directory is not ready".into(),
                ));
            }
            let mut rows: Vec<ClientView> =
                view_clients.into_iter().map(ClientView::from).collect();
            self.directory.overlay_view_store_overrides(&mut rows);
            self.ensure_self_row(client, &mut rows).await;
            return Ok((rows, true));
        }

        let listed = tsclient_rs::list_clients(
            &**client,
            tsclient_rs::ClientListOptions {
                uid: true,
                away: true,
                voice: true,
                groups: true,
                icon: true,
                badges: true,
                country: true,
                info: true,
                ..Default::default()
            },
            None,
        )
        .await;
        let (mut rows, from_directory_only) = match listed {
            Ok(listed) => {
                self.directory.set_client_list_allowed(true);
                // clientlist 不请求头像标志（通常为 None）；仅在显式带回非空 hash 时补充记录，绝不用 None 覆盖视图状态。
                for info in &listed {
                    if let Some(ref hash) = info.avatar_hash
                        && !hash.is_empty()
                        && let Some(uid) = info.uid.as_deref()
                        && !uid.is_empty()
                    {
                        self.record_avatar_hash(uid, Some(hash.clone()), false);
                    }
                }
                // Fresh authoritative clientlist supersedes incremental overrides only for fields
                // actually supplied by `listed`; merge first so `moved_channel_group_cleared`
                // still suppresses stale ViewStore channel groups when `listed` omitted `cgid`.
                let cleared_sg_ids: Vec<i32> = listed
                    .iter()
                    .filter(|info| info.server_groups.is_some())
                    .map(|info| info.id)
                    .collect();
                let cleared_cg_ids: Vec<i32> = listed
                    .iter()
                    .filter(|info| info.channel_group_id.is_some_and(|id| id != 0))
                    .map(|info| info.id)
                    .collect();
                let mut rows = merged_clients(listed, view_clients);
                self.directory.clear_server_group_overrides(cleared_sg_ids);
                self.directory.clear_moved_channel_groups(cleared_cg_ids);
                self.directory.overlay_view_store_overrides(&mut rows);
                (rows, false)
            }
            Err(err) => {
                if is_permission_denied(&err) {
                    self.directory.set_client_list_allowed(false);
                    tracing::warn!(
                        target: "session",
                        code = "2568",
                        view_live,
                        "server refused clientlist; member directory degrades to the restricted view"
                    );
                    if !view_live && view_clients.is_empty() {
                        return Err(protocol_error(err));
                    }
                    let mut rows: Vec<ClientView> =
                        view_clients.into_iter().map(ClientView::from).collect();
                    self.directory.overlay_view_store_overrides(&mut rows);
                    (rows, true)
                } else {
                    // 视图还没同步完且无成员时回退到原错误。
                    if view_clients.is_empty() {
                        return Err(protocol_error(err));
                    }
                    let mut rows: Vec<ClientView> =
                        view_clients.into_iter().map(ClientView::from).collect();
                    self.directory.overlay_view_store_overrides(&mut rows);
                    (rows, true)
                }
            }
        };
        self.ensure_self_row(client, &mut rows).await;
        Ok((rows, from_directory_only))
    }

    /// 自身行修补：优先从 `ViewStore::self_client()` 或已知频道无网补齐；首次未知再用 `whoami` 学习。
    async fn ensure_self_row(&mut self, client: &Arc<Client>, rows: &mut Vec<ClientView>) {
        let Some(self_id) = self.self_client_id else {
            return;
        };
        let known = rows.iter().find(|row| row.id == self_id);
        if known.is_some_and(|row| row.channel_id != 0) {
            self.patch_self_row(rows);
            return;
        }
        if let Some(me) = client.view().self_client() {
            if let Some(uid) = me.uid.as_deref()
                && !uid.is_empty()
                && let Some(ref hash) = me.avatar_hash
                && !hash.is_empty()
            {
                self.record_avatar_hash(uid, Some(hash.clone()), false);
            }
            if me.channel_id != 0 {
                let view = ClientView::from(me);
                match rows.iter_mut().find(|row| row.id == self_id) {
                    Some(row) => *row = view,
                    None => rows.push(view),
                }
                self.patch_self_row(rows);
                return;
            }
        }
        if self.self_channel_id != 0 {
            self.patch_self_row(rows);
            return;
        }
        if let Ok(me) = tsclient_rs::who_am_i(&**client, None).await
            && me.channel_id != 0
        {
            let uid = if !me.uid.is_empty() {
                me.uid
            } else {
                client.uid()
            };
            let view = ClientView {
                id: self_id,
                nickname: me.nickname,
                uid,
                channel_id: me.channel_id,
                client_type: ClientType::FlSpeak,
                app_name: Some("FlSpeak".into()),
                app_version: Some(env!("CARGO_PKG_VERSION").into()),
                capabilities: self.open_protocol.effective_identity().capabilities,
                ..ClientView::default()
            };
            match rows.iter_mut().find(|row| row.id == self_id) {
                Some(row) => *row = view,
                None => rows.push(view),
            }
            self.patch_self_row(rows);
            return;
        }
        // 部分服务器禁 whoami 或返回 channel_id=0 时，回退 clientinfo。
        let info = match tsclient_rs::get_client_properties(&**client, self_id, None).await {
            Ok(info) => info,
            Err(err) => {
                self.emit(SessionEvent::Log {
                    level: "debug".into(),
                    message: format!("failed to complete the self row: {err}"),
                });
                return;
            }
        };
        // whoami 的键是 client_*（client_channel_id 即 cid）；clientinfo 用 cid。
        let channel_id = info
            .get("client_channel_id")
            .or_else(|| info.get("cid"))
            .and_then(|value| value.parse::<u64>().ok())
            .filter(|value| *value != 0);
        let Some(channel_id) = channel_id else {
            return;
        };
        let uid = info
            .get("client_unique_identifier")
            .cloned()
            .unwrap_or_default();
        if !uid.is_empty()
            && let Some(raw_hash) = info.get("client_flag_avatar")
        {
            let hash = (!raw_hash.is_empty()).then(|| raw_hash.clone());
            self.record_avatar_hash(&uid, hash, false);
        }
        let view = ClientView {
            id: self_id,
            nickname: info
                .get("client_nickname")
                .map(|value| unescape_text(value))
                .unwrap_or_default(),
            uid,
            channel_id,
            talk_power: info
                .get("client_talk_power")
                .and_then(|value| value.parse::<i32>().ok())
                .unwrap_or(0),
            input_muted: info
                .get("client_input_muted")
                .or_else(|| info.get("client_flag_input_muted"))
                .map(|value| value == "1"),
            output_muted: info
                .get("client_output_muted")
                .or_else(|| info.get("client_flag_output_muted"))
                .map(|value| value == "1"),
            output_only_muted: info
                .get("client_outputonly_muted")
                .map(|value| value == "1"),
            has_input_hardware: info.get("client_input_hardware").map(|value| value == "1"),
            has_output_hardware: info.get("client_output_hardware").map(|value| value == "1"),
            away: info.get("client_away").map(|value| value == "1"),
            away_message: info
                .get("client_away_message")
                .filter(|value| !value.is_empty())
                .map(|value| unescape_text(value)),
            is_priority_speaker: info
                .get("client_is_priority_speaker")
                .map(|value| value == "1"),
            is_recording: info.get("client_is_recording").map(|value| value == "1"),
            icon_id: info
                .get("client_icon_id")
                .and_then(|value| value.parse::<i64>().ok())
                .map(|value| value as u32)
                .filter(|&id| id != 0),
            channel_group_id: info
                .get("client_channel_group_id")
                .and_then(|value| value.parse::<u64>().ok())
                .filter(|&id| id != 0),
            channel_group_inherited_channel_id: info
                .get("client_channel_group_inherited_channel_id")
                .and_then(|value| value.parse::<u64>().ok())
                .filter(|&cid| cid != 0),
            server_groups: info
                .get("client_servergroups")
                .map(|raw| {
                    raw.split(',')
                        .filter_map(|token| token.parse::<u64>().ok())
                        .collect()
                })
                .unwrap_or_default(),
            country: info.get("client_country").cloned(),
            is_streaming: info
                .get("client_is_streaming")
                .is_some_and(|value| value == "1"),
            is_server_query: false,
            client_type: ClientType::FlSpeak,
            app_name: Some("FlSpeak".into()),
            app_version: Some(env!("CARGO_PKG_VERSION").into()),
            capabilities: self.open_protocol.effective_identity().capabilities,
            bot_commands: Vec::new(),
            bot_commands_loaded: false,
            bot_command_prefix: None,
            web_panel: None,
        };
        match rows.iter_mut().find(|row| row.id == self_id) {
            Some(row) => *row = view,
            None => rows.push(view),
        }
        self.patch_self_row(rows);
    }

    /// 已知自己频道时的无网修补：目录推送对 TS6 服务器永远给 0 频道的自己，
    /// 用会话状态里确认过的频道与本地语音状态按 dirty 掩码合并补齐，缺行则合成。
    fn patch_self_row(&mut self, rows: &mut Vec<ClientView>) {
        let Some(self_id) = self.self_client_id else {
            return;
        };
        let local = self.local_voice_flags();
        match rows.iter_mut().find(|row| row.id == self_id) {
            Some(row) => {
                if row.channel_id == 0 {
                    row.channel_id = self.self_channel_id;
                }
                let resolved = self.voice_report.resolve_self_flags(
                    &local,
                    row.input_muted,
                    row.output_muted,
                    row.away,
                    row.away_message.as_deref(),
                );
                row.input_muted = Some(resolved.input_muted);
                row.output_muted = Some(resolved.output_muted);
                row.has_input_hardware = Some(local.input_hardware);
                row.has_output_hardware = Some(local.output_hardware);
                row.away = Some(resolved.away);
                row.away_message = resolved.row_away_message();
            }
            None => rows.push(ClientView {
                id: self_id,
                nickname: self
                    .reconnect
                    .last_nickname()
                    .map(str::to_string)
                    .unwrap_or_default(),
                uid: self.self_uid.clone().unwrap_or_default(),
                channel_id: self.self_channel_id,
                input_muted: Some(local.input_muted),
                output_muted: Some(local.output_muted),
                has_input_hardware: Some(local.input_hardware),
                has_output_hardware: Some(local.output_hardware),
                away: Some(local.away),
                away_message: local.row_away_message(),
                client_type: ClientType::FlSpeak,
                app_name: Some("FlSpeak".into()),
                app_version: Some(env!("CARGO_PKG_VERSION").into()),
                capabilities: self.open_protocol.effective_identity().capabilities,
                ..ClientView::default()
            }),
        }
    }

    pub(in crate::actor) async fn refresh_snapshot(
        &mut self,
        force: bool,
    ) -> Result<(), SessionError> {
        self.refresh_snapshot_inner(force, false).await
    }

    pub(in crate::actor) async fn refresh_snapshot_inner(
        &mut self,
        force: bool,
        bypass_live_view: bool,
    ) -> Result<(), SessionError> {
        let Some(client) = self.client.clone() else {
            return Ok(());
        };
        let epoch = self.connection_epoch;
        let mut failures = Vec::new();

        let raw_channels = match self
            .read_channel_directory(&client, true, bypass_live_view)
            .await
        {
            Ok(channels) => Some(channels),
            Err(err) => {
                failures.push(format!("channel directory: {err}"));
                None
            }
        };

        let incoming_clients = match self.read_clients(&client).await {
            Ok((clients, from_directory_only)) => Some((clients, from_directory_only)),
            Err(err) => {
                failures.push(format!("member list: {err}"));
                None
            }
        };

        if self.connection_epoch != epoch {
            return Ok(());
        }
        if failures.len() == 2 {
            return Err(SessionError::Protocol(failures.join("; ")));
        }
        for failure in failures {
            self.emit(SessionEvent::Log {
                level: "warn".into(),
                message: format!("failed to refresh part of the directory: {failure}"),
            });
        }

        // 先保留原始频道的编码信息，待合并成员快照确认目标频道后再按目标频道读取，
        // 避免建连初 self_channel_id=0 或刚切频道时误用旧频道编码。
        let raw_channel_codecs: Vec<(u64, Option<i32>, Option<i32>)> = raw_channels
            .as_ref()
            .map(|list| {
                list.iter()
                    .map(|ch| (ch.id, Some(ch.codec), Some(ch.codec_quality)))
                    .collect()
            })
            .unwrap_or_default();
        let incoming_channels = raw_channels.map(order_channel_views);
        let (channels, clients) = self.prepare_merged_snapshot(incoming_channels, incoming_clients);

        let me_channel_id = self.self_client_id.and_then(|self_id| {
            clients
                .iter()
                .find(|client| client.id == self_id)
                .map(|me| me.channel_id)
        });
        if let Some(me_channel_id) = me_channel_id {
            // cid=0 的行说明这路数据没带频道，不能拿它重置自己的真实频道。
            let target_channel_id = if me_channel_id != 0 {
                me_channel_id
            } else {
                self.self_channel_id
            };
            if target_channel_id != 0 {
                let (mut self_codec, mut self_codec_quality) = client
                    .view()
                    .channel(target_channel_id)
                    .map(|c| (Some(c.codec), Some(c.codec_quality)))
                    .unwrap_or((None, None));
                if (self_codec.is_none() || self_codec_quality.is_none())
                    && let Some(&(_, codec, codec_quality)) = raw_channel_codecs
                        .iter()
                        .find(|&&(id, _, _)| id == target_channel_id)
                {
                    self_codec = self_codec.or(codec);
                    self_codec_quality = self_codec_quality.or(codec_quality);
                }
                if self_codec.is_none() {
                    match self.lookup_channel_info(&client, target_channel_id).await {
                        Ok(found) => {
                            if self.connection_epoch != epoch {
                                return Ok(());
                            }
                            self_codec = found.codec;
                            self_codec_quality = self_codec_quality.or(found.codec_quality);
                        }
                        Err(err) => {
                            if self.connection_epoch != epoch {
                                return Ok(());
                            }
                            self.emit(SessionEvent::Log {
                                level: "warn".into(),
                                message: format!("failed to read the current channel codec: {err}"),
                            });
                        }
                    }
                }
                if target_channel_id != self.self_channel_id {
                    self.apply_self_channel(target_channel_id, self_codec, self_codec_quality);
                    if self.open_protocol.self_channel_id() == 0 {
                        self.open_protocol_self_moved(target_channel_id);
                    }
                } else {
                    self.apply_channel_codec(self_codec, self_codec_quality);
                }
            }
        }

        self.last_directory_sync = Some(Instant::now());
        self.commit_snapshot(channels, clients, force);
        Ok(())
    }

    pub(in crate::actor) async fn subscribe_all_channels(&mut self) {
        let Ok(client) = self.connected() else {
            return;
        };
        match tsclient_rs::subscribe_all_channels(&*client, None).await {
            Ok(()) => {
                self.directory.set_subscribed_all_channels(true);
            }
            Err(err) => {
                self.directory.set_subscribed_all_channels(false);
                let reason = if is_permission_denied(&err) {
                    "insufficient permissions"
                } else if is_subscribe_limit_exceeded(&err) {
                    "max channel subscription limit exceeded"
                } else {
                    "server rejected request"
                };
                self.emit(SessionEvent::Log {
                    level: "warn".into(),
                    message: format!(
                        "failed to subscribe to all channels ({reason}); falling back to on-demand channel subscriptions: {err}"
                    ),
                });
            }
        }
    }

    /// 按需订阅降级模式下订阅指定频道：命中黑名单或已订阅时跳过；超限时按 LRU 淘汰最早的非当前频道后重试。
    pub(in crate::actor) async fn ensure_channel_subscribed(&mut self, channel_id: u64) {
        if channel_id == 0
            || self.directory.subscribed_all_channels()
            || self.directory.is_subscribe_denied(channel_id)
        {
            return;
        }
        if self.directory.touch_subscribed_channel(channel_id) {
            return;
        }
        let Ok(client) = self.connected() else {
            return;
        };
        let epoch = self.connection_epoch;
        loop {
            match self.call_subscribe_channel(&client, channel_id).await {
                Ok(()) => {
                    if self.connection_epoch == epoch {
                        self.directory.record_subscribed_channel(channel_id);
                    }
                    return;
                }
                Err(err) if is_permission_denied(&err) => {
                    if self.connection_epoch == epoch {
                        self.directory.mark_subscribe_denied(channel_id);
                    }
                    self.emit(SessionEvent::Log {
                        level: "debug".into(),
                        message: format!(
                            "channel {channel_id} subscription denied (2568); blacklisted for current permission scope"
                        ),
                    });
                    return;
                }
                Err(err) if is_subscribe_limit_exceeded(&err) => {
                    if self.connection_epoch != epoch {
                        return;
                    }
                    let protected = [self.self_channel_id, channel_id];
                    let Some(evicted) = self.directory.pop_evictable_channel(&protected) else {
                        self.emit(SessionEvent::Log {
                            level: "warn".into(),
                            message: format!(
                                "channel subscription limit reached for channel {channel_id} with no evictable channel: {err}"
                            ),
                        });
                        return;
                    };
                    if let Err(unsub_err) = self.call_unsubscribe_channel(&client, evicted).await {
                        self.emit(SessionEvent::Log {
                            level: "debug".into(),
                            message: format!(
                                "failed to unsubscribe evicted channel {evicted}: {unsub_err}"
                            ),
                        });
                    }
                    if self.connection_epoch != epoch {
                        return;
                    }
                }
                Err(err) => {
                    tracing::warn!(
                        target: "session",
                        channel_id,
                        code = tsclient_error_code(&err),
                        error = %err,
                        "failed to subscribe to channel"
                    );
                    return;
                }
            }
        }
    }

    async fn call_subscribe_channel(
        &mut self,
        client: &Client,
        channel_id: u64,
    ) -> Result<(), tsclient_rs::Error> {
        #[cfg(test)]
        if let Some(hook) = self.directory.test_subscribe_hook.as_mut() {
            return hook(SubscribeTestOp::Subscribe, channel_id);
        }
        tsclient_rs::subscribe_channel(client, channel_id, None).await
    }

    async fn call_unsubscribe_channel(
        &mut self,
        client: &Client,
        channel_id: u64,
    ) -> Result<(), tsclient_rs::Error> {
        #[cfg(test)]
        if let Some(hook) = self.directory.test_subscribe_hook.as_mut() {
            return hook(SubscribeTestOp::Unsubscribe, channel_id);
        }
        tsclient_rs::unsubscribe_channel(client, channel_id, None).await
    }

    async fn probe_whoami_rtt(&mut self, client: &Client) {
        if self.network_monitor.is_none() {
            return;
        }
        let started = Instant::now();
        let probe = tsclient_rs::who_am_i(client, None).await;
        let reached = matches!(&probe, Ok(_) | Err(tsclient_rs::Error::ServerError { .. }));
        self.record_network_probe(started, reached);
    }

    pub(super) async fn read_channel_directory(
        &mut self,
        client: &Client,
        probe_whoami_on_skip: bool,
        bypass_live_view: bool,
    ) -> Result<Vec<ChannelInfo>, SessionError> {
        let view = client.view();
        if !bypass_live_view && view.status() == tsclient_rs::ViewStatus::Live {
            let view_channels = view.channels();
            if !view_channels.is_empty() {
                if probe_whoami_on_skip {
                    self.probe_whoami_rtt(client).await;
                }
                return Ok(view_channels);
            }
        }

        if self.directory.channel_list_allowed() == Some(false) {
            if probe_whoami_on_skip {
                self.probe_whoami_rtt(client).await;
            }
            let view_channels = view.channels();
            if view_channels.is_empty() {
                return Err(SessionError::Protocol(
                    "channel directory is not ready".into(),
                ));
            }
            return Ok(view_channels);
        }

        // 复用已有目录请求采样，避免额外探测占用语音发送所在的 actor。
        let started = Instant::now();
        let result = tsclient_rs::list_channels(client, None).await;
        // 权限拒绝也是服务器的有效回复，不能当作网络丢失。
        let reached = matches!(&result, Ok(_) | Err(tsclient_rs::Error::ServerError { .. }));
        self.record_network_probe(started, reached);

        match result {
            Ok(channels) => {
                self.directory.set_channel_list_allowed(true);
                Ok(channels)
            }
            Err(err) => {
                if is_permission_denied(&err) {
                    self.directory.set_channel_list_allowed(false);
                    tracing::warn!(
                        target: "session",
                        code = "2568",
                        "server refused channellist; channel directory degrades to the restricted view"
                    );
                }
                let view_channels = view.channels();
                if view_channels.is_empty() {
                    return Err(protocol_error(err));
                }
                Ok(view_channels)
            }
        }
    }

    pub(in crate::actor) async fn poll_snapshot(&mut self) {
        if !matches!(self.state, SessionState::Connected { .. }) {
            return;
        }
        if let Err(err) = self.refresh_snapshot(false).await {
            self.emit(SessionEvent::Log {
                level: "warn".into(),
                message: format!("failed to refresh channels or members: {err}"),
            });
        }
    }

    pub(in crate::actor) async fn poll_fallback_snapshot(&mut self) {
        if !matches!(self.state, SessionState::Connected { .. }) {
            return;
        }
        if let Err(err) = self.refresh_snapshot_inner(false, true).await {
            self.emit(SessionEvent::Log {
                level: "warn".into(),
                message: format!("failed to reconcile channels or members: {err}"),
            });
        }
    }

    fn live_view_channels(&self) -> Option<Vec<ChannelView>> {
        let view = self.client.as_ref()?.view();
        if view.status() != tsclient_rs::ViewStatus::Live {
            return None;
        }
        let raw = view.channels();
        if raw.is_empty() {
            return None;
        }
        let (prev_channels, _) = self.directory.snapshot_slices();
        let incoming: Vec<ChannelView> = raw.into_iter().map(channel_view).collect();
        Some(merge_channels(incoming, prev_channels))
    }

    pub(in crate::actor) fn handle_channel_created(
        &mut self,
        event: tsclient_rs::ChannelCreatedEvent,
    ) {
        if self.directory.snapshot_clone().is_none() {
            return;
        }
        let next_channels = if let Some(channels) = self.live_view_channels() {
            channels
        } else {
            let mut channels = self.directory.snapshot_slices().0.to_vec();
            let row = if let Some(info) = self
                .client
                .as_ref()
                .and_then(|c| c.view().channel(event.channel_id))
            {
                channel_view(info)
            } else {
                let base = ChannelInfo {
                    id: event.channel_id,
                    parent_id: event.parent_id,
                    max_clients: -1,
                    max_family_clients: -1,
                    ..ChannelInfo::default()
                };
                let info = tsclient_rs::apply_channel_changes(&base, &event.changes);
                channel_view(info)
            };
            upsert_channel_relinked(&mut channels, row);
            order_channels(channels)
        };
        if let Some(emitted) = self.directory.commit_channels_only(next_channels) {
            self.emit_ui_channels(emitted, false);
        }
    }

    pub(in crate::actor) fn handle_channel_edited(
        &mut self,
        event: tsclient_rs::ChannelEditedEvent,
    ) {
        let current = self
            .client
            .as_ref()
            .and_then(|c| c.view().channel(event.channel_id));
        if event.channel_id == self.self_channel_id {
            let codec_changed = event.changes.codec;
            let quality_changed = event.changes.codec_quality;
            let current_codec = current.as_ref().map(|c| c.codec);
            let current_quality = current.as_ref().map(|c| c.codec_quality);
            if codec_changed.is_some()
                || quality_changed.is_some()
                || current_codec.is_some()
                || current_quality.is_some()
            {
                let next_codec = codec_changed
                    .or(current_codec)
                    .unwrap_or(self.current_codec);
                let next_quality = quality_changed
                    .or(current_quality)
                    .or(self.current_codec_quality);
                self.apply_channel_codec(Some(next_codec), next_quality);
            }
        }
        if self.directory.snapshot_clone().is_none() {
            return;
        }
        let force_self_rename = event.channel_id == self.self_channel_id
            && event.changes.name.is_some()
            && self.power.is_deep_sleep();
        let next_channels = if let Some(channels) = self.live_view_channels() {
            channels
        } else {
            let mut channels = self.directory.snapshot_slices().0.to_vec();
            match current {
                Some(current) => {
                    let mut row = channel_view(current);
                    if let Some(existing) = channels.iter_mut().find(|ch| ch.id == event.channel_id)
                    {
                        if event.changes.has_password.is_none() {
                            row.password_protected =
                                row.password_protected.or(existing.password_protected);
                        }
                        if event.changes.description.is_unchanged()
                            && event.changes.topic.is_none()
                            && row.description.is_empty()
                            && !existing.description.is_empty()
                        {
                            row.description = existing.description.clone();
                        }
                        *existing = row;
                    } else {
                        channels.push(row);
                    }
                }
                None => {
                    if let Some(existing) = channels.iter_mut().find(|ch| ch.id == event.channel_id)
                    {
                        apply_channel_changes_to_view(existing, &event.changes);
                    } else {
                        return;
                    }
                }
            }
            order_channels(channels)
        };
        if let Some(emitted) = self.directory.commit_channels_only(next_channels) {
            self.emit_ui_channels(emitted, force_self_rename);
        }
    }

    pub(in crate::actor) fn handle_channel_moved(&mut self, event: tsclient_rs::ChannelMovedEvent) {
        if self.directory.snapshot_clone().is_none() {
            return;
        }
        let next_channels = if let Some(channels) = self.live_view_channels() {
            channels
        } else {
            let mut channels = self.directory.snapshot_slices().0.to_vec();
            if !move_channel_relinked(
                &mut channels,
                event.channel_id,
                event.parent_id,
                event.order,
            ) {
                return;
            }
            order_channels(channels)
        };
        if let Some(emitted) = self.directory.commit_channels_only(next_channels) {
            self.emit_ui_channels(emitted, false);
        }
    }

    pub(in crate::actor) fn handle_channel_deleted(
        &mut self,
        event: tsclient_rs::ChannelDeletedEvent,
    ) {
        let live_channels = self.live_view_channels();
        let (removed_ids, emitted) = self
            .directory
            .remove_channel_subtree(event.channel_id, live_channels);
        self.emit_ui_channel_descriptions_invalidated(removed_ids);
        if let Some(channels) = emitted {
            self.emit_ui_channels(channels, false);
        }
    }

    pub(in crate::actor) fn handle_channel_description_changed(&mut self, channel_id: u64) {
        self.emit_ui_channel_descriptions_invalidated(vec![channel_id]);
    }

    pub(in crate::actor) async fn handle_channel_password_changed(&mut self, channel_id: u64) {
        self.media.clear_channel_password(channel_id);
        let Some(client) = self.client.clone() else {
            return;
        };
        let epoch = self.connection_epoch;
        let found = match self.lookup_channel_info(&client, channel_id).await {
            Ok(found) => found,
            Err(err) => {
                tracing::debug!(
                    target: "session",
                    channel_id,
                    error = %err,
                    "failed to query channelinfo after password change"
                );
                return;
            }
        };
        if self.connection_epoch != epoch || self.directory.snapshot_clone().is_none() {
            return;
        }
        let Some(updated) = found.channel else {
            return;
        };
        let mut channels = self.directory.snapshot_slices().0.to_vec();
        if let Some(existing) = channels.iter_mut().find(|ch| ch.id == channel_id) {
            existing.password_protected = updated.password_protected;
        } else {
            return;
        }
        if let Some(emitted) = self.directory.commit_channels_only(channels) {
            self.emit_ui_channels(emitted, false);
        }
    }

    pub(in crate::actor) async fn on_self_moved(&mut self, channel_id: u64) -> bool {
        if self.self_channel_id == channel_id {
            return self.ensure_self_channel_known_to_ui(channel_id, None).await;
        }
        let epoch = self.connection_epoch;
        self.directory.set_self_channel_group(None);
        self.directory.reset_on_channel_change();
        self.power.reset_on_channel_change();
        let (mut codec, mut codec_quality) = self
            .client
            .as_ref()
            .and_then(|client| client.view().channel(channel_id))
            .map(|channel| (Some(channel.codec), Some(channel.codec_quality)))
            .unwrap_or((None, None));
        let mut fetched_channel = None;
        if codec.is_none()
            && channel_id != 0
            && let Some(client) = self.client.clone()
        {
            match self.lookup_channel_info(&client, channel_id).await {
                Ok(found) => {
                    if self.connection_epoch != epoch {
                        return false;
                    }
                    codec = found.codec;
                    codec_quality = codec_quality.or(found.codec_quality);
                    fetched_channel = found.channel;
                }
                Err(err) => self.emit(SessionEvent::Log {
                    level: "warn".into(),
                    message: format!("failed to read codec for channel {channel_id}: {err}"),
                }),
            }
        }
        self.apply_self_channel(channel_id, codec, codec_quality);
        self.rebuild_channel_peers_silently(channel_id);
        if !self.directory.subscribed_all_channels() && channel_id != 0 {
            self.ensure_channel_subscribed(channel_id).await;
            if self.connection_epoch != epoch {
                return false;
            }
        }
        let snapshot_emitted = self
            .ensure_self_channel_known_to_ui(channel_id, fetched_channel)
            .await;
        if self.connection_epoch != epoch {
            return false;
        }
        if channel_id != 0 {
            self.open_protocol_self_moved(channel_id);
        }
        snapshot_emitted
    }

    pub(in crate::actor) fn handle_view_snapshot(
        &mut self,
        channels: Vec<ChannelInfo>,
        clients: Vec<ClientInfo>,
    ) {
        self.sync_avatar_hashes_from_clients(&clients);
        let mut snapshot_self_channel = None;
        let mut self_access_changed = false;
        if let Some(self_id) = self.self_client_id
            && let Some(me) = clients.iter().find(|c| c.id == self_id)
        {
            let me_uid = me.uid.as_deref().unwrap_or("");
            if self
                .directory
                .server_group_override(self_id, me_uid)
                .is_none()
                && let Some(ref server_groups) = me.server_groups
            {
                self_access_changed |= self.directory.sync_self_server_groups(server_groups);
            }
            let effective_channel = if me.channel_id != 0 {
                me.channel_id
            } else {
                self.self_channel_id
            };
            if !self
                .directory
                .is_channel_group_cleared(self_id, effective_channel)
                && let Some(cgid) = me.channel_group_id
            {
                self_access_changed |= self.directory.sync_self_channel_group(Some(cgid));
            }
            if me.channel_id != 0 {
                snapshot_self_channel = Some(me.channel_id);
            }
        }
        let audio_for = |cid: u64| {
            channels
                .iter()
                .find(|channel| channel.id == cid)
                .map(|channel| (Some(channel.codec), Some(channel.codec_quality)))
                .unwrap_or((None, None))
        };
        let (pending_self_codec, pending_self_quality) = if self.self_channel_id == 0 {
            snapshot_self_channel
                .map(&audio_for)
                .unwrap_or((None, None))
        } else {
            audio_for(self.self_channel_id)
        };
        let incoming_channels: Vec<ChannelView> = channels.into_iter().map(channel_view).collect();
        let mut incoming_clients: Vec<ClientView> =
            clients.into_iter().map(ClientView::from).collect();
        self.directory
            .overlay_view_store_overrides(&mut incoming_clients);
        let (channels, clients) =
            self.prepare_merged_snapshot(Some(incoming_channels), Some((incoming_clients, true)));
        if self.self_channel_id == 0
            && let Some(channel_id) = snapshot_self_channel
        {
            self.apply_self_channel(channel_id, pending_self_codec, pending_self_quality);
        } else if self.self_channel_id != 0
            && let Some(codec) = pending_self_codec
            && (codec != self.current_codec || pending_self_quality != self.current_codec_quality)
        {
            self.apply_channel_codec(Some(codec), pending_self_quality);
        }
        if self.directory.take_first_live_view() {
            tracing::info!(
                target: "session",
                channels = channels.len(),
                clients = clients.len(),
                "directory view is live"
            );
        }
        self.commit_snapshot(channels, clients, false);
        if self_access_changed {
            self.emit_ui_access_changed();
        }
    }

    fn prepare_merged_snapshot(
        &mut self,
        incoming_channels: Option<Vec<ChannelView>>,
        incoming_clients: Option<(Vec<ClientView>, bool)>,
    ) -> (Vec<ChannelView>, Vec<ClientView>) {
        let (prev_channels, prev_clients) = self.directory.snapshot_slices();
        let prev_clients: Vec<ClientView> =
            prev_clients.iter().map(|c| c.as_ref().clone()).collect();
        let channels = match incoming_channels {
            Some(raw_channels) => merge_channels(raw_channels, prev_channels),
            None => prev_channels.to_vec(),
        };
        let mut clients = match incoming_clients {
            Some((raw_clients, from_directory_only)) => {
                let prune_departed = self.directory.should_prune_departed(from_directory_only);
                merge_clients(
                    raw_clients,
                    &prev_clients,
                    prune_departed,
                    self.self_channel_id,
                )
            }
            None => prev_clients,
        };
        // TS6 服务器推给自己的行永远缺频道，用会话状态补齐后再统一补充身份信息。
        self.patch_self_row(&mut clients);
        self.enrich_clients(&mut clients);
        sort_clients(&mut clients);
        (channels, clients)
    }

    pub(in crate::actor) fn commit_snapshot(
        &mut self,
        channels: Vec<ChannelView>,
        clients: Vec<ClientView>,
        force: bool,
    ) {
        self.open_protocol_sync_peers(&clients);
        self.sync_client_channels_from_snapshot(&clients);
        self.sync_channel_peers_from_snapshot(&clients);
        let prev_snapshot = (!force && !self.show_server_query_clients)
            .then(|| self.directory.snapshot_arcs())
            .flatten();
        let commit = self
            .directory
            .commit_snapshot(channels, clients, force, self.self_client_id);
        if let Some(uid) = commit.self_uid {
            self.self_uid = Some(uid);
        }
        match commit.emitted {
            Some(SnapshotDiff::Full(channels, clients)) => {
                if let Some((prev_channels, prev_clients)) = prev_snapshot {
                    if self.visible_clients_equal(&prev_clients, &clients) {
                        if prev_channels.as_ref() != &channels {
                            self.emit_ui_channels(channels, force);
                        }
                    } else {
                        self.emit_ui_snapshot(channels, clients, force);
                    }
                } else {
                    self.emit_ui_snapshot(channels, clients, force);
                }
            }
            Some(SnapshotDiff::ChannelsOnly(channels)) => {
                self.emit_ui_channels(channels, force);
            }
            None => {}
        }
        self.sync_priority_speakers();
        self.sync_member_audio_overrides();
        self.sync_streams_view();
    }

    pub(in crate::actor) async fn lookup_channel_info(
        &self,
        client: &Client,
        channel_id: u64,
    ) -> Result<ChannelInfoLookup, SessionError> {
        #[cfg(test)]
        if let Some(found) = self.directory.take_test_channel_info(channel_id) {
            return Ok(found);
        }
        fetch_channel_info(client, channel_id).await
    }
}

fn upsert_channel_relinked(channels: &mut Vec<ChannelView>, row: ChannelView) {
    if let Some(existing) = channels.iter_mut().find(|ch| ch.id == row.id) {
        *existing = row;
        return;
    }
    for sibling in channels.iter_mut() {
        if sibling.parent_id == row.parent_id && sibling.order == row.order {
            sibling.order = Some(row.id);
        }
    }
    channels.push(row);
}

fn move_channel_relinked(
    channels: &mut [ChannelView],
    channel_id: u64,
    new_parent_id: u64,
    new_order: u64,
) -> bool {
    let Some(idx) = channels.iter().position(|ch| ch.id == channel_id) else {
        return false;
    };
    let old_parent_id = channels[idx].parent_id;
    let old_order = channels[idx].order;
    for sibling in channels.iter_mut() {
        if sibling.id != channel_id
            && sibling.parent_id == old_parent_id
            && sibling.order == Some(channel_id)
        {
            sibling.order = old_order;
        }
    }
    for sibling in channels.iter_mut() {
        if sibling.id != channel_id
            && sibling.parent_id == new_parent_id
            && sibling.order == Some(new_order)
        {
            sibling.order = Some(channel_id);
        }
    }
    channels[idx].parent_id = new_parent_id;
    channels[idx].order = Some(new_order);
    true
}

fn is_permission_denied(err: &tsclient_rs::Error) -> bool {
    matches!(err, tsclient_rs::Error::ServerError { code: 2568, .. })
}

fn is_subscribe_limit_exceeded(err: &tsclient_rs::Error) -> bool {
    match err {
        tsclient_rs::Error::ServerError {
            code,
            server_message,
            ..
        } => {
            matches!(code, 3331 | 3332 | 786) || {
                let lower = server_message.to_ascii_lowercase();
                lower.contains("max") && lower.contains("subscrib")
            }
        }
        _ => false,
    }
}
