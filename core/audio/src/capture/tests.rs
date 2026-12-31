use std::time::Instant;

use super::*;
use crate::format::{FRAME_SAMPLES_PER_CHANNEL, MUSIC_CODEC, OPUS_MONO, OPUS_STEREO, VOICE_CODEC};
use std::sync::{Arc, Mutex};

#[derive(Default)]
struct TestEncoderState {
    fail_next: bool,
    budget: Option<usize>,
}

struct TestEncoder {
    inner: OpusEncoder,
    state: Arc<Mutex<TestEncoderState>>,
}

impl TestEncoder {
    fn new(codec: i32) -> (Self, Arc<Mutex<TestEncoderState>>) {
        let state = Arc::new(Mutex::new(TestEncoderState::default()));
        (
            Self {
                inner: OpusEncoder::new(codec).unwrap(),
                state: Arc::clone(&state),
            },
            state,
        )
    }
}

impl FrameEncoder for TestEncoder {
    fn codec(&self) -> i32 {
        self.inner.codec()
    }

    fn bitrate_bps(&self) -> i32 {
        self.inner.bitrate_bps()
    }

    fn packet_loss_perc(&self) -> u8 {
        self.inner.packet_loss_perc()
    }

    fn set_packet_loss_perc(&mut self, perc: u8) {
        self.inner.set_packet_loss_perc(perc);
    }

    fn set_bitrate_bps(&mut self, bitrate_bps: i32) {
        self.inner.set_bitrate_bps(bitrate_bps);
    }

    fn reset_count(&self) -> u64 {
        self.inner.reset_count()
    }

    fn reset(&mut self) -> Result<(), AudioError> {
        self.inner.reset()
    }

    fn encode(&mut self, pcm: &[f32], output: &mut [u8]) -> Result<usize, AudioError> {
        let (fail_next, budget) = {
            let mut state = match self.state.lock() {
                Ok(guard) => guard,
                Err(poisoned) => poisoned.into_inner(),
            };
            let fail_next = state.fail_next;
            state.fail_next = false;
            (fail_next, state.budget)
        };
        if fail_next {
            return Err(CodecError::Opus("injected encode failure".into()).into());
        }
        match budget {
            Some(limit) => {
                let capped = limit.min(output.len());
                self.inner.encode(pcm, &mut output[..capped])
            }
            None => self.inner.encode(pcm, output),
        }
    }
}

fn speech_wave(channels: u16, amplitude: f32) -> Vec<f32> {
    let ch = channels as usize;
    let mut out = Vec::with_capacity(FRAME_SAMPLES_PER_CHANNEL * ch);
    for i in 0..FRAME_SAMPLES_PER_CHANNEL {
        let t = i as f32 / 48_000.0;
        let base = (2.0 * std::f32::consts::PI * 180.0 * t).sin()
            + 0.55 * (2.0 * std::f32::consts::PI * 360.0 * t).sin()
            + 0.3 * (2.0 * std::f32::consts::PI * 540.0 * t).sin();
        let sample = (base * 0.55 * amplitude).clamp(-1.0, 1.0);
        for _ in 0..ch {
            out.push(sample);
        }
    }
    out
}

fn loud_frame(channels: u16) -> Vec<f32> {
    speech_wave(channels, 0.55)
}

fn passthrough_voice_pipeline() -> CapturePipeline {
    let mut pipeline = CapturePipeline::new(VOICE_CODEC).unwrap();
    pipeline.set_noise_suppression(false);
    pipeline
}

#[test]
fn pacer_idle_reset_and_relocate() {
    let mut pacer = VoicePacer::default();
    let t0 = Instant::now();
    assert!(pacer.due(t0, true));
    pacer.advance();
    assert!(!pacer.due(t0 + Duration::from_millis(5), true));
    assert!(!pacer.due(t0 + Duration::from_millis(5), false));
    assert!(pacer.due(t0 + Duration::from_millis(10), true));
    pacer.advance();
    let late = t0 + Duration::from_millis(250);
    assert!(pacer.due(late, true));
}

#[test]
fn voice_pipeline_encodes_one_frame() {
    let mut pipeline = passthrough_voice_pipeline();
    pipeline.begin();
    pipeline.push_capture(&loud_frame(1), OPUS_MONO);
    let packet = pipeline
        .take_packet()
        .unwrap()
        .expect("should produce a voice packet");
    assert_eq!(packet.codec, VOICE_CODEC);
    assert!(!packet.data.is_empty());
    assert!(packet.data.len() < MAX_PACKET_BYTES);
}

#[test]
fn music_pipeline_encodes_stereo() {
    let mut pipeline = CapturePipeline::new(MUSIC_CODEC).unwrap();
    pipeline.begin();
    pipeline.push_capture(&loud_frame(2), OPUS_STEREO);
    let packet = pipeline
        .take_packet()
        .unwrap()
        .expect("should produce a music packet");
    assert_eq!(packet.codec, MUSIC_CODEC);
}

#[test]
fn music_talkspurts_fit_transport_and_decode_after_ptt_resets() {
    let mut pipeline = CapturePipeline::new(MUSIC_CODEC).unwrap();
    pipeline.begin();
    pipeline.set_ptt_mode(true);
    let samples: Vec<f32> = (0..frame_samples(2))
        .map(|index| (index as f32 * 0.0007).sin() * 0.92)
        .collect();
    let mut decoder = crate::codec::OpusDecoder::new().unwrap();
    let mut decoded = vec![0.0f32; crate::format::MAX_OPUS_SAMPLES];
    for _ in 0..3 {
        pipeline.set_ptt_active(true);
        pipeline.push_capture(&samples, OPUS_STEREO);
        let packet = pipeline.take_packet().unwrap().unwrap();
        assert!(packet.data.len() <= 484);
        assert_eq!(
            decoder.decode_normal(&packet.data, &mut decoded).unwrap(),
            FRAME_SAMPLES_PER_CHANNEL
        );
        pipeline.set_ptt_active(false);
        let tail = pipeline
            .take_packet()
            .unwrap()
            .expect("should produce a fade-out tail frame");
        assert!(tail.data.len() <= 484);
        assert_eq!(
            decoder.decode_normal(&tail.data, &mut decoded).unwrap(),
            FRAME_SAMPLES_PER_CHANNEL
        );
        let eos = pipeline
            .take_packet()
            .unwrap()
            .expect("should produce an EOS tail packet");
        assert!(eos.data.is_empty());
        assert!(pipeline.take_packet().unwrap().is_none());
    }
}

#[test]
fn muted_pipeline_does_not_send() {
    let mut pipeline = passthrough_voice_pipeline();
    pipeline.begin();
    pipeline.push_capture(&loud_frame(1), OPUS_MONO);
    pipeline.set_muted(true);
    assert!(pipeline.take_packet().unwrap().is_none());
    pipeline.set_muted(false);
    // 解静音后必须等新样本，不能补发静音期间的音频。
    assert!(pipeline.take_packet().unwrap().is_none());
    pipeline.push_capture(&loud_frame(1), OPUS_MONO);
    assert!(pipeline.take_packet().unwrap().is_some());
}

#[test]
fn deafen_blocks_transmit() {
    let mut pipeline = passthrough_voice_pipeline();
    pipeline.begin();
    pipeline.push_capture(&loud_frame(1), OPUS_MONO);
    pipeline.set_deafened(true);
    assert!(pipeline.take_packet().unwrap().is_none());
    pipeline.set_deafened(false);
    pipeline.push_capture(&loud_frame(1), OPUS_MONO);
    assert!(pipeline.take_packet().unwrap().is_some());
}

#[test]
fn ptt_mode_ignores_vad_until_pressed() {
    let mut pipeline = passthrough_voice_pipeline();
    pipeline.begin();
    pipeline.set_ptt_mode(true);
    pipeline.push_capture(&loud_frame(1), OPUS_MONO);
    assert!(pipeline.take_packet().unwrap().is_none());

    pipeline.set_ptt_active(true);
    pipeline.push_capture(&loud_frame(1), OPUS_MONO);
    assert!(pipeline.take_packet().unwrap().is_some());
}

#[test]
fn codec_switch_rebuilds_encoder_and_target() {
    let mut pipeline = passthrough_voice_pipeline();
    assert_eq!(pipeline.channels(), 1);
    pipeline.set_codec(MUSIC_CODEC).unwrap();
    assert_eq!(pipeline.channels(), 2);
    assert_eq!(pipeline.codec(), MUSIC_CODEC);
    pipeline.begin();
    pipeline.push_capture(&loud_frame(2), OPUS_STEREO);
    assert!(pipeline.take_packet().unwrap().is_some());
}

#[test]
fn unsupported_codec_is_rejected() {
    assert!(matches!(
        CapturePipeline::new(3),
        Err(AudioError::UnsupportedCodec(3))
    ));
}

#[test]
fn buffer_is_bounded() {
    let mut pipeline = passthrough_voice_pipeline();
    pipeline.begin();
    pipeline.set_ptt_mode(true);
    pipeline.set_ptt_active(true);
    for _ in 0..40 {
        pipeline.push_capture(&loud_frame(1), OPUS_MONO);
    }
    let mut emitted = 0;
    while let Some(pkt) = pipeline.take_packet().unwrap() {
        if !pkt.data.is_empty() {
            emitted += 1;
        }
    }
    assert!(
        (1..=12).contains(&emitted),
        "a 40-frame burst must stay bounded to ~240 ms of buffered audio, emitted={emitted}"
    );
}

