use std::collections::HashSet;

use super::*;

pub(super) struct DeepSleepReconciliation {
    pub(super) directory_dirty: bool,
    pub(super) directory_poll_skipped: bool,
    pub(super) streams_dirty: bool,
    pub(super) network_dirty: bool,
    pub(super) access_dirty: bool,
    pub(super) dirty_avatars: Vec<String>,
    pub(super) dirty_channel_descriptions: Vec<u64>,
    pub(super) open_protocol_probe_timer_deferred: bool,
    pub(super) open_protocol_sync_deferred: bool,
}

/// 后端低占用休眠状态与唤醒对齐脏标记。
///
/// `mode` 跨连接保留（窗口隐藏或最小化不因断线而失效）；会话级脏标记与说话快照
/// 在断线时通过 `reset_on_disconnect()` 统一归零。
#[derive(Default)]
pub(super) struct PowerSleepState {
    mode: PowerMode,
    latest_talkers: Vec<i32>,
    latest_self_speaking: bool,
    directory_dirty: bool,
    directory_poll_skipped: bool,
    streams_dirty: bool,
    network_dirty: bool,
    access_dirty: bool,
    dirty_avatars: HashSet<String>,
    dirty_channel_descriptions: HashSet<u64>,
    open_protocol_probe_timer_deferred: bool,
    open_protocol_sync_deferred: bool,
    last_emitted_channel_ids: HashSet<u64>,
}

impl PowerSleepState {
    pub(super) fn mode(&self) -> PowerMode {
        self.mode
    }

    pub(super) fn set_mode(&mut self, mode: PowerMode) {
        self.mode = mode;
    }

    pub(super) fn is_sleeping(&self) -> bool {
        self.mode != PowerMode::Foreground
    }

    pub(super) fn is_deep_sleep(&self) -> bool {
        self.mode == PowerMode::DeepSleep
    }

    pub(super) fn reset_on_disconnect(&mut self) {
        self.latest_talkers.clear();
        self.latest_talkers.shrink_to_fit();
        self.latest_self_speaking = false;
        self.clear_sleep_dirty_flags();
        self.last_emitted_channel_ids.clear();
        self.last_emitted_channel_ids.shrink_to_fit();
    }

    /// 进入深休眠时回收已清空容器的堆容量，不修改在线会话的已知频道或说话快照。
    pub(super) fn shrink_idle_on_deep_sleep(&mut self) {
        if self.latest_talkers.is_empty() {
            self.latest_talkers.shrink_to_fit();
        }
        if self.dirty_avatars.is_empty() {
            self.dirty_avatars.shrink_to_fit();
        }
        if self.dirty_channel_descriptions.is_empty() {
            self.dirty_channel_descriptions.shrink_to_fit();
        }
        if self.last_emitted_channel_ids.is_empty() {
            self.last_emitted_channel_ids.shrink_to_fit();
        }
    }

    pub(super) fn reset_on_channel_change(&mut self) {
        self.latest_talkers.clear();
        self.latest_self_speaking = false;
    }

    pub(super) fn clear_sleep_dirty_flags(&mut self) {
        self.directory_dirty = false;
        self.directory_poll_skipped = false;
        self.streams_dirty = false;
        self.network_dirty = false;
        self.access_dirty = false;
        self.dirty_avatars.clear();
        self.dirty_avatars.shrink_to_fit();
        self.dirty_channel_descriptions.clear();
        self.dirty_channel_descriptions.shrink_to_fit();
        self.open_protocol_probe_timer_deferred = false;
        self.open_protocol_sync_deferred = false;
    }

    pub(super) fn set_latest_talkers(&mut self, client_ids: Vec<i32>) {
        self.latest_talkers = client_ids;
    }

    pub(super) fn latest_talkers(&self) -> &[i32] {
        &self.latest_talkers
    }

    pub(super) fn set_latest_self_speaking(&mut self, speaking: bool) {
        self.latest_self_speaking = speaking;
    }

    pub(super) fn latest_self_speaking(&self) -> bool {
        self.latest_self_speaking
    }

    pub(super) fn mark_directory_dirty(&mut self) {
        self.directory_dirty = true;
    }

    pub(super) fn clear_directory_dirty(&mut self) {
        self.directory_dirty = false;
    }

    #[cfg(test)]
    pub(super) fn is_directory_dirty(&self) -> bool {
        self.directory_dirty
    }

    pub(super) fn mark_directory_poll_skipped(&mut self) {
        self.directory_poll_skipped = true;
    }

    pub(super) fn take_directory_poll_skipped(&mut self) -> bool {
        std::mem::take(&mut self.directory_poll_skipped)
    }

    #[cfg(test)]
    pub(super) fn is_directory_poll_skipped(&self) -> bool {
        self.directory_poll_skipped
    }

    pub(super) fn mark_streams_dirty(&mut self) {
        self.streams_dirty = true;
    }

    pub(super) fn clear_streams_dirty(&mut self) {
        self.streams_dirty = false;
    }

    pub(super) fn mark_network_dirty(&mut self) {
        self.network_dirty = true;
    }

