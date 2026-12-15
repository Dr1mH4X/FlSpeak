//! 播放侧流水线：基于 `seq` 的自适应抖动缓冲 + FEC/PLC 三层恢复 + 平滑过渡 + 10ms 混音。

use std::collections::{BTreeMap, HashMap, HashSet, VecDeque};
use std::time::{Duration, Instant};

use crate::AudioError;
use crate::codec::OpusDecoder;
use crate::format::{
    FRAME_MS, FRAME_SAMPLES, FRAME_SAMPLES_PER_CHANNEL, MAX_OPUS_SAMPLES, MUSIC_CODEC, OPUS_STEREO,
    VOICE_CODEC,
};
use crate::softclip::soft_clip;

/// 优先发言人闪避目标增益（约 -15 dB = 10^(-15/20)）。
pub const PRIORITY_DUCK_TARGET_GAIN: f32 = 0.177_827_94;
/// 闪避起音平滑时间常数（ms）。
const PRIORITY_DUCK_ATTACK_MS: f32 = 25.0;
/// 优先发言人停声后保持闪避的时间（ms）。
const PRIORITY_DUCK_HOLD_MS: usize = 250;
/// 闪避释放回升时间常数（ms）。
const PRIORITY_DUCK_RELEASE_MS: f32 = 350.0;
/// 优先发言人有效发声检测幅值门限（约 -80 dBFS），过滤静音包与极低底噪。
const PRIORITY_DUCK_ACTIVITY_THRESHOLD: f32 = 1e-4;
const PRIORITY_DUCK_HOLD_FRAMES: usize =
    (OPUS_STEREO.sample_rate_hz as usize / 1_000) * PRIORITY_DUCK_HOLD_MS;

fn priority_duck_coeff(time_constant_ms: f32) -> f32 {
    let frames = (OPUS_STEREO.sample_rate_hz as f32 / 1_000.0) * time_constant_ms;
    (-1.0 / frames).exp()
}

/// 10ms 混音 tick。
pub const MIX_FRAME_MS: u64 = 10;
pub const MIX_SAMPLES_PER_CHANNEL: usize = 480;
pub const MIX_SAMPLES: usize = MIX_SAMPLES_PER_CHANNEL * 2;

/// Jitter 单次观测上限（ms），防止异常长静音间隔污染 EWMA。
const MAX_JITTER_SAMPLE_MS: f64 = 120.0;
/// 乱序重排窗口（允许领先当前播放序号的最大帧差）。
const MAX_REORDER_WINDOW: i16 = 50;
/// 连续无包且无 FEC 时最多做 4 帧（80ms）20ms PLC。
const MAX_PLC_FRAMES: u32 = 4;
/// 说话人无包多久后超时淡出并移除。
const TALKER_TIMEOUT: Duration = Duration::from_millis(500);
/// 起播、丢包恢复首帧及跳帧边界交叉淡变长度（4ms @ 48kHz）。
const RAMP_FRAMES: usize = 192;
/// 0 字节结束尾包的尾部逐样本淡出长度（7.5ms @ 48kHz，位于 5~10ms 区间）。
const EOS_FADE_FRAMES: usize = 360;
/// 无缓存剩余样本时合成的最短尾音淡出长度（5ms @ 48kHz）。
const MIN_EOS_TAIL_FRAMES: usize = 240;
/// 优先裁剪的低能量静音帧平均绝对振幅阈值。
const LOW_ENERGY_THRESHOLD: f32 = 0.008;
/// 第 2 帧 PLC 起的每样本指数衰减系数（约每 20ms 帧衰减至 23.6%）。
const PLC_DECAY_PER_SAMPLE: f32 = 0.9985;

/// 测试麦克风回环流的伪说话人：不进入说话人集合与接收电平，扬声器静音时仍可听。
pub const LOOPBACK_CLIENT_ID: i32 = i32::MIN;

/// 按音频流类型区分的抖动缓冲与追赶策略配置。
#[derive(Debug, Clone, Copy)]
struct JitterProfile {
    min_target_delay_ms: f64,
    max_target_delay_ms: f64,
    jitter_multiplier: f64,
    catchup_slack_ms: u64,
    catchup_sustained_ticks: u32,
    force_catchup_ticks: u32,
    catchup_cooldown_ticks: u32,
    use_inband_fec: bool,
}

impl JitterProfile {
    const VOICE: Self = Self {
        min_target_delay_ms: 40.0,
        max_target_delay_ms: 100.0,
        jitter_multiplier: 2.0,
        catchup_slack_ms: 60,
        catchup_sustained_ticks: 3,
        force_catchup_ticks: 6,
        catchup_cooldown_ticks: 4,
        use_inband_fec: true,
    };

    const MUSIC: Self = Self {
        min_target_delay_ms: 60.0,
        max_target_delay_ms: 240.0,
        jitter_multiplier: 2.5,
        catchup_slack_ms: 120,
        catchup_sustained_ticks: 6,
        force_catchup_ticks: 15,
        catchup_cooldown_ticks: 8,
        use_inband_fec: false,
    };