#[test]
fn partial_frames_wait_without_zero_padding_and_keep_phase() {
    let mut pipeline = passthrough_voice_pipeline();
    pipeline.begin();
    pipeline.set_ptt_mode(true);
    pipeline.set_ptt_active(true);

    // 模拟 512 样本回调（约 10.67ms），不足 960 样本时绝不补零发包。
    let first_half: Vec<f32> = (0..512).map(|i| (i as f32 * 0.03).sin() * 0.5).collect();
    pipeline.push_capture(&first_half, OPUS_MONO);
    assert!(!pipeline.has_ready_frame());
    assert!(pipeline.take_packet().unwrap().is_none());

    // 第二批到达后，512 + 512 = 1024 >= 960，产出完整 20ms 包且保留余下 64 样本。
    let second_half: Vec<f32> = (512..1024).map(|i| (i as f32 * 0.03).sin() * 0.5).collect();
    pipeline.push_capture(&second_half, OPUS_MONO);
    assert!(pipeline.has_ready_frame());
    let packet = pipeline
        .take_packet()
        .unwrap()
        .expect("should produce a packet after 20 ms");

    // The remaining 64 samples plus 896 new samples complete exactly one more frame.
    let continuation: Vec<f32> = (1024..1920)
        .map(|i| (i as f32 * 0.03).sin() * 0.5)
        .collect();
    pipeline.push_capture(&continuation, OPUS_MONO);
    assert!(pipeline.has_ready_frame());
    assert!(pipeline.take_packet().unwrap().is_some());
    assert!(pipeline.take_packet().unwrap().is_none());

    let mut decoder = crate::codec::OpusDecoder::new().unwrap();
    let mut decoded = vec![0.0f32; crate::format::MAX_OPUS_SAMPLES];
    let decoded_samples = decoder.decode_normal(&packet.data, &mut decoded).unwrap();
    assert_eq!(decoded_samples, FRAME_SAMPLES_PER_CHANNEL);
}

#[test]
fn silent_frame_does_not_discard_samples_of_next_frame() {
    let mut pipeline = passthrough_voice_pipeline();
    pipeline.begin();
    // 推入 960 个静音 + 960 个有效语音：第一帧静音不应清空第二帧样本。
    let mut samples = vec![0.0; FRAME_SAMPLES_PER_CHANNEL];
    samples.extend(loud_frame(1));
    pipeline.push_capture(&samples, OPUS_MONO);

    assert!(pipeline.take_packet().unwrap().is_none());
    // The speech frame triggers VAD and emits the retained preroll plus the trigger frame.
    assert!(pipeline.take_packet().unwrap().is_some());
    assert!(pipeline.take_packet().unwrap().is_some());
    assert!(pipeline.take_packet().unwrap().is_none());
}

#[test]
fn vad_config_updates_threshold_and_hangover_frames() {
    let mut pipeline = passthrough_voice_pipeline();
    pipeline.set_noise_suppression(false);
    pipeline.begin();
    // 提高门限到 0.5、hangover 为 2 帧：使用 400 Hz 语音频带信号避免被 80 Hz 高通滤除。
    pipeline.set_vad_config(0.5, 2);
    let tone = |amp: f32| -> Vec<f32> {
        (0..FRAME_SAMPLES_PER_CHANNEL)
            .map(|i| (std::f32::consts::TAU * 400.0 * i as f32 / 48_000.0).sin() * amp)
            .collect()
    };
    let below = tone(0.4); // 平均绝对振幅约 0.255 < 0.5
    let above = tone(0.95); // 平均绝对振幅约 0.605 > 0.5
    let quiet = vec![0.0; FRAME_SAMPLES_PER_CHANNEL];

    pipeline.push_capture(&below, OPUS_MONO);
    assert!(pipeline.take_packet().unwrap().is_none());

    pipeline.push_capture(&above, OPUS_MONO);
    let preroll = pipeline.take_packet().unwrap().expect("pre-roll frame");
    assert!(!preroll.data.is_empty());
    let trigger = pipeline.take_packet().unwrap().expect("trigger frame");
    assert!(!trigger.data.is_empty());
    assert!(pipeline.take_packet().unwrap().is_none());

    pipeline.push_capture(&quiet, OPUS_MONO);
    let h1 = pipeline.take_packet().unwrap().expect("hangover 1");
    assert!(!h1.data.is_empty());

    pipeline.push_capture(&quiet, OPUS_MONO);
    let h2 = pipeline.take_packet().unwrap().expect("hangover 2");
    assert!(!h2.data.is_empty());

    pipeline.push_capture(&quiet, OPUS_MONO);
    let eos = pipeline.take_packet().unwrap().expect("EOS after hangover");
    assert!(eos.data.is_empty());
    assert!(pipeline.take_packet().unwrap().is_none());
}

#[test]
fn vad_ptt_and_mute_emit_fade_out_tail_and_single_eos_packet() {
    // 1. VAD 挂断：末帧做线性淡出，随后紧跟 1 个 0 字节 EOS 尾包。
    let mut vad_pipeline = passthrough_voice_pipeline();
    vad_pipeline.begin();
    vad_pipeline.set_vad_config(0.015, 1);
    let quiet = vec![0.0; FRAME_SAMPLES_PER_CHANNEL];
    vad_pipeline.push_capture(&loud_frame(1), OPUS_MONO);
    assert!(vad_pipeline.take_packet().unwrap().is_some());

    let mut vad_packets = Vec::new();
    let mut last_non_eos_pcm = Vec::new();
    for _ in 0..5 {
        vad_pipeline.push_capture(&quiet, OPUS_MONO);
        while let Some(pkt) = vad_pipeline.take_packet().unwrap() {
            if !pkt.data.is_empty() {
                last_non_eos_pcm = vad_pipeline.last_encoded_pcm().to_vec();
            }
            let is_eos = pkt.data.is_empty();
            vad_packets.push(pkt);
            if is_eos {
                break;
            }
        }
        if vad_packets.last().is_some_and(|p| p.data.is_empty()) {
            break;
        }
    }
    assert!(
        vad_packets.len() >= 2,
        "should produce a hang-up fade-out tail and an EOS packet"
    );
    assert!(
        vad_packets.last().is_some_and(|p| p.data.is_empty()),
        "should produce a zero-byte EOS tail packet"
    );
    assert!(
        last_non_eos_pcm[FRAME_SAMPLES_PER_CHANNEL - 1].abs() < 1e-5,
        "the VAD hang-up tail should fade to zero"
    );
    assert!(vad_pipeline.take_packet().unwrap().is_none());

    // 2. PTT 松开（包含已采入缓冲的 1 帧和队列无剩余样本两种情况）。
    let mut ptt_pipeline = passthrough_voice_pipeline();
    ptt_pipeline.begin();
    ptt_pipeline.set_ptt_mode(true);
    ptt_pipeline.set_ptt_active(true);
    ptt_pipeline.push_capture(&loud_frame(1), OPUS_MONO);
    ptt_pipeline.push_capture(&loud_frame(1), OPUS_MONO);
    let first = ptt_pipeline
        .take_packet()
        .unwrap()
        .expect("PTT first packet");
    assert!(!first.data.is_empty());

    ptt_pipeline.set_ptt_active(false);
    let ptt_tail = ptt_pipeline
        .take_packet()
        .unwrap()
        .expect("PTT fade-out tail frame");
    assert!(!ptt_tail.data.is_empty());
    assert!(
        ptt_pipeline.last_encoded_pcm()[FRAME_SAMPLES_PER_CHANNEL - 1].abs() < 1e-5,
        "the PTT fade-out tail should decay to zero"
    );
    let ptt_eos = ptt_pipeline
        .take_packet()
        .unwrap()
        .expect("PTT EOS tail packet");
    assert!(ptt_eos.data.is_empty());
    assert!(ptt_pipeline.take_packet().unwrap().is_none());

    // 缓冲为空时松开 PTT 仍应补发淡出尾帧与 1 个 EOS 包。
    ptt_pipeline.set_ptt_active(true);
    ptt_pipeline.push_capture(&loud_frame(1), OPUS_MONO);
    assert!(ptt_pipeline.take_packet().unwrap().is_some());
    ptt_pipeline.set_ptt_active(false);
    let synth_tail = ptt_pipeline
        .take_packet()
        .unwrap()
        .expect("synthesized fade-out tail frame");
    assert!(!synth_tail.data.is_empty());
    assert!(ptt_pipeline.last_encoded_pcm()[FRAME_SAMPLES_PER_CHANNEL - 1].abs() < 1e-5);
    let synth_eos = ptt_pipeline
        .take_packet()
        .unwrap()
        .expect("EOS packet after synthesis");
    assert!(synth_eos.data.is_empty());
    assert!(ptt_pipeline.take_packet().unwrap().is_none());

    // 3. 静音或聋听打断通话：立即丢弃待编码的 PCM 与预录缓冲，只输出单个 0 字节 EOS 包。
    for use_deafen in [false, true] {
        let mut mute_pipeline = passthrough_voice_pipeline();
        mute_pipeline.begin();
        mute_pipeline.push_capture(&loud_frame(1), OPUS_MONO);
        assert!(mute_pipeline.take_packet().unwrap().is_some());
        mute_pipeline.push_capture(&loud_frame(1), OPUS_MONO);
        if use_deafen {
            mute_pipeline.set_deafened(true);
        } else {
            mute_pipeline.set_muted(true);
        }
        let mute_eos = mute_pipeline
            .take_packet()
            .unwrap()
            .expect("muted input should emit only an EOS packet");
        assert!(mute_eos.data.is_empty());
        assert!(mute_pipeline.take_packet().unwrap().is_none());
    }
}

