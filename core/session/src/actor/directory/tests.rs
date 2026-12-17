use super::super::*;
use super::*;
use crate::actor::test_support::*;

fn channel_info(id: u64, parent_id: u64, order: u64, name: &str) -> ChannelInfo {
    ChannelInfo {
        id,
        parent_id,
        order,
        name: name.to_string(),
        ..ChannelInfo::default()
    }
}

#[test]
fn directory_snapshot_merges_channels_codecs_and_skips_unchanged_diff() {
    let mut actor = audio_actor();
    actor.self_client_id = Some(1);
    actor.self_channel_id = 5;
    actor.directory.subscribed_all_channels = true;
    actor.open_protocol.on_connected(1, 5, Instant::now());
    actor.open_protocol.on_plugin_command(
        &PluginCommandEvent {
            name: tsclient_rs::open_protocol::IDENTITY_PLUGIN.into(),
            data: serde_json::json!({
                "v": 1,
                "action": "announce_ack",
                "client_type": "flspeak",
                "app_name": "FlSpeak",
                "app_version": "0.1.12",
                "capabilities": ["chat"],
            })
            .to_string(),
            invoker_id: 2,
            invoker_name: "Peer".into(),
            invoker_uid: "peer-uid".into(),
        },
        None,
        Instant::now(),
    );
    actor.directory.last_snapshot = Some((
        vec![
            ChannelView {
                icon_id: Some(77),
                id: 5,
                parent_id: 0,
                order: Some(0),
                name: "Lobby".into(),
                description: String::new(),
                max_clients: Some(12),
                max_clients_limited: Some(true),
                password_protected: Some(true),
            },
            ChannelView {
                icon_id: None,
                id: 99,
                parent_id: 0,
                order: Some(5),
                name: "Deleted".into(),
                description: String::new(),
                max_clients: None,
                max_clients_limited: None,
                password_protected: None,
            },
        ],
        vec![
            ClientView {
                id: 1,
                nickname: "Self".into(),
                uid: "self-uid".into(),
                channel_id: 5,
                client_type: ClientType::FlSpeak,
                app_name: Some("FlSpeak".into()),
                app_version: Some(env!("CARGO_PKG_VERSION").into()),
                ..ClientView::default()
            },
            ClientView {
                id: 2,
                nickname: "Peer".into(),
                uid: "peer-uid".into(),
                channel_id: 5,
                input_muted: Some(false),
                output_muted: Some(false),
                away: Some(false),
                client_type: ClientType::FlSpeak,
                app_name: Some("FlSpeak".into()),
                app_version: Some("0.1.12".into()),
                capabilities: vec!["chat".into()],
                ..ClientView::default()
            },
        ],
    ));
    let mut events = actor.events.subscribe();

    // 等价的 ViewStore 快照（保留既有图标；TS6 自身 cid=0）：合并后仅频道 99 被删触发一次通道列表更新。
    let lobby_with_icon = ChannelInfo {
        icon_id: Some(77),
        ..channel_info(5, 0, 0, "Lobby")
    };
    actor.handle_view_snapshot(
        vec![lobby_with_icon.clone()],
        vec![
            ClientInfo {
                uid: Some("self-uid".into()),
                ..client_info(1, 0, "Self")
            },
            ClientInfo {
                uid: Some("peer-uid".into()),
                input_muted: Some(false),
                output_muted: Some(false),
                away: Some(false),
                ..client_info(2, 5, "Peer")
            },
        ],
    );
    assert!(events.try_recv().is_ok());

    // 再次推送完全相同的快照，命中 Diff 跳过广播。
    actor.handle_view_snapshot(
        vec![lobby_with_icon],
        vec![
            ClientInfo {
                uid: Some("self-uid".into()),
                ..client_info(1, 0, "Self")
            },
            ClientInfo {
                uid: Some("peer-uid".into()),
                input_muted: Some(false),
                output_muted: Some(false),
                away: Some(false),
                ..client_info(2, 5, "Peer")
            },
        ],
    );
    assert!(events.try_recv().is_err());

    // 频道改名 + 新建频道 + 明确保留图标与既有元数据 + 保留 peer identity。
    actor.handle_view_snapshot(
        vec![
            ChannelInfo {
                icon_id: Some(77),
                ..channel_info(5, 0, 0, "Main Lobby")
            },
            ChannelInfo {
                codec: Some(5),
                password_protected: Some(true),
                ..channel_info(8, 5, 0, "Sub")
            },
        ],
        vec![
            ClientInfo {
                uid: Some("self-uid".into()),
                ..client_info(1, 0, "Self")
            },
            ClientInfo {
                uid: Some("peer-uid".into()),
                input_muted: Some(true),
                ..client_info(2, 5, "Peer")
            },
        ],
    );
    let Some(SessionEvent::Snapshot { channels, clients }) = events.try_recv().ok() else {
        panic!("expected Snapshot event after real change");
    };
    assert_eq!(channels.len(), 2);
    assert_eq!(channels[0].name, "Main Lobby");
    assert_eq!(channels[0].icon_id, Some(77));
    assert_eq!(channels[0].max_clients, Some(12));
    assert_eq!(channels[0].max_clients_limited, Some(true));
    assert_eq!(channels[0].password_protected, Some(true));
    assert_eq!(channels[1].id, 8);
    assert_eq!(channels[1].password_protected, Some(true));
    let self_row = clients.iter().find(|c| c.id == 1).unwrap();
    assert_eq!(self_row.channel_id, 5);
    let peer_row = clients.iter().find(|c| c.id == 2).unwrap();
    assert_eq!(peer_row.input_muted, Some(true));
    assert_eq!(peer_row.app_name.as_deref(), Some("FlSpeak"));
}