    fn for_codec(codec: i32) -> Self {
        match codec {
            MUSIC_CODEC => Self::MUSIC,
            _ => Self::VOICE,
        }
    }

    fn catchup_slack(&self) -> Duration {
        Duration::from_millis(self.catchup_slack_ms)
    }
}

#[derive(Debug, Clone)]
pub struct VoiceFrame {
    pub client_id: i32,
    pub codec: i32,
    pub seq: u16,
    pub received_at: Instant,
    pub is_end_of_stream: bool,
    pub data: Vec<u8>,
}

#[derive(Debug)]
struct JitterFrame {
    received_at: Instant,
    is_end_of_stream: bool,
    data: Vec<u8>,
}

struct Talker {
    codec: i32,
    profile: JitterProfile,
    decoder: OpusDecoder,
    reorder: BTreeMap<u16, JitterFrame>,
    expected_seq: Option<u16>,
    prebuffering: bool,
    prebuffer_started_at: Instant,
    end_of_stream_reached: bool,
    pcm: VecDeque<f32>,
    decode_buffer: Vec<f32>,
    scratch_buffer: Vec<f32>,
    last_packet_at: Instant,
    last_transit: Option<(u16, Instant)>,
    jitter_ms: f64,
    target_delay_ms: f64,
    plc_frames: u32,
    plc_hold_frames: u32,
    plc_gain: f32,
    needs_fade_in: bool,
    last_l: f32,
    last_r: f32,
    overload_streak: u32,
    catchup_cooldown: u32,
    dropped: u64,
    fec_recovered: u64,
    plc_generated: u64,
    has_decoded: bool,
}

impl Talker {
    fn new(codec: i32, now: Instant) -> Result<Self, AudioError> {
        let profile = JitterProfile::for_codec(codec);
        Ok(Self {
            codec,
            profile,
            decoder: OpusDecoder::new()?,
            reorder: BTreeMap::new(),
            expected_seq: None,
            prebuffering: true,
            prebuffer_started_at: now,
            end_of_stream_reached: false,
            pcm: VecDeque::new(),
            decode_buffer: vec![0.0f32; MAX_OPUS_SAMPLES],
            scratch_buffer: vec![0.0f32; MAX_OPUS_SAMPLES],
            last_packet_at: now,
            last_transit: None,
            jitter_ms: 0.0,
            target_delay_ms: profile.min_target_delay_ms,
            plc_frames: 0,
            plc_hold_frames: 0,
            plc_gain: 1.0,
            needs_fade_in: true,
            last_l: 0.0,
            last_r: 0.0,
            overload_streak: 0,
            catchup_cooldown: 0,
            dropped: 0,
            fec_recovered: 0,
            plc_generated: 0,
            has_decoded: false,
        })
    }

    fn target_delay(&self) -> Duration {
        Duration::from_secs_f64(
            self.target_delay_ms.clamp(
                self.profile.min_target_delay_ms,
                self.profile.max_target_delay_ms,
            ) / 1000.0,
        )
    }

    fn max_expand_hold_frames(&self) -> u32 {
        ((self.target_delay_ms / FRAME_MS as f64).ceil() as u32).clamp(1, MAX_PLC_FRAMES)
    }

    fn update_jitter(&mut self, seq: u16, received_at: Instant, advance_anchor: bool) {
        if let Some((prev_seq, prev_at)) = self.last_transit {
            let seq_delta = seq.wrapping_sub(prev_seq) as i16;
            if seq_delta != 0 && seq_delta.abs() <= MAX_REORDER_WINDOW {
                let arrival_delta_ms = if received_at >= prev_at {
                    received_at.duration_since(prev_at).as_secs_f64() * 1000.0
                } else {
                    -(prev_at.duration_since(received_at).as_secs_f64() * 1000.0)
                };
                let nominal_delta_ms = f64::from(seq_delta) * FRAME_MS as f64;
                let transit_diff = (arrival_delta_ms - nominal_delta_ms)
                    .abs()
                    .min(MAX_JITTER_SAMPLE_MS);

                // 抬高快（0.25）、回落慢（RFC 3550 1/16），抑制目标延迟高频震荡。
                let alpha = if transit_diff > self.jitter_ms {
                    0.25
                } else {
                    1.0 / 16.0
                };
                self.jitter_ms += (transit_diff - self.jitter_ms) * alpha;

                let desired = (self.profile.min_target_delay_ms
                    + self.profile.jitter_multiplier * self.jitter_ms)
                    .clamp(
                        self.profile.min_target_delay_ms,
                        self.profile.max_target_delay_ms,
                    );
                if desired > self.target_delay_ms {
                    self.target_delay_ms = desired;
                } else {
                    self.target_delay_ms += (desired - self.target_delay_ms) * 0.05;
                }
                self.target_delay_ms = self.target_delay_ms.clamp(
                    self.profile.min_target_delay_ms,
                    self.profile.max_target_delay_ms,
                );
            }
        }
        if advance_anchor {
            self.last_transit = Some((seq, received_at));
        }
    }

