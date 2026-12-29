use super::*;
use crate::actor::test_support::*;

struct SlowImage {
    started: Arc<tokio::sync::Notify>,
    calls: Arc<std::sync::atomic::AtomicUsize>,
}

impl tsclient_rs::LineMiddleware for SlowImage {
    fn wrap(&self, _: tsclient_rs::LineSender) -> tsclient_rs::LineSender {
        let started = Arc::clone(&self.started);
        let calls = Arc::clone(&self.calls);
        Arc::new(
            move |line: tsclient_rs::CommandLine, _opts: tsclient_rs::LineOptions| {
                let started = Arc::clone(&started);
                let calls = Arc::clone(&calls);
                Box::pin(async move {
                    if line.text.starts_with("ftinitdownload ") {
                        calls.fetch_add(1, Ordering::SeqCst);
                        started.notify_one();
                        tokio::time::sleep(Duration::from_millis(300)).await;
                    }
                    Err(tsclient_rs::Error::ServerError {
                        id: "2568".into(),
                        server_message: "denied".into(),
                        extra_message: None,
                        failed_permission_id: None,
                        failed_permission: None,
                    })
                })
            },
        )
    }
}

#[tokio::test]
async fn load_self_avatar_snapshot_command_reads_the_store() {
    const PNG: [u8; 16] = [
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44,
        0x52,
    ];

    tokio::task::LocalSet::new()
        .run_until(async {
            let temp = std::env::temp_dir().join(format!(
                "flspeak-self-avatar-command-{:x}",
                rand::random::<u64>()
            ));
            let _ = std::fs::create_dir_all(&temp);
            let store_path = temp.join("preferences.json");
            crate::media::save_self_avatar_snapshot(&store_path, "default", &PNG).unwrap();

            let mut actor = audio_actor();
            actor.store_path = store_path;
            let (commands, rx) = mpsc::unbounded_channel();
            let task = tokio::task::spawn_local(async move {
                actor.run(rx).await;
            });

            let (reply, result) = oneshot::channel();
            commands
                .send(SessionCommand::LoadSelfAvatarSnapshot {
                    identity_id: None,
                    reply,
                })
                .unwrap();
            assert_eq!(result.await.unwrap().unwrap(), Some(PNG.to_vec()));

            commands.send(SessionCommand::Shutdown).unwrap();
            task.await.unwrap();

            let _ = std::fs::remove_dir_all(&temp);
        })
        .await;
}

#[tokio::test]
async fn avatar_negotiation_keeps_audio_and_controls_responsive() {
    tokio::task::LocalSet::new()
        .run_until(async {
            let started = Arc::new(tokio::sync::Notify::new());
            let calls = Arc::new(std::sync::atomic::AtomicUsize::new(0));
            let client = Client::new(
                tsclient_rs::generateIdentity(0),
                "127.0.0.1:9987".into(),
                "test".into(),
                tsclient_rs::ClientOptions {
                    line_middleware: vec![Box::new(SlowImage {
                        started: Arc::clone(&started),
                        calls: Arc::clone(&calls),
                    })],
                    ..Default::default()
                },
            );
            client.mark_connected();
            let mut actor = audio_actor();
            actor.active_server_id = Some("127.0.0.1:9987".into());
            actor.client = Some(Arc::new(client));
            actor.transfer_target = Some(ServerTarget {
                host: "127.0.0.1".into(),
                port: 9987,
            });
            let (audio, audio_rx) = mpsc::channel(16);
            actor.audio_events = audio_rx;
            let mut events = actor.events.subscribe();
            let (commands, rx) = mpsc::unbounded_channel();
            let task = tokio::task::spawn_local(async move {
                actor.run(rx).await;
            });
            let (reply, result) = oneshot::channel();
            commands
                .send(SessionCommand::FetchAvatar {
                    uid: base64::engine::general_purpose::STANDARD.encode([0u8; 20]),
                    reply,
                })
                .unwrap();
            started.notified().await;
            audio
                .send(AudioEvent::SelfSpeaking { speaking: true })
                .await
                .unwrap();
            assert!(matches!(
                tokio::time::timeout(Duration::from_millis(100), events.recv())
                    .await
                    .unwrap()
                    .unwrap(),
                SessionEvent::SelfSpeaking { speaking: true }
            ));
            let (reply, control) = oneshot::channel();
            commands
                .send(SessionCommand::SetPttMode {
                    enabled: true,
                    reply,
                })
                .unwrap();
            tokio::time::timeout(Duration::from_millis(100), control)
                .await
                .unwrap()
                .unwrap()
                .unwrap();
            // 控制命令优先抢占正在进行的图片协商，Rust 在 500ms 后自动重试直至收到服务端 2568 负缓存响应。
            assert_eq!(result.await.unwrap().unwrap(), None);
            assert_eq!(calls.load(Ordering::SeqCst), 2);
            let (reply, muted) = oneshot::channel();
            commands
                .send(SessionCommand::SetMuted { muted: true, reply })
                .unwrap();
            tokio::time::timeout(Duration::from_secs(1), muted)
                .await
                .unwrap()
                .unwrap()
                .unwrap();
            let (reply, result) = oneshot::channel();
            commands
                .send(SessionCommand::FetchAvatar {
                    uid: base64::engine::general_purpose::STANDARD.encode([1u8; 20]),
                    reply,
                })
                .unwrap();
            started.notified().await;
            commands.send(SessionCommand::Shutdown).unwrap();
            assert!(matches!(
                tokio::time::timeout(Duration::from_millis(100), result)
                    .await
                    .unwrap()
                    .unwrap(),
                Err(SessionError::NotConnected)
            ));
            task.await.unwrap();
        })
        .await;
}

#[test]
fn invalidate_handlers_resets_open_protocol_caches_and_cooldowns() {
    let mut actor = audio_actor();
    let now = Instant::now();
    actor.open_protocol.on_connected(7, 5, now);
    actor.handle_open_protocol_command(PluginCommandEvent {
        name: tsclient_rs::open_protocol::IDENTITY_PLUGIN.into(),
        data: r#"{"v":1,"action":"announce_ack","client_type":"bot","app_name":"Bot","app_version":"1.0","capabilities":["chat:slash_commands","ui:web_panel"]}"#.into(),
        invoker_id: 12,
        invoker_name: "Bot".into(),
        invoker_uid: "bot-uid".into(),
    });
    actor.handle_open_protocol_command(PluginCommandEvent {
        name: tsclient_rs::open_protocol::COMMANDS_PLUGIN.into(),
        data: r#"{"v":1,"action":"list_ack","command_prefix":"!","commands":[{"name":"replay","desc":"Replay"}]}"#.into(),
        invoker_id: 12,
        invoker_name: "Bot".into(),
        invoker_uid: "bot-uid".into(),
    });
    actor.handle_open_protocol_command(PluginCommandEvent {
        name: tsclient_rs::open_protocol::PANEL_PLUGIN.into(),
        data: r#"{"v":1,"action":"get_ack","url":"https://panel.example.com","title":"Bot Panel"}"#
            .into(),
        invoker_id: 12,
        invoker_name: "Bot".into(),
        invoker_uid: "bot-uid".into(),
    });
    assert!(actor.open_protocol.peer_identity("bot-uid").is_some());
    assert!(actor.open_protocol.peer_commands("bot-uid").is_some());
    assert!(actor.open_protocol.peer_web_panel("bot-uid").is_some());

    let prev_epoch = actor.connection_epoch;
    actor.invalidate_handlers();

    assert!(actor.open_protocol.peer_identity("bot-uid").is_none());
    assert!(actor.open_protocol.peer_commands("bot-uid").is_none());
    assert!(actor.open_protocol.peer_web_panel("bot-uid").is_none());
    assert!(actor.open_protocol.self_client_id().is_none());
    assert_eq!(actor.open_protocol.self_channel_id(), 0);
    assert_eq!(actor.connection_epoch, prev_epoch + 1);
    assert!(actor.directory.channel_list_allowed().is_none());
    assert!(actor.directory.client_list_allowed().is_none());
    assert!(!actor.directory.subscribed_all_channels());
    assert!(actor.directory.self_server_groups().is_empty());
}

