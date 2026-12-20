use super::*;
use crate::codec::OpusEncoder;
use crate::format::{
    FRAME_MS, FRAME_SAMPLES, FRAME_SAMPLES_PER_CHANNEL, MAX_PACKET_BYTES, MUSIC_CODEC,
};

fn packet(tone: f32) -> Vec<u8> {
    let mut encoder = OpusEncoder::new(MUSIC_CODEC).unwrap();
    let pcm: Vec<f32> = (0..FRAME_SAMPLES)
        .map(|index| (index as f32 * 0.05 + tone).sin() * 0.4)
        .collect();
    let mut output = [0u8; MAX_PACKET_BYTES];
    let written = encoder.encode(&pcm, &mut output).unwrap();
    output[..written].to_vec()
}

fn speech_packets(count: usize, amplitude: f32) -> Vec<Vec<u8>> {
    let mut encoder = OpusEncoder::new(VOICE_CODEC).unwrap();
    let mut output = [0u8; MAX_PACKET_BYTES];
    (0..count)
        .map(|frame_idx| {
            let pcm: Vec<f32> = (0..FRAME_SAMPLES_PER_CHANNEL)
                .map(|i| {
                    let t = (frame_idx * FRAME_SAMPLES_PER_CHANNEL + i) as f32 / 48_000.0;
                    ((2.0 * std::f32::consts::PI * 180.0 * t).sin()
                        + 0.5 * (2.0 * std::f32::consts::PI * 540.0 * t).sin())
                        * amplitude
                })
                .collect();
            let written = encoder.encode(&pcm, &mut output).unwrap();
            output[..written].to_vec()
        })
        .collect()
}

fn music_packets(count: usize, amplitude: f32) -> Vec<Vec<u8>> {
    let mut encoder = OpusEncoder::new(MUSIC_CODEC).unwrap();
    let mut output = [0u8; MAX_PACKET_BYTES];
    (0..count)
        .map(|frame_idx| {
            let pcm: Vec<f32> = (0..FRAME_SAMPLES_PER_CHANNEL)
                .flat_map(|i| {
                    let t = (frame_idx * FRAME_SAMPLES_PER_CHANNEL + i) as f32 / 48_000.0;
                    let l = ((2.0 * std::f32::consts::PI * 220.0 * t).sin()
                        + 0.5 * (2.0 * std::f32::consts::PI * 440.0 * t).sin())
                        * amplitude;
                    let r = ((2.0 * std::f32::consts::PI * 330.0 * t).sin()
                        + 0.4 * (2.0 * std::f32::consts::PI * 660.0 * t).sin())
                        * amplitude;
                    [l, r]
                })
                .collect();
            let written = encoder.encode(&pcm, &mut output).unwrap();
            output[..written].to_vec()
        })
        .collect()
}

fn frame(client_id: i32, seq: u16, received_at: Instant, data: Vec<u8>) -> VoiceFrame {
    VoiceFrame {
        client_id,
        codec: MUSIC_CODEC,
        seq,
        received_at,
        is_end_of_stream: false,
        data,
    }
}

fn voice_frame(client_id: i32, seq: u16, received_at: Instant, data: Vec<u8>) -> VoiceFrame {
    VoiceFrame {
        client_id,
        codec: VOICE_CODEC,
        seq,
        received_at,
        is_end_of_stream: false,
        data,
    }
}

fn eos_frame(client_id: i32, seq: u16, received_at: Instant) -> VoiceFrame {
    VoiceFrame {
        client_id,
        codec: VOICE_CODEC,
        seq,
        received_at,
        is_end_of_stream: true,
        data: Vec::new(),
    }
}

#[test]
fn restarting_clears_old_audio_and_preserves_the_deafen_control() {
    for deafened in [false, true] {
        let mut pipeline = PlaybackPipeline::new();
        let now = Instant::now();
        pipeline.push_incoming(frame(1, 0, now, packet(0.0)), now);
        pipeline.set_deafened(deafened);
        pipeline.restart();
        let tick = pipeline.tick(
            now + Duration::from_millis(JitterProfile::MUSIC.min_target_delay_ms as u64),
            MIX_SAMPLES_PER_CHANNEL,
        );
        assert!(tick.talkers.is_empty());
        assert!(tick.samples.iter().all(|sample| *sample == 0.0));
        assert_eq!(pipeline.deafened, deafened);
    }
}

#[test]
fn waits_for_target_delay_then_plays() {
    let mut pipeline = PlaybackPipeline::new();
    let t0 = Instant::now();
    pipeline.push_incoming(frame(1, 0, t0, packet(0.0)), t0);

    assert!(
        pipeline
            .tick(t0, MIX_SAMPLES_PER_CHANNEL)
            .samples
            .iter()
            .all(|sample| *sample == 0.0)
    );
    assert!(
        pipeline
            .tick(t0 + Duration::from_millis(45), MIX_SAMPLES_PER_CHANNEL)
            .samples
            .iter()
            .all(|sample| *sample == 0.0)
    );

    let tick = pipeline.tick(t0 + Duration::from_millis(65), MIX_SAMPLES_PER_CHANNEL);
    assert!(tick.samples.iter().any(|sample| sample.abs() > 0.001));
    assert_eq!(tick.talkers, vec![1]);
}

#[test]
fn burst_prebuffer_plays_without_waiting() {
    let t0 = Instant::now();

    // MUSIC_CODEC 无到达抖动时起播需 60ms 额外余量（共 4 包 = 3 * 20ms）。
    let mut music_pipeline = PlaybackPipeline::new();
    for seq in 0..3u16 {
        let at = t0 + Duration::from_millis(u64::from(seq) * 20);
        music_pipeline.push_incoming(frame(2, seq, at, packet(0.5)), t0);
    }
    assert!(
        music_pipeline
            .tick(t0, MIX_SAMPLES_PER_CHANNEL)
            .samples
            .iter()
            .all(|sample| *sample == 0.0)
    );
    music_pipeline.push_incoming(frame(2, 3, t0 + Duration::from_millis(60), packet(0.5)), t0);
    let tick = music_pipeline.tick(t0, MIX_SAMPLES_PER_CHANNEL);
    assert!(tick.samples.iter().any(|sample| sample.abs() > 0.001));

    // 同时间戳突发到达会抬高 target_delay_ms，达到足够余量（6 包 = 100ms）后仍可立即起播。
    let mut burst_music = PlaybackPipeline::new();
    for seq in 0..6u16 {
        burst_music.push_incoming(frame(4, seq, t0, packet(0.5)), t0);
    }
    let burst_tick = burst_music.tick(t0, MIX_SAMPLES_PER_CHANNEL);
    assert!(burst_tick.samples.iter().any(|sample| sample.abs() > 0.001));

    // VOICE_CODEC 无到达抖动时起播需 40ms 额外余量（共 3 包 = 2 * 20ms）。
    let mut voice_pipeline = PlaybackPipeline::new();
    let pkts = speech_packets(3, 0.4);
    for (seq, pkt) in pkts.iter().take(2).enumerate() {
        let at = t0 + Duration::from_millis(seq as u64 * 20);
        voice_pipeline.push_incoming(voice_frame(3, seq as u16, at, pkt.clone()), t0);
    }
    assert!(
        voice_pipeline
            .tick(t0, MIX_SAMPLES_PER_CHANNEL)
            .samples
            .iter()
            .all(|sample| *sample == 0.0)
    );
    voice_pipeline.push_incoming(
        voice_frame(3, 2, t0 + Duration::from_millis(40), pkts[2].clone()),
        t0,
    );
    let tick = voice_pipeline.tick(t0, MIX_SAMPLES_PER_CHANNEL);
    assert!(tick.samples.iter().any(|sample| sample.abs() > 0.001));
}

