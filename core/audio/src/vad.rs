//! 联合 VAD：降噪开启时结合神经局部信噪比（`lsnr`）与 10 ms 子帧最大 RMS 近场能量迟滞判定发言，
//! 降噪关闭或退化透传（`lsnr = None`）时自动退化为经典 20 ms 平均绝对振幅迟滞 VAD。

use crate::format::FRAME_MS;

/// 归一化默认开麦能量门限。
pub const DEFAULT_THRESHOLD: f32 = 0.012;
/// 说话结束后继续发送的尾音，避免最后一个音节被切掉。
pub const DEFAULT_HANGOVER_MS: u64 = 250;
/// 维持发言的能量迟滞比例（低于开麦门限，减少语尾弱辅音切碎）。
pub const ENERGY_HYSTERESIS_RATIO: f32 = 0.65;
/// 联合模式开麦所需最低局部信噪比（dB）：高于实测机械键盘脉冲尖峰（约 -5 ~ -0.9 dB）并允许首音节（>= +2.9 dB）立即触发。
pub const DEFAULT_LSNR_OPEN_DB: f32 = 0.0;
/// 联合模式维持发言所需最低局部信噪比（dB）。
pub const DEFAULT_LSNR_HOLD_DB: f32 = -7.0;

/// 随 20 ms 音频帧在固定槽位间传递的轻量元数据。
#[derive(Debug, Clone, Copy, Default, PartialEq)]
pub struct FrameMeta {
    /// 20 ms 帧内两个 10 ms 子帧有效 `lsnr` 的最大值（dB）；降噪旁路或透传时为 `None`。
    pub lsnr_db: Option<f32>,
}

impl FrameMeta {
    /// 合并两个 10 ms 子帧的局部信噪比：只要存在有限值即取较大者，否则为 `None`。
    pub fn from_subframe_lsnrs(first: Option<f32>, second: Option<f32>) -> Self {
        let a = first.filter(|v| v.is_finite());
        let b = second.filter(|v| v.is_finite());
        let lsnr_db = match (a, b) {
            (Some(x), Some(y)) => Some(x.max(y)),
            (Some(x), None) | (None, Some(x)) => Some(x),
            (None, None) => None,
        };
        Self { lsnr_db }
    }
}

pub trait Vad {
    /// 结合本帧 PCM 与随帧元数据判断这一帧是否应发送。
    fn is_speech(&mut self, frame: &[f32], meta: FrameMeta) -> bool;
    /// 当前帧是否为 VAD 挂断保留期（hangover）的最后一帧。
    fn is_last_hangover_frame(&self) -> bool {
        false
    }
    fn reset(&mut self);
}

fn mean_abs_energy(frame: &[f32]) -> f32 {
    frame.iter().map(|sample| sample.abs()).sum::<f32>() / frame.len() as f32
}

fn rms_energy(slice: &[f32]) -> f32 {
    if slice.is_empty() {
        return 0.0;
    }
    (slice.iter().map(|s| s * s).sum::<f32>() / slice.len() as f32).sqrt()
}

/// 取 20 ms 帧内两个 10 ms 半帧 RMS 的较大值，防止落在后半帧的起音辅音与高波峰因数音节被整帧均值稀释。
fn subframe_max_rms_energy(frame: &[f32]) -> f32 {
    let mid = frame.len() / 2;
    if mid == 0 {
        return rms_energy(frame);
    }
    rms_energy(&frame[..mid]).max(rms_energy(&frame[mid..]))
}

/// 神经 `lsnr` + 近场能量迟滞联合 VAD。
pub struct HybridVad {
    threshold: f32,
    hangover_frames: u32,
    lsnr_open_db: f32,
    lsnr_hold_db: f32,
    active: bool,
    remaining: u32,
    last_hangover_frame: bool,
}

impl HybridVad {
    pub fn new(threshold: f32, hangover_ms: u64) -> Self {
        Self::with_frames(threshold, (hangover_ms / FRAME_MS).max(1) as usize)
    }