#[test]
fn directory_snapshot_preserves_unsubscribed_channels_only_when_clientlist_active() {
    let mut actor = audio_actor();
    actor.self_client_id = Some(1);
    actor.self_channel_id = 5;
    actor.directory.subscribed_all_channels = false;
    actor.directory.client_list_allowed = Some(true);
    actor.directory.last_snapshot = Some((
        vec![
            ChannelView {
                icon_id: None,
                id: 5,
                parent_id: 0,
                order: Some(0),
                name: "Current".into(),
                description: String::new(),
                max_clients: None,
                max_clients_limited: None,
                password_protected: None,
            },
            ChannelView {
                icon_id: None,
                id: 9,
                parent_id: 0,
                order: Some(5),
                name: "Other".into(),
                description: String::new(),
                max_clients: None,
                max_clients_limited: None,
                password_protected: None,
            },
        ],
        vec![
            ClientView::from(client_info(1, 5, "Self")),
            ClientView::from(client_info(2, 5, "LeftCurrent")),
            ClientView::from(client_info(3, 9, "UnsubscribedPeer")),
        ],
    ));

    // channelsubscribeall 失败但 clientlist 可用时：当前频道离场者裁剪，未订阅频道成员保留。
    actor.handle_view_snapshot(
        vec![
            channel_info(5, 0, 0, "Current"),
            channel_info(9, 0, 5, "Other"),
        ],
        vec![client_info(1, 5, "Self")],
    );
    let (_, clients) = actor.directory.last_snapshot.as_ref().unwrap();
    assert_eq!(clients.iter().map(|c| c.id).collect::<Vec<_>>(), vec![1, 3]);

    // 当 clientlist 被禁用时，按目录快照裁剪所有不在快照里的成员。
    actor.directory.client_list_allowed = Some(false);
    actor.handle_view_snapshot(
        vec![
            channel_info(5, 0, 0, "Current"),
            channel_info(9, 0, 5, "Other"),
        ],
        vec![client_info(1, 5, "Self")],
    );
    let (_, clients) = actor.directory.last_snapshot.as_ref().unwrap();
    assert_eq!(clients.iter().map(|c| c.id).collect::<Vec<_>>(), vec![1]);
}

struct SelectiveErrorMiddleware {
    calls: Arc<std::sync::Mutex<Vec<String>>>,
    deny_prefixes: Vec<&'static str>,
}

impl tsclient_rs::CommandMiddleware for SelectiveErrorMiddleware {
    fn wrap(&self, _: TestCommandHandler) -> TestCommandHandler {
        let calls = Arc::clone(&self.calls);
        let deny_prefixes = self.deny_prefixes.clone();
        Arc::new(move |command| {
            calls.lock().unwrap().push(command.clone());
            let denied = deny_prefixes
                .iter()
                .any(|prefix| command.starts_with(prefix));
            Box::pin(async move {
                if denied {
                    Err(tsclient_rs::Error::ServerError {
                        id: "2568".into(),
                        server_message: "insufficient client permissions".into(),
                        extra_message: None,
                    })
                } else {
                    // 用 ServerError 模拟服务器已应答但无数据行的探针，避免 5s 超时等待。
                    Err(tsclient_rs::Error::ServerError {
                        id: "0".into(),
                        server_message: "ok".into(),
                        extra_message: None,
                    })
                }
            })
        })
    }
}