    fn resync_talkspurt(&mut self, frame: VoiceFrame, now: Instant) {
        self.reorder.clear();
        self.expected_seq = Some(frame.seq);
        self.prebuffering = self.pcm.is_empty();
        self.prebuffer_started_at = frame.received_at;
        self.end_of_stream_reached = false;
        self.plc_frames = 0;
        self.plc_hold_frames = 0;
        self.plc_gain = 1.0;
        self.needs_fade_in = true;
        self.overload_streak = 0;
        self.catchup_cooldown = 0;
        self.last_transit = Some((frame.seq, frame.received_at));
        self.last_packet_at = now.max(frame.received_at);
        self.reorder.insert(
            frame.seq,
            JitterFrame {
                received_at: frame.received_at,
                is_end_of_stream: false,
                data: frame.data,
            },
        );
    }

    fn push(&mut self, frame: VoiceFrame, now: Instant) {
        if !frame.is_end_of_stream && frame.data.len() <= 1 {
            return;
        }
        if !frame.is_end_of_stream && frame.codec != self.codec {
            self.codec = frame.codec;
            self.profile = JitterProfile::for_codec(frame.codec);
            self.target_delay_ms = self.target_delay_ms.clamp(
                self.profile.min_target_delay_ms,
                self.profile.max_target_delay_ms,
            );
        }

        let timed_out = now.saturating_duration_since(self.last_packet_at) >= TALKER_TIMEOUT;
        let Some(exp) = self.expected_seq else {
            if frame.is_end_of_stream {
                return;
            }
            self.resync_talkspurt(frame, now);
            return;
        };

        if timed_out {
            if frame.is_end_of_stream {
                return;
            }
            self.resync_talkspurt(frame, now);
            return;
        }

        let diff = frame.seq.wrapping_sub(exp) as i16;
        if self.end_of_stream_reached {
            if frame.is_end_of_stream || diff < 0 {
                self.dropped += 1;
                return;
            }
            self.resync_talkspurt(frame, now);
            return;
        }

        if diff < 0 {
            if !frame.is_end_of_stream && diff >= -MAX_REORDER_WINDOW {
                self.update_jitter(frame.seq, frame.received_at, false);
            }
            self.dropped += 1;
            return;
        }

        if diff > MAX_REORDER_WINDOW {
            if frame.is_end_of_stream {
                self.dropped += 1;
                return;
            }
            self.resync_talkspurt(frame, now);
            return;
        }

        if self.reorder.contains_key(&frame.seq) {
            self.dropped += 1;
            return;
        }

        if !frame.is_end_of_stream {
            self.update_jitter(frame.seq, frame.received_at, true);
        }
        self.last_packet_at = now.max(frame.received_at);
        self.reorder.insert(
            frame.seq,
            JitterFrame {
                received_at: frame.received_at,
                is_end_of_stream: frame.is_end_of_stream,
                data: frame.data,
            },
        );
    }

    fn next_buffered_seq(&self, exp: u16) -> Option<u16> {
        self.reorder
            .keys()
            .copied()
            .filter(|&seq| (seq.wrapping_sub(exp) as i16) >= 0)
            .min_by_key(|&seq| seq.wrapping_sub(exp))
    }

    fn audio_packet_count(&self) -> usize {
        self.reorder
            .values()
            .filter(|frame| !frame.is_end_of_stream)
            .count()
    }

    fn has_end_of_stream(&self) -> bool {
        self.reorder.values().any(|frame| frame.is_end_of_stream)
    }

    fn buffered_duration(&self) -> Duration {
        let packet_ms = self.audio_packet_count() as u64 * FRAME_MS;
        let pcm_frames = (self.pcm.len() / 2) as u64;
        let pcm_us = pcm_frames * 1_000_000 / 48_000;
        Duration::from_millis(packet_ms) + Duration::from_micros(pcm_us)
    }

    fn apply_eos_fade(&mut self) {
        self.end_of_stream_reached = true;
        self.prebuffering = false;
        self.plc_frames = 0;
        self.plc_hold_frames = 0;
        self.overload_streak = 0;
        self.catchup_cooldown = 0;

        let available_frames = self.pcm.len() / 2;
        if available_frames > 0 {
            let fade_frames = available_frames.min(EOS_FADE_FRAMES);
            let start = self.pcm.len() - fade_frames * 2;
            for i in 0..fade_frames {
                let gain = (fade_frames - 1 - i) as f32 / fade_frames as f32;
                let idx = start + i * 2;
                self.pcm[idx] *= gain;
                self.pcm[idx + 1] *= gain;
            }
            self.last_l = 0.0;
            self.last_r = 0.0;
        } else if self.last_l.abs() > 1e-5 || self.last_r.abs() > 1e-5 {
            for i in 0..MIN_EOS_TAIL_FRAMES {
                let gain = (MIN_EOS_TAIL_FRAMES - 1 - i) as f32 / MIN_EOS_TAIL_FRAMES as f32;
                self.pcm.push_back(self.last_l * gain);
                self.pcm.push_back(self.last_r * gain);
            }
            self.last_l = 0.0;
            self.last_r = 0.0;
        }
        self.reorder.clear();
    }