#[test]
fn ptt_release_encodes_all_buffered_frames_and_partial_tail_before_eos() {
    let mut pipeline = passthrough_voice_pipeline();
    pipeline.begin();
    pipeline.set_ptt_mode(true);
    pipeline.set_ptt_active(true);

    // 推入 3 个完整帧 + 半帧残留（480 样本），只先取出第 1 帧，保留 2.5 帧在缓冲中。
    let mut partial = loud_frame(1);
    partial.truncate(FRAME_SAMPLES_PER_CHANNEL / 2);
    for _ in 0..3 {
        pipeline.push_capture(&loud_frame(1), OPUS_MONO);
    }
    pipeline.push_capture(&partial, OPUS_MONO);
    assert!(pipeline.take_packet().unwrap().is_some());

    pipeline.set_ptt_active(false);
    let mut emitted = Vec::new();
    while let Some(pkt) = pipeline.take_packet().unwrap() {
        emitted.push(pkt);
    }
    // 剩余 2 个完整帧 + 1 个部分尾帧 + 1 个 EOS。
    assert_eq!(emitted.len(), 4);
    assert!(emitted[..3].iter().all(|p| !p.data.is_empty()));
    assert!(emitted[3].data.is_empty());
}

#[test]
fn vad_reconfigure_drains_buffered_speech_without_replaying_after_eos() {
    let mut pipeline = passthrough_voice_pipeline();
    pipeline.set_noise_suppression(false);
    pipeline.begin();
    pipeline.set_vad_config(0.015, 2);

    for _ in 0..3 {
        pipeline.push_capture(&loud_frame(1), OPUS_MONO);
    }
    assert!(pipeline.take_packet().unwrap().is_some());
    pipeline.set_vad_config(0.02, 2);

    let mut packets = Vec::new();
    while let Some(pkt) = pipeline.take_packet().unwrap() {
        packets.push(pkt);
    }
    assert_eq!(packets.len(), 3);
    assert!(!packets[0].data.is_empty());
    assert!(!packets[1].data.is_empty());
    assert!(packets[2].data.is_empty());
    assert!(pipeline.take_packet().unwrap().is_none());
}

#[test]
fn end_and_codec_switch_emit_faded_tail_before_eos() {
    let mut end_pipeline = passthrough_voice_pipeline();
    end_pipeline.begin();
    end_pipeline.set_ptt_mode(true);
    end_pipeline.set_ptt_active(true);
    end_pipeline.push_capture(&loud_frame(1), OPUS_MONO);
    assert!(end_pipeline.take_packet().unwrap().is_some());
    end_pipeline.push_capture(&loud_frame(1), OPUS_MONO);
    end_pipeline.end();
    let end_tail = end_pipeline
        .take_packet()
        .unwrap()
        .expect("stopping capture should first emit a fade-out tail frame");
    assert!(!end_tail.data.is_empty());
    assert!(end_pipeline.last_encoded_pcm()[FRAME_SAMPLES_PER_CHANNEL - 1].abs() < 1e-5);
    let end_eos = end_pipeline
        .take_packet()
        .unwrap()
        .expect("stopping capture should emit EOS");
    assert!(end_eos.data.is_empty());

    let mut codec_pipeline = passthrough_voice_pipeline();
    codec_pipeline.begin();
    codec_pipeline.set_ptt_mode(true);
    codec_pipeline.set_ptt_active(true);
    codec_pipeline.push_capture(&loud_frame(1), OPUS_MONO);
    assert!(codec_pipeline.take_packet().unwrap().is_some());
    codec_pipeline.push_capture(&loud_frame(1), OPUS_MONO);
    codec_pipeline.set_codec(MUSIC_CODEC).unwrap();
    let old_tail = codec_pipeline
        .take_packet()
        .unwrap()
        .expect("switching codecs should first emit a fade-out tail in the old codec");
    assert_eq!(old_tail.codec, VOICE_CODEC);
    assert!(!old_tail.data.is_empty());
    let old_eos = codec_pipeline
        .take_packet()
        .unwrap()
        .expect("switching codecs should emit EOS in the old codec");
    assert_eq!(old_eos.codec, VOICE_CODEC);
    assert!(old_eos.data.is_empty());
}

#[test]
fn tail_encode_error_is_surfaced_before_eos() {
    let (encoder, encoder_state) = TestEncoder::new(VOICE_CODEC);
    let mut pipeline = CapturePipeline::with_encoder(Box::new(encoder)).unwrap();
    pipeline.set_noise_suppression(false);
    pipeline.begin();
    pipeline.set_ptt_mode(true);
    pipeline.set_ptt_active(true);
    pipeline.push_capture(&loud_frame(1), OPUS_MONO);
    assert!(pipeline.take_packet().unwrap().is_some());

    pipeline.push_capture(&loud_frame(1), OPUS_MONO);
    encoder_state.lock().unwrap().fail_next = true;
    pipeline.set_ptt_active(false);

    assert!(pipeline.take_packet().is_err());
    let eos = pipeline
        .take_packet()
        .unwrap()
        .expect("an error should still emit EOS so the peer does not trigger PLC");
    assert!(eos.data.is_empty());
    assert!(pipeline.take_packet().unwrap().is_none());
}

#[test]
fn short_pause_keeps_opus_encoder_and_long_silence_resets() {
    let mut pipeline = passthrough_voice_pipeline();
    pipeline.set_noise_suppression(false);
    pipeline.begin();
    pipeline.set_vad_config(0.015, 1);
    let quiet = vec![0.0; FRAME_SAMPLES_PER_CHANNEL];

    pipeline.push_capture(&loud_frame(1), OPUS_MONO);
    assert!(pipeline.take_packet().unwrap().is_some());
    assert_eq!(pipeline.encoder_reset_count(), 0);

    // 短停顿 20 帧（400ms < 2s）：走完 hangover 与 EOS 后继续发言，不重建编码器。
    for _ in 0..20 {
        pipeline.push_capture(&quiet, OPUS_MONO);
        while pipeline.take_packet().unwrap().is_some() {}
    }
    pipeline.push_capture(&loud_frame(1), OPUS_MONO);
    while pipeline.take_packet().unwrap().is_some() {}
    assert_eq!(pipeline.encoder_reset_count(), 0);

    // 长静默 105 帧（2.1s > 2s）：再次发言时重置编码器。
    for _ in 0..105 {
        pipeline.push_capture(&quiet, OPUS_MONO);
        while pipeline.take_packet().unwrap().is_some() {}
    }
    pipeline.push_capture(&loud_frame(1), OPUS_MONO);
    assert!(pipeline.take_packet().unwrap().is_some());
    assert_eq!(pipeline.encoder_reset_count(), 1);
}

#[test]
fn vad_preroll_prepends_up_to_two_frames_with_fade_in() {
    let mut pipeline = passthrough_voice_pipeline();
    pipeline.set_noise_suppression(false);
    pipeline.begin();
    pipeline.set_vad_config(0.05, 2);

    // 连续推入 3 帧低能量（< 0.05）起音缓冲：只保留最近 2 帧（40 ms）作为 pre-roll。
    for amp in [0.015_f32, 0.025, 0.035] {
        let soft_onset = speech_wave(1, amp);
        pipeline.push_capture(&soft_onset, OPUS_MONO);
        assert!(pipeline.take_packet().unwrap().is_none());
    }

    // 第 4 帧触发 VAD：一次产出 2 帧 pre-roll + 触发帧共 3 包，仅首包前 2.5ms 线性淡入。
    pipeline.push_capture(&loud_frame(1), OPUS_MONO);
    let preroll_first = pipeline
        .take_packet()
        .unwrap()
        .expect("should emit oldest kept pre-roll first");
    assert!(!preroll_first.data.is_empty());
    let first_pcm = pipeline.last_encoded_pcm().to_vec();
    assert_eq!(first_pcm[0], 0.0);
    assert!(
        first_pcm[FADE_IN_FRAMES_PER_CHANNEL..]
            .iter()
            .any(|s| s.abs() > 1e-4),
        "the trailing pre-roll should keep valid audio"
    );
    assert!(
        first_pcm[1..FADE_IN_FRAMES_PER_CHANNEL]
            .iter()
            .map(|s| s.abs())
            .sum::<f32>()
            < first_pcm[FADE_IN_FRAMES_PER_CHANNEL..FADE_IN_FRAMES_PER_CHANNEL * 2]
                .iter()
                .map(|s| s.abs())
                .sum::<f32>(),
        "the first 2.5 ms should be inside the fade-in envelope"
    );

    assert!(pipeline.has_ready_frame());
    let preroll_second = pipeline
        .take_packet()
        .unwrap()
        .expect("should emit second pre-roll frame");
    assert!(!preroll_second.data.is_empty());
    let second_pcm = pipeline.last_encoded_pcm().to_vec();
    assert!(
        second_pcm[..FADE_IN_FRAMES_PER_CHANNEL]
            .iter()
            .any(|s| s.abs() > 0.01),
        "second pre-roll frame must not receive a redundant fade-in"
    );

    assert!(pipeline.has_ready_frame());
    let trigger_pkt = pipeline
        .take_packet()
        .unwrap()
        .expect("should emit the trigger frame third");
    assert!(!trigger_pkt.data.is_empty());
    assert!(pipeline.take_packet().unwrap().is_none());
}

