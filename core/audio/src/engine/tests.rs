use std::sync::atomic::Ordering;

use crate::capture::CapturePipeline;
use crate::device::{CaptureStream, PlaybackStream};
use crate::format::{OPUS_STEREO, VOICE_CODEC};
use crate::level::{LevelReading, SharedMeter, rms};
use crate::playback::{LOOPBACK_CLIENT_ID, MIX_SAMPLES_PER_CHANNEL, PlaybackPipeline, VoiceFrame};
use crate::recovery::{StreamError, StreamErrorKind};
use crossbeam_channel::{Receiver, bounded};

use super::*;

fn passthrough_pipeline() -> CapturePipeline {
    let mut pipeline = CapturePipeline::new(VOICE_CODEC).unwrap();
    pipeline.set_noise_suppression(false);
    pipeline
}

#[test]
fn level_reporting_does_not_wait_for_the_control_event_consumer() {
    let (control, pending) = bounded(1);
    control
        .try_send(AudioEvent::SelfSpeaking { speaking: false })
        .unwrap();
    let (levels, readings) = crossbeam_channel::unbounded();
    let engine = VoiceEngine::spawn(
        move |event| {
            let _ = control.try_send(event);
        },
        move |reading| {
            let _ = levels.send((reading.mic, reading.received));
        },
    )
    .unwrap();
    engine.set_meter_epoch(Some(1)).unwrap();

    // 控制事件始终未被消费；未启动任何输入或输出设备。
    assert_eq!(
        readings.recv_timeout(Duration::from_secs(2)),
        Ok((0.0, 0.0))
    );
    assert!(matches!(
        pending.try_recv(),
        Ok(AudioEvent::SelfSpeaking { speaking: false })
    ));
}

#[test]
fn active_stream_error_classification_keeps_reroute_and_xruns() {
    assert!(matches!(
        classify_active_stream_error(
            AudioStage::Playback,
            StreamError {
                kind: StreamErrorKind::DeviceChanged,
                message: "rerouted".into(),
            }
        ),
        ActiveErrorAction::Keep
    ));
    assert!(matches!(
        classify_active_stream_error(
            AudioStage::Capture,
            StreamError {
                kind: StreamErrorKind::NonFatal,
                message: "xrun".into(),
            }
        ),
        ActiveErrorAction::Keep
    ));
    assert!(matches!(
        classify_active_stream_error(
            AudioStage::Playback,
            StreamError {
                kind: StreamErrorKind::Disconnected,
                message: "disconnected".into(),
            }
        ),
        ActiveErrorAction::Rebuild
    ));
    assert!(matches!(
        classify_active_stream_error(
            AudioStage::Capture,
            StreamError {
                kind: StreamErrorKind::PermissionDenied,
                message: "denied".into(),
            }
        ),
        ActiveErrorAction::FailPermanent(_)
    ));
}

#[test]
fn open_stream_falls_back_from_missing_device_and_retries_before_emitting_error() {
    let events = Arc::new(std::sync::Mutex::new(Vec::<AudioEvent>::new()));
    let sink: EventSink = {
        let events = Arc::clone(&events);
        Arc::new(move |event| events.lock().unwrap().push(event))
    };

    let mut device = Some("aaudio:99".to_string());
    let mut recovery = RecoveryState::default();
    let t0 = Instant::now();
    let opened = attempt_open_stream(
        &mut device,
        AudioStage::Playback,
        &mut recovery,
        &sink,
        t0,
        |dev| match dev {
            Some(id) => Err(AudioError::DeviceNotFound(id.to_string())),
            None => Ok(42),
        },
    );
    assert_eq!(opened, OpenOutcome::Opened(42));
    assert_eq!(device, None);
    assert_eq!(recovery, RecoveryState::Active);
    {
        let recorded = events.lock().unwrap();
        assert_eq!(recorded.len(), 1);
        assert!(matches!(
            recorded[0],
            AudioEvent::DeviceFallback {
                stage: AudioStage::Playback
            }
        ));
    }

    // 瞬态失败在重试耗尽前不发 Error，耗尽后仅发一次。
    events.lock().unwrap().clear();
    recovery.reset();
    for attempt in 0..=crate::recovery::RECOVERY_BACKOFF.len() {
        let result: OpenOutcome<i32> = attempt_open_stream(
            &mut device,
            AudioStage::Playback,
            &mut recovery,
            &sink,
            t0,
            |_| Err(AudioError::Device("busy".into())),
        );
        assert_eq!(
            result,
            OpenOutcome::Failed {
                permission_denied: false
            }
        );
        let error_count = events
            .lock()
            .unwrap()
            .iter()
            .filter(|ev| matches!(ev, AudioEvent::Error { .. }))
            .count();
        if attempt < crate::recovery::RECOVERY_BACKOFF.len() {
            assert_eq!(error_count, 0);
        } else {
            assert_eq!(error_count, 1);
        }
    }

    // 权限拒绝立即失败，不排入重试。
    events.lock().unwrap().clear();
    recovery.reset();
    let result: OpenOutcome<i32> = attempt_open_stream(
        &mut device,
        AudioStage::Capture,
        &mut recovery,
        &sink,
        t0,
        |_| Err(AudioError::PermissionDenied("denied".into())),
    );
    assert_eq!(
        result,
        OpenOutcome::Failed {
            permission_denied: true
        }
    );
    assert_eq!(recovery, RecoveryState::Failed);
    assert_eq!(events.lock().unwrap().len(), 1);
    assert!(matches!(
        events.lock().unwrap()[0],
        AudioEvent::Error {
            stage: AudioStage::Capture,
            ..
        }
    ));
}

fn capture_state_with_pipeline(pipeline: CapturePipeline) -> CaptureLoopState {
    let (sender, _) = bounded(INCOMING_CAPACITY);
    let (playback_wake, _) = bounded(CONTROL_CAPACITY);
    let mut state = CaptureLoopState::new(
        pipeline,
        Arc::new(|_| {}),
        Arc::new(SharedMeter::default()),
        IncomingVoiceSender { sender },
        playback_wake,
        Arc::new(AtomicBool::new(false)),
        Box::new(|_| Err(AudioError::Device("unused in unit test".into()))),
    );
    state.capture_epoch = 1;
    state
}

#[test]
fn transmit_level_follows_outbound_packets_and_ignores_input_without_packets() {
    let mut state = capture_state_with_pipeline(passthrough_pipeline());
    state.pipeline.begin();
    state.pipeline.set_ptt_mode(true);
    state.pipeline.set_ptt_active(true);

    let samples: Vec<f32> = (0..crate::format::FRAME_SAMPLES_PER_CHANNEL)
        .map(|index| (index as f32 * 0.05).sin() * 0.5)
        .collect();
    state
        .pipeline
        .push_capture(&samples, crate::format::OPUS_MONO);
    let packet = state
        .pipeline
        .take_packet()
        .unwrap()
        .expect("PTT should encode a packet");
    assert!(!packet.data.is_empty());
    assert_eq!(state.mic_meter.level(), 0.0);

    state.meter_outbound(false, Instant::now());
    assert!(state.mic_meter.level() > 0.0);

    // 松开 PTT 后仍持续采到同样的原始输入；没有包就没有电平。
    state.pipeline.set_ptt_active(false);
    while let Some(packet) = state.pipeline.take_packet().unwrap() {
        state.meter_outbound(packet.data.is_empty(), Instant::now());
    }
    assert_eq!(state.mic_meter.level(), 0.0);

    state
        .pipeline
        .push_capture(&samples, crate::format::OPUS_MONO);
    assert!(state.pipeline.take_packet().unwrap().is_none());
    assert_eq!(state.mic_meter.tick(Instant::now()), 0.0);
}

type RecordedEvents = Arc<std::sync::Mutex<Vec<AudioEvent>>>;

fn loopback_state() -> (CaptureLoopState, Receiver<VoiceFrame>, RecordedEvents) {
    let events: RecordedEvents = Arc::new(std::sync::Mutex::new(Vec::new()));
    let sink: EventSink = {
        let events = Arc::clone(&events);
        Arc::new(move |event| events.lock().unwrap().push(event))
    };
    let (sender, incoming) = bounded(INCOMING_CAPACITY);
    let (playback_wake, _) = bounded(CONTROL_CAPACITY);
    let mut state = CaptureLoopState::new(
        passthrough_pipeline(),
        sink,
        Arc::new(SharedMeter::default()),
        IncomingVoiceSender { sender },
        playback_wake,
        Arc::new(AtomicBool::new(false)),
        Box::new(|_| Err(AudioError::Device("unused in unit test".into()))),
    );
    state.capture_epoch = 1;
    state.pipeline.begin();
    (state, incoming, events)
}

/// 连续相位的类人声谐波帧（20ms 单声道）。
fn speech_frame(index: usize, amplitude: f32) -> Vec<f32> {
    let frame = crate::format::FRAME_SAMPLES_PER_CHANNEL;
    (0..frame)
        .map(|i| {
            let t = (index * frame + i) as f32 / 48_000.0;
            let tau = 2.0 * std::f32::consts::PI;
            ((tau * 180.0 * t).sin()
                + 0.55 * (tau * 360.0 * t).sin()
                + 0.3 * (tau * 540.0 * t).sin())
                * amplitude
        })
        .collect()
}

fn broadband_noise(seed: &mut u32, amplitude: f32) -> Vec<f32> {
    (0..crate::format::FRAME_SAMPLES_PER_CHANNEL)
        .map(|_| {
            *seed ^= *seed << 13;
            *seed ^= *seed >> 17;
            *seed ^= *seed << 5;
            ((*seed as i16) as f32 / 32768.0) * amplitude
        })
        .collect()
}

/// 模拟采集线程的一次推进：喂入一帧并把产出的包交给分发；返回非 EOS 包的编码前 RMS。
fn pump(state: &mut CaptureLoopState, samples: &[f32], now: Instant) -> Vec<f32> {
    state
        .pipeline
        .push_capture(samples, crate::format::OPUS_MONO);
    let mut levels = Vec::new();
    while state.pipeline.has_ready_frame() {
        if let Some(packet) = state.pipeline.take_packet().unwrap() {
            let is_eos = packet.data.is_empty();
            state.dispatch_packet(packet, now);
            if !is_eos {
                levels.push(rms(state.pipeline.last_encoded_pcm()));
            }
        }
    }
    levels
}

fn drain_loopback_frames(incoming: &Receiver<VoiceFrame>) -> Vec<VoiceFrame> {
    std::iter::from_fn(|| incoming.try_recv().ok()).collect()
}

fn outbound_count(events: &RecordedEvents) -> usize {
    events
        .lock()
        .unwrap()
        .iter()
        .filter(|event| matches!(event, AudioEvent::Outbound { .. }))
        .count()
}