#[tokio::test]
async fn dynamic_reset_triggers_clear_permission_flags() {
    let mut actor = audio_actor();
    actor.self_client_id = Some(7);
    actor.self_channel_id = 5;
    actor.directory.set_self_server_groups(&[6]);

    // 1. 切换频道重置权限标志。
    actor.directory.set_channel_list_allowed(false);
    actor.directory.set_client_list_allowed(false);
    actor.on_self_moved(9).await;
    assert_eq!(actor.directory.channel_list_allowed(), None);
    assert_eq!(actor.directory.client_list_allowed(), None);

    // 2. ClientUpdated 服务器组不变时不重置；变化时重置（顺序不同但集合相同也不重置）。
    actor.directory.set_channel_list_allowed(false);
    actor.directory.set_client_list_allowed(false);
    actor.directory.set_self_server_groups(&[6, 8]);
    actor
        .handle_signal(SessionSignal::ClientUpdated {
            epoch: actor.connection_epoch,
            event: Box::new(tsclient_rs::ClientUpdatedEvent {
                id: 7,
                changes: tsclient_rs::ClientChanges {
                    server_groups: tsclient_rs::Patch::Set(vec![8, 6]),
                    ..Default::default()
                },
                current: None,
                invoker_id: 0,
                invoker_name: String::new(),
                invoker_uid: String::new(),
            }),
        })
        .await;
    assert_eq!(actor.directory.channel_list_allowed(), Some(false));

    actor
        .handle_signal(SessionSignal::ClientUpdated {
            epoch: actor.connection_epoch,
            event: Box::new(tsclient_rs::ClientUpdatedEvent {
                id: 7,
                changes: tsclient_rs::ClientChanges {
                    server_groups: tsclient_rs::Patch::Set(vec![6, 7, 8]),
                    ..Default::default()
                },
                current: None,
                invoker_id: 0,
                invoker_name: String::new(),
                invoker_uid: String::new(),
            }),
        })
        .await;
    assert_eq!(actor.directory.channel_list_allowed(), None);
    assert_eq!(actor.directory.client_list_allowed(), None);

    // 3. ViewStore 快照检测到自身 server_groups 变化时也重置。
    actor.directory.set_channel_list_allowed(false);
    actor.directory.set_client_list_allowed(false);
    actor.handle_view_snapshot(
        Vec::new(),
        vec![ClientInfo {
            server_groups: Some(vec![6]),
            ..client_info(7, 9, "Self")
        }],
    );
    assert_eq!(actor.directory.channel_list_allowed(), None);
    assert_eq!(actor.directory.client_list_allowed(), None);

    // 4. RequestSnapshot 命令重置权限标志。
    actor.directory.set_channel_list_allowed(false);
    actor.directory.set_client_list_allowed(false);
    let (reply, rx) = oneshot::channel();
    assert!(
        actor
            .handle(SessionCommand::RequestSnapshot { reply })
            .await
    );
    assert!(rx.await.unwrap().is_ok());
    assert_eq!(actor.directory.channel_list_allowed(), None);
    assert_eq!(actor.directory.client_list_allowed(), None);
}

#[tokio::test]
async fn channel_kick_keeps_connection_alive_while_server_kick_and_ban_stop_reconnect() {
    tokio::task::LocalSet::new()
        .run_until(async {
            let client = Arc::new(Client::new(
                tsclient_rs::generateIdentity(0),
                "127.0.0.1:9987".into(),
                "Self".into(),
                tsclient_rs::ClientOptions::default(),
            ));
            client.mark_connected();
            let mut actor = audio_actor();
            actor.client = Some(Arc::clone(&client));
            actor.self_client_id = Some(1);
            actor.self_channel_id = 5;
            actor.reconnect.on_connected("127.0.0.1:9987", "Self");
            let mut events = actor.events.subscribe();

            // 1. 频道踢（reason_id = 4）：只发 KickKind::Channel 通知，连接保持 Connected 且自动重连开关不变。
            let epoch = actor.connection_epoch;
            actor
                .handle_signal(SessionSignal::Kicked {
                    epoch,
                    event: tsclient_rs::KickedEvent {
                        reason_id: 4,
                        reason_msg: "moved out".into(),
                        invoker_id: 2,
                        invoker_name: "Admin".into(),
                        invoker_uid: "admin-uid".into(),
                        ban_duration_ms: None,
                    },
                })
                .await;
            assert!(actor.client.is_some());
            assert_eq!(actor.connection_epoch, epoch);
            assert!(matches!(actor.state, SessionState::Connected { .. }));
            assert!(actor.reconnect.can_schedule_reconnect(true));
            let channel_kicks: Vec<_> = std::iter::from_fn(|| events.try_recv().ok())
                .filter_map(|ev| match ev {
                    SessionEvent::Kicked {
                        kind,
                        invoker_name,
                        reason,
                        ban_duration_ms,
                    } => Some((kind, invoker_name, reason, ban_duration_ms)),
                    _ => None,
                })
                .collect();
            assert_eq!(
                channel_kicks,
                vec![(
                    crate::KickKind::Channel,
                    "Admin".to_string(),
                    "moved out".to_string(),
                    None
                )]
            );

            // 2. 服务器封禁（reason_id = 6）：停用自动重连、拆断连接、发 KickKind::Ban，并屏蔽同代次迟到 Disconnected。
            actor
                .handle_signal(SessionSignal::Kicked {
                    epoch,
                    event: tsclient_rs::KickedEvent {
                        reason_id: 6,
                        reason_msg: "spam".into(),
                        invoker_id: 2,
                        invoker_name: "Mod".into(),
                        invoker_uid: "mod-uid".into(),
                        ban_duration_ms: Some(60_000),
                    },
                })
                .await;
            assert!(actor.client.is_none());
            assert!(matches!(actor.state, SessionState::Disconnected));
            assert!(actor.connection_epoch > epoch);
            assert!(!actor.reconnect.can_schedule_reconnect(true));

            // 紧随其后携带旧 epoch 的 Disconnected 必须被静默忽略，不重复发事件。
            actor
                .handle_signal(SessionSignal::Disconnected {
                    epoch,
                    message: "banned".into(),
                    removed: Some(tsclient_rs::RemovedError {
                        reason_id: 6,
                        reason_msg: "spam".into(),
                        invoker_name: "Mod".into(),
                        ban_duration_ms: Some(60_000),
                    }),
                    banned_connect: None,
                    should_retry: false,
                })
                .await;

            let kicks: Vec<_> = std::iter::from_fn(|| events.try_recv().ok())
                .filter_map(|ev| match ev {
                    SessionEvent::Kicked {
                        kind,
                        invoker_name,
                        reason,
                        ban_duration_ms,
                    } => Some((kind, invoker_name, reason, ban_duration_ms)),
                    _ => None,
                })
                .collect();
            assert_eq!(
                kicks,
                vec![(
                    crate::KickKind::Ban,
                    "Mod".to_string(),
                    "spam".to_string(),
                    Some(60_000)
                )]
            );

            // 3. 若 Disconnected(RemovedError reason_id=5) 先到达，同样拆断连接、停用自动重连并发 KickKind::Server。
            let client2 = Arc::new(Client::new(
                tsclient_rs::generateIdentity(0),
                "127.0.0.1:9987".into(),
                "Self".into(),
                tsclient_rs::ClientOptions::default(),
            ));
            client2.mark_connected();
            actor.client = Some(client2);
            actor.reconnect.begin_manual_connect("127.0.0.1:9987");
            actor.reconnect.on_connected("127.0.0.1:9987", "Self");
            actor.state = SessionState::Connected {
                client_id: 1,
                channel_id: 5,
                screen_share_supported: false,
            };
            let epoch2 = actor.connection_epoch;
            actor
                .handle_signal(SessionSignal::Disconnected {
                    epoch: epoch2,
                    message: "kicked".into(),
                    removed: Some(tsclient_rs::RemovedError {
                        reason_id: 5,
                        reason_msg: "bye".into(),
                        invoker_name: "Owner".into(),
                        ban_duration_ms: None,
                    }),
                    banned_connect: None,
                    should_retry: false,
                })
                .await;
            assert!(actor.client.is_none());
            assert!(matches!(actor.state, SessionState::Disconnected));
            assert!(!actor.reconnect.can_schedule_reconnect(true));
            let kicks2: Vec<_> = std::iter::from_fn(|| events.try_recv().ok())
                .filter_map(|ev| match ev {
                    SessionEvent::Kicked {
                        kind,
                        invoker_name,
                        reason,
                        ban_duration_ms,
                    } => Some((kind, invoker_name, reason, ban_duration_ms)),
                    _ => None,
                })
                .collect();
            assert_eq!(
                kicks2,
                vec![(
                    crate::KickKind::Server,
                    "Owner".to_string(),
                    "bye".to_string(),
                    None
                )]
            );

            // 4. 永久协议错误（should_retry=false）立即停用自动重连并上报 Denied 提示，不进入 Reconnecting。
            let client3 = Arc::new(Client::new(
                tsclient_rs::generateIdentity(0),
                "127.0.0.1:9987".into(),
                "Self".into(),
                tsclient_rs::ClientOptions::default(),
            ));
            client3.mark_connected();
            actor.client = Some(client3);
            actor.reconnect.begin_manual_connect("127.0.0.1:9987");
            actor.reconnect.on_connected("127.0.0.1:9987", "Self");
            actor.state = SessionState::Connected {
                client_id: 1,
                channel_id: 5,
                screen_share_supported: false,
            };
            let epoch3 = actor.connection_epoch;
            actor
                .handle_signal(SessionSignal::Disconnected {
                    epoch: epoch3,
                    message: "invalid server password".into(),
                    removed: None,
                    banned_connect: None,
                    should_retry: false,
                })
                .await;
            assert!(actor.client.is_none());
            assert!(matches!(actor.state, SessionState::Disconnected));
            assert!(!actor.reconnect.can_schedule_reconnect(true));
            let failed_msgs: Vec<String> = std::iter::from_fn(|| events.try_recv().ok())
                .filter_map(|ev| match ev {
                    SessionEvent::Failed { message } => Some(message),
                    _ => None,
                })
                .collect();
            assert!(
                failed_msgs
                    .iter()
                    .any(|m| m == crate::notices::SESSION_CONNECT_DENIED)
            );
        })
        .await;
}

