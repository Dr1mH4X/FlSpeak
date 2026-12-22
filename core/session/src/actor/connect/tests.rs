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

    let (signal, gen1) = state.begin_identity_upgrade(13, None);
    assert!(state.is_identity_upgrading());
    assert_eq!(state.identity_upgrade_target(), Some(13));
    assert!(!state.can_schedule_reconnect(true));
    assert_eq!(state.plan_reconnect(), ReconnectPlan::Skip);

    state.cancel_identity_upgrade();
    assert!(signal.is_aborted());
    assert_eq!(state.identity_upgrade_target(), None);

    assert_eq!(
        state.finish_identity_upgrade(gen1 + 1, true),
        IdentityUpgradeFinish::StaleGeneration
    );
    assert!(!state.is_identity_upgrading());
    assert_eq!(state.identity_upgrade_target(), None);
    assert_eq!(state.consecutive_timeouts, IDENTITY_TIMEOUTS_BEFORE_UPGRADE);

    let (_signal2, gen2) = state.begin_identity_upgrade(18, None);
    assert_eq!(state.identity_upgrade_target(), Some(18));
    assert_eq!(
        state.finish_identity_upgrade(gen2, false),
        IdentityUpgradeFinish::Failed
    );
    assert_eq!(state.identity_upgrade_target(), None);
    assert_eq!(state.consecutive_timeouts, IDENTITY_TIMEOUTS_BEFORE_UPGRADE);

    let (_signal3, gen3) = state.begin_identity_upgrade(23, None);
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
    let (signal, old_gen) = state.begin_identity_upgrade(13, None);

    state.reset_on_disconnect();
    assert!(signal.is_aborted());
    assert!(!state.auto_reconnect);
    assert!(!state.is_identity_upgrading());
    assert_eq!(state.identity_upgrade_target(), None);
    assert_eq!(state.reconnect_attempt, 0);
    assert_eq!(state.consecutive_timeouts, 0);
    assert!(state.last_nickname().is_none());
    assert!(state.ever_connected);
    assert_ne!(state.generation, old_gen);
    assert!(!state.can_schedule_reconnect(true));

    let (manual_signal, _) = state.begin_identity_upgrade(18, None);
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
        tsclient_rs::Error::InvalidAddress(tsclient_rs::InvalidAddressError::new(
            "bad-host", "invalid",
        )),
        tsclient_rs::Error::PuzzleTooHard(tsclient_rs::PuzzleTooHardError::new(30, 8)),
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
        },
        tsclient_rs::Error::ServerError {
            id: "781".into(),
            server_message: "invalid channel password".into(),
            extra_message: None,
        },
        tsclient_rs::Error::ServerError {
            id: "2568".into(),
            server_message: "insufficient client permissions".into(),
            extra_message: None,
        },
        tsclient_rs::Error::ServerError {
            id: "3329".into(),
            server_message: "connection failed, you are banned".into(),
            extra_message: None,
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
    let (_signal, upgrade_gen) = state.begin_identity_upgrade(13, Some(target));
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
    let (signal, gen_cancel) =
        cancel_state.begin_identity_upgrade(13, Some(ConnectTarget::simple("srv4:9987", "Bob")));
    cancel_state.cancel_identity_upgrade();
    assert!(signal.is_aborted());
    assert_eq!(
        cancel_state.finish_identity_upgrade(gen_cancel, false),
        IdentityUpgradeFinish::Failed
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
    let (_signal, upgrade_gen) = actor
        .reconnect
        .begin_identity_upgrade(13, Some(ConnectTarget::simple("srv1:9987", "Alice")));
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

    impl tsclient_rs::CommandMiddleware for TokenMiddleware {
        fn wrap(&self, _next: TestCommandHandler) -> TestCommandHandler {
            let seen = Arc::clone(&self.seen);
            let error_id = Arc::clone(&self.error_id);
            Arc::new(move |cmd: String| {
                let seen = Arc::clone(&seen);
                let error_id = Arc::clone(&error_id);
                Box::pin(async move {
                    seen.lock().unwrap().push(cmd);
                    if let Some(id) = *error_id.lock().unwrap() {
                        return Err(tsclient_rs::Error::ServerError {
                            id: id.into(),
                            server_message: "mock error".into(),
                            extra_message: None,
                        });
                    }
                    Ok(())
                })
            })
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
            command_middleware: vec![Box::new(mw)],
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
            .any(|c| c.starts_with("privilegekeyuse token=BAD-TOKEN "))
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
    impl tsclient_rs::CommandMiddleware for NickMiddleware {
        fn wrap(
            &self,
            _: crate::actor::test_support::TestCommandHandler,
        ) -> crate::actor::test_support::TestCommandHandler {
            let seen = Arc::clone(&self.seen);
            let error_id = Arc::clone(&self.error_id);
            Arc::new(move |command| {
                seen.lock().unwrap().push(command);
                let id = *error_id.lock().unwrap();
                Box::pin(async move {
                    Err(tsclient_rs::Error::ServerError {
                        id: id.into(),
                        server_message: if id == "0" {
                            "ok".into()
                        } else {
                            "denied".into()
                        },
                        extra_message: None,
                    })
                })
            })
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
            command_middleware: vec![Box::new(NickMiddleware {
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

    // Empty / whitespace nickname fails locally without sending clientupdate.
    assert!(matches!(
        actor.update_nickname("   ".into()).await,
        Err(SessionError::Protocol(_))
    ));
    assert!(seen.lock().unwrap().is_empty());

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