    fn consume_eos_if_ready(&mut self) -> bool {
        let Some(exp) = self.expected_seq else {
            return false;
        };
        if self
            .reorder
            .get(&exp)
            .is_some_and(|frame| frame.is_end_of_stream)
        {
            self.reorder.remove(&exp);
            self.expected_seq = Some(exp.wrapping_add(1));
            self.apply_eos_fade();
            return true;
        }
        false
    }

    fn try_catch_up(&mut self) -> Result<bool, AudioError> {
        let Some(exp) = self.expected_seq else {
            return Ok(false);
        };
        let next = exp.wrapping_add(1);
        let both_audio = self.reorder.get(&exp).is_some_and(|f| !f.is_end_of_stream)
            && self.reorder.get(&next).is_some_and(|f| !f.is_end_of_stream);

        if !both_audio {
            if let Some(earliest) = self.next_buffered_seq(exp)
                && earliest != exp
            {
                self.expected_seq = Some(earliest);
                self.plc_hold_frames = 0;
                self.needs_fade_in = true;
                self.dropped += 1;
                return Ok(true);
            }
            return Ok(false);
        }

        let first = self.reorder.remove(&exp).expect("checked");
        let n1 = match self
            .decoder
            .decode_normal(&first.data, &mut self.scratch_buffer)
        {
            Ok(n) => n,
            Err(_) => {
                self.expected_seq = Some(next);
                self.plc_hold_frames = 0;
                self.dropped += 1;
                return Ok(true);
            }
        };
        let len1 = (n1 * 2).min(self.scratch_buffer.len());
        if mean_abs(&self.scratch_buffer[..len1]) < LOW_ENERGY_THRESHOLD {
            self.expected_seq = Some(next);
            self.plc_hold_frames = 0;
            self.needs_fade_in = true;
            self.dropped += 1;
            self.has_decoded = true;
            return Ok(true);
        }

        if self.overload_streak < self.profile.force_catchup_ticks {
            let apply_ramp = self.needs_fade_in || self.plc_frames > 0;
            push_pcm_frames(
                &mut self.pcm,
                &mut self.last_l,
                &mut self.last_r,
                &self.scratch_buffer[..len1],
                apply_ramp,
            );
            self.expected_seq = Some(next);
            self.plc_hold_frames = 0;
            self.needs_fade_in = false;
            self.plc_frames = 0;
            self.plc_gain = 1.0;
            self.has_decoded = true;
            return Ok(false);
        }

        let second = self.reorder.remove(&next).expect("checked");
        self.expected_seq = Some(next.wrapping_add(1));
        self.plc_hold_frames = 0;
        self.has_decoded = true;

        let n2 = match self
            .decoder
            .decode_normal(&second.data, &mut self.decode_buffer)
        {
            Ok(n) => n,
            Err(_) => {
                let apply_ramp = self.needs_fade_in || self.plc_frames > 0;
                push_pcm_frames(
                    &mut self.pcm,
                    &mut self.last_l,
                    &mut self.last_r,
                    &self.scratch_buffer[..len1],
                    apply_ramp,
                );
                self.needs_fade_in = false;
                self.plc_frames = 0;
                self.plc_gain = 1.0;
                self.dropped += 1;
                return Ok(true);
            }
        };
        let len2 = (n2 * 2).min(self.decode_buffer.len());
        self.dropped += 1;

        let frames = (len1 / 2).min(len2 / 2);
        let apply_ramp = self.needs_fade_in || self.plc_frames > 0;
        if frames > 0 {
            let ramp = frames.min(RAMP_FRAMES);
            let start_frame = frames - ramp;
            for i in 0..ramp {
                let alpha = (i + 1) as f32 / ramp as f32;
                let idx = (start_frame + i) * 2;
                self.scratch_buffer[idx] =
                    self.scratch_buffer[idx] * (1.0 - alpha) + self.decode_buffer[idx] * alpha;
                self.scratch_buffer[idx + 1] = self.scratch_buffer[idx + 1] * (1.0 - alpha)
                    + self.decode_buffer[idx + 1] * alpha;
            }
            push_pcm_frames(
                &mut self.pcm,
                &mut self.last_l,
                &mut self.last_r,
                &self.scratch_buffer[..frames * 2],
                apply_ramp,
            );
        } else {
            push_pcm_frames(
                &mut self.pcm,
                &mut self.last_l,
                &mut self.last_r,
                &self.scratch_buffer[..len1],
                apply_ramp,
            );
        }
        self.needs_fade_in = false;
        self.plc_frames = 0;
        self.plc_gain = 1.0;
        Ok(true)
    }

