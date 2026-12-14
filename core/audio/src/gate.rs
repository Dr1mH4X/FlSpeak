//! 停顿软噪声门：按 10 ms 子帧 `lsnr` 驱动，采用快速平滑起音、200 ms 保持与平滑释放，
//! 将非人声停顿衰减至约 `-26 dB` 而非硬切零，减少吞尾音与抽吸感，同时防止后置高增益放大底噪。

/// 停顿衰减底噪深度（dB），位于 -24 ~ -30 dB 舒适区间。
pub const GATE_FLOOR_DB: f32 = -26.0;
/// `-26 dB` 对应的线性增益（`10^(-26 / 20)`）。
pub const GATE_FLOOR_GAIN: f32 = 0.050_118_723;
/// 开门 `lsnr` 阈值（dB）：高于纯噪稳态上限（约 -12.7 dB）并避开微弱瞬态，同时借助 `lsnr` 领先合成输出 10 ms 提前开门不压首音节。
pub const GATE_OPEN_LSNR_DB: f32 = -7.5;
/// 维持开门的迟滞 `lsnr` 阈值（dB）。
pub const GATE_CLOSE_LSNR_DB: f32 = -10.5;
/// 语音结束后的保持子帧数（20 × 10 ms = 200 ms，位于 150 ~ 250 ms 区间）。
pub const GATE_HOLD_SUBFRAMES: usize = 20;
/// 起音时间常数（ms）：2 ms 快速平滑拉起（10 ms 内达 99.3%），不衰减开口清辅音。
pub const GATE_ATTACK_MS: f32 = 2.0;
/// 释放时间常数（ms）：平滑滑落至 `-26 dB`，避免死寂抽吸感。
pub const GATE_RELEASE_MS: f32 = 80.0;

const SAMPLE_RATE_HZ: f32 = 48_000.0;

/// 基于 `lsnr` 的停顿软噪声门（作用于 48 kHz 单声道 10 ms 子帧）。
#[derive(Debug, Clone)]
pub struct SoftNoiseGate {
    floor_gain: f32,
    open_lsnr_db: f32,
    close_lsnr_db: f32,
    hold_subframes: usize,
    attack_coeff: f32,
    release_coeff: f32,
    gate_open: bool,
    hold_remaining: usize,
    current_gain: f32,
}

impl Default for SoftNoiseGate {
    fn default() -> Self {
        Self::new()
    }
}

impl SoftNoiseGate {
    pub fn new() -> Self {
        Self {
            floor_gain: GATE_FLOOR_GAIN,
            open_lsnr_db: GATE_OPEN_LSNR_DB,
            close_lsnr_db: GATE_CLOSE_LSNR_DB,
            hold_subframes: GATE_HOLD_SUBFRAMES,
            attack_coeff: (-1.0 / (GATE_ATTACK_MS * 0.001 * SAMPLE_RATE_HZ)).exp(),
            release_coeff: (-1.0 / (GATE_RELEASE_MS * 0.001 * SAMPLE_RATE_HZ)).exp(),
            gate_open: false,
            hold_remaining: 0,
            current_gain: 1.0,
        }
    }

    pub fn current_gain(&self) -> f32 {
        self.current_gain
    }

    pub fn is_open(&self) -> bool {
        self.gate_open
    }

    pub fn reset(&mut self) {
        self.gate_open = false;
        self.hold_remaining = 0;
        self.current_gain = 1.0;
    }

    /// 处理一个 10 ms 子帧。`lsnr_db` 为 `None`（降噪关闭/预热/透传）时平滑回到 1.0 直通。
    pub fn process_subframe(&mut self, samples: &mut [f32], lsnr_db: Option<f32>) {
        let Some(lsnr) = lsnr_db.filter(|v| v.is_finite()) else {
            self.gate_open = false;
            self.hold_remaining = 0;
            if (1.0 - self.current_gain).abs() < 1e-5 {
                self.current_gain = 1.0;
                return;
            }
            self.ramp_samples(samples, 1.0);
            if (1.0 - self.current_gain).abs() < 1e-4 {
                self.current_gain = 1.0;
            }
            return;
        };

        let active_speech =
            lsnr >= self.open_lsnr_db || (self.gate_open && lsnr >= self.close_lsnr_db);
        if active_speech {
            self.gate_open = true;
            self.hold_remaining = self.hold_subframes;
        } else if self.hold_remaining > 0 {
            self.hold_remaining -= 1;
            self.gate_open = true;
        } else {
            self.gate_open = false;
        }

        let target = if self.gate_open { 1.0 } else { self.floor_gain };
        self.ramp_samples(samples, target);
    }

