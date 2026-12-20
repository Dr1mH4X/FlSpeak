//! 单说话人抖动缓冲、Opus 解码与 FEC/PLC/EOS 平滑过渡。

use std::collections::{BTreeMap, VecDeque};
use std::time::{Duration, Instant};

use crate::AudioError;
use crate::codec::OpusDecoder;
use crate::format::{FRAME_MS, FRAME_SAMPLES_PER_CHANNEL, MAX_OPUS_SAMPLES, MUSIC_CODEC};

use super::*;

/// 按音频流类型区分的抖动缓冲与追赶策略配置。
#[derive(Debug, Clone, Copy)]
pub(super) struct JitterProfile {
    pub(super) min_target_delay_ms: f64,
    pub(super) max_target_delay_ms: f64,
    pub(super) jitter_multiplier: f64,
    pub(super) catchup_slack_ms: u64,
    pub(super) catchup_sustained_ticks: u32,
    pub(super) force_catchup_ticks: u32,
    pub(super) catchup_cooldown_ticks: u32,
    pub(super) use_inband_fec: bool,
}

impl JitterProfile {
    pub(super) const VOICE: Self = Self {
        min_target_delay_ms: 40.0,
        max_target_delay_ms: 100.0,
        jitter_multiplier: 2.0,
        catchup_slack_ms: 60,
        catchup_sustained_ticks: 3,
        force_catchup_ticks: 6,
        catchup_cooldown_ticks: 4,
        use_inband_fec: true,
    };

    pub(super) const MUSIC: Self = Self {
        min_target_delay_ms: 60.0,
        max_target_delay_ms: 240.0,
        jitter_multiplier: 2.5,
        catchup_slack_ms: 120,
        catchup_sustained_ticks: 6,
        force_catchup_ticks: 15,
        catchup_cooldown_ticks: 8,
        use_inband_fec: false,
    };

    pub(super) fn for_codec(codec: i32) -> Self {
        match codec {
            MUSIC_CODEC => Self::MUSIC,
            _ => Self::VOICE,
        }
    }

    pub(super) fn catchup_slack(&self) -> Duration {
        Duration::from_millis(self.catchup_slack_ms)
    }
}

#[derive(Debug)]
pub(super) struct JitterFrame {
    received_at: Instant,
    is_end_of_stream: bool,
    data: Vec<u8>,
}

pub(super) struct Talker {
    pub(super) codec: i32,
    pub(super) profile: JitterProfile,
    pub(super) decoder: OpusDecoder,
    pub(super) reorder: BTreeMap<u16, JitterFrame>,
    pub(super) expected_seq: Option<u16>,
    pub(super) prebuffering: bool,
    pub(super) prebuffer_started_at: Instant,
    pub(super) end_of_stream_reached: bool,
    pub(super) pcm: VecDeque<f32>,
    pub(super) decode_buffer: Vec<f32>,
    pub(super) scratch_buffer: Vec<f32>,
    pub(super) last_packet_at: Instant,
    pub(super) last_transit: Option<(u16, Instant)>,
    pub(super) jitter_ms: f64,
    pub(super) target_delay_ms: f64,
    pub(super) plc_frames: u32,
    pub(super) plc_hold_frames: u32,
    pub(super) plc_gain: f32,
    pub(super) needs_fade_in: bool,
    pub(super) last_l: f32,
    pub(super) last_r: f32,
    pub(super) overload_streak: u32,
    pub(super) catchup_cooldown: u32,
    pub(super) dropped: u64,
    pub(super) fec_recovered: u64,
    pub(super) plc_generated: u64,
    pub(super) has_decoded: bool,
    pub(super) current_gain: f32,
}

