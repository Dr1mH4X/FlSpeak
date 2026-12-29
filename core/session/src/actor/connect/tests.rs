use super::super::*;
use super::*;
use crate::actor::test_support::*;

#[test]
fn editing_an_active_address_requires_disconnect_before_persistence() {
    let mut actor = audio_actor();
    let original = actor
        .registry
        .register("Original", "a.example.com")
        .unwrap();
    actor.active_server_id = Some(original.id.clone());
    actor.state = SessionState::Connected {
        client_id: 1,
        channel_id: 1,
        screen_share_supported: false,
    };
    assert!(matches!(
        actor.update_server(
            original.id.clone(),
            "New".into(),
            "b.example.com".into(),
            server::ServerProfileOptions::default(),
        ),
        Err(SessionError::Protocol(_))
    ));
    assert_eq!(actor.registry.profiles(), &[original]);
}

#[tokio::test]
async fn failed_registry_writes_reject_the_operation_and_preserve_memory() {
    let _guard = crate::settings::manager::TEST_SETTINGS_LOCK.lock().await;
    for operation in ["add", "remove", "edit"] {
        let root = std::env::temp_dir().join(format!(
            "flspeak-registry-operation-{:x}",
            rand::random::<u64>()
        ));
        let path = root.join("preferences.json");
        tokio::fs::create_dir_all(&root).await.unwrap();
        SettingsManager::init(path.clone()).unwrap();
        tokio::fs::remove_file(&path).await.unwrap();
        tokio::fs::create_dir_all(&path).await.unwrap();
        tokio::fs::write(path.join("keep"), b"preserve")
            .await
            .unwrap();
        let mut actor = audio_actor();
        actor.store_path = path;
        let original = actor
            .registry
            .register("Original", "a.example.com")
            .unwrap();
        let mut events = actor.events.subscribe();
        let rejected = match operation {
            "remove" => actor.remove(original.id.clone()).await.is_err(),
            "edit" => actor
                .update_server(
                    original.id.clone(),
                    "Renamed".into(),
                    "b.example.com".into(),
                    server::ServerProfileOptions::default(),
                )
                .is_err(),
            _ => actor
                .register(
                    "New".into(),
                    "b.example.com".into(),
                    server::ServerProfileOptions::default(),
                )
                .await
                .is_err(),
        };
        let profiles = actor.registry.profiles().to_vec();
        let emitted = events.try_recv().is_ok();
        tokio::fs::remove_dir_all(&root).await.unwrap();
        assert!(rejected);
        assert_eq!(profiles, vec![original]);
        assert!(!emitted);
    }
}

#[test]
fn reconnect_backoff_starts_fast_then_backs_off() {
    assert_eq!(reconnect_delay(1), Duration::from_secs(1));
    assert_eq!(reconnect_delay(2), Duration::from_secs(2));
    assert_eq!(reconnect_delay(3), Duration::from_secs(4));
    assert_eq!(reconnect_delay(4), Duration::from_secs(15));
    assert_eq!(reconnect_delay(5), Duration::from_secs(30));
    assert_eq!(reconnect_delay(6), Duration::from_secs(60));
    assert_eq!(reconnect_delay(7), Duration::from_secs(120));
    assert_eq!(reconnect_delay(20), Duration::from_secs(300));
}

#[test]
fn reconnect_state_startup_limit_and_post_connect_unlimited() {
    let mut state = ReconnectState::default();
    assert!(state.auto_reconnect);
    assert!(!state.ever_connected);
    assert_eq!(state.plan_reconnect(), ReconnectPlan::Skip);

    state.last_target = Some(ConnectTarget::simple("srv1", "Alice"));
    for expected in 1..=STARTUP_RECONNECT_LIMIT {
        assert_eq!(
            state.plan_reconnect(),
            ReconnectPlan::Schedule {
                attempt: expected,
                delay: reconnect_delay(expected),
                generation: 0,
            }
        );
    }
    assert_eq!(state.plan_reconnect(), ReconnectPlan::Exhausted);
    assert!(!state.auto_reconnect);
    assert_eq!(state.plan_reconnect(), ReconnectPlan::Skip);

    state.auto_reconnect = true;
    state.on_connected("srv1", "Alice");
    assert!(state.ever_connected);
    assert_eq!(state.reconnect_attempt, 0);
    assert_eq!(state.consecutive_timeouts, 0);
    assert_eq!(state.last_nickname(), Some("Alice"));

    for expected in 1..=10 {
        assert_eq!(
            state.plan_reconnect(),
            ReconnectPlan::Schedule {
                attempt: expected,
                delay: reconnect_delay(expected),
                generation: 0,
            }
        );
    }
}

#[test]
fn reconnect_state_timeout_threshold_and_identity_upgrade_lifecycle() {
    let mut state = ReconnectState::default();
    state.on_connected("srv1", "Alice");

    assert!(!state.on_connect_timeout("srv1"));
    assert!(!state.on_connect_timeout("srv1"));
    assert!(state.on_connect_failed(&tsclient_rs::Error::ConnectionTimeout));
    assert_eq!(state.consecutive_timeouts, 0);

    assert!(!state.on_connect_timeout("srv1"));
    assert!(!state.on_connect_timeout("srv1"));
    assert!(state.on_connect_timeout("srv1"));

    let (signal, gen1) = state.begin_identity_upgrade("default".into(), 13, None, true);
    assert!(state.is_identity_upgrading());
    assert_eq!(state.identity_upgrade_target(), Some(13));
    assert_eq!(state.identity_upgrade_identity_id(), Some("default"));
    assert!(!state.can_schedule_reconnect(true));
    assert_eq!(state.plan_reconnect(), ReconnectPlan::Skip);

    state.cancel_identity_upgrade();
    assert!(signal.is_aborted());
    assert_eq!(state.identity_upgrade_target(), None);
    assert_eq!(state.identity_upgrade_identity_id(), None);

    assert_eq!(
        state.finish_identity_upgrade(gen1 + 1, true),
        IdentityUpgradeFinish::StaleGeneration
    );
    assert!(!state.is_identity_upgrading());
    assert_eq!(state.identity_upgrade_target(), None);
    assert_eq!(state.consecutive_timeouts, IDENTITY_TIMEOUTS_BEFORE_UPGRADE);

    let (_signal2, gen2) = state.begin_identity_upgrade("default".into(), 18, None, true);
    assert_eq!(state.identity_upgrade_target(), Some(18));
    assert_eq!(
        state.finish_identity_upgrade(gen2, false),
        IdentityUpgradeFinish::Failed { retry: true }
    );
    assert_eq!(state.identity_upgrade_target(), None);
    assert_eq!(state.consecutive_timeouts, IDENTITY_TIMEOUTS_BEFORE_UPGRADE);

    let (_signal3, gen3) = state.begin_identity_upgrade("default".into(), 23, None, true);
    assert_eq!(state.identity_upgrade_target(), Some(23));
    state.reconnect_attempt = 3;
    assert_eq!(
        state.finish_identity_upgrade(gen3, true),
        IdentityUpgradeFinish::Succeeded
    );
    assert_eq!(state.identity_upgrade_target(), None);
    assert_eq!(state.consecutive_timeouts, 0);
    assert_eq!(state.reconnect_attempt, 0);
}

#[test]
fn reconnect_state_reset_manual_connect_and_auto_reconnect() {
    let mut state = ReconnectState::default();
    state.on_connected("srv1", "Bob");
    state.on_connect_timeout("srv1");
    state.reconnect_attempt = 2;
    let (signal, old_gen) = state.begin_identity_upgrade("default".into(), 13, None, true);

    state.reset_on_disconnect();
    assert!(signal.is_aborted());
    assert!(!state.auto_reconnect);
    assert!(!state.is_identity_upgrading());
    assert_eq!(state.identity_upgrade_target(), None);
    assert_eq!(state.identity_upgrade_identity_id(), None);
    assert_eq!(state.reconnect_attempt, 0);
    assert_eq!(state.consecutive_timeouts, 0);
    assert!(state.last_nickname().is_none());
    assert!(state.ever_connected);
    assert_ne!(state.generation, old_gen);
    assert!(!state.can_schedule_reconnect(true));

    let (manual_signal, _) = state.begin_identity_upgrade("default".into(), 18, None, false);
    state.reconnect_attempt = 4;
    state.on_connect_timeout("srv1");
    state.begin_manual_connect("srv1");
    assert!(manual_signal.is_aborted());
    assert!(state.auto_reconnect);
    assert!(!state.is_identity_upgrading());
    assert_eq!(state.identity_upgrade_target(), None);
    assert_eq!(state.reconnect_attempt, 0);
    assert_eq!(state.consecutive_timeouts, 0);

    state.on_connected("srv2", "Carol");
    state.reconnect_attempt = 3;
    let connected_gen = state.generation;
    assert!(state.retry_target_for_generation(connected_gen).is_some());

    state.set_auto_reconnect(false);
    assert!(!state.auto_reconnect);
    assert!(state.retry_target_for_generation(connected_gen).is_none());
    assert!(!state.can_schedule_reconnect(true));

    state.set_auto_reconnect(true);
    assert!(state.auto_reconnect);
    assert_eq!(state.reconnect_attempt, 0);
    assert!(state.can_schedule_reconnect(true));
    assert!(!state.can_schedule_reconnect(false));
}

#[test]
fn reconnect_state_reuses_default_should_retry_for_permanent_vs_transient_errors() {
    let permanent_errors = vec![
        tsclient_rs::Error::AlreadyConnected,
        tsclient_rs::Error::InvalidAddress(tsclient_rs::InvalidAddressError::new(
            "bad-host", "invalid",
        )),
        tsclient_rs::Error::Removed(tsclient_rs::RemovedError {
            reason_id: 5,
            reason_msg: "kicked".into(),
            invoker_name: "Admin".into(),
            ban_duration_ms: None,
        }),
        tsclient_rs::Error::Removed(tsclient_rs::RemovedError {
            reason_id: 6,
            reason_msg: "banned".into(),
            invoker_name: "Admin".into(),
            ban_duration_ms: Some(60_000),
        }),
        tsclient_rs::Error::ServerError {
            id: "1028".into(),
            server_message: "invalid server password".into(),
            extra_message: None,
            failed_permission_id: None,
            failed_permission: None,
        },
        tsclient_rs::Error::ServerError {
            id: "781".into(),
            server_message: "invalid channel password".into(),
            extra_message: None,
            failed_permission_id: None,
            failed_permission: None,
        },
        tsclient_rs::Error::ServerError {
            id: "2568".into(),
            server_message: "insufficient client permissions".into(),
            extra_message: None,
            failed_permission_id: None,
            failed_permission: None,
        },
        tsclient_rs::Error::ServerError {
            id: "3329".into(),
            server_message: "connection failed, you are banned".into(),
            extra_message: None,
            failed_permission_id: None,
            failed_permission: None,
        },
        tsclient_rs::Error::ServerError {
            id: "3331".into(),
            server_message: "flood ban".into(),
            extra_message: None,
            failed_permission_id: None,
            failed_permission: None,
        },
        tsclient_rs::Error::ServerError {
            id: "1036".into(),
            server_message: "server modal quit".into(),
            extra_message: None,
            failed_permission_id: None,
            failed_permission: None,
        },
        tsclient_rs::Error::ServerError {
            id: "519".into(),
            server_message: "could not validate client identity".into(),
            extra_message: None,
            failed_permission_id: None,
            failed_permission: None,
        },
        tsclient_rs::Error::ServerError {
            id: "1541".into(),
            server_message: "invalid parameter size".into(),
            extra_message: None,
            failed_permission_id: None,
            failed_permission: None,
        },
        tsclient_rs::Error::ServerError {
            id: "3840".into(),
            server_message: "invalid privilege key".into(),
            extra_message: None,
            failed_permission_id: None,
            failed_permission: None,
        },
    ];

    for err in &permanent_errors {
        let mut state = ReconnectState::default();
        state.on_connected("srv", "Alice");
        assert!(
            !state.on_connect_failed(err),
            "permanent error {err:?} should stop auto-reconnect"
        );
        assert!(!state.can_schedule_reconnect(true));
    }

    let transient_errors = vec![
        tsclient_rs::Error::ConnectionTimeout,
        tsclient_rs::Error::ConnectionStalled,
        // Matches upstream `default_client_should_retry` (aligned with teamspeak-js): PuzzleTooHard is retried.
        tsclient_rs::Error::PuzzleTooHard(tsclient_rs::PuzzleTooHardError::new(30, 8)),
        tsclient_rs::Error::Removed(tsclient_rs::RemovedError {
            reason_id: 7,
            reason_msg: "server stopped".into(),
            invoker_name: String::new(),
            ban_duration_ms: None,
        }),
        tsclient_rs::Error::ServerError {
            id: "521".into(),
            server_message: "too many slots hosted".into(),
            extra_message: None,
            failed_permission_id: None,
            failed_permission: None,
        },
    ];

    for err in &transient_errors {
        let mut state = ReconnectState::default();
        state.on_connected("srv", "Alice");
        assert!(
            state.on_connect_failed(err),
            "transient error {err:?} should allow auto-reconnect"
        );
        assert!(state.can_schedule_reconnect(true));
    }
}