    fn ramp_samples(&mut self, samples: &mut [f32], target: f32) {
        let mut gain = self.current_gain;
        let attack = self.attack_coeff;
        let release = self.release_coeff;
        for sample in samples.iter_mut() {
            if target > gain {
                gain = target - (target - gain) * attack;
            } else {
                gain = target + (gain - target) * release;
            }
            *sample *= gain;
        }
        self.current_gain = gain;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn holds_for_200ms_and_attenuates_smoothly_to_around_minus_26db_not_zero() {
        let mut gate = SoftNoiseGate::new();

        // 1. 语音帧迅速开门并维持近 1.0 增益。
        let mut speech = vec![0.5_f32; 480];
        gate.process_subframe(&mut speech, Some(10.0));
        assert!(gate.is_open());
        assert!(gate.current_gain() > 0.99);

        // 2. 跌入纯噪声后，前 20 个 10 ms 子帧（200 ms）保持开门不吞尾音。
        for idx in 0..GATE_HOLD_SUBFRAMES {
            let mut hold_frame = vec![0.5_f32; 480];
            gate.process_subframe(&mut hold_frame, Some(-13.0));
            assert!(
                gate.is_open(),
                "gate should remain open during hold subframe {idx}"
            );
            assert!(gate.current_gain() > 0.99);
        }

        // 3. 超过 hold 后平滑释放，不发生阶跃，最终收敛到约 -26 dB（非硬切零）。
        let mut prev_gain = gate.current_gain();
        for _ in 0..50 {
            let mut noise = vec![0.5_f32; 480];
            gate.process_subframe(&mut noise, Some(-14.0));
            assert!(!gate.is_open());
            assert!(gate.current_gain() <= prev_gain + 1e-6);
            prev_gain = gate.current_gain();
        }
        let settled = gate.current_gain();
        assert!(
            settled > 0.03 && settled < 0.07,
            "settled floor gain should be near -26 dB (~0.05), got {settled}"
        );

        // 4. 重新开口在 10 ms 内迅速拉起（2 ms 时间常数 → 10 ms 到达约 99.3%）。
        let mut reopen = vec![0.5_f32; 480];
        gate.process_subframe(&mut reopen, Some(5.0));
        assert!(gate.is_open());
        assert!(
            gate.current_gain() > 0.98,
            "gate attack should recover almost completely within 10 ms, got {}",
            gate.current_gain()
        );
    }

    #[test]
    fn hysteresis_blocks_subthreshold_transients_and_none_lsnr_restores_unity_bypass() {
        let mut gate = SoftNoiseGate::new();
        for _ in 0..40 {
            let mut frame = vec![0.2_f32; 480];
            gate.process_subframe(&mut frame, Some(-15.0));
        }
        assert!(!gate.is_open());

        // 处于迟滞带 (-10.5, -7.5) dB 的微弱瞬态杂音不得误开门。
        for spike in [-11.0_f32, -9.5, -8.0, -7.6] {
            let mut mid = vec![0.2_f32; 480];
            gate.process_subframe(&mut mid, Some(spike));
            assert!(
                !gate.is_open(),
                "sub-threshold transient lsnr={spike} must not falsely open gate"
            );
        }

        // 关闭降噪（lsnr = None）时平滑恢复 1.0 直通。
        for _ in 0..4 {
            let mut bypass = vec![0.2_f32; 480];
            gate.process_subframe(&mut bypass, None);
        }
        assert_eq!(gate.current_gain(), 1.0);
        let original = vec![0.37_f32; 480];
        let mut exact = original.clone();
        gate.process_subframe(&mut exact, None);
        assert_eq!(exact, original);
    }
}