    fn fill(&mut self, now: Instant, needed: usize) -> Result<(), AudioError> {
        if self.end_of_stream_reached {
            return Ok(());
        }
        if self.consume_eos_if_ready() {
            return Ok(());
        }

        let target_delay = self.target_delay();
        if self.prebuffering {
            let extra_buffered = Duration::from_millis(
                self.audio_packet_count().saturating_sub(1) as u64 * FRAME_MS,
            );
            let elapsed = now.saturating_duration_since(self.prebuffer_started_at);
            if elapsed >= target_delay || extra_buffered >= target_delay || self.has_end_of_stream()
            {
                self.prebuffering = false;
            } else {
                return Ok(());
            }
        }

        let in_cooldown = self.catchup_cooldown > 0;
        if in_cooldown {
            self.catchup_cooldown -= 1;
        }

        if self.buffered_duration() > target_delay + self.profile.catchup_slack() {
            self.overload_streak = self.overload_streak.saturating_add(1);
            if !in_cooldown
                && self.overload_streak >= self.profile.catchup_sustained_ticks
                && self.pcm.len() < needed
                && self.try_catch_up()?
            {
                self.overload_streak = 0;
                self.catchup_cooldown = self.profile.catchup_cooldown_ticks;
            }
        } else {
            self.overload_streak = 0;
        }

        while self.pcm.len() < needed {
            if self.consume_eos_if_ready() {
                break;
            }
            let Some(exp) = self.expected_seq else {
                break;
            };

            if let Some(frame) = self.reorder.remove(&exp) {
                self.expected_seq = Some(exp.wrapping_add(1));
                self.plc_hold_frames = 0;
                if frame.is_end_of_stream {
                    self.apply_eos_fade();
                    break;
                }
                match self
                    .decoder
                    .decode_normal(&frame.data, &mut self.decode_buffer)
                {
                    Ok(samples) if samples > 0 => {
                        let count = (samples * 2).min(self.decode_buffer.len());
                        let apply_ramp = self.needs_fade_in || self.plc_frames > 0;
                        push_pcm_frames(
                            &mut self.pcm,
                            &mut self.last_l,
                            &mut self.last_r,
                            &self.decode_buffer[..count],
                            apply_ramp,
                        );
                        self.plc_frames = 0;
                        self.plc_gain = 1.0;
                        self.needs_fade_in = false;
                        self.has_decoded = true;
                    }
                    Ok(_) => {
                        self.plc_frames = 0;
                        self.plc_gain = 1.0;
                    }
                    Err(_) => {
                        self.dropped += 1;
                    }
                }
                continue;
            }

            let next_seq = exp.wrapping_add(1);
            if let Some(next_frame) = self.reorder.get(&next_seq) {
                if next_frame.is_end_of_stream {
                    self.reorder.remove(&next_seq);
                    self.expected_seq = Some(next_seq.wrapping_add(1));
                    self.apply_eos_fade();
                    break;
                }
                if self.plc_hold_frames > 0 {
                    self.expected_seq = Some(next_seq);
                    self.plc_hold_frames = 0;
                    continue;
                }
                if self.profile.use_inband_fec {
                    self.expected_seq = Some(next_seq);
                    let fec_result = self
                        .decoder
                        .decode_fec(&next_frame.data, &mut self.decode_buffer[..FRAME_SAMPLES]);
                    if let Ok(samples) = fec_result
                        && samples > 0
                    {
                        let count = (samples * 2).min(FRAME_SAMPLES);
                        let apply_ramp = self.needs_fade_in || self.plc_frames > 0;
                        push_pcm_frames(
                            &mut self.pcm,
                            &mut self.last_l,
                            &mut self.last_r,
                            &self.decode_buffer[..count],
                            apply_ramp,
                        );
                        self.plc_frames = 0;
                        self.plc_hold_frames = 0;
                        self.plc_gain = 1.0;
                        self.needs_fade_in = false;
                        self.has_decoded = true;
                        self.fec_recovered += 1;
                    } else {
                        self.dropped += 1;
                    }
                    continue;
                }
            }

            if self.has_decoded && !self.end_of_stream_reached && self.plc_frames < MAX_PLC_FRAMES {
                if let Ok(samples) = self
                    .decoder
                    .decode_plc(&mut self.decode_buffer[..FRAME_SAMPLES])
                {
                    self.plc_frames += 1;
                    self.plc_generated += 1;
                    if self.plc_hold_frames < self.max_expand_hold_frames() {
                        self.plc_hold_frames += 1;
                    } else {
                        self.expected_seq = Some(exp.wrapping_add(1));
                    }
                    let frames = samples.min(FRAME_SAMPLES_PER_CHANNEL);
                    if frames > 0 {
                        if self.plc_frames >= 2 {
                            let tail_start = if self.plc_frames == MAX_PLC_FRAMES {
                                frames.saturating_sub(RAMP_FRAMES)
                            } else {
                                frames
                            };
                            for i in 0..frames {
                                self.plc_gain *= PLC_DECAY_PER_SAMPLE;
                                let tail_fade = if i >= tail_start && frames > tail_start {
                                    (frames - 1 - i) as f32 / (frames - tail_start) as f32
                                } else {
                                    1.0
                                };
                                let gain = self.plc_gain * tail_fade;
                                self.decode_buffer[i * 2] *= gain;
                                self.decode_buffer[i * 2 + 1] *= gain;
                            }
                            if self.plc_frames == MAX_PLC_FRAMES {
                                self.plc_gain = 0.0;
                                self.needs_fade_in = true;
                            }
                        }
                        push_pcm_frames(
                            &mut self.pcm,
                            &mut self.last_l,
                            &mut self.last_r,
                            &self.decode_buffer[..frames * 2],
                            false,
                        );
                    }
                    continue;
                }
                break;
            }

            // PLC 耗尽或尚未开播：若重排缓冲中有后续已就绪包，跳到最早可用包继续同步。
            if let Some(earliest) = self.next_buffered_seq(exp) {
                let is_ready = self.reorder.len() >= 2
                    || self.reorder.get(&earliest).is_some_and(|frame| {
                        frame.is_end_of_stream
                            || now.saturating_duration_since(frame.received_at) >= target_delay
                    });
                if is_ready {
                    self.expected_seq = Some(earliest);
                    self.plc_hold_frames = 0;
                    self.needs_fade_in = true;
                    continue;
                }
            }
            break;
        }

        let _ = self.consume_eos_if_ready();
        Ok(())
    }