#[tokio::test]
async fn permission_flags_skip_repeated_2568_queries_and_whoami_keeps_rtt_alive() {
    tokio::task::LocalSet::new()
        .run_until(async {
            let calls = Arc::new(std::sync::Mutex::new(Vec::new()));
            let client = Client::new(
                tsclient_rs::generateIdentity(0),
                "127.0.0.1:9987".into(),
                "test".into(),
                tsclient_rs::ClientOptions {
                    command_middleware: vec![Box::new(SelectiveErrorMiddleware {
                        calls: Arc::clone(&calls),
                        deny_prefixes: vec!["channellist ", "clientlist "],
                    })],
                    ..Default::default()
                },
            );
            client.mark_connected();
            let mut actor = audio_actor();
            actor.client = Some(Arc::new(client));
            actor.self_client_id = Some(1);
            actor.network_monitor = Some(crate::network::NetworkMonitor::new());
            let mut events = actor.events.subscribe();

            // 首次拉取：channellist 与 clientlist 均被 2568 拒绝并独立标为 Some(false)。
            let client_ref = actor.client.clone().unwrap();
            let _ = actor.read_channel_directory(&client_ref, true, false).await;
            let _ = actor.read_clients(&client_ref).await;
            assert_eq!(actor.directory.channel_list_allowed, Some(false));
            assert_eq!(actor.directory.client_list_allowed, Some(false));

            // 清空记录，第二次轮询应跳过 channellist/clientlist，改用 whoami 测 RTT。
            calls.lock().unwrap().clear();
            let _ = actor.read_channel_directory(&client_ref, true, false).await;
            let _ = actor.read_clients(&client_ref).await;
            let second_round = calls.lock().unwrap().clone();
            assert_eq!(second_round.len(), 1);
            assert!(second_round[0].starts_with("whoami"));

            let mut network_events = Vec::new();
            let mut warn_logs = Vec::new();
            while let Ok(ev) = events.try_recv() {
                match ev {
                    SessionEvent::Network(t) => network_events.push(t),
                    SessionEvent::Log { level, message } if level == "warn" => {
                        warn_logs.push(message);
                    }
                    _ => {}
                }
            }
            assert!(warn_logs.is_empty());
            assert_eq!(network_events.len(), 2);
            assert_eq!(network_events[1].probes_sent, 2);
            assert_eq!(network_events[1].probes_failed, 0);
            assert!(network_events[1].round_trip_ms.is_some());
        })
        .await;
}

#[test]
fn snapshot_avatar_sync_folds_clones_and_keeps_some_hash() {
    let mut actor = audio_actor();
    actor.active_server_id = Some("a.example:9987".into());
    let mut events = actor.events.subscribe();

    actor.handle_view_snapshot(
        Vec::new(),
        vec![
            ClientInfo {
                uid: Some("shared-uid".into()),
                avatar_hash: None,
                ..client_info(2, 5, "CloneA")
            },
            ClientInfo {
                uid: Some("shared-uid".into()),
                avatar_hash: Some("clone_hash".into()),
                ..client_info(3, 5, "CloneB")
            },
        ],
    );

    assert_eq!(
        actor.media.avatar_hash("shared-uid"),
        Some(&Some("clone_hash".to_string()))
    );
    assert!(matches!(
        events.try_recv(),
        Ok(SessionEvent::Snapshot { .. })
    ));
    assert!(events.try_recv().is_err());
}

#[test]
fn directory_state_reset_on_disconnect_and_channel_change() {
    let mut state = DirectoryState::default();
    state.set_snapshot_for_test(
        Vec::new(),
        vec![ClientView::from(client_info(1, 5, "Self"))],
    );
    state.insert_known_client_for_test(ClientView::from(client_info(1, 5, "Self")));
    state.set_channel_list_allowed(false);
    state.set_client_list_allowed(false);
    state.set_subscribed_all_channels(true);
    state.set_self_server_groups(&[6]);

    state.reset_on_channel_change();
    assert_eq!(state.channel_list_allowed(), None);
    assert_eq!(state.client_list_allowed(), None);
    assert!(state.last_snapshot.is_some());
    assert!(!state.known_clients.is_empty());
    assert!(state.subscribed_all_channels());
    assert_eq!(state.self_server_groups(), &[6]);

    state.reset_on_disconnect();
    assert!(state.last_snapshot.is_none());
    assert!(state.known_clients.is_empty());
    assert_eq!(state.channel_list_allowed(), None);
    assert_eq!(state.client_list_allowed(), None);
    assert!(!state.subscribed_all_channels());
    assert!(state.self_server_groups().is_empty());
}