struct SlowDirectory(Arc<tokio::sync::Notify>);

impl tsclient_rs::LineMiddleware for SlowDirectory {
    fn wrap(&self, _: tsclient_rs::LineSender) -> tsclient_rs::LineSender {
        let started = Arc::clone(&self.0);
        Arc::new(
            move |line: tsclient_rs::CommandLine, _opts: tsclient_rs::LineOptions| {
                let started = Arc::clone(&started);
                Box::pin(async move {
                    if line.text.starts_with("channellist") {
                        started.notify_one();
                        tokio::time::sleep(Duration::from_millis(250)).await;
                    }
                    Err(tsclient_rs::Error::ServerError {
                        id: "2568".into(),
                        server_message: "denied".into(),
                        extra_message: None,
                        failed_permission_id: None,
                        failed_permission: None,
                    })
                })
            },
        )
    }
}

#[tokio::test]
async fn outbound_voice_is_not_blocked_by_slow_actor_commands() {
    tokio::task::LocalSet::new()
        .run_until(async {
            let started = Arc::new(tokio::sync::Notify::new());
            let client = Client::new(
                tsclient_rs::generateIdentity(0),
                "127.0.0.1:9987".into(),
                "test".into(),
                tsclient_rs::ClientOptions {
                    line_middleware: vec![Box::new(SlowDirectory(Arc::clone(&started)))],
                    ..Default::default()
                },
            );
            client.mark_connected();
            let mut actor = audio_actor();
            actor.active_server_id = Some("127.0.0.1:9987".into());
            actor.client = Some(Arc::new(client));
            actor.state = SessionState::Connected {
                client_id: 1,
                channel_id: 1,
                screen_share_supported: false,
            };
            actor.self_channel_id = 1;
            actor.capture_active = true;
            // 容量为 1：若 audio_events 在慢命令期间不被消费，连续发送 4 个包必然超时阻塞。
            let (audio, audio_rx) = mpsc::channel(1);
            actor.audio_events = audio_rx;
            let (commands, rx) = mpsc::unbounded_channel();
            let task = tokio::task::spawn_local(async move {
                actor.run(rx).await;
            });

            let (reply, mut list_rx) = oneshot::channel();
            commands
                .send(SessionCommand::ListChannels { reply })
                .unwrap();
            started.notified().await;

            for _ in 0..4 {
                tokio::time::timeout(
                    Duration::from_millis(50),
                    audio.send(AudioEvent::Outbound {
                        codec: VOICE_CODEC,
                        data: vec![1, 2, 3, 4],
                        produced_at: Instant::now(),
                    }),
                )
                .await
                .expect("sending audio packets should not be blocked by a slow command")
                .unwrap();
            }
            // 此时 ListChannels 仍在阻塞中，证明音频发包真正绕开了慢等待。
            assert!(matches!(
                list_rx.try_recv(),
                Err(oneshot::error::TryRecvError::Empty)
            ));

            commands.send(SessionCommand::Shutdown).unwrap();
            task.await.unwrap();
        })
        .await;
}

