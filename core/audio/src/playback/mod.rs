//! 播放侧流水线：基于 `seq` 的自适应抖动缓冲 + FEC/PLC 三层恢复 + 平滑过渡 + 10ms 混音。

mod talker;
#[cfg(test)]
mod tests;

use std::collections::{HashMap, HashSet};
use std::sync::Arc;
use std::time::{Duration, Instant};

use crate::cues::CueGroup;
use crate::format::{FRAME_SAMPLES, MUSIC_CODEC, OPUS_STEREO, VOICE_CODEC};
use crate::member_audio::MemberAudioParams;
use crate::softclip::soft_clip;

#[cfg(test)]
use talker::JitterProfile;
use talker::Talker;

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
/// Per-member local gain ramp length (10 ms @ 48 kHz).
pub const MEMBER_GAIN_RAMP_FRAMES: usize = 480;
/// Short fadeout length applied when a cue is interrupted by the same group or concurrency cap (5 ms @ 48 kHz).
pub const CUE_INTERRUPT_FADE_FRAMES: usize = 240;
/// Soft maximum of simultaneous non-fading sound cues.
pub const MAX_CONCURRENT_CUES: usize = 4;
/// Hard slot capacity for active + fading cues to prevent unbounded growth.
const CUE_SLOT_CAPACITY: usize = 8;
/// Cold-start micro-silence warmup emitted before advancing a queued cue (30 ms @ 48 kHz).
pub const CUE_WARMUP_FRAMES: usize = 1_440;

struct ActiveCue {
    group: CueGroup,
    samples: Arc<[f32]>,
    cursor_frame: usize,
    gain: f32,
    bypass_deafen: bool,
    fade_remaining_frames: Option<usize>,
    fade_total_frames: usize,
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
    member_audio: HashMap<i32, MemberAudioParams>,
    active_cues: Vec<ActiveCue>,
    warmup_frames_remaining: usize,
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
    cue_buf: Vec<f32>,
    talkers_buf: Vec<i32>,
}

impl PlaybackPipeline {
    pub fn new() -> Self {
        Self {
            talkers: HashMap::new(),
            priority_speakers: HashSet::new(),
            member_audio: HashMap::new(),
            active_cues: Vec::with_capacity(CUE_SLOT_CAPACITY),
            warmup_frames_remaining: 0,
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
            cue_buf: Vec::new(),
            talkers_buf: Vec::new(),
        }
    }

    /// Replaces the resolved per-client local volume/mute map, ignoring loopback and defaults.
    pub fn set_member_audio(
        &mut self,
        overrides: impl IntoIterator<Item = (i32, MemberAudioParams)>,
    ) {
        self.member_audio.clear();
        for (client_id, params) in overrides {
            if client_id == LOOPBACK_CLIENT_ID || params.is_default() {
                continue;
            }
            self.member_audio.insert(client_id, params);
        }
    }

    /// Primes a cold-start micro-silence warmup before advancing queued cues.
    pub fn prime_cue_warmup(&mut self) {
        self.warmup_frames_remaining = CUE_WARMUP_FRAMES;
    }

    pub fn has_active_cues(&self) -> bool {
        !self.active_cues.is_empty()
    }

    pub fn has_bypass_deafen_cues(&self) -> bool {
        self.active_cues.iter().any(|cue| cue.bypass_deafen)
    }

    /// Enqueues a pre-decoded 48 kHz stereo cue with same-group fade interruption and concurrency cap.
    pub fn enqueue_cue(
        &mut self,
        group: CueGroup,
        samples: Arc<[f32]>,
        gain: f32,
        bypass_deafen: bool,
    ) {
        if samples.len() < 2 || !gain.is_finite() || gain <= 0.0 {
            return;
        }
        if self.deafened && !bypass_deafen {
            return;
        }
        for existing in &mut self.active_cues {
            if existing.group == group && existing.fade_remaining_frames.is_none() {
                existing.fade_total_frames = CUE_INTERRUPT_FADE_FRAMES;
                existing.fade_remaining_frames = Some(CUE_INTERRUPT_FADE_FRAMES);
            }
        }
        while self
            .active_cues
            .iter()
            .filter(|cue| cue.fade_remaining_frames.is_none())
            .count()
            >= MAX_CONCURRENT_CUES
        {
            if let Some(oldest) = self
                .active_cues
                .iter_mut()
                .find(|cue| cue.fade_remaining_frames.is_none())
            {
                oldest.fade_total_frames = CUE_INTERRUPT_FADE_FRAMES;
                oldest.fade_remaining_frames = Some(CUE_INTERRUPT_FADE_FRAMES);
            } else {
                break;
            }
        }
        while self.active_cues.len() >= CUE_SLOT_CAPACITY {
            if let Some(evict_idx) = self
                .active_cues
                .iter()
                .position(|cue| cue.fade_remaining_frames.is_some())
            {
                self.active_cues.remove(evict_idx);
            } else {
                self.active_cues.remove(0);
            }
        }
        self.active_cues.push(ActiveCue {
            group,
            samples,
            cursor_frame: 0,
            gain: gain.clamp(0.0, 1.0),
            bypass_deafen,
            fade_remaining_frames: None,
            fade_total_frames: CUE_INTERRUPT_FADE_FRAMES,
        });
    }

