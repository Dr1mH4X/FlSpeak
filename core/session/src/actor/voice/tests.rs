use super::super::*;
use std::collections::VecDeque;

use super::*;
use crate::actor::test_support::*;

#[test]
fn queued_voice_requires_fresh_data_and_an_open_gate() {
    let mut actor = audio_actor();
    let at = actor.audio_since;
    let now = at + Duration::from_millis(20);
    assert!(actor.can_send_voice(VOICE_CODEC, at, now));
    assert!(!actor.can_send_voice(
        VOICE_CODEC,
        at,
        at + MAX_VOICE_QUEUE_DELAY + Duration::from_millis(1)
    ));
    actor.audio_since = at + Duration::from_millis(1);
    assert!(!actor.can_send_voice(VOICE_CODEC, at, now));
    actor.audio_since = at;
    actor.voice_state.muted = true;
    assert!(!actor.can_send_voice(VOICE_CODEC, at, now));
    actor.voice_state.muted = false;
    actor.voice_state.ptt_mode = true;
    assert!(!actor.can_send_voice(VOICE_CODEC, at, now));
    actor.voice_state.ptt_active = true;
    assert!(actor.can_send_voice(VOICE_CODEC, at, now));
    actor.voice_state.deafened = true;
    assert!(!actor.can_send_voice(VOICE_CODEC, at, now));
    actor.voice_state.deafened = false;
    actor.capture_active = false;
    assert!(!actor.can_send_voice(VOICE_CODEC, at, now));
}

#[test]
fn outbound_voice_guard_uses_the_encoder_budget() {
    let mut actor = audio_actor();
    let mut events = actor.events.subscribe();
    actor.handle_audio(AudioEvent::Outbound {
        codec: VOICE_CODEC,
        data: vec![0; MAX_PACKET_BYTES],
        produced_at: Instant::now(),
    });
    assert!(events.try_recv().is_err());
    assert!(actor.voice_state.message.is_none());

    actor.handle_audio(AudioEvent::Outbound {
        codec: VOICE_CODEC,
        data: vec![0; MAX_PACKET_BYTES + 1],
        produced_at: Instant::now(),
    });
    // 防御性拦截超限包：断言未发出且未污染 UI message 状态
    assert!(events.try_recv().is_err());
    assert!(actor.voice_state.message.is_none());
}

#[test]
fn mute_cycle_discards_already_queued_voice_and_readiness_preserves_ptt_intent() {
    let mut actor = audio_actor();
    let queued = Instant::now();
    actor.apply_muted(true).unwrap();
    actor.apply_muted(false).unwrap();
    assert!(!actor.can_send_voice(VOICE_CODEC, queued, Instant::now()));
    actor.voice_state.ptt_mode = true;
    actor.voice_state.ptt_active = false;
    actor.handle_audio(AudioEvent::CaptureState { ready: true });
    assert!(actor.voice_state.input_ready);
    assert!(actor.voice_state.ptt_mode);
    assert!(!actor.voice_state.ptt_active);
    let mut events = actor.events.subscribe();
    actor.handle_audio(AudioEvent::SelfSpeaking { speaking: true });
    assert!(matches!(
        events.try_recv(),
        Ok(SessionEvent::SelfSpeaking { speaking: false })
    ));
}

#[test]
fn mute_flags_follow_official_deafen_semantics() {
    assert_eq!(mute_flags(false, false), ("0", "0"));
    assert_eq!(mute_flags(true, false), ("1", "0"));
    // deafen 同时置两个标志，覆盖用户当前的静音选择。
    assert_eq!(mute_flags(false, true), ("1", "1"));
    assert_eq!(mute_flags(true, true), ("1", "1"));
}

#[test]
fn voice_report_state_coalesces_burst_and_fires_trailing_idempotently() {
    let mut state = VoiceReportState::new();
    let t0 = ReportInstant::now();

    state.mark_dirty(DIRTY_INPUT_MUTED, t0);
    assert_eq!(
        state.try_begin(VoiceReportMode::Leading, t0),
        Some(VoiceReportDecision::SendNow {
            coalesced: 0,
            window: VOICE_REPORT_BASE_WINDOW,
        })
    );

    // 窗口内连续切换 9 次（含切回原状态），仅首次调度尾随，后续合并计数递增。
    for i in 1..=9 {
        let at = t0 + Duration::from_millis(i * 50);
        state.mark_dirty(DIRTY_INPUT_MUTED, at);
        let decision = state.try_begin(VoiceReportMode::Leading, at);
        if i == 1 {
            assert_eq!(
                decision,
                Some(VoiceReportDecision::ScheduleTrailing {
                    wait: VOICE_REPORT_BASE_WINDOW - Duration::from_millis(50),
                    seq: 1,
                    coalesced: 1,
                    window: VOICE_REPORT_BASE_WINDOW,
                })
            );
        } else {
            assert_eq!(
                decision,
                Some(VoiceReportDecision::AlreadyScheduled {
                    coalesced: i as u32,
                    window: VOICE_REPORT_BASE_WINDOW,
                })
            );
        }
    }

    // 过期序号定时器被忽略；匹配序号在窗口末发送合并后的最终状态。
    let t_end = t0 + VOICE_REPORT_BASE_WINDOW;
    assert_eq!(
        state.try_begin(VoiceReportMode::Timer { seq: 99 }, t_end),
        None
    );
    assert_eq!(
        state.try_begin(VoiceReportMode::Timer { seq: 1 }, t_end),
        Some(VoiceReportDecision::SendNow {
            coalesced: 9,
            window: VOICE_REPORT_BASE_WINDOW,
        })
    );
}

#[test]
fn voice_report_state_backs_off_on_524_and_resets_on_success_or_stops_at_cap() {
    let mut state = VoiceReportState::new();
    let t0 = ReportInstant::now();
    state.mark_dirty(DIRTY_INPUT_MUTED, t0);
    assert!(state.try_begin(VoiceReportMode::Leading, t0).is_some());

    let expected_waits = [
        Duration::from_millis(1200),
        Duration::from_millis(2400),
        Duration::from_millis(4800),
        Duration::from_secs(8),
        Duration::from_secs(8),
    ];
    let mut now = t0;
    for (idx, expected_wait) in expected_waits.iter().enumerate() {
        let outcome = state.record_failure(true, now);
        assert_eq!(
            outcome,
            VoiceFailureOutcome::FloodBackoff {
                wait: *expected_wait,
                seq: (idx + 1) as u64,
                retry: (idx + 1) as u32,
                coalesced: 0,
            }
        );
        now += Duration::from_millis(500);
        assert!(
            state
                .try_begin(
                    VoiceReportMode::Timer {
                        seq: (idx + 1) as u64
                    },
                    now
                )
                .is_some()
        );
    }

    // 成功一次后退避窗口立刻回到 600ms，失败计数归零。
    let ok_snap = VoiceFlagsSnapshot {
        input_muted: true,
        output_muted: false,
        away: false,
        away_message: String::new(),
        ..VoiceFlagsSnapshot::default()
    };
    state.record_success(ok_snap.clone(), &ok_snap);
    assert_eq!(state.window, VOICE_REPORT_BASE_WINDOW);
    assert_eq!(state.flood_retries, 0);
    assert_eq!(state.dirty_mask, 0);
    assert!(!state.unconfirmed);

    // 连续 524 达到次数上限时放弃重试并仅通知一次，后续再操作时重新激活。
    let t_retry = now + Duration::from_secs(1);
    state.mark_dirty(DIRTY_AWAY, t_retry);
    for attempt in 1..=VOICE_REPORT_MAX_FLOOD_RETRIES {
        let outcome = state.record_failure(true, t_retry);
        if attempt < VOICE_REPORT_MAX_FLOOD_RETRIES {
            assert!(matches!(outcome, VoiceFailureOutcome::FloodBackoff { .. }));
        } else {
            assert_eq!(
                outcome,
                VoiceFailureOutcome::GiveUp {
                    notify_ui: true,
                    retries: VOICE_REPORT_MAX_FLOOD_RETRIES,
                }
            );
        }
    }
    assert!(state.unconfirmed);
    assert!(!state.trailing_scheduled);
    // 非 524 错误在同一失败串内不重复弹通知。
    assert_eq!(
        state.record_failure(false, t_retry),
        VoiceFailureOutcome::GiveUp {
            notify_ui: false,
            retries: VOICE_REPORT_MAX_FLOOD_RETRIES,
        }
    );

    // 下一次用户操作清除 unconfirmed 并允许重新调度。
    let t_next = t_retry + Duration::from_secs(20);
    state.mark_dirty(DIRTY_AWAY, t_next);
    assert!(!state.unconfirmed);
    assert_eq!(
        state.record_failure(false, t_next),
        VoiceFailureOutcome::GiveUp {
            notify_ui: true,
            retries: 0,
        }
    );
}