    fn is_active(&self, now: Instant) -> bool {
        if self.end_of_stream_reached && self.pcm.is_empty() && self.reorder.is_empty() {
            return false;
        }
        now.saturating_duration_since(self.last_packet_at) < TALKER_TIMEOUT || !self.pcm.is_empty()
    }

    fn is_done(&self, now: Instant) -> bool {
        !self.is_active(now) && self.pcm.is_empty()
    }

    fn mix_into(&mut self, now: Instant, mix: &mut [f32]) {
        if self.pcm.is_empty() {
            if now.saturating_duration_since(self.last_packet_at) >= TALKER_TIMEOUT {
                self.reorder.clear();
            }
            return;
        }

        let timed_out = now.saturating_duration_since(self.last_packet_at) >= TALKER_TIMEOUT;
        if timed_out {
            // 超时收尾做逐样本平滑淡出并清空余量。
            let fade_frames = (self.pcm.len() / 2).min(EOS_FADE_FRAMES);
            for i in 0..fade_frames {
                let gain = (fade_frames - 1 - i) as f32 / fade_frames as f32;
                let idx = i * 2;
                if idx + 1 < mix.len() {
                    mix[idx] += self.pcm[idx] * gain;
                    mix[idx + 1] += self.pcm[idx + 1] * gain;
                }
            }
            self.pcm.clear();
            self.reorder.clear();
            self.last_l = 0.0;
            self.last_r = 0.0;
            return;
        }

        let consumed = mix.len().min(self.pcm.len());
        for (target, sample) in mix.iter_mut().zip(self.pcm.iter()) {
            *target += *sample;
        }
        if consumed >= 2 {
            self.last_l = self.pcm[consumed - 2];
            self.last_r = self.pcm[consumed - 1];
        }
        self.pcm.drain(..consumed);
    }
}

fn push_pcm_frames(
    pcm: &mut VecDeque<f32>,
    last_l: &mut f32,
    last_r: &mut f32,
    samples: &[f32],
    apply_ramp: bool,
) {
    let frames = samples.len() / 2;
    if frames == 0 {
        return;
    }
    let ramp_frames = if apply_ramp {
        frames.min(RAMP_FRAMES)
    } else {
        0
    };
    let (prev_l, prev_r) = if pcm.len() >= 2 {
        let n = pcm.len();
        (pcm[n - 2], pcm[n - 1])
    } else {
        (*last_l, *last_r)
    };
    for i in 0..frames {
        let mut l = samples[i * 2];
        let mut r = samples[i * 2 + 1];
        if i < ramp_frames {
            let alpha = (i + 1) as f32 / ramp_frames as f32;
            l = l * alpha + prev_l * (1.0 - alpha);
            r = r * alpha + prev_r * (1.0 - alpha);
        }
        pcm.push_back(l);
        pcm.push_back(r);
    }
    if let (Some(&l), Some(&r)) = (
        pcm.get(pcm.len().saturating_sub(2)),
        pcm.get(pcm.len().saturating_sub(1)),
    ) {
        *last_l = l;
        *last_r = r;
    }
}

fn mean_abs(samples: &[f32]) -> f32 {
    if samples.is_empty() {
        return 0.0;
    }
    samples.iter().map(|s| s.abs()).sum::<f32>() / samples.len() as f32
}

/// 一个混音 tick 的产物。
#[derive(Debug, Clone)]
pub struct PlaybackTick {
    /// 48kHz 立体声交织样本，长度固定 `MIX_SAMPLES`。
    pub samples: Vec<f32>,
    /// 本 tick 仍活跃的远端说话人，用于低频 Speaking 事件；不含回环流。
    pub talkers: Vec<i32>,
    /// 仅远端混音（软削波后）的 RMS，回环流不计入接收电平。
    pub remote_rms: f32,
}

/// 零分配播放 tick 借用视图，复用 `PlaybackPipeline` 内部工作缓冲。
pub struct PlaybackTickRef<'a> {
    pub samples: &'a [f32],
    pub talkers: &'a [i32],
    pub remote_rms: f32,
    pub has_audio: bool,
}

pub struct PlaybackPipeline {
    talkers: HashMap<i32, Talker>,
    priority_speakers: HashSet<i32>,
    deafened: bool,
    dropped: u64,
    duck_gain: f32,
    duck_hold_frames: usize,
    duck_attack_coeff: f32,
    duck_release_coeff: f32,
    mix_buf: Vec<f32>,
    priority_buf: Vec<f32>,
    normal_buf: Vec<f32>,
    loopback_buf: Vec<f32>,
    talkers_buf: Vec<i32>,
}