    pub(super) fn mark_access_dirty(&mut self) {
        self.access_dirty = true;
    }

    pub(super) fn mark_avatar_dirty(&mut self, uid: String) {
        if !uid.is_empty() {
            self.dirty_avatars.insert(uid);
        }
    }

    pub(super) fn mark_channel_descriptions_dirty(&mut self, channel_ids: &[u64]) {
        self.dirty_channel_descriptions
            .extend(channel_ids.iter().copied());
    }

    pub(super) fn mark_open_protocol_probe_timer_deferred(&mut self) {
        self.open_protocol_probe_timer_deferred = true;
    }

    pub(super) fn mark_open_protocol_sync_deferred(&mut self) {
        self.open_protocol_sync_deferred = true;
    }

    pub(super) fn record_emitted_channels(&mut self, channels: &[ChannelView]) {
        self.last_emitted_channel_ids.clear();
        self.last_emitted_channel_ids
            .extend(channels.iter().map(|channel| channel.id));
    }

    pub(super) fn is_channel_known_to_ui(&self, channel_id: u64) -> bool {
        self.last_emitted_channel_ids.contains(&channel_id)
    }

    pub(super) fn take_deep_sleep_reconciliation(&mut self) -> DeepSleepReconciliation {
        let mut dirty_avatars: Vec<String> = self.dirty_avatars.drain().collect();
        self.dirty_avatars.shrink_to_fit();
        dirty_avatars.sort();
        let mut dirty_channel_descriptions: Vec<u64> =
            self.dirty_channel_descriptions.drain().collect();
        self.dirty_channel_descriptions.shrink_to_fit();
        dirty_channel_descriptions.sort_unstable();
        DeepSleepReconciliation {
            directory_dirty: std::mem::take(&mut self.directory_dirty),
            directory_poll_skipped: std::mem::take(&mut self.directory_poll_skipped),
            streams_dirty: std::mem::take(&mut self.streams_dirty),
            network_dirty: std::mem::take(&mut self.network_dirty),
            access_dirty: std::mem::take(&mut self.access_dirty),
            dirty_avatars,
            dirty_channel_descriptions,
            open_protocol_probe_timer_deferred: std::mem::take(
                &mut self.open_protocol_probe_timer_deferred,
            ),
            open_protocol_sync_deferred: std::mem::take(&mut self.open_protocol_sync_deferred),
        }
    }
}

fn power_mode_label(mode: PowerMode) -> &'static str {
    match mode {
        PowerMode::Foreground => "foreground",
        PowerMode::ShallowSleep => "shallowSleep",
        PowerMode::DeepSleep => "deepSleep",
    }
}

impl Actor {
    pub(super) fn set_power_mode(&mut self, mode: PowerMode) {
        let prev = self.power.mode();
        if prev == mode {
            return;
        }
        self.power.set_mode(mode);
        self.hydration.update(|snap| {
            snap.power_mode = mode;
        });
        let meters_active = mode == PowerMode::Foreground;
        self.voice.set_meter_active(meters_active);
        self.levels.set_active(meters_active);
        crate::log_info!(
            from = power_mode_label(prev),
            to = power_mode_label(mode),
            meters_active = meters_active;
            "session power mode changed"
        );

        if mode == PowerMode::DeepSleep {
            self.directory.shrink_idle_on_deep_sleep();
            self.media.shrink_idle_on_deep_sleep();
            self.power.shrink_idle_on_deep_sleep();
            self.dm_typing.shrink_idle();
            self.sound_cue_store.clear_decoded_cache();
            self.recent_messages.shrink_to_fit();
            if self.last_member_audio_map.is_empty() {
                self.last_member_audio_map.shrink_to_fit();
            }
            if self.channel_peers_snapshot.is_empty() {
                self.channel_peers_snapshot.shrink_to_fit();
            }
            self.hydration.shrink_on_deep_sleep();
            crate::media::shrink_remote_images_on_deep_sleep();
        }

        if mode == PowerMode::Foreground {
            self.reconcile_on_wakeup(prev);
        }
    }