#[test]
fn voice_report_state_resolve_self_flags_respects_dirty_bits_and_server_updates() {
    let mut state = VoiceReportState::new();
    let t0 = ReportInstant::now();
    let local_muted = VoiceFlagsSnapshot {
        input_muted: true,
        output_muted: false,
        away: false,
        away_message: String::new(),
        ..VoiceFlagsSnapshot::default()
    };
    state.mark_dirty(DIRTY_INPUT_MUTED, t0);
    assert!(state.try_begin(VoiceReportMode::Leading, t0).is_some());
    state.mark_dirty(DIRTY_INPUT_MUTED, t0 + Duration::from_millis(50));
    assert!(matches!(
        state.try_begin(VoiceReportMode::Leading, t0 + Duration::from_millis(50)),
        Some(VoiceReportDecision::ScheduleTrailing { .. })
    ));

    // 尾随调度仍在挂起时，旧回显不能覆盖本地 dirty 字段，但可更新非 dirty 的 away 字段。
    let resolved_pending = state.resolve_self_flags(
        &VoiceFlagsSnapshot::default(),
        Some(true),
        Some(false),
        Some(true),
        None,
    );
    assert!(!resolved_pending.input_muted);
    assert!(resolved_pending.away);
    assert_ne!(state.dirty_mask & DIRTY_INPUT_MUTED, 0);

    // 尾随定时触发并上报成功后，dirty 位清除。
    assert!(
        state
            .try_begin(
                VoiceReportMode::Timer { seq: 1 },
                t0 + VOICE_REPORT_BASE_WINDOW
            )
            .is_some()
    );
    state.record_success(local_muted.clone(), &local_muted);
    assert_eq!(state.dirty_mask, 0);
    let settled =
        state.resolve_self_flags(&local_muted, Some(true), Some(false), Some(false), None);
    assert_eq!(settled, local_muted);
}

struct RecordingClientUpdateMiddleware {
    calls: Arc<std::sync::Mutex<Vec<String>>>,
    next_result: Arc<std::sync::Mutex<VecDeque<Result<(), tsclient_rs::Error>>>>,
}

impl tsclient_rs::LineMiddleware for RecordingClientUpdateMiddleware {
    fn wrap(&self, _: tsclient_rs::LineSender) -> tsclient_rs::LineSender {
        let calls = Arc::clone(&self.calls);
        let next_result = Arc::clone(&self.next_result);
        Arc::new(
            move |line: tsclient_rs::CommandLine, _opts: tsclient_rs::LineOptions| {
                let calls = Arc::clone(&calls);
                let next_result = Arc::clone(&next_result);
                Box::pin(async move {
                    if line.text.starts_with("clientupdate") {
                        calls.lock().unwrap().push(line.text);
                        return match next_result.lock().unwrap().pop_front() {
                            Some(Ok(())) | None => Ok(Vec::new()),
                            Some(Err(err)) => Err(err),
                        };
                    }
                    Ok(Vec::new())
                })
            },
        )
    }
}

#[tokio::test]
async fn rapid_mute_toggles_coalesce_client_update_calls_and_keep_local_voice_instant() {
    tokio::task::LocalSet::new()
        .run_until(async {
            let calls = Arc::new(std::sync::Mutex::new(Vec::new()));
            let client = connected_test_client(
                "test",
                tsclient_rs::ClientOptions {
                    line_middleware: vec![Box::new(RecordingClientUpdateMiddleware {
                        calls: Arc::clone(&calls),
                        next_result: Arc::new(std::sync::Mutex::new(VecDeque::new())),
                    })],
                    ..Default::default()
                },
            )
            .await;

            let mut actor = audio_actor();
            actor.self_client_id = Some(1);
            actor.client = Some(Arc::new(client));
            let mut events = actor.events.subscribe();

            let mut voice_events = Vec::new();
            for i in 0..10 {
                actor.apply_muted(i % 2 == 0).unwrap();
                actor.request_state_update().await;
                while let Ok(ev) = events.try_recv() {
                    if let SessionEvent::Voice(v) = ev {
                        voice_events.push(v.muted);
                    }
                }
            }

            // 本地 Voice 事件 10 次切换均有即时输出，但期间仅发了 1 次 Leading clientupdate。
            assert_eq!(voice_events.len(), 10);
            assert!(!actor.voice_state.muted);
            assert_eq!(calls.lock().unwrap().len(), 1);
            assert!(calls.lock().unwrap()[0].contains("client_input_muted=1"));

            // 到达基础窗口末后，尾随合并再发 1 次最终状态（共计 2 次）。
            let signal = tokio::time::timeout(Duration::from_secs(2), actor.signal_rx.recv())
                .await
                .expect("trailing report timer")
                .expect("trailing report signal");
            actor.handle_signal(signal).await;

            let recorded = calls.lock().unwrap().clone();
            assert_eq!(recorded.len(), 2);
            assert!(recorded[1].contains("client_input_muted=0"));
        })
        .await;
}

#[tokio::test]
async fn flood_524_triggers_backoff_without_warn_and_non_524_notifies_once() {
    tokio::task::LocalSet::new()
        .run_until(async {
            let calls = Arc::new(std::sync::Mutex::new(Vec::new()));
            let results = Arc::new(std::sync::Mutex::new(VecDeque::from([
                Err(tsclient_rs::Error::ServerError {
                    code: 524,
                    server_message: "client is flooding".into(),
                    extra_message: None,
                    failed_permission_id: None,
                    failed_permission: None,
                }),
                Err(tsclient_rs::Error::ServerError {
                    code: 0,
                    server_message: "ok".into(),
                    extra_message: None,
                    failed_permission_id: None,
                    failed_permission: None,
                }),
                Err(tsclient_rs::Error::ServerError {
                    code: 2568,
                    server_message: "insufficient client permissions".into(),
                    extra_message: None,
                    failed_permission_id: None,
                    failed_permission: None,
                }),
            ])));
            let client = connected_test_client(
                "test",
                tsclient_rs::ClientOptions {
                    line_middleware: vec![Box::new(RecordingClientUpdateMiddleware {
                        calls: Arc::clone(&calls),
                        next_result: results,
                    })],
                    ..Default::default()
                },
            )
            .await;

            let mut actor = audio_actor();
            actor.self_client_id = Some(1);
            actor.client = Some(Arc::new(client));
            let mut events = actor.events.subscribe();

            actor.apply_muted(true).unwrap();
            actor.request_state_update().await;

            // 524 进入退避（debug 日志直通 tracing 而不入广播通道），不发 warn 或 Failed 弹窗。
            assert_eq!(actor.voice_report.flood_retries, 1);
            assert_eq!(actor.voice_report.window, Duration::from_millis(1200));
            assert!(actor.voice_report.trailing_scheduled);
            let first_round: Vec<SessionEvent> =
                std::iter::from_fn(|| events.try_recv().ok()).collect();
            assert!(!first_round.iter().any(|ev| matches!(
                ev,
                SessionEvent::Log { level, .. } if level == "warn"
            ) || matches!(ev, SessionEvent::Failed { .. })));

            // 1200ms 退避后重试成功，基础窗口恢复为 600ms。
            let signal = tokio::time::timeout(Duration::from_secs(3), actor.signal_rx.recv())
                .await
                .expect("backoff timer")
                .expect("backoff signal");
            actor.handle_signal(signal).await;
            assert_eq!(actor.voice_report.window, VOICE_REPORT_BASE_WINDOW);
            assert_eq!(calls.lock().unwrap().len(), 2);

            // 模拟冷却窗口已过后新操作遇非 524 错误：停重试、记 warn、触发一次 Failed 提示，本地仍保持状态。
            actor.voice_report.last_attempt = Some(ReportInstant::now() - VOICE_REPORT_BASE_WINDOW);
            actor.apply_away(true);
            actor.request_state_update().await;
            assert!(actor.voice_state.away);
            assert!(actor.voice_report.unconfirmed);

            let second_round: Vec<SessionEvent> =
                std::iter::from_fn(|| events.try_recv().ok()).collect();
            assert!(second_round.iter().any(|ev| matches!(
                ev,
                SessionEvent::Log { level, .. } if level == "warn"
            )));
            assert_eq!(
                second_round
                    .iter()
                    .filter(|ev| matches!(ev, SessionEvent::Failed { .. }))
                    .count(),
                1
            );
        })
        .await;
}

#[test]
fn device_fallback_resets_actor_device_and_emits_event() {
    let mut actor = audio_actor();
    actor.input_device = Some("aaudio:10".into());
    actor.output_device = Some("aaudio:20".into());
    let mut events = actor.events.subscribe();

    actor.handle_audio(AudioEvent::DeviceFallback {
        stage: AudioStage::Playback,
    });
    assert_eq!(actor.output_device, None);
    assert_eq!(actor.input_device.as_deref(), Some("aaudio:10"));
    assert!(matches!(
        events.try_recv(),
        Ok(SessionEvent::AudioDevicesReset {
            input: false,
            output: true
        })
    ));
}

#[test]
fn denied_mic_permission_keeps_muted_and_clears_capture_state() {
    let mut actor = audio_actor();
    actor.voice_state.input_ready = true;
    actor.set_mic_permitted(false).unwrap();
    assert!(!actor.mic_permitted);
    assert!(!actor.capture_active);
    assert!(!actor.voice_state.input_ready);

    // 无麦克风权限时不能解静音。
    actor.apply_muted(false).unwrap();
    assert!(actor.voice_state.muted);

    // 授予权限后允许解静音。
    actor.set_mic_permitted(true).unwrap();
    actor.apply_muted(false).unwrap();
    assert!(!actor.voice_state.muted);
}

