use super::super::*;
use super::*;
use crate::actor::test_support::*;

fn channel_info(id: u64, parent_id: u64, order: u64, name: &str) -> ChannelInfo {
    ChannelInfo {
        id,
        parent_id,
        order,
        name: name.to_string(),
        max_clients: -1,
        max_family_clients: -1,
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
    actor.directory.set_snapshot_for_test(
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
    );
    let mut events = actor.events.subscribe();

    // 等价的 ViewStore 快照（保留既有图标；TS6 自身 cid=0）：合并后仅频道 99 被删触发一次通道列表更新。
    let lobby_with_icon = ChannelInfo {
        icon_id: Some(77),
        max_clients: 12,
        is_max_clients_unlimited: Some(false),
        has_password: true,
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
                max_clients: 12,
                is_max_clients_unlimited: Some(false),
                has_password: true,
                ..channel_info(5, 0, 0, "Main Lobby")
            },
            ChannelInfo {
                codec: 5,
                has_password: true,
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
    actor.directory.set_snapshot_for_test(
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
    );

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

impl tsclient_rs::LineMiddleware for SelectiveErrorMiddleware {
    fn wrap(&self, _: tsclient_rs::LineSender) -> tsclient_rs::LineSender {
        let calls = Arc::clone(&self.calls);
        let deny_prefixes = self.deny_prefixes.clone();
        Arc::new(
            move |line: tsclient_rs::CommandLine, _opts: tsclient_rs::LineOptions| {
                calls.lock().unwrap().push(line.text.clone());
                let denied = deny_prefixes
                    .iter()
                    .any(|prefix| line.text.starts_with(prefix));
                Box::pin(async move {
                    if denied {
                        Err(tsclient_rs::Error::ServerError {
                            code: 2568,
                            server_message: "insufficient client permissions".into(),
                            extra_message: None,
                            failed_permission_id: None,
                            failed_permission: None,
                        })
                    } else {
                        // 用 ServerError 模拟服务器已应答但无数据行的探针，避免 5s 超时等待。
                        Err(tsclient_rs::Error::ServerError {
                            code: 0,
                            server_message: "ok".into(),
                            extra_message: None,
                            failed_permission_id: None,
                            failed_permission: None,
                        })
                    }
                })
            },
        )
    }
}

#[tokio::test]
async fn permission_flags_skip_repeated_2568_queries_and_whoami_keeps_rtt_alive() {
    tokio::task::LocalSet::new()
        .run_until(async {
            let calls = Arc::new(std::sync::Mutex::new(Vec::new()));
            let client = connected_test_client(
                "test",
                tsclient_rs::ClientOptions {
                    line_middleware: vec![Box::new(SelectiveErrorMiddleware {
                        calls: Arc::clone(&calls),
                        deny_prefixes: vec!["channellist ", "clientlist "],
                    })],
                    ..Default::default()
                },
            )
            .await;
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
                tsclient_rs::generate_identity_sync(0).unwrap(),
                "127.0.0.1:9987".into(),
                "Self".into(),
                tsclient_rs::ClientOptions::default(),
            )
            .unwrap();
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
                                code: 2568,
                                server_message: "insufficient client permissions".into(),
                                extra_message: None,
                                failed_permission_id: None,
                                failed_permission: None,
                            });
                        }
                        if !live.contains(&cid) && live.len() >= 2 {
                            return Err(tsclient_rs::Error::ServerError {
                                code: 3331,
                                server_message: "max channel subscriptions reached".into(),
                                extra_message: None,
                                failed_permission_id: None,
                                failed_permission: None,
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
            let client = connected_test_client(
                "Self",
                tsclient_rs::ClientOptions {
                    line_middleware: vec![Box::new(SelectiveErrorMiddleware {
                        calls: Arc::clone(&calls),
                        deny_prefixes: vec!["channelsubscribeall"],
                    })],
                    ..Default::default()
                },
            )
            .await;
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
            let client = connected_test_client(
                "Self",
                tsclient_rs::ClientOptions {
                    line_middleware: vec![Box::new(SelectiveErrorMiddleware {
                        calls: Arc::clone(&calls),
                        deny_prefixes: vec![],
                    })],
                    ..Default::default()
                },
            )
            .await;

            let mut actor = audio_actor();
            actor.client = Some(Arc::new(client));
            actor.connection_epoch = 4;
            actor.self_client_id = Some(1);
            actor.self_channel_id = 10;
            actor.state = SessionState::Connected {
                client_id: 1,
                channel_id: 10,
                screen_share_supported: false,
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
                        changes: tsclient_rs::ChannelChanges {
                            order: Some(10),
                            name: Some("Mid".into()),
                            has_password: Some(false),
                            ..Default::default()
                        },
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
                            max_clients: Some(-1),
                            is_max_clients_unlimited: tsclient_rs::Patch::Set(true),
                            has_password: Some(false),
                            codec_quality: Some(9),
                            ..Default::default()
                        },
                        invoker_id: 2,
                        invoker_name: "Admin".into(),
                        invoker_uid: "admin".into(),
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

type MockLineHandler =
    Arc<dyn Fn(&str) -> Result<Vec<HashMap<String, String>>, tsclient_rs::Error> + Send + Sync>;

struct MockCommandMiddleware {
    calls: Arc<std::sync::Mutex<Vec<String>>>,
    handler: MockLineHandler,
}

impl tsclient_rs::LineMiddleware for MockCommandMiddleware {
    fn wrap(&self, _: tsclient_rs::LineSender) -> tsclient_rs::LineSender {
        let calls = Arc::clone(&self.calls);
        let handler = Arc::clone(&self.handler);
        Arc::new(
            move |line: tsclient_rs::CommandLine, _opts: tsclient_rs::LineOptions| {
                calls.lock().unwrap().push(line.text.clone());
                let result = handler(&line.text);
                Box::pin(async move { result })
            },
        )
    }
}

fn mock_row(pairs: &[(&str, &str)]) -> HashMap<String, String> {
    pairs
        .iter()
        .map(|(k, v)| ((*k).to_string(), (*v).to_string()))
        .collect()
}

fn permission_denied_error() -> tsclient_rs::Error {
    tsclient_rs::Error::ServerError {
        code: 2568,
        server_message: "insufficient client permissions".into(),
        extra_message: None,
        failed_permission_id: None,
        failed_permission: None,
    }
}

async fn mock_connected_client(
    calls: Arc<std::sync::Mutex<Vec<String>>>,
    handler: impl Fn(&str) -> Result<Vec<HashMap<String, String>>, tsclient_rs::Error>
    + Send
    + Sync
    + 'static,
) -> Arc<Client> {
    let client = connected_test_client(
        "Self",
        tsclient_rs::ClientOptions {
            line_middleware: vec![Box::new(MockCommandMiddleware {
                calls,
                handler: Arc::new(handler),
            })],
            ..Default::default()
        },
    )
    .await;
    Arc::new(client)
}

#[tokio::test]
async fn refresh_snapshot_resolves_codec_for_discovered_channel_when_self_channel_was_zero() {
    tokio::task::LocalSet::new()
        .run_until(async {
            let calls = Arc::new(std::sync::Mutex::new(Vec::new()));
            let client = mock_connected_client(Arc::clone(&calls), |line| {
                if line.starts_with("channellist ") {
                    Ok(vec![mock_row(&[
                        ("cid", "4"),
                        ("pid", "0"),
                        ("channel_order", "0"),
                        ("channel_name", "Welcome"),
                        ("channel_codec", "5"),
                        ("channel_codec_quality", "10"),
                    ])])
                } else if line.starts_with("clientlist ") {
                    Ok(vec![mock_row(&[
                        ("clid", "1"),
                        ("cid", "4"),
                        ("client_nickname", "Self"),
                        ("client_unique_identifier", "self-uid"),
                    ])])
                } else {
                    Err(permission_denied_error())
                }
            })
            .await;

            let mut actor = audio_actor();
            actor.audio_enabled = true;
            actor.mic_permitted = false;
            actor.capture_active = false;
            actor.client = Some(client);
            actor.self_client_id = Some(1);
            actor.self_channel_id = 0;
            actor.state = SessionState::Connected {
                client_id: 1,
                channel_id: 0,
                screen_share_supported: false,
            };
            let mut events = actor.events.subscribe();

            actor.refresh_snapshot(true).await.unwrap();

            assert_eq!(actor.self_channel_id, 4);
            assert_eq!(actor.current_codec, 5);
            assert_eq!(actor.current_codec_quality, Some(10));
            assert_eq!(actor.voice_state.message, None);
            let voice_notices: Vec<String> = std::iter::from_fn(|| events.try_recv().ok())
                .filter_map(|ev| match ev {
                    SessionEvent::Voice(view) => view.message,
                    _ => None,
                })
                .collect();
            assert!(
                voice_notices.is_empty(),
                "unexpected voice notices: {voice_notices:?}"
            );
            assert!(
                !calls
                    .lock()
                    .unwrap()
                    .iter()
                    .any(|c| c.starts_with("channelinfo ")),
                "channelinfo fallback should not run when channellist already provides codec"
            );
        })
        .await;
}

#[tokio::test]
async fn refresh_snapshot_falls_back_to_channelinfo_for_discovered_channel_when_directory_denied() {
    tokio::task::LocalSet::new()
        .run_until(async {
            let calls = Arc::new(std::sync::Mutex::new(Vec::new()));
            let client = mock_connected_client(Arc::clone(&calls), |line| {
                if line.starts_with("channellist ") {
                    Err(permission_denied_error())
                } else if line.starts_with("clientlist ") {
                    Ok(vec![mock_row(&[
                        ("clid", "1"),
                        ("cid", "9"),
                        ("client_nickname", "Self"),
                        ("client_unique_identifier", "self-uid"),
                    ])])
                } else if line.starts_with("channelinfo cid=9") {
                    Ok(vec![mock_row(&[
                        ("channel_name", "Lobby"),
                        ("channel_codec", "4"),
                        ("channel_codec_quality", "8"),
                    ])])
                } else {
                    Err(permission_denied_error())
                }
            })
            .await;

            let mut actor = audio_actor();
            actor.audio_enabled = true;
            actor.mic_permitted = false;
            actor.capture_active = false;
            actor.client = Some(client);
            actor.self_client_id = Some(1);
            actor.self_channel_id = 0;
            actor.state = SessionState::Connected {
                client_id: 1,
                channel_id: 0,
                screen_share_supported: false,
            };
            let mut events = actor.events.subscribe();

            actor.refresh_snapshot(true).await.unwrap();

            assert_eq!(actor.self_channel_id, 9);
            assert_eq!(actor.current_codec, 4);
            assert_eq!(actor.current_codec_quality, Some(8));
            assert_eq!(actor.voice_state.message, None);
            assert!(
                calls
                    .lock()
                    .unwrap()
                    .iter()
                    .any(|c| c.starts_with("channelinfo cid=9")),
                "expected channelinfo fallback for discovered channel 9"
            );
            let voice_notices: Vec<String> = std::iter::from_fn(|| events.try_recv().ok())
                .filter_map(|ev| match ev {
                    SessionEvent::Voice(view) => view.message,
                    _ => None,
                })
                .collect();
            assert!(voice_notices.is_empty());
        })
        .await;
}

#[tokio::test]
async fn refresh_snapshot_reads_target_channel_codec_after_move_when_previous_channel_is_gone() {
    tokio::task::LocalSet::new()
        .run_until(async {
            let calls = Arc::new(std::sync::Mutex::new(Vec::new()));
            let client = mock_connected_client(Arc::clone(&calls), |line| {
                if line.starts_with("channellist ") {
                    // Previous temporary channel 10 is already deleted; only destination 48 exists.
                    Ok(vec![mock_row(&[
                        ("cid", "48"),
                        ("pid", "0"),
                        ("channel_order", "0"),
                        ("channel_name", "Music"),
                        ("channel_codec", "5"),
                        ("channel_codec_quality", "10"),
                    ])])
                } else if line.starts_with("clientlist ") {
                    Ok(vec![mock_row(&[
                        ("clid", "1"),
                        ("cid", "48"),
                        ("client_nickname", "Self"),
                        ("client_unique_identifier", "self-uid"),
                    ])])
                } else {
                    Err(permission_denied_error())
                }
            })
            .await;

            let mut actor = audio_actor();
            actor.audio_enabled = true;
            actor.mic_permitted = false;
            actor.capture_active = false;
            actor.client = Some(client);
            actor.self_client_id = Some(1);
            actor.self_channel_id = 10;
            actor.current_codec = 4;
            actor.current_codec_quality = Some(6);
            actor.state = SessionState::Connected {
                client_id: 1,
                channel_id: 10,
                screen_share_supported: false,
            };
            let mut events = actor.events.subscribe();

            actor.refresh_snapshot(true).await.unwrap();

            assert_eq!(actor.self_channel_id, 48);
            assert_eq!(actor.current_codec, 5);
            assert_eq!(actor.current_codec_quality, Some(10));
            assert_eq!(actor.voice_state.message, None);
            assert!(
                !calls
                    .lock()
                    .unwrap()
                    .iter()
                    .any(|c| c.starts_with("channelinfo cid=10")),
                "must not query deleted previous channel 10"
            );
            let voice_notices: Vec<String> = std::iter::from_fn(|| events.try_recv().ok())
                .filter_map(|ev| match ev {
                    SessionEvent::Voice(view) => view.message,
                    _ => None,
                })
                .collect();
            assert!(voice_notices.is_empty());
        })
        .await;
}

#[tokio::test]
async fn refresh_snapshot_skips_codec_unavailable_when_self_channel_is_still_unknown() {
    tokio::task::LocalSet::new()
        .run_until(async {
            let calls = Arc::new(std::sync::Mutex::new(Vec::new()));
            let client = mock_connected_client(Arc::clone(&calls), |line| {
                if line.starts_with("channellist ") {
                    Ok(vec![mock_row(&[
                        ("cid", "1"),
                        ("pid", "0"),
                        ("channel_order", "0"),
                        ("channel_name", "Lobby"),
                        ("channel_codec", "4"),
                        ("channel_codec_quality", "6"),
                    ])])
                } else if line.starts_with("clientlist ") {
                    Ok(vec![mock_row(&[
                        ("clid", "1"),
                        ("cid", "0"),
                        ("client_nickname", "Self"),
                        ("client_unique_identifier", "self-uid"),
                    ])])
                } else {
                    Err(permission_denied_error())
                }
            })
            .await;

            let mut actor = audio_actor();
            actor.audio_enabled = true;
            actor.mic_permitted = false;
            actor.capture_active = false;
            actor.client = Some(client);
            actor.self_client_id = Some(1);
            actor.self_channel_id = 0;
            actor.state = SessionState::Connected {
                client_id: 1,
                channel_id: 0,
                screen_share_supported: false,
            };
            let mut events = actor.events.subscribe();

            actor.refresh_snapshot(true).await.unwrap();

            assert_eq!(actor.self_channel_id, 0);
            assert_eq!(actor.voice_state.message, None);
            assert!(
                !calls
                    .lock()
                    .unwrap()
                    .iter()
                    .any(|c| c.starts_with("channelinfo ")),
                "must not query channelinfo for channel 0"
            );
            let voice_notices: Vec<String> = std::iter::from_fn(|| events.try_recv().ok())
                .filter_map(|ev| match ev {
                    SessionEvent::Voice(view) => view.message,
                    _ => None,
                })
                .collect();
            assert!(voice_notices.is_empty());
        })
        .await;
}

#[tokio::test]
async fn group_signals_invalidate_caches_and_clear_moved_channel_groups() {
    tokio::task::LocalSet::new()
        .run_until(async {
            let mut actor = audio_actor();
            actor.connection_epoch = 1;
            actor.epoch.store(1, Ordering::SeqCst);
            actor.self_client_id = Some(1);
            actor.self_channel_id = 10;
            actor.state = SessionState::Connected {
                client_id: 1,
                channel_id: 10,
                screen_share_supported: false,
            };

            let ch10 = ChannelView {
                icon_id: None,
                id: 10,
                parent_id: 0,
                order: Some(0),
                name: "Lobby".into(),
                description: String::new(),
                max_clients: None,
                max_clients_limited: None,
                password_protected: Some(false),
            };
            let me = ClientView {
                id: 1,
                uid: "self-uid".into(),
                nickname: "Self".into(),
                channel_id: 10,
                server_groups: vec![6, 8],
                channel_group_id: Some(5),
                channel_group_inherited_channel_id: Some(2),
                ..Default::default()
            };
            let peer = ClientView {
                id: 2,
                uid: "peer-uid".into(),
                nickname: "Peer".into(),
                channel_id: 10,
                server_groups: vec![8],
                channel_group_id: Some(5),
                channel_group_inherited_channel_id: Some(2),
                ..Default::default()
            };
            actor.directory.set_self_server_groups(&[6, 8]);
            actor.directory.set_self_channel_group(Some(5));
            actor.commit_snapshot(vec![ch10], vec![me, peer], true);

            let mut events = actor.events.subscribe();

            // 1. AccessChanged resets cached permissions and emits AccessChanged; stale epoch ignored.
            actor.directory.set_channel_list_allowed(false);
            actor
                .handle_signal(SessionSignal::AccessChanged { epoch: 99 })
                .await;
            assert_eq!(actor.directory.channel_list_allowed(), Some(false));
            assert!(events.try_recv().is_err());

            actor
                .handle_signal(SessionSignal::AccessChanged { epoch: 1 })
                .await;
            assert_eq!(actor.directory.channel_list_allowed(), None);
            assert!(matches!(events.try_recv(), Ok(SessionEvent::AccessChanged)));

            // 2. ClientServerGroupChanged updates peer row, emits ClientUpdated, and survives stale ViewStore.
            actor
                .handle_signal(SessionSignal::ClientServerGroupChanged {
                    epoch: 1,
                    client_id: 2,
                    uid: "peer-uid".into(),
                    group_id: 6,
                    added: true,
                })
                .await;
            assert_eq!(
                actor.directory.known_client_row(2).unwrap().server_groups,
                vec![6, 8]
            );
            assert!(matches!(
                events.try_recv(),
                Ok(SessionEvent::ClientUpdated(ref row))
                    if row.id == 2 && row.server_groups == vec![6, 8]
            ));

            // Stale ViewStore snapshot still carrying server_groups=[8] must NOT revert peer's [6, 8].
            actor.handle_view_snapshot(
                Vec::new(),
                vec![
                    ClientInfo {
                        id: 1,
                        uid: Some("self-uid".into()),
                        nickname: "Self".into(),
                        channel_id: 10,
                        server_groups: Some(vec![6, 8]),
                        channel_group_id: Some(5),
                        ..Default::default()
                    },
                    ClientInfo {
                        id: 2,
                        uid: Some("peer-uid".into()),
                        nickname: "Peer".into(),
                        channel_id: 10,
                        server_groups: Some(vec![8]),
                        channel_group_id: Some(5),
                        ..Default::default()
                    },
                ],
            );
            assert_eq!(
                actor.directory.known_client_row(2).unwrap().server_groups,
                vec![6, 8]
            );
            while events.try_recv().is_ok() {}

            // 3. handle_view_snapshot emits AccessChanged when self_channel_group_id changes.
            actor.handle_view_snapshot(
                Vec::new(),
                vec![ClientInfo {
                    id: 1,
                    uid: Some("self-uid".into()),
                    nickname: "Self".into(),
                    channel_id: 10,
                    server_groups: Some(vec![6, 8]),
                    channel_group_id: Some(9),
                    ..Default::default()
                }],
            );
            let view_events: Vec<SessionEvent> =
                std::iter::from_fn(|| events.try_recv().ok()).collect();
            assert!(
                view_events
                    .iter()
                    .any(|e| matches!(e, SessionEvent::AccessChanged))
            );

            // 4. ClientServerGroupChanged for self updates self_server_groups & emits AccessChanged.
            actor
                .handle_signal(SessionSignal::ClientServerGroupChanged {
                    epoch: 1,
                    client_id: 1,
                    uid: "self-uid".into(),
                    group_id: 6,
                    added: false,
                })
                .await;
            assert_eq!(actor.directory.self_server_groups(), &[8]);
            let self_sg_events: Vec<SessionEvent> =
                std::iter::from_fn(|| events.try_recv().ok()).collect();
            assert!(
                self_sg_events
                    .iter()
                    .any(|e| matches!(e, SessionEvent::AccessChanged))
            );
            assert!(self_sg_events.iter().any(|e| matches!(
                e,
                SessionEvent::ClientUpdated(row) if row.id == 1 && row.server_groups == vec![8]
            )));

            // 5. ClientChannelGroupChanged updates channel_group_id & inherited_channel_id on matching
            //    channel, and emits AccessChanged for self.
            actor
                .handle_signal(SessionSignal::ClientChannelGroupChanged {
                    epoch: 1,
                    client_id: 1,
                    channel_id: 10,
                    channel_group_id: 8,
                    inherited_channel_id: 0,
                })
                .await;
            let updated_self = actor.directory.known_client_row(1).unwrap();
            assert_eq!(updated_self.channel_group_id, Some(8));
            assert_eq!(updated_self.channel_group_inherited_channel_id, None);
            let self_cg_events: Vec<SessionEvent> =
                std::iter::from_fn(|| events.try_recv().ok()).collect();
            assert!(
                self_cg_events
                    .iter()
                    .any(|e| matches!(e, SessionEvent::AccessChanged))
            );

            // 6. Cross-channel move clears channel_group_id & inherited_channel_id, and suppresses
            //    stale ViewStore channel_group_id until a new ClientChannelGroupChanged arrives.
            actor.directory.upsert_client(ClientView {
                id: 2,
                uid: "peer-uid".into(),
                nickname: "Peer".into(),
                channel_id: 10,
                server_groups: vec![6, 8],
                channel_group_id: Some(5),
                channel_group_inherited_channel_id: Some(2),
                ..Default::default()
            });
            actor
                .handle_signal(SessionSignal::ClientMoved {
                    epoch: 1,
                    id: 2,
                    channel_id: 20,
                })
                .await;
            let moved_peer = actor.directory.known_client_row(2).unwrap();
            assert_eq!(moved_peer.channel_id, 20);
            assert_eq!(moved_peer.channel_group_id, None);
            assert_eq!(moved_peer.channel_group_inherited_channel_id, None);

            actor.handle_view_snapshot(
                Vec::new(),
                vec![
                    ClientInfo {
                        id: 1,
                        uid: Some("self-uid".into()),
                        nickname: "Self".into(),
                        channel_id: 10,
                        server_groups: Some(vec![8]),
                        channel_group_id: Some(8),
                        ..Default::default()
                    },
                    ClientInfo {
                        id: 2,
                        uid: Some("peer-uid".into()),
                        nickname: "Peer".into(),
                        channel_id: 20,
                        server_groups: Some(vec![8]),
                        channel_group_id: Some(5),
                        channel_group_inherited_channel_id: Some(2),
                        ..Default::default()
                    },
                ],
            );
            let peer_after_view = actor.directory.known_client_row(2).unwrap();
            assert_eq!(peer_after_view.channel_group_id, None);
            assert_eq!(peer_after_view.channel_group_inherited_channel_id, None);
            while events.try_recv().is_ok() {}

            // 7. ClientUpdated changing self channel_group_id emits AccessChanged.
            actor
                .handle_signal(SessionSignal::ClientUpdated {
                    epoch: 1,
                    event: Box::new(tsclient_rs::ClientUpdatedEvent {
                        id: 1,
                        changes: tsclient_rs::ClientChanges {
                            channel_group_id: tsclient_rs::Patch::Set(5),
                            ..Default::default()
                        },
                        invoker_id: 0,
                        invoker_name: String::new(),
                        invoker_uid: String::new(),
                    }),
                })
                .await;
            let updated_events: Vec<SessionEvent> =
                std::iter::from_fn(|| events.try_recv().ok()).collect();
            assert!(
                updated_events
                    .iter()
                    .any(|e| matches!(e, SessionEvent::AccessChanged))
            );
        })
        .await;
}

#[tokio::test]
async fn group_override_and_channel_group_edge_cases() {
    tokio::task::LocalSet::new()
        .run_until(async {
            // 1. ClientJoined with direct (cgid=5, inh=None) or changed (cgid=9, inh=None) must
            //    NOT resurrect prev.channel_group_inherited_channel_id = Some(2).
            let mut actor = audio_actor();
            actor.connection_epoch = 2;
            actor.epoch.store(2, Ordering::SeqCst);
            actor.self_client_id = Some(1);
            actor.self_uid = Some("self-uid".into());
            actor.self_channel_id = 10;
            actor.directory.set_self_server_groups(&[6, 8]);
            actor.directory.upsert_client(ClientView {
                id: 2,
                uid: "peer-a".into(),
                nickname: "PeerA".into(),
                channel_id: 10,
                server_groups: vec![8],
                channel_group_id: Some(5),
                channel_group_inherited_channel_id: Some(2),
                ..Default::default()
            });
            actor
                .handle_signal(SessionSignal::ClientJoined {
                    epoch: 2,
                    client: Box::new(ClientView {
                        id: 2,
                        uid: "peer-a".into(),
                        nickname: "PeerA".into(),
                        channel_id: 10,
                        server_groups: vec![8],
                        channel_group_id: Some(5),
                        channel_group_inherited_channel_id: None,
                        ..Default::default()
                    }),
                    avatar_hash: None,
                })
                .await;
            let joined_pinned = actor.directory.known_client_row(2).unwrap();
            assert_eq!(joined_pinned.channel_group_id, Some(5));
            assert_eq!(joined_pinned.channel_group_inherited_channel_id, None);

            // 2. ClientServerGroupChanged with group_id == 0 is a no-op (no AccessChanged).
            let mut events = actor.events.subscribe();
            actor
                .handle_signal(SessionSignal::ClientServerGroupChanged {
                    epoch: 2,
                    client_id: 1,
                    uid: "self-uid".into(),
                    group_id: 0,
                    added: true,
                })
                .await;
            assert!(events.try_recv().is_err());

            // 3. ClientServerGroupChanged for self when self is absent from known_clients/ViewStore
            //    falls back to self_server_groups cleanly.
            actor
                .handle_signal(SessionSignal::ClientServerGroupChanged {
                    epoch: 2,
                    client_id: 1,
                    uid: "self-uid".into(),
                    group_id: 6,
                    added: false,
                })
                .await;
            assert_eq!(actor.directory.self_server_groups(), &[8]);
            assert_eq!(
                actor.directory.server_group_override(1, "self-uid"),
                Some(&[8_u64][..])
            );
            assert!(matches!(events.try_recv(), Ok(SessionEvent::AccessChanged)));

            // 4. UID-bound server_group_overrides are dropped if clid is reused by another UID.
            actor
                .handle_signal(SessionSignal::ClientServerGroupChanged {
                    epoch: 2,
                    client_id: 2,
                    uid: "peer-a".into(),
                    group_id: 6,
                    added: true,
                })
                .await;
            assert_eq!(
                actor.directory.server_group_override(2, "peer-a"),
                Some(&[6_u64, 8][..])
            );
            assert_eq!(actor.directory.server_group_override(2, "peer-b"), None);
            let mut reused_rows = vec![ClientView {
                id: 2,
                uid: "peer-b".into(),
                nickname: "PeerB".into(),
                channel_id: 10,
                server_groups: vec![9],
                ..Default::default()
            }];
            actor
                .directory
                .overlay_view_store_overrides(&mut reused_rows);
            assert_eq!(reused_rows[0].server_groups, vec![9]);
            assert_eq!(actor.directory.server_group_override(2, "peer-a"), None);

            // 5. read_clients preserves moved_channel_group_cleared when `clientlist` omits cgid.
            struct StaticClientListMiddleware;
            impl tsclient_rs::LineMiddleware for StaticClientListMiddleware {
                fn wrap(&self, _: tsclient_rs::LineSender) -> tsclient_rs::LineSender {
                    Arc::new(
                        move |line: tsclient_rs::CommandLine, _opts: tsclient_rs::LineOptions| {
                            Box::pin(async move {
                                if line.text.starts_with("clientlist ") {
                                    let row: HashMap<String, String> = [
                                        ("clid", "2"),
                                        ("cid", "20"),
                                        ("client_nickname", "PeerA"),
                                        ("client_unique_identifier", "peer-a"),
                                        ("client_servergroups", "8"),
                                    ]
                                    .into_iter()
                                    .map(|(k, v)| (k.to_string(), v.to_string()))
                                    .collect();
                                    Ok(vec![row])
                                } else {
                                    Ok(Vec::new())
                                }
                            })
                        },
                    )
                }
            }
            let client = Arc::new(
                connected_test_client(
                    "Self",
                    tsclient_rs::ClientOptions {
                        line_middleware: vec![Box::new(StaticClientListMiddleware)],
                        ..Default::default()
                    },
                )
                .await,
            );
            actor.client = Some(Arc::clone(&client));
            actor.directory.set_subscribed_all_channels(false);
            actor.directory.note_client_moved_channel_cleared(2, 20);
            let (rows, from_dir_only) = actor.read_clients(&client).await.unwrap();
            assert!(!from_dir_only);
            assert!(actor.directory.is_channel_group_cleared(2, 20));
            let listed_peer = rows.iter().find(|r| r.id == 2).unwrap();
            assert_eq!(listed_peer.channel_group_id, None);
        })
        .await;
}

#[tokio::test]
async fn client_channel_group_changed_emits_structured_debug_log() {
    use std::collections::BTreeMap;
    use std::sync::Mutex;
    use tracing::field::{Field, Visit};
    use tracing::instrument::WithSubscriber;
    use tracing_subscriber::layer::{Context, SubscriberExt};

    #[derive(Default)]
    struct FieldCollector(BTreeMap<String, String>);

    impl Visit for FieldCollector {
        fn record_str(&mut self, field: &Field, value: &str) {
            self.0.insert(field.name().to_string(), value.to_string());
        }

        fn record_debug(&mut self, field: &Field, value: &dyn std::fmt::Debug) {
            self.0
                .insert(field.name().to_string(), format!("{value:?}"));
        }
    }

    struct CapturedEvent {
        target: &'static str,
        level: tracing::Level,
        fields: BTreeMap<String, String>,
    }

    struct CaptureLayer {
        events: Arc<Mutex<Vec<CapturedEvent>>>,
    }

    impl<S: tracing::Subscriber> tracing_subscriber::Layer<S> for CaptureLayer {
        fn on_event(&self, event: &tracing::Event<'_>, _ctx: Context<'_, S>) {
            let mut collector = FieldCollector::default();
            event.record(&mut collector);
            self.events.lock().unwrap().push(CapturedEvent {
                target: event.metadata().target(),
                level: *event.metadata().level(),
                fields: collector.0,
            });
        }
    }

    let captured = Arc::new(Mutex::new(Vec::new()));
    let subscriber = tracing_subscriber::registry().with(CaptureLayer {
        events: Arc::clone(&captured),
    });

    tokio::task::LocalSet::new()
        .run_until(
            async {
                let mut actor = audio_actor();
                actor.connection_epoch = 1;
                actor.epoch.store(1, Ordering::SeqCst);
                actor.directory.upsert_client(ClientView {
                    id: 2,
                    uid: "peer-2".into(),
                    nickname: "Peer".into(),
                    channel_id: 15,
                    ..Default::default()
                });

                // 1. Inherited from parent channel 10 into child channel 15 -> inherited = true, stored as Some(10).
                actor
                    .handle_signal(SessionSignal::ClientChannelGroupChanged {
                        epoch: 1,
                        client_id: 2,
                        channel_id: 15,
                        channel_group_id: 5,
                        inherited_channel_id: 10,
                    })
                    .await;
                let row = actor.directory.known_client_row(2).unwrap();
                assert_eq!(row.channel_group_id, Some(5));
                assert_eq!(row.channel_group_inherited_channel_id, Some(10));

                // 2. Directly assigned on channel 15 (inherited_channel_id == channel_id) -> inherited = false, normalized to None.
                actor
                    .handle_signal(SessionSignal::ClientChannelGroupChanged {
                        epoch: 1,
                        client_id: 2,
                        channel_id: 15,
                        channel_group_id: 5,
                        inherited_channel_id: 15,
                    })
                    .await;
                let row = actor.directory.known_client_row(2).unwrap();
                assert_eq!(row.channel_group_id, Some(5));
                assert_eq!(row.channel_group_inherited_channel_id, None);

                // 3. Zero inherited_channel_id -> inherited = false, normalized to None.
                actor
                    .handle_signal(SessionSignal::ClientChannelGroupChanged {
                        epoch: 1,
                        client_id: 2,
                        channel_id: 15,
                        channel_group_id: 8,
                        inherited_channel_id: 0,
                    })
                    .await;
                let row = actor.directory.known_client_row(2).unwrap();
                assert_eq!(row.channel_group_id, Some(8));
                assert_eq!(row.channel_group_inherited_channel_id, None);

                // 4. Zero channel_group_id with non-zero inherited_channel_id -> inherited = false, normalized to None.
                actor
                    .handle_signal(SessionSignal::ClientChannelGroupChanged {
                        epoch: 1,
                        client_id: 2,
                        channel_id: 15,
                        channel_group_id: 0,
                        inherited_channel_id: 10,
                    })
                    .await;
                let row = actor.directory.known_client_row(2).unwrap();
                assert_eq!(row.channel_group_id, None);
                assert_eq!(row.channel_group_inherited_channel_id, None);

                // 5. Zero channel_id with non-zero inherited_channel_id -> signal log reports inherited = false.
                actor
                    .handle_signal(SessionSignal::ClientChannelGroupChanged {
                        epoch: 1,
                        client_id: 2,
                        channel_id: 0,
                        channel_group_id: 5,
                        inherited_channel_id: 10,
                    })
                    .await;
                let row = actor.directory.known_client_row(2).unwrap();
                assert_eq!(row.channel_group_id, Some(5));
                assert_eq!(row.channel_group_inherited_channel_id, Some(10));

                // 6. Zero channel_id with inherited_channel_id matching row.channel_id -> normalized to None.
                actor
                    .handle_signal(SessionSignal::ClientChannelGroupChanged {
                        epoch: 1,
                        client_id: 2,
                        channel_id: 0,
                        channel_group_id: 5,
                        inherited_channel_id: 15,
                    })
                    .await;
                let row = actor.directory.known_client_row(2).unwrap();
                assert_eq!(row.channel_group_id, Some(5));
                assert_eq!(row.channel_group_inherited_channel_id, None);

                // Stale epoch is ignored without logging.
                actor
                    .handle_signal(SessionSignal::ClientChannelGroupChanged {
                        epoch: 99,
                        client_id: 2,
                        channel_id: 15,
                        channel_group_id: 5,
                        inherited_channel_id: 10,
                    })
                    .await;
            }
            .with_subscriber(subscriber),
        )
        .await;

    let events = captured.lock().unwrap();
    let cg_logs: Vec<&CapturedEvent> = events
        .iter()
        .filter(|ev| {
            ev.target == "session"
                && ev.level == tracing::Level::DEBUG
                && ev.fields.get("message").map(String::as_str)
                    == Some("client channel group changed")
        })
        .collect();
    assert_eq!(cg_logs.len(), 6);

    assert_eq!(
        cg_logs[0].fields.get("client_id").map(String::as_str),
        Some("2")
    );
    assert_eq!(
        cg_logs[0].fields.get("channel_id").map(String::as_str),
        Some("15")
    );
    assert_eq!(
        cg_logs[0]
            .fields
            .get("channel_group_id")
            .map(String::as_str),
        Some("5")
    );
    assert_eq!(
        cg_logs[0]
            .fields
            .get("inherited_channel_id")
            .map(String::as_str),
        Some("10")
    );
    assert_eq!(
        cg_logs[0].fields.get("inherited").map(String::as_str),
        Some("true")
    );

    assert_eq!(
        cg_logs[1]
            .fields
            .get("inherited_channel_id")
            .map(String::as_str),
        Some("15")
    );
    assert_eq!(
        cg_logs[1].fields.get("inherited").map(String::as_str),
        Some("false")
    );

    assert_eq!(
        cg_logs[2]
            .fields
            .get("inherited_channel_id")
            .map(String::as_str),
        Some("0")
    );
    assert_eq!(
        cg_logs[2].fields.get("inherited").map(String::as_str),
        Some("false")
    );

    assert_eq!(
        cg_logs[3]
            .fields
            .get("channel_group_id")
            .map(String::as_str),
        Some("0")
    );
    assert_eq!(
        cg_logs[3].fields.get("inherited").map(String::as_str),
        Some("false")
    );

    assert_eq!(
        cg_logs[4].fields.get("channel_id").map(String::as_str),
        Some("0")
    );
    assert_eq!(
        cg_logs[4].fields.get("inherited").map(String::as_str),
        Some("false")
    );

    assert_eq!(
        cg_logs[5]
            .fields
            .get("inherited_channel_id")
            .map(String::as_str),
        Some("15")
    );
    assert_eq!(
        cg_logs[5].fields.get("inherited").map(String::as_str),
        Some("false")
    );
}