    pub fn with_frames(threshold: f32, hangover_frames: usize) -> Self {
        Self {
            threshold: threshold.max(0.0),
            hangover_frames: u32::try_from(hangover_frames).unwrap_or(u32::MAX),
            lsnr_open_db: DEFAULT_LSNR_OPEN_DB,
            lsnr_hold_db: DEFAULT_LSNR_HOLD_DB,
            active: false,
            remaining: 0,
            last_hangover_frame: false,
        }
    }

    pub fn threshold(&self) -> f32 {
        self.threshold
    }

    pub fn hangover_frames(&self) -> u32 {
        self.hangover_frames
    }
}

impl Default for HybridVad {
    fn default() -> Self {
        Self::new(DEFAULT_THRESHOLD, DEFAULT_HANGOVER_MS)
    }
}

impl Vad for HybridVad {
    fn is_speech(&mut self, frame: &[f32], meta: FrameMeta) -> bool {
        if frame.is_empty() {
            self.last_hangover_frame = false;
            return false;
        }
        let open_energy = self.threshold;
        let close_energy = self.threshold * ENERGY_HYSTERESIS_RATIO;
        let in_speech = self.active || self.remaining > 0;
        let lsnr = meta.lsnr_db.filter(|v| v.is_finite());

        // 仅在 DF3 有效提供 `lsnr` 时启用 10 ms 子帧最大 RMS（已滤除稳态底噪并用 `lsnr` 拦非人声冲击）；
        // 降噪关闭或透传退化（`lsnr = None`）保留经典 20 ms L1 均值，避免默认 0.015 门限对环境底噪过灵敏。
        let detected = match lsnr {
            Some(lsnr_db) => {
                let energy = subframe_max_rms_energy(frame);
                if in_speech {
                    energy >= close_energy && lsnr_db >= self.lsnr_hold_db
                } else {
                    energy >= open_energy && lsnr_db >= self.lsnr_open_db
                }
            }
            None => {
                let energy = mean_abs_energy(frame);
                if in_speech {
                    energy >= close_energy
                } else {
                    energy >= open_energy
                }
            }
        };

        if detected {
            self.active = true;
            self.remaining = self.hangover_frames;
            self.last_hangover_frame = false;
            true
        } else if self.remaining > 0 {
            self.remaining -= 1;
            self.last_hangover_frame = self.remaining == 0;
            if self.remaining == 0 {
                self.active = false;
            }
            true
        } else {
            self.active = false;
            self.last_hangover_frame = false;
            false
        }
    }

    fn is_last_hangover_frame(&self) -> bool {
        self.last_hangover_frame
    }