#[test]
fn directory_state_disconnect_and_deep_sleep_reclaim_idle_heap_capacity() {
    let mut state = DirectoryState::default();
    for id in 1..=64_i32 {
        state.insert_known_client_for_test(ClientView::from(client_info(
            id,
            5,
            &format!("Peer{id}"),
        )));
    }
    for cid in 10..=73_u64 {
        state.record_subscribed_channel(cid);
        state.mark_subscribe_denied(cid + 100);
    }
    let groups: Vec<u64> = (1..=64_u64).collect();
    state.set_self_server_groups(&groups);

    assert!(state.known_clients.capacity() >= 64);
    assert!(state.subscribed_channels.capacity() >= 64);
    assert!(state.denied_subscribe_channels.capacity() >= 64);
    assert!(state.self_server_groups.capacity() >= 64);

    state.reset_on_disconnect();
    assert_eq!(state.known_clients.capacity(), 0);
    assert_eq!(state.subscribed_channels.capacity(), 0);
    assert_eq!(state.denied_subscribe_channels.capacity(), 0);
    assert_eq!(state.self_server_groups.capacity(), 0);

    // 切为全服订阅并模拟深休眠：空闲已清空容器释放堆容量，活跃成员与权限组完整保留。
    for id in 1..=32_i32 {
        state.insert_known_client_for_test(ClientView::from(client_info(
            id,
            5,
            &format!("Online{id}"),
        )));
    }
    state.set_self_server_groups(&[6, 9]);
    for cid in 100..=163_u64 {
        state.record_subscribed_channel(cid);
        state.mark_subscribe_denied(cid + 1000);
    }
    state.set_subscribed_all_channels(true);
    assert_eq!(state.subscribed_channels.capacity(), 0);
    assert_eq!(state.denied_subscribe_channels.capacity(), 0);

    // 手动清空一次权限黑名单模拟权限刷新后的空容积，进入深休眠应一并回收。
    state.mark_subscribe_denied(999);
    state.reset_permissions();
    assert!(state.denied_subscribe_channels.capacity() > 0);
    state.shrink_idle_on_deep_sleep();
    assert_eq!(state.denied_subscribe_channels.capacity(), 0);
    assert_eq!(state.known_clients.len(), 32);
    assert_eq!(state.self_server_groups(), &[6, 9]);
}

#[test]
fn directory_state_server_groups_normalization_and_conditional_reset() {
    let mut state = DirectoryState::default();
    state.set_channel_list_allowed(false);
    state.set_client_list_allowed(false);

    assert!(state.sync_self_server_groups(&[8, 0, 6, 8]));
    assert_eq!(state.self_server_groups(), &[6, 8]);
    assert_eq!(state.channel_list_allowed(), None);

    state.set_channel_list_allowed(false);
    state.set_client_list_allowed(false);
    assert!(!state.sync_self_server_groups(&[8, 6]));
    assert_eq!(state.channel_list_allowed(), Some(false));
    assert_eq!(state.client_list_allowed(), Some(false));

    assert!(state.sync_self_server_groups(&[6, 7, 8]));
    assert_eq!(state.channel_list_allowed(), None);
    assert_eq!(state.client_list_allowed(), None);
}