#[test]
fn loopback_test_decodes_after_200ms_without_outbound_or_talkers() {
    let (mut state, incoming, events) = loopback_state();
    // 会话处于音乐编码、按住说话、开关麦克风静音与开关扬声器静音。
    state.handle_command(CaptureCommand::SetCodec(crate::format::MUSIC_CODEC));
    state.handle_command(CaptureCommand::SetPttMode(true));
    state.handle_command(CaptureCommand::SetMuted(true));
    state.handle_command(CaptureCommand::SetDeafened(true));
    state.handle_command(CaptureCommand::SetLoopback(true));
    assert_eq!(state.pipeline.codec(), VOICE_CODEC);
    assert!(state.pipeline.is_capturing());

    let t0 = Instant::now();
    let mut produced = 0;
    for index in 0..12 {
        let now = t0 + Duration::from_millis(20 * index as u64);
        produced += pump(&mut state, &speech_frame(index, 0.5), now).len();
    }
    assert!(
        produced >= 10,
        "free-talk VAD should pass speech, got {produced}"
    );
    assert!(state.mic_meter.level() > 0.0);
    assert_eq!(outbound_count(&events), 0);

    state.release_loopback(t0 + LOOPBACK_DELAY - Duration::from_millis(1));
    assert!(drain_loopback_frames(&incoming).is_empty());

    state.release_loopback(t0 + LOOPBACK_DELAY + Duration::from_millis(20 * 12));
    let frames = drain_loopback_frames(&incoming);
    assert_eq!(frames.len(), produced);
    for (expected_seq, frame) in frames.iter().enumerate() {
        assert_eq!(frame.client_id, LOOPBACK_CLIENT_ID);
        assert_eq!(frame.codec, VOICE_CODEC);
        assert_eq!(frame.seq, expected_seq as u16);
        assert!(frame.received_at >= t0 + LOOPBACK_DELAY);
    }

    // 扬声器静音时远端语音被丢弃，回环流仍解码出声，且不进入说话人集合与接收电平。
    let mut playback = PlaybackPipeline::new();
    playback.set_deafened(true);
    let first_due = frames[0].received_at;
    for frame in frames {
        let at = frame.received_at;
        playback.push_incoming(frame, at);
    }
    let remote = VoiceFrame {
        client_id: 7,
        codec: VOICE_CODEC,
        seq: 0,
        received_at: first_due,
        is_end_of_stream: false,
        data: vec![0xF8, 0xFF, 0xFE],
    };
    playback.push_incoming(remote, first_due);
    let mut audible = false;
    for step in 0..40 {
        let tick = playback.tick(
            first_due + Duration::from_millis(10 * step),
            MIX_SAMPLES_PER_CHANNEL,
        );
        assert!(tick.talkers.is_empty());
        assert_eq!(tick.remote_rms, 0.0);
        audible |= tick.samples.iter().any(|sample| sample.abs() > 0.001);
    }
    assert!(audible, "loopback stream should be decoded and mixed");
    assert_eq!(outbound_count(&events), 0);
}

#[test]
fn entering_loopback_finishes_outbound_talkspurt_with_tail_and_single_eos() {
    let (mut state, incoming, events) = loopback_state();
    let t0 = Instant::now();
    for index in 0..4 {
        pump(&mut state, &speech_frame(index, 0.5), t0);
    }
    assert!(state.pipeline.is_speaking());
    let before = outbound_count(&events);
    assert!(before > 0);

    state.handle_command(CaptureCommand::SetLoopback(true));
    let recorded = events.lock().unwrap();
    let tail: Vec<&AudioEvent> = recorded[..]
        .iter()
        .filter(|event| matches!(event, AudioEvent::Outbound { .. }))
        .skip(before)
        .collect();
    assert!(matches!(
        tail.last(),
        Some(AudioEvent::Outbound { data, .. }) if data.is_empty()
    ));
    assert_eq!(
        tail.iter()
            .filter(|event| matches!(event, AudioEvent::Outbound { data, .. } if data.is_empty()))
            .count(),
        1
    );
    drop(recorded);
    assert!(drain_loopback_frames(&incoming).is_empty());

    let after_enter = outbound_count(&events);
    let produced = pump(&mut state, &speech_frame(4, 0.5), t0).len();
    assert!(produced > 0);
    assert_eq!(outbound_count(&events), after_enter);
    assert!(state.loopback.as_ref().unwrap().next_due().is_some());
}

#[test]
fn disabling_loopback_clears_queue_fades_stream_and_restores_session_controls() {
    let (mut state, incoming, events) = loopback_state();
    state.handle_command(CaptureCommand::SetCodec(crate::format::MUSIC_CODEC));
    state.handle_command(CaptureCommand::SetPttMode(true));
    state.handle_command(CaptureCommand::SetLoopback(true));
    // 测试期间会话改为开关麦克风静音：只记录，不影响拾音。
    state.handle_command(CaptureCommand::SetMuted(true));
    assert!(state.pipeline.is_capturing());

    let t0 = Instant::now();
    for index in 0..6 {
        pump(
            &mut state,
            &speech_frame(index, 0.5),
            t0 + Duration::from_millis(20 * index as u64),
        );
    }
    // 只放出前两包，其余仍在延迟队列中。
    state.release_loopback(t0 + LOOPBACK_DELAY + Duration::from_millis(20));
    let delivered = drain_loopback_frames(&incoming);
    assert_eq!(delivered.len(), 2);
    assert!(state.loopback.as_ref().unwrap().next_due().is_some());

    state.handle_command(CaptureCommand::SetLoopback(false));
    let closing = drain_loopback_frames(&incoming);
    assert_eq!(closing.len(), 1);
    assert!(closing[0].is_end_of_stream);
    assert_eq!(closing[0].client_id, LOOPBACK_CLIENT_ID);
    assert_eq!(closing[0].seq, 2);
    assert!(state.loopback.is_none());

    state.release_loopback(t0 + Duration::from_secs(5));
    assert!(drain_loopback_frames(&incoming).is_empty());
    assert_eq!(state.pipeline.codec(), crate::format::MUSIC_CODEC);
    assert!(!state.pipeline.is_capturing());
    assert_eq!(outbound_count(&events), 0);

    // 未放出任何包就关闭时不补 EOS。
    state.handle_command(CaptureCommand::SetMuted(false));
    state.handle_command(CaptureCommand::SetLoopback(true));
    pump(&mut state, &speech_frame(0, 0.5), t0);
    state.handle_command(CaptureCommand::SetLoopback(false));
    assert!(drain_loopback_frames(&incoming).is_empty());
}

#[test]
fn noise_suppression_toggle_takes_effect_on_loopback_output() {
    let (mut state, _incoming, events) = loopback_state();
    state.handle_command(CaptureCommand::SetNoiseSuppression(false));
    state.handle_command(CaptureCommand::SetLoopback(true));

    let mut seed = 0x2468_1357u32;
    let t0 = Instant::now();
    let bypassed: Vec<f32> = (0..20)
        .flat_map(|_| pump(&mut state, &broadband_noise(&mut seed, 0.06), t0))
        .collect();
    assert!(bypassed.len() >= 15, "noise should open the free-talk gate");
    let bypassed_energy: f32 = bypassed.iter().sum();

    state.handle_command(CaptureCommand::SetNoiseSuppression(true));
    assert!(
        state
            .pipeline
            .wait_for_denoiser_ready(Duration::from_secs(5))
    );
    for _ in 0..50 {
        pump(&mut state, &broadband_noise(&mut seed, 0.06), t0);
    }
    let denoised_energy: f32 = (0..20)
        .flat_map(|_| pump(&mut state, &broadband_noise(&mut seed, 0.06), t0))
        .sum();
    assert!(
        denoised_energy < bypassed_energy * 0.25,
        "DF3 should suppress loopback noise, denoised={denoised_energy}, bypassed={bypassed_energy}"
    );

    // 测试中再次关闭降噪，回环输出立即回到未降噪的底噪水平。
    state.handle_command(CaptureCommand::SetNoiseSuppression(false));
    let restored_energy: f32 = (0..20)
        .flat_map(|_| pump(&mut state, &broadband_noise(&mut seed, 0.06), t0))
        .sum();
    assert!(
        restored_energy > denoised_energy * 1.3,
        "disabling noise suppression should restore raw noise, restored={restored_energy}, denoised={denoised_energy}"
    );
    assert_eq!(outbound_count(&events), 0);
}

#[test]
fn playback_loop_watermark_caps_queue_depth_and_burst_ticks() {
    let format = OPUS_STEREO;
    assert_eq!(playback_watermark_samples(format), 2_400);

    let (events, sink) = record_events();
    let (opener, opened) = mock_playback_opener(crate::device::TestStreamBehavior::SupportsPause);
    let mut now = Instant::now();
    let mut state = PlaybackLoopState::new(
        sink,
        Arc::new(|_| {}),
        Arc::new(SharedMeter::default()),
        Arc::new(AtomicBool::new(false)),
        now,
        opener,
    );
    state.handle_command(
        PlaybackCommand::Start {
            device: None,
            epoch: 1,
        },
        now,
    );
    assert!(matches!(
        take_events(&events).as_slice(),
        [AudioEvent::PlaybackState { ready: true }]
    ));
    let (queue, _) = opened_stream(&opened, 0);

    // 空队列首次唤醒：低于 25ms 水位，受单次最多 2 帧上限约束，输出 20ms（1920 样本）。
    state.step(now);
    assert_eq!(queue.len(), 1_920);

    // 第二次唤醒再补 1 帧达到 30ms（2880 >= 2400），不再继续堆积。
    now += Duration::from_millis(PLAYBACK_POLL_MS);
    state.step(now);
    assert_eq!(queue.len(), 2_880);

    // 未被声卡消费时连续多次 5ms 轮询均跳过解码，零延迟堆积。
    for _ in 0..10 {
        now += Duration::from_millis(PLAYBACK_POLL_MS);
        state.step(now);
        assert_eq!(queue.len(), 2_880);
    }

    // 模拟声卡消费 10ms（960 样本）跌破水位（1920 < 2400），立刻补回 1 帧。
    for _ in 0..960 {
        assert!(queue.pop().is_some());
    }
    now += Duration::from_millis(PLAYBACK_POLL_MS);
    state.step(now);
    assert_eq!(queue.len(), 2_880);
}

type SharedQueue = Arc<crossbeam_queue::ArrayQueue<f32>>;
type SharedStats = Arc<parking_lot::Mutex<crate::device::TestStreamStats>>;
type OpenedStreams = Arc<std::sync::Mutex<Vec<(SharedQueue, SharedStats)>>>;

fn fake_control(
    behavior: crate::device::TestStreamBehavior,
    stats: Option<SharedStats>,
) -> Box<dyn crate::device::StreamControl> {
    Box::new(crate::device::TestStreamControl::new(behavior, stats))
}

fn encode_speech_packet(index: usize, amplitude: f32) -> Vec<u8> {
    let Ok(mut encoder) = crate::codec::OpusEncoder::new(VOICE_CODEC) else {
        panic!("voice encoder must construct in test");
    };
    let pcm = speech_frame(index, amplitude);
    let mut out = [0u8; crate::format::MAX_PACKET_BYTES];
    let Ok(written) = encoder.encode(&pcm, &mut out) else {
        panic!("speech frame encode must succeed in test");
    };
    out[..written].to_vec()
}

fn record_events() -> (RecordedEvents, EventSink) {
    let events: RecordedEvents = Arc::new(std::sync::Mutex::new(Vec::new()));
    let sink: EventSink = {
        let events = Arc::clone(&events);
        Arc::new(move |event| {
            if let Ok(mut guard) = events.lock() {
                guard.push(event);
            }
        })
    };
    (events, sink)
}

fn take_events(events: &RecordedEvents) -> Vec<AudioEvent> {
    match events.lock() {
        Ok(mut guard) => std::mem::take(&mut *guard),
        Err(_) => panic!("event lock poisoned"),
    }
}

fn read_stats(stats: &SharedStats) -> crate::device::TestStreamStats {
    stats.lock().clone()
}

fn opened_stream(opened: &OpenedStreams, index: usize) -> (SharedQueue, SharedStats) {
    let Ok(guard) = opened.lock() else {
        panic!("opened lock poisoned");
    };
    let (queue, stats) = guard
        .get(index)
        .unwrap_or_else(|| panic!("expected opened stream at index {index}"));
    (Arc::clone(queue), Arc::clone(stats))
}