impl Talker {
    pub(super) fn new(codec: i32, now: Instant, initial_gain: f32) -> Result<Self, AudioError> {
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
            current_gain: initial_gain.max(0.0),
        })
    }

    pub(super) fn target_delay(&self) -> Duration {
        Duration::from_secs_f64(
            self.target_delay_ms.clamp(
                self.profile.min_target_delay_ms,
                self.profile.max_target_delay_ms,
            ) / 1000.0,
        )
    }

    pub(super) fn max_expand_hold_frames(&self) -> u32 {
        ((self.target_delay_ms / FRAME_MS as f64).ceil() as u32).clamp(1, MAX_PLC_FRAMES)
    }

    pub(super) fn update_jitter(&mut self, seq: u16, received_at: Instant, advance_anchor: bool) {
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

    pub(super) fn resync_talkspurt(&mut self, frame: VoiceFrame, now: Instant) {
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

    pub(super) fn push(&mut self, frame: VoiceFrame, now: Instant) {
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

    pub(super) fn next_buffered_seq(&self, exp: u16) -> Option<u16> {
        self.reorder
            .keys()
            .copied()
            .filter(|&seq| (seq.wrapping_sub(exp) as i16) >= 0)
            .min_by_key(|&seq| seq.wrapping_sub(exp))
    }

    pub(super) fn audio_packet_count(&self) -> usize {
        self.reorder
            .values()
            .filter(|frame| !frame.is_end_of_stream)
            .count()
    }

    pub(super) fn has_end_of_stream(&self) -> bool {
        self.reorder.values().any(|frame| frame.is_end_of_stream)
    }

    pub(super) fn buffered_duration(&self) -> Duration {
        let packet_ms = self.audio_packet_count() as u64 * FRAME_MS;
        let pcm_frames = (self.pcm.len() / 2) as u64;
        let pcm_us = pcm_frames * 1_000_000 / 48_000;
        Duration::from_millis(packet_ms) + Duration::from_micros(pcm_us)
    }

    pub(super) fn apply_eos_fade(&mut self) {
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

    pub(super) fn consume_eos_if_ready(&mut self) -> bool {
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

    pub(super) fn try_catch_up(&mut self) -> Result<bool, AudioError> {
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

    pub(super) fn fill(&mut self, now: Instant, needed: usize) -> Result<(), AudioError> {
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

    pub(super) fn is_active(&self, now: Instant) -> bool {
        if self.end_of_stream_reached && self.pcm.is_empty() && self.reorder.is_empty() {
            return false;
        }
        now.saturating_duration_since(self.last_packet_at) < TALKER_TIMEOUT || !self.pcm.is_empty()
    }

    pub(super) fn is_done(&self, now: Instant) -> bool {
        !self.is_active(now) && self.pcm.is_empty()
    }

    pub(super) fn mix_into(&mut self, now: Instant, mix: &mut [f32]) {
        self.mix_into_scaled(now, mix, 1.0);
    }

    pub(super) fn mix_into_scaled(&mut self, now: Instant, mix: &mut [f32], target_gain: f32) {
        let target_gain = if target_gain.is_finite() {
            target_gain.max(0.0)
        } else {
            0.0
        };
        if self.pcm.is_empty() {
            self.current_gain = target_gain;
            if now.saturating_duration_since(self.last_packet_at) >= TALKER_TIMEOUT {
                self.reorder.clear();
            }
            return;
        }

        let start_gain = self.current_gain;
        let ramping = (target_gain - start_gain).abs() > 1e-6;
        let ramp_denom = MEMBER_GAIN_RAMP_FRAMES.max(1) as f32;

        let timed_out = now.saturating_duration_since(self.last_packet_at) >= TALKER_TIMEOUT;
        if timed_out {
            // 超时收尾做逐样本平滑淡出并清空余量。
            let fade_frames = (self.pcm.len() / 2).min(EOS_FADE_FRAMES);
            for i in 0..fade_frames {
                let ramp = if ramping {
                    ((i + 1) as f32 / ramp_denom).min(1.0)
                } else {
                    1.0
                };
                let member_gain = start_gain + (target_gain - start_gain) * ramp;
                let gain = ((fade_frames - 1 - i) as f32 / fade_frames as f32) * member_gain;
                let idx = i * 2;
                if idx + 1 < mix.len() {
                    mix[idx] += self.pcm[idx] * gain;
                    mix[idx + 1] += self.pcm[idx + 1] * gain;
                }
            }
            self.current_gain = target_gain;
            self.pcm.clear();
            self.reorder.clear();
            self.last_l = 0.0;
            self.last_r = 0.0;
            return;
        }

        let consumed = mix.len().min(self.pcm.len());
        let consumed_frames = consumed / 2;
        if ramping {
            for frame_idx in 0..consumed_frames {
                let alpha = ((frame_idx + 1) as f32 / ramp_denom).min(1.0);
                let gain = start_gain + (target_gain - start_gain) * alpha;
                let idx = frame_idx * 2;
                mix[idx] += self.pcm[idx] * gain;
                mix[idx + 1] += self.pcm[idx + 1] * gain;
            }
            let end_alpha = (consumed_frames as f32 / ramp_denom).min(1.0);
            self.current_gain = if end_alpha >= 1.0 {
                target_gain
            } else {
                start_gain + (target_gain - start_gain) * end_alpha
            };
        } else if target_gain > 0.0 {
            for (target, sample) in mix.iter_mut().zip(self.pcm.iter()) {
                *target += *sample * target_gain;
            }
            self.current_gain = target_gain;
        } else {
            self.current_gain = 0.0;
        }
        if consumed >= 2 {
            self.last_l = self.pcm[consumed - 2];
            self.last_r = self.pcm[consumed - 1];
        }
        self.pcm.drain(..consumed);
    }

    pub(super) fn drain_muted(&mut self, now: Instant, sample_count: usize) {
        if self.pcm.is_empty() {
            self.current_gain = 0.0;
            if now.saturating_duration_since(self.last_packet_at) >= TALKER_TIMEOUT {
                self.reorder.clear();
            }
            return;
        }
        if now.saturating_duration_since(self.last_packet_at) >= TALKER_TIMEOUT {
            self.pcm.clear();
            self.reorder.clear();
            self.last_l = 0.0;
            self.last_r = 0.0;
            self.current_gain = 0.0;
            return;
        }
        let consumed = sample_count.min(self.pcm.len());
        if consumed >= 2 {
            self.last_l = self.pcm[consumed - 2];
            self.last_r = self.pcm[consumed - 1];
        }
        self.pcm.drain(..consumed);
        self.current_gain = 0.0;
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

pub(super) fn mean_abs(samples: &[f32]) -> f32 {
    if samples.is_empty() {
        return 0.0;
    }
    samples.iter().map(|s| s.abs()).sum::<f32>() / samples.len() as f32
}