impl PlaybackPipeline {
    pub fn new() -> Self {
        Self {
            talkers: HashMap::new(),
            priority_speakers: HashSet::new(),
            deafened: false,
            dropped: 0,
            duck_gain: 1.0,
            duck_hold_frames: 0,
            duck_attack_coeff: priority_duck_coeff(PRIORITY_DUCK_ATTACK_MS),
            duck_release_coeff: priority_duck_coeff(PRIORITY_DUCK_RELEASE_MS),
            mix_buf: Vec::new(),
            priority_buf: Vec::new(),
            normal_buf: Vec::new(),
            loopback_buf: Vec::new(),
            talkers_buf: Vec::new(),
        }
    }

    /// 更新当前频道内的远端优先发言人集合（不含本端与回环流）。
    pub fn set_priority_speakers(&mut self, client_ids: impl IntoIterator<Item = i32>) {
        self.priority_speakers.clear();
        for id in client_ids {
            if id != LOOPBACK_CLIENT_ID {
                self.priority_speakers.insert(id);
            }
        }
        if self.priority_speakers.is_empty() {
            self.duck_hold_frames = 0;
        }
    }

    /// 当前闪避包络增益（1.0 为未闪避，约 0.178 为 -15 dB 闪避态）。
    pub fn duck_gain(&self) -> f32 {
        self.duck_gain
    }

    /// 扬声器静音只清空远端说话人，回环流不受影响。
    pub fn set_deafened(&mut self, deafened: bool) {
        self.deafened = deafened;
        if deafened {
            self.talkers
                .retain(|client_id, _| *client_id == LOOPBACK_CLIENT_ID);
            self.duck_gain = 1.0;
            self.duck_hold_frames = 0;
        }
    }

    /// 当前是否处于禁听状态。
    pub fn is_deafened(&self) -> bool {
        self.deafened
    }

    /// 管线中是否仍存在本地回环流。
    pub fn has_loopback(&self) -> bool {
        self.talkers.contains_key(&LOOPBACK_CLIENT_ID)
    }

    /// 管线中的所有远端说话人及本地回环流是否均已排空。
    pub fn is_idle(&self) -> bool {
        self.talkers.is_empty()
    }

    pub fn restart(&mut self) {
        self.talkers.clear();
        self.dropped = 0;
        self.duck_gain = 1.0;
        self.duck_hold_frames = 0;
        self.mix_buf.clear();
        self.priority_buf.clear();
        self.normal_buf.clear();
        self.loopback_buf.clear();
        self.talkers_buf.clear();
    }

    pub fn dropped_frames(&self) -> u64 {
        self.dropped
    }

    pub fn push_incoming(&mut self, frame: VoiceFrame, now: Instant) {
        if (self.deafened && frame.client_id != LOOPBACK_CLIENT_ID)
            || !matches!(frame.codec, VOICE_CODEC | MUSIC_CODEC)
            || (!frame.is_end_of_stream && frame.data.len() <= 1)
        {
            return;
        }
        let client_id = frame.client_id;
        if let std::collections::hash_map::Entry::Vacant(entry) = self.talkers.entry(client_id) {
            if frame.is_end_of_stream {
                return;
            }
            match Talker::new(frame.codec, now) {
                Ok(talker) => {
                    entry.insert(talker);
                }
                Err(_) => {
                    self.dropped += 1;
                    return;
                }
            }
        }
        if let Some(talker) = self.talkers.get_mut(&client_id) {
            talker.push(frame, now);
        }
    }

    /// 在内部复用缓冲上执行优先/普通双总线混音、逐样本平滑闪避、单遍软削波与远端电平计算，稳态每帧零堆分配。
    pub fn tick_ref(&mut self, now: Instant, samples_per_channel: usize) -> PlaybackTickRef<'_> {
        let sample_count = samples_per_channel * 2;
        self.mix_buf.resize(sample_count, 0.0);
        self.mix_buf.fill(0.0);
        self.talkers_buf.clear();

        let mut has_priority_mix = false;
        let mut has_normal_mix = false;
        let mut has_loopback = false;

        for (client_id, talker) in &mut self.talkers {
            if self.deafened && *client_id != LOOPBACK_CLIENT_ID {
                continue;
            }
            if talker.fill(now, sample_count).is_err() {
                self.dropped += 1;
            }
            if *client_id == LOOPBACK_CLIENT_ID {
                if !has_loopback {
                    self.loopback_buf.resize(sample_count, 0.0);
                    self.loopback_buf.fill(0.0);
                    has_loopback = true;
                }
                talker.mix_into(now, &mut self.loopback_buf);
                continue;
            }
            if self.priority_speakers.contains(client_id) {
                if !has_priority_mix {
                    self.priority_buf.resize(sample_count, 0.0);
                    self.priority_buf.fill(0.0);
                    has_priority_mix = true;
                }
                talker.mix_into(now, &mut self.priority_buf);
            } else {
                if !has_normal_mix {
                    self.normal_buf.resize(sample_count, 0.0);
                    self.normal_buf.fill(0.0);
                    has_normal_mix = true;
                }
                talker.mix_into(now, &mut self.normal_buf);
            }
            if talker.is_active(now) {
                self.talkers_buf.push(*client_id);
            }
        }
        self.talkers_buf.sort_unstable();

