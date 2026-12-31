//! 真实服务器连接链路测试。
//!
//! 默认忽略；显式运行：
//! `FLSPEAK_TEST_SERVER=ts.example.com cargo test -p session --test live_connect -- --ignored --nocapture`
//!
//! 可选 `FLSPEAK_TEST_NICKNAME`。测试关闭音频，不会申请麦克风/扬声器权限。

use std::time::{Duration, SystemTime, UNIX_EPOCH};

use session::{
    ClientType, PublisherSignal, SessionError, SessionEvent, SessionHandle, SessionOptions,
    SessionState,
};

#[tokio::test]
#[ignore = "FLSPEAK_TEST_SERVER and network access are required"]
async fn live_connect_chain() {
    let Ok(address) = std::env::var("FLSPEAK_TEST_SERVER") else {
        eprintln!("skipped: FLSPEAK_TEST_SERVER is not set");
        return;
    };
    let nickname =
        std::env::var("FLSPEAK_TEST_NICKNAME").unwrap_or_else(|_| "flspeak-probe".to_string());
    let stamp = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|duration| duration.as_millis())
        .unwrap_or(0);
    let dir = std::env::temp_dir().join(format!("flspeak-live-{}-{stamp}", std::process::id()));
    let _ = tokio::fs::remove_dir_all(&dir).await;

    let handle = SessionHandle::spawn_with_options(
        dir.join("preferences.json"),
        SessionOptions {
            audio: false,
            ..SessionOptions::default()
        },
    )
    .expect("start the session");
    let mut events = handle.subscribe();
    let logger = tokio::spawn(async move {
        loop {
            match events.recv().await {
                Ok(SessionEvent::Log { level, message }) => {
                    println!("[log/{level}] {message}");
                }
                Ok(SessionEvent::Denied { message }) => println!("[denied] {message}"),
                Ok(SessionEvent::Failed { message }) => println!("[failed] {message}"),
                Ok(SessionEvent::State { state, .. }) => println!("[state] {state:?}"),
                Ok(_) => {}
                Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => {}
                Err(_) => break,
            }
        }
    });

    let profile = handle
        .register_server("live".to_string(), address.clone())
        .await
        .expect("record the address");
    println!("registered: {} -> {}", profile.label, profile.id);
    assert_eq!(profile.port, 9987);

    tokio::time::timeout(
        Duration::from_secs(30),
        handle.connect(profile.id.clone(), nickname.clone()),
    )
    .await
    .expect("connect should finish within 30 s")
    .expect("connection failed");

    let SessionState::Connected { channel_id, .. } = handle.state().await.expect("state") else {
        panic!("the session should be Connected after connecting");
    };
    assert_ne!(
        channel_id, 0,
        "the welcome snapshot should restore the real channel"
    );
    println!("connected, client_id/channel_id ready");

    // 很多服务器拒绝显式 channellist/clientlist；actor 应回退到欢迎目录。
    match handle.list_channels().await {
        Ok(channels) => {
            println!("channels: {}", channels.len());
            assert!(
                !channels.is_empty(),
                "the server should have at least one channel"
            );
            assert!(
                channels.iter().any(|channel| channel.order.is_some()),
                "the welcome snapshot should include channel order"
            );
        }
        Err(err) => eprintln!("listChannels was rejected (expected without permission): {err}"),
    }

    if let Ok(output) = std::env::var("FLSPEAK_TEST_ICON_DIR") {
        let output = std::path::PathBuf::from(output);
        tokio::fs::create_dir_all(&output)
            .await
            .expect("icon output directory");
        let channels = handle.list_channels().await.expect("channel directory");
        let mut downloaded = std::collections::HashSet::new();
        let mut rows = Vec::new();
        for channel in channels {
            if let Some(id) = channel.icon_id.filter(|id| *id != 0)
                && downloaded.insert(id)
            {
                let bytes = handle
                    .fetch_icon(id)
                    .await
                    .expect("download channel icon through actor");
                assert!(!bytes.is_empty());
                println!("icon_id={id} bytes={}", bytes.len());
                tokio::fs::write(output.join(format!("icon_{id}")), bytes)
                    .await
                    .expect("save icon");
            }
            rows.push(serde_json::json!({"id":channel.id,"parentId":channel.parent_id,"order":channel.order,"name":channel.name,"description":channel.description,"iconId":channel.icon_id}));
        }
        assert!(
            !downloaded.is_empty(),
            "server must have a custom channel icon for this probe"
        );
        tokio::fs::write(
            output.join("channels.json"),
            serde_json::to_vec_pretty(&rows).expect("encode directory"),
        )
        .await
        .expect("save directory");
    }

    match handle.list_clients().await {
        Ok(clients) => {
            println!("clients: {}", clients.len());
            for client in &clients {
                println!(
                    "  client id={} channel_id={} nickname={}",
                    client.id, client.channel_id, client.nickname
                );
            }
            assert!(
                clients.iter().any(|client| client.nickname == nickname),
                "the client list should contain self {nickname}"
            );
            assert!(
                clients.iter().all(|client| client.channel_id != 0),
                "every online member should resolve a real channel ID"
            );
        }
        Err(err) => eprintln!("listClients was rejected (expected without permission): {err}"),
    }

    handle.disconnect().await.expect("disconnect");
    handle.shutdown().await.expect("shutdown");
    logger.abort();
    tokio::time::sleep(Duration::from_millis(100)).await;
    let _ = tokio::fs::remove_dir_all(&dir).await;
}