#[test]
fn accept_voice_session_drops_packets_from_older_sessions() {
    let latest = AtomicU64::new(0);
    assert!(accept_voice_session(&latest, 0));
    assert!(accept_voice_session(&latest, 1));
    assert!(accept_voice_session(&latest, 1));
    assert!(!accept_voice_session(&latest, 0));
    assert!(accept_voice_session(&latest, 3));
    assert!(!accept_voice_session(&latest, 2));
    assert!(accept_voice_session(&latest, 3));
}

#[test]
fn manual_connect_consecutive_timeouts_trigger_upgrade_and_promote_retry_target() {
    let mut state = ReconnectState::default();

    // 3 consecutive manual connects to the same server accumulate timeouts and trigger upgrade.
    state.begin_manual_connect("srv1:9987");
    assert!(!state.on_connect_timeout("srv1:9987"));
    state.begin_manual_connect("srv1:9987");
    assert!(!state.on_connect_timeout("srv1:9987"));
    state.begin_manual_connect("srv1:9987");
    assert!(state.on_connect_timeout("srv1:9987"));

    let target = ConnectTarget::simple("srv1:9987", "Alice");
    let (_signal, upgrade_gen) =
        state.begin_identity_upgrade("default".into(), 13, Some(target), false);
    assert_eq!(
        state.finish_identity_upgrade(upgrade_gen, true),
        IdentityUpgradeFinish::Succeeded
    );
    assert_eq!(state.last_target_id(), Some("srv1:9987"));
    assert_eq!(state.last_nickname(), Some("Alice"));
    assert!(matches!(
        state.plan_reconnect(),
        ReconnectPlan::Schedule { attempt: 1, .. }
    ));

    // Switching to a different server resets timeout streak and clears previous target.
    state.begin_manual_connect("srv1:9987");
    assert!(!state.on_connect_timeout("srv1:9987"));
    assert!(!state.on_connect_timeout("srv1:9987"));
    state.begin_manual_connect("srv2:9987");
    assert_eq!(state.consecutive_timeouts, 0);
    assert_eq!(state.last_target_id(), None);
    assert!(!state.on_connect_timeout("srv2:9987"));
    assert!(!state.on_connect_timeout("srv2:9987"));
    assert!(state.on_connect_timeout("srv2:9987"));

    // Prepare failure (e.g. DNS error) breaks the consecutive timeout streak.
    state.begin_manual_connect("srv3:9987");
    assert!(!state.on_connect_timeout("srv3:9987"));
    assert!(!state.on_connect_timeout("srv3:9987"));
    state.on_connect_prepare_failed();
    assert_eq!(state.consecutive_timeouts, 0);
    assert!(!state.on_connect_timeout("srv3:9987"));

    // Cancelling a manual-connect identity upgrade must not promote retry target or auto-reconnect.
    let mut cancel_state = ReconnectState::default();
    for expected in [false, false, true] {
        cancel_state.begin_manual_connect("srv4:9987");
        assert_eq!(cancel_state.on_connect_timeout("srv4:9987"), expected);
    }
    let (signal, gen_cancel) = cancel_state.begin_identity_upgrade(
        "default".into(),
        13,
        Some(ConnectTarget::simple("srv4:9987", "Bob")),
        false,
    );
    cancel_state.cancel_identity_upgrade();
    assert!(signal.is_aborted());
    assert_eq!(
        cancel_state.finish_identity_upgrade(gen_cancel, false),
        IdentityUpgradeFinish::Cancelled
    );
    assert_eq!(cancel_state.last_target_id(), None);
    assert_eq!(cancel_state.plan_reconnect(), ReconnectPlan::Skip);
}

#[tokio::test]
async fn schedule_reconnect_restores_active_server_id_after_manual_upgrade() {
    let mut actor = audio_actor();
    for expected in [false, false, true] {
        actor.reconnect.begin_manual_connect("srv1:9987");
        assert_eq!(actor.reconnect.on_connect_timeout("srv1:9987"), expected);
    }
    let (_signal, upgrade_gen) = actor.reconnect.begin_identity_upgrade(
        "default".into(),
        13,
        Some(ConnectTarget::simple("srv1:9987", "Alice")),
        false,
    );
    assert_eq!(
        actor.reconnect.finish_identity_upgrade(upgrade_gen, true),
        IdentityUpgradeFinish::Succeeded
    );
    actor.active_server_id = None;
    actor.schedule_reconnect();
    assert_eq!(actor.active_server_id.as_deref(), Some("srv1:9987"));
    assert!(matches!(
        actor.state,
        SessionState::Reconnecting { attempt: 1, .. }
    ));
}

#[test]
fn effective_connect_profile_preserves_sequential_overrides_and_drops_token_on_reconnect() {
    let profile = ServerProfile {
        id: "ts.example.com:9987".into(),
        label: "Clan".into(),
        host: "ts.example.com".into(),
        port: 9987,
        server_password: Some("old-spw".into()),
        default_channel: Some("VIP".into()),
        default_channel_password: Some("old-cpw".into()),
        privilege_key: Some("ONE-SHOT-TOKEN".into()),
        ..ServerProfile::default()
    };

    // 1028 后紧接着 781 重试时，必须同时保留 server_password 与 default_channel_password 覆盖。
    let sequential = crate::ConnectAuthOptions {
        server_password: Some("new-spw".into()),
        default_channel_password: Some("new-cpw".into()),
        skip_default_channel: false,
        save_server_password: true,
        save_default_channel_password: true,
    };
    let eff = build_effective_connect_profile(&profile, &sequential, false);
    assert_eq!(eff.server_password.as_deref(), Some("new-spw"));
    assert_eq!(eff.default_channel.as_deref(), Some("VIP"));
    assert_eq!(eff.default_channel_password.as_deref(), Some("new-cpw"));
    assert_eq!(eff.privilege_key.as_deref(), Some("ONE-SHOT-TOKEN"));

    // 781 选择“跳过默认频道”时，仍保留上一步输入的 server_password。
    let skip_ch = crate::ConnectAuthOptions {
        server_password: Some("new-spw".into()),
        skip_default_channel: true,
        ..Default::default()
    };
    let eff_skip = build_effective_connect_profile(&profile, &skip_ch, false);
    assert_eq!(eff_skip.server_password.as_deref(), Some("new-spw"));
    assert_eq!(eff_skip.default_channel, None);
    assert_eq!(eff_skip.default_channel_password, None);

    // 自动重连绝不重发 privilege_key。
    let eff_reconn = build_effective_connect_profile(&profile, &sequential, true);
    assert_eq!(eff_reconn.privilege_key, None);
    assert_eq!(eff_reconn.server_password.as_deref(), Some("new-spw"));

    // 3840 无效权限密钥也必须中止自动重连。
    let mut rstate = ReconnectState::default();
    rstate.on_connected("srv", "Alice");
    assert!(!rstate.on_connect_failed(&tsclient_rs::Error::ServerError {
        id: "3840".into(),
        server_message: "invalid privilege key".into(),
        extra_message: None,
        failed_permission_id: None,
        failed_permission: None,
    }));
    assert!(!rstate.can_schedule_reconnect(true));
}

#[tokio::test]
async fn finalize_connected_profile_secrets_clears_privilege_key_and_saves_opted_in_passwords() {
    let _guard = crate::settings::manager::TEST_SETTINGS_LOCK.lock().await;
    let dir = std::env::temp_dir().join(format!(
        "flspeak-post-connect-secrets-{:x}",
        rand::random::<u64>()
    ));
    let path = dir.join("preferences.json");
    std::fs::create_dir_all(&dir).unwrap();
    SettingsManager::init(path.clone()).unwrap();

    let mut actor = audio_actor();
    actor.store_path = path.clone();
    let created = actor
        .register(
            "Clan".into(),
            "clan.example.com".into(),
            server::ServerProfileOptions {
                default_channel: Some("Lobby".into()),
                privilege_key: server::SecretUpdate::Set("TOKEN-ONCE".into()),
                ..Default::default()
            },
        )
        .await
        .unwrap();
    assert!(created.has_privilege_key());
    assert!(!created.has_server_password());

    // 连接成功后：自动清除一次性 privilege_key，并将用户勾选保存的密码持久化。
    let opts = crate::ConnectAuthOptions {
        server_password: Some("entered-spw".into()),
        default_channel_password: Some("entered-cpw".into()),
        skip_default_channel: false,
        save_server_password: true,
        save_default_channel_password: false,
    };
    actor.finalize_connected_profile_secrets(&created.id, &opts, false);

    let updated = actor.registry.require(&created.id).unwrap();
    assert!(!updated.has_privilege_key());
    assert_eq!(updated.server_password.as_deref(), Some("entered-spw"));
    assert_eq!(updated.default_channel_password, None);

    let persisted = SettingsManager::with(|s| s.network.servers.clone()).unwrap();
    assert!(!persisted[0].has_privilege_key());
    assert_eq!(persisted[0].server_password.as_deref(), Some("entered-spw"));
    assert_eq!(persisted[0].default_channel_password, None);

    let _ = std::fs::remove_dir_all(&dir);
}

