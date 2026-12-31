use tsclient_rs::open_protocol::{
    CAP_CHAT_SLASH_COMMANDS, ClientKind, EngineEffects, OpenProtocolConfig, OpenProtocolEngine,
    OpenProtocolEvent, PANEL_PLUGIN, PeerIdentity, SendOutcome, SendReceipt, TimerToken,
};

use crate::WebPanelView;

use super::*;

pub(super) fn new_open_protocol_engine() -> OpenProtocolEngine {
    let identity = PeerIdentity::new(ClientKind::FlSpeak, "FlSpeak", env!("CARGO_PKG_VERSION"));
    let config = OpenProtocolConfig::new(identity)
        .with_server_announce_on_join(true)
        .with_auto_discover_peers(true);
    OpenProtocolEngine::new(config, Instant::now())
}

fn map_client_type(kind: &ClientKind) -> ClientType {
    match kind {
        ClientKind::FlSpeak => ClientType::FlSpeak,
        ClientKind::Bot => ClientType::Bot,
        ClientKind::Custom(_) => ClientType::Custom,
    }
}

impl Actor {
    pub(super) fn enrich_clients(&self, clients: &mut [ClientView]) {
        for client in clients {
            self.enrich_client(client);
        }
    }

    pub(super) fn enrich_client(&self, client: &mut ClientView) {
        if Some(client.id) == self.self_client_id {
            let self_id = self.open_protocol.effective_identity();
            client.client_type = map_client_type(&self_id.client_type);
            client.app_name = Some(self_id.app_name);
            client.app_version = Some(self_id.app_version);
            client.capabilities = self_id.capabilities;
            client.bot_commands.clear();
            client.bot_commands_loaded = false;
            client.bot_command_prefix = None;
            client.web_panel = None;
            return;
        }
        if client.uid.is_empty() {
            return;
        }
        if let Some(identity) = self.open_protocol.peer_identity(&client.uid) {
            client.client_type = map_client_type(&identity.client_type);
            client.app_name = Some(identity.app_name.clone());
            client.app_version = Some(identity.app_version.clone());
            client.capabilities = identity.capabilities.clone();
        }
        if let Some(list) = self.open_protocol.peer_commands(&client.uid) {
            client.bot_commands = list
                .commands
                .iter()
                .map(|cmd| BotCommandView {
                    name: cmd.name.clone(),
                    args: cmd.args.clone().unwrap_or_default(),
                    desc: cmd.desc.clone(),
                })
                .collect();
            client.bot_commands_loaded = true;
            client.bot_command_prefix = list.command_prefix.clone();
        } else if self.open_protocol.peer_identity(&client.uid).is_some() {
            client.bot_commands.clear();
            client.bot_commands_loaded = false;
            client.bot_command_prefix = None;
        }
        if let Some(panel) = self.open_protocol.peer_web_panel(&client.uid) {
            client.web_panel = Some(WebPanelView {
                url: panel.url.clone(),
                title: panel.title.clone(),
            });
        } else if self.open_protocol.peer_identity(&client.uid).is_some() {
            client.web_panel = None;
        }
    }

    fn sync_peer_metadata_to_snapshot(&mut self) {
        let Some((_, mut clients)) = self.directory.snapshot_clone() else {
            return;
        };
        let prev_clients = (!self.show_server_query_clients)
            .then(|| self.directory.snapshot_arcs().map(|(_, clients)| clients))
            .flatten();
        self.enrich_clients(&mut clients);
        let commit = self
            .directory
            .update_snapshot_clients_if_changed(clients, self.self_client_id);
        if let Some(uid) = commit.self_uid {
            self.self_uid = Some(uid);
        }
        match commit.emitted {
            Some(super::directory::SnapshotDiff::Full(channels, clients)) => {
                if prev_clients
                    .as_deref()
                    .is_none_or(|prev| !self.visible_clients_equal(prev, &clients))
                {
                    self.emit_ui_snapshot(channels, clients, false);
                }
            }
            Some(super::directory::SnapshotDiff::ChannelsOnly(channels)) => {
                self.emit_ui_channels(channels, false);
            }
            None => {}
        }
    }

    fn resolve_peer_uid(&self, invoker_id: i32, invoker_uid: &str) -> String {
        if !invoker_uid.is_empty() {
            return invoker_uid.to_string();
        }
        self.directory
            .snapshot_client_uid(invoker_id)
            .or_else(|| {
                self.client
                    .as_ref()?
                    .view()
                    .client(invoker_id)?
                    .uid
                    .filter(|uid| !uid.is_empty())
            })
            .unwrap_or_default()
    }