#[test]
fn df3_six_slot_pipeline_suppresses_noise_preserves_speech_and_bypasses_music_codec() {
    fn rms_of(pcm: &[f32]) -> f32 {
        (pcm.iter().map(|s| s * s).sum::<f32>() / pcm.len() as f32).sqrt()
    }

    fn broadband_noise(seed: &mut u32, amplitude: f32) -> Vec<f32> {
        (0..FRAME_SAMPLES_PER_CHANNEL)
            .map(|_| {
                *seed ^= *seed << 13;
                *seed ^= *seed >> 17;
                *seed ^= *seed << 5;
                ((*seed as i16) as f32 / 32768.0) * amplitude
            })
            .collect()
    }

    // VOICE_CODEC：启用 DF3 与停顿软噪声门时应大幅压制底噪，同时保留带噪拟真音节人声能量。
    let mut voice = CapturePipeline::new(VOICE_CODEC).unwrap();
    voice.set_noise_suppression(true);
    assert!(voice.noise_suppression());
    voice.begin();
    assert!(voice.wait_for_denoiser_ready(Duration::from_secs(5)));
    assert_eq!(voice.denoiser_runtime_mode(), DenoiserRuntimeMode::Full);
    voice.set_ptt_mode(true);
    voice.set_ptt_active(true);

    let mut bypassed = CapturePipeline::new(VOICE_CODEC).unwrap();
    bypassed.set_noise_suppression(false);
    bypassed.begin();
    assert_eq!(
        bypassed.denoiser_runtime_mode(),
        DenoiserRuntimeMode::Disabled
    );
    bypassed.set_ptt_mode(true);
    bypassed.set_ptt_active(true);

    let mut seed_a = 0x1357_2468u32;
    let mut seed_b = 0x1357_2468u32;
    let speech_stream = crate::denoise::synthetic_speech_stream(120, 0.9);

    // 1. 含噪人声段：DF3 保留清晰语音能量。
    let mut voice_rms_sum = 0.0_f32;
    for (idx, chunk) in speech_stream
        .as_chunks::<FRAME_SAMPLES_PER_CHANNEL>()
        .0
        .iter()
        .enumerate()
    {
        let n_a = broadband_noise(&mut seed_a, 0.05);
        let n_b = broadband_noise(&mut seed_b, 0.05);
        let noisy_a: Vec<f32> = chunk.iter().zip(&n_a).map(|(v, n)| v + n).collect();
        let noisy_b: Vec<f32> = chunk.iter().zip(&n_b).map(|(v, n)| v + n).collect();
        voice.push_capture(&noisy_a, OPUS_MONO);
        bypassed.push_capture(&noisy_b, OPUS_MONO);
        assert!(voice.take_packet().unwrap().is_some());
        assert!(bypassed.take_packet().unwrap().is_some());
        if idx >= 10 {
            voice_rms_sum += rms_of(voice.last_encoded_pcm());
        }
    }
    let avg_voice_rms = voice_rms_sum / 50.0;
    assert!(
        avg_voice_rms > 0.04,
        "DF3 should keep noisy speech clearly audible, avg_rms={avg_voice_rms}"
    );

    // 2. 纯背景噪声段（含软噪声门 200 ms hold + 平滑释放）：即使后置 +20 dB 增益，
    //    停顿残余底噪也必须远低于未降噪基线。
    voice.set_mic_gain_db(20);
    for _ in 0..40 {
        let n_a = broadband_noise(&mut seed_a, 0.06);
        let n_b = broadband_noise(&mut seed_b, 0.06);
        voice.push_capture(&n_a, OPUS_MONO);
        bypassed.push_capture(&n_b, OPUS_MONO);
        assert!(voice.take_packet().unwrap().is_some());
        assert!(bypassed.take_packet().unwrap().is_some());
    }
    let denoised_boosted_noise_rms = rms_of(voice.last_encoded_pcm());
    let bypassed_noise_rms = rms_of(bypassed.last_encoded_pcm());
    assert!(
        denoised_boosted_noise_rms < bypassed_noise_rms * 0.25,
        "DF3 + soft gate before +20 dB gain should keep pause noise tiny: denoised_boosted={denoised_boosted_noise_rms}, bypassed={bypassed_noise_rms}"
    );

    // 3. 自由发言模式：后置 +20 dB 增益下的稳态宽带底噪不得误触发联合 VAD。
    let mut free_talk = CapturePipeline::new(VOICE_CODEC).unwrap();
    free_talk.set_noise_suppression(true);
    free_talk.set_mic_gain_db(20);
    free_talk.begin();
    assert!(free_talk.wait_for_denoiser_ready(Duration::from_secs(5)));
    let mut free_seed = 0x2468_ACEDu32;
    let mut false_opens = 0usize;
    for idx in 0..45 {
        let noise = broadband_noise(&mut free_seed, 0.05);
        free_talk.push_capture(&noise, OPUS_MONO);
        if idx >= 15
            && let Some(pkt) = free_talk.take_packet().unwrap()
            && !pkt.data.is_empty()
        {
            false_opens += 1;
        } else {
            let _ = free_talk.take_packet().unwrap();
        }
    }
    assert_eq!(
        false_opens, 0,
        "steady broadband noise with +20 dB post-gain must not falsely open hybrid VAD"
    );

    // 4. MUSIC_CODEC：即使 noise_suppression=true 也必须自动旁路高通、DF3 与软门，0 dB 逐位保真。
    let mut music = CapturePipeline::new(MUSIC_CODEC).unwrap();
    music.begin();
    assert_eq!(music.denoiser_runtime_mode(), DenoiserRuntimeMode::Disabled);
    music.set_ptt_mode(true);
    music.set_ptt_active(true);
    let stereo = loud_frame(2);
    music.push_capture(&stereo, OPUS_STEREO);
    assert!(music.take_packet().unwrap().is_some());
    music.push_capture(&stereo, OPUS_STEREO);
    assert!(music.take_packet().unwrap().is_some());
    assert_eq!(music.last_encoded_pcm(), stereo.as_slice());
}

#[test]
fn muted_and_deafened_skip_push_capture_without_accumulating_stale_pcm() {
    let mut pipeline = passthrough_voice_pipeline();
    pipeline.begin();

    pipeline.set_muted(true);
    for _ in 0..10 {
        pipeline.push_capture(&loud_frame(1), OPUS_MONO);
    }
    pipeline.set_muted(false);
    assert!(pipeline.take_packet().unwrap().is_none());

    pipeline.set_deafened(true);
    for _ in 0..10 {
        pipeline.push_capture(&loud_frame(1), OPUS_MONO);
    }
    pipeline.set_deafened(false);
    assert!(pipeline.take_packet().unwrap().is_none());
}

#[test]
fn post_df3_mic_gain_unlocks_vad_for_quiet_speech_and_blocks_boosted_dc_bias() {
    let base = crate::denoise::synthetic_speech_stream(120, 1.0);
    let base_rms = (base.iter().map(|s| s * s).sum::<f32>() / base.len() as f32).sqrt();
    // 缩放到约 -45 dBFS（RMS ≈ 0.0056），低于默认 VAD 门限 0.012。
    let quiet_stream: Vec<f32> = base.iter().map(|&s| s * (0.0056 / base_rms)).collect();

    // 0 dB 下微弱人声幅值低于默认 VAD 门限，自由发言无法触发发包。
    let mut unboosted = CapturePipeline::new(VOICE_CODEC).unwrap();
    unboosted.set_noise_suppression(true);
    unboosted.begin();
    assert!(unboosted.wait_for_denoiser_ready(Duration::from_secs(5)));
    for chunk in quiet_stream.as_chunks::<FRAME_SAMPLES_PER_CHANNEL>().0 {
        unboosted.push_capture(chunk, OPUS_MONO);
        assert!(unboosted.take_packet().unwrap().is_none());
    }

    // +18 dB 后置增益将经 DF3 净化后的微弱人声抬升越过联合 VAD 门限。
    let mut boosted = CapturePipeline::new(VOICE_CODEC).unwrap();
    boosted.set_noise_suppression(true);
    boosted.set_mic_gain_db(18);
    assert_eq!(boosted.mic_gain_db(), 18);
    boosted.begin();
    assert!(boosted.wait_for_denoiser_ready(Duration::from_secs(5)));
    let mut emitted = false;
    for chunk in quiet_stream.as_chunks::<FRAME_SAMPLES_PER_CHANNEL>().0 {
        boosted.push_capture(chunk, OPUS_MONO);
        while let Some(pkt) = boosted.take_packet().unwrap() {
            if !pkt.data.is_empty() {
                emitted = true;
            }
        }
    }
    assert!(
        emitted,
        "+18 dB post-DF3 gain should lift quiet speech across hybrid VAD"
    );

    // 关闭降噪时，+20 dB 增益不得把声卡稳态直流偏置放大越过 VAD 门限。
    let mut dc_pipeline = CapturePipeline::new(VOICE_CODEC).unwrap();
    dc_pipeline.set_noise_suppression(true);
    dc_pipeline.set_noise_suppression(false);
    dc_pipeline.set_mic_gain_db(20);
    dc_pipeline.begin();
    let dc_bias = vec![0.01_f32; FRAME_SAMPLES_PER_CHANNEL];
    for _ in 0..4 {
        dc_pipeline.push_capture(&dc_bias, OPUS_MONO);
        assert!(
            dc_pipeline.take_packet().unwrap().is_none(),
            "boosted DC offset must not falsely trigger VAD"
        );
    }

    // MUSIC_CODEC 立体声在 +20 dB 过载下同样生效且保持左右 2:1 声像比与 [-1, 1] 边界。
    let mut music = CapturePipeline::new(MUSIC_CODEC).unwrap();
    music.set_mic_gain_db(20);
    music.begin();
    music.set_ptt_mode(true);
    music.set_ptt_active(true);
    let mut stereo = Vec::with_capacity(FRAME_SAMPLES_PER_CHANNEL * 2);
    for i in 0..FRAME_SAMPLES_PER_CHANNEL {
        let wave = (std::f32::consts::TAU * 300.0 * i as f32 / 48_000.0).sin();
        stereo.push(wave * 0.36);
        stereo.push(wave * 0.18);
    }
    // 首帧含 2.5ms 线性淡入，推第二帧验证稳态双声道联动限幅。
    music.push_capture(&stereo, OPUS_STEREO);
    assert!(music.take_packet().unwrap().is_some());
    music.push_capture(&stereo, OPUS_STEREO);
    assert!(music.take_packet().unwrap().is_some());
    for &[l, r] in music.last_encoded_pcm().as_chunks::<2>().0 {
        assert!(l.abs() <= 1.0 && r.abs() <= 1.0);
        if r.abs() > 1e-4 {
            assert!(((l / r) - 2.0).abs() < 1e-3);
        }
    }
}