    fn reconcile_on_wakeup(&mut self, prev: PowerMode) {
        if !matches!(self.state, SessionState::Connected { .. }) {
            self.power.clear_sleep_dirty_flags();
            return;
        }

        // 浅休眠与深休眠唤醒均立即下发最新说话状态与私聊输入状态，消除休眠期间积压的过时指示。
        self.emit(SessionEvent::Speaking {
            client_ids: self.power.latest_talkers().to_vec(),
        });
        self.emit(SessionEvent::SelfSpeaking {
            speaking: self.power.latest_self_speaking() && self.voice_gate_open(),
        });
        self.dm_typing.prune_expired(Instant::now());
        self.emit(SessionEvent::Typing {
            peers: self.dm_typing.active_peers(),
        });

        let directory_poll_skipped = if prev == PowerMode::DeepSleep {
            let wakeup = self.power.take_deep_sleep_reconciliation();
            crate::log_info!(
                directory_dirty = wakeup.directory_dirty,
                directory_poll_skipped = wakeup.directory_poll_skipped,
                streams_dirty = wakeup.streams_dirty,
                network_dirty = wakeup.network_dirty,
                access_dirty = wakeup.access_dirty,
                dirty_avatars = wakeup.dirty_avatars.len();
                "reconciled session state after deep sleep"
            );
            if wakeup.directory_dirty
                && let Some((channels, clients)) = self.directory.snapshot_clone()
            {
                let clients = self.visible_clients(&clients);
                self.power.record_emitted_channels(&channels);
                self.emit(SessionEvent::Snapshot { channels, clients });
            }
            if wakeup.streams_dirty {
                let (streams, watching) = self.streams.last_streams_state();
                self.emit(SessionEvent::Streams { streams, watching });
            }
            if wakeup.network_dirty
                && let Some(monitor) = &self.network_monitor
            {
                self.emit(SessionEvent::Network(monitor.snapshot(now_millis())));
            }
            if wakeup.access_dirty {
                self.emit(SessionEvent::AccessChanged);
            }
            for uid in wakeup.dirty_avatars {
                self.emit(SessionEvent::AvatarUpdated { uid });
            }
            if !wakeup.dirty_channel_descriptions.is_empty() {
                self.emit(SessionEvent::ChannelDescriptionsInvalidated {
                    channel_ids: wakeup.dirty_channel_descriptions,
                });
            }
            self.resume_open_protocol_probing(
                wakeup.open_protocol_probe_timer_deferred,
                wakeup.open_protocol_sync_deferred,
            );
            wakeup.directory_poll_skipped
        } else {
            self.power.take_directory_poll_skipped()
        };

        if directory_poll_skipped {
            let _ = self.signals.send(SessionSignal::WakeupDirectorySync {
                epoch: self.connection_epoch,
            });
        }
    }

    pub(super) fn emit_speaking(&mut self, client_ids: Vec<i32>) {
        self.power.set_latest_talkers(client_ids.clone());
        if !self.power.is_sleeping() {
            self.emit(SessionEvent::Speaking { client_ids });
        } else {
            let speaking = if matches!(self.state, SessionState::Connected { .. }) {
                client_ids
            } else {
                Vec::new()
            };
            self.hydration.update(|snap| {
                snap.speaking = speaking;
            });
        }
    }

    pub(super) fn emit_self_speaking(&mut self, speaking: bool) {
        self.power.set_latest_self_speaking(speaking);
        if !self.power.is_sleeping() {
            self.emit(SessionEvent::SelfSpeaking { speaking });
        } else {
            let effective = speaking && self.voice_gate_open();
            self.hydration.update(|snap| {
                snap.self_speaking = effective;
            });
        }
    }

    pub(super) fn emit_ui_snapshot(
        &mut self,
        channels: Vec<ChannelView>,
        clients: Vec<ClientView>,
        force: bool,
    ) {
        let clients = self.visible_clients(&clients);
        if force || !self.power.is_deep_sleep() {
            self.power.record_emitted_channels(&channels);
            self.power.clear_directory_dirty();
            self.emit(SessionEvent::Snapshot { channels, clients });
        } else {
            self.power.mark_directory_dirty();
            self.sync_hydration_directory();
        }
    }

    pub(super) fn emit_ui_channels(&mut self, channels: Vec<ChannelView>, force: bool) {
        if force || !self.power.is_deep_sleep() {
            self.power.record_emitted_channels(&channels);
            self.emit(SessionEvent::Channels { channels });
        } else {
            self.power.mark_directory_dirty();
            self.sync_hydration_channels();
        }
    }

    pub(super) fn emit_ui_channel_descriptions_invalidated(&mut self, channel_ids: Vec<u64>) {
        if channel_ids.is_empty() {
            return;
        }
        if !self.power.is_deep_sleep() {
            self.emit(SessionEvent::ChannelDescriptionsInvalidated { channel_ids });
        } else {
            self.power.mark_channel_descriptions_dirty(&channel_ids);
        }
    }

    pub(super) fn emit_typing(&mut self, peers: Vec<crate::TypingPeerView>) {
        if !self.power.is_sleeping() {
            self.emit(SessionEvent::Typing { peers });
        } else {
            let peers = if matches!(self.state, SessionState::Connected { .. }) {
                peers
            } else {
                Vec::new()
            };
            self.hydration.update(|snap| {
                snap.typing_peers = peers;
            });
        }
    }

    pub(super) fn emit_ui_directory_event(&mut self, event: SessionEvent) {
        if !self.power.is_deep_sleep() {
            self.emit(event);
        } else {
            self.power.mark_directory_dirty();
            self.sync_hydration_directory_event(&event);
        }
    }

    pub(super) fn emit_ui_avatar_updated(&mut self, uid: String) {
        if !self.power.is_deep_sleep() {
            self.emit(SessionEvent::AvatarUpdated { uid });
        } else {
            self.power.mark_avatar_dirty(uid);
        }
    }