fn opened_count(opened: &OpenedStreams) -> usize {
    let Ok(guard) = opened.lock() else {
        panic!("opened lock poisoned");
    };
    guard.len()
}

fn mock_capture_opener(
    behavior: crate::device::TestStreamBehavior,
) -> (OpenCaptureFn, OpenedStreams) {
    let opened = Arc::new(std::sync::Mutex::new(Vec::new()));
    let opened_ref = Arc::clone(&opened);
    let opener: OpenCaptureFn = Box::new(move |_| {
        let stats = Arc::new(parking_lot::Mutex::new(
            crate::device::TestStreamStats::default(),
        ));
        let (stream, queue) = CaptureStream::with_control(
            crate::format::OPUS_MONO,
            fake_control(behavior, Some(Arc::clone(&stats))),
        );
        if let Ok(mut guard) = opened_ref.lock() {
            guard.push((queue, stats));
        }
        Ok(stream)
    });
    (opener, opened)
}

fn mock_playback_opener(
    behavior: crate::device::TestStreamBehavior,
) -> (OpenPlaybackFn, OpenedStreams) {
    let opened = Arc::new(std::sync::Mutex::new(Vec::new()));
    let opened_ref = Arc::clone(&opened);
    let opener: OpenPlaybackFn = Box::new(move |_| {
        let stats = Arc::new(parking_lot::Mutex::new(
            crate::device::TestStreamStats::default(),
        ));
        let (stream, queue) = PlaybackStream::with_control(
            OPUS_STEREO,
            fake_control(behavior, Some(Arc::clone(&stats))),
        );
        if let Ok(mut guard) = opened_ref.lock() {
            guard.push((queue, stats));
        }
        Ok(stream)
    });
    (opener, opened)
}

#[test]
fn capture_idle_mute_deafen_suspend_and_loopback_transitions_keep_ready_state() {
    let (events, sink) = record_events();
    let (sender, _) = bounded(INCOMING_CAPACITY);
    let (playback_wake, _) = bounded(CONTROL_CAPACITY);
    let (opener, opened) = mock_capture_opener(crate::device::TestStreamBehavior::SupportsPause);
    let pipeline = passthrough_pipeline();
    let mut state = CaptureLoopState::new(
        pipeline,
        sink,
        Arc::new(SharedMeter::default()),
        IncomingVoiceSender { sender },
        playback_wake,
        Arc::new(AtomicBool::new(false)),
        opener,
    );

    let mut now = Instant::now();
    // 未启动采集前处于完全阻塞等待（0 Hz）且没有打开硬件流。
    assert_eq!(next_capture_wait(&state, now), None);
    assert_eq!(opened_count(&opened), 0);

    state.handle_command_at(
        CaptureCommand::Start {
            device: None,
            epoch: 1,
        },
        now,
    );
    assert_eq!(
        next_capture_wait(&state, now),
        Some(Duration::from_millis(CAPTURE_POLL_MS))
    );
    assert!(matches!(
        take_events(&events).as_slice(),
        [AudioEvent::CaptureState { ready: true }]
    ));
    let (cap_queue, cap_stats) = opened_stream(&opened, 0);

    // 推入语音样本进入活跃发言段，再闭麦挂起，核验发送单枚 EOS 尾包且就绪态不误翻。
    for &sample in &speech_frame(0, 0.5) {
        assert!(cap_queue.push(sample).is_ok());
    }
    state.step(now);
    let before_mute = take_events(&events);
    assert!(
        before_mute
            .iter()
            .any(|ev| matches!(ev, AudioEvent::Outbound { data, .. } if !data.is_empty()))
    );

    now += Duration::from_millis(20);
    state.handle_command_at(CaptureCommand::SetMuted(true), now);
    let mute_events = take_events(&events);
    assert_eq!(
        mute_events
            .iter()
            .filter(|ev| matches!(ev, AudioEvent::Outbound { data, .. } if data.is_empty()))
            .count(),
        1,
        "muting active speech must flush one EOS packet"
    );
    assert!(
        !mute_events
            .iter()
            .any(|ev| matches!(ev, AudioEvent::Outbound { data, .. } if !data.is_empty())),
        "muting must discard unencoded audio without emitting tail frames"
    );
    assert!(
        !mute_events
            .iter()
            .any(|ev| matches!(ev, AudioEvent::CaptureState { ready: false })),
        "power-saving suspend must not report capture unavailable"
    );
    // 底层硬件流被暂停且未释放，采集循环切回 0 Hz 阻塞等待。
    assert!(read_stats(&cap_stats).paused);
    assert!(!read_stats(&cap_stats).dropped);
    assert_eq!(opened_count(&opened), 1);
    assert_eq!(next_capture_wait(&state, now), None);

    // 挂起期间切换按住说话状态时，不得误报设备不可用，且保持 0 Hz 阻塞等待。
    state.handle_command_at(CaptureCommand::SetPttMode(true), now);
    state.handle_command_at(CaptureCommand::SetPttActive(false), now);
    let hold_to_talk_events = take_events(&events);
    assert!(
        hold_to_talk_events
            .iter()
            .all(|ev| matches!(ev, AudioEvent::CaptureState { ready: true }))
    );
    assert_eq!(next_capture_wait(&state, now), None);

    // 挂起状态下即使测试队列残留样本，推进 step 也不会消费或外发。
    for &sample in &speech_frame(1, 0.5) {
        assert!(cap_queue.push(sample).is_ok());
    }
    state.step(now);
    assert!(take_events(&events).is_empty());

    // 同时处于禁听态时，仅解除麦克风闭麦仍应保持采集挂起，不恢复硬件流。
    state.handle_command_at(CaptureCommand::SetDeafened(true), now);
    state.handle_command_at(CaptureCommand::SetMuted(false), now);
    assert!(read_stats(&cap_stats).paused);
    assert_eq!(next_capture_wait(&state, now), None);

    // 在禁听态开启麦克风回环测试时立即恢复采集流；退出后继续恢复为挂起。
    state.handle_command_at(CaptureCommand::SetLoopback(true), now);
    assert!(!read_stats(&cap_stats).paused);
    assert!(next_capture_wait(&state, now).is_some());

    state.handle_command_at(CaptureCommand::SetLoopback(false), now);
    assert!(read_stats(&cap_stats).paused);
    assert_eq!(next_capture_wait(&state, now), None);
    assert!(
        !take_events(&events)
            .iter()
            .any(|ev| matches!(ev, AudioEvent::CaptureState { ready: false }))
    );

    // 解除禁听后恢复为活跃采集，手动 Stop 才释放流并上报 ready=false。
    state.handle_command_at(CaptureCommand::SetDeafened(false), now);
    assert!(!read_stats(&cap_stats).paused);
    assert!(next_capture_wait(&state, now).is_some());

    state.handle_command_at(CaptureCommand::Stop, now);
    assert_eq!(next_capture_wait(&state, now), None);
    assert!(read_stats(&cap_stats).dropped);
    assert!(
        take_events(&events)
            .iter()
            .any(|ev| matches!(ev, AudioEvent::CaptureState { ready: false }))
    );
}

#[test]
fn capture_unsupported_pause_releases_and_rebuilds_stream_without_losing_ready_state() {
    let (events, sink) = record_events();
    let (sender, _) = bounded(INCOMING_CAPACITY);
    let (playback_wake, _) = bounded(CONTROL_CAPACITY);
    let (opener, opened) = mock_capture_opener(crate::device::TestStreamBehavior::UnsupportedPause);
    let pipeline = passthrough_pipeline();
    let mut state = CaptureLoopState::new(
        pipeline,
        sink,
        Arc::new(SharedMeter::default()),
        IncomingVoiceSender { sender },
        playback_wake,
        Arc::new(AtomicBool::new(false)),
        opener,
    );

    let now = Instant::now();
    state.handle_command_at(
        CaptureCommand::Start {
            device: None,
            epoch: 1,
        },
        now,
    );
    take_events(&events);

    // 平台不支持 pause（如 Android 输入流）时主动释放硬件流，但保留就绪态并进入 0 Hz 阻塞。
    state.handle_command_at(CaptureCommand::SetMuted(true), now);
    assert_eq!(next_capture_wait(&state, now), None);
    let (_, first_stats) = opened_stream(&opened, 0);
    assert!(read_stats(&first_stats).dropped);
    assert_eq!(opened_count(&opened), 1);
    assert!(
        !take_events(&events)
            .iter()
            .any(|ev| matches!(ev, AudioEvent::CaptureState { ready: false }))
    );

    // 在流已释放挂起期间调整按住说话模式，仍不得向会话上报 ready=false。
    state.handle_command_at(CaptureCommand::SetPttMode(true), now);
    assert!(matches!(
        take_events(&events).as_slice(),
        [AudioEvent::CaptureState { ready: true }]
    ));

    // 取消闭麦时自动重建采集流。
    state.handle_command_at(CaptureCommand::SetMuted(false), now);
    assert!(next_capture_wait(&state, now).is_some());
    assert_eq!(opened_count(&opened), 2);
    let (_, rebuilt_stats) = opened_stream(&opened, 1);
    assert!(!read_stats(&rebuilt_stats).dropped);

    // 暂停或恢复时若底层流返回断流错误，走重建流程而非卡死挂起态。
    let (fail_events, fail_sink) = record_events();
    let (fail_sender, _) = bounded(INCOMING_CAPACITY);
    let (fail_wake, _) = bounded(CONTROL_CAPACITY);
    let (fail_opener, fail_opened) = mock_capture_opener(
        crate::device::TestStreamBehavior::FailResume(StreamErrorKind::Disconnected),
    );
    let fail_pipeline = passthrough_pipeline();
    let mut fail_state = CaptureLoopState::new(
        fail_pipeline,
        fail_sink,
        Arc::new(SharedMeter::default()),
        IncomingVoiceSender {
            sender: fail_sender,
        },
        fail_wake,
        Arc::new(AtomicBool::new(false)),
        fail_opener,
    );
    fail_state.handle_command_at(
        CaptureCommand::Start {
            device: None,
            epoch: 1,
        },
        now,
    );
    fail_state.handle_command_at(CaptureCommand::SetMuted(true), now);
    let (_, failed_pause_stats) = opened_stream(&fail_opened, 0);
    assert!(read_stats(&failed_pause_stats).paused);
    take_events(&fail_events);

    fail_state.handle_command_at(CaptureCommand::SetMuted(false), now);
    assert_eq!(opened_count(&fail_opened), 2);
    let (_, rebuilt_after_fail_stats) = opened_stream(&fail_opened, 1);
    assert!(read_stats(&failed_pause_stats).dropped);
    assert!(!read_stats(&rebuilt_after_fail_stats).paused);
    let rebuild_events = take_events(&fail_events);
    assert!(
        rebuild_events
            .iter()
            .any(|ev| matches!(ev, AudioEvent::CaptureState { ready: true }))
    );
}

