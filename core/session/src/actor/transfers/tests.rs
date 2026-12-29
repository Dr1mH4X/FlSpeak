use super::super::*;
use super::*;
use crate::actor::test_support::*;

const SELF_AVATAR_PNG: [u8; 16] = [
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
];

fn install_self_client(actor: &mut Actor, uid: &str) {
    actor.self_client_id = Some(1);
    actor.directory.set_snapshot_for_test(
        Vec::new(),
        vec![ClientView::from(ClientInfo {
            uid: Some(uid.to_string()),
            ..client_info(1, 5, "Self")
        })],
    );
}

#[tokio::test]
async fn active_download_is_cancelled_promptly_on_disconnect() {
    tokio::task::LocalSet::new()
        .run_until(async {
            let mut actor = audio_actor();
            let (reply, rx) = oneshot::channel();
            let info = FileDownloadInfo {
                client_file_transfer_id: 1,
                server_file_transfer_id: 1,
                file_transfer_key: "key".into(),
                port: 30033,
                size: 100,
                seek_position: 0,
                ip: None,
            };
            actor.finish_server_image(
                Ok(NegotiatedImage::Tcp {
                    host: "127.0.0.1".into(),
                    info,
                }),
                reply,
            );
            // 立即失效
            actor.invalidate_handlers();
            let outcome = tokio::time::timeout(Duration::from_millis(200), rx)
                .await
                .expect("should not hang for 20 seconds")
                .expect("channel not dropped");
            assert!(matches!(
                outcome,
                Err(ImageFetchError::Permanent(SessionError::NotConnected))
            ));
        })
        .await;
}

#[tokio::test]
async fn image_queue_is_bounded_and_invalidated_with_the_connection() {
    let mut actor = audio_actor();
    let client = Client::new(
        tsclient_rs::generateIdentity(0),
        "127.0.0.1:9987".into(),
        "test".into(),
        Default::default(),
    );
    actor.client = Some(Arc::new(client));
    actor.transfer_target = Some(ServerTarget {
        host: "127.0.0.1".into(),
        port: 9987,
    });
    let mut replies = Vec::new();
    for _ in 0..IMAGE_QUEUE_CAPACITY {
        let (reply, result) = oneshot::channel();
        actor.media.enqueue_image("/avatar_test", reply, 0);
        replies.push(result);
    }
    let (reply, result) = oneshot::channel();
    actor.media.enqueue_image("/avatar_test", reply, 0);
    assert!(matches!(
        result.await.unwrap(),
        Err(ImageFetchError::Transient(ImageTransientReason::QueueFull))
    ));
    actor.invalidate_handlers();
    assert!(actor.media.pending_images.is_empty());
    for result in replies {
        assert!(matches!(
            result.await.unwrap(),
            Err(ImageFetchError::Permanent(SessionError::NotConnected))
        ));
    }
}

#[test]
fn avatar_paths_use_tsclient_rs_for_ts3_and_ts6_uids() {
    let ts3_uid = base64::engine::general_purpose::STANDARD.encode((0_u8..20).collect::<Vec<_>>());
    assert_eq!(
        tsclient_rs::avatar_file_name(&ts3_uid).unwrap(),
        "avatar_aaabacadaeafagahaiajakalamanaoapbabbbcbd"
    );
    assert_eq!(
        tsclient_rs::classic_avatar_path(&ts3_uid).unwrap(),
        "/avatar_aaabacadaeafagahaiajakalamanaoapbabbbcbd"
    );
    assert_eq!(
        tsclient_rs::s3_avatar_path(&ts3_uid).unwrap(),
        "/avatar_aaabacadaeafagahaiajakalamanaoapbabbbcbd"
    );
    let ts6_uid = base64::engine::general_purpose::STANDARD.encode((0_u8..32).collect::<Vec<_>>());
    assert_eq!(
        tsclient_rs::avatar_file_name(&ts6_uid).unwrap(),
        "avatar_aaabacadaeafagahaiajakalamanaoapbabbbcbdbebfbgbhbibjbkblbmbnbobp"
    );
    assert_eq!(
        tsclient_rs::classic_avatar_path(&ts6_uid).unwrap(),
        "/avatar_aaabacadaeafagahaiajakalamanaoapbabbbcbdbebfbgbhbibjbkblbmbnbobp"
    );
    assert_eq!(
        tsclient_rs::s3_avatar_path(&ts6_uid).unwrap(),
        "/avatar_aaabacadaeafagahaiajakalamanaoapbabbbcbdbebfbgbhbibjbkblbmbnbobp"
    );
    for invalid in ["", "../avatar", "https://example.com/a.png", "YQ="] {
        assert!(tsclient_rs::avatar_file_name(invalid).is_err());
    }
    assert_eq!(tsclient_rs::classic_icon_path(12345), "/icon_12345");
    assert_eq!(tsclient_rs::s3_icon_path(12345), "/icons/icon_12345");
}

#[tokio::test]
async fn upload_reader_preserves_exact_payload() {
    use tokio::io::AsyncReadExt;

    let dir = std::env::temp_dir().join("flspeak-transfer-payload-test");
    let path = dir.join("payload.bin");
    let _ = tokio::fs::remove_dir_all(&dir).await;
    tokio::fs::create_dir_all(&dir).await.unwrap();
    tokio::fs::write(&path, b"hello").await.unwrap();

    let file = tokio::fs::File::open(&path).await.unwrap();
    let (events, _) = broadcast::channel(8);
    let mut reader = ProgressReader::new(file, 1, 5, events);
    let mut output = Vec::new();
    reader.read_to_end(&mut output).await.unwrap();

    assert_eq!(output, b"hello");

    let _ = tokio::fs::remove_dir_all(&dir).await;
}

#[tokio::test]
async fn server_icon_cache_dedupes_fetches_and_clears_on_zero_icon_id() {
    tokio::task::LocalSet::new()
        .run_until(async {
            let temp = std::env::temp_dir().join(format!(
                "flspeak-actor-server-icon-{:x}",
                rand::random::<u64>()
            ));
            let _ = std::fs::create_dir_all(&temp);
            let mut actor = audio_actor();
            actor.store_path = temp.join("preferences.json");
            let mut events = actor.events.subscribe();
            actor.active_server_id = Some("127.0.0.1:9987".into());

            // 模拟首次收到有效服务器图标 id 触发入队并完成下载
            actor.sync_server_icon("127.0.0.1:9987".into(), Some(12345));
            assert_eq!(
                actor.media.fetching_server_icon,
                Some((actor.connection_epoch, "127.0.0.1:9987".into(), 12345))
            );
            assert_eq!(actor.media.pending_images.len(), 1);
            let pending = actor.media.pending_images.pop_front().unwrap();
            assert_eq!(pending.remote_path, "/icon_12345");
            let _ = pending.reply.send(Ok(vec![137, 80, 78, 71]));
            let signal = actor.signal_rx.recv().await.unwrap();
            actor.handle_signal(signal).await;

            assert!(actor.media.fetching_server_icon.is_none());
            assert_eq!(
                actor.media.icons.server_icon_id("127.0.0.1:9987"),
                Some(12345)
            );

            // 重复收到相同 icon_id 不重复入队
            actor.sync_server_icon("127.0.0.1:9987".into(), Some(12345));
            assert!(actor.media.pending_images.is_empty());

            // 收到 None（tsclient-rs 将 virtualserver_icon_id=0 规范为 None）时清除缓存并广播清除事件
            actor
                .handle_signal(SessionSignal::ServerInfoUpdated {
                    epoch: actor.connection_epoch,
                    icon_id: None,
                })
                .await;
            assert!(actor.media.icons.server_icon_id("127.0.0.1:9987").is_none());
            assert!(
                crate::media::IconCache::load(&actor.store_path, &["127.0.0.1:9987"]).is_empty()
            );

            let updates: Vec<(String, Option<Vec<u8>>)> =
                std::iter::from_fn(|| events.try_recv().ok())
                    .filter_map(|ev| match ev {
                        SessionEvent::ServerIconUpdated { server_id, bytes } => {
                            Some((server_id, bytes))
                        }
                        _ => None,
                    })
                    .collect();
            assert_eq!(
                updates,
                vec![
                    ("127.0.0.1:9987".into(), Some(vec![137, 80, 78, 71])),
                    ("127.0.0.1:9987".into(), None),
                ]
            );
            actor.media.icon_disk.flush().await;

            let _ = std::fs::remove_dir_all(&temp);
        })
        .await;
}

#[tokio::test]
async fn channel_icon_cache_dedupes_in_flight_and_serves_disk_hits_per_server() {
    tokio::task::LocalSet::new()
        .run_until(async {
            let temp = std::env::temp_dir().join(format!(
                "flspeak-actor-channel-icon-{:x}",
                rand::random::<u64>()
            ));
            let _ = std::fs::create_dir_all(&temp);
            let mut actor = audio_actor();
            actor.store_path = temp.join("preferences.json");
            actor.active_server_id = Some("a.example:9987".into());

            // 未命中时并发请求同一 (server_id, icon_id) 只入队一次
            let (reply_a, rx_a) = oneshot::channel();
            let (reply_b, rx_b) = oneshot::channel();
            actor.fetch_channel_icon(777, reply_a);
            actor.fetch_channel_icon(777, reply_b);
            let disk_signal = actor.signal_rx.recv().await.unwrap();
            actor.handle_signal(disk_signal).await;
            assert_eq!(actor.media.pending_images.len(), 1);
            let pending = actor.media.pending_images.pop_front().unwrap();
            assert_eq!(pending.remote_path, "/icon_777");
            let _ = pending.reply.send(Ok(vec![1, 2, 3, 4]));
            let signal = actor.signal_rx.recv().await.unwrap();
            actor.handle_signal(signal).await;

            assert_eq!(rx_a.await.unwrap().unwrap(), vec![1, 2, 3, 4]);
            assert_eq!(rx_b.await.unwrap().unwrap(), vec![1, 2, 3, 4]);

            // 同服再次请求经异步磁盘队列直接命中磁盘缓存，不再入队网络拉取
            let (reply_hit, rx_hit) = oneshot::channel();
            actor.fetch_channel_icon(777, reply_hit);
            let hit_signal = actor.signal_rx.recv().await.unwrap();
            actor.handle_signal(hit_signal).await;
            assert!(actor.media.pending_images.is_empty());
            assert_eq!(rx_hit.await.unwrap().unwrap(), vec![1, 2, 3, 4]);

            // 切服后相同 icon_id 不串图，重新入队拉取
            actor.active_server_id = Some("b.example:9987".into());
            let (reply_other, rx_other) = oneshot::channel();
            actor.fetch_channel_icon(777, reply_other);
            let other_disk_signal = actor.signal_rx.recv().await.unwrap();
            actor.handle_signal(other_disk_signal).await;
            assert_eq!(actor.media.pending_images.len(), 1);
            let pending_other = actor.media.pending_images.pop_front().unwrap();
            let _ = pending_other.reply.send(Ok(vec![9, 9, 9]));
            let signal_other = actor.signal_rx.recv().await.unwrap();
            actor.handle_signal(signal_other).await;
            assert_eq!(rx_other.await.unwrap().unwrap(), vec![9, 9, 9]);
            actor.media.icon_disk.flush().await;

            let _ = std::fs::remove_dir_all(&temp);
        })
        .await;
}

struct StallFirstFtInit {
    started: Arc<tokio::sync::Notify>,
    calls: Arc<std::sync::atomic::AtomicUsize>,
}