    fn maybe_enqueue_bot_commands_fetch(
        &mut self,
        clid: i32,
        uid: &str,
        now: Instant,
        effects: &mut EngineEffects,
    ) {
        if self.power.is_deep_sleep() {
            self.power.mark_open_protocol_sync_deferred();
            return;
        }
        if self.open_protocol_flood_halted
            || clid <= 0
            || uid.is_empty()
            || self.self_client_id == Some(clid)
        {
            return;
        }
        let has_cmd_cap = self
            .open_protocol
            .peer_identity(uid)
            .is_some_and(|identity| identity.has_capability(CAP_CHAT_SLASH_COMMANDS));
        if !has_cmd_cap || self.open_protocol.peer_commands(uid).is_some() {
            return;
        }
        let fetched = self.open_protocol.request_fetch_commands(clid, uid, now);
        effects.outbound.extend(fetched.outbound);
        effects.timers.extend(fetched.timers);
        effects.events.extend(fetched.events);
    }

    fn apply_open_protocol_effects(&mut self, mut effects: EngineEffects) {
        let mut metadata_changed = false;
        let mut flood_halted = false;
        let mut peers_to_fetch = Vec::new();
        for event in &effects.events {
            match event {
                OpenProtocolEvent::PeerIdentityUpdated {
                    peer_uid,
                    clid,
                    identity,
                } => {
                    metadata_changed = true;
                    if identity.has_capability(CAP_CHAT_SLASH_COMMANDS) {
                        peers_to_fetch.push((*clid, peer_uid.clone()));
                    }
                }
                OpenProtocolEvent::PeerCommandsUpdated { .. }
                | OpenProtocolEvent::PeerWebPanelUpdated { .. } => metadata_changed = true,
                OpenProtocolEvent::ProbeHaltedByFlood => flood_halted = true,
                OpenProtocolEvent::SendFailed { .. } => {}
            }
        }
        if flood_halted {
            self.open_protocol_flood_halted = true;
            self.media.pacer.on_flood_524(tokio::time::Instant::now());
            self.emit(SessionEvent::Log {
                level: "warn".into(),
                message: "server flood control triggered; paused automatic cross-channel member discovery".into(),
            });
        }
        if metadata_changed {
            self.sync_peer_metadata_to_snapshot();
        }
        let now = Instant::now();
        for (clid, uid) in peers_to_fetch {
            self.maybe_enqueue_bot_commands_fetch(clid, &uid, now, &mut effects);
        }

        let epoch = self.connection_epoch;
        for timer in effects.timers {
            let signals = self.signals.clone();
            tokio::spawn(async move {
                tokio::time::sleep(timer.delay).await;
                let _ = signals.send(SessionSignal::OpenProtocolTimer {
                    epoch,
                    token: timer.token,
                });
            });
        }

        for cmd in effects.outbound {
            let Ok(client) = self.connected() else {
                let _ = self
                    .open_protocol
                    .on_send_outcome(cmd.receipt, SendOutcome::Failed { flood: false });
                continue;
            };
            let target_id = match cmd.target {
                tsclient_rs::PluginCommandTarget::Client(id) => Some(id),
                _ => None,
            };
            #[cfg(test)]
            self.open_protocol_outbound_log
                .push((cmd.plugin, target_id, cmd.data.clone()));
            let signals = self.signals.clone();
            tokio::task::spawn_local(async move {
                let result = tsclient_rs::send_plugin_command(
                    &*client, cmd.plugin, &cmd.data, cmd.target, None,
                )
                .await;
                let outcome = SendOutcome::from_result(&result);
                let error = result.err().map(|err| err.to_string());
                let _ = signals.send(SessionSignal::OpenProtocolSendResult {
                    epoch,
                    plugin: cmd.plugin,
                    target_id,
                    receipt: cmd.receipt,
                    outcome,
                    error,
                });
            });
        }
    }

    pub(super) fn open_protocol_connected(&mut self, clid: i32, channel_id: u64) {
        let effects = self
            .open_protocol
            .on_connected(clid, channel_id, Instant::now());
        self.apply_open_protocol_effects(effects);
    }

    pub(super) fn open_protocol_self_moved(&mut self, channel_id: u64) {
        let effects = self.open_protocol.on_self_moved(channel_id, Instant::now());
        self.apply_open_protocol_effects(effects);
    }