#[test]
fn capture_recovery_backoff_uses_exact_deadline_and_never_when_exhausted() {
    let (events, sink) = record_events();
    let (sender, _) = bounded(INCOMING_CAPACITY);
    let (playback_wake, _) = bounded(CONTROL_CAPACITY);
    let pipeline = passthrough_pipeline();
    let mut state = CaptureLoopState::new(
        pipeline,
        sink,
        Arc::new(SharedMeter::default()),
        IncomingVoiceSender { sender },
        playback_wake,
        Arc::new(AtomicBool::new(false)),
        Box::new(|_| Err(AudioError::Device("busy".into()))),
    );

    let mut now = Instant::now();
    state.handle_command_at(
        CaptureCommand::Start {
            device: None,
            epoch: 1,
        },
        now,
    );
    let retry_deadlines = crate::recovery::RECOVERY_BACKOFF;
    for (idx, &backoff) in retry_deadlines.iter().enumerate() {
        assert_eq!(next_capture_wait(&state, now), Some(backoff));
        assert!(
            !take_events(&events)
                .iter()
                .any(|ev| matches!(ev, AudioEvent::Error { .. })),
            "transient retry {idx} must not emit an error before the budget is exhausted"
        );
        now += backoff;
        state.step(now);
    }
    let exhausted_events = take_events(&events);
    assert_eq!(
        exhausted_events
            .iter()
            .filter(|ev| matches!(
                ev,
                AudioEvent::Error {
                    stage: AudioStage::Capture,
                    ..
                }
            ))
            .count(),
        1,
        "exhausting retries must surface exactly one capture error"
    );
    assert_eq!(next_capture_wait(&state, now), None);
}

#[test]
fn playback_idle_deafen_and_silence_suspend_and_wakeup_without_losing_ready_or_clipping() {
    let (events, sink) = record_events();
    let level_readings = Arc::new(std::sync::Mutex::new(Vec::<LevelReading>::new()));
    let levels: LevelSink = {
        let level_readings = Arc::clone(&level_readings);
        Arc::new(move |reading| {
            if let Ok(mut guard) = level_readings.lock() {
                guard.push(reading);
            }
        })
    };
    let meter = Arc::new(SharedMeter::default());
    meter.set_epoch(Some(1));
    let (opener, opened) = mock_playback_opener(crate::device::TestStreamBehavior::SupportsPause);
    let mut now = Instant::now();
    let mut state = PlaybackLoopState::new(
        sink,
        levels,
        Arc::clone(&meter),
        Arc::new(AtomicBool::new(false)),
        now,
        opener,
    );

    // 未启动播放前处于 0 Hz 阻塞等待且没有打开硬件流。
    assert_eq!(next_playback_wait(&state, now), None);
    assert_eq!(opened_count(&opened), 0);

    state.handle_command(
        PlaybackCommand::Start {
            device: None,
            epoch: 1,
        },
        now,
    );
    state.step(now);
    assert!(matches!(
        take_events(&events).as_slice(),
        [AudioEvent::PlaybackState { ready: true }]
    ));
    let (play_queue, play_stats) = opened_stream(&opened, 0);
    assert!(!read_stats(&play_stats).paused);
    assert!(!play_queue.is_empty());

    // 连续静默未满 12 秒时不挂起，满 12 秒后暂停底层播放流并切回 never() 阻塞。
    assert_eq!(PLAYBACK_SILENCE_SUSPEND, Duration::from_secs(12));
    while play_queue.pop().is_some() {}
    now += PLAYBACK_SILENCE_SUSPEND - Duration::from_millis(1);
    state.step(now);
    assert!(!read_stats(&play_stats).paused);

    while play_queue.pop().is_some() {}
    now += Duration::from_millis(1);
    state.step(now);
    assert!(read_stats(&play_stats).paused);
    assert!(!read_stats(&play_stats).dropped);
    assert_eq!(opened_count(&opened), 1);
    assert_eq!(next_playback_wait(&state, now), None);
    assert!(
        !take_events(&events)
            .iter()
            .any(|ev| matches!(ev, AudioEvent::PlaybackState { ready: false }))
    );

    // 处于禁听态时远端语音被丢弃，不唤醒播放流；但本地回环帧会立即唤醒并先喂入首轮帧。
    state.handle_command(PlaybackCommand::SetDeafened(true), now);
    let remote_pkt = encode_speech_packet(0, 0.5);
    state.pipeline.push_incoming(
        VoiceFrame {
            client_id: 7,
            codec: VOICE_CODEC,
            seq: 0,
            received_at: now,
            is_end_of_stream: false,
            data: remote_pkt.clone(),
        },
        now,
    );
    state.step(now);
    assert!(read_stats(&play_stats).paused);
    assert_eq!(opened_count(&opened), 1);

    for seq in 0..3u16 {
        let pkt = encode_speech_packet(seq as usize, 0.5);
        state.pipeline.push_incoming(
            VoiceFrame {
                client_id: LOOPBACK_CLIENT_ID,
                codec: VOICE_CODEC,
                seq,
                received_at: now + Duration::from_millis(u64::from(seq) * 20),
                is_end_of_stream: false,
                data: pkt,
            },
            now,
        );
    }
    state.step(now);
    assert!(!read_stats(&play_stats).paused);
    assert_eq!(opened_count(&opened), 1);
    assert!(
        !play_queue.is_empty(),
        "first mix ticks must be pushed before resuming stream"
    );
    let mut loopback_audible = false;
    while let Some(sample) = play_queue.pop() {
        if sample.abs() > 0.001 {
            loopback_audible = true;
        }
    }
    assert!(loopback_audible, "loopback wakeup must produce audible PCM");

    // 结束回环流并等排空后，由于仍处于禁听态，应自动重新挂起。
    state.pipeline.push_incoming(
        VoiceFrame {
            client_id: LOOPBACK_CLIENT_ID,
            codec: VOICE_CODEC,
            seq: 3,
            received_at: now + Duration::from_millis(60),
            is_end_of_stream: true,
            data: Vec::new(),
        },
        now,
    );
    for _ in 0..10 {
        while play_queue.pop().is_some() {}
        now += Duration::from_millis(PLAYBACK_POLL_MS);
        state.step(now);
    }
    now += PLAYBACK_DEAFEN_TAIL_DRAIN;
    while play_queue.pop().is_some() {}
    state.step(now);
    assert!(read_stats(&play_stats).paused);
    assert_eq!(next_playback_wait(&state, now), None);

    // 退出禁听但无待播数据时保持挂起，直到收到远端新语音帧才瞬时恢复并推送首帧。
    state.handle_command(PlaybackCommand::SetDeafened(false), now);
    state.step(now);
    assert!(read_stats(&play_stats).paused);
    assert_eq!(next_playback_wait(&state, now), None);

    for seq in 0..3u16 {
        let pkt = encode_speech_packet(seq as usize, 0.5);
        state.pipeline.push_incoming(
            VoiceFrame {
                client_id: 7,
                codec: VOICE_CODEC,
                seq,
                received_at: now + Duration::from_millis(u64::from(seq) * 20),
                is_end_of_stream: false,
                data: pkt,
            },
            now,
        );
    }
    state.step(now);
    assert!(!read_stats(&play_stats).paused);
    assert!(next_playback_wait(&state, now).is_some());
    let mut remote_audible = false;
    while let Some(sample) = play_queue.pop() {
        if sample.abs() > 0.001 {
            remote_audible = true;
        }
    }
    assert!(
        remote_audible,
        "incoming voice wakeup must immediately mix audible PCM"
    );
    let talker_events = take_events(&events);
    assert!(
        talker_events
            .iter()
            .any(|ev| matches!(ev, AudioEvent::Talkers { client_ids } if client_ids == &vec![7]))
    );

    // 远端说话过程中点击禁听：立即清空说话人与输出缓冲并挂起流，且 ready 不误翻。
    now += Duration::from_millis(PLAYBACK_POLL_MS);
    state.handle_command(PlaybackCommand::SetDeafened(true), now);
    assert!(read_stats(&play_stats).paused);
    assert_eq!(play_queue.len(), 0);
    let deafen_events = take_events(&events);
    assert!(
        deafen_events
            .iter()
            .any(|ev| matches!(ev, AudioEvent::Talkers { client_ids } if client_ids.is_empty()))
    );
    assert!(
        !deafen_events
            .iter()
            .any(|ev| matches!(ev, AudioEvent::PlaybackState { ready: false }))
    );
}

#[test]
fn playback_unsupported_pause_releases_and_rebuilds_on_incoming_voice() {
    let (events, sink) = record_events();
    let (opener, opened) =
        mock_playback_opener(crate::device::TestStreamBehavior::UnsupportedPause);
    let now = Instant::now();
    let mut state = PlaybackLoopState::new(
        sink,
        Arc::new(|_| {}),
        Arc::new(SharedMeter::default()),
        Arc::new(AtomicBool::new(false)),
        now,
        opener,
    );

    state.handle_command(
        PlaybackCommand::Start {
            device: None,
            epoch: 1,
        },
        now,
    );
    take_events(&events);

    // 后端不支持 pause 时释放输出流但保留就绪态，收到远端语音帧后自动重建并立即混音。
    state.handle_command(PlaybackCommand::SetDeafened(true), now);
    assert_eq!(next_playback_wait(&state, now), None);
    let (_, first_stats) = opened_stream(&opened, 0);
    assert!(read_stats(&first_stats).dropped);
    assert_eq!(opened_count(&opened), 1);
    assert!(
        !take_events(&events)
            .iter()
            .any(|ev| matches!(ev, AudioEvent::PlaybackState { ready: false }))
    );

    state.handle_command(PlaybackCommand::SetDeafened(false), now);
    state.step(now);
    assert_eq!(next_playback_wait(&state, now), None);
    assert_eq!(opened_count(&opened), 1);

    for seq in 0..3u16 {
        let pkt = encode_speech_packet(seq as usize, 0.5);
        state.pipeline.push_incoming(
            VoiceFrame {
                client_id: 9,
                codec: VOICE_CODEC,
                seq,
                received_at: now + Duration::from_millis(u64::from(seq) * 20),
                is_end_of_stream: false,
                data: pkt,
            },
            now,
        );
    }
    state.step(now);
    assert_eq!(opened_count(&opened), 2);
    let (queue, rebuilt_stats) = opened_stream(&opened, 1);
    assert!(!read_stats(&rebuilt_stats).dropped);
    assert!(!read_stats(&rebuilt_stats).paused);
    assert!(!queue.is_empty());
    assert!(next_playback_wait(&state, now).is_some());
}

#[test]
fn playback_loop_selects_commands_before_full_incoming_queue() {
    let (cmd_tx, cmd_rx) = bounded(CONTROL_CAPACITY);
    let (inc_tx, inc_rx) = bounded(INCOMING_CAPACITY);
    let inc_probe = inc_rx.clone();
    let now = Instant::now();

    // 在进入 playback_loop 前先将 incoming 写满，确定性验证有界隔离与命令优先级。
    for seq in 0..INCOMING_CAPACITY {
        assert!(
            inc_tx
                .try_send(VoiceFrame {
                    client_id: 1,
                    codec: VOICE_CODEC,
                    seq: seq as u16,
                    received_at: now,
                    is_end_of_stream: false,
                    data: vec![0xF8, 0xFF, 0xFE],
                })
                .is_ok()
        );
    }
    assert!(matches!(
        inc_tx.try_send(VoiceFrame {
            client_id: 1,
            codec: VOICE_CODEC,
            seq: 999,
            received_at: now,
            is_end_of_stream: false,
            data: vec![0xF8, 0xFF, 0xFE],
        }),
        Err(TrySendError::Full(_))
    ));

    let (dev_tx, dev_rx) = bounded(1);
    assert!(cmd_tx.try_send(PlaybackCommand::GetDevice(dev_tx)).is_ok());
    assert!(cmd_tx.try_send(PlaybackCommand::Shutdown).is_ok());

    playback_loop(
        cmd_rx,
        inc_rx,
        Arc::new(|_| {}),
        Arc::new(|_| {}),
        Arc::new(SharedMeter::default()),
        Arc::new(AtomicBool::new(false)),
        Arc::new(AtomicBool::new(false)),
    );

    assert_eq!(dev_rx.try_recv(), Ok(None));
    assert_eq!(
        inc_probe.len(),
        INCOMING_CAPACITY,
        "select_biased! must handle queued commands before draining incoming frames"
    );
}

