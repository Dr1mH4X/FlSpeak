//! 麦克风前端调理：正向增益下的次声波去直流、逐样本增益平滑与高余量双声道联动峰值限幅。

/// 允许调节的最小麦克风增益（dB）。
pub const MIN_MIC_GAIN_DB: i32 = -20;
/// 允许调节的最大麦克风增益（dB）。
pub const MAX_MIC_GAIN_DB: i32 = 20;
/// 原声基准增益（dB）。
pub const DEFAULT_MIC_GAIN_DB: i32 = 0;

/// 峰值限幅起控阈值：约 -1.5 dBFS（`10^(-1.5 / 20)`），此阈值以下保持 1:1 线性无损。
pub const LIMITER_THRESHOLD: f32 = 0.841_395_14;
/// 编码前末端软饱和拐点（约 -0.72 dBFS），吸收降噪重建或瞬态插值微弱超调。
pub const SOFT_CEILING_KNEE: f32 = 0.92;

/// 48 kHz 下约 18 Hz 一阶低通直流估计极点：`exp(-2π * 18 / 48000)`。
const DC_LP_POLE: f32 = 0.997_646_6;
/// 48 kHz 下约 50 ms 限幅指数释放系数：`exp(-1 / (0.050 * 48000))`。
const LIMITER_RELEASE_COEFF: f32 = 0.999_583_4;
const DENORMAL_EPSILON: f32 = 1e-12;
const MAX_INLINE_CHANNELS: usize = 2;

pub fn clamp_mic_gain_db(gain_db: i32) -> i32 {
    gain_db.clamp(MIN_MIC_GAIN_DB, MAX_MIC_GAIN_DB)
}

pub fn db_to_linear(gain_db: i32) -> f32 {
    let clamped = clamp_mic_gain_db(gain_db);
    if clamped == 0 {
        1.0
    } else {
        10.0_f32.powf(clamped as f32 / 20.0)
    }
}

/// 将单通道峰值按高拐点 `tanh` 软饱和到 `[-1.0, 1.0]`。
#[inline]
pub fn soft_ceiling_sample(sample: f32) -> f32 {
    if !sample.is_finite() {
        return 0.0;
    }
    let magnitude = sample.abs();
    if magnitude <= SOFT_CEILING_KNEE {
        return sample;
    }
    let span = 1.0 - SOFT_CEILING_KNEE;
    let compressed = SOFT_CEILING_KNEE + span * ((magnitude - SOFT_CEILING_KNEE) / span).tanh();
    compressed.min(1.0).copysign(sample)
}

/// 按声道联动施加末端软饱和封顶，保持立体声左右幅值比例不变。
pub fn soft_ceiling_frame(samples: &mut [f32], channels: u16) {
    let ch = (channels as usize).max(1);
    for frame in samples.chunks_exact_mut(ch) {
        let mut peak = 0.0_f32;
        for sample in frame.iter_mut() {
            if !sample.is_finite() {
                *sample = 0.0;
            }
            peak = peak.max(sample.abs());
        }
        if peak > SOFT_CEILING_KNEE {
            let scale = soft_ceiling_sample(peak) / peak;
            for sample in frame.iter_mut() {
                *sample = (*sample * scale).clamp(-1.0, 1.0);
            }
        }
    }
}

/// 采集侧增益与限幅调理器（Slot 3 & 4）：在降噪与停顿软噪声门下游、联合 VAD 上游
/// 执行正向去直流、逐样本平滑增益与双声道联动峰值限幅；`Codec 5` 下同样生效。
#[derive(Debug, Clone)]
pub struct MicConditioner {
    target_gain_db: i32,
    target_gain: f32,
    current_gain: f32,
    limiter_gain: f32,
    dc_estimate: [f32; MAX_INLINE_CHANNELS],
    primed: bool,
}

impl Default for MicConditioner {
    fn default() -> Self {
        Self::new()
    }
}

impl MicConditioner {
    pub fn new() -> Self {
        Self {
            target_gain_db: DEFAULT_MIC_GAIN_DB,
            target_gain: 1.0,
            current_gain: 1.0,
            limiter_gain: 1.0,
            dc_estimate: [0.0; MAX_INLINE_CHANNELS],
            primed: false,
        }
    }

    pub fn gain_db(&self) -> i32 {
        self.target_gain_db
    }