    pub(super) fn open_protocol_sync_peers(&mut self, clients: &[ClientView]) {
        if self.client.is_none() {
            return;
        }
        if self.power.is_deep_sleep() {
            self.power.mark_open_protocol_sync_deferred();
            return;
        }
        let now = Instant::now();
        let peers: Vec<(i32, &str, u64)> = clients
            .iter()
            .filter(|c| !c.is_server_query)
            .map(|c| (c.id, c.uid.as_str(), c.channel_id))
            .collect();
        let mut effects = self.open_protocol.sync_directory_peers(&peers, now);
        for client in clients.iter().filter(|c| !c.is_server_query) {
            self.maybe_enqueue_bot_commands_fetch(client.id, &client.uid, now, &mut effects);
        }
        self.apply_open_protocol_effects(effects);
    }

    pub(super) fn open_protocol_peer_joined(&mut self, clid: i32, uid: &str) {
        if self.client.is_none() {
            return;
        }
        if self.power.is_deep_sleep() {
            self.power.mark_open_protocol_sync_deferred();
            return;
        }
        let now = Instant::now();
        let mut effects = self.open_protocol.on_peer_joined(clid, uid, now);
        self.maybe_enqueue_bot_commands_fetch(clid, uid, now, &mut effects);
        self.apply_open_protocol_effects(effects);
    }

    pub(super) fn open_protocol_peer_left(&mut self, clid: i32) {
        self.open_protocol.on_peer_left(clid);
    }

    pub(super) fn handle_open_protocol_command(&mut self, event: PluginCommandEvent) {
        if self.self_client_id != Some(event.invoker_id)
            && matches!(
                event.name.as_str(),
                tsclient_rs::open_protocol::IDENTITY_PLUGIN
                    | tsclient_rs::open_protocol::COMMANDS_PLUGIN
                    | PANEL_PLUGIN
            )
            && tsclient_rs::open_protocol::parse_inbound_message(&event.name, &event.data).is_none()
        {
            // 只记插件名、发送者与载荷长度，不记载荷内容。
            tracing::debug!(
                target: "session",
                plugin = %event.name,
                invoker_id = event.invoker_id,
                payload_len = event.data.len(),
                "dropped invalid open protocol payload"
            );
        }
        let peer_uid = self.resolve_peer_uid(event.invoker_id, &event.invoker_uid);
        let effects = self.open_protocol.on_plugin_command(
            &event,
            (!peer_uid.is_empty()).then_some(peer_uid.as_str()),
            Instant::now(),
        );
        self.apply_open_protocol_effects(effects);
    }

    pub(super) fn handle_open_protocol_timer(&mut self, token: TimerToken) {
        if self.power.is_deep_sleep() && matches!(token, TimerToken::ProbeNext) {
            self.power.mark_open_protocol_probe_timer_deferred();
            return;
        }
        let effects = self.open_protocol.on_timer(token, Instant::now());
        self.apply_open_protocol_effects(effects);
    }

    pub(super) fn resume_open_protocol_probing(
        &mut self,
        probe_timer_deferred: bool,
        sync_deferred: bool,
    ) {
        if probe_timer_deferred {
            self.handle_open_protocol_timer(TimerToken::ProbeNext);
        }
        if sync_deferred && let Some((_, clients)) = self.directory.snapshot_clone() {
            self.open_protocol_sync_peers(&clients);
        }
    }

    pub(super) fn handle_open_protocol_send_result(
        &mut self,
        plugin: &'static str,
        target_id: Option<i32>,
        receipt: SendReceipt,
        outcome: SendOutcome,
        error: Option<String>,
    ) {
        if let Some(ref err) = error {
            tracing::debug!(
                target: "session",
                plugin,
                target_id = ?target_id,
                error = %err,
                "failed to send open protocol command"
            );
        }
        let effects = self.open_protocol.on_send_outcome(receipt, outcome);
        self.apply_open_protocol_effects(effects);
    }

    pub(super) fn query_peer_identity(&mut self, target_clid: i32) -> Result<(), SessionError> {
        self.connected().inspect_err(|err| {
            tracing::debug!(
                target: "session",
                target_clid,
                error = %err,
                "failed to query peer identity"
            );
        })?;
        let peer_uid = self.resolve_peer_uid(target_clid, "");
        let effects = self.open_protocol.request_query_peer(
            target_clid,
            (!peer_uid.is_empty()).then_some(peer_uid.as_str()),
            Instant::now(),
        );
        self.apply_open_protocol_effects(effects);
        Ok(())
    }