#[test]
fn out_of_order_packets_are_reordered_without_drops() {
    let mut pipeline = PlaybackPipeline::new();
    let t0 = Instant::now();
    let pkts = speech_packets(6, 0.35);
    // 先到 seq 0，随后 2, 1, 4, 3, 5 乱序到达。
    let order = [0usize, 2, 1, 4, 3, 5];
    for (idx, &seq) in order.iter().enumerate() {
        let at = t0 + Duration::from_millis((idx as u64) * 5);
        pipeline.push_incoming(voice_frame(10, seq as u16, at, pkts[seq].clone()), at);
    }

    let talker = pipeline.talkers.get(&10).unwrap();
    assert_eq!(talker.dropped, 0);
    assert_eq!(talker.reorder.len(), 6);

    let mut now = t0 + Duration::from_millis(45);
    let mut active_samples = 0usize;
    for _ in 0..12 {
        let tick = pipeline.tick(now, MIX_SAMPLES_PER_CHANNEL);
        active_samples += tick.samples.iter().filter(|s| s.abs() > 0.001).count();
        now += Duration::from_millis(MIX_FRAME_MS);
    }
    assert!(active_samples > 0);
    let talker = pipeline.talkers.get(&10).unwrap();
    assert_eq!(talker.dropped, 0);
    assert_eq!(talker.plc_generated, 0);
    assert_eq!(talker.fec_recovered, 0);
}

#[test]
fn late_and_duplicate_packets_are_dropped_and_counted() {
    let mut pipeline = PlaybackPipeline::new();
    let t0 = Instant::now();
    let pkts = speech_packets(5, 0.3);

    pipeline.push_incoming(voice_frame(11, 10, t0, pkts[0].clone()), t0);
    pipeline.push_incoming(voice_frame(11, 11, t0, pkts[1].clone()), t0);
    // 重排缓冲内的重复包。
    pipeline.push_incoming(voice_frame(11, 11, t0, pkts[1].clone()), t0);
    assert_eq!(pipeline.talkers.get(&11).unwrap().dropped, 1);

    // 推进播放到 expected_seq == 12。
    let mut now = t0 + Duration::from_millis(45);
    for _ in 0..4 {
        pipeline.tick(now, MIX_SAMPLES_PER_CHANNEL);
        now += Duration::from_millis(MIX_FRAME_MS);
    }
    assert_eq!(pipeline.talkers.get(&11).unwrap().expected_seq, Some(12));

    // 迟到包 seq 9 与 seq 10（diff < 0）均被丢弃并计入统计。
    pipeline.push_incoming(voice_frame(11, 9, now, pkts[2].clone()), now);
    pipeline.push_incoming(voice_frame(11, 10, now, pkts[3].clone()), now);
    assert_eq!(pipeline.talkers.get(&11).unwrap().dropped, 3);
}

#[test]
fn u16_sequence_wraparound_orders_cleanly() {
    let mut pipeline = PlaybackPipeline::new();
    let t0 = Instant::now();
    let pkts = speech_packets(5, 0.35);

    // 围绕 65534 -> 65535 -> 0 -> 1 -> 2 跨界，并故意乱序先送 0、1 再送 65535。
    pipeline.push_incoming(voice_frame(12, 65534, t0, pkts[0].clone()), t0);
    pipeline.push_incoming(
        voice_frame(12, 0, t0 + Duration::from_millis(10), pkts[2].clone()),
        t0 + Duration::from_millis(10),
    );
    pipeline.push_incoming(
        voice_frame(12, 1, t0 + Duration::from_millis(15), pkts[3].clone()),
        t0 + Duration::from_millis(15),
    );
    pipeline.push_incoming(
        voice_frame(12, 65535, t0 + Duration::from_millis(20), pkts[1].clone()),
        t0 + Duration::from_millis(20),
    );
    pipeline.push_incoming(
        voice_frame(12, 2, t0 + Duration::from_millis(25), pkts[4].clone()),
        t0 + Duration::from_millis(25),
    );

    let mut now = t0 + Duration::from_millis(45);
    for _ in 0..15 {
        pipeline.tick(now, MIX_SAMPLES_PER_CHANNEL);
        now += Duration::from_millis(MIX_FRAME_MS);
    }
    let talker = pipeline.talkers.get(&12).unwrap();
    assert_eq!(talker.dropped, 0);
    assert_eq!(talker.plc_generated, 0);
    assert_eq!(talker.expected_seq, Some(3));
}

#[test]
fn end_of_stream_packet_fades_out_immediately_without_plc_or_500ms_wait() {
    let mut pipeline = PlaybackPipeline::new();
    let t0 = Instant::now();
    let pkts = speech_packets(3, 0.4);

    pipeline.push_incoming(voice_frame(13, 0, t0, pkts[0].clone()), t0);
    pipeline.push_incoming(voice_frame(13, 1, t0, pkts[1].clone()), t0);
    pipeline.push_incoming(
        eos_frame(13, 2, t0 + Duration::from_millis(20)),
        t0 + Duration::from_millis(20),
    );

    // 第 1 个 tick 播放前 10ms，同时 EOS 已消费并做好尾部淡出；无 PLC 触发。
    let mut now = t0 + Duration::from_millis(20);
    let mut ticks = Vec::new();
    for _ in 0..5 {
        ticks.push(pipeline.tick(now, MIX_SAMPLES_PER_CHANNEL));
        now += Duration::from_millis(MIX_FRAME_MS);
    }
    // 40ms（2 帧语音 = 4 个 10ms tick）内播完并平滑归零，远小于 500ms 超时。
    assert_eq!(pipeline.talker_count(), 0);
    let last_non_empty = &ticks[3].samples;
    assert!(last_non_empty[last_non_empty.len() - 1].abs() < 1e-4);
    assert!(ticks[4].samples.iter().all(|s| *s == 0.0));
}

#[test]
fn single_packet_loss_uses_fec_and_burst_loss_decays_plc_then_ramps_recovery() {
    let mut pipeline = PlaybackPipeline::new();
    let t0 = Instant::now();
    let pkts = speech_packets(14, 0.45);

    // 先送 seq 0, 1 正常播放，再丢弃 seq 2，送 seq 3 -> 触发 decode_fec(3) 恢复帧 2。
    pipeline.push_incoming(voice_frame(14, 0, t0, pkts[0].clone()), t0);
    pipeline.push_incoming(
        voice_frame(14, 1, t0 + Duration::from_millis(20), pkts[1].clone()),
        t0 + Duration::from_millis(20),
    );
    pipeline.push_incoming(
        voice_frame(14, 3, t0 + Duration::from_millis(60), pkts[3].clone()),
        t0 + Duration::from_millis(60),
    );

    let mut now = t0 + Duration::from_millis(45);
    for _ in 0..6 {
        pipeline.tick(now, MIX_SAMPLES_PER_CHANNEL);
        now += Duration::from_millis(MIX_FRAME_MS);
    }
    {
        let talker = pipeline.talkers.get(&14).unwrap();
        assert_eq!(talker.fec_recovered, 1);
        assert_eq!(talker.plc_generated, 0);
    }

    // 随后连续丢包：运行 6 个 20ms 间隔（12 个 10ms tick），先播完队列里的 seq 3，再经历 4 帧 PLC 衰减至静音。
    let mut max_per_plc_tick = Vec::new();
    for _ in 0..12 {
        let tick = pipeline.tick(now, MIX_SAMPLES_PER_CHANNEL);
        let peak = tick.samples.iter().map(|s| s.abs()).fold(0.0f32, f32::max);
        max_per_plc_tick.push(peak);
        now += Duration::from_millis(MIX_FRAME_MS);
    }
    assert_eq!(
        pipeline.talkers.get(&14).unwrap().plc_generated,
        u64::from(MAX_PLC_FRAMES)
    );
    // 4 帧（8 个 10ms tick）PLC 期间能量应明显衰减，且在耗尽后归零。
    assert!(max_per_plc_tick[9] < max_per_plc_tick[2]);
    assert!(max_per_plc_tick[10] < 1e-4);
    assert!(max_per_plc_tick[11] < 1e-4);

    // 恢复包到达：通过恢复平滑过渡重新出声（样本连续且不跳变超过阈值）。
    pipeline.push_incoming(voice_frame(14, 10, now, pkts[10].clone()), now);
    pipeline.push_incoming(
        voice_frame(14, 11, now + Duration::from_millis(20), pkts[11].clone()),
        now + Duration::from_millis(20),
    );
    let recovered = pipeline.tick(now + Duration::from_millis(50), MIX_SAMPLES_PER_CHANNEL);
    assert!(recovered.samples.iter().any(|s| s.abs() > 0.01));
    assert!(
        recovered.samples[0].abs() < 0.08,
        "the first recovered frame should fade in smoothly"
    );
}