#[tokio::test]
async fn recent_messages_ring_buffer_assigns_seq_and_preserves_live_history_across_reconnect() {
    let dir = std::env::temp_dir().join(format!(
        "flspeak-recent-messages-test-{}",
        rand::random::<u64>()
    ));
    tokio::fs::create_dir_all(&dir).await.unwrap();

    let mut actor = audio_actor();
    actor.store_path = dir.join("preferences.json");
    actor.active_server_id = Some("srv.example.com:9987".into());
    actor.self_client_id = Some(1);
    actor.self_uid = Some("self-uid".into());
    actor.self_channel_id = 5;
    actor.network_monitor = Some(crate::network::NetworkMonitor::new());
    let mut events = actor.events.subscribe();

    let history_path = crate::store::history_path(&actor.store_path);
    crate::store::append_history(
        &history_path,
        "srv.example.com:9987",
        &TextMessageView {
            seq: 0,
            history_cursor: 0,
            from: "Peer".into(),
            from_uid: "peer-uid".into(),
            from_id: 2,
            message: "from disk".into(),
            target_mode: 2,
            target_id: 5,
            peer_uid: String::new(),
            from_self: false,
            at: 10,
        },
    )
    .await
    .unwrap();

    actor.emit_history(false).await;
    match events.recv().await.unwrap() {
        SessionEvent::History { messages, .. } => {
            assert_eq!(messages.len(), 1);
            assert_eq!(messages[0].seq, 0);
            assert_eq!(messages[0].message, "from disk");
        }
        other => panic!("expected History event, got {other:?}"),
    }

    let profile = ServerProfile {
        id: "srv.example.com:9987".into(),
        label: "Test".into(),
        host: "srv.example.com".into(),
        port: 9987,
        ..ServerProfile::default()
    };
    let mut welcome = Actor::build_welcome_message(&profile, "Welcome!", 20).unwrap();
    welcome.seq = actor.alloc_message_seq();
    actor.push_recent_message(welcome.clone());
    actor.emit(SessionEvent::TextMessage(welcome));
    match events.recv().await.unwrap() {
        SessionEvent::TextMessage(msg) => {
            assert_eq!(msg.seq, 1);
            assert_eq!(msg.message, "Welcome!");
        }
        other => panic!("expected welcome TextMessage, got {other:?}"),
    }

    actor
        .handle_signal(SessionSignal::TextMessage {
            epoch: actor.connection_epoch,
            message: TextMessageView {
                seq: 0,
                history_cursor: 0,
                from: "Peer".into(),
                from_uid: "peer-uid".into(),
                from_id: 2,
                message: "live msg".into(),
                target_mode: 2,
                target_id: 0,
                peer_uid: String::new(),
                from_self: false,
                at: 30,
            },
        })
        .await;
    match events.recv().await.unwrap() {
        SessionEvent::TextMessage(msg) => {
            assert_eq!(msg.seq, 2);
            assert_eq!(msg.target_id, 5);
        }
        other => panic!("expected live TextMessage, got {other:?}"),
    }

    let snap = actor.build_hydration_snapshot();
    assert_eq!(
        snap.active_server_id.as_deref(),
        Some("srv.example.com:9987")
    );
    assert_eq!(snap.latest_message_seq, 2);
    assert_eq!(snap.messages.len(), 3);
    assert_eq!(snap.messages[0].seq, 0);
    assert_eq!(snap.messages[1].seq, 1);
    assert_eq!(snap.messages[2].seq, 2);
    assert!(snap.network.is_some());

    // 模拟允许自动重连的断线：保留 active_server_id 与 recent_messages，同时清空 network_monitor。
    let client = Arc::new(Client::new(
        tsclient_rs::generateIdentity(0),
        "127.0.0.1:9987".into(),
        "Self".into(),
        tsclient_rs::ClientOptions::default(),
    ));
    client.mark_connected();
    actor.client = Some(client);
    actor.reconnect.begin_manual_connect("srv.example.com:9987");
    actor.reconnect.on_connected("srv.example.com:9987", "Self");
    actor
        .on_connection_lost(
            crate::notices::SESSION_CONNECTION_LOST,
            "dropped".into(),
            true,
        )
        .await;
    assert!(matches!(actor.state, SessionState::Reconnecting { .. }));
    assert_eq!(
        actor.active_server_id.as_deref(),
        Some("srv.example.com:9987")
    );
    assert!(actor.network_monitor.is_none());

    let reconnecting_snap = actor.build_hydration_snapshot();
    assert_eq!(
        reconnecting_snap.active_server_id.as_deref(),
        Some("srv.example.com:9987")
    );
    assert_eq!(reconnecting_snap.messages.len(), 3);
    assert!(reconnecting_snap.network.is_none());

    // 重连恢复后 emit_history(true) 直接重放内存缓冲，保留欢迎语和实时 seq。
    actor.emit_history(true).await;
    while let Ok(ev) = events.try_recv() {
        if let SessionEvent::History { messages, .. } = ev {
            assert_eq!(messages.len(), 3);
            assert_eq!(messages[0].seq, 0);
            assert_eq!(messages[1].seq, 1);
            assert_eq!(messages[2].seq, 2);
            break;
        }
    }

    // 超出 HISTORY_LIMIT 时从队头淘汰旧消息。
    for idx in 0..(crate::HISTORY_LIMIT + 10) {
        let seq = actor.alloc_message_seq();
        actor.push_recent_message(TextMessageView {
            seq,
            history_cursor: 0,
            from: "Peer".into(),
            from_uid: "peer-uid".into(),
            from_id: 2,
            message: format!("msg-{idx}"),
            target_mode: 2,
            target_id: 5,
            peer_uid: String::new(),
            from_self: false,
            at: 100 + idx as u64,
        });
    }
    let capped_snap = actor.build_hydration_snapshot();
    assert_eq!(capped_snap.messages.len(), crate::HISTORY_LIMIT);
    assert_eq!(capped_snap.messages[0].message, "msg-10");
    assert_eq!(
        capped_snap.latest_message_seq,
        2 + (crate::HISTORY_LIMIT + 10) as u64
    );

    // 显式 disconnect 清空 active_server_id 与 recent_messages，但保持 next_message_seq 单调递增。
    actor.disconnect().await.unwrap();
    let disconnected_snap = actor.build_hydration_snapshot();
    assert!(matches!(
        disconnected_snap.state,
        SessionState::Disconnected
    ));
    assert!(disconnected_snap.active_server_id.is_none());
    assert!(disconnected_snap.messages.is_empty());
    assert_eq!(
        disconnected_snap.latest_message_seq,
        capped_snap.latest_message_seq
    );

    let _ = tokio::fs::remove_dir_all(&dir).await;
}

#[tokio::test]
async fn connection_loss_without_reconnect_and_server_removal_clear_active_server_and_monitor() {
    let mut actor = audio_actor();
    for allow_reconnect in [false, true] {
        let client = Arc::new(Client::new(
            tsclient_rs::generateIdentity(0),
            "127.0.0.1:9987".into(),
            "Self".into(),
            tsclient_rs::ClientOptions::default(),
        ));
        client.mark_connected();
        actor.client = Some(client);
        actor.state = SessionState::Connected {
            client_id: 1,
            channel_id: 5,
            screen_share_supported: false,
        };
        actor.active_server_id = Some("srv.example.com:9987".into());
        actor.network_monitor = Some(crate::network::NetworkMonitor::new());
        actor.reconnect.begin_manual_connect("srv.example.com:9987");
        actor.reconnect.on_connected("srv.example.com:9987", "Self");

        if allow_reconnect {
            actor
                .on_removed_from_server(
                    crate::KickKind::Server,
                    "Admin".into(),
                    "bye".into(),
                    None,
                    "removed".into(),
                )
                .await;
        } else {
            actor
                .on_connection_lost(
                    crate::notices::SESSION_CONNECT_DENIED,
                    "denied".into(),
                    false,
                )
                .await;
        }
        assert!(matches!(actor.state, SessionState::Disconnected));
        assert!(actor.active_server_id.is_none());
        assert!(actor.network_monitor.is_none());
    }
}