    pub(super) fn fetch_bot_commands(
        &mut self,
        target_clid: i32,
        target_uid: &str,
    ) -> Result<(), SessionError> {
        let effects =
            self.open_protocol
                .request_fetch_commands(target_clid, target_uid, Instant::now());
        if effects.outbound.is_empty() {
            return Ok(());
        }
        if let Err(err) = self.connected() {
            for cmd in effects.outbound {
                let _ = self
                    .open_protocol
                    .on_send_outcome(cmd.receipt, SendOutcome::Failed { flood: false });
            }
            tracing::debug!(
                target: "session",
                target_clid,
                error = %err,
                "failed to fetch bot commands"
            );
            return Err(err);
        }
        self.apply_open_protocol_effects(effects);
        Ok(())
    }

    pub(super) fn fetch_web_panel(
        &mut self,
        target_clid: i32,
        target_uid: &str,
    ) -> Result<(), SessionError> {
        let effects =
            self.open_protocol
                .request_fetch_web_panel(target_clid, target_uid, Instant::now());
        if effects.outbound.is_empty() {
            return Ok(());
        }
        if let Err(err) = self.connected() {
            for cmd in effects.outbound {
                let _ = self
                    .open_protocol
                    .on_send_outcome(cmd.receipt, SendOutcome::Failed { flood: false });
            }
            tracing::debug!(
                target: "session",
                target_clid,
                error = %err,
                "failed to fetch bot web panel"
            );
            return Err(err);
        }
        self.apply_open_protocol_effects(effects);
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use tsclient_rs::open_protocol::{COMMANDS_PLUGIN, IDENTITY_PLUGIN};

    use super::*;
    use crate::actor::test_support::*;

    #[tokio::test]
    async fn identity_event_truncates_fields_ignores_self_and_updates_snapshot() {
        let mut actor = audio_actor();
        actor.self_client_id = Some(7);
        actor.open_protocol.on_connected(7, 5, Instant::now());
        actor.directory.set_snapshot_for_test(
            Vec::new(),
            vec![
                ClientView::from(ClientInfo {
                    id: 7,
                    nickname: "Self".into(),
                    uid: Some("self-uid".into()),
                    ..client_info(7, 5, "Self")
                }),
                ClientView::from(ClientInfo {
                    id: 12,
                    nickname: "MusicBot".into(),
                    uid: Some("bot-uid".into()),
                    ..client_info(12, 5, "MusicBot")
                }),
            ],
        );
        let mut events = actor.events.subscribe();

        // 自身广播回显直接忽略，不写入缓存也不触发事件。
        actor.handle_open_protocol_command(PluginCommandEvent {
            name: IDENTITY_PLUGIN.into(),
            data: r#"{"v":1,"action":"announce","client_type":"bot","app_name":"FakeSelf","app_version":"9.9"}"#.into(),
            invoker_id: 7,
            invoker_name: "Self".into(),
            invoker_uid: "self-uid".into(),
        });
        assert!(actor.open_protocol.peer_identity("self-uid").is_none());
        assert!(events.try_recv().is_err());

        let long_name = "B".repeat(50);
        let long_ver = "1".repeat(40);
        let caps: Vec<String> = (0..20)
            .map(|i| format!("cap-{i:02}-{}", "x".repeat(40)))
            .collect();
        let data = serde_json::json!({
            "v": 1,
            "action": "announce_ack",
            "client_type": "bot",
            "app_name": long_name,
            "app_version": long_ver,
            "capabilities": caps,
        })
        .to_string();

        actor.handle_open_protocol_command(PluginCommandEvent {
            name: IDENTITY_PLUGIN.into(),
            data,
            invoker_id: 12,
            invoker_name: "MusicBot".into(),
            invoker_uid: "bot-uid".into(),
        });

        let Some(SessionEvent::Snapshot { clients, .. }) = events.try_recv().ok() else {
            panic!("expected Snapshot event after identity update");
        };
        let bot = clients.iter().find(|c| c.id == 12).expect("bot row");
        assert_eq!(bot.client_type, ClientType::Bot);
        assert_eq!(bot.app_name.as_deref().map(str::len), Some(32));
        assert_eq!(bot.app_version.as_deref().map(str::len), Some(32));
        assert_eq!(bot.capabilities.len(), 16);
        assert!(bot.capabilities.iter().all(|c| c.chars().count() <= 32));
    }

    #[tokio::test]
    async fn identity_and_commands_events_ignore_unsupported_protocol_version() {
        let mut actor = audio_actor();
        actor.self_client_id = Some(7);
        actor.open_protocol.on_connected(7, 5, Instant::now());
        actor.directory.set_snapshot_for_test(
            Vec::new(),
            vec![ClientView::from(ClientInfo {
                id: 12,
                nickname: "MusicBot".into(),
                uid: Some("bot-uid".into()),
                ..client_info(12, 5, "MusicBot")
            })],
        );
        let mut events = actor.events.subscribe();

        for bad_version in [0, 2] {
            actor.handle_open_protocol_command(PluginCommandEvent {
                name: IDENTITY_PLUGIN.into(),
                data: serde_json::json!({
                    "v": bad_version,
                    "action": "announce",
                    "client_type": "bot",
                    "app_name": "MusicBot",
                    "app_version": "2.0",
                })
                .to_string(),
                invoker_id: 12,
                invoker_name: "MusicBot".into(),
                invoker_uid: "bot-uid".into(),
            });

            actor.handle_open_protocol_command(PluginCommandEvent {
                name: COMMANDS_PLUGIN.into(),
                data: serde_json::json!({
                    "v": bad_version,
                    "action": "list_ack",
                    "commands": [{ "name": "play" }],
                })
                .to_string(),
                invoker_id: 12,
                invoker_name: "MusicBot".into(),
                invoker_uid: "bot-uid".into(),
            });
        }

        assert!(actor.open_protocol.peer_identity("bot-uid").is_none());
        assert!(actor.open_protocol.peer_commands("bot-uid").is_none());
        assert!(events.try_recv().is_err());
    }

    #[tokio::test]
    async fn commands_event_truncates_fields_clears_inflight_and_updates_snapshot() {
        let mut actor = audio_actor();
        actor.self_client_id = Some(7);
        actor.open_protocol.on_connected(7, 5, Instant::now());
        actor.directory.set_snapshot_for_test(
            Vec::new(),
            vec![ClientView::from(ClientInfo {
                id: 12,
                nickname: "MusicBot".into(),
                uid: Some("bot-uid".into()),
                ..client_info(12, 5, "MusicBot")
            })],
        );
        // 模拟在途请求未连客户端时回退：应返回 NotConnected
        assert!(matches!(
            actor.fetch_bot_commands(12, "bot-uid"),
            Err(SessionError::NotConnected)
        ));

        let mut events = actor.events.subscribe();
        let raw_commands: Vec<serde_json::Value> = (0..20)
            .map(|i| {
                serde_json::json!({
                    "name": format!("cmd_{i:02}_{}", "n".repeat(30)),
                    "args": "a".repeat(45),
                    "desc": "conversion note".repeat(25),
                })
            })
            .collect();
        let payload = serde_json::json!({
            "v": 1,
            "action": "list_ack",
            "command_prefix": "!",
            "commands": raw_commands,
        })
        .to_string();

        actor.handle_open_protocol_command(PluginCommandEvent {
            name: COMMANDS_PLUGIN.into(),
            data: payload,
            invoker_id: 12,
            invoker_name: "MusicBot".into(),
            invoker_uid: "bot-uid".into(),
        });

        let cached = actor
            .open_protocol
            .peer_commands("bot-uid")
            .expect("cached commands");
        assert_eq!(cached.commands.len(), 16);
        assert!(cached.commands.iter().all(|c| c.name.chars().count() <= 24));
        assert!(
            cached
                .commands
                .iter()
                .all(|c| c.args.as_deref().is_none_or(|a| a.chars().count() <= 32))
        );
        assert!(cached.commands.iter().all(|c| c.desc.chars().count() <= 64));

        let Some(SessionEvent::Snapshot { clients, .. }) = events.try_recv().ok() else {
            panic!("expected Snapshot event after commands update");
        };
        let bot = clients.iter().find(|c| c.id == 12).expect("bot row");
        assert!(bot.bot_commands_loaded);
        assert_eq!(bot.bot_commands.len(), 16);
        assert_eq!(bot.bot_command_prefix.as_deref(), Some("!"));

        // 命中本地缓存时 fetch_bot_commands 直接返回 Ok(())，跳过网络请求。
        assert!(actor.fetch_bot_commands(12, "bot-uid").is_ok());
    }

    #[tokio::test]
    async fn flood_error_524_halts_background_probe_and_logs_warning() {
        let mut actor = audio_actor();
        let now = Instant::now();
        actor.open_protocol.on_connected(7, 5, now);
        let mut events = actor.events.subscribe();

        let eff = actor.open_protocol.sync_directory_peers(
            &[(7, "self-uid", 5), (12, "peer-a", 8), (13, "peer-b", 9)],
            now,
        );
        assert_eq!(eff.timers.len(), 1);
        let probe_eff = actor
            .open_protocol
            .on_timer(TimerToken::ProbeNext, now + Duration::from_millis(1500));
        assert_eq!(probe_eff.outbound.len(), 1);

        actor.handle_open_protocol_send_result(
            IDENTITY_PLUGIN,
            Some(12),
            probe_eff.outbound[0].receipt.clone(),
            SendOutcome::Failed { flood: true },
            Some("TeamSpeak server error: flooding (id=524)".into()),
        );

        assert!(actor.open_protocol_flood_halted);
        let drained: Vec<SessionEvent> = std::iter::from_fn(|| events.try_recv().ok()).collect();
        assert!(drained.iter().any(|ev| {
            matches!(
                ev,
                SessionEvent::Log { level, message }
                    if level == "warn" && message.contains("flood control")
            )
        }));

        let after_halt = actor
            .open_protocol
            .on_timer(TimerToken::ProbeNext, now + Duration::from_millis(2400));
        assert!(after_halt.outbound.is_empty());
        assert!(after_halt.timers.is_empty());
    }

    #[tokio::test]
    async fn auto_fetches_bot_commands_on_capability_announce_invalidation_and_rejoin() {
        use tsclient_rs::{Client, ClientOptions};

        tokio::task::LocalSet::new()
            .run_until(async {
                let mut actor = audio_actor();
                let client = Arc::new(
                    Client::new(
                        tsclient_rs::generate_identity_sync(0).unwrap(),
                        "127.0.0.1:9987".into(),
                        "Self".into(),
                        ClientOptions::default(),
                    )
                    .unwrap(),
                );
                actor.client = Some(client);
                actor.self_client_id = Some(7);
                actor.open_protocol.on_connected(7, 5, Instant::now());
                actor.directory.set_snapshot_for_test(
                    Vec::new(),
                    vec![ClientView::from(ClientInfo {
                        id: 12,
                        nickname: "MusicBot".into(),
                        uid: Some("bot-uid".into()),
                        ..client_info(12, 5, "MusicBot")
                    })],
                );
                let mut events = actor.events.subscribe();

                // 1. Peer announces slash-commands capability -> Actor automatically dispatches COMMANDS_PLUGIN list_req.
                let announce_v1 = serde_json::json!({
                    "v": 1,
                    "action": "announce_ack",
                    "client_type": "bot",
                    "app_name": "MusicBot",
                    "app_version": "1.0.0",
                    "capabilities": [CAP_CHAT_SLASH_COMMANDS],
                })
                .to_string();
                actor.handle_open_protocol_command(PluginCommandEvent {
                    name: IDENTITY_PLUGIN.into(),
                    data: announce_v1.clone(),
                    invoker_id: 12,
                    invoker_name: "MusicBot".into(),
                    invoker_uid: "bot-uid".into(),
                });
                let cmd_fetches: Vec<_> = actor
                    .open_protocol_outbound_log
                    .iter()
                    .filter(|(plugin, _, _)| *plugin == COMMANDS_PLUGIN)
                    .collect();
                assert_eq!(cmd_fetches.len(), 1);
                assert_eq!(cmd_fetches[0].1, Some(12));

                // Deduplicate in-flight command fetches for the same bot.
                actor.handle_open_protocol_command(PluginCommandEvent {
                    name: IDENTITY_PLUGIN.into(),
                    data: announce_v1.clone(),
                    invoker_id: 12,
                    invoker_name: "MusicBot".into(),
                    invoker_uid: "bot-uid".into(),
                });
                assert_eq!(
                    actor
                        .open_protocol_outbound_log
                        .iter()
                        .filter(|(plugin, _, _)| *plugin == COMMANDS_PLUGIN)
                        .count(),
                    1
                );

                // Before list_ack arrives, snapshot shows bot_commands_loaded = false.
                let snap_before = std::iter::from_fn(|| events.try_recv().ok())
                    .filter_map(|ev| match ev {
                        SessionEvent::Snapshot { clients, .. } => Some(clients),
                        _ => None,
                    })
                    .last()
                    .expect("snapshot after identity");
                let bot_before = snap_before.iter().find(|c| c.id == 12).unwrap();
                assert!(!bot_before.bot_commands_loaded);
                assert!(bot_before.bot_commands.is_empty());

                // 2. Empty command list response marks bot_commands_loaded = true with empty Vec.
                actor.handle_open_protocol_command(PluginCommandEvent {
                    name: COMMANDS_PLUGIN.into(),
                    data: serde_json::json!({
                        "v": 1,
                        "action": "list_ack",
                        "commands": [],
                    })
                    .to_string(),
                    invoker_id: 12,
                    invoker_name: "MusicBot".into(),
                    invoker_uid: "bot-uid".into(),
                });
                let snap_empty = std::iter::from_fn(|| events.try_recv().ok())
                    .filter_map(|ev| match ev {
                        SessionEvent::Snapshot { clients, .. } => Some(clients),
                        _ => None,
                    })
                    .last()
                    .expect("snapshot after empty list_ack");
                let bot_empty = snap_empty.iter().find(|c| c.id == 12).unwrap();
                assert!(bot_empty.bot_commands_loaded);
                assert!(bot_empty.bot_commands.is_empty());

                // Re-joining while cache is valid does not duplicate fetch.
                actor.open_protocol_peer_joined(12, "bot-uid");
                assert_eq!(
                    actor
                        .open_protocol_outbound_log
                        .iter()
                        .filter(|(plugin, _, _)| *plugin == COMMANDS_PLUGIN)
                        .count(),
                    1
                );

                // 3. Peer announces a version change (invalidating cached peer_commands) -> auto re-fetches!
                let announce_v2 = serde_json::json!({
                    "v": 1,
                    "action": "announce",
                    "client_type": "bot",
                    "app_name": "MusicBot",
                    "app_version": "2.0.0",
                    "capabilities": [CAP_CHAT_SLASH_COMMANDS],
                    "noreply": true,
                })
                .to_string();
                actor.handle_open_protocol_command(PluginCommandEvent {
                    name: IDENTITY_PLUGIN.into(),
                    data: announce_v2,
                    invoker_id: 12,
                    invoker_name: "MusicBot".into(),
                    invoker_uid: "bot-uid".into(),
                });
                assert_eq!(
                    actor
                        .open_protocol_outbound_log
                        .iter()
                        .filter(|(plugin, _, _)| *plugin == COMMANDS_PLUGIN)
                        .count(),
                    2
                );

                // 4. Flood halt blocks subsequent auto command fetches.
                actor.handle_open_protocol_send_result(
                    IDENTITY_PLUGIN,
                    None,
                    SendReceipt::ServerBeacon,
                    SendOutcome::Failed { flood: true },
                    Some("flood".into()),
                );
                assert!(actor.open_protocol_flood_halted);
                actor.handle_open_protocol_command(PluginCommandEvent {
                    name: IDENTITY_PLUGIN.into(),
                    data: serde_json::json!({
                        "v": 1,
                        "action": "announce_ack",
                        "client_type": "bot",
                        "app_name": "BotTwo",
                        "app_version": "1.0.0",
                        "capabilities": [CAP_CHAT_SLASH_COMMANDS],
                    })
                    .to_string(),
                    invoker_id: 13,
                    invoker_name: "BotTwo".into(),
                    invoker_uid: "bot2-uid".into(),
                });
                assert_eq!(
                    actor
                        .open_protocol_outbound_log
                        .iter()
                        .filter(|(plugin, _, _)| *plugin == COMMANDS_PLUGIN)
                        .count(),
                    2
                );
            })
            .await;
    }

    #[tokio::test]
    async fn web_panel_is_pure_on_demand_validates_payload_and_invalidates_on_identity_change() {
        use tsclient_rs::open_protocol::CAP_UI_WEB_PANEL;
        use tsclient_rs::{Client, ClientOptions};

        tokio::task::LocalSet::new()
            .run_until(async {
                let mut actor = audio_actor();
                actor.self_client_id = Some(7);
                actor.open_protocol.on_connected(7, 5, Instant::now());
                actor.directory.set_snapshot_for_test(
                    Vec::new(),
                    vec![ClientView::from(ClientInfo {
                        id: 12,
                        nickname: "MusicBot".into(),
                        uid: Some("bot-uid".into()),
                        ..client_info(12, 5, "MusicBot")
                    })],
                );
                let mut events = actor.events.subscribe();

                // Peer announces ui:web_panel -> Actor must NOT auto-fetch tsclient:panel.
                actor.handle_open_protocol_command(PluginCommandEvent {
                    name: IDENTITY_PLUGIN.into(),
                    data: serde_json::json!({
                        "v": 1,
                        "action": "announce_ack",
                        "client_type": "bot",
                        "app_name": "MusicBot",
                        "app_version": "1.0.0",
                        "capabilities": [CAP_UI_WEB_PANEL],
                    })
                    .to_string(),
                    invoker_id: 12,
                    invoker_name: "MusicBot".into(),
                    invoker_uid: "bot-uid".into(),
                });
                assert_eq!(
                    actor
                        .open_protocol_outbound_log
                        .iter()
                        .filter(|(plugin, _, _)| *plugin == PANEL_PLUGIN)
                        .count(),
                    0
                );

                // Disconnected fetch_web_panel returns NotConnected and rolls back inflight state.
                assert!(matches!(
                    actor.fetch_web_panel(12, "bot-uid"),
                    Err(SessionError::NotConnected)
                ));

                // Connect client and perform on-demand fetch_web_panel.
                let client = Arc::new(
                    Client::new(
                        tsclient_rs::generate_identity_sync(0).unwrap(),
                        "127.0.0.1:9987".into(),
                        "Self".into(),
                        ClientOptions::default(),
                    )
                    .unwrap(),
                );
                actor.client = Some(client);

                assert!(actor.fetch_web_panel(12, "bot-uid").is_ok());
                assert_eq!(
                    actor
                        .open_protocol_outbound_log
                        .iter()
                        .filter(|(plugin, _, _)| *plugin == PANEL_PLUGIN)
                        .count(),
                    1
                );
                // In-flight deduplication prevents duplicate get_req.
                assert!(actor.fetch_web_panel(12, "bot-uid").is_ok());
                assert_eq!(
                    actor
                        .open_protocol_outbound_log
                        .iter()
                        .filter(|(plugin, _, _)| *plugin == PANEL_PLUGIN)
                        .count(),
                    1
                );

                // Invalid / credentialed / non-http panel payloads are dropped.
                for bad_url in [
                    "javascript:alert(1)",
                    "https://user:pass@panel.example.com",
                    "file:///etc/passwd",
                ] {
                    actor.handle_open_protocol_command(PluginCommandEvent {
                        name: PANEL_PLUGIN.into(),
                        data: serde_json::json!({
                            "v": 1,
                            "action": "get_ack",
                            "url": bad_url,
                            "title": "Bad",
                        })
                        .to_string(),
                        invoker_id: 12,
                        invoker_name: "MusicBot".into(),
                        invoker_uid: "bot-uid".into(),
                    });
                }
                assert!(actor.open_protocol.peer_web_panel("bot-uid").is_none());

                // Drain identity snapshot before checking panel update snapshot.
                while events.try_recv().is_ok() {}

                actor.handle_open_protocol_command(PluginCommandEvent {
                    name: PANEL_PLUGIN.into(),
                    data: serde_json::json!({
                        "v": 1,
                        "action": "get_ack",
                        "url": "HTTPS://panel.example.com/music",
                        "title": "TSBot Music",
                    })
                    .to_string(),
                    invoker_id: 12,
                    invoker_name: "MusicBot".into(),
                    invoker_uid: "bot-uid".into(),
                });

                let Some(SessionEvent::Snapshot { clients, .. }) = events.try_recv().ok() else {
                    panic!("expected Snapshot event after web panel update");
                };
                let bot = clients.iter().find(|c| c.id == 12).expect("bot row");
                assert_eq!(
                    bot.web_panel,
                    Some(WebPanelView {
                        url: "https://panel.example.com/music".into(),
                        title: Some("TSBot Music".into()),
                    })
                );

                // Cache hit short-circuits subsequent fetch_web_panel without outbound traffic.
                assert!(actor.fetch_web_panel(12, "bot-uid").is_ok());
                assert_eq!(
                    actor
                        .open_protocol_outbound_log
                        .iter()
                        .filter(|(plugin, _, _)| *plugin == PANEL_PLUGIN)
                        .count(),
                    1
                );

                // Dropping ui:web_panel capability invalidates cached panel in snapshot.
                actor.handle_open_protocol_command(PluginCommandEvent {
                    name: IDENTITY_PLUGIN.into(),
                    data: serde_json::json!({
                        "v": 1,
                        "action": "announce",
                        "client_type": "bot",
                        "app_name": "MusicBot",
                        "app_version": "1.0.1",
                        "capabilities": [],
                        "noreply": true,
                    })
                    .to_string(),
                    invoker_id: 12,
                    invoker_name: "MusicBot".into(),
                    invoker_uid: "bot-uid".into(),
                });
                let Some(SessionEvent::Snapshot { clients, .. }) = events.try_recv().ok() else {
                    panic!("expected Snapshot event after capability removal");
                };
                let bot = clients.iter().find(|c| c.id == 12).expect("bot row");
                assert!(bot.web_panel.is_none());
            })
            .await;
    }
}