#[test]
fn playback_loop_prioritizes_commands_over_incoming_flood_and_wakes_for_mic_meter() {
    let (cmd_tx, cmd_rx) = bounded(CONTROL_CAPACITY);
    let (inc_tx, inc_rx) = bounded(INCOMING_CAPACITY);
    let meter = Arc::new(SharedMeter::default());
    meter.set_epoch(Some(1));
    let wake_queued = Arc::new(AtomicBool::new(false));
    let (levels_tx, levels_rx) = bounded(16);

    let handle = thread::Builder::new()
        .name("test-playback".into())
        .spawn({
            let meter = Arc::clone(&meter);
            let wake_queued = Arc::clone(&wake_queued);
            move || {
                playback_loop(
                    cmd_rx,
                    inc_rx,
                    Arc::new(|_| {}),
                    Arc::new(move |reading| {
                        let _ = levels_tx.try_send(reading);
                    }),
                    meter,
                    wake_queued,
                    Arc::new(AtomicBool::new(false)),
                );
            }
        })
        .unwrap_or_else(|err| panic!("failed to spawn test playback thread: {err}"));

    // 1. 无设备启动且无活跃电平时处于阻塞等待；收到 SyncMeter 后瞬时唤醒并上报非零麦克风电平。
    meter.store_mic(1, 0.42);
    assert!(cmd_tx.try_send(PlaybackCommand::SyncMeter).is_ok());
    let reading = levels_rx
        .recv_timeout(Duration::from_secs(2))
        .unwrap_or_else(|err| panic!("expected meter reading after SyncMeter: {err}"));
    assert_eq!(reading.connection_epoch, 1);
    assert!((reading.mic - 0.42).abs() < 1e-6);

    // 2. 在持续 incoming 洪峰下，控制通道上的查询与停机指令仍不被阻塞或饿死。
    let flood_stop = Arc::new(AtomicBool::new(false));
    let (flood_ready_tx, flood_ready_rx) = bounded(1);
    let flood_handle = thread::Builder::new()
        .name("test-incoming-flood".into())
        .spawn({
            let flood_stop = Arc::clone(&flood_stop);
            move || {
                let now = Instant::now();
                let mut seq: u16 = 0;
                let mut sent: usize = 0;
                let mut notified = false;
                while !flood_stop.load(Ordering::Acquire) {
                    let frame = VoiceFrame {
                        client_id: 1,
                        codec: VOICE_CODEC,
                        seq,
                        received_at: now,
                        is_end_of_stream: false,
                        data: vec![0xF8, 0xFF, 0xFE],
                    };
                    seq = seq.wrapping_add(1);
                    if inc_tx.send(frame).is_err() {
                        break;
                    }
                    sent += 1;
                    if !notified && sent >= INCOMING_CAPACITY {
                        let _ = flood_ready_tx.try_send(());
                        notified = true;
                    }
                }
            }
        })
        .unwrap_or_else(|err| panic!("failed to spawn test incoming flood thread: {err}"));

    assert!(
        flood_ready_rx.recv_timeout(Duration::from_secs(2)).is_ok(),
        "incoming flood producer failed to saturate channel"
    );

    for _ in 0..8 {
        let (dev_tx, dev_rx) = bounded(1);
        assert!(cmd_tx.try_send(PlaybackCommand::GetDevice(dev_tx)).is_ok());
        assert_eq!(
            dev_rx
                .recv_timeout(Duration::from_secs(2))
                .unwrap_or_else(|err| {
                    panic!("control command starved by incoming flood: {err}")
                }),
            None
        );
    }

    assert!(cmd_tx.try_send(PlaybackCommand::Shutdown).is_ok());
    assert!(handle.join().is_ok());
    flood_stop.store(true, Ordering::Release);
    assert!(flood_handle.join().is_ok());
}

#[test]
fn suspended_playback_drains_mic_meter_silence_tail_before_parking() {
    let level_readings = Arc::new(std::sync::Mutex::new(Vec::<LevelReading>::new()));
    let levels: LevelSink = {
        let level_readings = Arc::clone(&level_readings);
        Arc::new(move |reading| {
            if let Ok(mut guard) = level_readings.lock() {
                guard.push(reading);
            }
        })
    };
    let meter = Arc::new(SharedMeter::default());
    meter.set_epoch(Some(1));
    let (opener, opened) = mock_playback_opener(crate::device::TestStreamBehavior::SupportsPause);
    let mut now = Instant::now();
    let mut state = PlaybackLoopState::new(
        Arc::new(|_| {}),
        levels,
        Arc::clone(&meter),
        Arc::new(AtomicBool::new(false)),
        now,
        opener,
    );

    state.handle_command(
        PlaybackCommand::Start {
            device: None,
            epoch: 1,
        },
        now,
    );
    state.step(now);
    let (play_queue, play_stats) = opened_stream(&opened, 0);
    while play_queue.pop().is_some() {}
    now += PLAYBACK_SILENCE_SUSPEND;
    state.step(now);
    assert!(read_stats(&play_stats).paused);
    assert_eq!(next_playback_wait(&state, now), None);
    if let Ok(mut guard) = level_readings.lock() {
        guard.clear();
    }

    // 播放流已静默挂起时，麦克风突发输入随后立刻停止：必须持续推送完整零值尾帧把前端历史波形推平后再回 0 Hz。
    now += crate::level::METER_INTERVAL;
    meter.store_mic(1, 0.75);
    state.handle_command(PlaybackCommand::SyncMeter, now);
    state.step(now);
    assert!(
        next_playback_wait(&state, now).is_some(),
        "meter tail must schedule wakeups"
    );

    meter.store_mic(1, 0.0);
    for tick in 0..30 {
        assert!(
            next_playback_wait(&state, now).is_some(),
            "must keep waking until silence tail drains (tick {tick})"
        );
        now += crate::level::METER_INTERVAL;
        state.step(now);
    }

    assert_eq!(next_playback_wait(&state, now), None);
    let captured = match level_readings.lock() {
        Ok(guard) => guard.clone(),
        Err(_) => panic!("readings lock poisoned"),
    };
    assert_eq!(captured.len(), 31);
    assert!((captured[0].mic - 0.75).abs() < 1e-6);
    assert!(
        captured[1..]
            .iter()
            .all(|r| r.mic == 0.0 && r.received == 0.0)
    );
}

#[test]
fn capture_reports_opened_stable_key_reroute_and_updates_mic_gain() {
    let (events, sink) = record_events();
    let (sender, _) = bounded(INCOMING_CAPACITY);
    let (playback_wake, _) = bounded(CONTROL_CAPACITY);
    let opener: OpenCaptureFn = Box::new(|_| {
        let (stream, _) = CaptureStream::with_control_and_stable_key(
            crate::format::OPUS_MONO,
            Some("android:bluetooth:headset:AA:BB:AirPods".into()),
            fake_control(crate::device::TestStreamBehavior::SupportsPause, None),
        );
        Ok(stream)
    });
    let pipeline = passthrough_pipeline();
    let mut state = CaptureLoopState::new(
        pipeline,
        sink,
        Arc::new(SharedMeter::default()),
        IncomingVoiceSender { sender },
        playback_wake,
        Arc::new(AtomicBool::new(false)),
        opener,
    );
    let now = Instant::now();

    state.handle_command_at(CaptureCommand::SetMicGainDb(11), now);
    let (reply_tx, reply_rx) = bounded(1);
    state.handle_command_at(CaptureCommand::GetMicGainDb(reply_tx), now);
    assert_eq!(reply_rx.try_recv(), Ok(11));

    state.handle_command_at(
        CaptureCommand::Start {
            device: None,
            epoch: 1,
        },
        now,
    );
    let start_events = take_events(&events);
    assert!(matches!(
        start_events.as_slice(),
        [
            AudioEvent::CaptureDeviceChanged {
                stable_key: Some(key)
            },
            AudioEvent::CaptureState { ready: true }
        ] if key == "android:bluetooth:headset:AA:BB:AirPods"
    ));

    // 系统默认路由下宿主自动重路由输入流时，通知会话层重新解析默认物理麦克风。
    state.handle_stream_error(
        StreamError {
            kind: StreamErrorKind::DeviceChanged,
            message: "rerouted".into(),
        },
        now,
    );
    assert!(matches!(
        take_events(&events).as_slice(),
        [AudioEvent::CaptureDeviceChanged { stable_key: None }]
    ));
}

#[test]
fn two_frame_preroll_three_packet_burst_passes_pacer_and_loopback_without_drops() {
    let (mut state, incoming, events) = loopback_state();
    let t0 = Instant::now();
    state.handle_command_at(CaptureCommand::SetNoiseSuppression(false), t0);
    state.handle_command_at(
        CaptureCommand::SetVad {
            threshold: 0.05,
            hangover_frames: 2,
        },
        t0,
    );

    // 1. 常规外发路径：3 帧低幅值起音（保留最近 2 帧 preroll）+ 1 帧触发 + 2 帧续说 + 3 帧静默。
    //    每次推进 20 ms 调用真实 `step()`，验证 VoicePacer 平滑按 20 ms 节拍逐包送出全部 2(preroll)+3(speech)+2(hangover)+1(EOS) 共 8 包零丢包。
    let mut now = t0;
    let step_dt = Duration::from_millis(20);
    for i in 0..3 {
        state
            .pipeline
            .push_capture(&speech_frame(i, 0.02), crate::format::OPUS_MONO);
        state.step(now);
        now += step_dt;
    }
    assert_eq!(outbound_count(&events), 0);

    for i in 3..6 {
        state
            .pipeline
            .push_capture(&speech_frame(i, 0.25), crate::format::OPUS_MONO);
        state.step(now);
        now += step_dt;
    }
    let quiet = vec![0.0_f32; crate::format::FRAME_SAMPLES_PER_CHANNEL];
    for _ in 0..6 {
        state
            .pipeline
            .push_capture(&quiet, crate::format::OPUS_MONO);
        state.step(now);
        now += step_dt;
    }

    let outbound: Vec<Vec<u8>> = events
        .lock()
        .unwrap()
        .iter()
        .filter_map(|ev| match ev {
            AudioEvent::Outbound { data, .. } => Some(data.clone()),
            _ => None,
        })
        .collect();
    let audio_packets = outbound.iter().filter(|d| !d.is_empty()).count();
    let eos_packets = outbound.iter().filter(|d| d.is_empty()).count();
    assert_eq!(
        audio_packets, 7,
        "expected 2 preroll + 3 speech + 2 hangover = 7 non-empty packets without drops, got {audio_packets}"
    );
    assert_eq!(eos_packets, 1, "expected 1 EOS packet at talkspurt end");

    // 2. 测试麦克风回环路径：同样经 2 帧 preroll + 触发突发，验证回环序号严格连续零缺口。
    state.enter_loopback(now);
    state.pipeline.set_noise_suppression(false);
    state.pipeline.set_vad_config(0.05, 2);
    for i in 0..2 {
        state
            .pipeline
            .push_capture(&speech_frame(i, 0.02), crate::format::OPUS_MONO);
        state.step(now);
        now += step_dt;
    }
    state
        .pipeline
        .push_capture(&speech_frame(2, 0.25), crate::format::OPUS_MONO);
    for _ in 0..3 {
        state.step(now);
        now += step_dt;
    }
    state.step(now + LOOPBACK_DELAY + step_dt);
    let frames = drain_loopback_frames(&incoming);
    assert_eq!(
        frames.len(),
        3,
        "loopback must deliver all 2 preroll + 1 trigger packets intact"
    );
    for (expected_seq, frame) in frames.iter().enumerate() {
        assert_eq!(frame.seq, expected_seq as u16);
        assert!(!frame.is_end_of_stream);
    }
}