    /// Clears remote talkers (and loopback) while allowing in-flight cues to finish.
    pub fn clear_talkers(&mut self) {
        self.talkers.clear();
        self.duck_gain = 1.0;
        self.duck_hold_frames = 0;
        self.talkers_buf.clear();
    }

    /// Drops all active sound cues and cancels any pending warmup silence.
    pub fn clear_cues(&mut self) {
        self.active_cues.clear();
        self.warmup_frames_remaining = 0;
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

    /// 扬声器静音清空远端说话人与非绕过提示音；回环流与 `bypass_deafen` 提示音不受影响。
    pub fn set_deafened(&mut self, deafened: bool) {
        self.deafened = deafened;
        if deafened {
            self.talkers
                .retain(|client_id, _| *client_id == LOOPBACK_CLIENT_ID);
            self.active_cues.retain(|cue| cue.bypass_deafen);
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

    /// 管线中的所有远端说话人、回环流、提示音与预热静音是否均已排空。
    pub fn is_idle(&self) -> bool {
        self.talkers.is_empty() && self.active_cues.is_empty() && self.warmup_frames_remaining == 0
    }

    pub fn restart(&mut self) {
        self.talkers.clear();
        self.active_cues.clear();
        self.warmup_frames_remaining = 0;
        self.dropped = 0;
        self.duck_gain = 1.0;
        self.duck_hold_frames = 0;
        self.mix_buf.clear();
        self.priority_buf.clear();
        self.normal_buf.clear();
        self.loopback_buf.clear();
        self.cue_buf.clear();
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
            let initial_gain = if client_id == LOOPBACK_CLIENT_ID {
                1.0
            } else {
                self.member_audio
                    .get(&client_id)
                    .map_or(1.0, |params| params.effective_gain())
            };
            match Talker::new(frame.codec, now, initial_gain) {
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
            let params = self
                .member_audio
                .get(client_id)
                .copied()
                .unwrap_or_default();
            if params.muted {
                if talker.current_gain > 1e-6 {
                    if !has_normal_mix {
                        self.normal_buf.resize(sample_count, 0.0);
                        self.normal_buf.fill(0.0);
                        has_normal_mix = true;
                    }
                    talker.mix_into_scaled(now, &mut self.normal_buf, 0.0);
                } else {
                    talker.drain_muted(now, sample_count);
                }
                continue;
            }
            let target_gain = params.effective_gain();
            if self.priority_speakers.contains(client_id) {
                if !has_priority_mix {
                    self.priority_buf.resize(sample_count, 0.0);
                    self.priority_buf.fill(0.0);
                    has_priority_mix = true;
                }
                talker.mix_into_scaled(now, &mut self.priority_buf, target_gain);
            } else {
                if !has_normal_mix {
                    self.normal_buf.resize(sample_count, 0.0);
                    self.normal_buf.fill(0.0);
                    has_normal_mix = true;
                }
                talker.mix_into_scaled(now, &mut self.normal_buf, target_gain);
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

        let (remote_rms, mut has_audio) = if !has_loopback {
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

        let cue_start_frame = if self.warmup_frames_remaining > 0 {
            let skip = samples_per_channel.min(self.warmup_frames_remaining);
            self.warmup_frames_remaining -= skip;
            skip
        } else {
            0
        };
        if cue_start_frame < samples_per_channel && !self.active_cues.is_empty() {
            self.cue_buf.resize(sample_count, 0.0);
            self.cue_buf.fill(0.0);
            let mut mixed_cue = false;
            for cue in &mut self.active_cues {
                if self.deafened && !cue.bypass_deafen {
                    continue;
                }
                let cue_total_frames = cue.samples.len() / 2;
                let mut frame_idx = cue_start_frame;
                while frame_idx < samples_per_channel && cue.cursor_frame < cue_total_frames {
                    let fade = match cue.fade_remaining_frames {
                        Some(0) => break,
                        Some(ref mut rem) => {
                            let scale = *rem as f32 / cue.fade_total_frames.max(1) as f32;
                            *rem -= 1;
                            scale
                        }
                        None => 1.0,
                    };
                    let gain = cue.gain * fade;
                    let src_idx = cue.cursor_frame * 2;
                    let dst_idx = frame_idx * 2;
                    self.cue_buf[dst_idx] += cue.samples[src_idx] * gain;
                    self.cue_buf[dst_idx + 1] += cue.samples[src_idx + 1] * gain;
                    cue.cursor_frame += 1;
                    frame_idx += 1;
                    mixed_cue = true;
                }
            }
            self.active_cues.retain(|cue| {
                if self.deafened && !cue.bypass_deafen {
                    return false;
                }
                cue.cursor_frame * 2 < cue.samples.len() && cue.fade_remaining_frames != Some(0)
            });
            if mixed_cue {
                for (target, &cue_sample) in self.mix_buf.iter_mut().zip(self.cue_buf.iter()) {
                    if cue_sample != 0.0 {
                        let clipped = soft_clip(*target + cue_sample);
                        *target = clipped;
                        if clipped != 0.0 {
                            has_audio = true;
                        }
                    }
                }
            }
        }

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
