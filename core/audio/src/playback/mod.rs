//! 播放侧流水线：基于 `seq` 的自适应抖动缓冲 + FEC/PLC 三层恢复 + 平滑过渡 + 10ms 混音。

mod talker;
#[cfg(test)]
mod tests;

use std::collections::{HashMap, HashSet};
use std::time::{Duration, Instant};

use crate::format::{FRAME_SAMPLES, MUSIC_CODEC, OPUS_STEREO, VOICE_CODEC};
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