    pub(super) fn emit_ui_network(&mut self, telemetry: crate::NetworkTelemetry) {
        if !self.power.is_deep_sleep() {
            self.emit(SessionEvent::Network(telemetry));
        } else {
            self.power.mark_network_dirty();
            let telemetry =
                matches!(self.state, SessionState::Connected { .. }).then_some(telemetry);
            self.hydration.update(|snap| {
                snap.network = telemetry;
            });
        }
    }

    pub(super) fn emit_ui_access_changed(&mut self) {
        if !self.power.is_deep_sleep() {
            self.emit(SessionEvent::AccessChanged);
        } else {
            self.power.mark_access_dirty();
        }
    }

    /// 自身在深休眠期间被移动到前端尚未缓存的频道时，补发包含新频道与自身最新位置的权威快照。
    pub(super) async fn ensure_self_channel_known_to_ui(
        &mut self,
        channel_id: u64,
        fetched_channel: Option<ChannelView>,
    ) -> bool {
        if !self.power.is_deep_sleep()
            || channel_id == 0
            || self.power.is_channel_known_to_ui(channel_id)
        {
            return false;
        }
        if let Some((channels, clients)) = self.directory.snapshot_clone()
            && channels.iter().any(|channel| channel.id == channel_id)
        {
            let clients = self.visible_clients(&clients);
            self.power.record_emitted_channels(&channels);
            self.power.clear_directory_dirty();
            self.emit(SessionEvent::Snapshot { channels, clients });
            return true;
        }

        // 深休眠暂停了周期轮询；若目标频道是期间服务端新建且未收录进本地目录的频道，主动拉取快照。
        let Some(client) = self.client.clone() else {
            return false;
        };
        let epoch = self.connection_epoch;
        match self.refresh_snapshot(true).await {
            Ok(()) => {
                if self.connection_epoch != epoch {
                    return false;
                }
                if self.power.is_channel_known_to_ui(channel_id) {
                    return true;
                }
            }
            Err(err) => {
                self.emit(SessionEvent::Log {
                    level: "warn".into(),
                    message: format!(
                        "failed to sync directory after self moved to channel {channel_id}: {err}"
                    ),
                });
                if self.connection_epoch != epoch {
                    return false;
                }
            }
        }

        // 若 channellist 受限或未包含目标频道，用 channelinfo 返回的单频道元数据补齐并下发权威快照。
        let channel = match fetched_channel {
            Some(channel) => Some(channel),
            None => match self.lookup_channel_info(&client, channel_id).await {
                Ok(found) => {
                    if self.connection_epoch != epoch {
                        return false;
                    }
                    if let Some(codec) = found.codec {
                        self.apply_channel_codec(Some(codec), found.codec_quality);
                    }
                    found.channel
                }
                Err(_) => None,
            },
        };
        let Some(channel) = channel else {
            return false;
        };
        let (mut channels, clients) = self
            .directory
            .snapshot_clone()
            .unwrap_or_else(|| (Vec::new(), Vec::new()));
        if !channels.iter().any(|existing| existing.id == channel_id) {
            channels.push(channel);
            channels = super::snapshot::order_channels(channels);
        }
        self.commit_snapshot(channels, clients, true);
        true
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::NetworkTelemetry;
    use crate::actor::test_support::client_info;
    use crate::events::level_channel;
    use crate::network::NetworkMonitor;
    use audio::level::LevelReading;
    use tokio::sync::broadcast::error::TryRecvError;
    use tsclient_rs::open_protocol::TimerToken;

    fn power_test_actor() -> (
        Actor,
        broadcast::Receiver<SessionEvent>,
        tokio::sync::watch::Receiver<LevelReading>,
    ) {
        let (events, events_rx) = broadcast::channel(64);
        let (commands, _) = mpsc::unbounded_channel();
        let (_, audio) = mpsc::channel(16);
        let voice = VoiceEngine::spawn(|_| {}, |_| {}).unwrap();
        let (levels, mut levels_rx, _) = level_channel();
        levels.set_epoch(Some(7));
        let _ = levels_rx.borrow_and_update();
        let mut actor = Actor::new(
            PathBuf::new(),
            ServerRegistry::new(),
            events,
            commands,
            SessionAudio {
                voice,
                events: audio,
                levels,
                enabled: false,
            },
        );
        actor.connection_epoch = 7;
        actor.self_client_id = Some(1);
        actor.self_channel_id = 5;
        actor.state = SessionState::Connected {
            client_id: 1,
            channel_id: 5,
            screen_share_supported: false,
        };
        actor.capture_active = true;
        actor.sync_voice_gate();
        (actor, events_rx, levels_rx)
    }

    fn drain_events(rx: &mut broadcast::Receiver<SessionEvent>) -> Vec<SessionEvent> {
        let mut out = Vec::new();
        loop {
            match rx.try_recv() {
                Ok(event) => out.push(event),
                Err(TryRecvError::Empty) | Err(TryRecvError::Closed) => break,
                Err(TryRecvError::Lagged(_)) => continue,
            }
        }
        out
    }

    fn sample_channel(id: u64, name: &str) -> ChannelView {
        ChannelView {
            icon_id: None,
            id,
            parent_id: 0,
            order: Some(0),
            name: name.to_string(),
            description: String::new(),
            max_clients: None,
            max_clients_limited: None,
            password_protected: Some(false),
        }
    }

    #[test]
    fn shallow_sleep_suppresses_speaking_and_levels_then_reconciles_on_wakeup() {
        let (mut actor, mut events_rx, levels_rx) = power_test_actor();
        drain_events(&mut events_rx);

        actor.set_power_mode(PowerMode::ShallowSleep);
        assert!(!actor.levels.is_active());

        actor.levels.publish(LevelReading {
            connection_epoch: 7,
            mic: 0.8,
            received: 0.5,
        });
        assert!(!levels_rx.has_changed().unwrap());

        actor.emit_speaking(vec![4, 9]);
        actor.emit_self_speaking(true);
        assert!(drain_events(&mut events_rx).is_empty());

        // 浅休眠保留目录与非高频事件即时派发。
        let peer = ClientView::from(client_info(4, 5, "Peer"));
        actor.emit_ui_directory_event(SessionEvent::ClientJoined(peer));
        actor.emit_ui_access_changed();
        let shallow_events = drain_events(&mut events_rx);
        assert_eq!(shallow_events.len(), 2);
        assert!(matches!(shallow_events[0], SessionEvent::ClientJoined(_)));
        assert!(matches!(shallow_events[1], SessionEvent::AccessChanged));

        // 唤醒后立即恢复电平发布并同步最新说话状态。
        actor.set_power_mode(PowerMode::Foreground);
        assert!(actor.levels.is_active());

        let wakeup_events = drain_events(&mut events_rx);
        assert!(wakeup_events.iter().any(|event| matches!(
            event,
            SessionEvent::Speaking { client_ids } if client_ids == &vec![4, 9]
        )));
        assert!(
            wakeup_events
                .iter()
                .any(|event| matches!(event, SessionEvent::SelfSpeaking { speaking: true }))
        );

        actor.levels.publish(LevelReading {
            connection_epoch: 7,
            mic: 0.4,
            received: 0.2,
        });
        assert!(levels_rx.has_changed().unwrap());
    }

    #[test]
    fn deep_sleep_coalesces_non_critical_events_and_reconciles_deterministically_on_wakeup() {
        let (mut actor, mut events_rx, _) = power_test_actor();
        actor.network_monitor = Some(NetworkMonitor::new());
        let initial_channels = vec![sample_channel(5, "Lobby")];
        let initial_clients = vec![ClientView::from(client_info(1, 5, "Self"))];
        actor.commit_snapshot(initial_channels, initial_clients, true);
        drain_events(&mut events_rx);

        actor.set_power_mode(PowerMode::DeepSleep);

        // 深休眠期间抑制说话、目录、网络、权限、头像更新并记脏。
        actor.emit_speaking(vec![12]);
        actor.emit_self_speaking(true);
        let updated_channels = vec![sample_channel(5, "Lobby"), sample_channel(9, "Raid")];
        let updated_clients = vec![
            ClientView::from(client_info(1, 5, "Self")),
            ClientView::from(client_info(12, 9, "Teammate")),
        ];
        actor.commit_snapshot(updated_channels, updated_clients, false);
        actor.emit_ui_directory_event(SessionEvent::ClientLeft { id: 99 });
        actor.emit_ui_network(NetworkTelemetry {
            round_trip_ms: Some(25.0),
            jitter_ms: Some(2.0),
            recent_failure_percent: 0.0,
            probes_sent: 1,
            probes_failed: 0,
            connected_seconds: 10,
            loss_in_percent: Some(0.0),
            loss_out_percent: Some(0.0),
            sampled_at: 1_000,
        });
        actor.emit_ui_access_changed();
        actor.emit_ui_avatar_updated("uid-b".into());
        actor.emit_ui_avatar_updated("uid-a".into());
        actor.emit_ui_avatar_updated("uid-a".into());
        actor.power.mark_directory_poll_skipped();
        actor.handle_open_protocol_timer(TimerToken::ProbeNext);

        assert!(drain_events(&mut events_rx).is_empty());

        // 核心实时消息与推流信令绝不被深休眠抑制。
        actor.emit(SessionEvent::StreamViewerJoinRequested {
            stream_id: "pub-1".into(),
            viewer_clid: 42,
        });
        let critical = drain_events(&mut events_rx);
        assert_eq!(critical.len(), 1);
        assert!(matches!(
            critical[0],
            SessionEvent::StreamViewerJoinRequested {
                ref stream_id,
                viewer_clid: 42,
            } if stream_id == "pub-1"
        ));

        // 唤醒到前台时确定性对齐权威状态并排入服务端目录校对信号。
        actor.set_power_mode(PowerMode::Foreground);
        let wakeup = drain_events(&mut events_rx);

        assert!(wakeup.iter().any(|event| matches!(
            event,
            SessionEvent::Speaking { client_ids } if client_ids == &vec![12]
        )));
        assert!(
            wakeup
                .iter()
                .any(|event| matches!(event, SessionEvent::SelfSpeaking { speaking: true }))
        );
        assert!(wakeup.iter().any(|event| matches!(
            event,
            SessionEvent::Snapshot { channels, clients }
                if channels.len() == 2 && clients.len() == 2
        )));
        assert!(
            wakeup
                .iter()
                .any(|event| matches!(event, SessionEvent::Network(_)))
        );
        assert!(
            wakeup
                .iter()
                .any(|event| matches!(event, SessionEvent::AccessChanged))
        );
        let avatars: Vec<&str> = wakeup
            .iter()
            .filter_map(|event| match event {
                SessionEvent::AvatarUpdated { uid } => Some(uid.as_str()),
                _ => None,
            })
            .collect();
        assert_eq!(avatars, vec!["uid-a", "uid-b"]);

        let mut saw_wakeup_sync = false;
        while let Ok(signal) = actor.signal_rx.try_recv() {
            if matches!(signal, SessionSignal::WakeupDirectorySync { epoch: 7 }) {
                saw_wakeup_sync = true;
            }
        }
        assert!(saw_wakeup_sync);
    }

    #[tokio::test]
    async fn deep_sleep_self_move_to_cached_unemitted_channel_emits_authoritative_snapshot_cleanly()
    {
        let (mut actor, mut events_rx, _) = power_test_actor();
        actor.commit_snapshot(
            vec![sample_channel(5, "Lobby")],
            vec![ClientView::from(client_info(1, 5, "Self"))],
            true,
        );
        drain_events(&mut events_rx);

        actor.set_power_mode(PowerMode::DeepSleep);
        // 深休眠期间服务端推入的新频道仅写入目录缓存，尚未下发给前端。
        actor.commit_snapshot(
            vec![sample_channel(5, "Lobby"), sample_channel(42, "Party")],
            vec![ClientView::from(client_info(1, 5, "Self"))],
            false,
        );
        assert!(drain_events(&mut events_rx).is_empty());
        assert!(actor.power.is_directory_dirty());

        // 通过完整 ClientMoved 信号将本端移入频道 42：补发快照必须同时含新频道与自身最新位置，且不残留脏位。
        actor
            .handle_signal(SessionSignal::ClientMoved {
                epoch: 7,
                id: 1,
                channel_id: 42,
            })
            .await;
        let emitted = drain_events(&mut events_rx);
        let snapshot = emitted
            .iter()
            .find_map(|event| match event {
                SessionEvent::Snapshot { channels, clients } => Some((channels, clients)),
                _ => None,
            })
            .expect("expected authoritative snapshot after moving to unemitted channel");
        assert!(
            snapshot
                .0
                .iter()
                .any(|channel| channel.id == 42 && channel.name == "Party")
        );
        assert!(
            snapshot
                .1
                .iter()
                .any(|client| client.id == 1 && client.channel_id == 42)
        );
        assert!(!actor.power.is_directory_dirty());

        // 唤醒后不再重复补发已经对齐的快照。
        actor.set_power_mode(PowerMode::Foreground);
        let wakeup = drain_events(&mut events_rx);
        assert!(
            !wakeup
                .iter()
                .any(|event| matches!(event, SessionEvent::Snapshot { .. }))
        );
    }

    #[tokio::test]
    async fn deep_sleep_self_move_to_newly_created_unknown_channel_fetches_and_emits_snapshot() {
        use crate::actor::directory::ChannelInfoLookup;
        struct DenyDirectoryMiddleware {
            calls: Arc<std::sync::Mutex<Vec<String>>>,
        }

        impl tsclient_rs::LineMiddleware for DenyDirectoryMiddleware {
            fn wrap(&self, _: tsclient_rs::LineSender) -> tsclient_rs::LineSender {
                let calls = Arc::clone(&self.calls);
                Arc::new(
                    move |line: tsclient_rs::CommandLine, _opts: tsclient_rs::LineOptions| {
                        calls.lock().unwrap().push(line.text);
                        Box::pin(async {
                            Err(tsclient_rs::Error::ServerError {
                                id: "2568".into(),
                                server_message: "insufficient client permissions".into(),
                                extra_message: None,
                                failed_permission_id: None,
                                failed_permission: None,
                            })
                        })
                    },
                )
            }
        }

        tokio::task::LocalSet::new()
            .run_until(async {
                let calls = Arc::new(std::sync::Mutex::new(Vec::new()));
                let client = Client::new(
                    tsclient_rs::generateIdentity(0),
                    "127.0.0.1:9987".into(),
                    "Self".into(),
                    tsclient_rs::ClientOptions {
                        line_middleware: vec![Box::new(DenyDirectoryMiddleware {
                            calls: Arc::clone(&calls),
                        })],
                        ..Default::default()
                    },
                );
                client.mark_connected();

                let (mut actor, mut events_rx, _) = power_test_actor();
                actor.client = Some(Arc::new(client));
                actor.commit_snapshot(
                    vec![sample_channel(5, "Lobby")],
                    vec![ClientView::from(client_info(1, 5, "Self"))],
                    true,
                );
                drain_events(&mut events_rx);

                actor.set_power_mode(PowerMode::DeepSleep);
                // 频道 99 尚未收录进 self.directory；模拟深休眠期间服务端新建频道并将本端移入。
                actor.directory.set_test_channel_info(
                    99,
                    ChannelInfoLookup {
                        codec: Some(4),
                        codec_quality: Some(6),
                        channel: Some(sample_channel(99, "Raid Room")),
                    },
                );

                actor
                    .handle_signal(SessionSignal::ClientMoved {
                        epoch: 7,
                        id: 1,
                        channel_id: 99,
                    })
                    .await;

                // 确认触发了目录刷新探测，并用新频道元数据补齐后下发包含本端最新频道的权威快照。
                assert!(
                    calls
                        .lock()
                        .unwrap()
                        .iter()
                        .any(|cmd| cmd.starts_with("channellist"))
                );
                let emitted = drain_events(&mut events_rx);
                let snapshot = emitted
                    .iter()
                    .find_map(|event| match event {
                        SessionEvent::Snapshot { channels, clients } => Some((channels, clients)),
                        _ => None,
                    })
                    .expect("expected snapshot containing newly created channel");
                assert!(
                    snapshot
                        .0
                        .iter()
                        .any(|channel| channel.id == 99 && channel.name == "Raid Room")
                );
                assert!(
                    snapshot
                        .1
                        .iter()
                        .any(|client| client.id == 1 && client.channel_id == 99)
                );
                assert!(!actor.power.is_directory_dirty());

                actor.set_power_mode(PowerMode::Foreground);
                let wakeup = drain_events(&mut events_rx);
                assert!(
                    !wakeup
                        .iter()
                        .any(|event| matches!(event, SessionEvent::Snapshot { .. }))
                );
            })
            .await;
    }

    #[test]
    fn disconnect_clears_dirty_flags_while_preserving_power_mode() {
        let (mut actor, mut events_rx, _) = power_test_actor();
        actor.set_power_mode(PowerMode::DeepSleep);
        actor.emit_speaking(vec![3]);
        actor.emit_self_speaking(true);
        actor.emit_ui_access_changed();
        actor.emit_ui_avatar_updated("uid-x".into());
        actor.power.mark_directory_dirty();
        actor.power.mark_directory_poll_skipped();

        actor.power.reset_on_disconnect();
        actor.state = SessionState::Disconnected;
        assert_eq!(actor.power.mode(), PowerMode::DeepSleep);

        actor.set_power_mode(PowerMode::Foreground);
        assert!(drain_events(&mut events_rx).is_empty());
        assert!(actor.signal_rx.try_recv().is_err());
    }

    #[test]
    fn power_state_disconnect_and_deep_sleep_reclaim_heap_capacity_and_keep_wakeup_consistent() {
        let (mut actor, mut events_rx, _) = power_test_actor();
        drain_events(&mut events_rx);

        let channels: Vec<ChannelView> = (1..=32_u64)
            .map(|id| sample_channel(id, &format!("Ch{id}")))
            .collect();
        actor.power.record_emitted_channels(&channels);
        actor.emit_speaking((1..=32_i32).collect());
        assert!(actor.power.latest_talkers.capacity() >= 32);
        assert!(actor.power.last_emitted_channel_ids.capacity() >= 32);

        actor.set_power_mode(PowerMode::DeepSleep);
        for i in 0..32 {
            actor.emit_ui_avatar_updated(format!("uid-{i:02}"));
        }
        assert!(actor.power.dirty_avatars.capacity() >= 32);

        // 唤醒回前台时应消费脏标记并回收 dirty_avatars 堆容量，同时保留已下发频道集合。
        actor.set_power_mode(PowerMode::Foreground);
        assert!(actor.power.dirty_avatars.is_empty());
        assert_eq!(actor.power.dirty_avatars.capacity(), 0);
        assert!(actor.power.is_channel_known_to_ui(32));
        let wakeup = drain_events(&mut events_rx);
        let avatar_events = wakeup
            .iter()
            .filter(|event| matches!(event, SessionEvent::AvatarUpdated { .. }))
            .count();
        assert_eq!(avatar_events, 32);

        // 切频道清空 latest_talkers 后再进入 DeepSleep，空闲 latest_talkers 容量应被回收，已下发频道保留。
        actor.power.reset_on_channel_change();
        assert!(actor.power.latest_talkers.capacity() > 0);
        actor.set_power_mode(PowerMode::DeepSleep);
        assert_eq!(actor.power.latest_talkers.capacity(), 0);
        assert!(actor.power.is_channel_known_to_ui(1));

        // 再次累积并断线：三类容器全部清空且容量归零，休眠档位仍保留。
        actor.emit_speaking((1..=16_i32).collect());
        actor.emit_ui_avatar_updated("uid-after".into());
        actor.power.reset_on_disconnect();
        assert_eq!(actor.power.mode(), PowerMode::DeepSleep);
        assert_eq!(actor.power.latest_talkers.capacity(), 0);
        assert_eq!(actor.power.dirty_avatars.capacity(), 0);
        assert_eq!(actor.power.last_emitted_channel_ids.capacity(), 0);
        assert!(!actor.power.is_channel_known_to_ui(1));
    }

    #[tokio::test]
    async fn shallow_sleep_and_disconnected_skip_snapshot_poll_and_reconcile_on_wakeup() {
        struct RecordingDirectoryMiddleware {
            calls: Arc<std::sync::Mutex<Vec<String>>>,
        }

        impl tsclient_rs::LineMiddleware for RecordingDirectoryMiddleware {
            fn wrap(&self, _: tsclient_rs::LineSender) -> tsclient_rs::LineSender {
                let calls = Arc::clone(&self.calls);
                Arc::new(
                    move |line: tsclient_rs::CommandLine, _opts: tsclient_rs::LineOptions| {
                        if let Ok(mut guard) = calls.lock() {
                            guard.push(line.text);
                        }
                        Box::pin(async {
                            Err(tsclient_rs::Error::ServerError {
                                id: "1281".into(),
                                server_message: "database empty result set".into(),
                                extra_message: None,
                                failed_permission_id: None,
                                failed_permission: None,
                            })
                        })
                    },
                )
            }
        }

        let take_calls = |calls: &Arc<std::sync::Mutex<Vec<String>>>| -> Vec<String> {
            match calls.lock() {
                Ok(mut guard) => std::mem::take(&mut *guard),
                Err(_) => panic!("calls lock poisoned"),
            }
        };

        tokio::task::LocalSet::new()
            .run_until(async {
                let calls = Arc::new(std::sync::Mutex::new(Vec::new()));
                let client = Client::new(
                    tsclient_rs::generateIdentity(0),
                    "127.0.0.1:9987".into(),
                    "Self".into(),
                    tsclient_rs::ClientOptions {
                        line_middleware: vec![Box::new(RecordingDirectoryMiddleware {
                            calls: Arc::clone(&calls),
                        })],
                        ..Default::default()
                    },
                );
                client.mark_connected();

                let (mut actor, _events_rx, _) = power_test_actor();
                actor.client = Some(Arc::new(client));

                // 1. 浅休眠期间未发生轮询时直接唤醒，不补发目录同步信号。
                actor.set_power_mode(PowerMode::ShallowSleep);
                actor.set_power_mode(PowerMode::Foreground);
                assert!(actor.signal_rx.try_recv().is_err());

                // 2. 浅休眠期间周期快照到点时跳过网络轮询并打标，回到前台时确定性补齐一次目录同步。
                actor.set_power_mode(PowerMode::ShallowSleep);
                actor.handle_snapshot_tick().await;
                assert!(take_calls(&calls).is_empty());
                assert!(actor.power.is_directory_poll_skipped());

                actor.set_power_mode(PowerMode::Foreground);
                assert!(!actor.power.is_directory_poll_skipped());
                let mut wakeup_signals = Vec::new();
                while let Ok(signal) = actor.signal_rx.try_recv() {
                    if matches!(signal, SessionSignal::WakeupDirectorySync { epoch: 7 }) {
                        wakeup_signals.push(signal);
                    }
                }
                assert_eq!(wakeup_signals.len(), 1);
                for signal in wakeup_signals {
                    actor.handle_signal(signal).await;
                }
                let synced = take_calls(&calls);
                assert!(
                    synced.iter().any(|cmd| cmd.starts_with("channellist")),
                    "wakeup sync should poll directory when back in Foreground"
                );

                // 3. 若同步信号执行前再次进入浅休眠，仍跳过网络轮询并重新保留待补齐标记。
                actor.set_power_mode(PowerMode::ShallowSleep);
                actor
                    .handle_signal(SessionSignal::WakeupDirectorySync { epoch: 7 })
                    .await;
                assert!(take_calls(&calls).is_empty());
                assert!(actor.power.is_directory_poll_skipped());
                actor.set_power_mode(PowerMode::Foreground);
                assert!(matches!(
                    actor.signal_rx.try_recv(),
                    Ok(SessionSignal::WakeupDirectorySync { epoch: 7 })
                ));
                let _ = actor
                    .handle_signal(SessionSignal::WakeupDirectorySync { epoch: 7 })
                    .await;
                let _ = take_calls(&calls);

                // 4. 前台已连接态正常触发目录快照轮询。
                actor.handle_snapshot_tick().await;
                assert!(
                    take_calls(&calls)
                        .iter()
                        .any(|cmd| cmd.starts_with("channellist"))
                );

                // 5. 非 Connected 态跳过目录轮询且不记录待补齐标记。
                actor.state = SessionState::Reconnecting {
                    attempt: 1,
                    delay_ms: 500,
                };
                actor.handle_snapshot_tick().await;
                assert!(take_calls(&calls).is_empty());
                assert!(!actor.power.is_directory_poll_skipped());

                actor.state = SessionState::Disconnected;
                actor.handle_snapshot_tick().await;
                assert!(take_calls(&calls).is_empty());
                assert!(!actor.power.is_directory_poll_skipped());
            })
            .await;
    }
}