#[test]
fn adaptive_target_delay_rises_quickly_on_jitter_and_decays_slowly() {
    let mut talker = Talker::new(VOICE_CODEC, Instant::now(), 1.0).unwrap();
    let t0 = Instant::now();
    let pkts = speech_packets(8, 0.3);

    talker.push(voice_frame(1, 0, t0, pkts[0].clone()), t0);
    assert!((talker.target_delay_ms - 40.0).abs() < 1e-6);

    // 引入 45ms 突发到达抖动。
    talker.push(
        voice_frame(1, 1, t0 + Duration::from_millis(65), pkts[1].clone()),
        t0 + Duration::from_millis(65),
    );
    let spiked_delay = talker.target_delay_ms;
    assert!(
        spiked_delay > 55.0 && spiked_delay <= JitterProfile::VOICE.max_target_delay_ms,
        "target_delay should rise quickly: {spiked_delay}"
    );

    // 恢复稳定 20ms 到达节奏，目标延迟缓慢回落且不会单帧归零。
    let mut at = t0 + Duration::from_millis(85);
    for (i, pkt) in pkts.iter().enumerate().take(6).skip(2) {
        talker.push(voice_frame(1, i as u16, at, pkt.clone()), at);
        at += Duration::from_millis(20);
    }
    assert!(talker.target_delay_ms < spiked_delay);
    assert!(talker.target_delay_ms > JitterProfile::VOICE.min_target_delay_ms + 5.0);
}

#[test]
fn catch_up_trims_silent_frames_first_and_crossfades_speech_backlog() {
    // 1. 低能量静音积压：优先裁剪低能量静音帧。
    let mut silent_encoder = OpusEncoder::new(VOICE_CODEC).unwrap();
    let mut buf = [0u8; MAX_PACKET_BYTES];
    let silent_pcm = vec![0.0f32; FRAME_SAMPLES_PER_CHANNEL];
    let mut pipeline = PlaybackPipeline::new();
    let t0 = Instant::now();
    for seq in 0..10u16 {
        let n = silent_encoder.encode(&silent_pcm, &mut buf).unwrap();
        let at = t0 + Duration::from_millis(u64::from(seq) * 20);
        pipeline.push_incoming(voice_frame(20, seq, at, buf[..n].to_vec()), t0);
    }
    // 10 帧 = 200ms > 40ms + 60ms，持续 3 个 tick 后触发静音裁剪。
    for i in 0..4 {
        pipeline.tick(
            t0 + Duration::from_millis(50 + i * 10),
            MIX_SAMPLES_PER_CHANNEL,
        );
    }
    assert!(pipeline.talkers.get(&20).unwrap().dropped > 0);

    // 2. 高能量语音积压：到达 force_catchup_ticks 前暂缓强裁，达到后短窗交叉淡变消耗积压且无削波。
    let mut speech_pipeline = PlaybackPipeline::new();
    let pkts = speech_packets(12, 0.45);
    for (seq, pkt) in pkts.into_iter().enumerate() {
        let at = t0 + Duration::from_millis(seq as u64 * 20);
        speech_pipeline.push_incoming(voice_frame(21, seq as u16, at, pkt), t0);
    }
    for i in 0..4 {
        let tick = speech_pipeline.tick(
            t0 + Duration::from_millis(50 + i * 10),
            MIX_SAMPLES_PER_CHANNEL,
        );
        assert!(tick.samples.iter().all(|s| s.abs() <= 1.0));
    }
    assert_eq!(speech_pipeline.talkers.get(&21).unwrap().dropped, 0);

    for i in 4..8 {
        let tick = speech_pipeline.tick(
            t0 + Duration::from_millis(50 + i * 10),
            MIX_SAMPLES_PER_CHANNEL,
        );
        assert!(tick.samples.iter().all(|s| s.abs() <= 1.0));
    }
    assert!(speech_pipeline.talkers.get(&21).unwrap().dropped > 0);
}

#[test]
fn silence_after_packets_uses_plc_then_stops() {
    let mut pipeline = PlaybackPipeline::new();
    let t0 = Instant::now();
    pipeline.push_incoming(frame(3, 0, t0, packet(0.2)), t0);
    let mut now = t0 + Duration::from_millis(45);
    for _ in 0..10 {
        let tick = pipeline.tick(now, MIX_SAMPLES_PER_CHANNEL);
        assert!(tick.samples.iter().all(|sample| sample.abs() <= 1.0));
        now += Duration::from_millis(MIX_FRAME_MS);
    }
    // 超时后先淡出，再移除说话人。
    now += TALKER_TIMEOUT;
    for _ in 0..10 {
        now += Duration::from_millis(MIX_FRAME_MS);
        pipeline.tick(now, MIX_SAMPLES_PER_CHANNEL);
    }
    assert_eq!(pipeline.talker_count(), 0);
}

#[test]
fn deafen_clears_and_renders_silence() {
    let mut pipeline = PlaybackPipeline::new();
    let t0 = Instant::now();
    pipeline.push_incoming(frame(4, 0, t0, packet(0.5)), t0);
    pipeline.set_deafened(true);
    let tick = pipeline.tick(t0 + Duration::from_millis(65), MIX_SAMPLES_PER_CHANNEL);
    assert!(tick.samples.iter().all(|sample| *sample == 0.0));
    assert_eq!(pipeline.talker_count(), 0);
}

#[test]
fn ignores_bad_codec_and_control_frames() {
    let mut pipeline = PlaybackPipeline::new();
    let t0 = Instant::now();
    pipeline.push_incoming(
        VoiceFrame {
            client_id: 5,
            codec: 3,
            seq: 0,
            received_at: t0,
            is_end_of_stream: false,
            data: packet(0.5),
        },
        t0,
    );
    pipeline.push_incoming(frame(6, 0, t0, vec![0]), t0);
    assert_eq!(pipeline.talker_count(), 0);
}

#[test]
fn mixes_multiple_talkers_without_clipping() {
    let mut pipeline = PlaybackPipeline::new();
    let t0 = Instant::now();
    for client_id in [7, 8, 9] {
        pipeline.push_incoming(frame(client_id, 0, t0, packet(client_id as f32)), t0);
    }
    let tick = pipeline.tick(t0 + Duration::from_millis(65), MIX_SAMPLES_PER_CHANNEL);
    assert!(tick.samples.iter().all(|sample| sample.abs() <= 1.0));
    assert!(tick.samples.iter().any(|sample| sample.abs() > 0.001));
}

#[test]
fn output_frame_geometry() {
    let mut pipeline = PlaybackPipeline::new();
    let tick = pipeline.tick(Instant::now(), MIX_SAMPLES_PER_CHANNEL);
    assert_eq!(tick.samples.len(), MIX_SAMPLES);
    assert_eq!(MIX_SAMPLES_PER_CHANNEL, FRAME_SAMPLES_PER_CHANNEL / 2);
}