#[tokio::test]
async fn audio_settings_vad_parameters_reach_voice_engine() {
    tokio::task::LocalSet::new()
        .run_until(async {
            let mut actor = audio_actor();
            // 默认取 AudioSettings::default()（0.015, 15, noise_suppression=true）。
            assert_eq!(actor.voice.vad_config().unwrap(), (0.015, 15));
            assert!(actor.voice.noise_suppression().unwrap());

            let custom = AudioSettings {
                vad_threshold: 0.045,
                vad_hangover_frames: 6,
                noise_suppression: false,
                ..AudioSettings::default()
            };
            assert!(
                actor
                    .handle(SessionCommand::SyncAudioSettings(custom))
                    .await
            );
            assert_eq!(actor.voice.vad_config().unwrap(), (0.045, 6));
            assert!(!actor.voice.noise_suppression().unwrap());
        })
        .await;
}

#[test]
fn voice_tx_gate_allows_closing_tail_on_ptt_release_and_blocks_audio_immediately_on_mute() {
    // 1. PTT 松开后仍放行受限的收尾淡出帧与 1 个 0 字节 EOS 尾包，随后彻底关闭门控。
    let mut actor = audio_actor();
    actor.set_ptt_mode(true).unwrap();
    actor.set_ptt_active(true).unwrap();
    let start_ts = actor.audio_since;
    assert!(actor.voice_tx_gate.borrow_mut().dispatch_outbound(
        VOICE_CODEC,
        vec![1, 2],
        start_ts,
        Instant::now(),
    ));

    actor.set_ptt_active(false).unwrap();
    for idx in 0..MAX_CLOSING_TAIL_FRAMES {
        assert!(actor.voice_tx_gate.borrow_mut().dispatch_outbound(
            VOICE_CODEC,
            vec![idx, idx + 1],
            start_ts,
            Instant::now(),
        ));
    }
    assert!(!actor.voice_tx_gate.borrow_mut().dispatch_outbound(
        VOICE_CODEC,
        vec![99, 100],
        start_ts,
        Instant::now(),
    ));
    assert!(actor.voice_tx_gate.borrow_mut().dispatch_outbound(
        VOICE_CODEC,
        vec![],
        Instant::now(),
        Instant::now(),
    ));
    assert!(!actor.voice_tx_gate.borrow_mut().dispatch_outbound(
        VOICE_CODEC,
        vec![],
        Instant::now(),
        Instant::now(),
    ));

    // 2. 静音或聋听切换后立即拒绝所有非空音频包，仅放行 1 个 EOS 包，不放行重复 EOS 或后续语音。
    for use_deafen in [false, true] {
        let mut mute_actor = audio_actor();
        let mute_start = mute_actor.audio_since;
        assert!(mute_actor.voice_tx_gate.borrow_mut().dispatch_outbound(
            VOICE_CODEC,
            vec![1, 2],
            mute_start,
            Instant::now(),
        ));
        if use_deafen {
            mute_actor.apply_deafened(true).unwrap();
        } else {
            mute_actor.apply_muted(true).unwrap();
        }
        assert!(!mute_actor.voice_tx_gate.borrow_mut().dispatch_outbound(
            VOICE_CODEC,
            vec![3, 4],
            mute_start,
            Instant::now(),
        ));
        assert!(mute_actor.voice_tx_gate.borrow_mut().dispatch_outbound(
            VOICE_CODEC,
            vec![],
            mute_start,
            Instant::now(),
        ));
        assert!(!mute_actor.voice_tx_gate.borrow_mut().dispatch_outbound(
            VOICE_CODEC,
            vec![],
            mute_start,
            Instant::now(),
        ));
        assert!(!mute_actor.voice_tx_gate.borrow_mut().dispatch_outbound(
            VOICE_CODEC,
            vec![5, 6],
            Instant::now(),
            Instant::now(),
        ));
    }
}

#[test]
fn voice_tx_gate_preserves_closing_tail_across_reopen_and_rejects_stale_eos_in_new_talkspurt() {
    let mut actor = audio_actor();
    actor.set_ptt_mode(true).unwrap();
    actor.set_ptt_active(true).unwrap();
    let first_ts = Instant::now() - Duration::from_millis(10);
    actor.audio_since = first_ts;
    actor.sync_voice_gate();
    assert!(actor.voice_tx_gate.borrow_mut().dispatch_outbound(
        VOICE_CODEC,
        vec![1, 2],
        first_ts,
        Instant::now(),
    ));

    // 结束第一段发言后立刻再次按下 PTT（新一段在旧尾包尚未派发前打开）。
    actor.set_ptt_active(false).unwrap();
    actor.set_ptt_active(true).unwrap();
    let second_ts = actor.audio_since;
    let first_tail_ts = first_ts + Duration::from_millis(2);
    assert!(first_tail_ts >= first_ts && first_tail_ts < second_ts);

    // 先到达的第一段收尾帧与 EOS 仍应被正常放行，不破坏淡出与结束标记。
    assert!(actor.voice_tx_gate.borrow_mut().dispatch_outbound(
        VOICE_CODEC,
        vec![3, 4],
        first_tail_ts,
        Instant::now(),
    ));
    assert!(actor.voice_tx_gate.borrow_mut().dispatch_outbound(
        VOICE_CODEC,
        vec![],
        first_tail_ts,
        Instant::now(),
    ));

    // 新一段开始发包后，任何迟到的旧段过期 EOS 不得打断新一段发言。
    assert!(actor.voice_tx_gate.borrow_mut().dispatch_outbound(
        VOICE_CODEC,
        vec![5, 6],
        second_ts,
        Instant::now(),
    ));
    assert!(!actor.voice_tx_gate.borrow_mut().dispatch_outbound(
        VOICE_CODEC,
        vec![],
        first_tail_ts,
        Instant::now(),
    ));
    // 新一段自己的 EOS 仍可正常放行。
    assert!(actor.voice_tx_gate.borrow_mut().dispatch_outbound(
        VOICE_CODEC,
        vec![],
        second_ts,
        Instant::now(),
    ));
}

#[test]
fn voice_tx_gate_preserves_old_codec_tail_and_eos_across_repeated_syncs() {
    use audio::format::MUSIC_CODEC;

    let mut actor = audio_actor();
    actor.audio_enabled = true;
    let old_ts = actor.audio_since;
    assert!(actor.voice_tx_gate.borrow_mut().dispatch_outbound(
        VOICE_CODEC,
        vec![1, 2],
        old_ts,
        Instant::now(),
    ));

    actor.apply_channel_codec(Some(MUSIC_CODEC), Some(10));
    // 模拟伴随的状态/快照再次触发同步门控。
    actor.sync_voice_gate();
    actor.emit_voice_state();

    // 旧编码尾帧与旧编码 EOS 仍可发出，不被后续同步覆盖为 MUSIC_CODEC。
    assert!(actor.voice_tx_gate.borrow_mut().dispatch_outbound(
        VOICE_CODEC,
        vec![3, 4],
        old_ts,
        Instant::now(),
    ));
    assert!(actor.voice_tx_gate.borrow_mut().dispatch_outbound(
        VOICE_CODEC,
        vec![],
        old_ts,
        Instant::now(),
    ));
    // 新编码音频包正常通过。
    assert!(actor.voice_tx_gate.borrow_mut().dispatch_outbound(
        MUSIC_CODEC,
        vec![7, 8],
        actor.audio_since,
        Instant::now(),
    ));
}

#[test]
fn set_ptt_active_updates_audio_since_and_gate_before_capture_command() {
    let mut actor = audio_actor();
    actor.audio_enabled = true;
    actor.set_ptt_mode(true).unwrap();
    let stale_ts = actor.audio_since - Duration::from_millis(5);

    actor.set_ptt_active(true).unwrap();
    assert!(actor.voice_state.ptt_active);
    assert!(actor.voice_tx_gate.borrow().ptt_active);
    assert_eq!(actor.voice_tx_gate.borrow().audio_since, actor.audio_since);
    assert!(!actor.voice_tx_gate.borrow_mut().dispatch_outbound(
        VOICE_CODEC,
        vec![1, 2],
        stale_ts,
        Instant::now(),
    ));
    assert!(actor.voice_tx_gate.borrow_mut().dispatch_outbound(
        VOICE_CODEC,
        vec![1, 2],
        actor.audio_since,
        Instant::now(),
    ));
}

fn sample_client(id: i32, uid: &str, channel_id: u64) -> ClientView {
    ClientView {
        id,
        nickname: format!("User-{id}"),
        uid: uid.into(),
        channel_id,
        ..ClientView::default()
    }
}