#[test]
fn active_transfer_guard_tracks_in_flight_count_across_drop() {
    let mut actor = audio_actor();
    assert_eq!(actor.build_hydration_snapshot().active_transfer_count, 0);
    {
        let _guard1 =
            crate::actor::transfers::enter_active_transfer_for_test(&actor.active_transfers);
        let _guard2 =
            crate::actor::transfers::enter_active_transfer_for_test(&actor.active_transfers);
        assert_eq!(actor.build_hydration_snapshot().active_transfer_count, 2);
    }
    assert_eq!(actor.build_hydration_snapshot().active_transfer_count, 0);
    actor.network_monitor = Some(crate::network::NetworkMonitor::new());
    actor.invalidate_handlers();
    assert!(actor.network_monitor.is_none());
}

#[tokio::test]
async fn actor_clear_history_works_connected_and_disconnected_and_emits_empty_history() {
    let dir = std::env::temp_dir().join(format!(
        "flspeak-actor-clear-history-{}",
        rand::random::<u64>()
    ));
    tokio::fs::create_dir_all(&dir).await.unwrap();
    let mut actor = audio_actor();
    actor.store_path = dir.join("preferences.json");
    actor.active_server_id = Some("srv.example.com:9987".into());
    actor.self_channel_id = 5;
    let mut events = actor.events.subscribe();

    actor
        .handle_signal(SessionSignal::TextMessage {
            epoch: actor.connection_epoch,
            message: TextMessageView {
                seq: 0,
                history_cursor: 0,
                from: "Peer".into(),
                from_uid: "peer-uid".into(),
                from_id: 2,
                message: "hello".into(),
                target_mode: 2,
                target_id: 5,
                peer_uid: String::new(),
                from_self: false,
                at: 100,
            },
        })
        .await;
    let _ = events.recv().await.unwrap();
    let page = actor
        .load_history_page(Some(2), Some(5), None, None, 10)
        .await
        .unwrap();
    assert_eq!(page.messages.len(), 1);
    assert!(page.messages[0].history_cursor > 0);

    // Clear while connected clears memory + shards and emits empty History.
    actor.clear_history().await.unwrap();
    assert!(actor.recent_messages.is_empty());
    assert!(!actor.has_more_history);
    assert!(actor.oldest_history_cursor.is_none());
    assert!(matches!(
        events.recv().await.unwrap(),
        SessionEvent::History {
            messages,
            has_more: false,
            oldest_cursor: None,
        } if messages.is_empty()
    ));

    // Clear while disconnected also succeeds.
    actor.active_server_id = None;
    actor.clear_history().await.unwrap();
    let _ = tokio::fs::remove_dir_all(&dir).await;
}

#[tokio::test]
async fn actor_clear_media_cache_removes_rebuildable_dirs_and_preserves_persistent_files() {
    let dir = std::env::temp_dir().join(format!(
        "flspeak-actor-clear-media-cache-{}",
        rand::random::<u64>()
    ));
    let cache_root = dir.join("cache");
    let data_root = dir.join("data");
    tokio::fs::create_dir_all(&cache_root).await.unwrap();
    tokio::fs::create_dir_all(&data_root).await.unwrap();
    let store_path = data_root.join("preferences.json");
    tokio::fs::write(&store_path, b"{}").await.unwrap();
    crate::media::configure_cache_root(data_root.clone(), cache_root.clone());

    for cache_dir in [
        "avatars",
        "channel-icons",
        "channel-images",
        "remote-images",
    ] {
        let path = cache_root.join(cache_dir);
        tokio::fs::create_dir_all(&path).await.unwrap();
        tokio::fs::write(path.join("sample.bin"), b"data")
            .await
            .unwrap();
    }
    for persist_dir in [
        "server-icons",
        "logs",
        "history",
        "identities",
        "identity-avatars",
    ] {
        let path = data_root.join(persist_dir);
        tokio::fs::create_dir_all(&path).await.unwrap();
        tokio::fs::write(path.join("keep.txt"), b"keep")
            .await
            .unwrap();
    }
    let default_avatar = data_root.join("identity-avatars").join("default.bin");
    tokio::fs::write(&default_avatar, b"self").await.unwrap();
    let default_key = data_root.join("identities").join("default.key");
    tokio::fs::write(&default_key, b"key").await.unwrap();

    let mut actor = audio_actor();
    actor.store_path = store_path.clone();
    actor.media.clear_media_cache(&store_path).await.unwrap();

    for cache_dir in [
        "avatars",
        "channel-icons",
        "channel-images",
        "remote-images",
    ] {
        assert!(!cache_root.join(cache_dir).exists());
    }
    for persist_dir in [
        "server-icons",
        "logs",
        "history",
        "identities",
        "identity-avatars",
    ] {
        assert!(data_root.join(persist_dir).join("keep.txt").exists());
    }
    assert!(store_path.exists());
    assert!(default_avatar.exists());
    assert!(default_key.exists());

    let _ = tokio::fs::remove_dir_all(&dir).await;
}