#[test]
fn disabling_noise_suppression_crossfades_and_unloads_without_blocking() {
    let mut pipeline = CapturePipeline::new(VOICE_CODEC).unwrap();
    pipeline.set_noise_suppression(true);
    pipeline.begin();
    assert!(pipeline.wait_for_denoiser_ready(Duration::from_secs(5)));
    assert_eq!(pipeline.denoiser_runtime_mode(), DenoiserRuntimeMode::Full);
    pipeline.set_ptt_mode(true);
    pipeline.set_ptt_active(true);

    // 预热几帧稳态语音，再运行中关闭降噪：立即切回 Disabled 状态并经过 10 ms 过渡帧平滑切回透传。
    let speech = crate::denoise::synthetic_speech_stream(16, 0.7);
    for chunk in speech
        .as_chunks::<FRAME_SAMPLES_PER_CHANNEL>()
        .0
        .iter()
        .take(4)
    {
        pipeline.push_capture(chunk, OPUS_MONO);
        assert!(pipeline.take_packet().unwrap().is_some());
    }
    pipeline.set_noise_suppression(false);
    assert_eq!(
        pipeline.denoiser_runtime_mode(),
        DenoiserRuntimeMode::Disabled
    );
    for chunk in speech
        .as_chunks::<FRAME_SAMPLES_PER_CHANNEL>()
        .0
        .iter()
        .skip(4)
        .take(4)
    {
        pipeline.push_capture(chunk, OPUS_MONO);
        let pkt = pipeline
            .take_packet()
            .unwrap()
            .expect("should keep emitting frames smoothly while unloading DF3");
        assert!(!pkt.data.is_empty());
        assert!(
            pipeline.last_encoded_pcm().iter().all(|s| s.is_finite()),
            "crossfaded samples must stay finite"
        );
    }
}

#[test]
fn post_pause_soft_onset_preserved_and_keyboard_mashing_blocked_in_free_talk() {
    fn rms_of(pcm: &[f32]) -> f32 {
        (pcm.iter().map(|s| s * s).sum::<f32>() / pcm.len().max(1) as f32).sqrt()
    }

    fn broadband_noise(seed: &mut u32, amp: f32, len: usize) -> Vec<f32> {
        (0..len)
            .map(|_| {
                *seed ^= *seed << 13;
                *seed ^= *seed >> 17;
                *seed ^= *seed << 5;
                ((*seed as i16) as f32 / 32768.0) * amp
            })
            .collect()
    }

    // 1. 强机械键盘敲击（每 100 ms 一次 3 ms 宽带开关咔嗒 + 塑料键帽高频短促冲击）在自由发言默认 0.015 门限下不得误开麦。
    let mut kb_pipe = CapturePipeline::new(VOICE_CODEC).unwrap();
    kb_pipe.set_noise_suppression(true);
    kb_pipe.set_vad_config(0.015, 13);
    kb_pipe.begin();
    assert!(kb_pipe.wait_for_denoiser_ready(Duration::from_secs(5)));

    let mut seed = 0x1122_3344u32;
    // 先输入 1.0 秒室内底噪让 DF3 与软门收敛至停顿底噪态。
    for _ in 0..50 {
        let n = broadband_noise(&mut seed, 0.012, FRAME_SAMPLES_PER_CHANNEL);
        kb_pipe.push_capture(&n, OPUS_MONO);
        while kb_pipe.take_packet().unwrap().is_some() {}
    }
    let mut kb_emitted = 0usize;
    for f_idx in 0..50 {
        let mut frame = broadband_noise(&mut seed, 0.012, FRAME_SAMPLES_PER_CHANNEL);
        if f_idx % 5 == 0 {
            for (i, sample) in frame[..360].iter_mut().enumerate() {
                let t = i as f32 / 48_000.0;
                let click_env = (-t / 0.0018).exp();
                let cap_env = (-t / 0.0035).exp();
                seed ^= seed << 13;
                seed ^= seed >> 17;
                seed ^= seed << 5;
                let n = ((seed as i16) as f32) / 32768.0;
                let click = n * 0.75 * click_env;
                let cap = ((std::f32::consts::TAU * 2600.0 * t).sin() * 0.25
                    + (std::f32::consts::TAU * 4300.0 * t).sin() * 0.20)
                    * cap_env;
                *sample = (*sample + click + cap).clamp(-1.0, 1.0);
            }
        }
        kb_pipe.push_capture(&frame, OPUS_MONO);
        while let Some(pkt) = kb_pipe.take_packet().unwrap() {
            if !pkt.data.is_empty() {
                kb_emitted += 1;
            }
        }
    }
    assert_eq!(
        kb_emitted, 0,
        "mechanical keyboard mashing should not falsely trigger free-talk hybrid VAD"
    );

    // 2. 1 秒底噪停顿后突然起音：含轻辅音起音的首 200 ms 音节必须迅速触发并保留清晰能量。
    let speech = crate::denoise::synthetic_speech_stream(60, 0.55); // 600 ms
    let mut onset_pipe = CapturePipeline::new(VOICE_CODEC).unwrap();
    onset_pipe.set_noise_suppression(true);
    onset_pipe.set_vad_config(0.015, 13);
    onset_pipe.begin();
    assert!(onset_pipe.wait_for_denoiser_ready(Duration::from_secs(5)));

    let mut onset_seed = 0x55AA_1234u32;
    for _ in 0..50 {
        let n = broadband_noise(&mut onset_seed, 0.012, FRAME_SAMPLES_PER_CHANNEL);
        onset_pipe.push_capture(&n, OPUS_MONO);
        while onset_pipe.take_packet().unwrap().is_some() {}
    }

    let mut first_emit_frame = None;
    let mut emitted_pcm = Vec::new();
    for (f_idx, clean_chunk) in speech
        .as_chunks::<FRAME_SAMPLES_PER_CHANNEL>()
        .0
        .iter()
        .enumerate()
    {
        let n = broadband_noise(&mut onset_seed, 0.012, FRAME_SAMPLES_PER_CHANNEL);
        let mix: Vec<f32> = clean_chunk.iter().zip(&n).map(|(v, x)| v + x).collect();
        onset_pipe.push_capture(&mix, OPUS_MONO);
        while let Some(pkt) = onset_pipe.take_packet().unwrap() {
            if !pkt.data.is_empty() {
                if first_emit_frame.is_none() {
                    first_emit_frame = Some(f_idx);
                }
                emitted_pcm.extend_from_slice(onset_pipe.last_encoded_pcm());
            }
        }
    }
    let first_frame = first_emit_frame.expect("post-pause speech must trigger VAD");
    assert!(
        first_frame <= 3,
        "speech onset should trigger within 60 ms (3 frames), triggered at frame {first_frame}"
    );
    let first_200ms_clean = rms_of(&speech[..9_600]);
    let first_200ms_out = rms_of(&emitted_pcm[..emitted_pcm.len().min(9_600)]);
    assert!(
        first_200ms_out > first_200ms_clean * 0.55,
        "first 200 ms syllable must not be swallowed: clean={first_200ms_clean}, out={first_200ms_out}"
    );
}

#[test]
fn opus_buffer_too_small_degrades_gracefully_before_escalating() {
    let (encoder, encoder_state) = TestEncoder::new(VOICE_CODEC);
    let mut pipeline = CapturePipeline::with_encoder(Box::new(encoder)).unwrap();
    pipeline.set_noise_suppression(false);
    pipeline.set_ptt_mode(true);
    pipeline.set_ptt_active(true);
    pipeline.begin();

    let speech = crate::denoise::synthetic_speech_stream(4, 0.5);
    let speech_frame = &speech[..FRAME_SAMPLES_PER_CHANNEL];

    // Non-zero undersized budget must reach the graceful degradation branch (49 frames -> Ok(None)).
    encoder_state.lock().unwrap().budget = Some(1);
    for idx in 0..49 {
        pipeline.push_capture(speech_frame, OPUS_MONO);
        let res = pipeline
            .take_packet()
            .unwrap_or_else(|err| panic!("frame {idx} should degrade instead of error: {err}"));
        assert!(res.is_none(), "frame {idx} should drop packet gracefully");
    }
    // 50th consecutive budget overflow escalates to CodecError::BufferTooSmall with real capacity.
    pipeline.push_capture(speech_frame, OPUS_MONO);
    let escalated = pipeline.take_packet().unwrap_err();
    assert!(matches!(
        escalated,
        AudioError::Codec(CodecError::BufferTooSmall { capacity: 1, .. })
    ));

    // Restoring normal budget encodes cleanly and resets the degradation streak.
    encoder_state.lock().unwrap().budget = None;
    pipeline.push_capture(speech_frame, OPUS_MONO);
    assert!(pipeline.take_packet().unwrap().is_some());
    encoder_state.lock().unwrap().budget = Some(1);
    pipeline.push_capture(speech_frame, OPUS_MONO);
    assert!(pipeline.take_packet().unwrap().is_none());
    encoder_state.lock().unwrap().budget = None;
    pipeline.push_capture(speech_frame, OPUS_MONO);
    assert!(pipeline.take_packet().unwrap().is_some());

    // Zero capacity remains an immediate fatal error without degrading.
    encoder_state.lock().unwrap().budget = Some(0);
    pipeline.push_capture(speech_frame, OPUS_MONO);
    let zero_err = pipeline.take_packet().unwrap_err();
    assert!(matches!(
        zero_err,
        AudioError::Codec(CodecError::BufferTooSmall { capacity: 0, .. })
    ));
}