    pub fn set_gain_db(&mut self, gain_db: i32) {
        let next_db = clamp_mic_gain_db(gain_db);
        if self.target_gain_db == next_db {
            return;
        }
        self.target_gain_db = next_db;
        self.target_gain = db_to_linear(next_db);
        if !self.primed {
            self.current_gain = self.target_gain;
        }
    }

    /// 重置滤波器与限幅包络状态，保留用户设定的目标增益。
    pub fn reset(&mut self) {
        self.current_gain = self.target_gain;
        self.limiter_gain = 1.0;
        self.dc_estimate = [0.0; MAX_INLINE_CHANNELS];
        self.primed = false;
    }

    /// 统一槽位入口：接收随帧元数据（保留供后续保守 AGC 读取 `lsnr` 冻结停顿增益）。
    pub fn process_with_meta(
        &mut self,
        samples: &mut [f32],
        channels: u16,
        _meta: crate::vad::FrameMeta,
    ) {
        self.process(samples, channels);
    }

    pub fn process(&mut self, samples: &mut [f32], channels: u16) {
        let ch = (channels as usize).max(1);
        let total_frames = samples.len() / ch;
        if total_frames == 0 {
            return;
        }

        if !self.primed {
            self.current_gain = self.target_gain;
            let tracked = ch.min(MAX_INLINE_CHANNELS);
            for c in 0..tracked {
                let mut sum = 0.0_f32;
                for f in 0..total_frames {
                    let s = samples[f * ch + c];
                    if s.is_finite() {
                        sum += s;
                    }
                }
                self.dc_estimate[c] = sum / total_frames as f32;
            }
            self.primed = true;
        }

        let start_gain = self.current_gain;
        let end_gain = self.target_gain;
        let ramping = (end_gain - start_gain).abs() > 1e-7;
        let gain_step = if ramping {
            (end_gain - start_gain) / total_frames as f32
        } else {
            0.0
        };

        for (frame_idx, frame) in samples.chunks_exact_mut(ch).enumerate() {
            let gain = if ramping {
                start_gain + gain_step * (frame_idx + 1) as f32
            } else {
                end_gain
            };
            // `gain <= 1.0` 时 `dc_weight == 0.0` 保持零相位精确直通；正向放大时平滑接入去直流（+6 dB 起完全剥离直流），使直流增益恒不超过 1.0。
            let dc_weight = (gain - 1.0).clamp(0.0, 1.0);

            let mut peak = 0.0_f32;
            for (c, sample) in frame.iter_mut().enumerate() {
                let raw = if sample.is_finite() { *sample } else { 0.0 };
                let dc = if c < MAX_INLINE_CHANNELS {
                    let next_dc = DC_LP_POLE * self.dc_estimate[c] + (1.0 - DC_LP_POLE) * raw;
                    let flushed = if next_dc.abs() < DENORMAL_EPSILON {
                        0.0
                    } else {
                        next_dc
                    };
                    self.dc_estimate[c] = flushed;
                    flushed
                } else {
                    0.0
                };
                let amplified = gain * (raw - dc_weight * dc);
                *sample = amplified;
                peak = peak.max(amplified.abs());
            }

            let desired_limiter = if peak > LIMITER_THRESHOLD {
                LIMITER_THRESHOLD / peak
            } else {
                1.0
            };
            if desired_limiter < self.limiter_gain {
                self.limiter_gain = desired_limiter;
            } else {
                let released = 1.0 - (1.0 - self.limiter_gain) * LIMITER_RELEASE_COEFF;
                self.limiter_gain = desired_limiter.min(released);
                if 1.0 - self.limiter_gain < 1e-6 {
                    self.limiter_gain = 1.0;
                }
            }

            if self.limiter_gain < 1.0 {
                let lg = self.limiter_gain;
                for sample in frame.iter_mut() {
                    *sample *= lg;
                }
            }
        }

        self.current_gain = end_gain;
        soft_ceiling_frame(samples, channels);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::f32::consts::TAU;

    fn sine_mono(freq_hz: f32, amplitude: f32, frames: usize) -> Vec<f32> {
        (0..frames)
            .map(|i| (TAU * freq_hz * i as f32 / 48_000.0).sin() * amplitude)
            .collect()
    }

    #[test]
    fn unity_gain_below_threshold_is_bit_exact() {
        let mut cond = MicConditioner::new();
        let original = sine_mono(440.0, 0.75, 960);
        let mut buf = original.clone();
        cond.process(&mut buf, 1);
        assert_eq!(buf, original);
    }

    #[test]
    fn db_clamping_and_linear_scaling_match_expectations() {
        assert_eq!(clamp_mic_gain_db(-35), MIN_MIC_GAIN_DB);
        assert_eq!(clamp_mic_gain_db(42), MAX_MIC_GAIN_DB);
        assert_eq!(db_to_linear(0), 1.0);
        assert!((db_to_linear(20) - 10.0).abs() < 1e-5);
        assert!((db_to_linear(-20) - 0.1).abs() < 1e-5);
    }

    #[test]
    fn gain_changes_ramp_smoothly_without_step_discontinuity() {
        let mut cond = MicConditioner::new();
        let alternating: Vec<f32> = (0..960)
            .map(|i| if i % 2 == 0 { 0.08 } else { -0.08 })
            .collect();
        let mut first = alternating.clone();
        cond.process(&mut first, 1);

        cond.set_gain_db(12);
        let mut ramped = alternating;
        cond.process(&mut ramped, 1);

        // 首样本幅值接近原 0 dB，末样本幅值到达 +12 dB 目标，且包络逐样本线性步进无跳变。
        let target = 0.08 * db_to_linear(12);
        assert!((ramped[0].abs() - 0.08).abs() < 0.01, "first={}", ramped[0]);
        assert!(
            (ramped[959].abs() - target).abs() < 0.01,
            "last={}",
            ramped[959]
        );
        for pair in ramped.windows(2) {
            assert!(
                (pair[1].abs() - pair[0].abs()).abs() < 0.002,
                "envelope jump between {} and {}",
                pair[0],
                pair[1]
            );
        }
    }

    #[test]
    fn positive_boost_strips_dc_bias_while_amplifying_voice_band() {
        let mut cond = MicConditioner::new();
        cond.set_gain_db(20);

        // 纯硬件直流偏置 0.02（未放大时接近 VAD 门限，若被放大 10 倍将达 0.20 误触发常亮）。
        let mut dc_only = vec![0.02_f32; 960];
        cond.process(&mut dc_only, 1);
        let dc_energy = dc_only.iter().map(|s| s.abs()).sum::<f32>() / dc_only.len() as f32;
        assert!(
            dc_energy < 1e-4,
            "+20 dB must strip steady DC bias instead of amplifying it: energy={dc_energy}"
        );

        // 叠加微弱 300 Hz 人声（幅值 0.02）+ 直流偏置 0.02：人声应被正常放大约 10 倍至 ~0.20。
        cond.reset();
        let mut voice_with_dc: Vec<f32> = sine_mono(300.0, 0.02, 960)
            .into_iter()
            .map(|s| s + 0.02)
            .collect();
        cond.process(&mut voice_with_dc, 1);
        let peak = voice_with_dc
            .iter()
            .fold(0.0_f32, |acc, s| acc.max(s.abs()));
        assert!(
            (0.18..0.22).contains(&peak),
            "expected ~0.20 peak, got {peak}"
        );
    }

    #[test]
    fn limiter_prevents_clipping_and_preserves_stereo_balance() {
        let mut cond = MicConditioner::new();
        cond.set_gain_db(20);

        // 左声道幅值始终是右声道 2 倍：即使在 +20 dB 重度过载限幅下，左右比值仍须保持 2:1。
        let mut stereo = Vec::with_capacity(960 * 2);
        for i in 0..960 {
            let wave = (TAU * 250.0 * i as f32 / 48_000.0).sin();
            stereo.push(wave * 0.40);
            stereo.push(wave * 0.20);
        }
        cond.process(&mut stereo, 2);

        for &[l, r] in stereo.as_chunks::<2>().0 {
            assert!(l.abs() <= 1.0 && r.abs() <= 1.0, "out of bounds: {l}, {r}");
            assert!(
                l.abs() <= LIMITER_THRESHOLD + 1e-4,
                "limiter exceeded threshold: {l}"
            );
            if r.abs() > 1e-4 {
                let ratio = l / r;
                assert!(
                    (ratio - 2.0).abs() < 1e-4,
                    "stereo balance drifted: L={l}, R={r}, ratio={ratio}"
                );
            }
        }
    }
}