#[test]
fn playback_cue_warmup_deafen_bypass_disconnect_completion_and_device_switch() {
    let (events, sink) = record_events();
    let (opener, opened) = mock_playback_opener(crate::device::TestStreamBehavior::SupportsPause);
    let mut now = Instant::now();
    let mut state = PlaybackLoopState::new(
        sink,
        Arc::new(|_| {}),
        Arc::new(SharedMeter::default()),
        Arc::new(AtomicBool::new(false)),
        now,
        opener,
    );
    let cue: Arc<[f32]> = vec![0.4f32; MIX_SAMPLES_PER_CHANNEL * 2 * 4].into();

    // 1. Disconnected ephemeral cue preview opens stream with warmup and auto-closes after tail drain.
    state.handle_command(
        PlaybackCommand::PlayCue {
            group: crate::cues::CueGroup::Channel,
            samples: Arc::clone(&cue),
            gain: 0.8,
            bypass_deafen: false,
        },
        now,
    );
    assert_eq!(opened_count(&opened), 1);
    assert!(state.cue_ephemeral_active);
    let (preview_queue, preview_stats) = opened_stream(&opened, 0);
    // Warmup emits silence first before cue audio enters queue.
    state.step(now);
    assert!(!preview_queue.is_empty());
    let mut saw_silence_prefix = true;
    for _ in 0..MIX_SAMPLES_PER_CHANNEL * 2 {
        if let Some(s) = preview_queue.pop()
            && s != 0.0
        {
            saw_silence_prefix = false;
        }
    }
    assert!(
        saw_silence_prefix,
        "cold-start cue must start with micro-silence warmup"
    );

    // Device switch preserves queued cue and reopens stream.
    state.handle_command(
        PlaybackCommand::SetDevice {
            device: Some("usb-out".into()),
        },
        now,
    );
    assert_eq!(opened_count(&opened), 2);
    assert!(state.pipeline.has_active_cues());
    let (switched_queue, switched_stats) = opened_stream(&opened, 1);

    for _ in 0..20 {
        while switched_queue.pop().is_some() {}
        now += Duration::from_millis(PLAYBACK_POLL_MS);
        state.step(now);
    }
    now += PLAYBACK_DEAFEN_TAIL_DRAIN;
    state.step(now);
    assert!(read_stats(&switched_stats).dropped);
    assert!(!state.cue_ephemeral_active);
    assert!(read_stats(&preview_stats).dropped);
    take_events(&events);

    // 2. Active session deafen with speaker_mute bypass keeps stream alive until cue finishes + tail drain.
    state.handle_command(
        PlaybackCommand::Start {
            device: None,
            epoch: 1,
        },
        now,
    );
    let (session_queue, session_stats) = opened_stream(&opened, 2);
    state.handle_command(PlaybackCommand::SetDeafened(true), now);
    state.handle_command(
        PlaybackCommand::PlayCue {
            group: crate::cues::CueGroup::Speaker,
            samples: Arc::clone(&cue),
            gain: 1.0,
            bypass_deafen: true,
        },
        now,
    );
    state.step(now);
    assert!(!read_stats(&session_stats).paused);
    let mut bypass_audible = false;
    for _ in 0..20 {
        while let Some(s) = session_queue.pop() {
            if s.abs() > 0.05 {
                bypass_audible = true;
            }
        }
        now += Duration::from_millis(PLAYBACK_POLL_MS);
        state.step(now);
    }
    assert!(bypass_audible, "speaker_mute cue must play while deafened");
    now += PLAYBACK_DEAFEN_TAIL_DRAIN;
    state.step(now);
    assert!(read_stats(&session_stats).paused);

    // 3. Disconnect via StopSession allows in-flight disconnect cue to finish on the same stream.
    state.handle_command(PlaybackCommand::SetDeafened(false), now);
    state.handle_command(
        PlaybackCommand::PlayCue {
            group: crate::cues::CueGroup::Connection,
            samples: Arc::clone(&cue),
            gain: 1.0,
            bypass_deafen: true,
        },
        now,
    );
    state.handle_command(PlaybackCommand::StopSession, now);
    assert!(!state.want_active);
    assert!(state.cue_ephemeral_active);
    assert!(!read_stats(&session_stats).dropped);
    assert!(state.pipeline.has_active_cues());
    for _ in 0..20 {
        while session_queue.pop().is_some() {}
        now += Duration::from_millis(PLAYBACK_POLL_MS);
        state.step(now);
    }
    now += PLAYBACK_DEAFEN_TAIL_DRAIN;
    state.step(now);
    assert!(read_stats(&session_stats).dropped);
    assert!(!state.cue_ephemeral_active);
    assert_eq!(state.converted.capacity(), 0);
}

#[test]
fn device_change_wakes_failed_capture_and_playback_after_debounce() {
    // 1. Capture: exhaust backoff -> Failed -> DeviceChanged -> wakes after debounce.
    let (cap_events, cap_sink) = record_events();
    let (sender, _) = bounded(INCOMING_CAPACITY);
    let (playback_wake, _) = bounded(CONTROL_CAPACITY);
    let cap_available = Arc::new(AtomicBool::new(false));
    let cap_opened = Arc::new(std::sync::Mutex::new(Vec::new()));
    let cap_opener: OpenCaptureFn = {
        let cap_available = Arc::clone(&cap_available);
        let cap_opened = Arc::clone(&cap_opened);
        Box::new(move |_| {
            if !cap_available.load(Ordering::Acquire) {
                return Err(AudioError::Device("no input device".into()));
            }
            let stats = Arc::new(parking_lot::Mutex::new(
                crate::device::TestStreamStats::default(),
            ));
            let (stream, queue) = CaptureStream::with_control(
                crate::format::OPUS_MONO,
                fake_control(
                    crate::device::TestStreamBehavior::SupportsPause,
                    Some(Arc::clone(&stats)),
                ),
            );
            if let Ok(mut guard) = cap_opened.lock() {
                guard.push((queue, stats));
            }
            Ok(stream)
        })
    };
    let cap_flags = Arc::new(AtomicU8::new(0));
    let mut cap_state = CaptureLoopState::new(
        passthrough_pipeline(),
        cap_sink,
        Arc::new(SharedMeter::default()),
        IncomingVoiceSender { sender },
        playback_wake,
        Arc::new(AtomicBool::new(false)),
        cap_opener,
    )
    .with_device_change(Arc::clone(&cap_flags), Box::new(|_| true));

    let mut now = Instant::now();
    cap_state.handle_command_at(
        CaptureCommand::Start {
            device: None,
            epoch: 1,
        },
        now,
    );
    for &backoff in &crate::recovery::RECOVERY_BACKOFF {
        now += backoff;
        cap_state.step(now);
    }
    assert_eq!(cap_state.recovery, RecoveryState::Failed);
    assert_eq!(next_capture_wait(&cap_state, now), None);
    take_events(&cap_events);

    cap_available.store(true, Ordering::Release);
    cap_flags.store(CAPTURE_FLAG_INPUT_CHANGE, Ordering::Release);
    cap_state.handle_command_at(CaptureCommand::DeviceChanged, now);
    assert_eq!(
        cap_flags.load(Ordering::Acquire),
        0,
        "handling DeviceChanged must clear coalescing flags"
    );
    assert_eq!(
        next_capture_wait(&cap_state, now),
        Some(DEVICE_CHANGE_DEBOUNCE)
    );

    cap_state.step(now + DEVICE_CHANGE_DEBOUNCE - Duration::from_millis(1));
    assert_eq!(opened_count(&cap_opened), 0);

    now += DEVICE_CHANGE_DEBOUNCE;
    cap_state.step(now);
    assert_eq!(opened_count(&cap_opened), 1);
    assert!(cap_state.stream.is_some());
    assert!(
        take_events(&cap_events)
            .iter()
            .any(|ev| matches!(ev, AudioEvent::CaptureState { ready: true }))
    );

    // 2. Playback: exhaust backoff -> Failed -> DeviceChanged -> wakes after debounce.
    let (play_events, play_sink) = record_events();
    let play_available = Arc::new(AtomicBool::new(false));
    let play_opened = Arc::new(std::sync::Mutex::new(Vec::new()));
    let play_opener: OpenPlaybackFn = {
        let play_available = Arc::clone(&play_available);
        let play_opened = Arc::clone(&play_opened);
        Box::new(move |_| {
            if !play_available.load(Ordering::Acquire) {
                return Err(AudioError::Device("no output device".into()));
            }
            let stats = Arc::new(parking_lot::Mutex::new(
                crate::device::TestStreamStats::default(),
            ));
            let (stream, queue) = PlaybackStream::with_control(
                OPUS_STEREO,
                fake_control(
                    crate::device::TestStreamBehavior::SupportsPause,
                    Some(Arc::clone(&stats)),
                ),
            );
            if let Ok(mut guard) = play_opened.lock() {
                guard.push((queue, stats));
            }
            Ok(stream)
        })
    };
    let play_queued = Arc::new(AtomicBool::new(false));
    let mut play_state = PlaybackLoopState::new(
        play_sink,
        Arc::new(|_| {}),
        Arc::new(SharedMeter::default()),
        Arc::new(AtomicBool::new(false)),
        now,
        play_opener,
    )
    .with_device_change(Arc::clone(&play_queued), Box::new(|_| true));

    play_state.handle_command(
        PlaybackCommand::Start {
            device: None,
            epoch: 1,
        },
        now,
    );
    for &backoff in &crate::recovery::RECOVERY_BACKOFF {
        now += backoff;
        play_state.step(now);
    }
    assert_eq!(play_state.recovery, RecoveryState::Failed);
    assert_eq!(next_playback_wait(&play_state, now), None);
    take_events(&play_events);

    play_available.store(true, Ordering::Release);
    play_queued.store(true, Ordering::Release);
    play_state.handle_command(PlaybackCommand::DeviceChanged, now);
    assert!(!play_queued.load(Ordering::Acquire));
    assert_eq!(
        next_playback_wait(&play_state, now),
        Some(DEVICE_CHANGE_DEBOUNCE)
    );

    play_state.step(now + DEVICE_CHANGE_DEBOUNCE - Duration::from_millis(1));
    assert_eq!(opened_count(&play_opened), 0);

    now += DEVICE_CHANGE_DEBOUNCE;
    play_state.step(now);
    assert_eq!(opened_count(&play_opened), 1);
    assert!(play_state.stream.is_some());
    assert!(
        take_events(&play_events)
            .iter()
            .any(|ev| matches!(ev, AudioEvent::PlaybackState { ready: true }))
    );
}