#[tokio::test]
async fn resolve_self_flags_and_client_events_maintain_authoritative_state() {
    let mut report = VoiceReportState::new();
    report.mark_dirty(DIRTY_ALL, ReportInstant::now());
    let local = VoiceFlagsSnapshot {
        input_muted: true,
        output_muted: true,
        away: true,
        away_message: String::new(),
        ..VoiceFlagsSnapshot::default()
    };
    let lagged = report.resolve_self_flags(&local, Some(false), Some(false), Some(false), None);
    assert_eq!(lagged, local);
    assert_eq!(report.dirty_mask, DIRTY_ALL);

    let confirmed = report.resolve_self_flags(&local, Some(true), Some(true), Some(true), None);
    assert_eq!(confirmed, local);
    assert_eq!(report.dirty_mask, 0);

    let server_cleared_away =
        report.resolve_self_flags(&local, Some(false), Some(false), Some(false), None);
    assert!(server_cleared_away.input_muted);
    assert!(server_cleared_away.output_muted);
    assert!(!server_cleared_away.away);

    let mut actor = audio_actor();
    let mut events = actor.events.subscribe();
    actor.connection_epoch = 4;
    actor.self_client_id = Some(1);
    actor.self_channel_id = 5;
    actor.voice_state.muted = true;
    actor.voice_state.away = true;
    actor
        .voice_report
        .mark_dirty(DIRTY_INPUT_MUTED | DIRTY_AWAY, ReportInstant::now());

    let mut self_row = sample_client(1, "self-uid", 5);
    self_row.input_muted = Some(false);
    self_row.away = Some(false);
    actor.apply_self_voice_flags_to_row(&mut self_row);
    assert_eq!(self_row.input_muted, Some(true));
    assert_eq!(self_row.output_muted, Some(false));
    assert_eq!(self_row.away, Some(true));

    let mut peer_bot = sample_client(2, "bot-uid", 5);
    peer_bot.input_muted = Some(true);
    peer_bot.client_type = ClientType::Bot;
    peer_bot.app_name = Some("MusicBot".into());
    peer_bot.bot_command_prefix = Some("!".into());
    peer_bot.capabilities = vec!["chat:slash_commands".into()];
    actor.directory.upsert_client(peer_bot);

    actor
        .handle_signal(SessionSignal::ClientMoved {
            epoch: 4,
            id: 2,
            channel_id: 9,
        })
        .await;
    let moved = events.try_recv().unwrap();
    match moved {
        SessionEvent::ClientMoved(client) => {
            assert_eq!(client.id, 2);
            assert_eq!(client.channel_id, 9);
            assert_eq!(client.input_muted, Some(true));
            assert_eq!(client.client_type, ClientType::Bot);
            assert_eq!(client.app_name.as_deref(), Some("MusicBot"));
            assert_eq!(client.bot_command_prefix.as_deref(), Some("!"));
            assert_eq!(client.capabilities, vec!["chat:slash_commands"]);
        }
        other => panic!("expected ClientMoved, got {other:?}"),
    }

    let mut streamer = sample_client(9, "uid-9", 5);
    streamer.is_streaming = true;
    actor
        .handle_signal(SessionSignal::ClientJoined {
            epoch: 4,
            client: Box::new(streamer),
            avatar_hash: None,
        })
        .await;
    assert!(matches!(
        events.try_recv().unwrap(),
        SessionEvent::ClientJoined(c) if c.id == 9 && c.is_streaming
    ));

    let stale_join = sample_client(9, "uid-9", 5);
    actor
        .handle_signal(SessionSignal::ClientJoined {
            epoch: 4,
            client: Box::new(stale_join),
            avatar_hash: None,
        })
        .await;
    assert!(matches!(
        events.try_recv().unwrap(),
        SessionEvent::ClientJoined(c) if c.id == 9 && c.is_streaming
    ));

    actor
        .handle_signal(SessionSignal::ClientLeft {
            epoch: 4,
            id: 9,
            previous_is_server_query: None,
        })
        .await;
    assert!(matches!(
        events.try_recv().unwrap(),
        SessionEvent::ClientLeft { id: 9 }
    ));
    let rejoin = sample_client(9, "uid-9", 5);
    actor
        .handle_signal(SessionSignal::ClientJoined {
            epoch: 4,
            client: Box::new(rejoin),
            avatar_hash: None,
        })
        .await;
    assert!(matches!(
        events.try_recv().unwrap(),
        SessionEvent::ClientJoined(c) if c.id == 9 && !c.is_streaming
    ));
}

async fn recording_client(calls: &Arc<std::sync::Mutex<Vec<String>>>) -> Client {
    connected_test_client(
        "test",
        tsclient_rs::ClientOptions {
            line_middleware: vec![Box::new(RecordingClientUpdateMiddleware {
                calls: Arc::clone(calls),
                next_result: Arc::new(std::sync::Mutex::new(VecDeque::new())),
            })],
            ..Default::default()
        },
    )
    .await
}

async fn send_mic_test(actor: &mut Actor, enabled: bool, away_message: &str) {
    // 跳过节流窗口，让每次切换都立即上报。
    actor.voice_report.last_attempt = Some(ReportInstant::now() - VOICE_REPORT_BASE_WINDOW);
    let (reply, result) = oneshot::channel();
    assert!(
        actor
            .handle(SessionCommand::SetMicTest {
                enabled,
                away_message: Some(away_message.into()),
                reply,
            })
            .await
    );
    result.await.unwrap().unwrap();
}

fn self_updates(
    events: &mut broadcast::Receiver<SessionEvent>,
) -> Vec<(Option<bool>, Option<String>)> {
    std::iter::from_fn(|| events.try_recv().ok())
        .filter_map(|event| match event {
            SessionEvent::ClientUpdated(client) if client.id == 1 => {
                Some((client.away, client.away_message))
            }
            _ => None,
        })
        .collect()
}

#[tokio::test]
async fn offline_mic_test_publishes_levels_and_follows_connection_without_auto_stop() {
    let (events, _) = broadcast::channel(64);
    let (commands, _) = mpsc::unbounded_channel();
    let (_, audio) = mpsc::channel(16);
    let voice = VoiceEngine::spawn(|_| {}, |_| {}).unwrap();
    let (levels, level_rx, levels_active) = crate::events::level_channel();
    let publisher = levels.clone();
    let mut subscription =
        crate::events::SessionSubscription::new(events.subscribe(), level_rx, levels_active);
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
    let test_reading = |mic: f32| audio::level::LevelReading {
        connection_epoch: crate::events::MIC_TEST_LEVEL_EPOCH,
        mic,
        received: 0.0,
    };

    // 未连接也未测试时，测试代次的电平不会被采纳。
    publisher.publish(test_reading(0.9));
    assert!(
        !actor
            .set_mic_test(true, Some("Testing microphone".into()))
            .unwrap()
    );
    assert!(actor.voice_state.testing_mic);
    assert!(!actor.voice_state.away);
    assert_eq!(
        actor.level_scope(),
        Some(crate::events::MIC_TEST_LEVEL_EPOCH)
    );
    loop {
        match subscription.recv().await.unwrap() {
            SessionEvent::Voice(voice) => {
                assert!(voice.testing_mic);
                break;
            }
            SessionEvent::SelfSpeaking { speaking: false } => {}
            other => panic!("unexpected event before voice state: {other:?}"),
        }
    }
    publisher.publish(test_reading(0.6));
    assert!(matches!(
        subscription.recv().await.unwrap(),
        SessionEvent::Levels { mic, .. } if mic == 0.6
    ));

    // 测试中连上服务器：对外声明离开并带测试文案；断开后测试继续，离开恢复为手动意图。
    let calls = Arc::new(std::sync::Mutex::new(Vec::new()));
    actor.client = Some(Arc::new(recording_client(&calls).await));
    actor.self_client_id = Some(1);
    actor.set_state(SessionState::Connected {
        client_id: 1,
        channel_id: 5,
        screen_share_supported: false,
    });
    assert!(actor.voice_state.away);
    assert_eq!(actor.local_voice_flags().away_message, "Testing microphone");
    assert_eq!(actor.level_scope(), Some(actor.connection_epoch));

    actor.client = None;
    actor.self_client_id = None;
    actor.set_state(SessionState::Disconnected);
    assert!(actor.voice_state.testing_mic);
    assert!(!actor.voice_state.away);
    assert_eq!(actor.local_voice_flags().away_message, "");
    assert_eq!(
        actor.level_scope(),
        Some(crate::events::MIC_TEST_LEVEL_EPOCH)
    );

    // 停止测试且未连接：电平代次归零，迟到的测试电平被丢弃。
    assert!(!actor.set_mic_test(false, None).unwrap());
    assert!(!actor.voice_state.testing_mic);
    assert_eq!(actor.level_scope(), None);
    publisher.publish(test_reading(0.8));
    let mut stopped = false;
    while let Ok(Ok(event)) =
        tokio::time::timeout(Duration::from_millis(50), subscription.recv()).await
    {
        match event {
            SessionEvent::Voice(voice) if !voice.testing_mic => stopped = true,
            SessionEvent::Levels { mic, .. } => {
                assert!(
                    !stopped,
                    "levels must stop after the offline test ends, got {mic}"
                )
            }
            _ => {}
        }
    }
    assert!(stopped);
}