async fn wait_event<T>(
    rx: &mut tokio::sync::broadcast::Receiver<SessionEvent>,
    timeout: Duration,
    label: &str,
    mut predicate: impl FnMut(SessionEvent) -> Option<T>,
) -> T {
    let deadline = tokio::time::Instant::now() + timeout;
    loop {
        let remaining = deadline.saturating_duration_since(tokio::time::Instant::now());
        if remaining.is_zero() {
            panic!("timed out waiting for event: {label}");
        }
        match tokio::time::timeout(remaining, rx.recv()).await {
            Ok(Ok(event)) => {
                if let Some(matched) = predicate(event) {
                    return matched;
                }
            }
            Ok(Err(tokio::sync::broadcast::error::RecvError::Lagged(_))) => continue,
            Ok(Err(tokio::sync::broadcast::error::RecvError::Closed)) => {
                panic!("event channel closed while waiting for: {label}");
            }
            Err(_) => panic!("timed out waiting for event: {label}"),
        }
    }
}

fn is_supported_image_magic(bytes: &[u8]) -> bool {
    bytes.starts_with(b"\x89PNG\r\n\x1a\n")
        || bytes.starts_with(&[0xff, 0xd8, 0xff])
        || bytes.starts_with(b"GIF8")
        || (bytes.starts_with(b"RIFF") && bytes.get(8..12) == Some(b"WEBP"))
}

/// 1x1 valid RGBA PNG for self-avatar upload/download/delete E2E verification.
const TINY_PNG: &[u8] = &[
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
    0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
    0x89, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x60, 0x60, 0xF8, 0x0F,
    0x00, 0x01, 0x04, 0x01, 0x00, 0x60, 0xB8, 0xB0, 0xD2, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E,
    0x44, 0xAE, 0x42, 0x60, 0x82,
];