#[tokio::test]
async fn server_query_clients_hidden_by_default_hot_toggle_and_active_events_preserved() {
    use audio::cues::SoundCueKind;
    use tsclient_rs::open_protocol::{IDENTITY_PLUGIN, TimerToken};

    fn channel_row(id: u64, name: &str) -> ChannelView {
        ChannelView {
            icon_id: None,
            id,
            parent_id: 0,
            order: Some(0),
            name: name.into(),
            description: String::new(),
            max_clients: None,
            max_clients_limited: None,
            password_protected: None,
        }
    }

    fn voice_client(id: i32, uid: &str, channel_id: u64, nick: &str) -> ClientView {
        ClientView {
            id,
            uid: uid.into(),
            nickname: nick.into(),
            channel_id,
            is_server_query: false,
            ..ClientView::default()
        }
    }

    fn query_client(id: i32, uid: &str, channel_id: u64, nick: &str) -> ClientView {
        ClientView {
            id,
            uid: uid.into(),
            nickname: nick.into(),
            channel_id,
            is_server_query: true,
            ..ClientView::default()
        }
    }

    let mut actor = audio_actor();
    actor.self_client_id = Some(1);
    actor.self_channel_id = 5;
    let fake_client = Arc::new(Client::new(
        tsclient_rs::generateIdentity(0),
        "127.0.0.1:9987".into(),
        "Self".into(),
        tsclient_rs::ClientOptions::default(),
    ));
    fake_client.mark_connected();
    actor.client = Some(fake_client);
    actor.open_protocol.on_connected(1, 5, Instant::now());
    actor
        .set_member_audio("query-uid".into(), 50, true, false)
        .unwrap();
    actor
        .set_member_audio("alice-uid".into(), 30, false, false)
        .unwrap();

    let mut events = actor.events.subscribe();
    let ch5 = channel_row(5, "Main");
    let ch9 = channel_row(9, "Side");

    let mut initial_query = query_client(20, "query-uid", 5, "serveradmin");
    initial_query.is_priority_speaker = Some(true);
    let mut initial_voice = voice_client(2, "alice-uid", 5, "Alice");
    initial_voice.is_priority_speaker = Some(true);

    // 1. Default hidden: initial snapshot & hydration exclude Query; full directory keeps it;
    //    side-flows (member audio override, priority speaker, OpenProtocol) skip Query.
    let mut initial_clients = vec![
        voice_client(1, "self-uid", 5, "Self"),
        initial_voice.clone(),
        initial_query.clone(),
    ];
    actor.enrich_clients(&mut initial_clients);
    actor.commit_snapshot(vec![ch5.clone(), ch9.clone()], initial_clients, true);
    let drained: Vec<SessionEvent> = std::iter::from_fn(|| events.try_recv().ok()).collect();
    let snap_clients = drained
        .iter()
        .find_map(|ev| match ev {
            SessionEvent::Snapshot { clients, .. } => Some(clients),
            _ => None,
        })
        .expect("initial snapshot emitted");
    assert_eq!(
        snap_clients.iter().map(|c| c.id).collect::<Vec<_>>(),
        vec![1, 2]
    );
    assert_eq!(actor.directory.snapshot_slices().1.len(), 3);
    assert!(
        actor
            .build_hydration_snapshot()
            .clients
            .iter()
            .all(|c| !c.is_server_query)
    );
    assert_eq!(actor.last_priority_speakers, vec![2]);
    assert_eq!(
        actor
            .last_member_audio_map
            .iter()
            .map(|(id, _)| *id)
            .collect::<Vec<_>>(),
        vec![2]
    );
    assert!(actor.played_cues.is_empty());

    // 2. While hidden: Query join/move/update/leave produce zero UI events and zero channel cues.
    actor
        .handle_signal(SessionSignal::ClientJoined {
            epoch: 0,
            client: query_client(21, "query-2", 5, "Probe"),
            avatar_hash: None,
        })
        .await;
    actor
        .handle_signal(SessionSignal::ClientMoved {
            epoch: 0,
            id: 21,
            channel_id: 9,
        })
        .await;
    actor
        .handle_signal(SessionSignal::ClientMoved {
            epoch: 0,
            id: 21,
            channel_id: 5,
        })
        .await;
    actor
        .handle_signal(SessionSignal::ClientUpdated {
            epoch: 0,
            event: Box::new(tsclient_rs::ClientUpdatedEvent {
                id: 21,
                changes: tsclient_rs::ClientChanges {
                    nickname: Some("ProbeRenamed".into()),
                    r#type: None,
                    ..Default::default()
                },
                invoker_id: 0,
                invoker_name: String::new(),
                invoker_uid: String::new(),
                current: Some(tsclient_rs::ClientInfo {
                    id: 21,
                    nickname: "ProbeRenamed".into(),
                    r#type: 0,
                    channel_id: 5,
                    uid: Some("query-2".into()),
                    ..Default::default()
                }),
            }),
        })
        .await;
    assert!(
        actor
            .directory
            .known_client_row(21)
            .unwrap()
            .is_server_query
    );
    actor
        .handle_signal(SessionSignal::ClientLeft {
            epoch: 0,
            id: 21,
            previous_is_server_query: Some(true),
        })
        .await;
    // Unknown Query leave using ev.previous fallback also emits no UI ClientLeft.
    actor
        .handle_signal(SessionSignal::ClientLeft {
            epoch: 0,
            id: 99,
            previous_is_server_query: Some(true),
        })
        .await;
    assert!(events.try_recv().is_err());
    assert!(actor.played_cues.is_empty());

    // OpenProtocol must not actively probe Query peers; passive PluginCommand still works.
    let probe_eff = actor.open_protocol.on_timer(
        TimerToken::ProbeNext,
        Instant::now() + Duration::from_secs(10),
    );
    assert!(
        probe_eff
            .outbound
            .iter()
            .all(|cmd| cmd.target_id != Some(20) && cmd.target_id != Some(21))
    );
    actor.handle_open_protocol_command(tsclient_rs::PluginCommandEvent {
        name: IDENTITY_PLUGIN.into(),
        data: r#"{"v":1,"action":"announce","client_type":"bot","app_name":"QueryBot","app_version":"1.0","noreply":true}"#.into(),
        invoker_id: 20,
        invoker_name: "serveradmin".into(),
        invoker_uid: "query-uid".into(),
    });
    assert!(actor.open_protocol.peer_identity("query-uid").is_some());
    // Hidden Query metadata change must not wake the UI with a redundant snapshot.
    assert!(events.try_recv().is_err());

    // 3. Reusing a Query clid for a regular voice client must NOT inherit is_server_query.
    actor
        .handle_signal(SessionSignal::ClientJoined {
            epoch: 0,
            client: voice_client(20, "bob-uid", 5, "Bob"),
            avatar_hash: None,
        })
        .await;
    let reused_event = events.try_recv().expect("reused clid voice join emitted");
    assert!(matches!(
        reused_event,
        SessionEvent::ClientJoined(ref c) if c.id == 20 && !c.is_server_query && c.nickname == "Bob"
    ));
    assert_eq!(actor.played_cues, vec![(SoundCueKind::ChannelJoin, false)]);
    actor.played_cues.clear();

    // 4. Active communication from hidden Query (DM + Poke) still reaches UI and plays cues.
    actor
        .handle_signal(SessionSignal::ClientJoined {
            epoch: 0,
            client: query_client(30, "query-dm-uid", 5, "AdminQuery"),
            avatar_hash: None,
        })
        .await;
    assert!(events.try_recv().is_err());
    actor
        .handle_signal(SessionSignal::TextMessage {
            epoch: 0,
            message: TextMessageView {
                seq: 0,
                history_cursor: 0,
                from: "AdminQuery".into(),
                from_uid: "query-dm-uid".into(),
                from_id: 30,
                message: "server notice".into(),
                target_mode: 1,
                target_id: 1,
                peer_uid: "query-dm-uid".into(),
                from_self: false,
                at: 100,
            },
        })
        .await;
    actor
        .handle_signal(SessionSignal::Poked {
            epoch: 0,
            from: "AdminQuery".into(),
            message: "check alert".into(),
        })
        .await;
    let comms: Vec<SessionEvent> = std::iter::from_fn(|| events.try_recv().ok()).collect();
    assert!(
        comms
            .iter()
            .any(|ev| matches!(ev, SessionEvent::TextMessage(m) if m.from_id == 30))
    );
    assert!(
        comms
            .iter()
            .any(|ev| matches!(ev, SessionEvent::Poked { from, .. } if from == "AdminQuery"))
    );
    assert_eq!(
        actor.played_cues,
        vec![
            (SoundCueKind::DmReceive, false),
            (SoundCueKind::Poke, false),
        ]
    );
    actor.played_cues.clear();

    // 5. Hot-toggle ON: zero join cue flood, immediately re-emits Snapshot & updates HydrationMirror.
    actor.set_show_server_query_clients(true);
    assert!(actor.played_cues.is_empty());
    let shown_snap = events.try_recv().expect("snapshot after toggle on");
    assert!(matches!(
        shown_snap,
        SessionEvent::Snapshot { ref clients, .. }
            if clients.iter().any(|c| c.id == 30 && c.is_server_query)
    ));
    assert!(
        actor
            .hydration
            .read_live()
            .unwrap()
            .clients
            .iter()
            .any(|c| c.id == 30 && c.is_server_query)
    );

    // While ON: Query move out/in and new Query join/leave emit UI events and play channel cues.
    actor
        .handle_signal(SessionSignal::ClientMoved {
            epoch: 0,
            id: 30,
            channel_id: 9,
        })
        .await;
    actor
        .handle_signal(SessionSignal::ClientMoved {
            epoch: 0,
            id: 30,
            channel_id: 5,
        })
        .await;
    actor
        .handle_signal(SessionSignal::ClientJoined {
            epoch: 0,
            client: query_client(31, "query-31", 5, "Monitor"),
            avatar_hash: None,
        })
        .await;
    actor
        .handle_signal(SessionSignal::ClientLeft {
            epoch: 0,
            id: 31,
            previous_is_server_query: Some(true),
        })
        .await;
    let shown_events: Vec<SessionEvent> = std::iter::from_fn(|| events.try_recv().ok()).collect();
    assert_eq!(shown_events.len(), 4);
    assert!(
        matches!(shown_events[0], SessionEvent::ClientMoved(ref c) if c.id == 30 && c.channel_id == 9)
    );
    assert!(
        matches!(shown_events[1], SessionEvent::ClientMoved(ref c) if c.id == 30 && c.channel_id == 5)
    );
    assert!(
        matches!(shown_events[2], SessionEvent::ClientJoined(ref c) if c.id == 31 && c.is_server_query)
    );
    assert!(matches!(
        shown_events[3],
        SessionEvent::ClientLeft { id: 31 }
    ));
    assert_eq!(
        actor.played_cues,
        vec![
            (SoundCueKind::ChannelLeave, false),
            (SoundCueKind::ChannelJoin, false),
            (SoundCueKind::ChannelJoin, false),
            (SoundCueKind::ChannelLeave, false),
        ]
    );
    actor.played_cues.clear();

    // 6. Hot-toggle OFF: zero leave cue flood, immediately projects out Query from UI & HydrationMirror,
    //    and subsequent normal peer joins still play ChannelJoin (roster stays locked).
    actor.set_show_server_query_clients(false);
    assert!(actor.played_cues.is_empty());
    let hidden_snap = events.try_recv().expect("snapshot after toggle off");
    assert!(matches!(
        hidden_snap,
        SessionEvent::Snapshot { ref clients, .. }
            if clients.iter().all(|c| !c.is_server_query)
    ));
    assert!(
        actor
            .hydration
            .read_live()
            .unwrap()
            .clients
            .iter()
            .all(|c| !c.is_server_query)
    );

    actor
        .handle_signal(SessionSignal::ClientJoined {
            epoch: 0,
            client: voice_client(40, "carol-uid", 5, "Carol"),
            avatar_hash: None,
        })
        .await;
    assert!(matches!(
        events.try_recv().unwrap(),
        SessionEvent::ClientJoined(ref c) if c.id == 40
    ));
    assert_eq!(actor.played_cues, vec![(SoundCueKind::ChannelJoin, false)]);

    // build_moved_client_view inherits is_server_query for known Query and defaults false for unknown.
    let moved_query = actor.build_moved_client_view(30, 9);
    assert!(moved_query.is_server_query);
    let moved_unknown = actor.build_moved_client_view(999, 9);
    assert!(!moved_unknown.is_server_query);
}

