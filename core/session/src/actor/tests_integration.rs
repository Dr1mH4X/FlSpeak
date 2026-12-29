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