#[test]
fn loopback_talker_is_mixed_but_excluded_from_talkers_and_remote_level() {
    let t0 = Instant::now();
    let packets = speech_packets(8, 0.4);

    // 只有回环流：可听，但说话人集合为空、远端电平为 0。
    let mut solo = PlaybackPipeline::new();
    for (seq, data) in packets.iter().enumerate() {
        let at = t0 + Duration::from_millis(20 * seq as u64);
        solo.push_incoming(
            voice_frame(LOOPBACK_CLIENT_ID, seq as u16, at, data.clone()),
            at,
        );
    }
    let mut audible = false;
    for step in 0..20 {
        let tick = solo.tick(
            t0 + Duration::from_millis(10 * step),
            MIX_SAMPLES_PER_CHANNEL,
        );
        assert!(tick.talkers.is_empty());
        assert_eq!(tick.remote_rms, 0.0);
        audible |= tick.samples.iter().any(|sample| sample.abs() > 0.001);
    }
    assert!(audible);

    // 远端与回环同时出声：说话人集合只含远端，扬声器静音只清掉远端。
    let mut mixed = PlaybackPipeline::new();
    for (seq, data) in packets.iter().enumerate() {
        let at = t0 + Duration::from_millis(20 * seq as u64);
        mixed.push_incoming(
            voice_frame(LOOPBACK_CLIENT_ID, seq as u16, at, data.clone()),
            at,
        );
        mixed.push_incoming(voice_frame(5, seq as u16, at, data.clone()), at);
    }
    let mut saw_remote = false;
    for step in 0..12 {
        let tick = mixed.tick(
            t0 + Duration::from_millis(10 * step),
            MIX_SAMPLES_PER_CHANNEL,
        );
        assert!(!tick.talkers.contains(&LOOPBACK_CLIENT_ID));
        if tick.talkers == vec![5] && tick.remote_rms > 0.0 {
            saw_remote = true;
        }
    }
    assert!(saw_remote);
    mixed.set_deafened(true);
    assert_eq!(mixed.active_talkers(), vec![LOOPBACK_CLIENT_ID]);
    let late = t0 + Duration::from_millis(120);
    mixed.push_incoming(voice_frame(5, 8, late, packets[0].clone()), late);
    assert_eq!(mixed.active_talkers(), vec![LOOPBACK_CLIENT_ID]);
    let tick = mixed.tick(late, MIX_SAMPLES_PER_CHANNEL);
    assert!(tick.talkers.is_empty());
    assert_eq!(tick.remote_rms, 0.0);
}

#[test]
fn intermittent_short_talkspurts_from_capture_to_playback_trigger_no_plc_or_drops() {
    use crate::capture::CapturePipeline;
    use crate::format::OPUS_MONO;

    let mut capture = CapturePipeline::new(VOICE_CODEC).unwrap();
    capture.begin();
    capture.set_vad_config(0.015, 2);

    let mut playback = PlaybackPipeline::new();
    let mut now = Instant::now();
    let mut seq = 0u16;
    let client_id = 42;

    let speech: Vec<f32> = (0..FRAME_SAMPLES_PER_CHANNEL)
        .map(|i| {
            let t = i as f32 / 48_000.0;
            ((2.0 * std::f32::consts::PI * 190.0 * t).sin()
                + 0.5 * (2.0 * std::f32::consts::PI * 380.0 * t).sin())
                * 0.35
        })
        .collect();
    let quiet = vec![0.0f32; FRAME_SAMPLES_PER_CHANNEL];

    fn push_capture_packets(
        cap: &mut CapturePipeline,
        playback: &mut PlaybackPipeline,
        client_id: i32,
        seq: &mut u16,
        t: &mut Instant,
        peak: &mut f32,
    ) -> bool {
        let mut saw_eos = false;
        while let Some(pkt) = cap.take_packet().unwrap() {
            let is_eos = pkt.data.is_empty();
            saw_eos |= is_eos;
            playback.push_incoming(
                VoiceFrame {
                    client_id,
                    codec: pkt.codec,
                    seq: *seq,
                    received_at: *t,
                    is_end_of_stream: is_eos,
                    data: pkt.data,
                },
                *t,
            );
            *seq = seq.wrapping_add(1);
            let first_tick = playback.tick(*t, MIX_SAMPLES_PER_CHANNEL);
            for sample in &first_tick.samples {
                *peak = peak.max(sample.abs());
            }
            if !first_tick.talkers.is_empty() {
                let second_tick = playback.tick(
                    *t + Duration::from_millis(MIX_FRAME_MS),
                    MIX_SAMPLES_PER_CHANNEL,
                );
                for sample in &second_tick.samples {
                    *peak = peak.max(sample.abs());
                }
            }
            *t += Duration::from_millis(FRAME_MS);
        }
        saw_eos
    }

    // 第 1 段短促发言：3 帧语音 + 静音挂断至 EOS。
    let mut peak_1 = 0.0f32;
    for _ in 0..3 {
        capture.push_capture(&speech, OPUS_MONO);
        push_capture_packets(
            &mut capture,
            &mut playback,
            client_id,
            &mut seq,
            &mut now,
            &mut peak_1,
        );
    }
    let mut eos_1 = false;
    for _ in 0..6 {
        capture.push_capture(&quiet, OPUS_MONO);
        if push_capture_packets(
            &mut capture,
            &mut playback,
            client_id,
            &mut seq,
            &mut now,
            &mut peak_1,
        ) {
            eos_1 = true;
            break;
        }
    }
    assert!(eos_1, "the first utterance should emit an EOS tail packet");
    assert!(
        peak_1 > 0.01,
        "the first short utterance should decode to audible audio"
    );
    if let Some(talker) = playback.talkers.get(&client_id) {
        assert_eq!(talker.plc_generated, 0);
        assert_eq!(talker.dropped, 0);
    }

    // 停顿 120ms（< 500ms）：在余量播完前后均不触发 PLC。
    for _ in 0..12 {
        playback.tick(now, MIX_SAMPLES_PER_CHANNEL);
        if let Some(talker) = playback.talkers.get(&client_id) {
            assert_eq!(talker.plc_generated, 0);
            assert_eq!(talker.dropped, 0);
        }
        now += Duration::from_millis(MIX_FRAME_MS);
    }

    // 第 2 段短促发言：前部 seq 零丢弃且能正常解码出声。
    let mut decoded_peak = 0.0f32;
    for _ in 0..3 {
        capture.push_capture(&speech, OPUS_MONO);
        push_capture_packets(
            &mut capture,
            &mut playback,
            client_id,
            &mut seq,
            &mut now,
            &mut decoded_peak,
        );
    }
    let mut eos_2 = false;
    for _ in 0..6 {
        capture.push_capture(&quiet, OPUS_MONO);
        if push_capture_packets(
            &mut capture,
            &mut playback,
            client_id,
            &mut seq,
            &mut now,
            &mut decoded_peak,
        ) {
            eos_2 = true;
            break;
        }
    }
    assert!(eos_2, "the second utterance should emit an EOS tail packet");
    for _ in 0..10 {
        let tick = playback.tick(now, MIX_SAMPLES_PER_CHANNEL);
        for sample in &tick.samples {
            decoded_peak = decoded_peak.max(sample.abs());
        }
        if let Some(talker) = playback.talkers.get(&client_id) {
            assert_eq!(talker.plc_generated, 0);
            assert_eq!(talker.dropped, 0);
        }
        now += Duration::from_millis(MIX_FRAME_MS);
    }
    assert!(
        decoded_peak > 0.01,
        "the second short utterance should decode to audible audio"
    );
}