impl tsclient_rs::LineMiddleware for StallFirstFtInit {
    fn wrap(&self, _: tsclient_rs::LineSender) -> tsclient_rs::LineSender {
        let started = Arc::clone(&self.started);
        let calls = Arc::clone(&self.calls);
        Arc::new(
            move |line: tsclient_rs::CommandLine, _opts: tsclient_rs::LineOptions| {
                let started = Arc::clone(&started);
                let calls = Arc::clone(&calls);
                Box::pin(async move {
                    if line.text.starts_with("ftinitdownload ")
                        && calls.fetch_add(1, Ordering::SeqCst) == 0
                    {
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
async fn icon_negotiation_requeues_when_preempted_by_control_command() {
    tokio::task::LocalSet::new()
        .run_until(async {
            let started = Arc::new(tokio::sync::Notify::new());
            let calls = Arc::new(std::sync::atomic::AtomicUsize::new(0));
            let client = Client::new(
                tsclient_rs::generateIdentity(0),
                "127.0.0.1:9987".into(),
                "test".into(),
                tsclient_rs::ClientOptions {
                    line_middleware: vec![Box::new(StallFirstFtInit {
                        started: Arc::clone(&started),
                        calls: Arc::clone(&calls),
                    })],
                    ..Default::default()
                },
            );
            client.mark_connected();
            let temp = std::env::temp_dir().join(format!(
                "flspeak-actor-icon-requeue-{:x}",
                rand::random::<u64>()
            ));
            let _ = std::fs::create_dir_all(&temp);
            let mut actor = audio_actor();
            actor.store_path = temp.join("preferences.json");
            actor.client = Some(Arc::new(client));
            actor.active_server_id = Some("127.0.0.1:9987".into());
            actor.transfer_target = Some(ServerTarget {
                host: "127.0.0.1".into(),
                port: 9987,
            });
            let (commands, rx) = mpsc::unbounded_channel();
            let task = tokio::task::spawn_local(async move {
                actor.run(rx).await;
            });

            let (reply, result) = oneshot::channel();
            commands
                .send(SessionCommand::FetchIcon {
                    icon_id: 777,
                    reply,
                })
                .unwrap();
            started.notified().await;

            // 控制命令抢占后，图标协商被重新入队而不是直接失败。
            let (ptt_reply, ptt_rx) = oneshot::channel();
            commands
                .send(SessionCommand::SetPttMode {
                    enabled: true,
                    reply: ptt_reply,
                })
                .unwrap();
            tokio::time::timeout(Duration::from_millis(100), ptt_rx)
                .await
                .unwrap()
                .unwrap()
                .unwrap();

            let icon_err = tokio::time::timeout(Duration::from_secs(1), result)
                .await
                .unwrap()
                .unwrap()
                .unwrap_err();
            assert!(
                matches!(icon_err, SessionError::Protocol(ref msg) if msg.contains("denied")),
                "expected second attempt protocol error after requeue, got {icon_err:?}"
            );
            assert_eq!(calls.load(Ordering::SeqCst), 2);

            commands.send(SessionCommand::Shutdown).unwrap();
            task.await.unwrap();
            let _ = std::fs::remove_dir_all(&temp);
        })
        .await;
}

#[tokio::test]
async fn avatar_fetch_skips_transfer_when_hash_is_explicitly_none() {
    tokio::task::LocalSet::new()
        .run_until(async {
            let mut actor = audio_actor();
            actor.active_server_id = Some("a.example:9987".into());
            let ts3_uid = base64::engine::general_purpose::STANDARD.encode([1u8; 20]);
            let ts6_uid = base64::engine::general_purpose::STANDARD.encode([2u8; 32]);

            actor.handle_view_snapshot(
                Vec::new(),
                vec![
                    ClientInfo {
                        uid: Some(ts3_uid.clone()),
                        avatar_hash: None,
                        ..client_info(2, 5, "NoAvatar3")
                    },
                    ClientInfo {
                        uid: Some(ts6_uid.clone()),
                        avatar_hash: None,
                        ..client_info(3, 5, "NoAvatar6")
                    },
                ],
            );

            for uid in [ts3_uid, ts6_uid] {
                let (reply, rx) = oneshot::channel();
                actor.fetch_avatar(uid, reply);
                assert!(actor.media.pending_images.is_empty());
                assert_eq!(rx.await.unwrap().unwrap(), None);
            }
        })
        .await;
}

#[tokio::test]
async fn avatar_fetch_coalesces_misses_and_serves_disk_hits_for_hashed_and_unhashed_paths() {
    tokio::task::LocalSet::new()
        .run_until(async {
            let temp = std::env::temp_dir().join(format!(
                "flspeak-actor-avatar-cache-{:x}",
                rand::random::<u64>()
            ));
            let _ = std::fs::create_dir_all(&temp);
            let mut actor = audio_actor();
            actor.store_path = temp.join("preferences.json");
            actor.active_server_id = Some("a.example:9987".into());

            let ts6_uid = base64::engine::general_purpose::STANDARD.encode([7u8; 32]);
            let fallback_uid = base64::engine::general_purpose::STANDARD.encode([8u8; 20]);

            actor.handle_view_snapshot(
                Vec::new(),
                vec![ClientInfo {
                    uid: Some(ts6_uid.clone()),
                    avatar_hash: Some("hash_v1".into()),
                    ..client_info(2, 5, "Ts6Peer")
                }],
            );

            // 未命中时并发请求合并为一次远程下载，并带 32 字节 UID 路径
            let (reply_a, rx_a) = oneshot::channel();
            let (reply_b, rx_b) = oneshot::channel();
            actor.fetch_avatar(ts6_uid.clone(), reply_a);
            actor.fetch_avatar(ts6_uid.clone(), reply_b);
            actor.media.avatar_disk.flush().await;
            let disk_signal = actor.signal_rx.recv().await.unwrap();
            actor.handle_signal(disk_signal).await;

            assert_eq!(actor.media.pending_images.len(), 1);
            let pending = actor.media.pending_images.pop_front().unwrap();
            assert_eq!(
                pending.remote_path,
                tsclient_rs::classic_avatar_path(&ts6_uid).unwrap()
            );
            let _ = pending.reply.send(Ok(vec![10, 20, 30]));
            let fetched_signal = actor.signal_rx.recv().await.unwrap();
            actor.handle_signal(fetched_signal).await;
            actor.media.avatar_disk.flush().await;

            assert_eq!(rx_a.await.unwrap().unwrap(), Some(vec![10, 20, 30]));
            assert_eq!(rx_b.await.unwrap().unwrap(), Some(vec![10, 20, 30]));

            // 同服再次请求直接命中磁盘缓存，不再发起传输
            let (reply_hit, rx_hit) = oneshot::channel();
            actor.fetch_avatar(ts6_uid.clone(), reply_hit);
            actor.media.avatar_disk.flush().await;
            let hit_signal = actor.signal_rx.recv().await.unwrap();
            actor.handle_signal(hit_signal).await;
            assert!(actor.media.pending_images.is_empty());
            assert_eq!(rx_hit.await.unwrap().unwrap(), Some(vec![10, 20, 30]));

            // 未知 hash 时退回无 hash 路径落盘并命中
            let (reply_fb, rx_fb) = oneshot::channel();
            actor.fetch_avatar(fallback_uid.clone(), reply_fb);
            actor.media.avatar_disk.flush().await;
            let fb_disk_signal = actor.signal_rx.recv().await.unwrap();
            actor.handle_signal(fb_disk_signal).await;
            let fb_pending = actor.media.pending_images.pop_front().unwrap();
            let _ = fb_pending.reply.send(Ok(vec![55, 66]));
            let fb_fetched = actor.signal_rx.recv().await.unwrap();
            actor.handle_signal(fb_fetched).await;
            actor.media.avatar_disk.flush().await;
            assert_eq!(rx_fb.await.unwrap().unwrap(), Some(vec![55, 66]));
            assert_eq!(
                crate::media::load_avatar_hit(
                    &actor.store_path,
                    "a.example:9987",
                    &fallback_uid,
                    None
                ),
                Some(vec![55, 66])
            );

            let _ = std::fs::remove_dir_all(&temp);
        })
        .await;
}

#[tokio::test]
async fn avatar_hash_changes_invalidate_disk_cache_and_emit_events() {
    tokio::task::LocalSet::new()
        .run_until(async {
            let temp = std::env::temp_dir().join(format!(
                "flspeak-actor-avatar-events-{:x}",
                rand::random::<u64>()
            ));
            let _ = std::fs::create_dir_all(&temp);
            let mut actor = audio_actor();
            actor.store_path = temp.join("preferences.json");
            actor.active_server_id = Some("a.example:9987".into());
            let mut events = actor.events.subscribe();

            let uid = base64::engine::general_purpose::STANDARD.encode([3u8; 20]);
            crate::media::save_avatar(&actor.store_path, "a.example:9987", &uid, Some("h1"), &[1])
                .unwrap();

            let drain_avatar_updates = |rx: &mut broadcast::Receiver<SessionEvent>| -> Vec<String> {
                std::iter::from_fn(|| rx.try_recv().ok())
                    .filter_map(|event| match event {
                        SessionEvent::AvatarUpdated { uid } => Some(uid),
                        _ => None,
                    })
                    .collect()
            };

            // 1. 首次快照建立已知 hash，不误触发 AvatarUpdated
            actor.handle_view_snapshot(
                Vec::new(),
                vec![ClientInfo {
                    uid: Some(uid.clone()),
                    avatar_hash: Some("h1".into()),
                    ..client_info(2, 5, "Alice")
                }],
            );
            assert!(drain_avatar_updates(&mut events).is_empty());

            // 2. 仅昵称变化（Patch::Unchanged 以及同值 Patch::Set("h1")）均不清理缓存、不触发事件
            actor
                .handle_signal(SessionSignal::ClientUpdated {
                    epoch: actor.connection_epoch,
                    event: Box::new(tsclient_rs::ClientUpdatedEvent {
                        id: 2,
                        changes: tsclient_rs::ClientChanges {
                            nickname: Some("Alice2".into()),
                            avatar_hash: tsclient_rs::Patch::Unchanged,
                            ..Default::default()
                        },
                        current: Some(ClientInfo {
                            uid: Some(uid.clone()),
                            avatar_hash: Some("h1".into()),
                            ..client_info(2, 5, "Alice2")
                        }),
                        invoker_id: 0,
                        invoker_name: String::new(),
                        invoker_uid: String::new(),
                    }),
                })
                .await;
            actor
                .handle_signal(SessionSignal::ClientUpdated {
                    epoch: actor.connection_epoch,
                    event: Box::new(tsclient_rs::ClientUpdatedEvent {
                        id: 2,
                        changes: tsclient_rs::ClientChanges {
                            avatar_hash: tsclient_rs::Patch::Set("h1".into()),
                            ..Default::default()
                        },
                        current: Some(ClientInfo {
                            uid: Some(uid.clone()),
                            avatar_hash: Some("h1".into()),
                            ..client_info(2, 5, "Alice2")
                        }),
                        invoker_id: 0,
                        invoker_name: String::new(),
                        invoker_uid: String::new(),
                    }),
                })
                .await;
            assert!(drain_avatar_updates(&mut events).is_empty());
            assert_eq!(
                crate::media::load_avatar_hit(
                    &actor.store_path,
                    "a.example:9987",
                    &uid,
                    Some("h1")
                ),
                Some(vec![1])
            );

            // 3. hash 从 h1 变为 h2：清理旧磁盘缓存并广播 AvatarUpdated
            actor
                .handle_signal(SessionSignal::ClientUpdated {
                    epoch: actor.connection_epoch,
                    event: Box::new(tsclient_rs::ClientUpdatedEvent {
                        id: 2,
                        changes: tsclient_rs::ClientChanges {
                            avatar_hash: tsclient_rs::Patch::Set("h2".into()),
                            ..Default::default()
                        },
                        current: Some(ClientInfo {
                            uid: Some(uid.clone()),
                            avatar_hash: Some("h2".into()),
                            ..client_info(2, 5, "Alice2")
                        }),
                        invoker_id: 0,
                        invoker_name: String::new(),
                        invoker_uid: String::new(),
                    }),
                })
                .await;
            actor.media.avatar_disk.flush().await;
            assert_eq!(drain_avatar_updates(&mut events), vec![uid.clone()]);
            assert_eq!(
                crate::media::load_avatar_hit(
                    &actor.store_path,
                    "a.example:9987",
                    &uid,
                    Some("h1")
                ),
                None
            );

            // 4. 写入新 h2 后通过 ClientUpdated(Patch::Clear) 清空为 None：清理 h2 磁盘缓存并广播 AvatarUpdated
            crate::media::save_avatar(&actor.store_path, "a.example:9987", &uid, Some("h2"), &[2])
                .unwrap();
            actor
                .handle_signal(SessionSignal::ClientUpdated {
                    epoch: actor.connection_epoch,
                    event: Box::new(tsclient_rs::ClientUpdatedEvent {
                        id: 2,
                        changes: tsclient_rs::ClientChanges {
                            avatar_hash: tsclient_rs::Patch::Clear,
                            ..Default::default()
                        },
                        current: Some(ClientInfo {
                            uid: Some(uid.clone()),
                            avatar_hash: None,
                            ..client_info(2, 5, "Alice2")
                        }),
                        invoker_id: 0,
                        invoker_name: String::new(),
                        invoker_uid: String::new(),
                    }),
                })
                .await;
            actor.media.avatar_disk.flush().await;
            assert_eq!(drain_avatar_updates(&mut events), vec![uid.clone()]);
            assert_eq!(
                crate::media::load_avatar_hit(
                    &actor.store_path,
                    "a.example:9987",
                    &uid,
                    Some("h2")
                ),
                None
            );

            // 5. ClientJoined 从 None 新增为 h3：触发 AvatarUpdated
            actor
                .handle_signal(SessionSignal::ClientJoined {
                    epoch: actor.connection_epoch,
                    client: ClientView::from(ClientInfo {
                        uid: Some(uid.clone()),
                        avatar_hash: Some("h3".into()),
                        ..client_info(9, 5, "Alice")
                    }),
                    avatar_hash: Some("h3".into()),
                })
                .await;
            assert_eq!(drain_avatar_updates(&mut events), vec![uid]);

            let _ = std::fs::remove_dir_all(&temp);
        })
        .await;
}

#[tokio::test]
async fn avatar_join_records_flag_and_hash_join_emits() {
    let mut actor = audio_actor();
    let mut events = actor.events.subscribe();

    let unknown_uid = "KqXRNkJgnzjGFbp0GTCPJN1ODJY=";
    actor.sync_avatar_hash_from_join(unknown_uid, None);
    assert_eq!(actor.media.avatar_hashes.get(unknown_uid), Some(&None));
    assert!(events.try_recv().is_err());

    actor.sync_avatar_hash_from_join("hashed-uid", Some("hash".into()));
    assert_eq!(
        actor.media.avatar_hashes.get("hashed-uid"),
        Some(&Some("hash".into()))
    );
    assert!(matches!(
        events.try_recv(),
        Ok(SessionEvent::AvatarUpdated { uid }) if uid == "hashed-uid"
    ));
}

#[tokio::test]
async fn avatar_upload_preseed_writes_new_hash_and_same_hash_echo_is_noop() {
    tokio::task::LocalSet::new()
        .run_until(async {
            let temp = std::env::temp_dir().join(format!(
                "flspeak-actor-avatar-upload-{:x}",
                rand::random::<u64>()
            ));
            let _ = std::fs::create_dir_all(&temp);
            let mut actor = audio_actor();
            actor.store_path = temp.join("preferences.json");
            actor.active_server_id = Some("a.example:9987".into());
            let mut events = actor.events.subscribe();
            let uid = "avatar-uid";
            let md5 = "0123456789abcdef0123456789abcdef";
            actor.media.avatar_negative_cache.insert(uid.to_string());

            actor.apply_avatar_upload(uid, md5.into(), vec![7, 8, 9]);
            actor.media.avatar_disk.flush().await;
            assert!(!actor.media.avatar_negative_cache.contains(uid));

            assert_eq!(
                crate::media::load_avatar_hit(&actor.store_path, "a.example:9987", uid, Some(md5)),
                Some(vec![7, 8, 9])
            );
            assert!(matches!(
                events.try_recv(),
                Ok(SessionEvent::AvatarUpdated { uid: ref updated }) if updated == uid
            ));

            // 服务器回显相同 hash：不重复广播，也不删除刚写入的缓存
            actor.record_avatar_hash(uid, Some(md5.into()), true);
            actor.media.avatar_disk.flush().await;
            assert!(events.try_recv().is_err());
            assert_eq!(
                crate::media::load_avatar_hit(&actor.store_path, "a.example:9987", uid, Some(md5)),
                Some(vec![7, 8, 9])
            );

            // 显式重传同一张图仍刷新一次 UI
            actor.apply_avatar_upload(uid, md5.into(), vec![7, 8, 9]);
            actor.media.avatar_disk.flush().await;
            assert!(matches!(
                events.try_recv(),
                Ok(SessionEvent::AvatarUpdated { uid: ref updated }) if updated == uid
            ));

            let _ = std::fs::remove_dir_all(&temp);
        })
        .await;
}

#[tokio::test]
async fn avatar_upload_preseed_is_visible_to_the_next_disk_load() {
    tokio::task::LocalSet::new()
        .run_until(async {
            let temp = std::env::temp_dir().join(format!(
                "flspeak-actor-avatar-order-{:x}",
                rand::random::<u64>()
            ));
            let _ = std::fs::create_dir_all(&temp);
            let mut actor = audio_actor();
            actor.store_path = temp.join("preferences.json");
            actor.active_server_id = Some("a.example:9987".into());
            let uid = "avatar-uid";
            let md5 = "0123456789abcdef0123456789abcdef";

            actor.apply_avatar_upload(uid, md5.into(), vec![1, 2, 3]);

            // 不等待 flush：remove -> save 必须排在这次 load 之前。
            let (tx, rx) = oneshot::channel();
            actor.media.avatar_disk.load_hit(
                actor.store_path.clone(),
                "a.example:9987".into(),
                uid.into(),
                Some(md5.into()),
                move |bytes| {
                    let _ = tx.send(bytes);
                },
            );
            assert_eq!(rx.await.unwrap(), Some(vec![1, 2, 3]));

            let _ = std::fs::remove_dir_all(&temp);
        })
        .await;
}

#[tokio::test]
async fn avatar_delete_preseed_clears_cache_and_is_idempotent() {
    tokio::task::LocalSet::new()
        .run_until(async {
            let temp = std::env::temp_dir().join(format!(
                "flspeak-actor-avatar-delete-{:x}",
                rand::random::<u64>()
            ));
            let _ = std::fs::create_dir_all(&temp);
            let mut actor = audio_actor();
            actor.store_path = temp.join("preferences.json");
            actor.active_server_id = Some("a.example:9987".into());
            let mut events = actor.events.subscribe();
            let uid = "avatar-uid";
            let md5 = "0123456789abcdef0123456789abcdef";

            actor.apply_avatar_upload(uid, md5.into(), vec![4, 5]);
            actor.media.avatar_disk.flush().await;
            let _ = events.try_recv();
            actor.media.avatar_negative_cache.insert(uid.to_string());

            actor.apply_avatar_delete(uid);
            actor.media.avatar_disk.flush().await;
            assert!(matches!(
                events.try_recv(),
                Ok(SessionEvent::AvatarUpdated { uid: ref updated }) if updated == uid
            ));
            assert!(!actor.media.avatar_negative_cache.contains(uid));
            assert_eq!(
                crate::media::load_avatar_hit(&actor.store_path, "a.example:9987", uid, Some(md5)),
                None
            );

            actor.apply_avatar_delete(uid);
            actor.media.avatar_disk.flush().await;
            assert!(events.try_recv().is_err());

            let _ = std::fs::remove_dir_all(&temp);
        })
        .await;
}

#[tokio::test]
async fn self_avatar_upload_saves_snapshot_and_delete_clears_it() {
    tokio::task::LocalSet::new()
        .run_until(async {
            let temp = std::env::temp_dir().join(format!(
                "flspeak-actor-self-avatar-upload-{:x}",
                rand::random::<u64>()
            ));
            let _ = std::fs::create_dir_all(&temp);
            let mut actor = audio_actor();
            actor.store_path = temp.join("preferences.json");
            actor.active_server_id = Some("a.example:9987".into());
            let uid = "self-avatar-uid";

            actor.apply_avatar_upload(
                uid,
                "0123456789abcdef0123456789abcdef".into(),
                SELF_AVATAR_PNG.to_vec(),
            );
            actor.media.avatar_disk.flush().await;
            assert_eq!(
                crate::media::load_self_avatar_snapshot(&actor.store_path, "default"),
                Some(SELF_AVATAR_PNG.to_vec())
            );

            actor.apply_avatar_delete(uid);
            actor.media.avatar_disk.flush().await;
            assert_eq!(
                crate::media::load_self_avatar_snapshot(&actor.store_path, "default"),
                None
            );

            let _ = std::fs::remove_dir_all(&temp);
        })
        .await;
}

#[tokio::test]
async fn fetched_self_avatar_updates_snapshot_and_disconnect_keeps_it() {
    tokio::task::LocalSet::new()
        .run_until(async {
            let temp = std::env::temp_dir().join(format!(
                "flspeak-actor-self-avatar-fetch-{:x}",
                rand::random::<u64>()
            ));
            let _ = std::fs::create_dir_all(&temp);
            let mut actor = audio_actor();
            actor.store_path = temp.join("preferences.json");
            actor.active_server_id = Some("a.example:9987".into());
            let uid = "self-avatar-uid";
            install_self_client(&mut actor, uid);

            let (reply, rx) = oneshot::channel();
            actor.media.in_flight_avatars.insert(
                (
                    actor.connection_epoch,
                    "a.example:9987".into(),
                    uid.into(),
                    0,
                ),
                vec![reply],
            );
            actor.handle_avatar_fetched(AvatarFetchOutcome {
                epoch: actor.connection_epoch,
                server_id: "a.example:9987".into(),
                uid: uid.into(),
                revision: 0,
                avatar_hash: Some("h1".into()),
                remote_path: "/avatar_self".into(),
                attempt: 0,
                result: Ok(SELF_AVATAR_PNG.to_vec()),
            });
            actor.media.avatar_disk.flush().await;
            assert_eq!(rx.await.unwrap().unwrap(), Some(SELF_AVATAR_PNG.to_vec()));
            assert_eq!(
                crate::media::load_self_avatar_snapshot(&actor.store_path, "default"),
                Some(SELF_AVATAR_PNG.to_vec())
            );

            actor.media.reset_avatar_session_state();
            actor.media.avatar_disk.flush().await;
            assert_eq!(
                crate::media::load_self_avatar_snapshot(&actor.store_path, "default"),
                Some(SELF_AVATAR_PNG.to_vec())
            );

            let _ = std::fs::remove_dir_all(&temp);
        })
        .await;
}

#[tokio::test]
async fn self_avatar_disk_hit_writes_snapshot_and_missing_fetch_keeps_it() {
    tokio::task::LocalSet::new()
        .run_until(async {
            let temp = std::env::temp_dir().join(format!(
                "flspeak-actor-self-avatar-hit-{:x}",
                rand::random::<u64>()
            ));
            let _ = std::fs::create_dir_all(&temp);
            let mut actor = audio_actor();
            actor.store_path = temp.join("preferences.json");
            actor.active_server_id = Some("a.example:9987".into());
            let uid = "self-avatar-uid";
            install_self_client(&mut actor, uid);

            let (reply, rx) = oneshot::channel();
            actor.media.in_flight_avatars.insert(
                (
                    actor.connection_epoch,
                    "a.example:9987".into(),
                    uid.into(),
                    0,
                ),
                vec![reply],
            );
            actor.handle_avatar_disk_loaded(AvatarDiskLoad {
                epoch: actor.connection_epoch,
                server_id: "a.example:9987".into(),
                uid: uid.into(),
                revision: 0,
                avatar_hash: Some("h1".into()),
                remote_path: "/avatar_self".into(),
                bytes: Some(SELF_AVATAR_PNG.to_vec()),
            });
            actor.media.avatar_disk.flush().await;
            assert_eq!(rx.await.unwrap().unwrap(), Some(SELF_AVATAR_PNG.to_vec()));
            assert_eq!(
                crate::media::load_self_avatar_snapshot(&actor.store_path, "default"),
                Some(SELF_AVATAR_PNG.to_vec())
            );

            let (reply, rx) = oneshot::channel();
            actor.media.in_flight_avatars.insert(
                (
                    actor.connection_epoch,
                    "a.example:9987".into(),
                    uid.into(),
                    0,
                ),
                vec![reply],
            );
            actor.handle_avatar_fetched(AvatarFetchOutcome {
                epoch: actor.connection_epoch,
                server_id: "a.example:9987".into(),
                uid: uid.into(),
                revision: 0,
                avatar_hash: Some("h1".into()),
                remote_path: "/avatar_self".into(),
                attempt: 0,
                result: Err(ImageFetchError::NotFound("gone".into())),
            });
            actor.media.avatar_disk.flush().await;
            assert!(rx.await.unwrap().unwrap().is_none());
            assert_eq!(
                crate::media::load_self_avatar_snapshot(&actor.store_path, "default"),
                Some(SELF_AVATAR_PNG.to_vec())
            );

            let _ = std::fs::remove_dir_all(&temp);
        })
        .await;
}

#[tokio::test]
async fn non_default_connected_identity_self_avatar_is_isolated_from_default_slot() {
    const WORK_PNG_UPLOAD: [u8; 16] = [
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44,
        0x53,
    ];
    const WORK_PNG_FETCH: [u8; 16] = [
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44,
        0x54,
    ];
    const WORK_PNG_DISK_HIT: [u8; 16] = [
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44,
        0x55,
    ];

    tokio::task::LocalSet::new()
        .run_until(async {
            let temp = std::env::temp_dir().join(format!(
                "flspeak-actor-self-avatar-slot-iso-{:x}",
                rand::random::<u64>()
            ));
            let _ = std::fs::create_dir_all(&temp);
            let store_path = temp.join("preferences.json");
            crate::media::save_self_avatar_snapshot(&store_path, "default", &SELF_AVATAR_PNG)
                .unwrap();

            let mut actor = audio_actor();
            actor.store_path = store_path.clone();
            actor.active_server_id = Some("work.example:9987".into());
            actor.active_connection_identity_id = Some("id-work".into());
            let uid = base64::engine::general_purpose::STANDARD.encode([9u8; 20]);
            install_self_client(&mut actor, &uid);

            // 1. Upload writes only to id-work slot; default slot stays intact.
            actor.apply_avatar_upload(
                &uid,
                "11111111111111111111111111111111".into(),
                WORK_PNG_UPLOAD.to_vec(),
            );
            actor.media.avatar_disk.flush().await;
            assert_eq!(
                crate::media::load_self_avatar_snapshot(&store_path, "id-work"),
                Some(WORK_PNG_UPLOAD.to_vec())
            );
            assert_eq!(
                crate::media::load_self_avatar_snapshot(&store_path, "default"),
                Some(SELF_AVATAR_PNG.to_vec())
            );

            // 2. Remote fetch writes only to id-work slot.
            let rev = actor.media.avatar_revision(&uid);
            let (reply, rx) = oneshot::channel();
            actor.media.in_flight_avatars.insert(
                (
                    actor.connection_epoch,
                    "work.example:9987".into(),
                    uid.clone(),
                    rev,
                ),
                vec![reply],
            );
            actor.handle_avatar_fetched(AvatarFetchOutcome {
                epoch: actor.connection_epoch,
                server_id: "work.example:9987".into(),
                uid: uid.clone(),
                revision: rev,
                avatar_hash: Some("h2".into()),
                remote_path: "/avatar_work".into(),
                attempt: 0,
                result: Ok(WORK_PNG_FETCH.to_vec()),
            });
            actor.media.avatar_disk.flush().await;
            assert_eq!(rx.await.unwrap().unwrap(), Some(WORK_PNG_FETCH.to_vec()));
            assert_eq!(
                crate::media::load_self_avatar_snapshot(&store_path, "id-work"),
                Some(WORK_PNG_FETCH.to_vec())
            );
            assert_eq!(
                crate::media::load_self_avatar_snapshot(&store_path, "default"),
                Some(SELF_AVATAR_PNG.to_vec())
            );

            // 3. Disk hit writes only to id-work slot.
            let rev = actor.media.avatar_revision(&uid);
            let (reply, rx) = oneshot::channel();
            actor.media.in_flight_avatars.insert(
                (
                    actor.connection_epoch,
                    "work.example:9987".into(),
                    uid.clone(),
                    rev,
                ),
                vec![reply],
            );
            actor.handle_avatar_disk_loaded(AvatarDiskLoad {
                epoch: actor.connection_epoch,
                server_id: "work.example:9987".into(),
                uid: uid.clone(),
                revision: rev,
                avatar_hash: Some("h3".into()),
                remote_path: "/avatar_work".into(),
                bytes: Some(WORK_PNG_DISK_HIT.to_vec()),
            });
            actor.media.avatar_disk.flush().await;
            assert_eq!(rx.await.unwrap().unwrap(), Some(WORK_PNG_DISK_HIT.to_vec()));
            assert_eq!(
                crate::media::load_self_avatar_snapshot(&store_path, "id-work"),
                Some(WORK_PNG_DISK_HIT.to_vec())
            );
            assert_eq!(
                crate::media::load_self_avatar_snapshot(&store_path, "default"),
                Some(SELF_AVATAR_PNG.to_vec())
            );

            // 4. Delete clears only id-work slot; default slot remains untouched.
            actor.apply_avatar_delete(&uid);
            actor.media.avatar_disk.flush().await;
            assert_eq!(
                crate::media::load_self_avatar_snapshot(&store_path, "id-work"),
                None
            );
            assert_eq!(
                crate::media::load_self_avatar_snapshot(&store_path, "default"),
                Some(SELF_AVATAR_PNG.to_vec())
            );

            let _ = std::fs::remove_dir_all(&temp);
        })
        .await;
}

#[test]
fn avatar_error_codes_map_to_typed_session_errors() {
    let server_error = |id: &str| tsclient_rs::Error::ServerError {
        id: id.to_string(),
        server_message: "refused".to_string(),
        extra_message: None,
        failed_permission_id: None,
        failed_permission: None,
    };

    assert!(matches!(
        classify_avatar_error(server_error("2565"), Some(200_000)),
        SessionError::AvatarTooLarge {
            max_bytes: Some(200_000)
        }
    ));
    assert!(matches!(
        classify_avatar_error(server_error("2565"), None),
        SessionError::AvatarTooLarge { max_bytes: None }
    ));
    for id in ["2568", "2049", "2572"] {
        assert!(matches!(
            classify_avatar_error(server_error(id), None),
            SessionError::AvatarPermissionDenied
        ));
    }
    assert!(matches!(
        classify_avatar_error(server_error("524"), None),
        SessionError::AvatarUnavailable
    ));
}

struct AvatarErrorMiddleware {
    code: Arc<std::sync::Mutex<Option<String>>>,
    calls: Arc<std::sync::atomic::AtomicUsize>,
}

impl tsclient_rs::LineMiddleware for AvatarErrorMiddleware {
    fn wrap(&self, _: tsclient_rs::LineSender) -> tsclient_rs::LineSender {
        let code = Arc::clone(&self.code);
        let calls = Arc::clone(&self.calls);
        Arc::new(
            move |line: tsclient_rs::CommandLine, _opts: tsclient_rs::LineOptions| {
                let code = Arc::clone(&code);
                let calls = Arc::clone(&calls);
                Box::pin(async move {
                    if line.text.starts_with("ftinitdownload ") {
                        calls.fetch_add(1, Ordering::SeqCst);
                        let error_id = code.lock().unwrap().clone();
                        return match error_id {
                            Some(id) => Err(tsclient_rs::Error::ServerError {
                                id,
                                server_message: "server failure".into(),
                                extra_message: None,
                                failed_permission_id: None,
                                failed_permission: None,
                            }),
                            None => Err(tsclient_rs::Error::CommandTimeout {
                                command: "ftinitdownload".into(),
                            }),
                        };
                    }
                    Ok(Vec::new())
                })
            },
        )
    }
}

#[tokio::test]
async fn avatar_negative_cache_classifies_errors_and_clears_on_update_or_reconnect() {
    tokio::task::LocalSet::new()
        .run_until(async {
            let temp = std::env::temp_dir().join(format!(
                "flspeak-actor-avatar-neg-{:x}",
                rand::random::<u64>()
            ));
            let _ = std::fs::create_dir_all(&temp);
            let code = Arc::new(std::sync::Mutex::new(Some("2051".to_string())));
            let calls = Arc::new(std::sync::atomic::AtomicUsize::new(0));
            let client = Client::new(
                tsclient_rs::generateIdentity(0),
                "127.0.0.1:9987".into(),
                "test".into(),
                tsclient_rs::ClientOptions {
                    line_middleware: vec![Box::new(AvatarErrorMiddleware {
                        code: Arc::clone(&code),
                        calls: Arc::clone(&calls),
                    })],
                    ..Default::default()
                },
            );
            client.mark_connected();

            let mut actor = audio_actor();
            actor.store_path = temp.join("preferences.json");
            actor.active_server_id = Some("127.0.0.1:9987".into());
            actor.client = Some(Arc::new(client));
            actor.transfer_target = Some(ServerTarget {
                host: "127.0.0.1".into(),
                port: 9987,
            });

            let (commands, rx) = mpsc::unbounded_channel();
            let task = tokio::task::spawn_local(async move {
                actor.run(rx).await;
            });

            let uid_not_found = base64::engine::general_purpose::STANDARD.encode([10u8; 20]);
            let uid_invalid_path = base64::engine::general_purpose::STANDARD.encode([11u8; 20]);
            let uid_perm = base64::engine::general_purpose::STANDARD.encode([12u8; 32]);
            let uid_file_perm = base64::engine::general_purpose::STANDARD.encode([14u8; 20]);
            let uid_generic_perm = base64::engine::general_purpose::STANDARD.encode([15u8; 20]);
            let uid_transient = base64::engine::general_purpose::STANDARD.encode([13u8; 20]);

            // 2051 (FileNotFound) 命中负缓存并返回 Ok(None)
            let (reply, res) = oneshot::channel();
            commands
                .send(SessionCommand::FetchAvatar {
                    uid: uid_not_found.clone(),
                    reply,
                })
                .unwrap();
            assert_eq!(res.await.unwrap().unwrap(), None);
            assert_eq!(calls.load(Ordering::SeqCst), 1);

            // 二次拉取命中内存负缓存，不发起任何 ftinitdownload
            let (reply, res) = oneshot::channel();
            commands
                .send(SessionCommand::FetchAvatar {
                    uid: uid_not_found.clone(),
                    reply,
                })
                .unwrap();
            assert_eq!(res.await.unwrap().unwrap(), None);
            assert_eq!(calls.load(Ordering::SeqCst), 1);

            // 2054 (FileInvalidPath) 与 2568 (PermissionsClientInsufficient) 同样进入负缓存
            *code.lock().unwrap() = Some("2054".into());
            let (reply, res) = oneshot::channel();
            commands
                .send(SessionCommand::FetchAvatar {
                    uid: uid_invalid_path.clone(),
                    reply,
                })
                .unwrap();
            assert_eq!(res.await.unwrap().unwrap(), None);
            assert_eq!(calls.load(Ordering::SeqCst), 2);

            *code.lock().unwrap() = Some("2568".into());
            let (reply, res) = oneshot::channel();
            commands
                .send(SessionCommand::FetchAvatar {
                    uid: uid_perm.clone(),
                    reply,
                })
                .unwrap();
            assert_eq!(res.await.unwrap().unwrap(), None);
            assert_eq!(calls.load(Ordering::SeqCst), 3);

            *code.lock().unwrap() = Some("2049".into());
            let (reply, res) = oneshot::channel();
            commands
                .send(SessionCommand::FetchAvatar {
                    uid: uid_file_perm.clone(),
                    reply,
                })
                .unwrap();
            assert_eq!(res.await.unwrap().unwrap(), None);
            assert_eq!(calls.load(Ordering::SeqCst), 4);

            *code.lock().unwrap() = Some("2572".into());
            let (reply, res) = oneshot::channel();
            commands
                .send(SessionCommand::FetchAvatar {
                    uid: uid_generic_perm.clone(),
                    reply,
                })
                .unwrap();
            assert_eq!(res.await.unwrap().unwrap(), None);
            assert_eq!(calls.load(Ordering::SeqCst), 5);

            // 瞬态超时错误不进入负缓存，向调用方返回 Err 并受服务端/Actor 30 秒冷却保护。
            *code.lock().unwrap() = None;
            let (reply, res) = oneshot::channel();
            commands
                .send(SessionCommand::FetchAvatar {
                    uid: uid_transient.clone(),
                    reply,
                })
                .unwrap();
            assert!(matches!(res.await.unwrap(), Err(SessionError::Timeout)));
            assert_eq!(calls.load(Ordering::SeqCst), 6);

            let (reply, res) = oneshot::channel();
            commands
                .send(SessionCommand::FetchAvatar {
                    uid: uid_transient.clone(),
                    reply,
                })
                .unwrap();
            assert!(matches!(res.await.unwrap(), Err(SessionError::Timeout)));
            assert_eq!(calls.load(Ordering::SeqCst), 6);

            // 不应落盘任何负缓存文件
            assert!(!temp.join("avatars").exists());

            // 收到 avatar_hash 更新后，负缓存被清除并广播 AvatarUpdated
            commands.send(SessionCommand::Shutdown).unwrap();
            task.await.unwrap();

            // 用独立 Actor 验证更新事件与重连清除负缓存
            let mut actor = audio_actor();
            actor.active_server_id = Some("127.0.0.1:9987".into());
            let mut events = actor.events.subscribe();
            actor
                .media
                .avatar_negative_cache
                .insert(uid_not_found.clone());
            actor.media.avatar_negative_cache.insert(uid_perm.clone());

            actor
                .handle_signal(SessionSignal::ClientUpdated {
                    epoch: actor.connection_epoch,
                    event: Box::new(tsclient_rs::ClientUpdatedEvent {
                        id: 4,
                        changes: tsclient_rs::ClientChanges {
                            avatar_hash: tsclient_rs::Patch::Set("fresh_hash".into()),
                            ..Default::default()
                        },
                        current: Some(ClientInfo {
                            uid: Some(uid_not_found.clone()),
                            avatar_hash: Some("fresh_hash".into()),
                            ..client_info(4, 5, "Peer4")
                        }),
                        invoker_id: 0,
                        invoker_name: String::new(),
                        invoker_uid: String::new(),
                    }),
                })
                .await;
            assert!(!actor.media.avatar_negative_cache.contains(&uid_not_found));
            assert!(actor.media.avatar_negative_cache.contains(&uid_perm));
            assert!(matches!(
                events.try_recv(),
                Ok(SessionEvent::AvatarUpdated { uid: ref updated }) if updated == &uid_not_found
            ));

            // 重连失效清理全部会话级负缓存与状态
            actor.invalidate_handlers();
            assert!(actor.media.avatar_negative_cache.is_empty());
            assert!(actor.media.avatar_cooldowns.is_empty());
            assert!(actor.media.avatar_hashes.is_empty());

            let _ = std::fs::remove_dir_all(&temp);
        })
        .await;
}

#[test]
fn channel_icon_retry_delay_classifies_transient_vs_permanent_and_enforces_cap() {
    for attempt in 0..MAX_CHANNEL_ICON_RETRIES {
        let expected = CHANNEL_ICON_RETRY_STEP * u32::from(attempt + 1);
        assert_eq!(
            channel_icon_retry_delay(
                attempt,
                &ImageFetchError::Transient(ImageTransientReason::QueueFull)
            ),
            Some(expected)
        );
        assert_eq!(
            channel_icon_retry_delay(
                attempt,
                &ImageFetchError::Transient(ImageTransientReason::Interrupted)
            ),
            Some(expected)
        );
        assert_eq!(
            channel_icon_retry_delay(
                attempt,
                &ImageFetchError::Transient(ImageTransientReason::ServerBusy("flood".into()))
            ),
            Some(expected)
        );
    }
    assert_eq!(
        channel_icon_retry_delay(
            MAX_CHANNEL_ICON_RETRIES,
            &ImageFetchError::Transient(ImageTransientReason::QueueFull)
        ),
        None
    );
    assert_eq!(
        channel_icon_retry_delay(
            0,
            &ImageFetchError::Transient(ImageTransientReason::Timeout)
        ),
        None
    );
    assert_eq!(
        channel_icon_retry_delay(0, &ImageFetchError::NotFound("missing".into())),
        None
    );
    assert_eq!(
        channel_icon_retry_delay(0, &ImageFetchError::PermissionDenied("denied".into())),
        None
    );
    assert_eq!(
        channel_icon_retry_delay(
            0,
            &ImageFetchError::Permanent(SessionError::Transfer("truncated".into()))
        ),
        None
    );
}

#[tokio::test]
async fn channel_icon_retries_transient_errors_with_linear_backoff_and_stops_on_permanent_or_cap() {
    tokio::task::LocalSet::new()
        .run_until(async {
            let temp = std::env::temp_dir().join(format!(
                "flspeak-actor-icon-backoff-{:x}",
                rand::random::<u64>()
            ));
            let _ = std::fs::create_dir_all(&temp);
            let mut actor = audio_actor();
            actor.store_path = temp.join("preferences.json");
            actor.active_server_id = Some("a.example:9987".into());

            // 1. Transient queue-full error schedules attempt 1 after 300ms backoff and then succeeds.
            let (reply, mut rx) = oneshot::channel();
            actor.fetch_channel_icon(101, reply);
            let disk_signal = actor.signal_rx.recv().await.unwrap();
            actor.handle_signal(disk_signal).await;
            let pending = actor.media.pending_images.pop_front().unwrap();
            let _ = pending.reply.send(Err(ImageFetchError::Transient(
                ImageTransientReason::QueueFull,
            )));
            let signal = actor.signal_rx.recv().await.unwrap();
            actor.handle_signal(signal).await;
            assert!(actor.media.pending_images.is_empty());
            assert!(rx.try_recv().is_err());

            let retry_signal =
                tokio::time::timeout(Duration::from_millis(800), actor.signal_rx.recv())
                    .await
                    .unwrap()
                    .unwrap();
            assert!(matches!(
                retry_signal,
                SessionSignal::RetryChannelIcon {
                    icon_id: 101,
                    attempt: 1,
                    ..
                }
            ));
            actor.handle_signal(retry_signal).await;
            let pending = actor.media.pending_images.pop_front().unwrap();
            let _ = pending.reply.send(Ok(vec![7, 7, 7]));
            let signal = actor.signal_rx.recv().await.unwrap();
            actor.handle_signal(signal).await;
            assert_eq!(rx.await.unwrap().unwrap(), vec![7, 7, 7]);

            // 2. Permanent errors fail immediately without scheduling retries.
            let (reply_perm, rx_perm) = oneshot::channel();
            actor.fetch_channel_icon(202, reply_perm);
            let disk_signal_perm = actor.signal_rx.recv().await.unwrap();
            actor.handle_signal(disk_signal_perm).await;
            let pending = actor.media.pending_images.pop_front().unwrap();
            let _ = pending
                .reply
                .send(Err(ImageFetchError::PermissionDenied("denied".into())));
            let signal = actor.signal_rx.recv().await.unwrap();
            actor.handle_signal(signal).await;
            assert!(rx_perm.await.unwrap().is_err());
            assert!(actor.signal_rx.try_recv().is_err());

            // 3. Reaching MAX_CHANNEL_ICON_RETRIES surfaces the failure instead of scheduling another retry.
            let (reply_cap, rx_cap) = oneshot::channel();
            actor.media.in_flight_channel_icons.insert(
                (actor.connection_epoch, "a.example:9987".into(), 303),
                vec![reply_cap],
            );
            actor.handle_channel_icon_fetched(
                actor.connection_epoch,
                "a.example:9987".into(),
                303,
                MAX_CHANNEL_ICON_RETRIES,
                Err(ImageFetchError::Transient(
                    ImageTransientReason::ServerBusy("524 flood".into()),
                )),
            );
            assert!(matches!(
                rx_cap.await.unwrap(),
                Err(SessionError::Protocol(msg)) if msg.contains("524 flood")
            ));
            actor.media.icon_disk.flush().await;

            let _ = std::fs::remove_dir_all(&temp);
        })
        .await;
}

#[tokio::test]
async fn avatar_retries_transient_queue_errors_and_enforces_30s_three_attempt_cooldown_cleared_by_update_or_reconnect()
 {
    tokio::task::LocalSet::new()
        .run_until(async {
            let temp = std::env::temp_dir().join(format!(
                "flspeak-actor-avatar-cooldown-{:x}",
                rand::random::<u64>()
            ));
            let _ = std::fs::create_dir_all(&temp);
            let mut actor = audio_actor();
            actor.store_path = temp.join("preferences.json");
            actor.active_server_id = Some("a.example:9987".into());

            let uid_transient = base64::engine::general_purpose::STANDARD.encode([21u8; 20]);
            let uid_cooldown = base64::engine::general_purpose::STANDARD.encode([22u8; 20]);

            // 1. Prompt 500ms retry recovers from QueueFull without recording cooldown failures.
            let (reply, mut rx) = oneshot::channel();
            actor.fetch_avatar(uid_transient.clone(), reply);
            actor.media.avatar_disk.flush().await;
            let disk_signal = actor.signal_rx.recv().await.unwrap();
            actor.handle_signal(disk_signal).await;

            let pending = actor.media.pending_images.pop_front().unwrap();
            let _ = pending.reply.send(Err(ImageFetchError::Transient(
                ImageTransientReason::QueueFull,
            )));
            let fetched = actor.signal_rx.recv().await.unwrap();
            actor.handle_signal(fetched).await;
            assert!(rx.try_recv().is_err());

            let retry_signal = tokio::time::timeout(Duration::from_secs(1), actor.signal_rx.recv())
                .await
                .unwrap()
                .unwrap();
            actor.handle_signal(retry_signal).await;
            let pending = actor.media.pending_images.pop_front().unwrap();
            let _ = pending.reply.send(Ok(vec![11, 22, 33]));
            let fetched = actor.signal_rx.recv().await.unwrap();
            actor.handle_signal(fetched).await;
            assert_eq!(rx.await.unwrap().unwrap(), Some(vec![11, 22, 33]));
            assert!(!actor.media.avatar_cooldowns.contains_key(&uid_transient));

            // 2. Three failure attempts trigger ~30s cooldowns and then stop until AvatarUpdated or reconnect.
            for attempt in 1..=MAX_AVATAR_FAILURE_ATTEMPTS {
                let (reply, rx) = oneshot::channel();
                actor.fetch_avatar(uid_cooldown.clone(), reply);
                actor.media.avatar_disk.flush().await;
                let disk_signal = actor.signal_rx.recv().await.unwrap();
                actor.handle_signal(disk_signal).await;
                let pending = actor.media.pending_images.pop_front().unwrap();
                let _ = pending.reply.send(Err(ImageFetchError::Transient(
                    ImageTransientReason::Timeout,
                )));
                let fetched = actor.signal_rx.recv().await.unwrap();
                actor.handle_signal(fetched).await;
                assert!(matches!(rx.await.unwrap(), Err(SessionError::Timeout)));

                {
                    let cooldown = actor.media.avatar_cooldowns.get(&uid_cooldown).unwrap();
                    assert_eq!(cooldown.attempts, attempt);
                    if attempt < MAX_AVATAR_FAILURE_ATTEMPTS {
                        let remaining = cooldown
                            .retry_not_before
                            .unwrap()
                            .saturating_duration_since(tokio::time::Instant::now());
                        assert!(remaining > Duration::from_secs(20));
                    } else {
                        assert!(cooldown.retry_not_before.is_none());
                    }
                }

                // During cooldown (or after attempt 3), immediate fetch returns error without disk/network IO.
                let (reply_blocked, rx_blocked) = oneshot::channel();
                actor.fetch_avatar(uid_cooldown.clone(), reply_blocked);
                assert!(actor.media.pending_images.is_empty());
                assert!(matches!(
                    rx_blocked.await.unwrap(),
                    Err(SessionError::Timeout)
                ));

                if attempt < MAX_AVATAR_FAILURE_ATTEMPTS {
                    actor
                        .media
                        .avatar_cooldowns
                        .get_mut(&uid_cooldown)
                        .unwrap()
                        .retry_not_before =
                        Some(tokio::time::Instant::now() - Duration::from_millis(1));
                }
            }

            // After 3 attempts, cooldown stays locked permanently until update or reconnect.
            let (reply_locked, rx_locked) = oneshot::channel();
            actor.fetch_avatar(uid_cooldown.clone(), reply_locked);
            assert!(actor.media.pending_images.is_empty());
            assert!(matches!(
                rx_locked.await.unwrap(),
                Err(SessionError::Timeout)
            ));

            // AvatarUpdated clears cooldown so the next fetch proceeds cleanly.
            actor
                .handle_signal(SessionSignal::ClientUpdated {
                    epoch: actor.connection_epoch,
                    event: Box::new(tsclient_rs::ClientUpdatedEvent {
                        id: 4,
                        changes: tsclient_rs::ClientChanges {
                            avatar_hash: tsclient_rs::Patch::Set("fresh_after_cooldown".into()),
                            ..Default::default()
                        },
                        current: Some(ClientInfo {
                            uid: Some(uid_cooldown.clone()),
                            avatar_hash: Some("fresh_after_cooldown".into()),
                            ..client_info(4, 5, "Peer4")
                        }),
                        invoker_id: 0,
                        invoker_name: String::new(),
                        invoker_uid: String::new(),
                    }),
                })
                .await;
            assert!(!actor.media.avatar_cooldowns.contains_key(&uid_cooldown));

            let (reply_after_update, rx_after_update) = oneshot::channel();
            actor.fetch_avatar(uid_cooldown.clone(), reply_after_update);
            actor.media.avatar_disk.flush().await;
            let disk_signal = actor.signal_rx.recv().await.unwrap();
            actor.handle_signal(disk_signal).await;
            let pending = actor.media.pending_images.pop_front().unwrap();
            let _ = pending.reply.send(Ok(vec![55]));
            let fetched = actor.signal_rx.recv().await.unwrap();
            actor.handle_signal(fetched).await;
            assert_eq!(rx_after_update.await.unwrap().unwrap(), Some(vec![55]));

            // Reconnect / invalidate_handlers also clears cooldowns.
            actor.media.avatar_cooldowns.insert(
                uid_cooldown.clone(),
                AvatarCooldown {
                    attempts: 3,
                    retry_not_before: None,
                    last_error: SessionError::Timeout,
                },
            );
            actor.invalidate_handlers();
            assert!(actor.media.avatar_cooldowns.is_empty());

            let _ = std::fs::remove_dir_all(&temp);
        })
        .await;
}

#[tokio::test]
async fn media_state_reset_on_disconnect_drains_waiters_and_clears_session_state() {
    let mut media = MediaTransferState::new(&PathBuf::new(), &[]);

    let (active_tx, active_rx) = oneshot::channel();
    media.set_active_image(ActiveImage {
        remote_path: "/icon_1".into(),
        priority: ImagePriority::High,
        negotiation: Box::pin(std::future::pending()),
        reply: active_tx,
        preempt_retries: 1,
    });
    let (pending_tx, pending_rx) = oneshot::channel();
    media.enqueue_image("/icon_2", pending_tx, 0);
    let (chan_tx, chan_rx) = oneshot::channel();
    assert!(media.register_channel_icon_waiter((1, "srv".into(), 10), chan_tx));
    let (avatar_tx, avatar_rx) = oneshot::channel();
    assert!(media.register_avatar_waiter((1, "srv".into(), "u1".into(), 0), avatar_tx));

    media.active_server_icon_id = Some(42);
    media.fetching_server_icon = Some((1, "srv".into(), 42));
    assert!(media.record_avatar_hash("u1", Some("h1".into()), true));
    media.mark_avatar_not_found("u2".into());
    media.avatars_fetched_without_hash.insert("u3".into());
    media.record_avatar_failure_cooldown("u4", &SessionError::Timeout, tokio::time::Instant::now());

    media.reset_on_disconnect();

    assert!(matches!(
        active_rx.await.unwrap(),
        Err(ImageFetchError::Permanent(SessionError::NotConnected))
    ));
    assert!(matches!(
        pending_rx.await.unwrap(),
        Err(ImageFetchError::Permanent(SessionError::NotConnected))
    ));
    assert!(matches!(
        chan_rx.await.unwrap(),
        Err(SessionError::NotConnected)
    ));
    assert!(matches!(
        avatar_rx.await.unwrap(),
        Err(SessionError::NotConnected)
    ));
    assert!(media.active_image.is_none());
    assert!(media.pending_images.is_empty());
    assert!(media.in_flight_channel_icons.is_empty());
    assert!(media.in_flight_avatars.is_empty());
    assert!(media.active_server_icon_id.is_none());
    assert!(media.fetching_server_icon.is_none());
    assert!(media.avatar_hashes.is_empty());
    assert!(media.avatar_negative_cache.is_empty());
    assert!(media.avatar_cooldowns.is_empty());
    assert!(media.avatar_revisions.is_empty());
    assert!(media.avatars_fetched_without_hash.is_empty());
}

#[tokio::test]
async fn media_state_disconnect_and_deep_sleep_reclaim_capacity_without_breaking_avatar_semantics()
{
    let mut media = MediaTransferState::new(&PathBuf::new(), &[]);
    let now = tokio::time::Instant::now();
    for i in 0..32_u32 {
        let (tx, _rx) = oneshot::channel();
        media.enqueue_image(&format!("/icon_{i}"), tx, 0);
        let (chan_tx, _chan_rx) = oneshot::channel();
        assert!(media.register_channel_icon_waiter((1, "srv".into(), i + 1), chan_tx));
        let uid = format!("uid-{i}");
        let (av_tx, _av_rx) = oneshot::channel();
        assert!(media.register_avatar_waiter((1, "srv".into(), uid.clone(), 0), av_tx));
        assert!(media.record_avatar_hash(&uid, Some(format!("h-{i}")), true));
        media.mark_avatar_not_found(format!("neg-{i}"));
        media.record_avatar_failure_cooldown(&uid, &SessionError::Timeout, now);
        media.avatars_fetched_without_hash.insert(uid);
    }

    assert!(media.pending_images.capacity() >= 32);
    assert!(media.in_flight_channel_icons.capacity() >= 32);
    assert!(media.in_flight_avatars.capacity() >= 32);
    assert!(media.avatar_hashes.capacity() >= 32);
    assert!(media.avatar_negative_cache.capacity() >= 32);
    assert!(media.avatar_cooldowns.capacity() >= 32);
    assert!(media.avatar_revisions.capacity() >= 32);
    assert!(media.avatars_fetched_without_hash.capacity() >= 32);

    media.reset_on_disconnect();
    assert_eq!(media.pending_images.capacity(), 0);
    assert_eq!(media.in_flight_channel_icons.capacity(), 0);
    assert_eq!(media.in_flight_avatars.capacity(), 0);
    assert_eq!(media.avatar_hashes.capacity(), 0);
    assert_eq!(media.avatar_negative_cache.capacity(), 0);
    assert_eq!(media.avatar_cooldowns.capacity(), 0);
    assert_eq!(media.avatar_revisions.capacity(), 0);
    assert_eq!(media.avatars_fetched_without_hash.capacity(), 0);

    // 在线会话进入 DeepSleep：已排空的空闲容器回收容量，而头像版本号、已知哈希与冷却计数严格保留。
    let mut actor = audio_actor();
    for i in 0..16_u32 {
        let (tx, _rx) = oneshot::channel();
        actor.media.enqueue_image(&format!("/q_{i}"), tx, 0);
        let (chan_tx, _chan_rx) = oneshot::channel();
        actor
            .media
            .register_channel_icon_waiter((7, "srv".into(), i + 1), chan_tx);
        let uid = format!("empty-{i}");
        let (av_tx, _av_rx) = oneshot::channel();
        actor
            .media
            .register_avatar_waiter((7, "srv".into(), uid.clone(), 0), av_tx);
        actor.media.avatars_fetched_without_hash.insert(uid);
    }
    actor.media.pending_images.clear();
    actor.media.in_flight_channel_icons.clear();
    actor.media.in_flight_avatars.clear();
    actor.media.avatars_fetched_without_hash.clear();

    assert!(
        actor
            .media
            .record_avatar_hash("uid-keep", Some("hash-v1".into()), true,)
    );
    actor.media.mark_avatar_not_found("uid-neg".into());
    actor
        .media
        .record_avatar_failure_cooldown("uid-cd", &SessionError::Timeout, now);
    actor
        .media
        .record_avatar_failure_cooldown("uid-cd", &SessionError::Timeout, now);

    actor.set_power_mode(PowerMode::DeepSleep);

    assert_eq!(actor.media.pending_images.capacity(), 0);
    assert_eq!(actor.media.in_flight_channel_icons.capacity(), 0);
    assert_eq!(actor.media.in_flight_avatars.capacity(), 0);
    assert_eq!(actor.media.avatars_fetched_without_hash.capacity(), 0);

    assert_eq!(
        actor.media.avatar_hash("uid-keep"),
        Some(&Some("hash-v1".into()))
    );
    assert_eq!(actor.media.avatar_revision("uid-keep"), 1);
    assert!(actor.media.avatar_negative_cache.contains("uid-neg"));
    assert_eq!(
        actor
            .media
            .avatar_cooldowns
            .get("uid-cd")
            .map(|c| c.attempts),
        Some(2)
    );
    assert!(
        actor
            .media
            .active_avatar_cooldown_error("uid-cd", now + Duration::from_secs(1))
            .is_some()
    );

    // 唤醒后重新更新同一头像哈希，版本号仍单调递增。
    actor.set_power_mode(PowerMode::Foreground);
    assert!(
        actor
            .media
            .record_avatar_hash("uid-keep", Some("hash-v2".into()), true,)
    );
    assert_eq!(actor.media.avatar_revision("uid-keep"), 2);

    // 最终断线清空并回收全部会话级头像与队列状态。
    actor.invalidate_handlers();
    assert_eq!(actor.media.avatar_hashes.capacity(), 0);
    assert_eq!(actor.media.avatar_negative_cache.capacity(), 0);
    assert_eq!(actor.media.avatar_cooldowns.capacity(), 0);
    assert_eq!(actor.media.avatar_revisions.capacity(), 0);
}

#[tokio::test]
async fn media_state_image_queue_capacity_and_interrupt_preempt_retries() {
    let mut media = MediaTransferState::new(&PathBuf::new(), &[]);
    let mut rxs = Vec::new();
    for i in 0..IMAGE_QUEUE_CAPACITY {
        let (tx, rx) = oneshot::channel();
        media.enqueue_image(&format!("/img_{i}"), tx, 1);
        rxs.push(rx);
    }
    let (overflow_tx, overflow_rx) = oneshot::channel();
    media.enqueue_image("/img_overflow", overflow_tx, 0);
    assert!(matches!(
        overflow_rx.await.unwrap(),
        Err(ImageFetchError::Transient(ImageTransientReason::QueueFull))
    ));

    let first = media.pop_next_image().unwrap();
    assert_eq!(first.remote_path, "/img_0");
    media.set_active_image(ActiveImage {
        remote_path: first.remote_path,
        priority: first.priority,
        negotiation: Box::pin(std::future::pending()),
        reply: first.reply,
        preempt_retries: first.preempt_retries,
    });
    media.interrupt_active_image();
    assert!(media.active_image.is_none());
    assert_eq!(media.pending_images.len(), IMAGE_QUEUE_CAPACITY);

    let requeued = media.pending_images.pop_back().unwrap();
    assert_eq!(requeued.remote_path, "/img_0");
    assert_eq!(requeued.preempt_retries, 0);
    media.set_active_image(ActiveImage {
        remote_path: requeued.remote_path,
        priority: requeued.priority,
        negotiation: Box::pin(std::future::pending()),
        reply: requeued.reply,
        preempt_retries: requeued.preempt_retries,
    });
    media.interrupt_active_image();
    assert!(media.active_image.is_none());
    assert!(matches!(
        rxs.remove(0).await.unwrap(),
        Err(ImageFetchError::Transient(
            ImageTransientReason::Interrupted
        ))
    ));
}

#[test]
fn media_state_avatar_hash_transitions_and_cooldown_progression() {
    let mut media = MediaTransferState::new(&PathBuf::new(), &[]);

    assert!(!media.record_avatar_hash("", Some("h".into()), true));
    assert!(!media.record_avatar_hash("u1", None, true));
    assert_eq!(media.avatar_hash("u1"), Some(&None));
    assert_eq!(media.avatar_revision("u1"), 0);

    assert!(media.record_avatar_hash("u1", Some("h1".into()), false));
    assert_eq!(media.avatar_revision("u1"), 1);
    assert!(!media.record_avatar_hash("u1", Some("h1".into()), true));
    assert_eq!(media.avatar_revision("u1"), 1);

    media.avatars_fetched_without_hash.insert("u2".into());
    assert!(media.record_avatar_hash("u2", None, false));
    assert_eq!(media.avatar_revision("u2"), 1);

    media.mark_avatar_not_found("u3".into());
    assert!(!media.record_avatar_hash("u3", None, false));
    assert!(media.record_avatar_hash("u3", Some("h3".into()), false));
    assert!(!media.avatar_negative_cache.contains("u3"));

    let now = tokio::time::Instant::now();
    media.record_avatar_failure_cooldown("u4", &SessionError::Timeout, now);
    assert!(matches!(
        media.active_avatar_cooldown_error("u4", now + Duration::from_secs(10)),
        Some(SessionError::Timeout)
    ));
    assert!(
        media
            .active_avatar_cooldown_error("u4", now + AVATAR_FAILURE_COOLDOWN)
            .is_none()
    );

    media.record_avatar_failure_cooldown("u4", &SessionError::Timeout, now);
    assert!(matches!(
        media.active_avatar_cooldown_error("u4", now + Duration::from_secs(10)),
        Some(SessionError::Timeout)
    ));

    media.record_avatar_failure_cooldown("u4", &SessionError::Timeout, now);
    assert!(matches!(
        media.active_avatar_cooldown_error("u4", now + Duration::from_secs(3_600)),
        Some(SessionError::Timeout)
    ));
}

#[test]
fn transfer_transport_routes_s3_vs_tcp_from_server_capabilities() {
    let ts3 = tsclient_rs::parse_server_capabilities(&HashMap::from([(
        "virtualserver_version".into(),
        "3.13.7 [Build: 1655727713]".into(),
    )]));
    assert_eq!(
        TransferTransport::for_capabilities(&ts3),
        TransferTransport::Tcp
    );

    let ts6_no_s3 = tsclient_rs::parse_server_capabilities(&HashMap::from([(
        "virtualserver_version".into(),
        "6.0.0-beta3".into(),
    )]));
    assert_eq!(
        TransferTransport::for_capabilities(&ts6_no_s3),
        TransferTransport::Tcp
    );

    let ts6_s3 = tsclient_rs::parse_server_capabilities(&HashMap::from([
        ("virtualserver_version".into(), "6.0.0-beta3".into()),
        (
            "virtualserver_capability_extensions".into(),
            format!("{},other", tsclient_rs::S3_EXTENSION),
        ),
    ]));
    assert_eq!(
        TransferTransport::for_capabilities(&ts6_s3),
        TransferTransport::S3
    );
}

#[test]
fn s3_presigned_url_validation_and_error_classification() {
    assert!(validate_s3_presigned_url("https://s3.example.com/bucket/avatar").is_ok());
    assert!(validate_s3_presigned_url("http://127.0.0.1:9000/bucket/icon_1").is_ok());
    assert!(validate_s3_presigned_url("file:///etc/passwd").is_err());
    assert!(validate_s3_presigned_url("ftp://s3.example.com/file").is_err());
    assert!(validate_s3_presigned_url("https://./bucket/object").is_err());

    let s3_404 = tsclient_rs::Error::S3Transfer(tsclient_rs::S3TransferError::new(
        tsclient_rs::S3TransferStage::Download,
        "not found",
        Some(404),
        Some("NoSuchKey".into()),
        None,
    ));
    assert!(matches!(
        classify_image_protocol_error(s3_404),
        ImageFetchError::NotFound(_)
    ));

    let s3_403 = tsclient_rs::Error::S3Transfer(tsclient_rs::S3TransferError::new(
        tsclient_rs::S3TransferStage::Download,
        "forbidden",
        Some(403),
        None,
        None,
    ));
    assert!(matches!(
        classify_image_protocol_error(s3_403),
        ImageFetchError::PermissionDenied(_)
    ));

    let s3_503 = tsclient_rs::Error::S3Transfer(tsclient_rs::S3TransferError::new(
        tsclient_rs::S3TransferStage::Download,
        "busy",
        Some(503),
        None,
        None,
    ));
    assert!(matches!(
        classify_image_protocol_error(s3_503),
        ImageFetchError::Transient(ImageTransientReason::ServerBusy(_))
    ));
}

#[tokio::test]
async fn s3_server_image_download_handles_ok_404_and_disconnect() {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;

    tokio::task::LocalSet::new()
        .run_until(async {
            let mut actor = audio_actor();

            // 200 OK returns exact bytes.
            let ok_socket = TcpListener::bind("127.0.0.1:0").await.unwrap();
            let ok_port = ok_socket.local_addr().unwrap().port();
            tokio::spawn(async move {
                let (mut peer, _) = ok_socket.accept().await.unwrap();
                let mut req = [0u8; 512];
                let _ = peer.read(&mut req).await;
                let resp = format!(
                    "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                    SELF_AVATAR_PNG.len()
                );
                peer.write_all(resp.as_bytes()).await.unwrap();
                peer.write_all(&SELF_AVATAR_PNG).await.unwrap();
            });

            let (reply, rx) = oneshot::channel();
            actor.finish_server_image(
                Ok(NegotiatedImage::S3 {
                    info: tsclient_rs::S3FileDownloadInfo {
                        channel_id: 0,
                        path: "/icon_1".into(),
                        url: format!("http://127.0.0.1:{ok_port}/icon_1"),
                    },
                }),
                reply,
            );
            let bytes = rx.await.unwrap().unwrap();
            assert_eq!(bytes, SELF_AVATAR_PNG);

            // 404 maps to ImageFetchError::NotFound (same as TCP 2051/2054).
            let missing_socket = TcpListener::bind("127.0.0.1:0").await.unwrap();
            let missing_port = missing_socket.local_addr().unwrap().port();
            tokio::spawn(async move {
                let (mut peer, _) = missing_socket.accept().await.unwrap();
                let mut req = [0u8; 512];
                let _ = peer.read(&mut req).await;
                let resp =
                    "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
                peer.write_all(resp.as_bytes()).await.unwrap();
            });

            let (reply, rx) = oneshot::channel();
            actor.finish_server_image(
                Ok(NegotiatedImage::S3 {
                    info: tsclient_rs::S3FileDownloadInfo {
                        channel_id: 0,
                        path: "/avatar_missing".into(),
                        url: format!("http://127.0.0.1:{missing_port}/avatar_missing"),
                    },
                }),
                reply,
            );
            assert!(matches!(
                rx.await.unwrap(),
                Err(ImageFetchError::NotFound(_))
            ));
        })
        .await;
}

#[tokio::test]
async fn s3_upload_streams_chunks_reports_progress_sanitizes_errors_and_cancels() {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;

    let dir = std::env::temp_dir().join(format!(
        "flspeak-s3-stream-upload-{:x}",
        rand::random::<u64>()
    ));
    tokio::fs::create_dir_all(&dir).await.unwrap();
    let file_path = dir.join("payload.bin");
    // 700 KiB spans 11 x 64 KiB stream chunks and crosses multiple 256 KiB progress thresholds.
    let payload: Vec<u8> = (0..(700 * 1024))
        .map(|i| ((i * 31 + 7) & 0xFF) as u8)
        .collect();
    tokio::fs::write(&file_path, &payload).await.unwrap();

    // 1. Streaming PUT succeeds with exact Content-Length, no chunked encoding, incremental progress, and ETag.
    let ok_listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let ok_port = ok_listener.local_addr().unwrap().port();
    let expected_len = payload.len();
    let server_task = tokio::spawn(async move {
        let (mut socket, _) = ok_listener.accept().await.unwrap();
        let mut raw = Vec::new();
        let header_end = loop {
            let mut buf = [0u8; 4096];
            let n = socket.read(&mut buf).await.unwrap();
            assert!(n > 0, "unexpected EOF while reading headers");
            raw.extend_from_slice(&buf[..n]);
            if let Some(pos) = raw.windows(4).position(|w| w == b"\r\n\r\n") {
                break pos + 4;
            }
        };
        let header_text = String::from_utf8(raw[..header_end].to_vec()).unwrap();
        let header_lower = header_text.to_ascii_lowercase();
        assert!(header_text.starts_with("PUT /upload?"));
        assert!(
            header_lower.contains(&format!("content-length: {expected_len}\r\n")),
            "expected explicit Content-Length header, got:\n{header_text}"
        );
        assert!(
            !header_lower.contains("transfer-encoding:"),
            "S3 presigned PUT must not use chunked Transfer-Encoding:\n{header_text}"
        );

        let mut body = raw[header_end..].to_vec();
        while body.len() < expected_len {
            let mut buf = [0u8; 16 * 1024];
            let n = socket.read(&mut buf).await.unwrap();
            if n == 0 {
                break;
            }
            body.extend_from_slice(&buf[..n]);
        }
        socket
            .write_all(
                b"HTTP/1.1 200 OK\r\nETag: \"stream-etag-1\"\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
            )
            .await
            .unwrap();
        body
    });

    let client = crate::downloads::s3_http_client();
    let (events, mut rx) = broadcast::channel(64);
    let (_disconnect_tx, disconnect_rx) = watch::channel(1u64);
    let secret_token = "TOPSECRET_AMZ_SIGNATURE_98765";
    let info = tsclient_rs::S3FileUploadInfo {
        channel_id: 1,
        path: "/big.bin".into(),
        size: payload.len() as u64,
        url: format!("http://127.0.0.1:{ok_port}/upload?X-Amz-Signature={secret_token}"),
    };
    let file = tokio::fs::File::open(&file_path).await.unwrap();
    let etag = run_s3_upload(
        &client,
        &info,
        file,
        42,
        events.clone(),
        1,
        disconnect_rx,
        AbortSignal::new(),
    )
    .await
    .unwrap();
    assert_eq!(etag.as_deref(), Some("\"stream-etag-1\""));
    let received = server_task.await.unwrap();
    assert_eq!(received, payload);

    let progresses: Vec<(u64, u64)> = std::iter::from_fn(|| rx.try_recv().ok())
        .filter_map(|ev| match ev {
            SessionEvent::TransferProgress {
                id: 42,
                transferred,
                total,
            } => Some((transferred, total)),
            _ => None,
        })
        .collect();
    assert!(
        progresses
            .iter()
            .any(|&(done, total)| done > 0 && done < total),
        "streaming upload must emit intermediate progress, got {progresses:?}"
    );
    assert_eq!(
        progresses.last().copied(),
        Some((payload.len() as u64, payload.len() as u64))
    );

    // 2. Signed size mismatch (truncated or grown file) fails pre-flight and mid-stream
    // without leaking the presigned URL.
    for bad_size in [payload.len() as u64 + 64, payload.len() as u64 - 64] {
        let bad_info = tsclient_rs::S3FileUploadInfo {
            channel_id: 1,
            path: "/big.bin".into(),
            size: bad_size,
            url: format!("http://127.0.0.1:9/upload?X-Amz-Signature={secret_token}"),
        };
        let (_tx, rx_epoch) = watch::channel(1u64);
        let file = tokio::fs::File::open(&file_path).await.unwrap();
        let err = run_s3_upload(
            &client,
            &bad_info,
            file,
            43,
            events.clone(),
            1,
            rx_epoch,
            AbortSignal::new(),
        )
        .await
        .unwrap_err();
        let msg = err.to_string();
        assert!(
            !msg.contains(secret_token),
            "error leaked presigned URL: {msg}"
        );

        // Also verify S3UploadStream directly detects mid-stream truncation and growth.
        use futures_core::Stream;
        let stream_file = tokio::fs::File::open(&file_path).await.unwrap();
        let mut stream = S3UploadStream::new(stream_file, 43, bad_size, events.clone());
        let mut saw_err = false;
        loop {
            let next = std::future::poll_fn(|cx| Pin::new(&mut stream).poll_next(cx)).await;
            match next {
                Some(Ok(_)) => continue,
                Some(Err(_)) => {
                    saw_err = true;
                    break;
                }
                None => break,
            }
        }
        assert!(
            saw_err,
            "S3UploadStream must reject mid-stream mismatch for size={bad_size}"
        );
    }

    // 3. HTTP refusal error never leaks presigned URL.
    let refuse_listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let refuse_port = refuse_listener.local_addr().unwrap().port();
    tokio::spawn(async move {
        let (mut socket, _) = refuse_listener.accept().await.unwrap();
        let mut buf = [0u8; 1024];
        let _ = socket.read(&mut buf).await;
        let _ = socket
            .write_all(b"HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
            .await;
    });
    let refuse_info = tsclient_rs::S3FileUploadInfo {
        channel_id: 1,
        path: "/denied.bin".into(),
        size: 0,
        url: format!("http://127.0.0.1:{refuse_port}/upload?X-Amz-Signature={secret_token}"),
    };
    let empty_path = dir.join("empty.bin");
    tokio::fs::write(&empty_path, b"").await.unwrap();
    let (_tx, rx_epoch) = watch::channel(1u64);
    let empty_file = tokio::fs::File::open(&empty_path).await.unwrap();
    let refuse_err = run_s3_upload(
        &client,
        &refuse_info,
        empty_file,
        44,
        events.clone(),
        1,
        rx_epoch,
        AbortSignal::new(),
    )
    .await
    .unwrap_err();
    let refuse_msg = refuse_err.to_string();
    assert!(refuse_msg.contains("403"), "unexpected error: {refuse_msg}");
    assert!(
        !refuse_msg.contains(secret_token),
        "HTTP error leaked presigned URL: {refuse_msg}"
    );

    // 4. Epoch change (disconnect/server switch) cancels stalled S3 upload promptly.
    let stall_listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let stall_port = stall_listener.local_addr().unwrap().port();
    let (accepted_tx, accepted_rx) = oneshot::channel();
    let stall_server = tokio::spawn(async move {
        let (socket, _) = stall_listener.accept().await.unwrap();
        let _ = accepted_tx.send(());
        tokio::time::sleep(Duration::from_secs(10)).await;
        drop(socket);
    });
    let (disconnect_tx, disconnect_rx) = watch::channel(5u64);
    let stall_info = tsclient_rs::S3FileUploadInfo {
        channel_id: 1,
        path: "/stalled.bin".into(),
        size: payload.len() as u64,
        url: format!("http://127.0.0.1:{stall_port}/upload?X-Amz-Signature={secret_token}"),
    };
    let file = tokio::fs::File::open(&file_path).await.unwrap();
    let upload_task = tokio::spawn({
        let client = client.clone();
        let events = events.clone();
        async move {
            run_s3_upload(
                &client,
                &stall_info,
                file,
                45,
                events,
                5,
                disconnect_rx,
                AbortSignal::new(),
            )
            .await
        }
    });
    accepted_rx.await.unwrap();
    disconnect_tx.send(6).unwrap();
    let cancel_res = tokio::time::timeout(Duration::from_millis(500), upload_task)
        .await
        .expect("stalled S3 upload must cancel promptly on disconnect")
        .unwrap();
    assert!(matches!(cancel_res, Err(SessionError::NotConnected)));
    stall_server.abort();

    let _ = tokio::fs::remove_dir_all(&dir).await;
}

#[tokio::test]
async fn tcp_upload_cancels_immediately_on_disconnect_or_server_switch() {
    use tokio::io::AsyncReadExt;
    use tokio::net::TcpListener;

    let dir = std::env::temp_dir().join(format!(
        "flspeak-tcp-upload-cancel-{:x}",
        rand::random::<u64>()
    ));
    tokio::fs::create_dir_all(&dir).await.unwrap();
    let file_path = dir.join("large.bin");
    let payload = vec![0xABu8; 2 * 1024 * 1024];
    tokio::fs::write(&file_path, &payload).await.unwrap();

    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let port = listener.local_addr().unwrap().port();
    let (key_received_tx, key_received_rx) = oneshot::channel();
    let (peer_closed_tx, peer_closed_rx) = oneshot::channel();
    let server_task = tokio::spawn(async move {
        let (mut socket, _) = listener.accept().await.unwrap();
        let mut key = [0u8; 16];
        socket.read_exact(&mut key).await.unwrap();
        assert_eq!(&key, b"0123456789abcdef");
        let _ = key_received_tx.send(());
        // Stop draining until the client aborts and closes the connection.
        let mut probe = [0u8; 1];
        loop {
            match tokio::time::timeout(Duration::from_secs(2), socket.read(&mut probe)).await {
                Ok(Ok(0)) | Ok(Err(_)) => {
                    let _ = peer_closed_tx.send(true);
                    break;
                }
                Ok(Ok(_)) => continue,
                Err(_) => {
                    let _ = peer_closed_tx.send(false);
                    break;
                }
            }
        }
    });

    let info = tsclient_rs::FileUploadInfo {
        file_transfer_key: "0123456789abcdef".into(),
        size: payload.len() as u64,
        seek_position: 0,
        client_file_transfer_id: 1,
        server_file_transfer_id: 2,
        port: i32::from(port),
        ip: None,
    };
    let (events, _) = broadcast::channel(32);
    let (disconnect_tx, disconnect_rx) = watch::channel(10u64);
    let file = tokio::fs::File::open(&file_path).await.unwrap();
    let upload_task = tokio::spawn({
        let info = info.clone();
        let events = events.clone();
        async move {
            run_tcp_upload(
                "127.0.0.1",
                &info,
                file,
                77,
                events,
                10,
                disconnect_rx,
                AbortSignal::new(),
            )
            .await
        }
    });

    // Wait until TCP transfer is active, then bump connection epoch (disconnect / server switch).
    key_received_rx.await.unwrap();
    disconnect_tx.send(11).unwrap();

    let outcome = tokio::time::timeout(Duration::from_millis(500), upload_task)
        .await
        .expect("TCP upload must cancel immediately on epoch change")
        .unwrap();
    assert!(matches!(outcome, Err(SessionError::NotConnected)));
    assert!(
        tokio::time::timeout(Duration::from_millis(500), peer_closed_rx)
            .await
            .expect("peer should observe socket closure promptly")
            .unwrap()
    );
    server_task.await.unwrap();

    // Pre-changed epoch before upload starts must abort immediately without dialing.
    let (_tx2, pre_changed_rx) = watch::channel(99u64);
    let file2 = tokio::fs::File::open(&file_path).await.unwrap();
    let immediate = run_tcp_upload(
        "127.0.0.1",
        &info,
        file2,
        78,
        events.clone(),
        10,
        pre_changed_rx,
        AbortSignal::new(),
    )
    .await;
    assert!(matches!(immediate, Err(SessionError::NotConnected)));

    // Explicit per-transfer abort returns TransferCancelled without dialing.
    let abort = AbortSignal::new();
    abort.abort();
    let (_tx3, active_rx) = watch::channel(10u64);
    let file3 = tokio::fs::File::open(&file_path).await.unwrap();
    let cancelled =
        run_tcp_upload("127.0.0.1", &info, file3, 79, events, 10, active_rx, abort).await;
    assert!(matches!(cancelled, Err(SessionError::TransferCancelled)));

    let _ = tokio::fs::remove_dir_all(&dir).await;
}

#[test]
fn media_pacer_settle_spacing_interactive_yield_and_aimd_circuit_breaker() {
    let base = tokio::time::Instant::now();
    let mut pacer = MediaPacer::new();
    assert!(pacer.can_dispatch(base));
    assert_eq!(pacer.next_ready_at(base), None);

    // 1. Post-connect 500ms settle window.
    pacer.on_connected(base);
    assert!(!pacer.can_dispatch(base));
    assert_eq!(
        pacer.next_ready_at(base),
        Some(base + MEDIA_PACER_CONNECT_SETTLE)
    );
    assert!(!pacer.can_dispatch(base + MEDIA_PACER_CONNECT_SETTLE - Duration::from_millis(1)));
    assert!(pacer.can_dispatch(base + MEDIA_PACER_CONNECT_SETTLE));

    // 2. Steady-state 500ms spacing between dispatches.
    let t1 = base + MEDIA_PACER_CONNECT_SETTLE;
    pacer.record_dispatch(t1);
    assert!(!pacer.can_dispatch(t1 + MEDIA_PACER_BASE_INTERVAL - Duration::from_millis(1)));
    assert!(pacer.can_dispatch(t1 + MEDIA_PACER_BASE_INTERVAL));

    // 3. Shared 524 exponential pause (2s -> 4s -> 8s -> 16s -> 30s cap) and interval doubling.
    let f1 = pacer.on_flood_524(t1);
    assert_eq!(f1, MEDIA_PACER_FLOOD_BASE_PAUSE);
    assert_eq!(pacer.current_interval(), Duration::from_millis(1_000));
    assert_eq!(pacer.remaining_pause(t1), Duration::from_secs(2));

    // Interactive yield postpones next_allowed_at by 600ms without clearing flood pause or AIMD interval.
    pacer.defer_for_interactive(t1 + Duration::from_millis(100));
    assert_eq!(
        pacer.remaining_pause(t1 + Duration::from_millis(100)),
        Duration::from_millis(1_900)
    );
    assert_eq!(pacer.current_interval(), Duration::from_millis(1_000));
    assert_eq!(pacer.next_ready_at(t1), Some(t1 + Duration::from_secs(2)));

    // Deferring when no flood pause is active postpones by 600ms.
    let mut yield_pacer = MediaPacer::new();
    yield_pacer.defer_for_interactive(base);
    assert_eq!(
        yield_pacer.next_ready_at(base),
        Some(base + MEDIA_PACER_INTERACTIVE_YIELD)
    );

    let f2 = pacer.on_flood_524(t1);
    let f3 = pacer.on_flood_524(t1);
    let f4 = pacer.on_flood_524(t1);
    let f5 = pacer.on_flood_524(t1);
    let f6 = pacer.on_flood_524(t1);
    assert_eq!(f2, Duration::from_secs(4));
    assert_eq!(f3, Duration::from_secs(8));
    assert_eq!(f4, Duration::from_secs(16));
    assert_eq!(f5, MEDIA_PACER_FLOOD_MAX_PAUSE);
    assert_eq!(f6, MEDIA_PACER_FLOOD_MAX_PAUSE);
    assert_eq!(pacer.current_interval(), MEDIA_PACER_MAX_INTERVAL);

    // 4. AIMD recovers by -50ms every 3 consecutive successes back down to 500ms.
    for _ in 0..MEDIA_PACER_AIMD_RECOVERY_SUCCESSES {
        pacer.on_success();
    }
    assert_eq!(
        pacer.current_interval(),
        MEDIA_PACER_MAX_INTERVAL - MEDIA_PACER_AIMD_STEP_DOWN
    );
    for _ in 0..(100 * MEDIA_PACER_AIMD_RECOVERY_SUCCESSES) {
        pacer.on_success();
    }
    assert_eq!(pacer.current_interval(), MEDIA_PACER_BASE_INTERVAL);

    // 5. Reset clears flood pause and interval on disconnect.
    pacer.on_flood_524(t1);
    pacer.reset();
    assert_eq!(pacer.current_interval(), MEDIA_PACER_BASE_INTERVAL);
    assert_eq!(pacer.remaining_pause(t1), Duration::ZERO);
    assert_eq!(pacer.next_ready_at(t1), None);
}

#[test]
fn image_priority_queue_orders_tiers_fifo_and_zero_idle_deadline_when_empty() {
    let mut media = MediaTransferState::new(&PathBuf::new(), &[]);
    let now = tokio::time::Instant::now();
    assert_eq!(IMAGE_QUEUE_CAPACITY, 256);

    // Empty queues produce no deadline even if pacer is paused.
    media.pacer.on_flood_524(now);
    assert_eq!(media.next_pacer_deadline(now), None);

    let make_tx = || oneshot::channel::<Result<Vec<u8>, ImageFetchError>>().0;
    media.enqueue_image_with_priority("/avatar_1", ImagePriority::Low, make_tx(), 0);
    media.enqueue_image_with_priority("/icon_1", ImagePriority::Normal, make_tx(), 0);
    media.enqueue_image_with_priority("/avatar_2", ImagePriority::Low, make_tx(), 0);
    media.enqueue_image_with_priority("/server_1", ImagePriority::High, make_tx(), 0);
    media.enqueue_image_with_priority("/icon_2", ImagePriority::Normal, make_tx(), 0);
    media.enqueue_image_with_priority("/server_2", ImagePriority::High, make_tx(), 0);

    // Waiting item exposes pacer deadline.
    assert!(media.next_pacer_deadline(now).is_some());

    let popped: Vec<String> = std::iter::from_fn(|| media.pop_next_image())
        .map(|item| item.remote_path)
        .collect();
    assert_eq!(
        popped,
        vec![
            "/server_1",
            "/server_2",
            "/icon_1",
            "/icon_2",
            "/avatar_1",
            "/avatar_2",
        ]
    );
    assert_eq!(media.next_pacer_deadline(now), None);
}

#[tokio::test]
async fn channel_image_524_pauses_shared_pacer_and_requeues_until_retry_cap() {
    struct FloodMiddleware;

    impl tsclient_rs::LineMiddleware for FloodMiddleware {
        fn wrap(&self, _: tsclient_rs::LineSender) -> tsclient_rs::LineSender {
            Arc::new(
                move |_line: tsclient_rs::CommandLine, _opts: tsclient_rs::LineOptions| {
                    Box::pin(async move {
                        Err(tsclient_rs::Error::ServerError {
                            id: "524".into(),
                            server_message: "flooding".into(),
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
            let client = tsclient_rs::Client::new(
                tsclient_rs::generateIdentity(0),
                "127.0.0.1:9987".into(),
                "test".into(),
                tsclient_rs::ClientOptions {
                    line_middleware: vec![Box::new(FloodMiddleware)],
                    ..Default::default()
                },
            );
            client.mark_connected();
            let mut actor = audio_actor();
            actor.client = Some(Arc::new(client));
            actor.active_server_id = Some("srv".into());
            actor.transfer_target = Some(ServerTarget {
                host: "127.0.0.1".into(),
                port: 9987,
            });
            let epoch = actor.connection_epoch;
            let key = (
                epoch,
                "srv".to_string(),
                7u64,
                "/flspeak-images/a.png".to_string(),
            );
            let (tx, mut rx) = oneshot::channel();
            actor.media.in_flight_channel_images.insert(
                key,
                ChannelImageEntry {
                    waiters: vec![tx],
                    progress: Arc::new(parking_lot::Mutex::new(Vec::new())),
                },
            );
            actor
                .media
                .pending_channel_images
                .push_back(PendingChannelImage {
                    epoch,
                    server_id: "srv".into(),
                    channel_id: 7,
                    remote_path: "/flspeak-images/a.png".into(),
                    flood_retries: 0,
                });

            for expected_retry in 1..=MAX_CHANNEL_IMAGE_FLOOD_RETRIES {
                actor.pump_channel_image_downloads().await;
                assert!(
                    actor
                        .media
                        .pacer
                        .remaining_pause(tokio::time::Instant::now())
                        > Duration::ZERO
                );
                assert_eq!(actor.media.pending_channel_images.len(), 1);
                assert_eq!(
                    actor.media.pending_channel_images[0].flood_retries,
                    expected_retry
                );
                assert!(rx.try_recv().is_err());
                // Clear pause window between deterministic retries while keeping retry counter.
                let interval = actor.media.pacer.current_interval();
                actor.media.pacer.reset();
                assert!(interval >= MEDIA_PACER_BASE_INTERVAL);
            }

            // Final attempt exhausts MAX_CHANNEL_IMAGE_FLOOD_RETRIES and notifies waiter.
            actor.pump_channel_image_downloads().await;
            assert!(actor.media.pending_channel_images.is_empty());
            assert!(rx.await.unwrap().is_err());
        })
        .await;
}