#[test]
fn directory_state_snapshot_commit_client_cache_and_prune_matrix() {
    let mut state = DirectoryState::default();
    let mut self_client = ClientView::from(client_info(1, 5, "Self"));
    self_client.uid = "self-uid".into();
    let mut peer_client = ClientView::from(client_info(3, 5, "Peer3"));
    peer_client.uid = "peer3-uid".into();

    let commit = state.commit_snapshot(Vec::new(), vec![self_client.clone()], false, Some(1));
    assert!(commit.emitted.is_some());
    assert_eq!(commit.self_uid.as_deref(), Some("self-uid"));

    let commit_dup = state.commit_snapshot(Vec::new(), vec![self_client.clone()], false, Some(1));
    assert!(commit_dup.emitted.is_none());

    let commit_forced = state.commit_snapshot(Vec::new(), vec![self_client], true, Some(1));
    assert!(commit_forced.emitted.is_some());

    state.upsert_client(peer_client);
    let mut mid_client = ClientView::from(client_info(2, 5, "Peer2"));
    mid_client.uid = "peer2-uid".into();
    state.upsert_client(mid_client);
    let (_, clients) = state.snapshot_slices();
    // 统一排序：talk_power 降序 -> 昵称不区分大小写升序 -> id 升序。
    assert_eq!(
        clients.iter().map(|c| c.id).collect::<Vec<_>>(),
        vec![2, 3, 1]
    );

    // 提升 Self 的 talk_power 后应立刻排到首位。
    let mut boosted_self = state.known_client_row(1).unwrap();
    boosted_self.talk_power = 75;
    state.update_existing_client(boosted_self);
    let (_, clients) = state.snapshot_slices();
    assert_eq!(
        clients.iter().map(|c| c.id).collect::<Vec<_>>(),
        vec![1, 2, 3]
    );

    // 语音标志与硬件状态更新不改变 channel_id（移动由 ClientMoved 单独驱动）。
    state.update_client_flags(
        1,
        ClientFlagsPatch {
            input_muted: Some(true),
            output_muted: None,
            has_input_hardware: Some(true),
            has_output_hardware: Some(false),
            away: None,
            away_message: None,
        },
    );
    assert_eq!(state.snapshot_client_channel(1), Some(5));
    assert_eq!(
        state.known_client_row(1).and_then(|c| c.input_muted),
        Some(true)
    );
    assert_eq!(
        state.known_client_row(1).and_then(|c| c.has_input_hardware),
        Some(true)
    );
    assert_eq!(
        state
            .known_client_row(1)
            .and_then(|c| c.has_output_hardware),
        Some(false)
    );

    state.update_client_flags(
        2,
        ClientFlagsPatch {
            input_muted: None,
            output_muted: Some(true),
            has_input_hardware: None,
            has_output_hardware: None,
            away: Some(true),
            away_message: Some(&"brb".to_string()),
        },
    );
    assert_eq!(state.snapshot_client_channel(2), Some(5));
    assert_eq!(
        state.find_client_uid_by_u64(2).as_deref(),
        Some("peer2-uid")
    );

    state.remove_client(2);
    assert!(state.known_client_row(2).is_none());

    assert!(state.should_prune_departed(false));
    assert!(!state.should_prune_departed(true));
    state.set_subscribed_all_channels(true);
    assert!(state.should_prune_departed(true));
    state.set_subscribed_all_channels(false);
    state.set_client_list_allowed(false);
    assert!(state.should_prune_departed(true));
}