#[test]
fn voice_and_music_profiles_clamp_target_delay_and_switch_on_codec_change() {
    let t0 = Instant::now();
    let voice_pkts = speech_packets(24, 0.35);
    let music_pkts = music_packets(24, 0.35);

    // VOICE_CODEC 在强抖动下受限于 40.0..=100.0ms。
    let mut voice_talker = Talker::new(VOICE_CODEC, t0, 1.0).unwrap();
    assert!((voice_talker.target_delay_ms - 40.0).abs() < 1e-6);
    let mut at = t0;
    for (seq, pkt) in voice_pkts.iter().enumerate() {
        voice_talker.push(voice_frame(1, seq as u16, at, pkt.clone()), at);
        assert!(
            (40.0..=100.0).contains(&voice_talker.target_delay_ms),
            "voice target delay out of bounds: {}",
            voice_talker.target_delay_ms
        );
        at += Duration::from_millis(if seq % 2 == 0 { 140 } else { 20 });
    }
    assert!(
        (voice_talker.target_delay_ms - 100.0).abs() < 1e-6,
        "voice target delay should clamp at max 100ms: {}",
        voice_talker.target_delay_ms
    );

    // MUSIC_CODEC 在强抖动下可突破 100ms 并受限于 60.0..=240.0ms。
    let mut music_talker = Talker::new(MUSIC_CODEC, t0, 1.0).unwrap();
    assert!((music_talker.target_delay_ms - 60.0).abs() < 1e-6);
    let mut music_at = t0;
    for (seq, pkt) in music_pkts.iter().enumerate() {
        music_talker.push(frame(2, seq as u16, music_at, pkt.clone()), music_at);
        assert!(
            (60.0..=240.0).contains(&music_talker.target_delay_ms),
            "music target delay out of bounds: {}",
            music_talker.target_delay_ms
        );
        music_at += Duration::from_millis(if seq % 2 == 0 { 140 } else { 20 });
    }
    assert!(
        music_talker.target_delay_ms > 150.0,
        "music target delay should expand beyond voice cap: {}",
        music_talker.target_delay_ms
    );

    // 切回 VOICE_CODEC：同步切换 profile 并将 target_delay_ms clamp 到 40..=100ms。
    let next_seq = music_pkts.len() as u16;
    music_at += Duration::from_millis(20);
    music_talker.push(
        voice_frame(2, next_seq, music_at, voice_pkts[0].clone()),
        music_at,
    );
    assert_eq!(music_talker.codec, VOICE_CODEC);
    assert!(music_talker.profile.use_inband_fec);
    assert!((music_talker.target_delay_ms - 100.0).abs() < 1e-6);

    // 从 VOICE_CODEC（40ms 起点）切到 MUSIC_CODEC：clamp 到 60..=240ms 且关闭 FEC。
    let mut switch_talker = Talker::new(VOICE_CODEC, t0, 1.0).unwrap();
    switch_talker.push(voice_frame(3, 0, t0, voice_pkts[0].clone()), t0);
    assert!((switch_talker.target_delay_ms - 40.0).abs() < 1e-6);
    let t1 = t0 + Duration::from_millis(20);
    switch_talker.push(frame(3, 1, t1, music_pkts[0].clone()), t1);
    assert_eq!(switch_talker.codec, MUSIC_CODEC);
    assert!(!switch_talker.profile.use_inband_fec);
    assert!(
        switch_talker.target_delay_ms >= 60.0 && switch_talker.target_delay_ms <= 240.0,
        "switched music target delay out of bounds: {}",
        switch_talker.target_delay_ms
    );
}

#[test]
fn wifi_jitter_late_packet_preserved_by_plc_hold_and_expands_buffer() {
    let mut pipeline = PlaybackPipeline::new();
    let t0 = Instant::now();
    let pkts = speech_packets(10, 0.35);

    // 起播 3 帧（seq 0, 1, 2），形成 40ms 额外缓冲余量。
    for (seq, pkt) in pkts.iter().take(3).enumerate() {
        let at = t0 + Duration::from_millis(seq as u64 * 20);
        pipeline.push_incoming(voice_frame(30, seq as u16, at, pkt.clone()), at);
    }

    // t0 + 40ms .. t0 + 90ms 播完前 3 帧（seq 0, 1, 2）。
    let mut now = t0 + Duration::from_millis(40);
    for _ in 0..6 {
        pipeline.tick(now, MIX_SAMPLES_PER_CHANNEL);
        now += Duration::from_millis(MIX_FRAME_MS);
    }
    assert_eq!(pipeline.talkers.get(&30).unwrap().expected_seq, Some(3));

    // 模拟 Wi-Fi 45ms 抖动：seq 3（标称 t0+60ms）延后到 t0+105ms 才到达。
    // t0+100ms 欠载触发 1 帧 PLC hold，暂缓推进 expected_seq。
    pipeline.tick(t0 + Duration::from_millis(100), MIX_SAMPLES_PER_CHANNEL);
    {
        let talker = pipeline.talkers.get(&30).unwrap();
        assert_eq!(talker.plc_generated, 1);
        assert_eq!(talker.plc_hold_frames, 1);
        assert_eq!(talker.expected_seq, Some(3));
    }

    // t0+105ms seq 3 晚到（随后 seq 4..7 按后续到达节奏抵达）。
    pipeline.push_incoming(
        voice_frame(30, 3, t0 + Duration::from_millis(105), pkts[3].clone()),
        t0 + Duration::from_millis(105),
    );
    pipeline.push_incoming(
        voice_frame(30, 4, t0 + Duration::from_millis(106), pkts[4].clone()),
        t0 + Duration::from_millis(106),
    );
    pipeline.push_incoming(
        voice_frame(30, 5, t0 + Duration::from_millis(107), pkts[5].clone()),
        t0 + Duration::from_millis(107),
    );
    pipeline.push_incoming(
        voice_frame(30, 6, t0 + Duration::from_millis(120), pkts[6].clone()),
        t0 + Duration::from_millis(120),
    );
    {
        let talker = pipeline.talkers.get(&30).unwrap();
        assert_eq!(talker.dropped, 0);
        assert!(talker.target_delay_ms > 50.0);
    }

    // 消耗完 PLC 后半帧及 seq 3..6（t0+110ms .. t0+190ms），共 90ms，actual 缓冲余量已扩张。
    now = t0 + Duration::from_millis(110);
    for _ in 0..9 {
        pipeline.tick(now, MIX_SAMPLES_PER_CHANNEL);
        now += Duration::from_millis(MIX_FRAME_MS);
    }
    assert_eq!(pipeline.talkers.get(&30).unwrap().expected_seq, Some(7));

    // 后续 seq 7（标称 t0+140ms）再次出现 50ms 抖动于 t0+190ms 才到，
    // 因缓冲深度已在 PLC hold 后扩张，不再反复触发 PLC。
    pipeline.push_incoming(
        voice_frame(30, 7, t0 + Duration::from_millis(190), pkts[7].clone()),
        t0 + Duration::from_millis(190),
    );
    let tick = pipeline.tick(t0 + Duration::from_millis(200), MIX_SAMPLES_PER_CHANNEL);
    assert!(tick.samples.iter().any(|s| s.abs() > 0.001));
    let talker = pipeline.talkers.get(&30).unwrap();
    assert_eq!(talker.plc_generated, 1);
    assert_eq!(talker.dropped, 0);

    // 真正过期迟到包（diff < 0）在丢弃前仍更新 jitter，但保持 last_transit 基准不回退。
    let talker_mut = pipeline.talkers.get_mut(&30).unwrap();
    let anchor_before = talker_mut.last_transit;
    let delay_before = talker_mut.target_delay_ms;
    talker_mut.push(
        voice_frame(30, 5, t0 + Duration::from_millis(260), pkts[5].clone()),
        t0 + Duration::from_millis(260),
    );
    assert_eq!(talker_mut.dropped, 1);
    assert_eq!(talker_mut.last_transit, anchor_before);
    assert!(talker_mut.target_delay_ms > delay_before);
}