#[test]
fn device_change_does_not_wake_permission_denied_capture_or_playback() {
    let mut now = Instant::now();

    // 1. Capture permission denied must not wake on DeviceChanged, but explicit SetDevice resets it.
    let (sender, _) = bounded(INCOMING_CAPACITY);
    let (playback_wake, _) = bounded(CONTROL_CAPACITY);
    let cap_allow = Arc::new(AtomicBool::new(false));
    let cap_attempts = Arc::new(std::sync::atomic::AtomicUsize::new(0));
    let cap_opener: OpenCaptureFn = {
        let cap_allow = Arc::clone(&cap_allow);
        let cap_attempts = Arc::clone(&cap_attempts);
        Box::new(move |_| {
            cap_attempts.fetch_add(1, Ordering::AcqRel);
            if !cap_allow.load(Ordering::Acquire) {
                return Err(AudioError::PermissionDenied("mic denied".into()));
            }
            let (stream, _) = CaptureStream::with_control(
                crate::format::OPUS_MONO,
                fake_control(crate::device::TestStreamBehavior::SupportsPause, None),
            );
            Ok(stream)
        })
    };
    let cap_flags = Arc::new(AtomicU8::new(0));
    let mut cap_state = CaptureLoopState::new(
        passthrough_pipeline(),
        Arc::new(|_| {}),
        Arc::new(SharedMeter::default()),
        IncomingVoiceSender { sender },
        playback_wake,
        Arc::new(AtomicBool::new(false)),
        cap_opener,
    )
    .with_device_change(Arc::clone(&cap_flags), Box::new(|_| true));

    cap_state.handle_command_at(
        CaptureCommand::Start {
            device: None,
            epoch: 1,
        },
        now,
    );
    assert!(cap_state.permission_denied);
    assert_eq!(cap_state.recovery, RecoveryState::Failed);
    assert_eq!(cap_attempts.load(Ordering::Acquire), 1);

    cap_allow.store(true, Ordering::Release);
    cap_flags.store(CAPTURE_FLAG_INPUT_CHANGE, Ordering::Release);
    cap_state.handle_command_at(CaptureCommand::DeviceChanged, now);
    assert_eq!(cap_flags.load(Ordering::Acquire), 0);
    assert_eq!(cap_state.recovery, RecoveryState::Failed);
    assert_eq!(next_capture_wait(&cap_state, now), None);

    now += DEVICE_CHANGE_DEBOUNCE;
    cap_state.step(now);
    assert!(cap_state.stream.is_none());
    assert_eq!(cap_attempts.load(Ordering::Acquire), 1);

    // Explicit SetDevice clears permission_denied and opens the stream.
    cap_state.handle_command_at(CaptureCommand::SetDevice { device: None }, now);
    assert!(!cap_state.permission_denied);
    assert!(cap_state.stream.is_some());
    assert_eq!(cap_attempts.load(Ordering::Acquire), 2);

    // Runtime PermissionDenied stream error also blocks DeviceChanged wakeup.
    cap_state.handle_stream_error(
        StreamError {
            kind: StreamErrorKind::PermissionDenied,
            message: "revoked".into(),
        },
        now,
    );
    assert!(cap_state.permission_denied);
    cap_flags.store(CAPTURE_FLAG_INPUT_CHANGE, Ordering::Release);
    cap_state.handle_command_at(CaptureCommand::DeviceChanged, now);
    assert_eq!(cap_state.recovery, RecoveryState::Failed);
    now += DEVICE_CHANGE_DEBOUNCE;
    cap_state.step(now);
    assert!(cap_state.stream.is_none());
    assert_eq!(cap_attempts.load(Ordering::Acquire), 2);

    // 2. Playback permission denied must not wake on DeviceChanged.
    let play_allow = Arc::new(AtomicBool::new(false));
    let play_attempts = Arc::new(std::sync::atomic::AtomicUsize::new(0));
    let play_opener: OpenPlaybackFn = {
        let play_allow = Arc::clone(&play_allow);
        let play_attempts = Arc::clone(&play_attempts);
        Box::new(move |_| {
            play_attempts.fetch_add(1, Ordering::AcqRel);
            if !play_allow.load(Ordering::Acquire) {
                return Err(AudioError::PermissionDenied("output denied".into()));
            }
            let (stream, _) = PlaybackStream::with_control(
                OPUS_STEREO,
                fake_control(crate::device::TestStreamBehavior::SupportsPause, None),
            );
            Ok(stream)
        })
    };
    let play_queued = Arc::new(AtomicBool::new(false));
    let mut play_state = PlaybackLoopState::new(
        Arc::new(|_| {}),
        Arc::new(|_| {}),
        Arc::new(SharedMeter::default()),
        Arc::new(AtomicBool::new(false)),
        now,
        play_opener,
    )
    .with_device_change(Arc::clone(&play_queued), Box::new(|_| true));

    play_state.handle_command(
        PlaybackCommand::Start {
            device: None,
            epoch: 1,
        },
        now,
    );
    assert!(play_state.permission_denied);
    assert_eq!(play_state.recovery, RecoveryState::Failed);
    assert_eq!(play_attempts.load(Ordering::Acquire), 1);

    play_allow.store(true, Ordering::Release);
    play_queued.store(true, Ordering::Release);
    play_state.handle_command(PlaybackCommand::DeviceChanged, now);
    assert!(!play_queued.load(Ordering::Acquire));
    assert_eq!(play_state.recovery, RecoveryState::Failed);
    assert_eq!(next_playback_wait(&play_state, now), None);

    now += DEVICE_CHANGE_DEBOUNCE;
    play_state.step(now);
    assert!(play_state.stream.is_none());
    assert_eq!(play_attempts.load(Ordering::Acquire), 1);

    play_state.handle_command(PlaybackCommand::SetDevice { device: None }, now);
    assert!(!play_state.permission_denied);
    assert!(play_state.stream.is_some());
    assert_eq!(play_attempts.load(Ordering::Acquire), 2);
}

#[test]
fn device_change_while_suspended_falls_back_removed_specific_device_and_keeps_suspension() {
    let mut now = Instant::now();

    // 1. Capture suspended via mute with specific USB mic removed.
    let (cap_events, cap_sink) = record_events();
    let (sender, _) = bounded(INCOMING_CAPACITY);
    let (playback_wake, _) = bounded(CONTROL_CAPACITY);
    let mic_present = Arc::new(AtomicBool::new(true));
    let cap_opened = Arc::new(std::sync::Mutex::new(Vec::new()));
    let cap_opener: OpenCaptureFn = {
        let mic_present = Arc::clone(&mic_present);
        let cap_opened = Arc::clone(&cap_opened);
        Box::new(move |dev| {
            if dev == Some("usb-mic") && !mic_present.load(Ordering::Acquire) {
                return Err(AudioError::DeviceNotFound("usb-mic".into()));
            }
            let stats = Arc::new(parking_lot::Mutex::new(
                crate::device::TestStreamStats::default(),
            ));
            let (stream, queue) = CaptureStream::with_control(
                crate::format::OPUS_MONO,
                fake_control(
                    crate::device::TestStreamBehavior::SupportsPause,
                    Some(Arc::clone(&stats)),
                ),
            );
            if let Ok(mut guard) = cap_opened.lock() {
                guard.push((queue, stats));
            }
            Ok(stream)
        })
    };
    let cap_exists: DeviceExistsFn = {
        let mic_present = Arc::clone(&mic_present);
        Box::new(move |id| id != "usb-mic" || mic_present.load(Ordering::Acquire))
    };
    let cap_flags = Arc::new(AtomicU8::new(0));
    let mut cap_state = CaptureLoopState::new(
        passthrough_pipeline(),
        cap_sink,
        Arc::new(SharedMeter::default()),
        IncomingVoiceSender { sender },
        playback_wake,
        Arc::new(AtomicBool::new(false)),
        cap_opener,
    )
    .with_device_change(Arc::clone(&cap_flags), cap_exists);

    cap_state.handle_command_at(
        CaptureCommand::Start {
            device: Some("usb-mic".into()),
            epoch: 1,
        },
        now,
    );
    cap_state.handle_command_at(CaptureCommand::SetMuted(true), now);
    assert!(cap_state.suspended);
    assert_eq!(opened_count(&cap_opened), 1);
    take_events(&cap_events);

    // Unrelated device change while selected device still exists must not rebuild.
    cap_flags.store(CAPTURE_FLAG_INPUT_CHANGE, Ordering::Release);
    cap_state.handle_command_at(CaptureCommand::DeviceChanged, now);
    assert_eq!(opened_count(&cap_opened), 1);
    assert_eq!(cap_state.device.as_deref(), Some("usb-mic"));

    // Removing the selected device triggers fallback to default and stays suspended.
    mic_present.store(false, Ordering::Release);
    cap_flags.store(CAPTURE_FLAG_INPUT_CHANGE, Ordering::Release);
    cap_state.handle_command_at(CaptureCommand::DeviceChanged, now);
    assert_eq!(opened_count(&cap_opened), 2);
    assert_eq!(cap_state.device, None);
    assert!(cap_state.suspended);
    let (_, old_cap_stats) = opened_stream(&cap_opened, 0);
    let (_, new_cap_stats) = opened_stream(&cap_opened, 1);
    assert!(read_stats(&old_cap_stats).dropped);
    assert!(read_stats(&new_cap_stats).paused);
    assert_eq!(next_capture_wait(&cap_state, now), None);
    assert!(take_events(&cap_events).iter().any(|ev| matches!(
        ev,
        AudioEvent::DeviceFallback {
            stage: AudioStage::Capture
        }
    )));

    // 2. Playback silence-suspended with specific USB DAC removed.
    let (play_events, play_sink) = record_events();
    let dac_present = Arc::new(AtomicBool::new(true));
    let play_opened = Arc::new(std::sync::Mutex::new(Vec::new()));
    let play_opener: OpenPlaybackFn = {
        let dac_present = Arc::clone(&dac_present);
        let play_opened = Arc::clone(&play_opened);
        Box::new(move |dev| {
            if dev == Some("usb-dac") && !dac_present.load(Ordering::Acquire) {
                return Err(AudioError::DeviceNotFound("usb-dac".into()));
            }
            let stats = Arc::new(parking_lot::Mutex::new(
                crate::device::TestStreamStats::default(),
            ));
            let (stream, queue) = PlaybackStream::with_control(
                OPUS_STEREO,
                fake_control(
                    crate::device::TestStreamBehavior::SupportsPause,
                    Some(Arc::clone(&stats)),
                ),
            );
            if let Ok(mut guard) = play_opened.lock() {
                guard.push((queue, stats));
            }
            Ok(stream)
        })
    };
    let play_exists: DeviceExistsFn = {
        let dac_present = Arc::clone(&dac_present);
        Box::new(move |id| id != "usb-dac" || dac_present.load(Ordering::Acquire))
    };
    let mut play_state = PlaybackLoopState::new(
        play_sink,
        Arc::new(|_| {}),
        Arc::new(SharedMeter::default()),
        Arc::new(AtomicBool::new(false)),
        now,
        play_opener,
    )
    .with_device_change(Arc::new(AtomicBool::new(false)), play_exists);

    play_state.handle_command(
        PlaybackCommand::Start {
            device: Some("usb-dac".into()),
            epoch: 1,
        },
        now,
    );
    play_state.step(now);
    let (first_queue, first_stats) = opened_stream(&play_opened, 0);
    while first_queue.pop().is_some() {}
    now += PLAYBACK_SILENCE_SUSPEND;
    play_state.step(now);
    assert!(play_state.suspended);
    assert!(read_stats(&first_stats).paused);
    take_events(&play_events);

    // Selected output still present: no rebuild.
    play_state.handle_command(PlaybackCommand::DeviceChanged, now);
    assert_eq!(opened_count(&play_opened), 1);

    // Selected output removed: falls back to default and preserves silence suspension.
    dac_present.store(false, Ordering::Release);
    play_state.handle_command(PlaybackCommand::DeviceChanged, now);
    assert_eq!(opened_count(&play_opened), 2);
    assert_eq!(play_state.device, None);
    assert!(play_state.suspended);
    let (_, new_play_stats) = opened_stream(&play_opened, 1);
    assert!(read_stats(&first_stats).dropped);
    assert!(read_stats(&new_play_stats).paused);
    assert_eq!(next_playback_wait(&play_state, now), None);
    assert!(take_events(&play_events).iter().any(|ev| matches!(
        ev,
        AudioEvent::DeviceFallback {
            stage: AudioStage::Playback
        }
    )));
}