#[tokio::test]
async fn on_demand_channel_subscription_handles_lru_eviction_and_2568_blacklist() {
    tokio::task::LocalSet::new()
        .run_until(async {
            let mut actor = audio_actor();
            let client = Client::new(
                tsclient_rs::generateIdentity(0),
                "127.0.0.1:9987".into(),
                "Self".into(),
                tsclient_rs::ClientOptions::default(),
            );
            client.mark_connected();
            actor.client = Some(Arc::new(client));
            actor.self_channel_id = 5;
            actor.directory.set_subscribed_all_channels(false);

            // 容量上限为 2（频道 5 当前所在 + 1 个非当前频道），频道 99 无权订阅（2568）。
            let ops = Arc::new(std::sync::Mutex::new(Vec::<(SubscribeTestOp, u64)>::new()));
            let active = Arc::new(std::sync::Mutex::new(Vec::<u64>::new()));
            let ops_hook = Arc::clone(&ops);
            let active_hook = Arc::clone(&active);
            actor.directory.test_subscribe_hook = Some(Box::new(move |op, cid| {
                ops_hook.lock().unwrap().push((op, cid));
                let mut live = active_hook.lock().unwrap();
                match op {
                    SubscribeTestOp::Subscribe => {
                        if cid == 99 {
                            return Err(tsclient_rs::Error::ServerError {
                                id: "2568".into(),
                                server_message: "insufficient client permissions".into(),
                                extra_message: None,
                            });
                        }
                        if !live.contains(&cid) && live.len() >= 2 {
                            return Err(tsclient_rs::Error::ServerError {
                                id: "3331".into(),
                                server_message: "max channel subscriptions reached".into(),
                                extra_message: None,
                            });
                        }
                        if !live.contains(&cid) {
                            live.push(cid);
                        }
                        Ok(())
                    }
                    SubscribeTestOp::Unsubscribe => {
                        live.retain(|&id| id != cid);
                        Ok(())
                    }
                }
            }));

            // 订阅当前频道 5 与频道 10，均成功；重复订阅频道 10 命中 LRU 缓存不发请求。
            actor.ensure_channel_subscribed(5).await;
            actor.ensure_channel_subscribed(10).await;
            actor.ensure_channel_subscribed(10).await;
            assert_eq!(
                ops.lock().unwrap().as_slice(),
                &[
                    (SubscribeTestOp::Subscribe, 5),
                    (SubscribeTestOp::Subscribe, 10),
                ]
            );

            // 订阅频道 99 遇 2568 加入黑名单；再次请求静默跳过不重发。
            actor.ensure_channel_subscribed(99).await;
            actor.ensure_channel_subscribed(99).await;
            assert!(actor.directory.is_subscribe_denied(99));
            assert_eq!(
                ops.lock()
                    .unwrap()
                    .iter()
                    .filter(|&&(op, cid)| op == SubscribeTestOp::Subscribe && cid == 99)
                    .count(),
                1
            );

            // 订阅频道 20 触发 3331 上限：保护当前频道 5，淘汰最早的非当前频道 10 后重试成功。
            ops.lock().unwrap().clear();
            actor.ensure_channel_subscribed(20).await;
            assert_eq!(
                ops.lock().unwrap().as_slice(),
                &[
                    (SubscribeTestOp::Subscribe, 20),
                    (SubscribeTestOp::Unsubscribe, 10),
                    (SubscribeTestOp::Subscribe, 20),
                ]
            );
            assert_eq!(active.lock().unwrap().as_slice(), &[5, 20]);
            assert_eq!(actor.directory.subscribed_channels(), vec![5, 20]);

            // 收到服务端 ChannelUnsubscribed 信号后移出本地订阅队列。
            actor
                .handle_signal(SessionSignal::ChannelUnsubscribed {
                    epoch: actor.connection_epoch,
                    channel_id: 20,
                })
                .await;
            assert_eq!(actor.directory.subscribed_channels(), vec![5]);
            assert!(!actor.directory.touch_subscribed_channel(20));

            // 权限变更清空黑名单后允许重新尝试订阅 99。
            actor.directory.reset_permissions();
            assert!(!actor.directory.is_subscribe_denied(99));
        })
        .await;
}

#[tokio::test]
async fn subscribe_all_channels_falls_back_on_2568_and_limit_errors() {
    tokio::task::LocalSet::new()
        .run_until(async {
            let calls = Arc::new(std::sync::Mutex::new(Vec::new()));
            let client = Client::new(
                tsclient_rs::generateIdentity(0),
                "127.0.0.1:9987".into(),
                "Self".into(),
                tsclient_rs::ClientOptions {
                    command_middleware: vec![Box::new(SelectiveErrorMiddleware {
                        calls: Arc::clone(&calls),
                        deny_prefixes: vec!["channelsubscribeall"],
                    })],
                    ..Default::default()
                },
            );
            client.mark_connected();
            let mut actor = audio_actor();
            actor.client = Some(Arc::new(client));
            let mut events = actor.events.subscribe();

            actor.subscribe_all_channels().await;
            assert!(!actor.directory.subscribed_all_channels());
            assert!(
                calls
                    .lock()
                    .unwrap()
                    .iter()
                    .any(|c| c.starts_with("channelsubscribeall"))
            );
            let logs: Vec<String> = std::iter::from_fn(|| events.try_recv().ok())
                .filter_map(|ev| match ev {
                    SessionEvent::Log { level, message } if level == "warn" => Some(message),
                    _ => None,
                })
                .collect();
            assert!(
                logs.iter()
                    .any(|msg| msg.contains("on-demand channel subscriptions"))
            );
        })
        .await;
}