#[test]
fn permanent_single_packet_loss_does_not_double_conceal_with_plc_and_fec() {
    // 1. VOICE_CODEC：先欠载触发 1 次 PLC hold，随后 next_seq 到来时不重复调 FEC。
    let mut voice_pipeline = PlaybackPipeline::new();
    let t0 = Instant::now();
    let voice_pkts = speech_packets(6, 0.4);
    for (seq, pkt) in voice_pkts.iter().take(3).enumerate() {
        let at = t0 + Duration::from_millis(seq as u64 * 20);
        voice_pipeline.push_incoming(voice_frame(31, seq as u16, at, pkt.clone()), at);
    }
    let mut now = t0 + Duration::from_millis(40);
    for _ in 0..6 {
        voice_pipeline.tick(now, MIX_SAMPLES_PER_CHANNEL);
        now += Duration::from_millis(MIX_FRAME_MS);
    }
    // seq 3 缺失且 seq 4 尚未到：触发 1 次 PLC hold。
    voice_pipeline.tick(now, MIX_SAMPLES_PER_CHANNEL);
    assert_eq!(voice_pipeline.talkers.get(&31).unwrap().plc_generated, 1);
    assert_eq!(voice_pipeline.talkers.get(&31).unwrap().fec_recovered, 0);

    // seq 4 在下一 tick 到来（seq 3 永久丢失）；连续 10ms tick 耗尽 PLC 后直接推进到 seq 4。
    now += Duration::from_millis(MIX_FRAME_MS);
    voice_pipeline.push_incoming(voice_frame(31, 4, now, voice_pkts[4].clone()), now);
    voice_pipeline.tick(now, MIX_SAMPLES_PER_CHANNEL);
    now += Duration::from_millis(MIX_FRAME_MS);
    voice_pipeline.tick(now, MIX_SAMPLES_PER_CHANNEL);
    {
        let talker = voice_pipeline.talkers.get(&31).unwrap();
        assert_eq!(talker.plc_generated, 1);
        assert_eq!(talker.fec_recovered, 0);
        assert_eq!(talker.expected_seq, Some(5));
        assert_eq!(talker.dropped, 0);
    }

    // 2. MUSIC_CODEC（关闭 FEC）：next_seq 已到达时不调 FEC，先走 1 次 PLC hold 吸收乱序，
    //    永久丢失后直接推进到 next_seq。
    let mut music_pipeline = PlaybackPipeline::new();
    let music_pkts = music_packets(7, 0.35);
    for (seq, pkt) in music_pkts.iter().take(4).enumerate() {
        let at = t0 + Duration::from_millis(seq as u64 * 20);
        music_pipeline.push_incoming(frame(32, seq as u16, at, pkt.clone()), at);
    }
    let mut mnow = t0 + Duration::from_millis(60);
    for _ in 0..8 {
        music_pipeline.tick(mnow, MIX_SAMPLES_PER_CHANNEL);
        mnow += Duration::from_millis(MIX_FRAME_MS);
    }
    // 丢掉 seq 4，直接送达 seq 5。
    music_pipeline.push_incoming(frame(32, 5, mnow, music_pkts[5].clone()), mnow);
    music_pipeline.tick(mnow, MIX_SAMPLES_PER_CHANNEL);
    {
        let talker = music_pipeline.talkers.get(&32).unwrap();
        assert_eq!(talker.fec_recovered, 0);
        assert_eq!(talker.plc_generated, 1);
        assert_eq!(talker.plc_hold_frames, 1);
        assert_eq!(talker.expected_seq, Some(4));
    }

    // seq 4 始终未补回：连续 10ms tick 耗尽 PLC 后直接推进到 seq 5 正常解码，不再重复 PLC。
    mnow += Duration::from_millis(MIX_FRAME_MS);
    music_pipeline.tick(mnow, MIX_SAMPLES_PER_CHANNEL);
    mnow += Duration::from_millis(MIX_FRAME_MS);
    music_pipeline.tick(mnow, MIX_SAMPLES_PER_CHANNEL);
    {
        let talker = music_pipeline.talkers.get(&32).unwrap();
        assert_eq!(talker.fec_recovered, 0);
        assert_eq!(talker.plc_generated, 1);
        assert_eq!(talker.plc_hold_frames, 0);
        assert_eq!(talker.expected_seq, Some(6));
    }
}

#[test]
fn high_energy_catchup_respects_cooldown_and_short_window_splice_without_clipping() {
    let t0 = Instant::now();

    // 1. VOICE_CODEC：force_catchup_ticks = 6，catchup_cooldown_ticks = 4。
    let mut voice_pipeline = PlaybackPipeline::new();
    let voice_pkts = speech_packets(16, 0.45);
    for (seq, pkt) in voice_pkts.into_iter().enumerate() {
        let at = t0 + Duration::from_millis(seq as u64 * 20);
        voice_pipeline.push_incoming(voice_frame(33, seq as u16, at, pkt), t0);
    }

    let mut now = t0 + Duration::from_millis(40);
    for _ in 0..5 {
        let tick = voice_pipeline.tick(now, MIX_SAMPLES_PER_CHANNEL);
        assert!(tick.samples.iter().all(|s| s.abs() <= 1.0));
        assert_eq!(voice_pipeline.talkers.get(&33).unwrap().dropped, 0);
        now += Duration::from_millis(MIX_FRAME_MS);
    }

    let mut first_drop_seen = false;
    let mut drops_during_cooldown = 0u64;
    for _ in 0..10 {
        let tick = voice_pipeline.tick(now, MIX_SAMPLES_PER_CHANNEL);
        assert!(tick.samples.iter().all(|s| s.abs() <= 1.0));
        let talker = voice_pipeline.talkers.get(&33).unwrap();
        if !first_drop_seen && talker.dropped > 0 {
            first_drop_seen = true;
            assert_eq!(talker.dropped, 1);
            assert_eq!(talker.overload_streak, 0);
            assert_eq!(
                talker.catchup_cooldown,
                JitterProfile::VOICE.catchup_cooldown_ticks
            );
            // 接下来的 4 个冷却 tick 内不能继续丢帧。
            for _ in 0..JitterProfile::VOICE.catchup_cooldown_ticks {
                now += Duration::from_millis(MIX_FRAME_MS);
                let cd_tick = voice_pipeline.tick(now, MIX_SAMPLES_PER_CHANNEL);
                assert!(cd_tick.samples.iter().all(|s| s.abs() <= 1.0));
                drops_during_cooldown = voice_pipeline.talkers.get(&33).unwrap().dropped;
            }
            break;
        }
        now += Duration::from_millis(MIX_FRAME_MS);
    }
    assert!(
        first_drop_seen,
        "voice backlog should trigger forced catchup"
    );
    assert_eq!(drops_during_cooldown, 1);

    // 2. MUSIC_CODEC：force_catchup_ticks = 15，catchup_cooldown_ticks = 8。
    let mut music_pipeline = PlaybackPipeline::new();
    let music_pkts = music_packets(22, 0.45);
    for (seq, pkt) in music_pkts.into_iter().enumerate() {
        let at = t0 + Duration::from_millis(seq as u64 * 20);
        music_pipeline.push_incoming(frame(34, seq as u16, at, pkt), t0);
    }
    let mut mnow = t0 + Duration::from_millis(60);
    for _ in 0..14 {
        let tick = music_pipeline.tick(mnow, MIX_SAMPLES_PER_CHANNEL);
        assert!(tick.samples.iter().all(|s| s.abs() <= 1.0));
        assert_eq!(music_pipeline.talkers.get(&34).unwrap().dropped, 0);
        mnow += Duration::from_millis(MIX_FRAME_MS);
    }

    let mut music_dropped = false;
    for _ in 0..4 {
        let tick = music_pipeline.tick(mnow, MIX_SAMPLES_PER_CHANNEL);
        assert!(tick.samples.iter().all(|s| s.abs() <= 1.0));
        let talker = music_pipeline.talkers.get(&34).unwrap();
        if talker.dropped > 0 {
            music_dropped = true;
            assert_eq!(talker.dropped, 1);
            assert_eq!(
                talker.catchup_cooldown,
                JitterProfile::MUSIC.catchup_cooldown_ticks
            );
            break;
        }
        mnow += Duration::from_millis(MIX_FRAME_MS);
    }
    assert!(
        music_dropped,
        "music backlog should trigger forced catchup after 15 ticks"
    );
}

#[test]
fn tick_ref_reuses_buffers_without_reallocating_and_matches_single_pass_soft_clip() {
    let t0 = Instant::now();
    let mut pipeline = PlaybackPipeline::new();
    let voice_pkts = music_packets(8, 0.75);
    let loopback_pkts = music_packets(8, 0.35);

    // Warm up remote + loopback buffers once to establish steady-state capacity.
    pipeline.push_incoming(frame(10, 0, t0, voice_pkts[0].clone()), t0);
    pipeline.push_incoming(
        frame(LOOPBACK_CLIENT_ID, 0, t0, loopback_pkts[0].clone()),
        t0,
    );
    let _ = pipeline.tick_ref(t0 + Duration::from_millis(60), MIX_SAMPLES_PER_CHANNEL);

    let mix_ptr = pipeline.mix_buf.as_ptr();
    let mix_cap = pipeline.mix_buf.capacity();
    let lb_ptr = pipeline.loopback_buf.as_ptr();
    let lb_cap = pipeline.loopback_buf.capacity();
    let talkers_ptr = pipeline.talkers_buf.as_ptr();
    let talkers_cap = pipeline.talkers_buf.capacity();
    assert!(mix_cap >= MIX_SAMPLES_PER_CHANNEL * 2);
    assert!(lb_cap >= MIX_SAMPLES_PER_CHANNEL * 2);

    for (seq, (v_pkt, lb_pkt)) in voice_pkts
        .into_iter()
        .zip(loopback_pkts)
        .enumerate()
        .skip(1)
    {
        let at = t0 + Duration::from_millis(seq as u64 * 20);
        pipeline.push_incoming(frame(10, seq as u16, at, v_pkt), at);
        pipeline.push_incoming(frame(LOOPBACK_CLIENT_ID, seq as u16, at, lb_pkt), at);
    }

    let mut now = t0 + Duration::from_millis(80);
    let mut saw_audio = false;
    for _ in 0..16 {
        let tick = pipeline.tick_ref(now, MIX_SAMPLES_PER_CHANNEL);
        if tick.has_audio {
            saw_audio = true;
        }
        assert_eq!(tick.samples.len(), MIX_SAMPLES_PER_CHANNEL * 2);
        assert!(tick.samples.iter().all(|s| s.abs() <= 1.0));
        assert!(tick.remote_rms >= 0.0 && tick.remote_rms <= 1.0);
        now += Duration::from_millis(MIX_FRAME_MS);
    }

    assert!(saw_audio);
    assert_eq!(pipeline.mix_buf.as_ptr(), mix_ptr);
    assert_eq!(pipeline.mix_buf.capacity(), mix_cap);
    assert_eq!(pipeline.loopback_buf.as_ptr(), lb_ptr);
    assert_eq!(pipeline.loopback_buf.capacity(), lb_cap);
    assert_eq!(pipeline.talkers_buf.as_ptr(), talkers_ptr);
    assert_eq!(pipeline.talkers_buf.capacity(), talkers_cap);
}