#[test]
fn device_change_while_unsupported_pause_suspended_clears_removed_device_without_opening() {
    let now = Instant::now();

    // 1. Capture suspended via UnsupportedPause (stream dropped) detects removed explicit mic.
    let (cap_events, cap_sink) = record_events();
    let (sender, _) = bounded(INCOMING_CAPACITY);
    let (playback_wake, _) = bounded(CONTROL_CAPACITY);
    let mic_present = Arc::new(AtomicBool::new(true));
    let (cap_opener, cap_opened) =
        mock_capture_opener(crate::device::TestStreamBehavior::UnsupportedPause);
    let cap_exists: DeviceExistsFn = {
        let mic_present = Arc::clone(&mic_present);
        Box::new(move |id| id != "usb-mic" || mic_present.load(Ordering::Acquire))
    };
    let cap_flags = Arc::new(AtomicU8::new(0));
    let mut cap_state = CaptureLoopState::new(
        passthrough_pipeline(),
        cap_sink,
        Arc::new(SharedMeter::default()),
        IncomingVoiceSender { sender },
        playback_wake,
        Arc::new(AtomicBool::new(false)),
        cap_opener,
    )
    .with_device_change(Arc::clone(&cap_flags), cap_exists);

    cap_state.handle_command_at(
        CaptureCommand::Start {
            device: Some("usb-mic".into()),
            epoch: 1,
        },
        now,
    );
    cap_state.handle_command_at(CaptureCommand::SetMuted(true), now);
    assert!(cap_state.suspended);
    assert!(cap_state.stream.is_none());
    assert_eq!(opened_count(&cap_opened), 1);
    take_events(&cap_events);

    // Unrelated device change while mic is still present keeps device and schedules no retry.
    cap_flags.store(CAPTURE_FLAG_INPUT_CHANGE, Ordering::Release);
    cap_state.handle_command_at(CaptureCommand::DeviceChanged, now);
    assert_eq!(cap_state.device.as_deref(), Some("usb-mic"));
    assert!(cap_state.suspended);
    assert!(cap_state.stream.is_none());
    assert_eq!(next_capture_wait(&cap_state, now), None);
    assert!(take_events(&cap_events).is_empty());

    // Removing the selected mic clears device and emits DeviceFallback without opening a stream.
    mic_present.store(false, Ordering::Release);
    cap_flags.store(CAPTURE_FLAG_INPUT_CHANGE, Ordering::Release);
    cap_state.handle_command_at(CaptureCommand::DeviceChanged, now);
    assert_eq!(cap_state.device, None);
    assert!(cap_state.suspended);
    assert!(cap_state.stream.is_none());
    assert_eq!(opened_count(&cap_opened), 1);
    assert_eq!(next_capture_wait(&cap_state, now), None);
    assert!(matches!(
        take_events(&cap_events).as_slice(),
        [AudioEvent::DeviceFallback {
            stage: AudioStage::Capture
        }]
    ));

    // 2. Playback suspended via UnsupportedPause (stream dropped) detects removed explicit DAC.
    let (play_events, play_sink) = record_events();
    let dac_present = Arc::new(AtomicBool::new(true));
    let (play_opener, play_opened) =
        mock_playback_opener(crate::device::TestStreamBehavior::UnsupportedPause);
    let play_exists: DeviceExistsFn = {
        let dac_present = Arc::clone(&dac_present);
        Box::new(move |id| id != "usb-dac" || dac_present.load(Ordering::Acquire))
    };
    let mut play_state = PlaybackLoopState::new(
        play_sink,
        Arc::new(|_| {}),
        Arc::new(SharedMeter::default()),
        Arc::new(AtomicBool::new(false)),
        now,
        play_opener,
    )
    .with_device_change(Arc::new(AtomicBool::new(false)), play_exists);

    play_state.handle_command(
        PlaybackCommand::Start {
            device: Some("usb-dac".into()),
            epoch: 1,
        },
        now,
    );
    play_state.handle_command(PlaybackCommand::SetDeafened(true), now);
    assert!(play_state.suspended);
    assert!(play_state.stream.is_none());
    assert_eq!(opened_count(&play_opened), 1);
    take_events(&play_events);

    // Unrelated device change while DAC still exists keeps device and schedules no retry.
    play_state.handle_command(PlaybackCommand::DeviceChanged, now);
    assert_eq!(play_state.device.as_deref(), Some("usb-dac"));
    assert!(play_state.suspended);
    assert!(play_state.stream.is_none());
    assert_eq!(next_playback_wait(&play_state, now), None);
    assert!(take_events(&play_events).is_empty());

    // Removing the selected DAC clears device and emits DeviceFallback without opening a stream.
    dac_present.store(false, Ordering::Release);
    play_state.handle_command(PlaybackCommand::DeviceChanged, now);
    assert_eq!(play_state.device, None);
    assert!(play_state.suspended);
    assert!(play_state.stream.is_none());
    assert_eq!(opened_count(&play_opened), 1);
    assert_eq!(next_playback_wait(&play_state, now), None);
    assert!(matches!(
        take_events(&play_events).as_slice(),
        [AudioEvent::DeviceFallback {
            stage: AudioStage::Playback
        }]
    ));
}

#[test]
fn device_change_does_not_wake_ephemeral_cue_playback_when_inactive() {
    let now = Instant::now();
    let queued = Arc::new(AtomicBool::new(true));
    let mut state = PlaybackLoopState::new(
        Arc::new(|_| {}),
        Arc::new(|_| {}),
        Arc::new(SharedMeter::default()),
        Arc::new(AtomicBool::new(false)),
        now,
        Box::new(|_| Err(AudioError::Device("busy".into()))),
    )
    .with_device_change(Arc::clone(&queued), Box::new(|_| true));

    let cue: Arc<[f32]> = vec![0.3f32; MIX_SAMPLES_PER_CHANNEL * 2].into();
    state.handle_command(
        PlaybackCommand::PlayCue {
            group: crate::cues::CueGroup::Channel,
            samples: cue,
            gain: 1.0,
            bypass_deafen: false,
        },
        now,
    );
    assert!(!state.want_active);
    assert!(state.cue_ephemeral_active);
    let pending_deadline = now + Duration::from_secs(2);
    state.recovery = RecoveryState::RetryPending {
        next_at: pending_deadline,
        attempt: 3,
    };

    state.handle_command(PlaybackCommand::DeviceChanged, now);
    assert!(
        !queued.load(Ordering::Acquire),
        "coalescing flag must clear even when inactive"
    );
    assert_eq!(
        state.recovery.next_deadline(),
        Some(pending_deadline),
        "ephemeral cue playback must not pull recovery deadline closer on DeviceChanged"
    );

    state.recovery = RecoveryState::Failed;
    state.handle_command(PlaybackCommand::DeviceChanged, now);
    assert_eq!(state.recovery, RecoveryState::Failed);
}

#[test]
fn dispatch_device_change_coalesces_storm_and_resets_flag_when_full() {
    let (cap_tx, cap_rx) = bounded(CONTROL_CAPACITY);
    let (play_tx, play_rx) = bounded(CONTROL_CAPACITY);
    let cap_flags = Arc::new(AtomicU8::new(0));
    let play_queued = AtomicBool::new(false);

    // Watcher-style storm (notify_topology = true) coalesces to max 1 slot per channel.
    for _ in 0..100 {
        dispatch_device_change(
            DeviceFlow::All,
            true,
            &cap_tx,
            &cap_flags,
            &play_tx,
            &play_queued,
        );
    }
    assert_eq!(cap_rx.len(), 1);
    assert_eq!(play_rx.len(), 1);
    assert_eq!(
        cap_flags.load(Ordering::Acquire),
        CAPTURE_FLAG_INPUT_CHANGE | CAPTURE_FLAG_TOPOLOGY
    );
    assert!(play_queued.load(Ordering::Acquire));

    // Capture loop emits DeviceTopologyChanged once when draining the coalesced command.
    let (cap_events, cap_sink) = record_events();
    let (sender, _) = bounded(INCOMING_CAPACITY);
    let (playback_wake, _) = bounded(CONTROL_CAPACITY);
    let probe_count = Arc::new(std::sync::atomic::AtomicUsize::new(0));
    let cap_exists: DeviceExistsFn = {
        let probe_count = Arc::clone(&probe_count);
        Box::new(move |_| {
            probe_count.fetch_add(1, Ordering::AcqRel);
            true
        })
    };
    let mut cap_state = CaptureLoopState::new(
        passthrough_pipeline(),
        cap_sink,
        Arc::new(SharedMeter::default()),
        IncomingVoiceSender { sender },
        playback_wake,
        Arc::new(AtomicBool::new(false)),
        Box::new(|_| Err(AudioError::Device("unused".into()))),
    )
    .with_device_change(Arc::clone(&cap_flags), cap_exists);

    let cmd = cap_rx.try_recv().unwrap();
    assert!(matches!(cmd, CaptureCommand::DeviceChanged));
    cap_state.handle_command_at(cmd, Instant::now());
    assert_eq!(cap_flags.load(Ordering::Acquire), 0);
    assert!(matches!(
        take_events(&cap_events).as_slice(),
        [AudioEvent::DeviceTopologyChanged]
    ));

    // Output-only watcher storm queues only topology on capture (never probes input device_exists).
    cap_state.want_active = true;
    cap_state.suspended = true;
    cap_state.device = Some("usb-mic".into());
    for _ in 0..50 {
        dispatch_device_change(
            DeviceFlow::Output,
            true,
            &cap_tx,
            &cap_flags,
            &play_tx,
            &play_queued,
        );
    }
    assert_eq!(cap_rx.len(), 1);
    assert_eq!(cap_flags.load(Ordering::Acquire), CAPTURE_FLAG_TOPOLOGY);
    let cmd = cap_rx.try_recv().unwrap();
    cap_state.handle_command_at(cmd, Instant::now());
    assert_eq!(probe_count.load(Ordering::Acquire), 0);
    assert!(matches!(
        take_events(&cap_events).as_slice(),
        [AudioEvent::DeviceTopologyChanged]
    ));

    // External notify_device_change (notify_topology = false) never sets CAPTURE_FLAG_TOPOLOGY.
    dispatch_device_change(
        DeviceFlow::Input,
        false,
        &cap_tx,
        &cap_flags,
        &play_tx,
        &play_queued,
    );
    assert_eq!(cap_rx.len(), 1);
    assert_eq!(cap_flags.load(Ordering::Acquire), CAPTURE_FLAG_INPUT_CHANGE);
    let cmd = cap_rx.try_recv().unwrap();
    cap_state.handle_command_at(cmd, Instant::now());
    assert_eq!(probe_count.load(Ordering::Acquire), 1);
    assert!(take_events(&cap_events).is_empty());

    // If the channels are already full, enqueue helpers must reset their flags back to idle.
    let (full_cap_tx, _full_cap_rx) = bounded(1);
    assert!(full_cap_tx.try_send(CaptureCommand::Stop).is_ok());
    let full_cap_flags = AtomicU8::new(0);
    enqueue_capture_device_signal(
        &full_cap_tx,
        &full_cap_flags,
        CAPTURE_FLAG_INPUT_CHANGE | CAPTURE_FLAG_TOPOLOGY,
    );
    assert_eq!(full_cap_flags.load(Ordering::Acquire), 0);

    let (full_play_tx, _full_play_rx) = bounded(1);
    assert!(full_play_tx.try_send(PlaybackCommand::SyncMeter).is_ok());
    let full_play_queued = AtomicBool::new(false);
    enqueue_device_change(
        &full_play_tx,
        &full_play_queued,
        PlaybackCommand::DeviceChanged,
    );
    assert!(!full_play_queued.load(Ordering::Acquire));
}