    fn reset(&mut self) {
        self.active = false;
        self.remaining = 0;
        self.last_hangover_frame = false;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn loud() -> Vec<f32> {
        vec![0.2; 960]
    }

    fn quiet() -> Vec<f32> {
        vec![0.0; 960]
    }

    #[test]
    fn detects_loud_frames_and_hangs_over_when_lsnr_absent() {
        let mut vad = HybridVad::new(0.01, 40); // 2 帧尾音
        let none = FrameMeta::default();
        assert!(vad.is_speech(&loud(), none));
        assert!(!vad.is_last_hangover_frame());
        assert!(vad.is_speech(&quiet(), none));
        assert!(!vad.is_last_hangover_frame());
        assert!(vad.is_speech(&quiet(), none));
        assert!(vad.is_last_hangover_frame());
        assert!(!vad.is_speech(&quiet(), none));
        assert!(!vad.is_last_hangover_frame());
    }

    #[test]
    fn blocks_high_energy_non_speech_and_low_energy_distant_speech() {
        let mut vad = HybridVad::new(0.015, 40);

        // 1. 高能量但低 lsnr（机械键盘敲击/敲桌残余）不得开麦。
        assert!(!vad.is_speech(
            &loud(),
            FrameMeta {
                lsnr_db: Some(-10.0)
            }
        ));

        // 2. 高 lsnr 但低能量（远场低音量室友/电视人声）被近场能量门限拦下。
        let distant_voice = vec![0.008; 960];
        assert!(!vad.is_speech(
            &distant_voice,
            FrameMeta {
                lsnr_db: Some(15.0)
            }
        ));

        // 3. 近场真实人声（高能量 + 高 lsnr）立即开麦，随后在迟滞区间维持发言。
        assert!(vad.is_speech(
            &loud(),
            FrameMeta {
                lsnr_db: Some(12.0)
            }
        ));
        let soft_tail = vec![0.011; 960]; // 介于 0.015*0.65=0.00975 与 0.015 之间
        assert!(vad.is_speech(
            &soft_tail,
            FrameMeta {
                lsnr_db: Some(-5.0)
            }
        ));
        assert!(!vad.is_last_hangover_frame());
    }

    #[test]
    fn hybrid_catches_second_half_soft_onset_while_off_mode_avoids_noise_false_trigger() {
        // 1. 联合模式：前 10 ms 静默、后 10 ms 为 400 Hz 起音（整帧 L1 均值约 0.008 < 0.015，
        //    但后半 10 ms RMS 约 0.0177 >= 0.015），联合模式应立即开麦不吞首字。
        let mut hybrid = HybridVad::new(0.015, 40);
        let mut half_onset = vec![0.0_f32; 960];
        for (i, sample) in half_onset[480..].iter_mut().enumerate() {
            *sample = (std::f32::consts::TAU * 400.0 * i as f32 / 48_000.0).sin() * 0.025;
        }
        assert!(mean_abs_energy(&half_onset) < 0.015);
        assert!(subframe_max_rms_energy(&half_onset) >= 0.015);
        assert!(hybrid.is_speech(&half_onset, FrameMeta { lsnr_db: Some(6.0) }));

        // 2. 降噪关闭（lsnr = None）：中等宽带环境噪（amp = 0.025）10 ms RMS 可触及 0.0152，
        //    退化回 20 ms L1 均值后保持约 0.0125 < 0.015，不因改造而变过灵敏误开麦。
        let mut off_vad = HybridVad::new(0.015, 40);
        let mut seed = 0x9988_7766u32;
        for _ in 0..50 {
            let noise: Vec<f32> = (0..960)
                .map(|_| {
                    seed ^= seed << 13;
                    seed ^= seed >> 17;
                    seed ^= seed << 5;
                    ((seed as i16) as f32 / 32768.0) * 0.025
                })
                .collect();
            assert!(
                !off_vad.is_speech(&noise, FrameMeta::default()),
                "noise suppression off (lsnr=None) must stay calm under 0.025 broadband noise"
            );
        }
    }

    #[test]
    fn frame_meta_picks_max_finite_subframe_lsnr() {
        assert_eq!(
            FrameMeta::from_subframe_lsnrs(Some(-12.0), Some(4.5)).lsnr_db,
            Some(4.5)
        );
        assert_eq!(
            FrameMeta::from_subframe_lsnrs(Some(2.0), None).lsnr_db,
            Some(2.0)
        );
        assert_eq!(
            FrameMeta::from_subframe_lsnrs(Some(f32::NAN), Some(-8.0)).lsnr_db,
            Some(-8.0)
        );
        assert_eq!(FrameMeta::from_subframe_lsnrs(None, None).lsnr_db, None);
    }

    #[test]
    fn resets_cleanly() {
        let mut vad = HybridVad::new(0.01, 100);
        assert!(vad.is_speech(&loud(), FrameMeta::default()));
        vad.reset();
        assert!(!vad.is_speech(&quiet(), FrameMeta::default()));
    }

    #[test]
    fn empty_frame_is_not_speech() {
        let mut vad = HybridVad::default();
        assert!(!vad.is_speech(&[], FrameMeta::default()));
    }
}