fn rms(samples: &[f32]) -> f32 {
    if samples.is_empty() {
        return 0.0;
    }
    let sum: f32 = samples.iter().map(|s| s * s).sum();
    (sum / samples.len() as f32).sqrt()
}

#[test]
fn priority_speaker_smoothly_ducks_normal_speaker_and_releases() {
    let t0 = Instant::now();
    let mut baseline = PlaybackPipeline::new();
    let mut ducked = PlaybackPipeline::new();
    ducked.set_priority_speakers([1]);

    let normal_pkts = music_packets(16, 0.30);
    let priority_pkts = music_packets(8, 0.30);

    // 先测无优先发言人时的基线普通说话人 RMS。
    for (seq, pkt) in normal_pkts.iter().enumerate() {
        let at = t0 + Duration::from_millis(seq as u64 * 20);
        baseline.push_incoming(frame(2, seq as u16, at, pkt.clone()), at);
        ducked.push_incoming(frame(2, seq as u16, at, pkt.clone()), at);
    }
    for (seq, pkt) in priority_pkts.iter().enumerate() {
        let at = t0 + Duration::from_millis(seq as u64 * 20);
        ducked.push_incoming(frame(1, seq as u16, at, pkt.clone()), at);
    }

    let mut now = t0 + Duration::from_millis(60);
    let mut min_duck_gain = 1.0f32;
    for _ in 0..20 {
        let _ = baseline.tick_ref(now, MIX_SAMPLES_PER_CHANNEL);
        let _ = ducked.tick_ref(now, MIX_SAMPLES_PER_CHANNEL);
        min_duck_gain = min_duck_gain.min(ducked.duck_gain());
        now += Duration::from_millis(MIX_FRAME_MS);
    }
    // 经过 150+ ms，闪避增益应平滑收敛至接近 PRIORITY_DUCK_TARGET_GAIN (~0.178)。
    assert!(
        (min_duck_gain - PRIORITY_DUCK_TARGET_GAIN).abs() < 0.05,
        "expected duck gain near {PRIORITY_DUCK_TARGET_GAIN}, got {min_duck_gain}"
    );

    // 优先发言人停声后，经过 250ms 保持 + 释放窗口，增益应平滑回升回 1.0。
    for _ in 0..200 {
        let _ = ducked.tick_ref(now, MIX_SAMPLES_PER_CHANNEL);
        now += Duration::from_millis(MIX_FRAME_MS);
    }
    assert!(
        (ducked.duck_gain() - 1.0).abs() < 0.02,
        "expected duck gain to recover to 1.0, got {}",
        ducked.duck_gain()
    );
}

#[test]
fn silent_priority_speaker_and_loopback_and_peer_priority_speakers_behave_correctly() {
    let t0 = Instant::now();
    let mut pipeline = PlaybackPipeline::new();
    pipeline.set_priority_speakers([1, 2]);

    // 1. 静音优先发言人（幅值 0.0）绝不触发闪避。
    let silent_pkts = music_packets(8, 0.0);
    for (seq, pkt) in silent_pkts.iter().enumerate() {
        let at = t0 + Duration::from_millis(seq as u64 * 20);
        pipeline.push_incoming(frame(1, seq as u16, at, pkt.clone()), at);
    }
    let mut now = t0 + Duration::from_millis(60);
    for _ in 0..16 {
        let _ = pipeline.tick_ref(now, MIX_SAMPLES_PER_CHANNEL);
        now += Duration::from_millis(MIX_FRAME_MS);
    }
    assert_eq!(
        pipeline.duck_gain(),
        1.0,
        "silent priority speaker must not trigger ducking"
    );

    // 2. 两位优先发言人同时发声互不闪避：混音能量应高于单人（不压低第二位优先发言人）。
    let mut one_priority = PlaybackPipeline::new();
    one_priority.set_priority_speakers([1]);
    let mut two_priorities = PlaybackPipeline::new();
    two_priorities.set_priority_speakers([1, 2]);
    let pkts_a = music_packets(10, 0.22);
    let pkts_b = music_packets(10, 0.22);
    for seq in 0..10 {
        let at = t0 + Duration::from_millis(seq as u64 * 20);
        one_priority.push_incoming(frame(1, seq as u16, at, pkts_a[seq].clone()), at);
        two_priorities.push_incoming(frame(1, seq as u16, at, pkts_a[seq].clone()), at);
        two_priorities.push_incoming(frame(2, seq as u16, at, pkts_b[seq].clone()), at);
    }
    let mut r_one = 0.0f32;
    let mut r_two = 0.0f32;
    now = t0 + Duration::from_millis(60);
    for _ in 0..12 {
        r_one = r_one.max(rms(one_priority
            .tick_ref(now, MIX_SAMPLES_PER_CHANNEL)
            .samples));
        r_two = r_two.max(rms(two_priorities
            .tick_ref(now, MIX_SAMPLES_PER_CHANNEL)
            .samples));
        now += Duration::from_millis(MIX_FRAME_MS);
    }
    assert!(
        r_two > r_one * 1.4,
        "multiple priority speakers must not duck each other: one={r_one}, two={r_two}"
    );

    // 3. 本地回环测试流绝不受优先发言人闪避影响（禁听态优先发言人也不应触发闪避）。
    let mut lb_only = PlaybackPipeline::new();
    let mut lb_with_priority = PlaybackPipeline::new();
    lb_with_priority.set_priority_speakers([1]);
    lb_with_priority.set_deafened(true);
    let lb_pkts = music_packets(10, 0.25);
    for seq in 0..10 {
        let at = t0 + Duration::from_millis(seq as u64 * 20);
        lb_only.push_incoming(
            frame(LOOPBACK_CLIENT_ID, seq as u16, at, lb_pkts[seq].clone()),
            at,
        );
        lb_with_priority.push_incoming(
            frame(LOOPBACK_CLIENT_ID, seq as u16, at, lb_pkts[seq].clone()),
            at,
        );
        lb_with_priority.push_incoming(frame(1, seq as u16, at, pkts_a[seq].clone()), at);
    }
    now = t0 + Duration::from_millis(60);
    for _ in 0..12 {
        let a = lb_only
            .tick_ref(now, MIX_SAMPLES_PER_CHANNEL)
            .samples
            .to_vec();
        let b = lb_with_priority
            .tick_ref(now, MIX_SAMPLES_PER_CHANNEL)
            .samples
            .to_vec();
        assert_eq!(a, b);
        assert_eq!(lb_with_priority.duck_gain(), 1.0);
        now += Duration::from_millis(MIX_FRAME_MS);
    }
}