#[tokio::test]
async fn realtime_channel_events_cover_all_six_notifications_cascade_delete_and_disable_polling() {
    tokio::task::LocalSet::new()
        .run_until(async {
            let calls = Arc::new(std::sync::Mutex::new(Vec::new()));
            let client = Client::new(
                tsclient_rs::generateIdentity(0),
                "127.0.0.1:9987".into(),
                "Self".into(),
                tsclient_rs::ClientOptions {
                    command_middleware: vec![Box::new(SelectiveErrorMiddleware {
                        calls: Arc::clone(&calls),
                        deny_prefixes: vec![],
                    })],
                    ..Default::default()
                },
            );
            client.mark_connected();

            let mut actor = audio_actor();
            actor.client = Some(Arc::new(client));
            actor.connection_epoch = 4;
            actor.self_client_id = Some(1);
            actor.self_channel_id = 10;
            actor.state = SessionState::Connected {
                client_id: 1,
                channel_id: 10,
            };
            actor.set_fallback_sync_interval(None);

            // Fallback polling disabled: snapshot tick issues zero commands.
            actor.handle_snapshot_tick().await;
            assert!(calls.lock().unwrap().is_empty());

            let initial_channels = vec![
                ChannelView {
                    icon_id: Some(77),
                    id: 10,
                    parent_id: 0,
                    order: Some(0),
                    name: "Lobby".into(),
                    description: "Welcome".into(),
                    max_clients: Some(10),
                    max_clients_limited: Some(true),
                    password_protected: Some(true),
                },
                ChannelView {
                    icon_id: None,
                    id: 20,
                    parent_id: 0,
                    order: Some(10),
                    name: "Squad".into(),
                    description: String::new(),
                    max_clients: None,
                    max_clients_limited: Some(false),
                    password_protected: Some(false),
                },
                ChannelView {
                    icon_id: None,
                    id: 21,
                    parent_id: 20,
                    order: Some(0),
                    name: "Squad-A".into(),
                    description: String::new(),
                    max_clients: None,
                    max_clients_limited: Some(false),
                    password_protected: Some(false),
                },
                ChannelView {
                    icon_id: None,
                    id: 22,
                    parent_id: 21,
                    order: Some(0),
                    name: "Squad-A-1".into(),
                    description: String::new(),
                    max_clients: None,
                    max_clients_limited: Some(false),
                    password_protected: Some(false),
                },
            ];
            actor.commit_snapshot(
                initial_channels,
                vec![ClientView::from(client_info(1, 10, "Self"))],
                true,
            );
            actor.directory.record_subscribed_channel(20);
            actor.directory.record_subscribed_channel(21);
            actor.directory.mark_subscribe_denied(22);
            let mut events = actor.events.subscribe();

            // 1. ChannelCreated inserts right after Lobby (id=10) and emits Channels (not Snapshot).
            actor
                .handle_signal(SessionSignal::ChannelCreated {
                    epoch: 4,
                    event: Box::new(tsclient_rs::ChannelCreatedEvent {
                        channel_id: 15,
                        parent_id: 0,
                        channel: ChannelInfo {
                            id: 15,
                            parent_id: 0,
                            order: 10,
                            name: "Mid".into(),
                            password_protected: Some(false),
                            ..ChannelInfo::default()
                        },
                        changes: tsclient_rs::ChannelChanges::default(),
                        invoker_id: 2,
                        invoker_name: "Admin".into(),
                        invoker_uid: "admin".into(),
                    }),
                })
                .await;
            let Some(SessionEvent::Channels { channels }) = events.try_recv().ok() else {
                panic!("expected SessionEvent::Channels on ChannelCreated");
            };
            let ids: Vec<u64> = channels.iter().map(|c| c.id).collect();
            assert_eq!(ids, vec![10, 15, 20, 21, 22]);

            // 2. ChannelEdited clears icon_id / max_clients / password and updates self codec quality.
            actor
                .handle_signal(SessionSignal::ChannelEdited {
                    epoch: 4,
                    event: Box::new(tsclient_rs::ChannelEditedEvent {
                        channel_id: 10,
                        reason_id: 10,
                        changes: tsclient_rs::ChannelChanges {
                            name: Some("Main Hall".into()),
                            icon_id: tsclient_rs::Patch::Clear,
                            max_clients: tsclient_rs::Patch::Set(-1),
                            is_max_clients_unlimited: tsclient_rs::Patch::Set(true),
                            password_protected: tsclient_rs::Patch::Clear,
                            codec_quality: tsclient_rs::Patch::Set(9),
                            ..Default::default()
                        },
                        invoker_id: 2,
                        invoker_name: "Admin".into(),
                        invoker_uid: "admin".into(),
                        current: None,
                    }),
                })
                .await;
            assert_eq!(actor.current_codec_quality, Some(9));
            let Some(SessionEvent::Channels { channels }) = events.try_recv().ok() else {
                panic!("expected SessionEvent::Channels on ChannelEdited");
            };
            let lobby = channels.iter().find(|c| c.id == 10).unwrap();
            assert_eq!(lobby.name, "Main Hall");
            assert_eq!(lobby.icon_id, None);
            assert_eq!(lobby.max_clients, None);
            assert_eq!(lobby.max_clients_limited, Some(false));
            assert_eq!(lobby.password_protected, Some(false));

            // Duplicate no-op edit short-circuits without emitting.
            actor
                .handle_signal(SessionSignal::ChannelEdited {
                    epoch: 4,
                    event: Box::new(tsclient_rs::ChannelEditedEvent {
                        channel_id: 10,
                        reason_id: 10,
                        changes: tsclient_rs::ChannelChanges {
                            name: Some("Main Hall".into()),
                            ..Default::default()
                        },
                        invoker_id: 2,
                        invoker_name: "Admin".into(),
                        invoker_uid: "admin".into(),
                        current: None,
                    }),
                })
                .await;
            assert!(events.try_recv().is_err());

            // 3. ChannelMoved moves channel 15 to first root position (order=0).
            actor
                .handle_signal(SessionSignal::ChannelMoved {
                    epoch: 4,
                    event: tsclient_rs::ChannelMovedEvent {
                        channel_id: 15,
                        parent_id: 0,
                        order: 0,
                        reason_id: 0,
                        invoker_id: 2,
                        invoker_name: "Admin".into(),
                        invoker_uid: "admin".into(),
                    },
                })
                .await;
            let Some(SessionEvent::Channels { channels }) = events.try_recv().ok() else {
                panic!("expected SessionEvent::Channels on ChannelMoved");
            };
            let ids: Vec<u64> = channels.iter().map(|c| c.id).collect();
            assert_eq!(ids, vec![15, 10, 20, 21, 22]);

            // 4. ChannelDescriptionChanged emits targeted invalidation.
            actor
                .handle_signal(SessionSignal::ChannelDescriptionChanged {
                    epoch: 4,
                    channel_id: 10,
                })
                .await;
            assert!(matches!(
                events.try_recv(),
                Ok(SessionEvent::ChannelDescriptionsInvalidated { channel_ids })
                    if channel_ids == vec![10]
            ));

            // 5. ChannelPasswordChanged queries channelinfo and updates password_protected.
            actor.directory.set_test_channel_info(
                15,
                ChannelInfoLookup {
                    codec: Some(4),
                    codec_quality: Some(6),
                    channel: Some(ChannelView {
                        icon_id: None,
                        id: 15,
                        parent_id: 0,
                        order: Some(0),
                        name: "Mid".into(),
                        description: String::new(),
                        max_clients: None,
                        max_clients_limited: Some(false),
                        password_protected: Some(true),
                    }),
                },
            );
            actor
                .handle_signal(SessionSignal::ChannelPasswordChanged {
                    epoch: 4,
                    channel_id: 15,
                })
                .await;
            let Some(SessionEvent::Channels { channels }) = events.try_recv().ok() else {
                panic!("expected SessionEvent::Channels on ChannelPasswordChanged");
            };
            assert_eq!(
                channels
                    .iter()
                    .find(|c| c.id == 15)
                    .unwrap()
                    .password_protected,
                Some(true)
            );

            // 6. ChannelDeleted on parent 20 cascades to subtree [20, 21, 22]:
            // removes subscriptions, denied set, snapshot rows, and invalidates all descriptions.
            actor
                .handle_signal(SessionSignal::ChannelDeleted {
                    epoch: 4,
                    event: Box::new(tsclient_rs::ChannelDeletedEvent {
                        channel_id: 20,
                        previous: None,
                        invoker_id: 2,
                        invoker_name: "Admin".into(),
                        invoker_uid: "admin".into(),
                    }),
                })
                .await;
            assert!(actor.directory.subscribed_channels().is_empty());
            assert!(!actor.directory.is_subscribe_denied(22));
            let emitted: Vec<SessionEvent> =
                std::iter::from_fn(|| events.try_recv().ok()).collect();
            assert!(emitted.iter().any(|ev| matches!(
                ev,
                SessionEvent::ChannelDescriptionsInvalidated { channel_ids }
                    if channel_ids == &vec![20, 21, 22]
            )));
            let remaining = emitted
                .iter()
                .find_map(|ev| match ev {
                    SessionEvent::Channels { channels } => Some(channels),
                    _ => None,
                })
                .expect("expected Channels event after subtree delete");
            let remaining_ids: Vec<u64> = remaining.iter().map(|c| c.id).collect();
            assert_eq!(remaining_ids, vec![15, 10]);
        })
        .await;
}