#[tokio::test]
async fn use_privilege_key_sends_command_maps_errors_and_emits_access_changed() {
    use std::sync::Mutex;

    struct TokenMiddleware {
        seen: Arc<Mutex<Vec<String>>>,
        error_id: Arc<Mutex<Option<&'static str>>>,
    }

    impl tsclient_rs::LineMiddleware for TokenMiddleware {
        fn wrap(&self, _next: tsclient_rs::LineSender) -> tsclient_rs::LineSender {
            let seen = Arc::clone(&self.seen);
            let error_id = Arc::clone(&self.error_id);
            Arc::new(
                move |line: tsclient_rs::CommandLine, _opts: tsclient_rs::LineOptions| {
                    let seen = Arc::clone(&seen);
                    let error_id = Arc::clone(&error_id);
                    Box::pin(async move {
                        seen.lock().unwrap().push(line.text);
                        if let Some(id) = *error_id.lock().unwrap() {
                            return Err(tsclient_rs::Error::ServerError {
                                id: id.into(),
                                server_message: "mock error".into(),
                                extra_message: None,
                                failed_permission_id: None,
                                failed_permission: None,
                            });
                        }
                        Ok(Vec::new())
                    })
                },
            )
        }
    }

    let seen = Arc::new(Mutex::new(Vec::new()));
    let error_id = Arc::new(Mutex::new(None));
    let mw = TokenMiddleware {
        seen: Arc::clone(&seen),
        error_id: Arc::clone(&error_id),
    };
    let identity = tsclient_rs::generateIdentity(8);
    let client = tsclient_rs::Client::new(
        identity,
        "127.0.0.1:9987".into(),
        "Alice".into(),
        tsclient_rs::ClientOptions {
            line_middleware: vec![Box::new(mw)],
            ..Default::default()
        },
    );

    let mut actor = audio_actor();
    actor.client = Some(Arc::new(client));
    let mut events = actor.events.subscribe();

    // 空密钥立即本地拒绝，不发命令。
    assert!(matches!(
        actor.use_privilege_key("   ".into()).await,
        Err(SessionError::PrivilegeKeyInvalid)
    ));
    assert!(seen.lock().unwrap().is_empty());

    // 3840 -> PrivilegeKeyInvalid 且发送经过 trim 的 privilegekeyuse 命令。
    *error_id.lock().unwrap() = Some("3840");
    assert!(matches!(
        actor.use_privilege_key("  BAD-TOKEN  ".into()).await,
        Err(SessionError::PrivilegeKeyInvalid)
    ));
    assert!(
        seen.lock()
            .unwrap()
            .iter()
            .any(|c| c == "privilegekeyuse token=BAD-TOKEN")
    );

    // 2568 -> PrivilegeKeyPermissionDenied
    *error_id.lock().unwrap() = Some("2568");
    assert!(matches!(
        actor.use_privilege_key("DENIED-TOKEN".into()).await,
        Err(SessionError::PrivilegeKeyPermissionDenied)
    ));

    // 兑换成功后：重置权限缓存并派发 AccessChanged。
    actor.directory.set_channel_list_allowed(false);
    actor.on_privilege_key_redeemed().await;
    let mut saw_access = false;
    while let Ok(evt) = events.try_recv() {
        if matches!(evt, SessionEvent::AccessChanged) {
            saw_access = true;
        }
    }
    assert!(saw_access);
}