#[test]
fn begin_reenters_denoiser_warmup_and_noise_suppression_toggle_keeps_output_flowing() {
    fn drain_tail_frames(pipeline: &mut CapturePipeline) -> usize {
        let mut tails = 0;
        while let Some(pkt) = pipeline.take_packet().unwrap() {
            if pkt.data.is_empty() {
                break;
            }
            tails += 1;
        }
        tails
    }

    let mut pipeline = CapturePipeline::new(VOICE_CODEC).unwrap();
    pipeline.set_noise_suppression(true);
    pipeline.set_ptt_mode(true);
    pipeline.set_ptt_active(true);
    pipeline.begin();
    assert!(pipeline.wait_for_denoiser_ready(Duration::from_secs(5)));

    // Warm up past the 30 ms DF3 lookahead so PTT release flushes 20 ms + 10 ms tails.
    for _ in 0..4 {
        pipeline.push_capture(&loud_frame(1), OPUS_MONO);
        let pkt = pipeline.take_packet().unwrap().expect("active PTT frame");
        assert!(!pkt.data.is_empty());
    }
    pipeline.set_ptt_active(false);
    assert_eq!(
        drain_tail_frames(&mut pipeline),
        2,
        "active DF3 lookahead must flush a 20 ms + 10 ms tail before EOS"
    );

    // Re-starting capture re-enters 30 ms warmup passthrough; releasing after a single
    // frame must only synthesize one fade-out tail instead of flushing lookahead.
    pipeline.begin();
    pipeline.set_ptt_active(true);
    pipeline.push_capture(&loud_frame(1), OPUS_MONO);
    let warmup_pkt = pipeline.take_packet().unwrap().expect("warmup PTT frame");
    assert!(!warmup_pkt.data.is_empty());
    pipeline.set_ptt_active(false);
    assert_eq!(
        drain_tail_frames(&mut pipeline),
        1,
        "warmup passthrough must not flush a lookahead tail"
    );

    // Completing warmup restores the two-frame lookahead flush.
    pipeline.set_ptt_active(true);
    for _ in 0..2 {
        pipeline.push_capture(&loud_frame(1), OPUS_MONO);
        let pkt = pipeline.take_packet().unwrap().expect("warmed PTT frame");
        assert!(!pkt.data.is_empty());
    }
    pipeline.set_ptt_active(false);
    assert_eq!(drain_tail_frames(&mut pipeline), 2);

    // Disabling noise suppression switches to passthrough while still emitting finite audio.
    pipeline.set_ptt_active(true);
    pipeline.set_noise_suppression(false);
    assert_eq!(
        pipeline.denoiser_runtime_mode(),
        DenoiserRuntimeMode::Disabled
    );
    pipeline.push_capture(&loud_frame(1), OPUS_MONO);
    let passthrough = pipeline
        .take_packet()
        .unwrap()
        .expect("passthrough frame after disabling noise suppression");
    assert!(!passthrough.data.is_empty());
    assert!(pipeline.last_encoded_pcm().iter().all(|s| s.is_finite()));
    assert!(pipeline.take_packet().unwrap().is_none());

    // Re-enabling while unmuted, muting, and toggling again keeps capture output flowing.
    pipeline.set_noise_suppression(true);
    assert!(pipeline.wait_for_denoiser_ready(Duration::from_secs(5)));
    pipeline.set_muted(true);
    pipeline.set_noise_suppression(false);
    assert_eq!(
        pipeline.denoiser_runtime_mode(),
        DenoiserRuntimeMode::Disabled
    );
    pipeline.set_muted(false);
    pipeline.set_noise_suppression(true);
    assert!(pipeline.wait_for_denoiser_ready(Duration::from_secs(5)));
    while pipeline.take_packet().unwrap().is_some() {}
    pipeline.set_ptt_active(true);
    pipeline.push_capture(&loud_frame(1), OPUS_MONO);
    let reenabled = pipeline
        .take_packet()
        .unwrap()
        .expect("PTT frame after re-enabling noise suppression");
    assert!(!reenabled.data.is_empty());
    pipeline.set_noise_suppression(false);
    assert_eq!(
        pipeline.denoiser_runtime_mode(),
        DenoiserRuntimeMode::Disabled
    );
    pipeline.push_capture(&loud_frame(1), OPUS_MONO);
    let crossfaded = pipeline
        .take_packet()
        .unwrap()
        .expect("crossfade passthrough frame");
    assert!(!crossfaded.data.is_empty());
    assert!(pipeline.last_encoded_pcm().iter().all(|s| s.is_finite()));
}