#[tokio::test]
#[ignore = "FLSPEAK_TEST_SERVER and network access are required"]
async fn live_full_e2e_suite() {
    let Ok(address) = std::env::var("FLSPEAK_TEST_SERVER") else {
        eprintln!("skipped: FLSPEAK_TEST_SERVER is not set");
        return;
    };
    let stamp = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis())
        .unwrap_or(0);
    let pid = std::process::id();
    let dir_a = std::env::temp_dir().join(format!("flspeak-e2e-a-{pid}-{stamp}"));
    let dir_b = std::env::temp_dir().join(format!("flspeak-e2e-b-{pid}-{stamp}"));
    let _ = tokio::fs::remove_dir_all(&dir_a).await;
    let _ = tokio::fs::remove_dir_all(&dir_b).await;

    let handle_a = SessionHandle::spawn_with_options(
        dir_a.join("preferences.json"),
        SessionOptions {
            audio: false,
            ..SessionOptions::default()
        },
    )
    .expect("spawn session A");
    let handle_b = SessionHandle::spawn_with_options(
        dir_b.join("preferences.json"),
        SessionOptions {
            audio: false,
            ..SessionOptions::default()
        },
    )
    .expect("spawn session B");

    let mut events_a = handle_a.subscribe_events();
    let mut events_b = handle_b.subscribe_events();
    let mut log_a = handle_a.subscribe_events();
    let log_task_a = tokio::spawn(async move {
        while let Ok(ev) = log_a.recv().await {
            if let SessionEvent::Log { level, message } = ev
                && matches!(level.as_str(), "warn" | "error")
            {
                println!("[e2e/A/{level}] {message}");
            }
        }
    });

    // 1. Register server with empty label on A (verify auto-fill from virtualserver_name) and connect A.
    let profile_a = handle_a
        .register_server(String::new(), address.clone())
        .await
        .expect("register server A");
    let profile_b = handle_b
        .register_server("e2e-b".to_string(), address.clone())
        .await
        .expect("register server B");

    let nick_a = format!("fls-e2e-a-{}", stamp % 10000);
    let nick_b = format!("fls-e2e-b-{}", stamp % 10000);
    tokio::time::timeout(
        Duration::from_secs(30),
        handle_a.connect(profile_a.id.clone(), nick_a.clone()),
    )
    .await
    .expect("connect A timeout")
    .expect("connect A");

    let (client_id_a, channel_id_a, stream_supported) =
        match handle_a.state().await.expect("state A") {
            SessionState::Connected {
                client_id,
                channel_id,
                screen_share_supported,
            } => (client_id, channel_id, screen_share_supported),
            other => panic!("expected A Connected, got {other:?}"),
        };
    assert_ne!(channel_id_a, 0);
    let servers_a = handle_a.list_servers().await.expect("list servers A");
    assert!(
        !servers_a[0].label.trim().is_empty(),
        "empty server label should auto-fill from virtualserver_name"
    );
    println!(
        "[e2e] A connected: clid={client_id_a} cid={channel_id_a} label={} stream_p2p={stream_supported}",
        servers_a[0].label
    );

    // 2. Connect B and verify A receives ClientJoined for B.
    tokio::time::timeout(
        Duration::from_secs(30),
        handle_b.connect(profile_b.id.clone(), nick_b.clone()),
    )
    .await
    .expect("connect B timeout")
    .expect("connect B");
    let (client_id_b, channel_id_b) = match handle_b.state().await.expect("state B") {
        SessionState::Connected {
            client_id,
            channel_id,
            ..
        } => (client_id, channel_id),
        other => panic!("expected B Connected, got {other:?}"),
    };
    assert_eq!(channel_id_b, channel_id_a);
    let joined_b = wait_event(
        &mut events_a,
        Duration::from_secs(10),
        "A sees B join",
        |ev| match ev {
            SessionEvent::ClientJoined(c) if c.id == client_id_b => Some(c),
            SessionEvent::Snapshot { clients, .. } => {
                clients.into_iter().find(|c| c.id == client_id_b)
            }
            _ => None,
        },
    )
    .await;
    assert_eq!(joined_b.nickname, nick_b);
    println!("[e2e] B connected: clid={client_id_b} uid={}", joined_b.uid);

    // 3. OpenProtocol discovery: A and B discover each other as FlSpeak clients.
    handle_a
        .query_peer_identity(client_id_b)
        .await
        .expect("query peer identity");
    let discovered_b = wait_event(
        &mut events_a,
        Duration::from_secs(10),
        "A discovers B OpenProtocol identity",
        |ev| match ev {
            SessionEvent::ClientUpdated(c)
                if c.id == client_id_b && c.client_type == ClientType::FlSpeak =>
            {
                Some(c)
            }
            SessionEvent::Snapshot { clients, .. } => clients
                .into_iter()
                .find(|c| c.id == client_id_b && c.client_type == ClientType::FlSpeak),
            _ => None,
        },
    )
    .await;
    assert_eq!(discovered_b.app_name.as_deref(), Some("FlSpeak"));
    println!("[e2e] OpenProtocol peer discovery verified");

    // 4. Directory, channel description, and icons.
    let channels = handle_a.list_channels().await.expect("list channels");
    assert!(!channels.is_empty());
    let desc = handle_a
        .channel_description(channel_id_a)
        .await
        .expect("channel description");
    println!(
        "[e2e] channels={} entrance_desc_len={}",
        channels.len(),
        desc.len()
    );
    let mut fetched_icons = 0usize;
    let mut seen_icons = std::collections::HashSet::new();
    for ch in &channels {
        if let Some(icon_id) = ch.icon_id.filter(|id| *id != 0)
            && seen_icons.insert(icon_id)
        {
            let bytes = handle_a
                .fetch_icon(icon_id)
                .await
                .expect("fetch channel icon");
            assert!(
                is_supported_image_magic(&bytes),
                "icon {icon_id} should be a valid raster image"
            );
            fetched_icons += 1;
        }
    }
    println!("[e2e] verified {fetched_icons} custom channel icons via file transfer");

    // 5. Nickname update & voice/away flag sync across clients.
    let nick_a2 = format!("fls-e2e-ren-{}", stamp % 10000);
    handle_a
        .update_nickname(nick_a2.clone())
        .await
        .expect("update nickname A");
    wait_event(
        &mut events_b,
        Duration::from_secs(10),
        "B observes A nickname update",
        |ev| match ev {
            SessionEvent::ClientUpdated(c) if c.id == client_id_a && c.nickname == nick_a2 => {
                Some(())
            }
            SessionEvent::Snapshot { clients, .. }
                if clients
                    .iter()
                    .any(|c| c.id == client_id_a && c.nickname == nick_a2) =>
            {
                Some(())
            }
            _ => None,
        },
    )
    .await;
    handle_a.set_away(true).await.expect("set away true");
    wait_event(
        &mut events_b,
        Duration::from_secs(10),
        "B observes A away flag",
        |ev| match ev {
            SessionEvent::ClientUpdated(c) if c.id == client_id_a && c.away == Some(true) => {
                Some(())
            }
            _ => None,
        },
    )
    .await;
    handle_a.set_away(false).await.expect("set away false");
    println!("[e2e] nickname and away flag propagation verified");

    // 6. Private message (Markdown -> BBCode -> Markdown), typing indicator, and close chat.
    handle_a
        .send_chat_composing(client_id_b)
        .expect("send composing");
    wait_event(
        &mut events_b,
        Duration::from_secs(10),
        "B sees A typing",
        |ev| match ev {
            SessionEvent::Typing { peers } if peers.iter().any(|p| p.client_id == client_id_a) => {
                Some(())
            }
            _ => None,
        },
    )
    .await;
    handle_a
        .close_private_chat(client_id_b)
        .expect("close private chat");
    wait_event(
        &mut events_b,
        Duration::from_secs(10),
        "B sees A typing cleared",
        |ev| match ev {
            SessionEvent::Typing { peers } if peers.iter().all(|p| p.client_id != client_id_a) => {
                Some(())
            }
            _ => None,
        },
    )
    .await;

    let dm_payload = format!("**e2e** ping {stamp}");
    handle_a
        .send_text(1, client_id_b as u64, dm_payload.clone())
        .await
        .expect("send private message A -> B");
    let received_dm = wait_event(
        &mut events_b,
        Duration::from_secs(10),
        "B receives private message",
        |ev| match ev {
            SessionEvent::TextMessage(msg)
                if msg.target_mode == 1 && msg.from_id == client_id_a =>
            {
                Some(msg)
            }
            _ => None,
        },
    )
    .await;
    assert!(
        received_dm.message.contains(&format!("{stamp}")),
        "received DM body mismatch: {}",
        received_dm.message
    );
    let history_b = handle_b
        .load_history_page(Some(1), None, Some(received_dm.peer_uid.clone()), None, 20)
        .await
        .expect("load history page B");
    assert!(
        history_b
            .messages
            .iter()
            .any(|m| m.target_mode == 1 && m.message.contains(&format!("{stamp}"))),
        "persisted history should contain the received DM"
    );
    println!("[e2e] private chat composing, close, DM delivery, and history persistence verified");

    // 7. Poke (succeeds with Poked event on B or returns typed PermissionDenied).
    match handle_a
        .poke(client_id_b, format!("e2e-poke-{stamp}"))
        .await
    {
        Ok(()) => {
            let poked = wait_event(
                &mut events_b,
                Duration::from_secs(10),
                "B receives poke",
                |ev| match ev {
                    SessionEvent::Poked { from, message }
                        if message.contains(&format!("{stamp}")) =>
                    {
                        Some((from, message))
                    }
                    _ => None,
                },
            )
            .await;
            println!("[e2e] poke delivered from {}", poked.0);
        }
        Err(SessionError::PermissionDenied { .. }) => {
            println!("[e2e] poke returned typed PermissionDenied (guest restriction)");
        }
        Err(other) => panic!("unexpected poke error: {other}"),
    }

    // 8. Channel movement: invalid password on protected channel -> ChannelPasswordRequired;
    //    move A and B to an empty unprotected non-spacer channel if present.
    if let Some(protected) = channels
        .iter()
        .find(|ch| ch.password_protected == Some(true) && ch.id != channel_id_a)
    {
        let err = handle_a
            .move_to_channel(
                client_id_a,
                protected.id,
                Some("definitely-wrong-pw".into()),
            )
            .await
            .expect_err("wrong password must fail");
        assert!(
            matches!(
                err,
                SessionError::ChannelPasswordRequired | SessionError::PermissionDenied { .. }
            ),
            "unexpected wrong-password error: {err}"
        );
        println!(
            "[e2e] password-protected channel {} rejected wrong password as {err}",
            protected.id
        );
    }

    let current_clients = handle_a.list_clients().await.expect("list clients");
    let occupied: std::collections::HashSet<u64> =
        current_clients.iter().map(|c| c.channel_id).collect();
    let empty_target = channels.iter().find(|ch| {
        ch.id != channel_id_a
            && ch.password_protected != Some(true)
            && !ch.name.starts_with("[cspacer")
            && !ch.name.starts_with("[spacer")
            && !occupied.contains(&ch.id)
    });
    let working_channel = if let Some(target) = empty_target {
        if handle_a
            .move_to_channel(client_id_a, target.id, None)
            .await
            .is_ok()
            && handle_b
                .move_to_channel(client_id_b, target.id, None)
                .await
                .is_ok()
        {
            wait_event(
                &mut events_a,
                Duration::from_secs(10),
                "A observes B moved to empty channel",
                |ev| match ev {
                    SessionEvent::ClientMoved(c)
                        if c.id == client_id_b && c.channel_id == target.id =>
                    {
                        Some(())
                    }
                    _ => None,
                },
            )
            .await;
            println!(
                "[e2e] moved A & B to empty channel {} ({})",
                target.id, target.name
            );
            target.id
        } else {
            channel_id_a
        }
    } else {
        channel_id_a
    };

    // 9. Network telemetry (getconnectioninfo + keepalive).
    tokio::time::sleep(Duration::from_secs(2)).await;
    handle_a
        .sample_network()
        .await
        .expect("sample_network command");
    let telemetry = wait_event(
        &mut events_a,
        Duration::from_secs(10),
        "A receives Network telemetry",
        |ev| match ev {
            SessionEvent::Network(net) if net.round_trip_ms.is_some() => Some(net),
            _ => None,
        },
    )
    .await;
    println!(
        "[e2e] telemetry verified: rtt={:?}ms jitter={:?}ms probes={}",
        telemetry.round_trip_ms, telemetry.jitter_ms, telemetry.probes_sent
    );

    // 10. Permissions, groups, file access, and avatar probe (run on B to stay under Guest flood budget).
    tokio::time::sleep(Duration::from_secs(2)).await;
    let access = handle_b.access().await.expect("access query");
    let groups = handle_b
        .member_groups(discovered_b.uid.clone(), client_id_b)
        .await
        .expect("member_groups query");
    let file_access = handle_b
        .channel_file_access(working_channel)
        .await
        .expect("channel_file_access query");
    println!(
        "[e2e] access(kick_ch={}, kick_srv={}) groups={} file_access(browse={}, upload={})",
        access.can_kick_channel,
        access.can_kick_server,
        groups.len(),
        file_access.can_browse,
        file_access.can_upload
    );
    match handle_b
        .list_files(working_channel, "/".into(), String::new())
        .await
    {
        Ok(files) => println!(
            "[e2e] list_files(cid={working_channel}) returned {} entries",
            files.len()
        ),
        Err(
            SessionError::FilePermissionDenied
            | SessionError::PermissionDenied { .. }
            | SessionError::FileNotFound,
        ) => println!("[e2e] list_files returned typed permission/empty error"),
        Err(other) => panic!("unexpected list_files error: {other}"),
    }

    let _ = handle_b
        .fetch_avatar(joined_b.uid.clone())
        .await
        .expect("fetch peer avatar");
    tokio::time::sleep(Duration::from_secs(2)).await;
    let upload_outcome = match handle_b.upload_avatar(TINY_PNG.to_vec()).await {
        Err(SessionError::AvatarUnavailable) => {
            tokio::time::sleep(Duration::from_secs(6)).await;
            handle_b.upload_avatar(TINY_PNG.to_vec()).await
        }
        other => other,
    };
    match upload_outcome {
        Ok(()) => {
            let downloaded = handle_a
                .fetch_avatar(joined_b.uid.clone())
                .await
                .expect("fetch uploaded peer avatar");
            assert_eq!(downloaded.as_deref(), Some(TINY_PNG));
            handle_b.delete_avatar().await.expect("delete self avatar");
            println!(
                "[e2e] self avatar upload + cross-client download + delete roundtrip verified"
            );
        }
        Err(SessionError::AvatarPermissionDenied | SessionError::PermissionDenied { .. }) => {
            println!(
                "[e2e] avatar upload returned typed AvatarPermissionDenied (guest restriction)"
            );
        }
        Err(other) => {
            while let Ok(ev) = events_a.try_recv() {
                if let SessionEvent::Log { level, message } = ev {
                    eprintln!("[e2e/A/{level}] {message}");
                }
            }
            while let Ok(ev) = events_b.try_recv() {
                if let SessionEvent::Log { level, message } = ev {
                    eprintln!("[e2e/B/{level}] {message}");
                }
            }
            panic!("unexpected upload_avatar error: {other}");
        }
    }

    // 11. TS6 screen-share P2P signaling E2E (publish -> discover -> join -> offer -> answer -> ICE <-> ICE -> leave -> stop).
    if stream_supported {
        tokio::time::sleep(Duration::from_secs(2)).await;
        handle_a
            .start_screen_share("FlSpeak E2E Probe".into(), false, 1_500_000, 4)
            .await
            .expect("start screen share");
        let stream_id = wait_event(
            &mut events_a,
            Duration::from_secs(10),
            "A ScreenSharePublished",
            |ev| match ev {
                SessionEvent::ScreenSharePublished { stream_id } => Some(stream_id),
                _ => None,
            },
        )
        .await;
        wait_event(
            &mut events_b,
            Duration::from_secs(10),
            "B discovers stream",
            |ev| match ev {
                SessionEvent::Streams { streams, .. }
                    if streams
                        .iter()
                        .any(|s| s.id == stream_id && s.client_id == client_id_a) =>
                {
                    Some(())
                }
                _ => None,
            },
        )
        .await;

        handle_b
            .join_stream(stream_id.clone(), client_id_a)
            .await
            .expect("B join_stream");
        wait_event(
            &mut events_a,
            Duration::from_secs(10),
            "A receives StreamViewerJoinRequested",
            |ev| match ev {
                SessionEvent::StreamViewerJoinRequested {
                    stream_id: sid,
                    viewer_clid,
                } if sid == stream_id && viewer_clid == client_id_b => Some(()),
                _ => None,
            },
        )
        .await;

        let fake_offer = "v=0\r\no=- 1 2 IN IP4 127.0.0.1\r\ns=FlSpeakE2E\r\nt=0 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nm=video 9 UDP/TLS/RTP/SAVPF 96\r\n";
        handle_a
            .respond_stream_join_request(client_id_b, true, fake_offer.into())
            .await
            .expect("A accepts join request");
        let got_offer = wait_event(
            &mut events_b,
            Duration::from_secs(10),
            "B receives StreamOffer",
            |ev| match ev {
                SessionEvent::StreamOffer {
                    stream_id: sid,
                    source_client_id,
                    sdp,
                } if sid == stream_id && source_client_id == client_id_a => Some(sdp),
                _ => None,
            },
        )
        .await;
        assert_eq!(got_offer, fake_offer);

        let fake_answer = "v=0\r\no=- 3 4 IN IP4 127.0.0.1\r\ns=FlSpeakAns\r\nt=0 0\r\nm=video 9 UDP/TLS/RTP/SAVPF 96\r\n";
        handle_b
            .send_stream_answer(stream_id.clone(), client_id_a, fake_answer.into())
            .await
            .expect("B sends answer");
        wait_event(
            &mut events_a,
            Duration::from_secs(10),
            "A receives Answer",
            |ev| match ev {
                SessionEvent::PublisherSignalReceived {
                    stream_id: sid,
                    viewer_clid,
                    signal: PublisherSignal::Answer { sdp },
                } if sid == stream_id && viewer_clid == client_id_b && sdp == fake_answer => {
                    Some(())
                }
                _ => None,
            },
        )
        .await;

        let pub_cand = "candidate:1 1 UDP 2122252543 192.0.2.1 50000 typ host";
        handle_a
            .send_publisher_ice_candidate(client_id_b, pub_cand.into(), Some("0".into()), Some(0))
            .await
            .expect("A sends ICE candidate");
        wait_event(
            &mut events_b,
            Duration::from_secs(10),
            "B receives publisher ICE candidate",
            |ev| match ev {
                SessionEvent::StreamIceCandidate {
                    stream_id: sid,
                    source_client_id,
                    sdp,
                    mid,
                    m_line,
                } if sid == stream_id
                    && source_client_id == client_id_a
                    && sdp == pub_cand
                    && mid.as_deref() == Some("0")
                    && m_line == Some(0) =>
                {
                    Some(())
                }
                _ => None,
            },
        )
        .await;

        let view_cand = "candidate:2 1 UDP 2122252543 192.0.2.2 50001 typ host";
        handle_b
            .send_stream_ice_candidate(
                stream_id.clone(),
                client_id_a,
                view_cand.into(),
                Some("0".into()),
                Some(0),
            )
            .await
            .expect("B sends ICE candidate");
        wait_event(
            &mut events_a,
            Duration::from_secs(10),
            "A receives viewer ICE candidate",
            |ev| match ev {
                SessionEvent::PublisherSignalReceived {
                    stream_id: sid,
                    viewer_clid,
                    signal: PublisherSignal::IceCandidate { sdp, mid, m_line },
                } if sid == stream_id
                    && viewer_clid == client_id_b
                    && sdp == view_cand
                    && mid.as_deref() == Some("0")
                    && m_line == Some(0) =>
                {
                    Some(())
                }
                _ => None,
            },
        )
        .await;

        handle_b
            .leave_stream(stream_id.clone())
            .await
            .expect("B leave_stream");
        wait_event(
            &mut events_a,
            Duration::from_secs(10),
            "A observes StreamViewerLeft",
            |ev| match ev {
                SessionEvent::StreamViewerLeft {
                    stream_id: sid,
                    viewer_clid,
                } if sid == stream_id && viewer_clid == client_id_b => Some(()),
                _ => None,
            },
        )
        .await;

        handle_a
            .stop_screen_share()
            .await
            .expect("A stop_screen_share");
        wait_event(
            &mut events_a,
            Duration::from_secs(10),
            "A observes ScreenShareStopped",
            |ev| matches!(ev, SessionEvent::ScreenShareStopped).then_some(()),
        )
        .await;
        wait_event(
            &mut events_b,
            Duration::from_secs(10),
            "B observes stream removed",
            |ev| match ev {
                SessionEvent::Streams { streams, .. }
                    if streams.iter().all(|s| s.id != stream_id) =>
                {
                    Some(())
                }
                _ => None,
            },
        )
        .await;
        println!("[e2e] TS6 STREAM_P2P full signaling roundtrip verified (stream_id={stream_id})");
    }

    // 12. Graceful disconnect -> peer observes ClientLeft -> reconnect B reusing identity.
    handle_b.disconnect().await.expect("disconnect B");
    wait_event(
        &mut events_a,
        Duration::from_secs(10),
        "A observes B leave",
        |ev| match ev {
            SessionEvent::ClientLeft { id } if id == client_id_b => Some(()),
            _ => None,
        },
    )
    .await;

    tokio::time::timeout(
        Duration::from_secs(30),
        handle_b.connect(profile_b.id.clone(), nick_b.clone()),
    )
    .await
    .expect("reconnect B timeout")
    .expect("reconnect B");
    assert!(matches!(
        handle_b.state().await.expect("state B after reconnect"),
        SessionState::Connected { .. }
    ));
    println!("[e2e] disconnect + ClientLeft + reconnect verified");

    let server_icons_a = handle_a
        .list_server_icons()
        .await
        .expect("list server icons A");
    println!(
        "[e2e] server icons cached on A: {} (first bytes={:?})",
        server_icons_a.len(),
        server_icons_a.first().map(|i| i.bytes.len())
    );
    if let Some(first_icon) = server_icons_a.first() {
        assert!(
            is_supported_image_magic(&first_icon.bytes),
            "cached server icon should be a valid raster image"
        );
    }

    handle_b.disconnect().await.expect("final disconnect B");
    handle_a.disconnect().await.expect("final disconnect A");
    handle_b.shutdown().await.expect("shutdown B");
    handle_a.shutdown().await.expect("shutdown A");
    log_task_a.abort();
    tokio::time::sleep(Duration::from_millis(100)).await;
    let _ = tokio::fs::remove_dir_all(&dir_a).await;
    let _ = tokio::fs::remove_dir_all(&dir_b).await;
}