#[tokio::test]
async fn teardown_stops_mic_test() {
    let mut actor = audio_actor();
    actor.state = SessionState::Disconnected;
    actor
        .set_mic_test(true, Some("Testing microphone".into()))
        .unwrap();
    actor.teardown().await;
    assert!(!actor.voice_state.testing_mic);
    assert_eq!(actor.level_scope(), None);
}

#[tokio::test]
async fn connected_mic_test_closes_uplink_reports_away_message_and_restores() {
    tokio::task::LocalSet::new()
        .run_until(async {
            let calls = Arc::new(std::sync::Mutex::new(Vec::new()));
            let mut actor = audio_actor();
            actor.audio_enabled = true;
            actor.self_client_id = Some(1);
            actor.client = Some(Arc::new(recording_client(&calls).await));
            actor
                .directory
                .upsert_client(sample_client(1, "self-uid", 5));
            actor.sync_voice_gate();
            let mut events = actor.events.subscribe();

            // 开启前正在自由发言。
            let talkspurt = actor.audio_since;
            assert!(actor.voice_tx_gate.borrow_mut().dispatch_outbound(
                VOICE_CODEC,
                vec![1, 2],
                talkspurt,
                Instant::now(),
            ));

            send_mic_test(&mut actor, true, "Mic test").await;
            assert!(actor.voice_state.testing_mic);
            assert!(actor.voice_state.away);
            assert!(actor.voice.loopback_test().unwrap());

            // 收尾段放行淡出尾帧与单个 EOS，随后彻底阻断上行。
            assert!(actor.voice_tx_gate.borrow_mut().dispatch_outbound(
                VOICE_CODEC,
                vec![3, 4],
                talkspurt,
                Instant::now(),
            ));
            assert!(actor.voice_tx_gate.borrow_mut().dispatch_outbound(
                VOICE_CODEC,
                vec![],
                talkspurt,
                Instant::now(),
            ));
            assert!(!actor.voice_tx_gate.borrow_mut().dispatch_outbound(
                VOICE_CODEC,
                vec![],
                talkspurt,
                Instant::now(),
            ));
            assert!(!actor.voice_tx_gate.borrow_mut().dispatch_outbound(
                VOICE_CODEC,
                vec![5, 6],
                Instant::now(),
                Instant::now(),
            ));
            actor.handle_audio(AudioEvent::SelfSpeaking { speaking: true });

            let recorded = calls.lock().unwrap().clone();
            assert_eq!(recorded.len(), 1);
            assert!(recorded[0].contains("client_away=1"), "{}", recorded[0]);
            assert!(
                recorded[0].contains(r"client_away_message=Mic\stest"),
                "{}",
                recorded[0]
            );
            let updates = self_updates(&mut events);
            assert!(updates.contains(&(Some(true), Some("Mic test".into()))));

            // 测试中切换语言，离开文案随之更新。
            send_mic_test(&mut actor, true, "Testing microphone").await;
            let recorded = calls.lock().unwrap().clone();
            assert_eq!(recorded.len(), 2);
            assert!(
                recorded[1].contains(r"client_away_message=Testing\smicrophone"),
                "{}",
                recorded[1]
            );
            assert!(
                self_updates(&mut events)
                    .contains(&(Some(true), Some("Testing microphone".into())))
            );

            // 停止测试：恢复手动离开意图并清空服务器与本地缓存的离开文案。
            send_mic_test(&mut actor, false, "Testing microphone").await;
            assert!(!actor.voice_state.testing_mic);
            assert!(!actor.voice_state.away);
            assert!(!actor.voice.loopback_test().unwrap());
            let recorded = calls.lock().unwrap().clone();
            assert_eq!(recorded.len(), 3);
            assert!(recorded[2].contains("client_away=0"), "{}", recorded[2]);
            assert!(
                recorded[2]
                    .split(' ')
                    .any(|param| param == "client_away_message="),
                "{}",
                recorded[2]
            );
            assert!(self_updates(&mut events).contains(&(Some(false), Some(String::new()))));
            let row = actor.directory.known_client_row(1).unwrap();
            assert_eq!(row.away, Some(false));
            assert_eq!(row.away_message.as_deref(), Some(""));

            // 服务器回显取消离开而未带文案时，自身成员行同样不残留测试文案。
            actor
                .handle_signal(SessionSignal::ClientUpdated {
                    epoch: actor.connection_epoch,
                    event: Box::new(tsclient_rs::ClientUpdatedEvent {
                        id: 1,
                        changes: tsclient_rs::ClientChanges {
                            away: tsclient_rs::Patch::Set(false),
                            ..Default::default()
                        },
                        invoker_id: 0,
                        invoker_name: String::new(),
                        invoker_uid: String::new(),
                    }),
                })
                .await;
            assert!(self_updates(&mut events).contains(&(Some(false), Some(String::new()))));
            let row = actor.directory.known_client_row(1).unwrap();
            assert_eq!(row.away, Some(false));
            assert_eq!(row.away_message.as_deref(), Some(""));

            // 上行门控按会话原状态恢复，测试前排队的旧包不会补发。
            assert!(!actor.voice_tx_gate.borrow_mut().dispatch_outbound(
                VOICE_CODEC,
                vec![7, 8],
                talkspurt,
                Instant::now(),
            ));
            assert!(actor.voice_tx_gate.borrow_mut().dispatch_outbound(
                VOICE_CODEC,
                vec![7, 8],
                actor.audio_since,
                Instant::now(),
            ));
        })
        .await;
}

#[test]
fn mic_test_keeps_manual_away_and_restores_it_on_stop() {
    let mut actor = audio_actor();
    actor.client = Some(Arc::new(
        Client::new(
            tsclient_rs::generate_identity_sync(0).unwrap(),
            "127.0.0.1:9987".into(),
            "test".into(),
            tsclient_rs::ClientOptions::default(),
        )
        .unwrap(),
    ));
    actor.apply_away(true);
    assert!(
        actor
            .set_mic_test(true, Some("Testing microphone".into()))
            .unwrap()
    );
    assert!(actor.voice_state.away);
    // 测试期间操作者取消离开：对外仍是离开，停止后按最新意图恢复。
    actor.apply_away(false);
    assert!(actor.voice_state.away);
    assert!(actor.set_mic_test(false, None).unwrap());
    assert!(!actor.voice_state.away);
    assert_eq!(actor.local_voice_flags().away_message, "");

    actor.apply_away(true);
    actor.set_mic_test(true, None).unwrap();
    actor.set_mic_test(false, None).unwrap();
    assert!(actor.voice_state.away);
}

#[test]
fn offline_mic_test_forwards_device_selection_and_reconcile_to_voice_engine() {
    let mut actor = audio_actor();
    actor.state = SessionState::Disconnected;
    actor.self_channel_id = 0;
    actor.capture_active = false;
    actor.audio_enabled = true;

    // 未连接且未测试时只更新持久化内存字段，不下发给空闲引擎。
    actor
        .set_audio_devices(Some("mic-idle".into()), Some("out-idle".into()))
        .unwrap();
    assert_eq!(actor.voice.input_device().unwrap(), None);
    assert_eq!(actor.voice.output_device().unwrap(), None);

    // 未连接但处于测试麦克风期间，切换与校准输入输出设备立即转发给引擎。
    actor.voice_state.testing_mic = true;
    actor
        .set_audio_devices(Some("mic-live".into()), Some("out-live".into()))
        .unwrap();
    let selected_in = actor.voice.input_device().unwrap();
    let selected_out = actor.voice.output_device().unwrap();
    assert_eq!(selected_in.as_deref(), Some("mic-live"));
    assert_eq!(selected_out.as_deref(), Some("out-live"));

    actor.reconcile_audio_devices(&[], &[]);
    assert_eq!(actor.input_device, None);
    assert_eq!(actor.output_device, None);
    assert_eq!(actor.voice.input_device().unwrap(), None);
    assert_eq!(actor.voice.output_device().unwrap(), None);
}