#[tokio::test]
async fn actor_loads_initial_show_server_query_clients_from_settings_manager() {
    let _guard = crate::settings::manager::TEST_SETTINGS_LOCK.lock().await;
    let dir =
        std::env::temp_dir().join(format!("flspeak-actor-init-sq-{:x}", rand::random::<u64>()));
    std::fs::create_dir_all(&dir).unwrap();
    let path = dir.join("preferences.json");
    SettingsManager::init(path.clone()).unwrap();
    SettingsManager::update_ui(|ui| ui.show_server_query_clients = true).unwrap();

    let (events, _) = broadcast::channel(16);
    let (commands, _) = mpsc::unbounded_channel();
    let (_, audio) = mpsc::channel(16);
    let voice = VoiceEngine::spawn(|_| {}, |_| {}).unwrap();
    let (levels, _, _) = crate::events::level_channel();
    let actor = Actor::new(
        path.clone(),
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
    assert!(actor.show_server_query_clients);

    SettingsManager::update_ui(|ui| ui.show_server_query_clients = false).unwrap();
    let _ = std::fs::remove_dir_all(&dir);
}

#[tokio::test]
async fn client_joined_reusing_visible_voice_clid_as_hidden_query_emits_left_and_clears_peer_silently()
 {
    let mut actor = audio_actor();
    actor.self_client_id = Some(1);
    actor.self_channel_id = 5;
    let ch5 = ChannelView {
        icon_id: None,
        id: 5,
        parent_id: 0,
        order: Some(0),
        name: "Main".into(),
        description: String::new(),
        max_clients: None,
        max_clients_limited: None,
        password_protected: None,
    };
    let voice_peer = ClientView {
        id: 50,
        uid: "voice-50".into(),
        nickname: "Alice".into(),
        channel_id: 5,
        is_server_query: false,
        ..ClientView::default()
    };
    let mut initial_clients = vec![
        ClientView {
            id: 1,
            uid: "self-uid".into(),
            nickname: "Self".into(),
            channel_id: 5,
            ..ClientView::default()
        },
        voice_peer,
    ];
    actor.enrich_clients(&mut initial_clients);
    actor.commit_snapshot(vec![ch5], initial_clients, true);
    assert!(actor.channel_peers_snapshot.contains(&50));
    assert!(
        actor
            .hydration
            .read_live()
            .unwrap()
            .clients
            .iter()
            .any(|c| c.id == 50)
    );

    let mut events = actor.events.subscribe();
    actor.played_cues.clear();

    // Same clid=50 is reused by a hidden ServerQuery client without a prior ClientLeft.
    actor
        .handle_signal(SessionSignal::ClientJoined {
            epoch: 0,
            client: ClientView {
                id: 50,
                uid: "serveradmin".into(),
                nickname: "serveradmin".into(),
                channel_id: 5,
                is_server_query: true,
                ..ClientView::default()
            },
            avatar_hash: None,
        })
        .await;

    let emitted = events
        .try_recv()
        .expect("ClientLeft emitted for reused clid");
    assert!(matches!(emitted, SessionEvent::ClientLeft { id: 50 }));
    assert!(events.try_recv().is_err());
    assert!(actor.played_cues.is_empty());
    assert!(!actor.channel_peers_snapshot.contains(&50));
    assert!(
        actor
            .hydration
            .read_live()
            .unwrap()
            .clients
            .iter()
            .all(|c| c.id != 50)
    );
    assert!(
        actor
            .directory
            .known_client_row(50)
            .unwrap()
            .is_server_query
    );

    // Subsequent ClientLeft for the hidden Query client emits neither UI event nor ChannelLeave cue.
    actor
        .handle_signal(SessionSignal::ClientLeft {
            epoch: 0,
            id: 50,
            previous_is_server_query: Some(true),
        })
        .await;
    assert!(events.try_recv().is_err());
    assert!(actor.played_cues.is_empty());
}

#[test]
fn toggle_show_server_query_before_initial_snapshot_does_not_lock_empty_roster_or_flood_join_cue() {
    let mut actor = audio_actor();
    actor.self_client_id = Some(1);
    actor.self_channel_id = 5;
    actor.directory.set_subscribed_all_channels(true);
    assert!(actor.directory.snapshot_channels_arc().is_none());
    assert_eq!(actor.channel_roster_channel_id, 0);

    // Toggling before the first snapshot arrives must keep roster unlocked.
    actor.set_show_server_query_clients(true);
    assert_eq!(actor.channel_roster_channel_id, 0);
    actor.rebuild_channel_peers_silently(5);
    assert_eq!(actor.channel_roster_channel_id, 0);
    assert!(actor.played_cues.is_empty());

    // First snapshot absorbs existing peers silently with zero ChannelJoin cues.
    let ch5 = ChannelView {
        icon_id: None,
        id: 5,
        parent_id: 0,
        order: Some(0),
        name: "Main".into(),
        description: String::new(),
        max_clients: None,
        max_clients_limited: None,
        password_protected: None,
    };
    actor.commit_snapshot(
        vec![ch5],
        vec![
            ClientView {
                id: 1,
                uid: "self-uid".into(),
                nickname: "Self".into(),
                channel_id: 5,
                ..ClientView::default()
            },
            ClientView {
                id: 2,
                uid: "alice-uid".into(),
                nickname: "Alice".into(),
                channel_id: 5,
                ..ClientView::default()
            },
            ClientView {
                id: 3,
                uid: "query-uid".into(),
                nickname: "serveradmin".into(),
                channel_id: 5,
                is_server_query: true,
                ..ClientView::default()
            },
        ],
        true,
    );
    assert_eq!(actor.channel_roster_channel_id, 5);
    assert!(actor.channel_peers_snapshot.contains(&2));
    assert!(actor.channel_peers_snapshot.contains(&3));
    assert!(actor.played_cues.is_empty());
}

#[tokio::test]
async fn client_updated_visibility_flip_syncs_ui_hydration_and_roster_without_spurious_cues() {
    use audio::cues::SoundCueKind;

    let mut actor = audio_actor();
    actor.self_client_id = Some(1);
    actor.self_channel_id = 5;
    let ch5 = ChannelView {
        icon_id: None,
        id: 5,
        parent_id: 0,
        order: Some(0),
        name: "Main".into(),
        description: String::new(),
        max_clients: None,
        max_clients_limited: None,
        password_protected: None,
    };
    let mut initial_clients = vec![
        ClientView {
            id: 1,
            uid: "self-uid".into(),
            nickname: "Self".into(),
            channel_id: 5,
            ..ClientView::default()
        },
        ClientView {
            id: 60,
            uid: "u60".into(),
            nickname: "Peer60".into(),
            channel_id: 5,
            is_server_query: false,
            ..ClientView::default()
        },
    ];
    actor.enrich_clients(&mut initial_clients);
    actor.commit_snapshot(vec![ch5], initial_clients, true);
    // Insert a hidden Query only in known_clients (not in last_snapshot yet) to verify upsert_client on flip.
    actor.directory.insert_known_client_for_test(ClientView {
        id: 61,
        uid: "u61".into(),
        nickname: "Query61".into(),
        channel_id: 5,
        is_server_query: true,
        ..ClientView::default()
    });

    let mut events = actor.events.subscribe();
    actor.played_cues.clear();

    // 1. Visible Voice (60) -> Hidden Query: emits ClientLeft, updates HydrationMirror, silently clears roster.
    actor
        .handle_signal(SessionSignal::ClientUpdated {
            epoch: 0,
            event: Box::new(tsclient_rs::ClientUpdatedEvent {
                id: 60,
                changes: tsclient_rs::ClientChanges {
                    r#type: Some(tsclient_rs::ClientType::Query as i32),
                    ..Default::default()
                },
                invoker_id: 0,
                invoker_name: String::new(),
                invoker_uid: String::new(),
                current: None,
            }),
        })
        .await;
    assert!(matches!(
        events.try_recv().unwrap(),
        SessionEvent::ClientLeft { id: 60 }
    ));
    assert!(actor.played_cues.is_empty());
    assert!(!actor.channel_peers_snapshot.contains(&60));
    assert!(
        actor
            .hydration
            .read_live()
            .unwrap()
            .clients
            .iter()
            .all(|c| c.id != 60)
    );

    // 2. Hidden Query (61) -> Visible Voice: upserts into snapshot, emits ClientJoined, updates HydrationMirror & roster silently.
    actor
        .handle_signal(SessionSignal::ClientUpdated {
            epoch: 0,
            event: Box::new(tsclient_rs::ClientUpdatedEvent {
                id: 61,
                changes: tsclient_rs::ClientChanges {
                    r#type: Some(tsclient_rs::ClientType::Voice as i32),
                    ..Default::default()
                },
                invoker_id: 0,
                invoker_name: String::new(),
                invoker_uid: String::new(),
                current: None,
            }),
        })
        .await;
    assert!(matches!(
        events.try_recv().unwrap(),
        SessionEvent::ClientJoined(ref c) if c.id == 61 && !c.is_server_query
    ));
    assert!(actor.played_cues.is_empty());
    assert!(actor.channel_peers_snapshot.contains(&61));
    assert!(
        actor
            .hydration
            .read_live()
            .unwrap()
            .clients
            .iter()
            .any(|c| c.id == 61 && !c.is_server_query)
    );

    // Now leaving (61) plays ChannelLeave as a normal visible peer.
    actor
        .handle_signal(SessionSignal::ClientLeft {
            epoch: 0,
            id: 61,
            previous_is_server_query: Some(false),
        })
        .await;
    assert!(matches!(
        events.try_recv().unwrap(),
        SessionEvent::ClientLeft { id: 61 }
    ));
    assert_eq!(actor.played_cues, vec![(SoundCueKind::ChannelLeave, false)]);
}

#[test]
fn hidden_query_only_snapshot_diff_is_suppressed_and_deep_sleep_wakeup_filters_hidden_query() {
    let mut actor = audio_actor();
    actor.self_client_id = Some(1);
    actor.self_channel_id = 5;
    let ch5 = ChannelView {
        icon_id: None,
        id: 5,
        parent_id: 0,
        order: Some(0),
        name: "Main".into(),
        description: String::new(),
        max_clients: None,
        max_clients_limited: None,
        password_protected: None,
    };
    let mut base_clients = vec![
        ClientView {
            id: 1,
            uid: "self-uid".into(),
            nickname: "Self".into(),
            channel_id: 5,
            ..ClientView::default()
        },
        ClientView {
            id: 2,
            uid: "alice-uid".into(),
            nickname: "Alice".into(),
            channel_id: 5,
            ..ClientView::default()
        },
        ClientView {
            id: 20,
            uid: "query-uid".into(),
            nickname: "ProbeA".into(),
            channel_id: 5,
            is_server_query: true,
            ..ClientView::default()
        },
    ];
    actor.enrich_clients(&mut base_clients);
    actor.commit_snapshot(vec![ch5.clone()], base_clients.clone(), true);

    let mut events = actor.events.subscribe();

    // Non-forced snapshot where only hidden Query clients change must emit zero UI Snapshot events.
    let mut query_only_changed = base_clients.clone();
    query_only_changed[2].nickname = "ProbeB".into();
    query_only_changed.push(ClientView {
        id: 21,
        uid: "query-2".into(),
        nickname: "ProbeC".into(),
        channel_id: 5,
        is_server_query: true,
        ..ClientView::default()
    });
    actor.commit_snapshot(vec![ch5.clone()], query_only_changed.clone(), false);
    assert!(events.try_recv().is_err());

    // DeepSleep dirty reconciliation on Foreground wakeup must still filter out hidden Query clients.
    actor.set_power_mode(PowerMode::DeepSleep);
    let mut wakeup_clients = query_only_changed;
    wakeup_clients.push(ClientView {
        id: 3,
        uid: "bob-uid".into(),
        nickname: "Bob".into(),
        channel_id: 5,
        is_server_query: false,
        ..ClientView::default()
    });
    actor.commit_snapshot(vec![ch5], wakeup_clients, false);
    assert!(events.try_recv().is_err());

    actor.set_power_mode(PowerMode::Foreground);
    let wakeup_events: Vec<SessionEvent> = std::iter::from_fn(|| events.try_recv().ok()).collect();
    let snap_clients = wakeup_events
        .iter()
        .find_map(|ev| match ev {
            SessionEvent::Snapshot { clients, .. } => Some(clients),
            _ => None,
        })
        .expect("expected snapshot on wakeup");
    assert!(snap_clients.iter().all(|c| !c.is_server_query));
    assert!(snap_clients.iter().any(|c| c.id == 3));
}
