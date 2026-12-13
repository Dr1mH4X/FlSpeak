//! 联合 VAD：降噪开启时结合神经局部信噪比（`lsnr`）与近场能量迟滞判定发言，
//! 降噪关闭或退化透传（`lsnr = None`）时自动退化为纯能量迟滞 VAD。

use crate::format::FRAME_MS;

/// 归一化平均振幅开麦阈值。
pub const DEFAULT_THRESHOLD: f32 = 0.012;
/// 说话结束后继续发送的尾音，避免最后一个音节被切掉。
pub const DEFAULT_HANGOVER_MS: u64 = 250;
/// 维持发言的能量迟滞比例（低于开麦门限，减少语尾弱辅音切碎）。
pub const ENERGY_HYSTERESIS_RATIO: f32 = 0.65;
/// 联合模式开麦所需最低局部信噪比（dB）。
pub const DEFAULT_LSNR_OPEN_DB: f32 = -3.0;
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
        let energy = frame.iter().map(|sample| sample.abs()).sum::<f32>() / frame.len() as f32;
        let open_energy = self.threshold;
        let close_energy = self.threshold * ENERGY_HYSTERESIS_RATIO;
        let in_speech = self.active || self.remaining > 0;
        let lsnr = meta.lsnr_db.filter(|v| v.is_finite());

        let detected = match lsnr {
            Some(lsnr_db) => {
                if in_speech {
                    energy >= close_energy && lsnr_db >= self.lsnr_hold_db
                } else {
                    energy >= open_energy && lsnr_db >= self.lsnr_open_db
                }
            }
            None => {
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

/// 兼容别名：保留旧符号供测试与上层引用。
pub type EnergyVad = HybridVad;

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