#[test]
fn audio_device_persistence_restores_on_restart_and_reconciles_missing_devices() {
    let _guard = crate::settings::manager::TEST_SETTINGS_LOCK.blocking_lock();
    let dir =
        std::env::temp_dir().join(format!("flspeak-audio-persist-{:x}", rand::random::<u64>()));
    let store_path = dir.join("preferences.json");
    let _ = std::fs::create_dir_all(&dir);

    SettingsManager::init(store_path.clone()).unwrap();

    let make_actor = |path: PathBuf| {
        let (events, _) = broadcast::channel(64);
        let (commands, cmd_rx) = mpsc::unbounded_channel();
        let (_audio_tx, audio_rx) = mpsc::channel(16);
        let voice = VoiceEngine::spawn(|_| {}, |_| {}).unwrap();
        let (levels, _, _) = crate::events::level_channel();
        let actor = Actor::new(
            path,
            ServerRegistry::new(),
            events,
            commands,
            SessionAudio {
                voice,
                events: audio_rx,
                levels,
                enabled: false,
            },
        );
        (actor, cmd_rx)
    };

    let (mut actor, _rx1) = make_actor(store_path.clone());
    actor
        .set_audio_devices(Some("mic-1".into()), Some("out-1".into()))
        .unwrap();
    let saved = SettingsManager::with(|s| {
        (
            s.audio.input_device_id.clone(),
            s.audio.output_device_id.clone(),
        )
    })
    .unwrap();
    assert_eq!(saved, (Some("mic-1".into()), Some("out-1".into())));
    drop(actor);

    let (mut restarted, _rx2) = make_actor(store_path.clone());
    assert_eq!(restarted.input_device.as_deref(), Some("mic-1"));
    assert_eq!(restarted.output_device.as_deref(), Some("out-1"));

    let mut events = restarted.events.subscribe();
    let view = restarted.finish_list_audio_devices(
        vec![AudioDeviceView {
            id: "mic-1".into(),
            name: "Studio Mic".into(),
            is_default: true,
        }],
        vec![AudioDeviceView {
            id: "other-out".into(),
            name: "Other Out".into(),
            is_default: true,
        }],
    );
    assert_eq!(view.current_input_id.as_deref(), Some("mic-1"));
    assert_eq!(view.current_output_id, None);
    assert!(matches!(
        events.try_recv().unwrap(),
        SessionEvent::AudioDevicesReset {
            input: false,
            output: true,
        }
    ));
    let reconciled = SettingsManager::with(|s| {
        (
            s.audio.input_device_id.clone(),
            s.audio.output_device_id.clone(),
        )
    })
    .unwrap();
    assert_eq!(reconciled, (Some("mic-1".into()), None));

    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn per_device_mic_gain_tracks_default_device_android_renumbering_and_persists_cleanly() {
    let dir = std::env::temp_dir().join(format!("flspeak-mic-gain-{:x}", rand::random::<u64>()));
    let store_path = dir.join("preferences.json");
    let _ = std::fs::create_dir_all(&dir);

    SettingsManager::init(store_path.clone()).unwrap();

    let make_actor = |path: PathBuf| {
        let (events, _) = broadcast::channel(64);
        let (commands, cmd_rx) = mpsc::unbounded_channel();
        let (_audio_tx, audio_rx) = mpsc::channel(16);
        let voice = VoiceEngine::spawn(|_| {}, |_| {}).unwrap();
        let (levels, _, _) = crate::events::level_channel();
        let actor = Actor::new(
            path,
            ServerRegistry::new(),
            events,
            commands,
            SessionAudio {
                voice,
                events: audio_rx,
                levels,
                enabled: false,
            },
        );
        (actor, cmd_rx)
    };

    let (mut actor, _rx1) = make_actor(store_path.clone());
    // 1. 处于「系统默认」(None) 时，枚举到的默认物理麦克风为内置麦，拖动增益（persist=false）实时作用于引擎但不写盘。
    actor.finish_list_audio_devices_with_keys(
        vec![
            (
                AudioDeviceView {
                    id: "builtin-mic".into(),
                    name: "Built-in Mic".into(),
                    is_default: true,
                },
                "builtin-mic".into(),
            ),
            (
                AudioDeviceView {
                    id: "usb-mic".into(),
                    name: "USB Condenser".into(),
                    is_default: false,
                },
                "usb-mic".into(),
            ),
        ],
        Vec::new(),
    );
    actor.set_mic_gain(6, false).unwrap();
    assert_eq!(actor.voice_state.mic_gain_db, 6);
    assert_eq!(actor.voice.mic_gain_db().unwrap(), 6);
    assert!(
        SettingsManager::with(|s| s.audio.mic_gains.is_empty()).unwrap(),
        "live drag with persist=false must not write to disk yet"
    );

    // 松手持久化（persist=true），随后前端经 update_audio_from_json 切换降噪开关不得覆盖增益表。
    actor.set_mic_gain(8, true).unwrap();
    SettingsManager::update_audio_from_json(r#"{"noiseSuppression":false}"#).unwrap();
    assert_eq!(
        SettingsManager::with(|s| s.audio.mic_gain_for("builtin-mic")).unwrap(),
        8
    );

    // 2. 显式选中内置麦时复用同一物理设备记忆（+8 dB）；切到 USB 电容麦则自动回 0 dB 并可单独记为 -10 dB。
    actor
        .set_audio_devices(Some("builtin-mic".into()), None)
        .unwrap();
    assert_eq!(actor.voice_state.mic_gain_db, 8);

    actor
        .set_audio_devices(Some("usb-mic".into()), None)
        .unwrap();
    assert_eq!(actor.voice_state.mic_gain_db, 0);
    assert_eq!(actor.voice.mic_gain_db().unwrap(), 0);
    actor.set_mic_gain(-10, true).unwrap();
    assert_eq!(actor.voice_state.mic_gain_db, -10);

    // 3. USB 麦拔出触发 DeviceFallback 回退至系统默认（内置麦）：立即切回内置麦的 +8 dB，且保留 USB 麦记忆。
    actor.handle_audio(AudioEvent::DeviceFallback {
        stage: AudioStage::Capture,
    });
    assert_eq!(actor.input_device, None);
    assert_eq!(actor.voice_state.mic_gain_db, 8);
    assert_eq!(actor.voice.mic_gain_db().unwrap(), 8);

    // 4. Android 蓝牙耳麦以 `aaudio:14` 接入并设 +14 dB，重连后变为 `aaudio:27` 但稳定指纹相同，记忆自动命中。
    let bt_key = "android:bluetooth:headset:AA:BB:CC:AirPods".to_string();
    actor.handle_audio(AudioEvent::CaptureDeviceChanged {
        stable_key: Some(bt_key.clone()),
    });
    assert_eq!(actor.voice_state.mic_gain_db, 0);
    actor.set_mic_gain(14, true).unwrap();
    drop(actor);

    let (mut restarted, _rx2) = make_actor(store_path);
    restarted.finish_list_audio_devices_with_keys(
        vec![(
            AudioDeviceView {
                id: "aaudio:27".into(),
                name: "AirPods".into(),
                is_default: true,
            },
            bt_key,
        )],
        Vec::new(),
    );
    assert_eq!(restarted.voice_state.mic_gain_db, 14);
    assert_eq!(restarted.voice.mic_gain_db().unwrap(), 14);

    let _ = std::fs::remove_dir_all(&dir);
}

#[tokio::test]
async fn update_client_reports_local_mute_and_hardware_flags() {
    let calls = Arc::new(std::sync::Mutex::new(Vec::new()));
    let client = connected_test_client(
        "Self",
        tsclient_rs::ClientOptions {
            line_middleware: vec![Box::new(RecordingClientUpdateMiddleware {
                calls: Arc::clone(&calls),
                next_result: Arc::new(std::sync::Mutex::new(VecDeque::new())),
            })],
            ..Default::default()
        },
    )
    .await;

    let mut actor = audio_actor();
    actor.client = Some(Arc::new(client));
    actor.self_client_id = Some(1);
    actor.voice_state.muted = true;
    actor.voice_state.deafened = false;
    actor.voice_state.input_ready = true;
    actor.capture_active = true;
    actor.voice_state.output_ready = false;
    actor.playback_active = false;

    actor.request_state_update().await;

    let recorded = calls.lock().unwrap().clone();
    assert_eq!(recorded.len(), 1);
    assert!(recorded[0].contains("client_input_muted=1"));
    assert!(recorded[0].contains("client_output_muted=0"));
    assert!(recorded[0].contains("client_input_hardware=1"));
    assert!(recorded[0].contains("client_output_hardware=0"));
}

#[test]
fn send_voice_errors_do_not_set_voice_state_message() {
    let mut actor = audio_actor();
    let client = Client::new(
        tsclient_rs::generate_identity_sync(0).unwrap(),
        "127.0.0.1:9987".into(),
        "Self".into(),
        tsclient_rs::ClientOptions::default(),
    )
    .unwrap();
    // Client is disconnected: send_voice returns Err(Error::NotConnected) and must be ignored.
    actor.client = Some(Arc::new(client));
    actor.voice_state.message = None;
    actor.sync_voice_gate();
    let now = Instant::now();
    actor.audio_since = now;
    actor.sync_voice_gate();
    assert!(actor.voice_tx_gate.borrow_mut().dispatch_outbound(
        VOICE_CODEC,
        vec![1, 2, 3, 4],
        now,
        now
    ));
    assert!(actor.voice_state.message.is_none());

    // VoiceFrameTooLarge is logged via tracing::warn! only and never pollutes voice_state.message.
    handle_send_voice_error(tsclient_rs::Error::VoiceFrameTooLarge {
        size: 2048,
        max_size: 487,
    });
    assert!(actor.voice_state.message.is_none());
}

#[tokio::test]
async fn headless_hotkey_gating_respects_connection_ptt_mode_and_unconditional_release() {
    let mut actor = audio_actor();
    actor.state = SessionState::Disconnected;
    actor.voice_state.ptt_mode = true;

    // 1. 断线状态按下按住说话与切换快捷键均不生效。
    actor
        .handle_headless_hotkey(crate::HeadlessHotkeyAction::PushToTalk, true)
        .await;
    assert!(!actor.voice_state.ptt_active);
    actor
        .handle_headless_hotkey(crate::HeadlessHotkeyAction::ToggleMic, true)
        .await;
    actor
        .handle_headless_hotkey(crate::HeadlessHotkeyAction::ToggleSpeaker, true)
        .await;
    actor
        .handle_headless_hotkey(crate::HeadlessHotkeyAction::ToggleAway, true)
        .await;
    actor
        .handle_headless_hotkey(crate::HeadlessHotkeyAction::ToggleVoiceMode, true)
        .await;
    assert!(!actor.voice_state.muted);
    assert!(!actor.voice_state.deafened);
    assert!(!actor.voice_state.away);
    assert!(actor.voice_state.ptt_mode);

    // 2. 已连接但未开启按住说话模式时，按住说话按下无效；切换语音模式在 pressed=true 时切换。
    actor.state = SessionState::Connected {
        client_id: 1,
        channel_id: 5,
        screen_share_supported: false,
    };
    actor.voice_state.ptt_mode = false;
    actor
        .handle_headless_hotkey(crate::HeadlessHotkeyAction::PushToTalk, true)
        .await;
    assert!(!actor.voice_state.ptt_active);
    actor
        .handle_headless_hotkey(crate::HeadlessHotkeyAction::ToggleVoiceMode, false)
        .await;
    assert!(!actor.voice_state.ptt_mode);
    actor
        .handle_headless_hotkey(crate::HeadlessHotkeyAction::ToggleVoiceMode, true)
        .await;
    assert!(actor.voice_state.ptt_mode);

    // 3. 已连接且开启按住说话时按下生效；即使随后断线，松开键仍无条件释放。
    actor
        .handle_headless_hotkey(crate::HeadlessHotkeyAction::PushToTalk, true)
        .await;
    assert!(actor.voice_state.ptt_active);
    actor.state = SessionState::Disconnected;
    actor
        .handle_headless_hotkey(crate::HeadlessHotkeyAction::PushToTalk, false)
        .await;
    assert!(!actor.voice_state.ptt_active);

    // 4. 麦克风、扬声器与离开开关仅在已连接且按下时切换。
    actor.state = SessionState::Connected {
        client_id: 1,
        channel_id: 5,
        screen_share_supported: false,
    };
    actor
        .handle_headless_hotkey(crate::HeadlessHotkeyAction::ToggleMic, false)
        .await;
    assert!(!actor.voice_state.muted);
    actor
        .handle_headless_hotkey(crate::HeadlessHotkeyAction::ToggleMic, true)
        .await;
    assert!(actor.voice_state.muted);
    actor
        .handle_headless_hotkey(crate::HeadlessHotkeyAction::ToggleSpeaker, true)
        .await;
    assert!(actor.voice_state.deafened);
    actor
        .handle_headless_hotkey(crate::HeadlessHotkeyAction::ToggleAway, true)
        .await;
    assert!(actor.voice_state.away);

    // 5. Disconnect hotkey disconnects only on press when connected/reconnecting.
    actor.active_server_id = Some("srv.example.com:9987".into());
    actor
        .handle_headless_hotkey(crate::HeadlessHotkeyAction::Disconnect, false)
        .await;
    assert!(matches!(actor.state, SessionState::Connected { .. }));
    actor
        .handle_headless_hotkey(crate::HeadlessHotkeyAction::Disconnect, true)
        .await;
    assert!(matches!(actor.state, SessionState::Disconnected));
}

#[tokio::test]
async fn headless_tray_actions_toggle_voice_and_disconnect_active_session() {
    let mut actor = audio_actor();
    actor.state = SessionState::Disconnected;

    actor
        .handle_headless_tray_action(crate::HeadlessTrayAction::ToggleMic)
        .await;
    assert!(!actor.voice_state.muted);

    actor.state = SessionState::Connected {
        client_id: 1,
        channel_id: 5,
        screen_share_supported: false,
    };
    actor.active_server_id = Some("srv.example.com:9987".into());
    actor
        .handle_headless_tray_action(crate::HeadlessTrayAction::ToggleMic)
        .await;
    actor
        .handle_headless_tray_action(crate::HeadlessTrayAction::ToggleSpeaker)
        .await;
    actor
        .handle_headless_tray_action(crate::HeadlessTrayAction::ToggleAway)
        .await;
    assert!(actor.voice_state.muted);
    assert!(actor.voice_state.deafened);
    assert!(actor.voice_state.away);

    actor
        .handle_headless_tray_action(crate::HeadlessTrayAction::Disconnect)
        .await;
    assert!(matches!(actor.state, SessionState::Disconnected));
    assert!(actor.active_server_id.is_none());

    // 重连态也可由托盘执行断开。
    actor.state = SessionState::Reconnecting {
        attempt: 2,
        delay_ms: 2000,
    };
    actor.active_server_id = Some("srv.example.com:9987".into());
    actor
        .handle_headless_tray_action(crate::HeadlessTrayAction::Disconnect)
        .await;
    assert!(matches!(actor.state, SessionState::Disconnected));
    assert!(actor.active_server_id.is_none());
}

#[test]
fn startup_reconciliation_matches_saved_mic_gain_for_default_and_android_devices() {
    let _guard = crate::settings::manager::TEST_SETTINGS_LOCK.blocking_lock();
    let dir = std::env::temp_dir().join(format!(
        "flspeak-startup-mic-gain-{:x}",
        rand::random::<u64>()
    ));
    let store_path = dir.join("preferences.json");
    let _ = std::fs::create_dir_all(&dir);

    SettingsManager::init(store_path.clone()).unwrap();
    let usb_key = "coreaudio:usb-mic".to_string();
    let bt_key = "android:bluetooth:headset:AA:BB:AirPods".to_string();
    let builtin_key = "android:built_in:mic::Built-in Mic".to_string();
    let mut gains = Vec::new();
    AudioSettings::upsert_mic_gain(&mut gains, &usb_key, 7);
    AudioSettings::upsert_mic_gain(&mut gains, &bt_key, 13);
    AudioSettings::upsert_mic_gain(&mut gains, &builtin_key, -4);
    SettingsManager::update_mic_gains(gains).unwrap();

    let make_actor = |path: PathBuf| {
        let (events, _) = broadcast::channel(64);
        let (commands, cmd_rx) = mpsc::unbounded_channel();
        let (_audio_tx, audio_rx) = mpsc::channel(16);
        let voice = VoiceEngine::spawn(|_| {}, |_| {}).unwrap();
        let (levels, _, _) = crate::events::level_channel();
        let actor = Actor::new(
            path,
            ServerRegistry::new(),
            events,
            commands,
            SessionAudio {
                voice,
                events: audio_rx,
                levels,
                enabled: false,
            },
        );
        (actor, cmd_rx)
    };

    // Case 1: System Default (None) startup matches physical default device's saved gain.
    SettingsManager::update_audio_devices(None, None).unwrap();
    let (mut default_actor, _rx1) = make_actor(store_path.clone());
    let mut default_events = default_actor.events.subscribe();
    assert_eq!(default_actor.voice_state.mic_gain_db, 0);
    default_actor.reconcile_startup_audio_devices(
        Some(vec![(
            AudioDeviceView {
                id: "coreaudio:usb-mic".into(),
                name: "USB Mic".into(),
                is_default: true,
            },
            usb_key.clone(),
        )]),
        None,
    );
    assert_eq!(default_actor.active_input_stable_key, usb_key);
    assert_eq!(default_actor.voice_state.mic_gain_db, 7);
    assert_eq!(default_actor.voice.mic_gain_db().unwrap(), 7);
    assert!(matches!(
        default_events.try_recv().unwrap(),
        SessionEvent::Voice(view) if view.mic_gain_db == 7
    ));
    drop(default_actor);

    // Case 2: Android explicit aaudio:14 present at startup resolves its real fingerprint key.
    SettingsManager::update_audio_devices(Some("aaudio:14".into()), None).unwrap();
    let (mut android_actor, _rx2) = make_actor(store_path.clone());
    assert_eq!(android_actor.input_device.as_deref(), Some("aaudio:14"));
    assert_eq!(android_actor.voice_state.mic_gain_db, 0);
    android_actor.reconcile_startup_audio_devices(
        Some(vec![
            (
                AudioDeviceView {
                    id: "aaudio:7".into(),
                    name: "Built-in Mic".into(),
                    is_default: true,
                },
                builtin_key.clone(),
            ),
            (
                AudioDeviceView {
                    id: "aaudio:14".into(),
                    name: "AirPods".into(),
                    is_default: false,
                },
                bt_key.clone(),
            ),
        ]),
        None,
    );
    assert_eq!(android_actor.input_device.as_deref(), Some("aaudio:14"));
    assert_eq!(android_actor.active_input_stable_key, bt_key);
    assert_eq!(android_actor.voice_state.mic_gain_db, 13);
    assert_eq!(android_actor.voice.mic_gain_db().unwrap(), 13);
    drop(android_actor);

    // Case 3: Android explicit aaudio:14 vanished and renumbered to default aaudio:27 at startup.
    let (mut renumbered_actor, _rx3) = make_actor(store_path);
    let mut renumbered_events = renumbered_actor.events.subscribe();
    renumbered_actor.reconcile_startup_audio_devices(
        Some(vec![(
            AudioDeviceView {
                id: "aaudio:27".into(),
                name: "AirPods".into(),
                is_default: true,
            },
            bt_key.clone(),
        )]),
        None,
    );
    assert_eq!(renumbered_actor.input_device, None);
    assert_eq!(renumbered_actor.active_input_stable_key, bt_key);
    assert_eq!(renumbered_actor.voice_state.mic_gain_db, 13);
    assert_eq!(renumbered_actor.voice.mic_gain_db().unwrap(), 13);
    let emitted: Vec<_> = std::iter::from_fn(|| renumbered_events.try_recv().ok()).collect();
    assert!(emitted.iter().any(|ev| matches!(
        ev,
        SessionEvent::AudioDevicesReset {
            input: true,
            output: false
        }
    )));
    assert!(
        emitted
            .iter()
            .any(|ev| matches!(ev, SessionEvent::Voice(view) if view.mic_gain_db == 13))
    );

    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn async_input_device_key_refresh_ignores_stale_generations() {
    let mut actor = audio_actor();
    actor.input_keys_refresh_gen = 5;

    // Stale generation (4 < 5) must be ignored without overwriting known keys.
    actor.handle_input_device_keys_refreshed(
        4,
        Some(vec![(
            AudioDeviceView {
                id: "old-mic".into(),
                name: "Old Mic".into(),
                is_default: true,
            },
            "key-old".into(),
        )]),
        false,
        false,
    );
    assert!(actor.known_input_keys.is_empty());
    assert_eq!(actor.default_input_stable_key, None);

    // Matching generation applies cleanly.
    actor.handle_input_device_keys_refreshed(
        5,
        Some(vec![(
            AudioDeviceView {
                id: "new-mic".into(),
                name: "New Mic".into(),
                is_default: true,
            },
            "key-new".into(),
        )]),
        false,
        false,
    );
    assert_eq!(
        actor.known_input_keys.get("new-mic").map(String::as_str),
        Some("key-new")
    );
    assert_eq!(actor.default_input_stable_key.as_deref(), Some("key-new"));
}

#[test]
fn audio_topology_changed_event_schedules_debounce_without_immediate_emit() {
    let mut actor = audio_actor();
    let mut events = actor.events.subscribe();

    assert!(!actor.handle_audio(AudioEvent::DeviceTopologyChanged));
    assert!(actor.audio_topology_debounce_until.is_some());
    assert!(!actor.audio_topology_notify_engine);
    assert!(events.try_recv().is_err());
}

#[test]
fn handle_audio_devices_topology_changed_emits_event_and_resets_debounce_state() {
    let mut actor = audio_actor();
    actor.audio_enabled = true;
    let mut events = actor.events.subscribe();

    actor.schedule_audio_topology_changed(true);
    assert!(actor.audio_topology_debounce_until.is_some());
    assert!(actor.audio_topology_notify_engine);

    actor.handle_audio_devices_topology_changed();
    assert!(actor.audio_topology_debounce_until.is_none());
    assert!(!actor.audio_topology_notify_engine);
    assert!(matches!(
        events.try_recv(),
        Ok(SessionEvent::AudioDevicesChanged)
    ));
    assert!(events.try_recv().is_err());
}

#[test]
fn handle_audio_devices_topology_changed_skips_when_audio_disabled() {
    let mut actor = audio_actor();
    assert!(!actor.audio_enabled);
    let mut events = actor.events.subscribe();

    actor.schedule_audio_topology_changed(true);
    assert!(actor.audio_topology_debounce_until.is_some());
    assert!(actor.audio_topology_notify_engine);

    actor.handle_audio_devices_topology_changed();
    assert!(actor.audio_topology_debounce_until.is_none());
    assert!(!actor.audio_topology_notify_engine);
    assert_eq!(actor.input_keys_refresh_gen, 0);
    assert!(events.try_recv().is_err());
}

#[tokio::test]
async fn schedule_audio_topology_changed_coalesces_and_preserves_notify_engine() {
    let mut actor = audio_actor();
    let mut events = actor.events.subscribe();

    actor.schedule_audio_topology_changed(false);
    let first_deadline = actor.audio_topology_debounce_until.unwrap();
    assert!(!actor.audio_topology_notify_engine);

    assert!(
        actor
            .handle(SessionCommand::NotifyAudioDevicesChanged)
            .await
    );
    let second_deadline = actor.audio_topology_debounce_until.unwrap();
    assert!(second_deadline >= first_deadline);
    assert!(actor.audio_topology_notify_engine);

    assert!(!actor.handle_audio(AudioEvent::DeviceTopologyChanged));
    let third_deadline = actor.audio_topology_debounce_until.unwrap();
    assert!(third_deadline >= second_deadline);
    assert!(actor.audio_topology_notify_engine);
    assert!(events.try_recv().is_err());
}

#[test]
fn apply_muted_and_deafened_sync_voice_tx_gate_for_outbound_dispatch() {
    let mut actor = audio_actor();
    let initial_ts = actor.audio_since;
    assert!(actor.voice_tx_gate.borrow_mut().dispatch_outbound(
        VOICE_CODEC,
        vec![1, 2],
        initial_ts,
        Instant::now(),
    ));

    actor.apply_muted(true).unwrap();
    assert!(actor.voice_tx_gate.borrow().muted);
    assert!(!actor.voice_tx_gate.borrow_mut().dispatch_outbound(
        VOICE_CODEC,
        vec![3, 4],
        actor.audio_since,
        Instant::now(),
    ));

    actor.apply_muted(false).unwrap();
    assert!(!actor.voice_tx_gate.borrow().muted);
    assert_eq!(actor.voice_tx_gate.borrow().audio_since, actor.audio_since);
    assert!(actor.voice_tx_gate.borrow_mut().dispatch_outbound(
        VOICE_CODEC,
        vec![5, 6],
        actor.audio_since,
        Instant::now(),
    ));

    actor.apply_deafened(true).unwrap();
    assert!(actor.voice_tx_gate.borrow().deafened);
    assert!(!actor.voice_tx_gate.borrow_mut().dispatch_outbound(
        VOICE_CODEC,
        vec![7, 8],
        actor.audio_since,
        Instant::now(),
    ));

    actor.apply_deafened(false).unwrap();
    assert!(!actor.voice_tx_gate.borrow().deafened);
    assert_eq!(actor.voice_tx_gate.borrow().audio_since, actor.audio_since);
    assert!(actor.voice_tx_gate.borrow_mut().dispatch_outbound(
        VOICE_CODEC,
        vec![9, 10],
        actor.audio_since,
        Instant::now(),
    ));
}

#[test]
fn set_ptt_mode_syncs_voice_tx_gate() {
    let mut actor = audio_actor();
    let before_ptt_ts = actor.audio_since;
    assert!(actor.voice_tx_gate.borrow_mut().dispatch_outbound(
        VOICE_CODEC,
        vec![1, 2],
        before_ptt_ts,
        Instant::now(),
    ));

    actor.set_ptt_mode(true).unwrap();
    assert!(actor.voice_tx_gate.borrow().ptt_mode);
    assert!(!actor.voice_tx_gate.borrow().ptt_active);
    assert!(!actor.voice_tx_gate.borrow().voice_gate_open());
    assert_eq!(actor.voice_tx_gate.borrow().audio_since, actor.audio_since);
    // Drain the closing tail frames from the prior open-mic talkspurt.
    for idx in 0..MAX_CLOSING_TAIL_FRAMES {
        assert!(actor.voice_tx_gate.borrow_mut().dispatch_outbound(
            VOICE_CODEC,
            vec![idx, idx + 1],
            before_ptt_ts,
            Instant::now(),
        ));
    }
    assert!(!actor.voice_tx_gate.borrow_mut().dispatch_outbound(
        VOICE_CODEC,
        vec![3, 4],
        actor.audio_since,
        Instant::now(),
    ));

    actor.set_ptt_mode(false).unwrap();
    assert!(!actor.voice_tx_gate.borrow().ptt_mode);
    assert!(!actor.voice_tx_gate.borrow().ptt_active);
    assert!(actor.voice_tx_gate.borrow().voice_gate_open());
    assert_eq!(actor.voice_tx_gate.borrow().audio_since, actor.audio_since);
    assert!(actor.voice_tx_gate.borrow_mut().dispatch_outbound(
        VOICE_CODEC,
        vec![5, 6],
        actor.audio_since,
        Instant::now(),
    ));
}

#[test]
fn stop_capture_with_message_syncs_voice_tx_gate() {
    let mut actor = audio_actor();
    assert!(actor.voice_tx_gate.borrow().capture_active);

    actor.stop_capture_with_message("unsupported codec");
    assert!(!actor.capture_active);
    assert!(!actor.voice_tx_gate.borrow().capture_active);
    assert!(!actor.voice_tx_gate.borrow_mut().dispatch_outbound(
        VOICE_CODEC,
        vec![1, 2],
        actor.audio_since,
        Instant::now(),
    ));
}