fn synthetic_cue_samples(frames: usize, amplitude: f32) -> std::sync::Arc<[f32]> {
    let mut samples = Vec::with_capacity(frames * 2);
    for i in 0..frames {
        let value = if i % 2 == 0 { amplitude } else { -amplitude };
        samples.push(value);
        samples.push(value);
    }
    samples.into()
}

#[test]
fn member_volume_ramps_smoothly_and_local_mute_hides_ring_rms_and_priority_ducking() {
    let t0 = Instant::now();
    let pkts = music_packets(16, 0.25);

    // 1. Gain ramp from 1.0 to 2.0 (+100%) and down to 0.0 (-100%) occurs without jumps.
    let mut ramped = PlaybackPipeline::new();
    for (seq, pkt) in pkts.iter().enumerate() {
        let at = t0 + Duration::from_millis(seq as u64 * 20);
        ramped.push_incoming(frame(5, seq as u16, at, pkt.clone()), at);
    }
    let mut now = t0 + Duration::from_millis(60);
    let mut baseline_rms = 0.0f32;
    for _ in 0..6 {
        baseline_rms = rms(ramped.tick_ref(now, MIX_SAMPLES_PER_CHANNEL).samples);
        now += Duration::from_millis(MIX_FRAME_MS);
    }
    assert!(baseline_rms > 0.05);

    ramped.set_member_audio([(
        5,
        crate::member_audio::MemberAudioParams::normalized(100, false),
    )]);
    let boosted = ramped.tick_ref(now, MIX_SAMPLES_PER_CHANNEL);
    let boosted_rms = rms(boosted.samples);
    assert!(
        boosted_rms > baseline_rms * 1.25 && boosted_rms < baseline_rms * 2.1,
        "expected smooth upward ramp: base={baseline_rms}, boosted={boosted_rms}"
    );
    now += Duration::from_millis(MIX_FRAME_MS);
    let settled_rms = rms(ramped.tick_ref(now, MIX_SAMPLES_PER_CHANNEL).samples);
    assert!(
        settled_rms > boosted_rms * 0.95,
        "expected settled +100% gain: boosted={boosted_rms}, settled={settled_rms}"
    );

    // 2. Local mute immediately excludes member from talkers, zeroes remote_rms, and blocks priority ducking.
    let mut muted_pipeline = PlaybackPipeline::new();
    muted_pipeline.set_priority_speakers([1]);
    muted_pipeline.set_member_audio([(
        1,
        crate::member_audio::MemberAudioParams::normalized(100, true),
    )]);
    muted_pipeline.push_incoming(frame(1, 0, t0, pkts[0].clone()), t0);
    muted_pipeline.push_incoming(
        frame(1, 1, t0 + Duration::from_millis(20), pkts[1].clone()),
        t0,
    );
    muted_pipeline.push_incoming(
        frame(1, 2, t0 + Duration::from_millis(40), pkts[2].clone()),
        t0,
    );
    muted_pipeline.push_incoming(
        frame(1, 3, t0 + Duration::from_millis(60), pkts[3].clone()),
        t0,
    );
    muted_pipeline.push_incoming(frame(LOOPBACK_CLIENT_ID, 0, t0, pkts[0].clone()), t0);
    // Loopback is never affected by member overrides even if accidentally passed.
    muted_pipeline.set_member_audio([
        (
            1,
            crate::member_audio::MemberAudioParams::normalized(100, true),
        ),
        (
            LOOPBACK_CLIENT_ID,
            crate::member_audio::MemberAudioParams::normalized(-100, true),
        ),
    ]);
    let mut mnow = t0 + Duration::from_millis(60);
    for _ in 0..8 {
        let tick = muted_pipeline.tick_ref(mnow, MIX_SAMPLES_PER_CHANNEL);
        assert!(
            tick.talkers.is_empty(),
            "locally muted speaker must not show speaking ring"
        );
        assert_eq!(tick.remote_rms, 0.0);
        assert_eq!(muted_pipeline.duck_gain(), 1.0);
        mnow += Duration::from_millis(MIX_FRAME_MS);
    }
}

#[test]
fn cues_respect_deafen_bypass_group_interrupt_concurrency_cap_and_rms_isolation() {
    let t0 = Instant::now();
    let mut pipeline = PlaybackPipeline::new();
    let cue = synthetic_cue_samples(MIX_SAMPLES_PER_CHANNEL * 4, 0.5);

    // Non-bypass cue plays without polluting talkers or remote_rms.
    pipeline.enqueue_cue(crate::cues::CueGroup::Channel, cue.clone(), 0.8, false);
    let tick = pipeline.tick_ref(t0, MIX_SAMPLES_PER_CHANNEL);
    assert!(tick.has_audio);
    assert!(tick.talkers.is_empty());
    assert_eq!(tick.remote_rms, 0.0);
    assert!(rms(tick.samples) > 0.2);

    // Deafening drops non-bypass cues while speaker_mute (bypass_deafen=true) plays through.
    pipeline.set_deafened(true);
    pipeline.enqueue_cue(crate::cues::CueGroup::Channel, cue.clone(), 0.8, false);
    assert!(!pipeline.has_active_cues());
    pipeline.enqueue_cue(crate::cues::CueGroup::Speaker, cue.clone(), 1.0, true);
    assert!(pipeline.has_active_cues());
    assert!(pipeline.has_bypass_deafen_cues());
    let bypass_tick = pipeline.tick_ref(
        t0 + Duration::from_millis(MIX_FRAME_MS),
        MIX_SAMPLES_PER_CHANNEL,
    );
    assert!(bypass_tick.has_audio);
    assert!(rms(bypass_tick.samples) > 0.2);
    assert!(bypass_tick.talkers.is_empty());
    assert_eq!(bypass_tick.remote_rms, 0.0);

    // Same-group interruption starts a 5ms fadeout on the older cue.
    pipeline.set_deafened(false);
    pipeline.enqueue_cue(crate::cues::CueGroup::Microphone, cue.clone(), 1.0, false);
    let before_interrupt = pipeline.active_cues.len();
    pipeline.enqueue_cue(crate::cues::CueGroup::Microphone, cue.clone(), 1.0, false);
    assert_eq!(pipeline.active_cues.len(), before_interrupt + 1);
    let fading_count = pipeline
        .active_cues
        .iter()
        .filter(|c| c.fade_remaining_frames.is_some())
        .count();
    assert_eq!(fading_count, 1);

    // Exceeding MAX_CONCURRENT_CUES fades out the oldest non-fading cue.
    let mut cap_pipeline = PlaybackPipeline::new();
    for group in [
        crate::cues::CueGroup::Connection,
        crate::cues::CueGroup::Channel,
        crate::cues::CueGroup::Poke,
        crate::cues::CueGroup::DirectMessage,
        crate::cues::CueGroup::Microphone,
    ] {
        cap_pipeline.enqueue_cue(group, cue.clone(), 0.6, false);
    }
    let live_cues = cap_pipeline
        .active_cues
        .iter()
        .filter(|c| c.fade_remaining_frames.is_none())
        .count();
    assert_eq!(live_cues, MAX_CONCURRENT_CUES);
}

#[test]
fn warmup_holds_cue_cursor_during_cold_start_silence() {
    let t0 = Instant::now();
    let mut pipeline = PlaybackPipeline::new();
    let cue = synthetic_cue_samples(MIX_SAMPLES_PER_CHANNEL * 2, 0.5);
    pipeline.prime_cue_warmup();
    pipeline.enqueue_cue(crate::cues::CueGroup::Connection, cue, 1.0, false);

    // First 30ms (3 x 10ms ticks) emit pure silence and keep cue cursor at 0.
    for step in 0..3 {
        let tick = pipeline.tick_ref(
            t0 + Duration::from_millis(step * MIX_FRAME_MS),
            MIX_SAMPLES_PER_CHANNEL,
        );
        assert!(tick.samples.iter().all(|&s| s == 0.0));
        assert_eq!(pipeline.active_cues[0].cursor_frame, 0);
    }
    let fourth = pipeline.tick_ref(t0 + Duration::from_millis(30), MIX_SAMPLES_PER_CHANNEL);
    assert!(fourth.has_audio);
    assert_eq!(
        pipeline.active_cues[0].cursor_frame,
        MIX_SAMPLES_PER_CHANNEL
    );
}