#[tokio::test]
async fn update_nickname_validates_sends_clientupdate_and_syncs_state() {
    let seen = Arc::new(std::sync::Mutex::new(Vec::<String>::new()));
    let error_id = Arc::new(std::sync::Mutex::new("0"));
    struct NickMiddleware {
        seen: Arc<std::sync::Mutex<Vec<String>>>,
        error_id: Arc<std::sync::Mutex<&'static str>>,
    }
    impl tsclient_rs::LineMiddleware for NickMiddleware {
        fn wrap(&self, _: tsclient_rs::LineSender) -> tsclient_rs::LineSender {
            let seen = Arc::clone(&self.seen);
            let error_id = Arc::clone(&self.error_id);
            Arc::new(
                move |line: tsclient_rs::CommandLine, _opts: tsclient_rs::LineOptions| {
                    seen.lock().unwrap().push(line.text);
                    let id = *error_id.lock().unwrap();
                    Box::pin(async move {
                        if id == "0" {
                            return Ok(Vec::new());
                        }
                        Err(tsclient_rs::Error::ServerError {
                            id: id.into(),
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

    // Disconnected actor rejects with NotConnected.
    let mut disconnected = audio_actor();
    assert!(matches!(
        disconnected.update_nickname("Alice".into()).await,
        Err(SessionError::NotConnected)
    ));

    let client = tsclient_rs::Client::new(
        tsclient_rs::generateIdentity(0),
        "127.0.0.1:9987".into(),
        "OldName".into(),
        tsclient_rs::ClientOptions {
            line_middleware: vec![Box::new(NickMiddleware {
                seen: Arc::clone(&seen),
                error_id: Arc::clone(&error_id),
            })],
            ..Default::default()
        },
    );
    let mut actor = audio_actor();
    actor.client = Some(Arc::new(client));
    actor.self_client_id = Some(1);
    actor.self_uid = Some("self-uid".into());
    actor.self_channel_id = 5;
    actor.reconnect.on_connected("srv1:9987", "OldName");
    actor.directory.update_existing_client(ClientView {
        id: 1,
        nickname: "OldName".into(),
        uid: "self-uid".into(),
        channel_id: 5,
        ..ClientView::default()
    });
    let mut events = actor.events.subscribe();

    // Empty, too-short (<3 chars, even multi-byte CJK), or too-long (>30 chars) fail locally without sending clientupdate.
    let cjk = "\u{6d4b}";
    let two_cjk = "\u{6d4b}\u{8bd5}";
    let too_long_cjk = cjk.repeat(31);
    for invalid in ["   ", "ab", two_cjk, too_long_cjk.as_str()] {
        assert!(
            matches!(
                actor.update_nickname(invalid.into()).await,
                Err(SessionError::InvalidParameterSize)
            ),
            "expected InvalidParameterSize for {invalid:?}"
        );
    }
    assert!(seen.lock().unwrap().is_empty());

    // 30 Chinese characters (90 UTF-8 bytes) is valid and accepted locally.
    let thirty_cjk = cjk.repeat(30);
    assert_eq!(thirty_cjk.len(), 90);
    actor
        .update_nickname(thirty_cjk.clone())
        .await
        .expect("30 Chinese chars should be accepted");
    assert_eq!(actor.reconnect.last_nickname(), Some(thirty_cjk.as_str()));

    // Connected success sends clientupdate, updates reconnect target, directory, and emits ClientUpdated.
    actor
        .update_nickname("  NewName  ".into())
        .await
        .expect("update_nickname should succeed");
    assert_eq!(actor.reconnect.last_nickname(), Some("NewName"));
    assert_eq!(
        actor.directory.known_client_row(1).unwrap().nickname,
        "NewName"
    );
    assert!(
        seen.lock()
            .unwrap()
            .iter()
            .any(|c| c.starts_with("clientupdate client_nickname=NewName"))
    );
    let mut saw_updated = false;
    while let Ok(evt) = events.try_recv() {
        if let SessionEvent::ClientUpdated(row) = evt
            && row.id == 1
            && row.nickname == "NewName"
        {
            saw_updated = true;
        }
    }
    assert!(saw_updated);

    // Server code 1541 maps to dedicated InvalidParameterSize without overwriting local nickname.
    *error_id.lock().unwrap() = "1541";
    assert!(matches!(
        actor.update_nickname("ServerRejectedName".into()).await,
        Err(SessionError::InvalidParameterSize)
    ));
    assert_eq!(actor.reconnect.last_nickname(), Some("NewName"));

    // Server rejection returns Protocol error and preserves previous nickname everywhere.
    *error_id.lock().unwrap() = "2568";
    assert!(matches!(
        actor.update_nickname("BlockedName".into()).await,
        Err(SessionError::Protocol(_))
    ));
    assert_eq!(actor.reconnect.last_nickname(), Some("NewName"));
    assert_eq!(
        actor.directory.known_client_row(1).unwrap().nickname,
        "NewName"
    );
}

#[tokio::test]
async fn fill_empty_server_label_persists_emits_and_preserves_custom_labels() {
    let _guard = crate::settings::manager::TEST_SETTINGS_LOCK.lock().await;
    let root = std::env::temp_dir().join(format!("flspeak-fill-label-{:x}", rand::random::<u64>()));
    let path = root.join("preferences.json");
    tokio::fs::create_dir_all(&root).await.unwrap();
    SettingsManager::init(path.clone()).unwrap();

    let mut actor = audio_actor();
    actor.store_path = path.clone();
    let empty_profile = actor
        .register(
            "".into(),
            "empty.example.com".into(),
            server::ServerProfileOptions::default(),
        )
        .await
        .unwrap();
    let custom_profile = actor
        .register(
            "Custom Remark".into(),
            "custom.example.com".into(),
            server::ServerProfileOptions::default(),
        )
        .await
        .unwrap();
    let mut events = actor.events.subscribe();

    assert!(!actor.fill_empty_server_label(&empty_profile.id, "   "));
    assert!(events.try_recv().is_err());

    assert!(actor.fill_empty_server_label(&empty_profile.id, "  Virtual Hall  "));
    assert_eq!(
        actor.registry.require(&empty_profile.id).unwrap().label,
        "Virtual Hall"
    );
    let emitted = match events.try_recv().expect("Servers event should be emitted") {
        SessionEvent::Servers(profiles) => profiles,
        other => panic!("expected SessionEvent::Servers, got {other:?}"),
    };
    assert_eq!(
        emitted
            .iter()
            .find(|p| p.id == empty_profile.id)
            .unwrap()
            .label,
        "Virtual Hall"
    );

    let persisted = SettingsManager::with(|s| s.network.servers.clone()).unwrap();
    assert_eq!(
        persisted
            .iter()
            .find(|p| p.id == empty_profile.id)
            .unwrap()
            .label,
        "Virtual Hall"
    );
    let raw_on_disk = tokio::fs::read_to_string(&path).await.unwrap();
    assert!(raw_on_disk.contains("Virtual Hall"));

    // Already filled or custom labels must never be overwritten.
    assert!(!actor.fill_empty_server_label(&empty_profile.id, "Second Name"));
    assert!(!actor.fill_empty_server_label(&custom_profile.id, "Override"));
    assert_eq!(
        actor.registry.require(&empty_profile.id).unwrap().label,
        "Virtual Hall"
    );
    assert_eq!(
        actor.registry.require(&custom_profile.id).unwrap().label,
        "Custom Remark"
    );
    assert!(events.try_recv().is_err());

    tokio::fs::remove_dir_all(&root).await.unwrap();
}

#[tokio::test]
async fn fill_empty_server_label_preserves_memory_when_persistence_fails() {
    let _guard = crate::settings::manager::TEST_SETTINGS_LOCK.lock().await;
    let root = std::env::temp_dir().join(format!(
        "flspeak-fill-label-fail-{:x}",
        rand::random::<u64>()
    ));
    let path = root.join("preferences.json");
    tokio::fs::create_dir_all(&root).await.unwrap();
    SettingsManager::init(path.clone()).unwrap();
    tokio::fs::remove_file(&path).await.unwrap();
    tokio::fs::create_dir_all(&path).await.unwrap();

    let mut actor = audio_actor();
    actor.store_path = path;
    let empty_profile = actor.registry.register("", "readonly.example.com").unwrap();
    let mut events = actor.events.subscribe();

    assert!(!actor.fill_empty_server_label(&empty_profile.id, "Virtual Hall"));
    assert!(
        actor
            .registry
            .require(&empty_profile.id)
            .unwrap()
            .label
            .is_empty()
    );
    assert!(events.try_recv().is_err());

    tokio::fs::remove_dir_all(&root).await.unwrap();
}

#[test]
fn format_removed_for_log_and_protocol_error_never_leak_reason_msg() {
    let secret = "sensitive-ban-reason-text";
    let removed = tsclient_rs::RemovedError::new(6, secret.into(), "Mod".into(), Some(60_000));
    let formatted = format_protocol_error_for_log(&tsclient_rs::Error::Removed(removed));
    assert!(formatted.contains("reason_id=6"));
    assert!(formatted.contains(&format!("reason_len={}", secret.len())));
    assert!(formatted.contains("ban_duration_ms=60000"));
    assert!(!formatted.contains(secret));

    let kick_formatted = format_removed_for_log(5, secret, None);
    assert!(kick_formatted.contains("reason_id=5"));
    assert!(kick_formatted.contains(&format!("reason_len={}", secret.len())));
    assert!(!kick_formatted.contains("ban_duration_ms"));
    assert!(!kick_formatted.contains(secret));
}

#[tokio::test]
async fn reconnect_missing_profile_invalid_address_and_identity_read_failure_exit_reconnecting() {
    // 1. Missing profile during reconnect emits Denied and exits Reconnecting without rescheduling.
    let mut missing = audio_actor();
    missing.reconnect.on_connected("ghost:9987", "Alice");
    missing.active_server_id = Some("ghost:9987".into());
    missing.state = SessionState::Reconnecting {
        attempt: 1,
        delay_ms: 1000,
    };
    let mut events = missing.events.subscribe();
    let abort_gen = missing.connect_abort.current_generation();
    assert!(
        missing
            .connect(
                "ghost:9987",
                "Alice",
                crate::ConnectAuthOptions::default(),
                true,
                Some("default".into()),
                abort_gen,
            )
            .await
            .is_err()
    );
    assert!(matches!(missing.state, SessionState::Disconnected));
    assert!(missing.active_server_id.is_none());
    assert_eq!(missing.reconnect.plan_reconnect(), ReconnectPlan::Skip);
    let mut saw_denied = false;
    while let Ok(evt) = events.try_recv() {
        if matches!(evt, SessionEvent::Denied { ref message } if message == crate::notices::SESSION_CONNECT_DENIED)
        {
            saw_denied = true;
        }
    }
    assert!(saw_denied);

    // 2. Corrupted identity during reconnect emits Failed(SESSION_IDENTITY_READ_FAILED) and exits Reconnecting.
    let root =
        std::env::temp_dir().join(format!("flspeak-reconn-bad-id-{:x}", rand::random::<u64>()));
    tokio::fs::create_dir_all(&root).await.unwrap();
    let store_path = root.join("preferences.json");
    tokio::fs::write(
        crate::store::identity_path(&store_path),
        b"corrupt-identity",
    )
    .await
    .unwrap();
    let mut bad_id = audio_actor();
    bad_id.store_path = store_path.clone();
    bad_id.identities = crate::identity::IdentityStore::open(&store_path, "Alice");
    assert!(bad_id.identities.is_locked());
    let prof = bad_id
        .registry
        .register("Home", "ts.example.com:9987")
        .unwrap();
    bad_id.reconnect.on_connected(&prof.id, "Alice");
    bad_id.active_server_id = Some(prof.id.clone());
    bad_id.state = SessionState::Reconnecting {
        attempt: 2,
        delay_ms: 2000,
    };
    let mut events = bad_id.events.subscribe();
    let abort_gen = bad_id.connect_abort.current_generation();
    assert!(
        bad_id
            .connect(
                &prof.id,
                "Alice",
                crate::ConnectAuthOptions::default(),
                true,
                Some("default".into()),
                abort_gen,
            )
            .await
            .is_err()
    );
    assert!(matches!(bad_id.state, SessionState::Disconnected));
    assert!(bad_id.active_server_id.is_none());
    assert_eq!(bad_id.reconnect.plan_reconnect(), ReconnectPlan::Skip);
    let mut saw_id_failed = false;
    while let Ok(evt) = events.try_recv() {
        if matches!(evt, SessionEvent::Failed { ref message } if message == crate::notices::SESSION_IDENTITY_READ_FAILED)
        {
            saw_id_failed = true;
        }
    }
    assert!(saw_id_failed);
    let _ = tokio::fs::remove_dir_all(&root).await;
}

#[tokio::test]
async fn code_519_starts_upgrade_and_silent_cancel_or_denies_at_max_level() {
    let root = std::env::temp_dir().join(format!("flspeak-519-test-{:x}", rand::random::<u64>()));
    tokio::fs::create_dir_all(&root).await.unwrap();
    let store_path = root.join("preferences.json");

    // 1. Identity below cap receiving 519 triggers automatic upgrade and returns IdentityUpgradeStarted.
    let identities = crate::identity::IdentityStore::open(&store_path, "Alice");
    let id_low = identities.get_identity("default").unwrap();
    let initial_level = id_low.security_level();
    let expected_target = (initial_level + IDENTITY_STEP).min(IDENTITY_MAX_LEVEL);

    let mut actor = audio_actor();
    actor.store_path = store_path.clone();
    actor.identities = identities;
    let prof = actor
        .registry
        .register("HighSec", "highsec.example.com:9987")
        .unwrap();
    actor.reconnect.begin_manual_connect(&prof.id);
    actor.active_server_id = Some(prof.id.clone());
    actor.state = SessionState::Connecting;
    let mut events = actor.events.subscribe();

    let default_auth = crate::ConnectAuthOptions::default();
    let err = actor
        .handle_connect_failure(
            ConnectAttemptContext {
                id: &prof.id,
                identity_id: "default",
                nickname: "Alice",
                options: &default_auth,
                effective_profile: &prof,
                reconnecting: false,
                remote_host: Some("203.0.113.5".into()),
            },
            tsclient_rs::Error::ServerError {
                id: "519".into(),
                server_message: "could not validate client identity".into(),
                extra_message: None,
                failed_permission_id: None,
                failed_permission: None,
            },
        )
        .await;
    assert!(matches!(err, SessionError::IdentityUpgradeStarted));
    assert!(actor.reconnect.is_identity_upgrading());
    assert_eq!(
        actor.reconnect.identity_upgrade_target(),
        Some(expected_target)
    );
    assert_eq!(
        actor.reconnect.identity_upgrade_identity_id(),
        Some("default")
    );

    let mut saw_disconnected = false;
    let mut saw_upgrade = false;
    let mut saw_remote_host = false;
    while let Ok(evt) = events.try_recv() {
        match evt {
            SessionEvent::State {
                state: SessionState::Disconnected,
                ..
            } => {
                assert!(
                    !saw_upgrade,
                    "Disconnected must be emitted before IdentityUpgrade so UI keeps banner target"
                );
                saw_disconnected = true;
            }
            SessionEvent::IdentityUpgrade {
                identity_id,
                from,
                to,
            } if identity_id == "default" && from == initial_level && to == expected_target => {
                saw_upgrade = true;
            }
            SessionEvent::Log { message, .. } if message.contains("203.0.113.5") => {
                saw_remote_host = true;
            }
            SessionEvent::Failed { .. } | SessionEvent::Denied { .. } => {
                panic!("code 519 transitioning to upgrade must not emit error notice: {evt:?}");
            }
            _ => {}
        }
    }
    assert!(saw_disconnected && saw_upgrade && saw_remote_host);

    // Cancelling the in-flight upgrade ends silently without emitting Failed.
    let (tx, rx) = oneshot::channel();
    actor
        .handle(SessionCommand::CancelIdentityUpgrade { reply: tx })
        .await;
    rx.await.unwrap().unwrap();
    let upgrade_gen = actor.reconnect.generation;
    actor
        .handle(SessionCommand::IdentityUpgradeFinished {
            generation: upgrade_gen,
            identity_id: "default".into(),
            upgraded: None,
            error: Some("aborted".into()),
        })
        .await;
    while let Ok(evt) = events.try_recv() {
        assert!(
            !matches!(evt, SessionEvent::Failed { .. }),
            "cancelling identity upgrade must not emit Failed: {evt:?}"
        );
    }
    assert_eq!(actor.reconnect.identity_upgrade_target(), None);

    // 2. Identity already at max level receiving 519 stops retrying, emits Denied, and returns ConnectRejected.
    let mut actor_max = audio_actor();
    actor_max.store_path = store_path.clone();
    actor_max.identities = crate::identity::IdentityStore::open(&store_path, "Alice");
    actor_max.reconnect.identity_max_level_override = Some(initial_level);
    actor_max.reconnect.on_connected(&prof.id, "Alice");
    actor_max.state = SessionState::Reconnecting {
        attempt: 1,
        delay_ms: 1000,
    };
    let mut max_events = actor_max.events.subscribe();
    let err_max = actor_max
        .handle_connect_failure(
            ConnectAttemptContext {
                id: &prof.id,
                identity_id: "default",
                nickname: "Alice",
                options: &default_auth,
                effective_profile: &prof,
                reconnecting: true,
                remote_host: Some("203.0.113.5".into()),
            },
            tsclient_rs::Error::ServerError {
                id: "519".into(),
                server_message: "could not validate client identity".into(),
                extra_message: None,
                failed_permission_id: None,
                failed_permission: None,
            },
        )
        .await;
    assert!(matches!(err_max, SessionError::ConnectRejected));
    assert!(matches!(actor_max.state, SessionState::Disconnected));
    assert!(!actor_max.reconnect.is_identity_upgrading());
    assert_eq!(actor_max.reconnect.plan_reconnect(), ReconnectPlan::Skip);
    let mut saw_denied = false;
    while let Ok(evt) = max_events.try_recv() {
        if matches!(evt, SessionEvent::Denied { ref message } if message == crate::notices::SESSION_CONNECT_DENIED)
        {
            saw_denied = true;
        }
    }
    assert!(saw_denied);

    let _ = tokio::fs::remove_dir_all(&root).await;
}

#[tokio::test]
async fn reconnect_code_519_invalidates_pending_retries_and_stops_loop_on_upgrade_failure() {
    let root = std::env::temp_dir().join(format!(
        "flspeak-reconn-519-test-{:x}",
        rand::random::<u64>()
    ));
    tokio::fs::create_dir_all(&root).await.unwrap();
    let store_path = root.join("preferences.json");

    let initial_store = crate::identity::IdentityStore::open(&store_path, "Alice");
    let id_low = initial_store.get_identity("default").unwrap();
    let initial_level = id_low.security_level();
    let expected_target = (initial_level + IDENTITY_STEP).min(IDENTITY_MAX_LEVEL);

    // 1. Reconnect-phase 519 invalidates earlier RetryConnect generation, blocks concurrent retries,
    //    and exits Reconnecting cleanly if the upgrade itself fails.
    let mut actor = audio_actor();
    actor.store_path = store_path.clone();
    actor.identities = initial_store;
    let prof = actor
        .registry
        .register("HighSec", "highsec.example.com:9987")
        .unwrap();
    actor.reconnect.on_connected(&prof.id, "Alice");
    actor.active_server_id = Some(prof.id.clone());
    actor.state = SessionState::Reconnecting {
        attempt: 2,
        delay_ms: 2000,
    };
    let old_gen = match actor.reconnect.plan_reconnect() {
        ReconnectPlan::Schedule { generation, .. } => generation,
        other => panic!("expected scheduled reconnect before 519, got {other:?}"),
    };
    assert!(
        actor
            .reconnect
            .retry_target_for_generation(old_gen)
            .is_some()
    );

    let mut events = actor.events.subscribe();
    let default_auth = crate::ConnectAuthOptions::default();
    let err = actor
        .handle_connect_failure(
            ConnectAttemptContext {
                id: &prof.id,
                identity_id: "default",
                nickname: "Alice",
                options: &default_auth,
                effective_profile: &prof,
                reconnecting: true,
                remote_host: Some("203.0.113.9".into()),
            },
            tsclient_rs::Error::ServerError {
                id: "519".into(),
                server_message: "could not validate client identity".into(),
                extra_message: None,
                failed_permission_id: None,
                failed_permission: None,
            },
        )
        .await;
    assert!(matches!(err, SessionError::IdentityUpgradeStarted));
    assert!(actor.reconnect.is_identity_upgrading());
    let upgrade_gen = actor.reconnect.generation;
    assert_ne!(upgrade_gen, old_gen);
    assert!(
        actor
            .reconnect
            .retry_target_for_generation(old_gen)
            .is_none()
    );
    assert!(
        actor
            .reconnect
            .retry_target_for_generation(upgrade_gen)
            .is_none()
    );
    assert!(!actor.reconnect.can_schedule_reconnect(true));
    assert_eq!(actor.reconnect.plan_reconnect(), ReconnectPlan::Skip);

    // Queued RetryConnect from either the previous or current generation is a no-op during upgrade.
    let abort_gen = actor.connect_abort.current_generation();
    actor
        .handle(SessionCommand::RetryConnect {
            generation: old_gen,
            abort_generation: abort_gen,
        })
        .await;
    actor
        .handle(SessionCommand::RetryConnect {
            generation: upgrade_gen,
            abort_generation: abort_gen,
        })
        .await;
    assert!(actor.reconnect.is_identity_upgrading());

    // Stop the background PoW thread before driving synthetic completion deterministically.
    if let Some(sig) = actor.reconnect.identity_upgrade.as_ref() {
        sig.abort();
    }

    // Upgrade failure after code 519 stops retrying and exits Reconnecting to avoid an infinite loop.
    actor
        .handle(SessionCommand::IdentityUpgradeFinished {
            generation: upgrade_gen,
            identity_id: "default".into(),
            upgraded: None,
            error: Some("disk full".into()),
        })
        .await;
    assert!(!actor.reconnect.is_identity_upgrading());
    assert!(matches!(actor.state, SessionState::Disconnected));
    assert!(actor.active_server_id.is_none());
    assert_eq!(actor.reconnect.plan_reconnect(), ReconnectPlan::Skip);
    let mut saw_upgrade_failed = false;
    while let Ok(evt) = events.try_recv() {
        if matches!(evt, SessionEvent::Failed { ref message } if message == crate::notices::SESSION_IDENTITY_UPGRADE_FAILED)
        {
            saw_upgrade_failed = true;
        }
    }
    assert!(saw_upgrade_failed);

    // 2. When reconnect-phase 519 upgrade succeeds, it persists the upgraded key via Actor and schedules one clean reconnect at attempt 1.
    let mut actor_ok = audio_actor();
    actor_ok.store_path = store_path.clone();
    actor_ok.identities = crate::identity::IdentityStore::open(&store_path, "Alice");
    let mut upgraded_id = actor_ok.identities.get_identity("default").unwrap();
    upgraded_id
        .upgrade_to_level(expected_target, None)
        .await
        .unwrap();
    let upgraded_level = upgraded_id.security_level();

    let prof_ok = actor_ok
        .registry
        .register("HighSec", "highsec.example.com:9987")
        .unwrap();
    actor_ok.reconnect.on_connected(&prof_ok.id, "Alice");
    actor_ok.active_server_id = Some(prof_ok.id.clone());
    actor_ok.state = SessionState::Reconnecting {
        attempt: 3,
        delay_ms: 4000,
    };
    let err_ok = actor_ok
        .handle_connect_failure(
            ConnectAttemptContext {
                id: &prof_ok.id,
                identity_id: "default",
                nickname: "Alice",
                options: &default_auth,
                effective_profile: &prof_ok,
                reconnecting: true,
                remote_host: Some("203.0.113.10".into()),
            },
            tsclient_rs::Error::ServerError {
                id: "519".into(),
                server_message: "could not validate client identity".into(),
                extra_message: None,
                failed_permission_id: None,
                failed_permission: None,
            },
        )
        .await;
    assert!(matches!(err_ok, SessionError::IdentityUpgradeStarted));
    if let Some(sig) = actor_ok.reconnect.identity_upgrade.as_ref() {
        sig.abort();
    }
    let ok_gen = actor_ok.reconnect.generation;
    let mut ok_events = actor_ok.events.subscribe();
    actor_ok
        .handle(SessionCommand::IdentityUpgradeFinished {
            generation: ok_gen,
            identity_id: "default".into(),
            upgraded: Some(upgraded_id.clone()),
            error: None,
        })
        .await;
    assert!(!actor_ok.reconnect.is_identity_upgrading());
    assert!(matches!(
        actor_ok.state,
        SessionState::Reconnecting { attempt: 1, .. }
    ));
    assert!(
        actor_ok
            .reconnect
            .retry_target_for_generation(ok_gen)
            .is_some()
    );
    let mut saw_upgraded = false;
    let mut saw_identities = false;
    while let Ok(evt) = ok_events.try_recv() {
        match evt {
            SessionEvent::IdentityUpgraded { identity_id, level }
                if identity_id == "default" && level == upgraded_level =>
            {
                saw_upgraded = true;
            }
            SessionEvent::Identities(list)
                if list.identities[0].security_level == upgraded_level =>
            {
                saw_identities = true;
            }
            _ => {}
        }
    }
    assert!(saw_upgraded && saw_identities);
    // Verify upgraded offset persisted to disk.
    let reloaded = crate::identity::IdentityStore::open(&store_path, "Alice");
    assert_eq!(
        reloaded.get_identity("default").unwrap().offset(),
        upgraded_id.offset()
    );

    let _ = tokio::fs::remove_dir_all(&root).await;
}

#[tokio::test]
async fn cold_connect_removed_banned_modal_quit_cancel_and_timeout_contracts() {
    let mut actor = audio_actor();
    let prof = actor
        .registry
        .register("Srv", "srv.example.com:9987")
        .unwrap();

    // 1. Cold connect Removed(6) emits Kicked with full UI reason, returns ConnectRejected, and redacts log.
    actor.reconnect.begin_manual_connect(&prof.id);
    let mut events = actor.events.subscribe();
    let secret_reason = "PRIVATE_BAN_REASON_XYZ";
    let default_auth = crate::ConnectAuthOptions::default();
    let err = actor
        .handle_connect_failure(
            ConnectAttemptContext {
                id: &prof.id,
                identity_id: "default",
                nickname: "Alice",
                options: &default_auth,
                effective_profile: &prof,
                reconnecting: false,
                remote_host: Some("198.51.100.20".into()),
            },
            tsclient_rs::Error::Removed(tsclient_rs::RemovedError::new(
                6,
                secret_reason.into(),
                "Admin".into(),
                Some(120_000),
            )),
        )
        .await;
    assert!(matches!(err, SessionError::ConnectRejected));
    let mut saw_kicked = false;
    let mut saw_sanitized_log = false;
    while let Ok(evt) = events.try_recv() {
        match evt {
            SessionEvent::Kicked {
                kind: crate::KickKind::Ban,
                invoker_name,
                reason,
                ban_duration_ms: Some(120_000),
            } => {
                assert_eq!(invoker_name, "Admin");
                assert_eq!(reason, secret_reason);
                saw_kicked = true;
            }
            SessionEvent::Log { message, .. } => {
                assert!(!message.contains(secret_reason));
                assert!(message.contains("198.51.100.20"));
                assert!(message.contains("reason_id=6"));
                assert!(message.contains("ban_duration_ms=120000"));
                saw_sanitized_log = true;
            }
            _ => {}
        }
    }
    assert!(saw_kicked && saw_sanitized_log);

    // 2. Cold connect 3329 (ConnectFailedBanned) emits Kicked(Ban) and returns ConnectRejected.
    actor.reconnect.begin_manual_connect(&prof.id);
    let err_ban = actor
        .handle_connect_failure(
            ConnectAttemptContext {
                id: &prof.id,
                identity_id: "default",
                nickname: "Alice",
                options: &default_auth,
                effective_profile: &prof,
                reconnecting: false,
                remote_host: Some("198.51.100.21".into()),
            },
            tsclient_rs::Error::ServerError {
                id: "3329".into(),
                server_message: "banned".into(),
                extra_message: None,
                failed_permission_id: None,
                failed_permission: None,
            },
        )
        .await;
    assert!(matches!(err_ban, SessionError::ConnectRejected));
    let mut saw_3329_ban = false;
    while let Ok(evt) = events.try_recv() {
        if matches!(
            evt,
            SessionEvent::Kicked {
                kind: crate::KickKind::Ban,
                ..
            }
        ) {
            saw_3329_ban = true;
        }
    }
    assert!(saw_3329_ban);

    // 3. Code 1036 (ServerModalQuit) stops reconnect, emits Denied, returns ConnectRejected.
    actor.reconnect.on_connected(&prof.id, "Alice");
    let err_modal = actor
        .handle_connect_failure(
            ConnectAttemptContext {
                id: &prof.id,
                identity_id: "default",
                nickname: "Alice",
                options: &default_auth,
                effective_profile: &prof,
                reconnecting: true,
                remote_host: Some("198.51.100.22".into()),
            },
            tsclient_rs::Error::ServerError {
                id: "1036".into(),
                server_message: "modal quit".into(),
                extra_message: None,
                failed_permission_id: None,
                failed_permission: None,
            },
        )
        .await;
    assert!(matches!(err_modal, SessionError::ConnectRejected));
    assert_eq!(actor.reconnect.plan_reconnect(), ReconnectPlan::Skip);
    let mut saw_modal_denied = false;
    while let Ok(evt) = events.try_recv() {
        if matches!(evt, SessionEvent::Denied { ref message } if message == crate::notices::SESSION_CONNECT_DENIED)
        {
            saw_modal_denied = true;
        }
    }
    assert!(saw_modal_denied);

    // 4. Aborted cold connect returns ConnectCancelled.
    let abort_err = actor.finish_aborted_connect(&prof.id, false, None).await;
    assert!(matches!(abort_err, SessionError::ConnectCancelled));

    // 5. Connect timeout logs captured remote_host and returns Timeout on attempts 1..2.
    actor.reconnect.begin_manual_connect(&prof.id);
    let timeout_err = actor
        .handle_connect_timeout(ConnectAttemptContext {
            id: &prof.id,
            identity_id: "default",
            nickname: "Alice",
            options: &default_auth,
            effective_profile: &prof,
            reconnecting: false,
            remote_host: Some("198.51.100.23".into()),
        })
        .await;
    assert!(matches!(timeout_err, SessionError::Timeout));
    let mut saw_timeout_host = false;
    while let Ok(evt) = events.try_recv() {
        if matches!(evt, SessionEvent::Log { ref message, .. } if message.contains("198.51.100.23"))
        {
            saw_timeout_host = true;
        }
    }
    assert!(saw_timeout_host);
}

#[tokio::test]
async fn code_1541_and_3329_flood_vs_manual_ban_contracts() {
    assert_eq!(
        parse_retry_duration_ms("flood prevention, you may retry in 300 seconds"),
        Some(300_000)
    );
    assert_eq!(parse_retry_duration_ms("retry in 5272ms"), Some(5_272));
    assert_eq!(parse_retry_duration_ms("retry in 5 minutes"), Some(300_000));
    assert_eq!(parse_retry_duration_ms("retry in 2 hours"), Some(7_200_000));
    assert_eq!(parse_retry_duration_ms("retry in 1 day"), Some(86_400_000));
    assert_eq!(parse_retry_duration_ms("banned for 30s"), Some(30_000));
    assert_eq!(parse_retry_duration_ms("manual ban by user 42"), None);

    let mut actor = audio_actor();
    let prof = actor
        .registry
        .register("Srv", "srv.example.com:9987")
        .unwrap();
    let default_auth = crate::ConnectAuthOptions::default();

    // 1. Local connect rejects invalid nickname length before hitting network; reconnect exits cleanly.
    actor.reconnect.on_connected(&prof.id, "ab");
    actor.active_server_id = Some(prof.id.clone());
    actor.state = SessionState::Reconnecting {
        attempt: 1,
        delay_ms: 1000,
    };
    let mut events = actor.events.subscribe();
    let abort_gen = actor.connect_abort.current_generation();
    let two_cjk = "\u{6d4b}\u{8bd5}";
    assert!(matches!(
        actor
            .connect(
                &prof.id,
                two_cjk,
                default_auth.clone(),
                true,
                Some("default".into()),
                abort_gen
            )
            .await,
        Err(SessionError::InvalidParameterSize)
    ));
    assert!(matches!(actor.state, SessionState::Disconnected));
    assert_eq!(actor.reconnect.plan_reconnect(), ReconnectPlan::Skip);
    let mut saw_local_size_denied = false;
    while let Ok(evt) = events.try_recv() {
        if matches!(evt, SessionEvent::Denied { ref message } if message == crate::notices::SESSION_INVALID_PARAMETER_SIZE)
        {
            saw_local_size_denied = true;
        }
    }
    assert!(saw_local_size_denied);

    // 2. Server-returned code 1541 during connect stops retries, returns ConnectRejected, and emits Denied(1541 notice).
    actor.reconnect.on_connected(&prof.id, "Alice");
    actor.state = SessionState::Reconnecting {
        attempt: 2,
        delay_ms: 2000,
    };
    let err_1541 = actor
        .handle_connect_failure(
            ConnectAttemptContext {
                id: &prof.id,
                identity_id: "default",
                nickname: "Alice",
                options: &default_auth,
                effective_profile: &prof,
                reconnecting: true,
                remote_host: Some("203.0.113.30".into()),
            },
            tsclient_rs::Error::ServerError {
                id: "1541".into(),
                server_message: "invalid parameter size".into(),
                extra_message: None,
                failed_permission_id: None,
                failed_permission: None,
            },
        )
        .await;
    assert!(matches!(err_1541, SessionError::ConnectRejected));
    assert!(matches!(actor.state, SessionState::Disconnected));
    assert_eq!(actor.reconnect.plan_reconnect(), ReconnectPlan::Skip);
    let mut saw_1541_denied = false;
    while let Ok(evt) = events.try_recv() {
        if matches!(evt, SessionEvent::Denied { ref message } if message == crate::notices::SESSION_INVALID_PARAMETER_SIZE)
        {
            saw_1541_denied = true;
        }
    }
    assert!(saw_1541_denied);

    // 3. Code 3329 containing "flood" classifies as FloodBan with duration, while redacting extra_message from logs.
    let secret_flood_extra = "Flood prevention secret-tag, you may retry in 300 seconds";
    actor.reconnect.begin_manual_connect(&prof.id);
    let err_flood = actor
        .handle_connect_failure(
            ConnectAttemptContext {
                id: &prof.id,
                identity_id: "default",
                nickname: "Alice",
                options: &default_auth,
                effective_profile: &prof,
                reconnecting: false,
                remote_host: Some("203.0.113.31".into()),
            },
            tsclient_rs::Error::ServerError {
                id: "3329".into(),
                server_message: "connection failed, you are banned".into(),
                extra_message: Some(secret_flood_extra.into()),
                failed_permission_id: None,
                failed_permission: None,
            },
        )
        .await;
    assert!(matches!(err_flood, SessionError::ConnectRejected));
    let mut saw_flood_kick = false;
    let mut saw_redacted_flood_log = false;
    while let Ok(evt) = events.try_recv() {
        match evt {
            SessionEvent::Kicked {
                kind: crate::KickKind::FloodBan,
                ban_duration_ms: Some(300_000),
                ..
            } => saw_flood_kick = true,
            SessionEvent::Log { message, .. } if message.contains("203.0.113.31") => {
                assert!(!message.contains("secret-tag"));
                assert!(message.contains("flood=true"));
                assert!(message.contains("ban_duration_ms=300000"));
                saw_redacted_flood_log = true;
            }
            _ => {}
        }
    }
    assert!(saw_flood_kick && saw_redacted_flood_log);

    // 4. Code 3329 without "flood" stays KickKind::Ban and still redacts manual ban extra_message from logs.
    let secret_manual_extra = "PRIVATE_MANUAL_BAN_REASON";
    actor.reconnect.begin_manual_connect(&prof.id);
    let err_manual = actor
        .handle_connect_failure(
            ConnectAttemptContext {
                id: &prof.id,
                identity_id: "default",
                nickname: "Alice",
                options: &default_auth,
                effective_profile: &prof,
                reconnecting: false,
                remote_host: Some("203.0.113.32".into()),
            },
            tsclient_rs::Error::ServerError {
                id: "3329".into(),
                server_message: "connection failed, you are banned".into(),
                extra_message: Some(secret_manual_extra.into()),
                failed_permission_id: None,
                failed_permission: None,
            },
        )
        .await;
    assert!(matches!(err_manual, SessionError::ConnectRejected));
    let mut saw_manual_ban = false;
    let mut saw_redacted_manual_log = false;
    while let Ok(evt) = events.try_recv() {
        match evt {
            SessionEvent::Kicked {
                kind: crate::KickKind::Ban,
                ban_duration_ms: None,
                ..
            } => saw_manual_ban = true,
            SessionEvent::Log { message, .. } if message.contains("203.0.113.32") => {
                assert!(!message.contains(secret_manual_extra));
                assert!(message.contains("flood=false"));
                saw_redacted_manual_log = true;
            }
            _ => {}
        }
    }
    assert!(saw_manual_ban && saw_redacted_manual_log);

    // 5. Code 3331 (BanFlooding) maps directly to FloodBan.
    actor.reconnect.begin_manual_connect(&prof.id);
    let err_3331 = actor
        .handle_connect_failure(
            ConnectAttemptContext {
                id: &prof.id,
                identity_id: "default",
                nickname: "Alice",
                options: &default_auth,
                effective_profile: &prof,
                reconnecting: false,
                remote_host: Some("203.0.113.33".into()),
            },
            tsclient_rs::Error::ServerError {
                id: "3331".into(),
                server_message: "ban flooding".into(),
                extra_message: Some("retry in 120 seconds".into()),
                failed_permission_id: None,
                failed_permission: None,
            },
        )
        .await;
    assert!(matches!(err_3331, SessionError::ConnectRejected));
    let mut saw_3331_flood = false;
    while let Ok(evt) = events.try_recv() {
        if matches!(
            evt,
            SessionEvent::Kicked {
                kind: crate::KickKind::FloodBan,
                ban_duration_ms: Some(120_000),
                ..
            }
        ) {
            saw_3331_flood = true;
        }
    }
    assert!(saw_3331_flood);
}

#[tokio::test]
async fn actor_identity_delete_gates_unbinds_servers_even_when_secrets_locked_and_clears_avatar() {
    let _guard = crate::settings::manager::TEST_SETTINGS_LOCK.lock().await;
    let dir = std::env::temp_dir().join(format!(
        "flspeak-actor-identity-gates-{:x}",
        rand::random::<u64>()
    ));
    tokio::fs::create_dir_all(&dir).await.unwrap();
    let store_path = dir.join("preferences.json");

    // Pre-populate corrupt secrets.json so SecretStore opens in Locked mode across all platforms.
    std::fs::write(dir.join("secrets.json"), b"{corrupt-secrets-json").unwrap();
    SettingsManager::init_with_driver(
        store_path.clone(),
        crate::settings::secrets::SecretDriver::LocalFile0600,
    )
    .unwrap();
    assert!(SettingsManager::is_secrets_locked());

    let mut actor = audio_actor();
    actor.store_path = store_path.clone();
    actor.state = SessionState::Disconnected;
    actor.active_connection_identity_id = None;
    actor.identities = crate::identity::IdentityStore::open(&store_path, "MainNick");

    // Gate 2: cannot delete the last remaining identity.
    assert!(matches!(
        actor.delete_identity("default".into()),
        Err(SessionError::IdentityIsLast)
    ));

    // Create a second identity and bind a server profile to it (secret_mutated = false).
    let work = actor.create_identity("WorkNick".into(), false).unwrap();
    let bound_server = actor
        .register(
            "WorkServer".into(),
            "work.example.com".into(),
            server::ServerProfileOptions {
                identity_id: Some(work.id.clone()),
                ..server::ServerProfileOptions::default()
            },
        )
        .await
        .unwrap();
    assert_eq!(bound_server.identity_id.as_deref(), Some(work.id.as_str()));
    let bound_json = serde_json::to_string(&bound_server).unwrap();
    assert!(bound_json.contains("\"identity_id\""));
    let unbound_json = serde_json::to_string(&ServerProfile::default()).unwrap();
    assert!(!unbound_json.contains("identity_id"));

    // Save distinct self-avatar snapshots for default and work identities.
    const PNG_A: [u8; 16] = [
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44,
        0x52,
    ];
    const PNG_B: [u8; 16] = [
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44,
        0x53,
    ];
    crate::media::save_self_avatar_snapshot(&store_path, "default", &PNG_A).unwrap();
    crate::media::save_self_avatar_snapshot(&store_path, &work.id, &PNG_B).unwrap();

    // Gate 3: in-use by active/connecting/reconnecting session blocks deletion.
    actor.active_connection_identity_id = Some(work.id.clone());
    assert!(matches!(
        actor.delete_identity(work.id.clone()),
        Err(SessionError::IdentityInUse)
    ));
    actor.active_connection_identity_id = None;

    // Gate 3 (precedes in-use): upgrading identity with real upgrade_retry_target returns IdentityUpgrading.
    let (_sig, upg_gen) = actor.reconnect.begin_identity_upgrade(
        work.id.clone(),
        13,
        Some(ConnectTarget::simple_with_identity(
            &bound_server.id,
            &work.id,
            "WorkNick",
        )),
        false,
    );
    assert!(matches!(
        actor.delete_identity(work.id.clone()),
        Err(SessionError::IdentityUpgrading)
    ));
    actor.reconnect.finish_identity_upgrade(upg_gen, false);

    // Gate 1: missing identity returns IdentityNotFound.
    assert!(matches!(
        actor.delete_identity("missing-id".into()),
        Err(SessionError::IdentityNotFound(_))
    ));

    // Deleting unbound-free work identity succeeds EVEN WITH SecretStore LOCKED,
    // clears server profile binding, removes work's avatar snapshot, and keeps default's avatar.
    let mut events = actor.events.subscribe();
    actor.delete_identity(work.id.clone()).unwrap();
    actor.media.flush_avatar_disk().await;

    assert_eq!(
        actor
            .registry
            .require(&bound_server.id)
            .unwrap()
            .identity_id,
        None
    );
    let persisted_servers = SettingsManager::with(|s| s.network.servers.clone()).unwrap();
    assert_eq!(persisted_servers[0].identity_id, None);
    assert_eq!(
        crate::media::load_self_avatar_snapshot(&store_path, &work.id),
        None
    );
    assert_eq!(
        crate::media::load_self_avatar_snapshot(&store_path, "default"),
        Some(PNG_A.to_vec())
    );

    let mut saw_servers = false;
    let mut saw_identities = false;
    while let Ok(evt) = events.try_recv() {
        match evt {
            SessionEvent::Servers(list) if list[0].identity_id.is_none() => saw_servers = true,
            SessionEvent::Identities(list) if list.identities.len() == 1 => saw_identities = true,
            _ => {}
        }
    }
    assert!(saw_servers && saw_identities);

    let _ = tokio::fs::remove_dir_all(&dir).await;
}

#[tokio::test]
async fn actor_online_and_offline_rename_and_active_switch_mirror_preferences() {
    let _guard = crate::settings::manager::TEST_SETTINGS_LOCK.lock().await;
    let dir = std::env::temp_dir().join(format!(
        "flspeak-actor-identity-rename-{:x}",
        rand::random::<u64>()
    ));
    tokio::fs::create_dir_all(&dir).await.unwrap();
    let store_path = dir.join("preferences.json");
    SettingsManager::init(store_path.clone()).unwrap();

    let seen = Arc::new(std::sync::Mutex::new(Vec::<String>::new()));
    let error_id = Arc::new(std::sync::Mutex::new("0"));
    struct RenameMiddleware {
        seen: Arc<std::sync::Mutex<Vec<String>>>,
        error_id: Arc<std::sync::Mutex<&'static str>>,
    }
    impl tsclient_rs::LineMiddleware for RenameMiddleware {
        fn wrap(&self, _: tsclient_rs::LineSender) -> tsclient_rs::LineSender {
            let seen = Arc::clone(&self.seen);
            let error_id = Arc::clone(&self.error_id);
            Arc::new(
                move |line: tsclient_rs::CommandLine, _opts: tsclient_rs::LineOptions| {
                    seen.lock().unwrap().push(line.text);
                    let id = *error_id.lock().unwrap();
                    Box::pin(async move {
                        if id == "0" {
                            return Ok(Vec::new());
                        }
                        Err(tsclient_rs::Error::ServerError {
                            id: id.into(),
                            server_message: "rejected".into(),
                            extra_message: None,
                            failed_permission_id: None,
                            failed_permission: None,
                        })
                    })
                },
            )
        }
    }

    let mut actor = audio_actor();
    actor.store_path = store_path.clone();
    actor.identities = crate::identity::IdentityStore::open(&store_path, "MainNick");
    let alt = actor.create_identity("AltNick".into(), false).unwrap();

    // Connect using "default" identity.
    let client = tsclient_rs::Client::new(
        actor.identities.get_identity("default").unwrap(),
        "127.0.0.1:9987".into(),
        "MainNick".into(),
        tsclient_rs::ClientOptions {
            line_middleware: vec![Box::new(RenameMiddleware {
                seen: Arc::clone(&seen),
                error_id: Arc::clone(&error_id),
            })],
            ..Default::default()
        },
    );
    actor.client = Some(Arc::new(client));
    actor.self_client_id = Some(1);
    actor.active_connection_identity_id = Some("default".into());
    actor.reconnect.on_connected("srv1:9987", "MainNick");

    // 1. Online rename of currently connected identity fails if clientupdate is rejected, without persisting!
    *error_id.lock().unwrap() = "2568";
    assert!(matches!(
        actor
            .rename_identity("default".into(), "BlockedNick".into())
            .await,
        Err(SessionError::Protocol(_))
    ));
    assert_eq!(actor.identities.active_nickname(), Some("MainNick"));

    // 2. Online rename succeeds -> sends clientupdate, persists, mirrors UiSettings.nickname.
    *error_id.lock().unwrap() = "0";
    let renamed = actor
        .rename_identity("default".into(), "UpdatedMain".into())
        .await
        .unwrap();
    assert_eq!(renamed.nickname, "UpdatedMain");
    assert_eq!(
        SettingsManager::with(|s| s.ui.nickname.clone()).unwrap(),
        "UpdatedMain"
    );
    assert!(
        seen.lock()
            .unwrap()
            .iter()
            .any(|c| c.starts_with("clientupdate client_nickname=UpdatedMain"))
    );

    // 3. Offline rename of non-connected identity persists directly without sending clientupdate.
    let count_before = seen.lock().unwrap().len();
    let renamed_alt = actor
        .rename_identity(alt.id.clone(), "AltRenamed".into())
        .await
        .unwrap();
    assert_eq!(renamed_alt.nickname, "AltRenamed");
    assert_eq!(seen.lock().unwrap().len(), count_before);
    // Active identity is still "default", so UiSettings.nickname stays "UpdatedMain".
    assert_eq!(
        SettingsManager::with(|s| s.ui.nickname.clone()).unwrap(),
        "UpdatedMain"
    );

    // 4. Switching active identity mirrors UiSettings.nickname without changing active_connection_identity_id!
    actor.set_active_identity(alt.id.clone()).unwrap();
    assert_eq!(
        SettingsManager::with(|s| s.ui.nickname.clone()).unwrap(),
        "AltRenamed"
    );
    assert_eq!(
        actor.active_connection_identity_id.as_deref(),
        Some("default")
    );
    assert_eq!(actor.reconnect.last_target_identity_id(), Some("default"));

    let _ = tokio::fs::remove_dir_all(&dir).await;
}

#[tokio::test]
async fn actor_connect_resolves_bound_identity_rejects_corrupted_and_imports_ts3_ini() {
    let _guard = crate::settings::manager::TEST_SETTINGS_LOCK.lock().await;
    let dir = std::env::temp_dir().join(format!(
        "flspeak-actor-identity-bind-{:x}",
        rand::random::<u64>()
    ));
    tokio::fs::create_dir_all(&dir).await.unwrap();
    let store_path = dir.join("preferences.json");
    SettingsManager::init(store_path.clone()).unwrap();

    let mut actor = audio_actor();
    actor.store_path = store_path.clone();
    actor.state = SessionState::Disconnected;
    actor.active_connection_identity_id = None;
    actor.identities = crate::identity::IdentityStore::open(&store_path, "MainNick");

    // Preview & import a TS3 .ini file through Actor commands.
    let external = tsclient_rs::generate_identity(0);
    let ini_path = dir.join("export.ini");
    let ini_content = crate::identity::ts3_ini::encode_ts3_ini(&external, Some("ClanOfficer"), 0);
    std::fs::write(&ini_path, ini_content).unwrap();

    let preview = actor
        .preview_ts3_identity_import(ini_path.to_string_lossy().into_owned())
        .await
        .unwrap();
    assert_eq!(preview.duplicate_identity_id, None);
    assert_eq!(preview.suggested_nickname.as_deref(), Some("ClanOfficer"));

    let imported = actor
        .import_ts3_identity(ini_path.to_string_lossy().into_owned(), None, false)
        .await
        .unwrap();
    assert_eq!(imported.nickname, "ClanOfficer");
    assert_eq!(
        actor
            .preview_ts3_identity_import(ini_path.to_string_lossy().into_owned())
            .await
            .unwrap()
            .duplicate_identity_id
            .as_deref(),
        Some(imported.id.as_str())
    );
    assert!(matches!(
        actor
            .import_ts3_identity(ini_path.to_string_lossy().into_owned(), None, false)
            .await,
        Err(SessionError::IdentityAlreadyExists { .. })
    ));

    // Corrupt imported key slot on disk and reload -> connecting to a server bound to it returns IdentityCorrupted.
    let bad_key = dir.join("identities").join(format!("{}.key", imported.id));
    std::fs::write(&bad_key, b"broken-key").unwrap();
    actor.identities = crate::identity::IdentityStore::open(&store_path, "MainNick");

    let bound_srv = actor
        .register(
            "BoundSrv".into(),
            "127.0.0.1:9987".into(),
            server::ServerProfileOptions {
                identity_id: Some(imported.id.clone()),
                ..server::ServerProfileOptions::default()
            },
        )
        .await
        .unwrap();
    let abort_gen = actor.connect_abort.current_generation();
    assert!(matches!(
        actor
            .connect(
                &bound_srv.id,
                "ClanOfficer",
                crate::ConnectAuthOptions::default(),
                false,
                None,
                abort_gen,
            )
            .await,
        Err(SessionError::IdentityCorrupted(ref id)) if id == &imported.id
    ));

    let _ = tokio::fs::remove_dir_all(&dir).await;
}

#[tokio::test]
async fn actor_connect_missing_binding_falls_back_to_active_and_retry_pins_identity() {
    let _guard = crate::settings::manager::TEST_SETTINGS_LOCK.lock().await;
    let dir = std::env::temp_dir().join(format!(
        "flspeak-actor-identity-pin-{:x}",
        rand::random::<u64>()
    ));
    tokio::fs::create_dir_all(&dir).await.unwrap();
    let store_path = dir.join("preferences.json");
    SettingsManager::init(store_path.clone()).unwrap();

    let silent_udp = tokio::net::UdpSocket::bind("127.0.0.1:0").await.unwrap();
    let port = silent_udp.local_addr().unwrap().port();

    let mut actor = audio_actor();
    actor.store_path = store_path.clone();
    actor.state = SessionState::Disconnected;
    actor.active_connection_identity_id = None;
    actor.identities = crate::identity::IdentityStore::open(&store_path, "MainNick");

    let work = actor.create_identity("WorkNick".into(), true).unwrap();
    let other = actor.create_identity("OtherNick".into(), false).unwrap();
    assert_eq!(actor.identities.active_identity_id(), work.id);

    // 1. Missing bound identity warns and falls back to the currently active identity (`work`),
    //    not `"default"`.
    let missing_bound_srv = actor
        .register(
            "GhostBind".into(),
            format!("127.0.0.1:{port}"),
            server::ServerProfileOptions {
                identity_id: Some("id-nonexistent".into()),
                ..server::ServerProfileOptions::default()
            },
        )
        .await
        .unwrap();

    let local = tokio::task::LocalSet::new();
    let observed_connecting_identity = local
        .run_until(async {
            let mut events = actor.events.subscribe();
            let abort_ctl = Arc::clone(&actor.connect_abort);
            let abort_gen = abort_ctl.begin_connect_request("test missing binding fallback");
            let watcher = tokio::task::spawn_local(async move {
                loop {
                    match events.recv().await {
                        Ok(SessionEvent::State {
                            state: SessionState::Connecting,
                            connected_identity_id,
                            ..
                        }) => {
                            abort_ctl.abort_all("observed connecting identity");
                            break connected_identity_id;
                        }
                        Ok(_) => {}
                        Err(_) => break None,
                    }
                }
            });
            let res = actor
                .connect(
                    &missing_bound_srv.id,
                    "WorkNick",
                    crate::ConnectAuthOptions::default(),
                    false,
                    None,
                    abort_gen,
                )
                .await;
            assert!(matches!(res, Err(SessionError::ConnectCancelled)));
            watcher.await.unwrap()
        })
        .await;
    assert_eq!(
        observed_connecting_identity.as_deref(),
        Some(work.id.as_str())
    );

    // 2. RetryConnect stays pinned to original `work.id` even after switching active identity
    //    to `"default"` AND rebinding the server profile to `other.id`.
    let srv = actor
        .register(
            "PinnedSrv".into(),
            format!("127.0.0.1:{}", port.saturating_add(1)),
            server::ServerProfileOptions {
                identity_id: Some(work.id.clone()),
                ..server::ServerProfileOptions::default()
            },
        )
        .await
        .unwrap();
    actor.reconnect.on_connected_with_auth(
        &srv.id,
        &work.id,
        "WorkNick",
        &crate::ConnectAuthOptions::default(),
    );
    let reconn_gen = match actor.reconnect.plan_reconnect() {
        ReconnectPlan::Schedule { generation, .. } => generation,
        other_plan => panic!("expected scheduled reconnect, got {other_plan:?}"),
    };
    actor.active_server_id = Some(srv.id.clone());
    actor.active_connection_identity_id = Some(work.id.clone());
    actor.state = SessionState::Reconnecting {
        attempt: 1,
        delay_ms: 1000,
    };

    // Mutate BOTH active identity and server profile binding before RetryConnect fires.
    actor.set_active_identity("default".into()).unwrap();
    actor
        .update_server(
            srv.id.clone(),
            "PinnedSrv".into(),
            format!("127.0.0.1:{}", port.saturating_add(1)),
            server::ServerProfileOptions {
                identity_id: Some(other.id.clone()),
                ..server::ServerProfileOptions::default()
            },
        )
        .unwrap();
    assert_eq!(actor.identities.active_identity_id(), "default");
    assert_eq!(
        actor
            .registry
            .require(&srv.id)
            .unwrap()
            .identity_id
            .as_deref(),
        Some(other.id.as_str())
    );
    assert_eq!(
        actor
            .reconnect
            .retry_target_for_generation(reconn_gen)
            .unwrap()
            .identity_id,
        work.id
    );

    // Corrupt ONLY `work.key` while both `"default"` and `other` remain healthy:
    // RetryConnect must still attempt `work.id` and fail with IdentityCorrupted -> Disconnected.
    std::fs::write(
        dir.join("identities").join(format!("{}.key", work.id)),
        b"corrupt-pinned-key",
    )
    .unwrap();
    actor.identities = crate::identity::IdentityStore::open(&store_path, "MainNick");
    let mut events = actor.events.subscribe();
    let abort_gen = actor.connect_abort.current_generation();
    actor
        .handle(SessionCommand::RetryConnect {
            generation: reconn_gen,
            abort_generation: abort_gen,
        })
        .await;
    assert!(matches!(actor.state, SessionState::Disconnected));
    let mut saw_read_failed = false;
    while let Ok(evt) = events.try_recv() {
        if matches!(evt, SessionEvent::Failed { ref message } if message == crate::notices::SESSION_IDENTITY_READ_FAILED)
        {
            saw_read_failed = true;
        }
    }
    assert!(
        saw_read_failed,
        "RetryConnect must fail on corrupted pinned work identity instead of switching to default/other"
    );

    drop(silent_udp);
    let _ = tokio::fs::remove_dir_all(&dir).await;
}

#[tokio::test]
async fn actor_real_upgrade_blocks_delete_with_upgrading_and_updates_only_target_key() {
    let dir = std::env::temp_dir().join(format!(
        "flspeak-actor-nondefault-upgrade-{:x}",
        rand::random::<u64>()
    ));
    tokio::fs::create_dir_all(&dir).await.unwrap();
    let store_path = dir.join("preferences.json");

    let mut actor = audio_actor();
    actor.store_path = store_path.clone();
    actor.state = SessionState::Disconnected;
    actor.active_connection_identity_id = None;
    actor.identities = crate::identity::IdentityStore::open(&store_path, "MainNick");

    let work = actor.create_identity("WorkNick".into(), false).unwrap();
    let default_key_path = dir.join("identities").join("default.key");
    let work_key_path = dir.join("identities").join(format!("{}.key", work.id));
    let default_key_before = std::fs::read(&default_key_path).unwrap();
    let default_offset_before = actor.identities.get_identity("default").unwrap().offset();

    let prof = actor
        .registry
        .register("HighSecWork", "work-highsec.example.com:9987")
        .unwrap();
    actor.reconnect.begin_manual_connect(&prof.id);
    actor.active_server_id = Some(prof.id.clone());
    actor.active_connection_identity_id = Some(work.id.clone());
    actor.state = SessionState::Connecting;

    let default_auth = crate::ConnectAuthOptions::default();
    let err = actor
        .handle_connect_failure(
            ConnectAttemptContext {
                id: &prof.id,
                identity_id: &work.id,
                nickname: "WorkNick",
                options: &default_auth,
                effective_profile: &prof,
                reconnecting: false,
                remote_host: Some("203.0.113.55".into()),
            },
            tsclient_rs::Error::ServerError {
                id: "519".into(),
                server_message: "could not validate client identity".into(),
                extra_message: None,
                failed_permission_id: None,
                failed_permission: None,
            },
        )
        .await;
    assert!(matches!(err, SessionError::IdentityUpgradeStarted));
    assert!(actor.reconnect.upgrade_retry_uses_identity(&work.id));

    // Real upgrade flow sets upgrade_retry_target; delete_identity MUST still report IdentityUpgrading.
    assert!(matches!(
        actor.delete_identity(work.id.clone()),
        Err(SessionError::IdentityUpgrading)
    ));

    // Stop the background PoW worker and deterministically commit an upgraded non-default key.
    if let Some(sig) = actor.reconnect.identity_upgrade.as_ref() {
        sig.abort();
    }
    let upgrade_gen = actor.reconnect.generation;
    let mut upgraded_work = actor.identities.get_identity(&work.id).unwrap();
    let target_level = (upgraded_work.security_level() + 2).min(12);
    upgraded_work
        .upgrade_to_level(target_level, None)
        .await
        .unwrap();
    let new_level = upgraded_work.security_level();

    let mut events = actor.events.subscribe();
    actor
        .handle(SessionCommand::IdentityUpgradeFinished {
            generation: upgrade_gen,
            identity_id: work.id.clone(),
            upgraded: Some(upgraded_work.clone()),
            error: None,
        })
        .await;

    let mut saw_upgraded = false;
    let mut saw_identities = false;
    while let Ok(evt) = events.try_recv() {
        match evt {
            SessionEvent::IdentityUpgraded { identity_id, level }
                if identity_id == work.id && level == new_level =>
            {
                saw_upgraded = true;
            }
            SessionEvent::Identities(list)
                if list
                    .identities
                    .iter()
                    .any(|item| item.id == work.id && item.security_level == new_level) =>
            {
                saw_identities = true;
            }
            _ => {}
        }
    }
    assert!(saw_upgraded && saw_identities);

    // Target <id>.key updated on disk; default.key untouched byte-for-byte.
    let default_key_after = std::fs::read(&default_key_path).unwrap();
    assert_eq!(default_key_before, default_key_after);
    assert_eq!(
        std::fs::read_to_string(&work_key_path).unwrap(),
        upgraded_work.export()
    );
    let reloaded = crate::identity::IdentityStore::open(&store_path, "MainNick");
    assert_eq!(
        reloaded.get_identity(&work.id).unwrap().offset(),
        upgraded_work.offset()
    );
    assert_eq!(
        reloaded.get_identity("default").unwrap().offset(),
        default_offset_before
    );

    let _ = tokio::fs::remove_dir_all(&dir).await;
}

#[tokio::test]
async fn actor_delete_identity_write_order_preserves_bindings_on_index_error_and_warns_on_server_save_error()
 {
    let _guard = crate::settings::manager::TEST_SETTINGS_LOCK.lock().await;
    let dir = std::env::temp_dir().join(format!(
        "flspeak-actor-delete-order-{:x}",
        rand::random::<u64>()
    ));
    tokio::fs::create_dir_all(&dir).await.unwrap();
    let store_path = dir.join("preferences.json");
    SettingsManager::init(store_path.clone()).unwrap();

    let mut actor = audio_actor();
    actor.store_path = store_path.clone();
    actor.state = SessionState::Disconnected;
    actor.active_connection_identity_id = None;
    actor.identities = crate::identity::IdentityStore::open(&store_path, "MainNick");

    let work = actor.create_identity("WorkNick".into(), false).unwrap();
    let bound_srv = actor
        .register(
            "WorkServer".into(),
            "work.example.com".into(),
            server::ServerProfileOptions {
                identity_id: Some(work.id.clone()),
                ..server::ServerProfileOptions::default()
            },
        )
        .await
        .unwrap();

    // 1. Force identities/index.json write failure by replacing it with a non-empty directory.
    let idx_path = dir.join("identities").join("index.json");
    let idx_backup = std::fs::read(&idx_path).unwrap();
    std::fs::remove_file(&idx_path).unwrap();
    std::fs::create_dir_all(&idx_path).unwrap();
    std::fs::write(idx_path.join("block"), b"1").unwrap();

    let mut events = actor.events.subscribe();
    assert!(matches!(
        actor.delete_identity(work.id.clone()),
        Err(SessionError::Storage(_))
    ));
    // Identity and server bindings (in memory and persisted settings) must all stay intact.
    assert!(actor.identities.contains(&work.id));
    assert_eq!(
        actor
            .registry
            .require(&bound_srv.id)
            .unwrap()
            .identity_id
            .as_deref(),
        Some(work.id.as_str())
    );
    assert_eq!(
        SettingsManager::with(|s| s.network.servers[0].identity_id.clone()).unwrap(),
        Some(work.id.clone())
    );
    assert!(events.try_recv().is_err());

    // Restore valid index.json, then force preferences.json write failure after identity commits.
    std::fs::remove_dir_all(&idx_path).unwrap();
    std::fs::write(&idx_path, idx_backup).unwrap();
    std::fs::remove_file(&store_path).unwrap();
    std::fs::create_dir_all(&store_path).unwrap();
    std::fs::write(store_path.join("block"), b"1").unwrap();

    // 2. Identity deletion commits first; save_servers failure logs WARN without failing the command.
    actor.delete_identity(work.id.clone()).unwrap();
    assert!(!actor.identities.contains(&work.id));
    let mut saw_identities = false;
    let mut saw_servers = false;
    while let Ok(evt) = events.try_recv() {
        match evt {
            SessionEvent::Identities(list) if list.identities.len() == 1 => saw_identities = true,
            SessionEvent::Servers(_) => saw_servers = true,
            _ => {}
        }
    }
    assert!(saw_identities);
    assert!(!saw_servers);

    let _ = tokio::fs::remove_dir_all(&dir).await;
}

#[tokio::test]
async fn actor_create_import_atomic_set_active_and_blank_nickname_contracts() {
    let _guard = crate::settings::manager::TEST_SETTINGS_LOCK.lock().await;
    let dir = std::env::temp_dir().join(format!(
        "flspeak-actor-atomic-active-{:x}",
        rand::random::<u64>()
    ));
    tokio::fs::create_dir_all(&dir).await.unwrap();
    let store_path = dir.join("preferences.json");
    SettingsManager::init(store_path.clone()).unwrap();

    let seen = Arc::new(std::sync::Mutex::new(Vec::<String>::new()));
    struct CaptureNickMiddleware(Arc<std::sync::Mutex<Vec<String>>>);
    impl tsclient_rs::LineMiddleware for CaptureNickMiddleware {
        fn wrap(&self, _: tsclient_rs::LineSender) -> tsclient_rs::LineSender {
            let seen = Arc::clone(&self.0);
            Arc::new(
                move |line: tsclient_rs::CommandLine, _opts: tsclient_rs::LineOptions| {
                    seen.lock().unwrap().push(line.text);
                    Box::pin(async { Ok(Vec::new()) })
                },
            )
        }
    }

    let mut actor = audio_actor();
    actor.store_path = store_path.clone();
    actor.state = SessionState::Disconnected;
    actor.active_connection_identity_id = None;
    actor.identities = crate::identity::IdentityStore::open(&store_path, "MainNick");

    // 1. create_identity(..., true) atomically creates, activates, persists, and mirrors UiSettings.nickname.
    let created_active = actor.create_identity("RaidLead".into(), true).unwrap();
    assert_eq!(actor.identities.active_identity_id(), created_active.id);
    assert_eq!(
        SettingsManager::with(|s| s.ui.nickname.clone()).unwrap(),
        "RaidLead"
    );
    let reloaded = crate::identity::IdentityStore::open(&store_path, "Ignored");
    assert_eq!(reloaded.active_identity_id(), created_active.id);

    // 2. import_ts3_identity(..., Some(""), true) respects explicit clear to FlSpeakUser
    //    instead of falling back to suggested_nickname, and atomically activates + mirrors.
    let external = tsclient_rs::generate_identity(0);
    let ini_path = dir.join("cleared.ini");
    let ini_content = crate::identity::ts3_ini::encode_ts3_ini(&external, Some("IniSuggested"), 0);
    std::fs::write(&ini_path, ini_content).unwrap();

    let imported = actor
        .import_ts3_identity(
            ini_path.to_string_lossy().into_owned(),
            Some("".into()),
            true,
        )
        .await
        .unwrap();
    assert_eq!(imported.nickname, crate::UiSettings::DEFAULT_NICKNAME);
    assert_eq!(actor.identities.active_identity_id(), imported.id);
    assert_eq!(
        SettingsManager::with(|s| s.ui.nickname.clone()).unwrap(),
        crate::UiSettings::DEFAULT_NICKNAME
    );

    // 3. rename_identity with blank string falls back to FlSpeakUser both offline and online.
    let renamed_offline = actor
        .rename_identity(created_active.id.clone(), "   ".into())
        .await
        .unwrap();
    assert_eq!(
        renamed_offline.nickname,
        crate::UiSettings::DEFAULT_NICKNAME
    );

    let client = tsclient_rs::Client::new(
        actor.identities.get_identity(&imported.id).unwrap(),
        "127.0.0.1:9987".into(),
        "OnlineOld".into(),
        tsclient_rs::ClientOptions {
            line_middleware: vec![Box::new(CaptureNickMiddleware(Arc::clone(&seen)))],
            ..Default::default()
        },
    );
    actor.client = Some(Arc::new(client));
    actor.self_client_id = Some(1);
    actor.active_connection_identity_id = Some(imported.id.clone());
    actor.reconnect.on_connected_with_auth(
        "srv:9987",
        &imported.id,
        "OnlineOld",
        &crate::ConnectAuthOptions::default(),
    );
    actor
        .rename_identity(imported.id.clone(), "OnlineOld".into())
        .await
        .unwrap();

    let renamed_online = actor
        .rename_identity(imported.id.clone(), "".into())
        .await
        .unwrap();
    assert_eq!(renamed_online.nickname, crate::UiSettings::DEFAULT_NICKNAME);
    assert_eq!(
        SettingsManager::with(|s| s.ui.nickname.clone()).unwrap(),
        crate::UiSettings::DEFAULT_NICKNAME
    );
    assert!(seen.lock().unwrap().iter().any(|cmd| {
        cmd.starts_with(&format!(
            "clientupdate client_nickname={}",
            crate::UiSettings::DEFAULT_NICKNAME
        ))
    }));
    // Non-empty short nickname is still rejected with InvalidParameterSize.
    assert!(matches!(
        actor
            .rename_identity(imported.id.clone(), "ab".into())
            .await,
        Err(SessionError::InvalidParameterSize)
    ));

    let _ = tokio::fs::remove_dir_all(&dir).await;
}