        let has_remote_mix = has_priority_mix || has_normal_mix;
        if has_remote_mix || self.duck_gain < 1.0 || self.duck_hold_frames > 0 {
            let attack = self.duck_attack_coeff;
            let release = self.duck_release_coeff;
            for frame_idx in 0..samples_per_channel {
                let left = frame_idx * 2;
                let right = left + 1;
                let (pl, pr) = if has_priority_mix {
                    (self.priority_buf[left], self.priority_buf[right])
                } else {
                    (0.0, 0.0)
                };
                // 仅在实际混入输出（已排除本地禁听/静音/零增益）且超过极低幅值门限时才触发闪避。
                if pl.abs().max(pr.abs()) > PRIORITY_DUCK_ACTIVITY_THRESHOLD {
                    self.duck_hold_frames = PRIORITY_DUCK_HOLD_FRAMES;
                }
                let target_gain = if self.duck_hold_frames > 0 {
                    self.duck_hold_frames -= 1;
                    PRIORITY_DUCK_TARGET_GAIN
                } else {
                    1.0
                };
                if target_gain < self.duck_gain {
                    self.duck_gain = target_gain + (self.duck_gain - target_gain) * attack;
                } else if self.duck_gain < 1.0 {
                    self.duck_gain = target_gain + (self.duck_gain - target_gain) * release;
                    if (1.0 - self.duck_gain).abs() < 1e-5 {
                        self.duck_gain = 1.0;
                    }
                }
                if has_remote_mix {
                    let (nl, nr) = if has_normal_mix {
                        (self.normal_buf[left], self.normal_buf[right])
                    } else {
                        (0.0, 0.0)
                    };
                    self.mix_buf[left] = pl + nl * self.duck_gain;
                    self.mix_buf[right] = pr + nr * self.duck_gain;
                }
            }
        }

        let (remote_rms, has_audio) = if !has_loopback {
            if !has_remote_mix {
                (0.0, false)
            } else {
                let compute_rms = !self.talkers_buf.is_empty() && sample_count > 0;
                let mut energy = 0.0f32;
                let mut any_nonzero = false;
                for sample in &mut self.mix_buf {
                    let clipped = soft_clip(*sample);
                    *sample = clipped;
                    if clipped != 0.0 {
                        any_nonzero = true;
                    }
                    if compute_rms {
                        energy += clipped * clipped;
                    }
                }
                let rms = if compute_rms {
                    (energy / sample_count as f32).sqrt()
                } else {
                    0.0
                };
                (rms, any_nonzero)
            }
        } else {
            let compute_remote_rms =
                has_remote_mix && !self.talkers_buf.is_empty() && sample_count > 0;
            let mut remote_energy = 0.0f32;
            let mut any_nonzero = false;
            for (target, &lb) in self.mix_buf.iter_mut().zip(self.loopback_buf.iter()) {
                if compute_remote_rms {
                    let remote_clipped = soft_clip(*target);
                    remote_energy += remote_clipped * remote_clipped;
                }
                let combined = soft_clip(*target + lb);
                *target = combined;
                if combined != 0.0 {
                    any_nonzero = true;
                }
            }
            let rms = if compute_remote_rms {
                (remote_energy / sample_count as f32).sqrt()
            } else {
                0.0
            };
            (rms, any_nonzero)
        };

        self.talkers.retain(|_, talker| !talker.is_done(now));
        PlaybackTickRef {
            samples: &self.mix_buf,
            talkers: &self.talkers_buf,
            remote_rms,
            has_audio,
        }
    }

    pub fn tick(&mut self, now: Instant, samples_per_channel: usize) -> PlaybackTick {
        let tick = self.tick_ref(now, samples_per_channel);
        PlaybackTick {
            samples: tick.samples.to_vec(),
            talkers: tick.talkers.to_vec(),
            remote_rms: tick.remote_rms,
        }
    }

    pub fn active_talkers(&self) -> Vec<i32> {
        let mut talkers: Vec<i32> = self.talkers.keys().copied().collect();
        talkers.sort_unstable();
        talkers
    }

    pub fn talker_count(&self) -> usize {
        self.talkers.len()
    }
}

impl Default for PlaybackPipeline {
    fn default() -> Self {
        Self::new()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::codec::OpusEncoder;
    use crate::format::{FRAME_SAMPLES, FRAME_SAMPLES_PER_CHANNEL, MAX_PACKET_BYTES, MUSIC_CODEC};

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
        let mut talker = Talker::new(VOICE_CODEC, Instant::now()).unwrap();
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
        let mut voice_talker = Talker::new(VOICE_CODEC, t0).unwrap();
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
        let mut music_talker = Talker::new(MUSIC_CODEC, t0).unwrap();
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
        let mut switch_talker = Talker::new(VOICE_CODEC, t0).unwrap();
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
}