#[test]
fn ptt_release_flushes_df3_30ms_lookahead_tail_with_fadeout_before_eos() {
    fn rms_of(pcm: &[f32]) -> f32 {
        (pcm.iter().map(|s| s * s).sum::<f32>() / pcm.len().max(1) as f32).sqrt()
    }

    let mut pipeline = CapturePipeline::new(VOICE_CODEC).unwrap();
    pipeline.set_noise_suppression(true);
    pipeline.set_ptt_mode(true);
    pipeline.set_mic_gain_db(6);
    pipeline.begin();
    assert!(pipeline.wait_for_denoiser_ready(Duration::from_secs(5)));

    // Warm up DF3 past 30 ms warmup + 10 ms crossfade before PTT press.
    let silence = vec![0.0_f32; FRAME_SAMPLES_PER_CHANNEL];
    for _ in 0..4 {
        pipeline.push_capture(&silence, OPUS_MONO);
        assert!(pipeline.take_packet().unwrap().is_none());
    }
    // Press PTT and speak 120 ms (6 frames) of speech; align on frame boundary so the input
    // and the final 30 ms syllable sits exclusively inside DF3's 30 ms lookahead buffer.
    pipeline.set_ptt_active(true);
    let speech = crate::denoise::synthetic_speech_stream(12, 0.35); // 120 ms = 6 frames
    for chunk in speech.as_chunks::<FRAME_SAMPLES_PER_CHANNEL>().0 {
        pipeline.push_capture(chunk, OPUS_MONO);
        let pkt = pipeline.take_packet().unwrap().expect("active PTT frame");
        assert!(!pkt.data.is_empty());
    }
    // Release PTT and drain every pending packet until EOS.
    pipeline.set_ptt_active(false);
    let mut tail_pcms = Vec::new();
    let mut saw_eos = false;
    while let Some(pkt) = pipeline.take_packet().unwrap() {
        if pkt.data.is_empty() {
            saw_eos = true;
            break;
        }
        tail_pcms.push(pipeline.last_encoded_pcm().to_vec());
    }
    assert!(saw_eos, "PTT release must emit an EOS packet");
    assert_eq!(
        tail_pcms.len(),
        2,
        "30 ms DF3 lookahead must flush as 20 ms + 10 ms tail frames before EOS"
    );
    let flushed_rms = rms_of(&tail_pcms[0]);
    assert!(
        flushed_rms > 0.05,
        "flushed DF3 lookahead tail must preserve speech energy, got rms={flushed_rms}"
    );
    let final_frame = &tail_pcms[1];
    // Second frame has 480 active samples (10 ms) faded smoothly to zero, followed by 480 zero-pad samples.
    assert!(
        final_frame[479].abs() < 1e-3,
        "final active tail sample must fade smoothly to zero, got {}",
        final_frame[479]
    );
    assert!(final_frame[480..].iter().all(|&s| s == 0.0));
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum StubCall {
    Process,
    ResetAll,
}

struct RecordingDenoiserStub {
    warmup: usize,
    calls: Arc<Mutex<Vec<StubCall>>>,
    drop_tx: Option<crossbeam_channel::Sender<()>>,
}

impl Drop for RecordingDenoiserStub {
    fn drop(&mut self) {
        if let Some(tx) = self.drop_tx.take() {
            let _ = tx.send(());
        }
    }
}

impl crate::denoise::DenoiseBackend for RecordingDenoiserStub {
    fn warmup_subframes(&self) -> usize {
        self.warmup
    }

    fn process_subframe(
        &mut self,
        input: &[f32],
        output: &mut [f32],
        _stage: crate::denoise::DenoiseStage,
    ) -> Result<f32, crate::denoise::DenoiseError> {
        self.calls.lock().unwrap().push(StubCall::Process);
        output.copy_from_slice(input);
        Ok(12.0)
    }

    fn reset_df_decoder(&mut self) -> Result<(), crate::denoise::DenoiseError> {
        Ok(())
    }

    fn reset_all(&mut self) -> Result<(), crate::denoise::DenoiseError> {
        self.calls.lock().unwrap().push(StubCall::ResetAll);
        Ok(())
    }
}

struct StubPipelineHarness {
    pipeline: CapturePipeline,
    build_count: Arc<std::sync::atomic::AtomicUsize>,
    calls: Arc<Mutex<Vec<StubCall>>>,
    drop_rx: crossbeam_channel::Receiver<()>,
}

fn pipeline_with_stub_denoiser(warmup: usize) -> StubPipelineHarness {
    let build_count = Arc::new(std::sync::atomic::AtomicUsize::new(0));
    let calls = Arc::new(Mutex::new(Vec::new()));
    let (drop_tx, drop_rx) = crossbeam_channel::unbounded();
    let factory: Arc<crate::denoise::BackendFactory> = {
        let build_count = Arc::clone(&build_count);
        let calls = Arc::clone(&calls);
        Arc::new(Box::new(move || {
            build_count.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
            Ok(Box::new(RecordingDenoiserStub {
                warmup,
                calls: Arc::clone(&calls),
                drop_tx: Some(drop_tx.clone()),
            }) as Box<dyn crate::denoise::DenoiseBackend>)
        }))
    };
    let mut pipeline = CapturePipeline::new(VOICE_CODEC).unwrap();
    pipeline.denoiser = DenoiserSlot::with_factory(
        false,
        factory,
        crate::denoise::OVERLOAD_BUDGET,
        crate::denoise::OVERLOAD_STRIKE_LIMIT,
    );
    StubPipelineHarness {
        pipeline,
        build_count,
        calls,
        drop_rx,
    }
}

#[test]
fn muted_or_deafened_capture_lazy_loads_and_immediately_releases_denoiser() {
    use std::sync::atomic::Ordering;

    let StubPipelineHarness {
        mut pipeline,
        build_count,
        drop_rx,
        ..
    } = pipeline_with_stub_denoiser(3);

    // 闭麦状态下启动采集不得触发 DF3 加载。
    pipeline.set_muted(true);
    pipeline.begin();
    assert_eq!(
        pipeline.denoiser_runtime_mode(),
        DenoiserRuntimeMode::Disabled
    );
    assert_eq!(build_count.load(Ordering::SeqCst), 0);

    // 取消闭麦后正常异步加载进入 Full。
    pipeline.set_muted(false);
    assert_eq!(
        pipeline.denoiser_runtime_mode(),
        DenoiserRuntimeMode::Loading
    );
    assert!(pipeline.wait_for_denoiser_ready(Duration::from_secs(2)));
    assert_eq!(pipeline.denoiser_runtime_mode(), DenoiserRuntimeMode::Full);
    assert_eq!(build_count.load(Ordering::SeqCst), 1);

    // 再次闭麦应立即回到 Disabled 并释放后端，不等待音频帧触发交叉淡化。
    pipeline.set_muted(true);
    assert_eq!(
        pipeline.denoiser_runtime_mode(),
        DenoiserRuntimeMode::Disabled
    );
    assert!(
        drop_rx.recv_timeout(Duration::from_secs(2)).is_ok(),
        "muting must release the active denoiser immediately"
    );

    // 同时禁听时仅解除闭麦仍保持 Disabled。
    pipeline.set_deafened(true);
    pipeline.set_muted(false);
    assert_eq!(
        pipeline.denoiser_runtime_mode(),
        DenoiserRuntimeMode::Disabled
    );
    assert_eq!(build_count.load(Ordering::SeqCst), 1);

    // 解除禁听后恢复加载进入 Full；再次禁听立即释放。
    pipeline.set_deafened(false);
    assert!(pipeline.wait_for_denoiser_ready(Duration::from_secs(2)));
    assert_eq!(pipeline.denoiser_runtime_mode(), DenoiserRuntimeMode::Full);
    assert_eq!(build_count.load(Ordering::SeqCst), 2);
    pipeline.set_deafened(true);
    assert_eq!(
        pipeline.denoiser_runtime_mode(),
        DenoiserRuntimeMode::Disabled
    );
    assert!(
        drop_rx.recv_timeout(Duration::from_secs(2)).is_ok(),
        "deafening must release the active denoiser immediately"
    );

    // 闭麦与禁听状态下启动默认工厂采集同样保持 Disabled。
    let mut muted_default = CapturePipeline::new(VOICE_CODEC).unwrap();
    muted_default.set_muted(true);
    muted_default.begin();
    assert_eq!(
        muted_default.denoiser_runtime_mode(),
        DenoiserRuntimeMode::Disabled
    );
    let mut real_pipe = CapturePipeline::new(VOICE_CODEC).unwrap();
    real_pipe.set_deafened(true);
    real_pipe.begin();
    assert_eq!(
        real_pipe.denoiser_runtime_mode(),
        DenoiserRuntimeMode::Disabled
    );
}

#[test]
fn unmuting_warms_up_30ms_and_crossfades_10ms() {
    struct GainStub {
        warmup: usize,
        gain: f32,
    }

    impl crate::denoise::DenoiseBackend for GainStub {
        fn warmup_subframes(&self) -> usize {
            self.warmup
        }

        fn process_subframe(
            &mut self,
            input: &[f32],
            output: &mut [f32],
            _stage: crate::denoise::DenoiseStage,
        ) -> Result<f32, crate::denoise::DenoiseError> {
            for (dst, &src) in output.iter_mut().zip(input.iter()) {
                *dst = src * self.gain;
            }
            Ok(12.0)
        }

        fn reset_df_decoder(&mut self) -> Result<(), crate::denoise::DenoiseError> {
            Ok(())
        }

        fn reset_all(&mut self) -> Result<(), crate::denoise::DenoiseError> {
            Ok(())
        }
    }

    let factory: Arc<crate::denoise::BackendFactory> = Arc::new(Box::new(|| {
        Ok(Box::new(GainStub {
            warmup: 3,
            gain: 0.2,
        }) as Box<dyn crate::denoise::DenoiseBackend>)
    }));
    let mut pipeline = CapturePipeline::new(VOICE_CODEC).unwrap();
    pipeline.denoiser = DenoiserSlot::with_factory(
        false,
        factory,
        crate::denoise::OVERLOAD_BUDGET,
        crate::denoise::OVERLOAD_STRIKE_LIMIT,
    );
    pipeline.set_ptt_mode(true);
    pipeline.set_muted(true);
    pipeline.begin();
    assert_eq!(
        pipeline.denoiser_runtime_mode(),
        DenoiserRuntimeMode::Disabled
    );

    pipeline.set_muted(false);
    assert_eq!(
        pipeline.denoiser_runtime_mode(),
        DenoiserRuntimeMode::Loading
    );
    assert!(pipeline.wait_for_denoiser_ready(Duration::from_secs(2)));
    assert_eq!(pipeline.denoiser_runtime_mode(), DenoiserRuntimeMode::Full);
    assert_eq!(pipeline.denoiser.active_lookahead_samples(), 0);
    pipeline.set_ptt_active(true);

    let mut bypassed = passthrough_voice_pipeline();
    bypassed.set_ptt_mode(true);
    bypassed.begin();
    bypassed.set_ptt_active(true);

    let tone: Vec<f32> = (0..FRAME_SAMPLES_PER_CHANNEL)
        .map(|i| (std::f32::consts::TAU * 400.0 * i as f32 / 48_000.0).sin() * 0.5)
        .collect();

    // 第 1 帧（子帧 0、1）：完全处于 30 ms 预热透传期间。
    pipeline.push_capture(&tone, OPUS_MONO);
    bypassed.push_capture(&tone, OPUS_MONO);
    assert!(pipeline.take_packet().unwrap().is_some());
    assert!(bypassed.take_packet().unwrap().is_some());
    assert_eq!(pipeline.denoiser.active_lookahead_samples(), 0);
    for (&a, &b) in pipeline
        .last_encoded_pcm()
        .iter()
        .zip(bypassed.last_encoded_pcm().iter())
    {
        assert!((a - b).abs() < 1e-5, "warmup frame must pass through");
    }

    // 第 2 帧：前 10 ms（子帧 2）继续预热透传，后 10 ms（子帧 3）从透传 1.0 交叉淡化至 0.2。
    pipeline.push_capture(&tone, OPUS_MONO);
    bypassed.push_capture(&tone, OPUS_MONO);
    assert!(pipeline.take_packet().unwrap().is_some());
    assert!(bypassed.take_packet().unwrap().is_some());
    let denoised_pcm = pipeline.last_encoded_pcm();
    let ref_pcm = bypassed.last_encoded_pcm();
    for i in 0..DF3_HOP_SAMPLES {
        assert!(
            (denoised_pcm[i] - ref_pcm[i]).abs() < 1e-5,
            "third warmup subframe must remain passthrough at sample {i}"
        );
    }
    let ratio = |start: usize, end: usize| -> f32 {
        let num: f32 = denoised_pcm[start..end].iter().map(|s| s * s).sum();
        let den: f32 = ref_pcm[start..end].iter().map(|s| s * s).sum();
        (num / den.max(1e-12)).sqrt()
    };
    let head_ratio = ratio(DF3_HOP_SAMPLES, DF3_HOP_SAMPLES + 120);
    let tail_ratio = ratio(FRAME_SAMPLES_PER_CHANNEL - 120, FRAME_SAMPLES_PER_CHANNEL);
    assert!(
        head_ratio > 0.8 && tail_ratio < 0.4,
        "10 ms crossfade should ramp from passthrough to denoised gain: head={head_ratio}, tail={tail_ratio}"
    );
    assert_eq!(
        pipeline.denoiser.active_lookahead_samples(),
        3 * DF3_HOP_SAMPLES
    );
}

#[test]
fn ptt_idle_reset_preserves_erb_only_stage_and_skips_passthrough_reload() {
    use std::sync::atomic::Ordering;

    let build_count = Arc::new(std::sync::atomic::AtomicUsize::new(0));
    let calls = Arc::new(Mutex::new(Vec::new()));
    let factory: Arc<crate::denoise::BackendFactory> = {
        let build_count = Arc::clone(&build_count);
        let calls = Arc::clone(&calls);
        Arc::new(Box::new(move || {
            build_count.fetch_add(1, Ordering::SeqCst);
            Ok(Box::new(RecordingDenoiserStub {
                warmup: 3,
                calls: Arc::clone(&calls),
                drop_tx: None,
            }) as Box<dyn crate::denoise::DenoiseBackend>)
        }))
    };

    let mut pipeline = CapturePipeline::new(VOICE_CODEC).unwrap();
    pipeline.denoiser = DenoiserSlot::with_factory_and_recovery(
        false,
        factory,
        crate::denoise::OVERLOAD_BUDGET,
        3,
        10,
    );
    pipeline.begin();
    assert!(pipeline.wait_for_denoiser_ready(Duration::from_secs(2)));
    assert_eq!(pipeline.denoiser_runtime_mode(), DenoiserRuntimeMode::Full);

    let overload = crate::denoise::OVERLOAD_BUDGET + Duration::from_millis(5);
    let under_half = crate::denoise::OVERLOAD_BUDGET / 2;

    // 连续 3 帧超时进入 ErbOnly，再累计 9 帧半预算（差 1 帧恢复）。
    for _ in 0..3 {
        pipeline.denoiser.record_frame_elapsed(overload);
    }
    assert_eq!(
        pipeline.denoiser_runtime_mode(),
        DenoiserRuntimeMode::ErbOnly
    );
    for _ in 0..9 {
        pipeline.denoiser.record_frame_elapsed(under_half);
    }

    // set_ptt_mode(true) 必须保留 ErbOnly 与 recovery_streak，并仅执行 reset_all。
    calls.lock().unwrap().clear();
    pipeline.set_ptt_mode(true);
    assert_eq!(
        pipeline.denoiser_runtime_mode(),
        DenoiserRuntimeMode::ErbOnly
    );
    assert!(calls.lock().unwrap().contains(&StubCall::ResetAll));
    assert_eq!(pipeline.denoiser.active_lookahead_samples(), 0);
    // 再给 1 帧半预算即可恢复 Full，证明 recovery_streak 未被清零。
    pipeline.denoiser.record_frame_elapsed(under_half);
    assert_eq!(pipeline.denoiser_runtime_mode(), DenoiserRuntimeMode::Full);

    // 再次进入 ErbOnly 后完成一次 PTT 发言并松手：必须保持 ErbOnly 而非倒回 Full。
    for _ in 0..3 {
        pipeline.denoiser.record_frame_elapsed(overload);
    }
    assert_eq!(
        pipeline.denoiser_runtime_mode(),
        DenoiserRuntimeMode::ErbOnly
    );
    pipeline.set_ptt_active(true);
    for _ in 0..3 {
        pipeline.push_capture(&loud_frame(1), OPUS_MONO);
        assert!(pipeline.take_packet().unwrap().is_some());
    }
    calls.lock().unwrap().clear();
    pipeline.set_ptt_active(false);
    while pipeline.take_packet().unwrap().is_some() {}
    assert_eq!(
        pipeline.denoiser_runtime_mode(),
        DenoiserRuntimeMode::ErbOnly
    );
    assert!(calls.lock().unwrap().contains(&StubCall::ResetAll));

    // 在 ErbOnly 累计 2 次过载后切换 PTT 模式：overload_strikes 保留，再过载 1 帧即进入 DegradedPassthrough。
    for _ in 0..2 {
        pipeline.denoiser.record_frame_elapsed(overload);
    }
    pipeline.set_ptt_mode(false);
    pipeline.set_ptt_mode(true);
    assert_eq!(
        pipeline.denoiser_runtime_mode(),
        DenoiserRuntimeMode::ErbOnly
    );
    pipeline.denoiser.record_frame_elapsed(overload);
    assert_eq!(
        pipeline.denoiser_runtime_mode(),
        DenoiserRuntimeMode::DegradedPassthrough
    );
    assert_eq!(build_count.load(Ordering::SeqCst), 1);

    // DegradedPassthrough 下切换 PTT 模式与松手均不得重载模型。
    pipeline.set_ptt_mode(false);
    pipeline.set_ptt_mode(true);
    pipeline.set_ptt_active(true);
    pipeline.push_capture(&loud_frame(1), OPUS_MONO);
    assert!(pipeline.take_packet().unwrap().is_some());
    pipeline.set_ptt_active(false);
    while pipeline.take_packet().unwrap().is_some() {}
    assert_eq!(
        pipeline.denoiser_runtime_mode(),
        DenoiserRuntimeMode::DegradedPassthrough
    );
    assert_eq!(build_count.load(Ordering::SeqCst), 1);
}

#[test]
fn ptt_idle_polls_loader_to_full_and_resets_encoder_after_silence_threshold() {
    let calls = Arc::new(Mutex::new(Vec::new()));
    let (gate_tx, gate_rx) = crossbeam_channel::bounded::<()>(1);
    let factory: Arc<crate::denoise::BackendFactory> = {
        let calls = Arc::clone(&calls);
        Arc::new(Box::new(move || {
            let _ = gate_rx.recv_timeout(Duration::from_secs(2));
            Ok(Box::new(RecordingDenoiserStub {
                warmup: 3,
                calls: Arc::clone(&calls),
                drop_tx: None,
            }) as Box<dyn crate::denoise::DenoiseBackend>)
        }))
    };

    let mut pipeline = CapturePipeline::new(VOICE_CODEC).unwrap();
    pipeline.denoiser = DenoiserSlot::with_factory(
        false,
        factory,
        crate::denoise::OVERLOAD_BUDGET,
        crate::denoise::OVERLOAD_STRIKE_LIMIT,
    );
    pipeline.set_ptt_mode(true);
    pipeline.begin();
    assert_eq!(
        pipeline.denoiser_runtime_mode(),
        DenoiserRuntimeMode::Loading
    );

    // 放行加载线程后仅依赖 PTT 空闲喂帧里的 poll_loader() 推进至 Full，且不触发推理。
    gate_tx.send(()).unwrap();
    let deadline = Instant::now() + Duration::from_secs(2);
    while pipeline.denoiser_runtime_mode() == DenoiserRuntimeMode::Loading {
        assert!(
            Instant::now() < deadline,
            "idle PTT frames must poll loader to Full"
        );
        pipeline.push_capture(&loud_frame(1), OPUS_MONO);
        assert!(pipeline.take_packet().unwrap().is_none());
        std::thread::yield_now();
    }
    assert_eq!(pipeline.denoiser_runtime_mode(), DenoiserRuntimeMode::Full);
    assert!(calls.lock().unwrap().is_empty());

    // 先发言一帧使编码器进入 dirty 状态。
    pipeline.set_ptt_active(true);
    pipeline.push_capture(&loud_frame(1), OPUS_MONO);
    assert!(pipeline.take_packet().unwrap().is_some());
    assert_eq!(pipeline.encoder_reset_count(), 0);
    pipeline.set_ptt_active(false);
    while pipeline.take_packet().unwrap().is_some() {}

    // 恰好 SILENCE_RESET_FRAMES 帧不触发重置；超过阈值后再次按下 PTT 触发一次重置。
    for _ in 0..SILENCE_RESET_FRAMES {
        pipeline.push_capture(&loud_frame(1), OPUS_MONO);
        assert!(pipeline.take_packet().unwrap().is_none());
    }
    pipeline.set_ptt_active(true);
    pipeline.push_capture(&loud_frame(1), OPUS_MONO);
    assert!(pipeline.take_packet().unwrap().is_some());
    assert_eq!(pipeline.encoder_reset_count(), 0);
    pipeline.set_ptt_active(false);
    while pipeline.take_packet().unwrap().is_some() {}

    for _ in 0..=SILENCE_RESET_FRAMES {
        pipeline.push_capture(&loud_frame(1), OPUS_MONO);
        assert!(pipeline.take_packet().unwrap().is_none());
    }
    pipeline.set_ptt_active(true);
    pipeline.push_capture(&loud_frame(1), OPUS_MONO);
    assert!(pipeline.take_packet().unwrap().is_some());
    assert_eq!(pipeline.encoder_reset_count(), 1);
}

#[test]
fn ptt_idle_skips_denoiser_inference_and_resets_only_after_tail_flush() {
    let StubPipelineHarness {
        mut pipeline,
        calls,
        ..
    } = pipeline_with_stub_denoiser(3);
    pipeline.set_ptt_mode(true);
    pipeline.begin();
    assert!(pipeline.wait_for_denoiser_ready(Duration::from_secs(2)));
    assert_eq!(pipeline.denoiser_runtime_mode(), DenoiserRuntimeMode::Full);

    // PTT 未按下时喂入多帧音频：必须跳过降噪推理且不发包。
    for _ in 0..5 {
        pipeline.push_capture(&loud_frame(1), OPUS_MONO);
        assert!(pipeline.take_packet().unwrap().is_none());
    }
    assert!(
        calls.lock().unwrap().is_empty(),
        "idle PTT frames must not invoke denoiser process_subframe"
    );

    // 按下 PTT 并喂入 3 帧（6 个 10 ms 子帧）：穿过 30 ms 预热与 10 ms 交叉淡化进入稳态 Full。
    pipeline.set_ptt_active(true);
    for _ in 0..3 {
        pipeline.push_capture(&loud_frame(1), OPUS_MONO);
        let pkt = pipeline.take_packet().unwrap().expect("active PTT frame");
        assert!(!pkt.data.is_empty());
    }
    assert_eq!(*calls.lock().unwrap(), vec![StubCall::Process; 6]);

    // 松手后先用活跃后端冲刷 30 ms 前瞻尾音（20 ms 2 个子帧 + 10 ms 1 个子帧），随后才调用 reset_all。
    calls.lock().unwrap().clear();
    pipeline.set_ptt_active(false);
    assert_eq!(
        *calls.lock().unwrap(),
        vec![
            StubCall::Process,
            StubCall::Process,
            StubCall::Process,
            StubCall::ResetAll,
        ],
        "DF3 lookahead tail flush must finish before resetting denoiser state"
    );
    let mut emitted = Vec::new();
    while let Some(pkt) = pipeline.take_packet().unwrap() {
        emitted.push(pkt);
    }
    assert_eq!(emitted.len(), 3);
    assert!(emitted[..2].iter().all(|p| !p.data.is_empty()));
    assert!(emitted[2].data.is_empty());

    // 松手后继续喂入多帧空闲音频：不得再调用 process_subframe。
    calls.lock().unwrap().clear();
    for _ in 0..5 {
        pipeline.push_capture(&loud_frame(1), OPUS_MONO);
        assert!(pipeline.take_packet().unwrap().is_none());
    }
    assert!(
        calls.lock().unwrap().is_empty(),
        "idle PTT frames after release must not invoke denoiser process_subframe"
    );

    // 再次按下仅说 1 帧后松手：由于前次松手已重置进入预热透传，只补发 1 个淡出尾帧而非 2 帧前瞻尾音。
    pipeline.set_ptt_active(true);
    pipeline.push_capture(&loud_frame(1), OPUS_MONO);
    assert!(pipeline.take_packet().unwrap().is_some());
    pipeline.set_ptt_active(false);
    let mut second_tail = Vec::new();
    while let Some(pkt) = pipeline.take_packet().unwrap() {
        second_tail.push(pkt);
    }
    assert_eq!(second_tail.len(), 2);
    assert!(!second_tail[0].data.is_empty());
    assert!(second_tail[1].data.is_empty());
}
