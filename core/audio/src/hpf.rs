//! 48 kHz 80 Hz 二阶 Butterworth 高通滤波器：切掉直流偏置、敲桌震动与空调/喷麦低频。

use std::f64::consts::{FRAC_1_SQRT_2, PI};

/// 目标采样率（Hz）。
pub const HPF_SAMPLE_RATE_HZ: f64 = 48_000.0;
/// 截止频率（-3 dB 点，Hz）。
pub const HPF_CUTOFF_HZ: f64 = 80.0;
const DENORMAL_EPSILON: f32 = 1e-15;

/// 二阶 Butterworth 高通双二阶滤波器（Direct Form II Transposed）。
#[derive(Debug, Clone)]
pub struct HighPassFilter80Hz {
    b0: f32,
    b1: f32,
    b2: f32,
    a1: f32,
    a2: f32,
    z1: f32,
    z2: f32,
}

impl Default for HighPassFilter80Hz {
    fn default() -> Self {
        Self::new()
    }
}

impl HighPassFilter80Hz {
    pub fn new() -> Self {
        let w0 = 2.0 * PI * HPF_CUTOFF_HZ / HPF_SAMPLE_RATE_HZ;
        let cos_w0 = w0.cos();
        let sin_w0 = w0.sin();
        let alpha = sin_w0 / (2.0 * FRAC_1_SQRT_2);
        let a0 = 1.0 + alpha;
        Self {
            b0: (((1.0 + cos_w0) * 0.5) / a0) as f32,
            b1: (-(1.0 + cos_w0) / a0) as f32,
            b2: (((1.0 + cos_w0) * 0.5) / a0) as f32,
            a1: ((-2.0 * cos_w0) / a0) as f32,
            a2: ((1.0 - alpha) / a0) as f32,
            z1: 0.0,
            z2: 0.0,
        }
    }

    pub fn reset(&mut self) {
        self.z1 = 0.0;
        self.z2 = 0.0;
    }

    /// 原地滤波一段单声道 48 kHz PCM 样本。
    pub fn process(&mut self, samples: &mut [f32]) {
        for sample in samples.iter_mut() {
            let x = if sample.is_finite() { *sample } else { 0.0 };
            let y = self.b0 * x + self.z1;
            let next_z1 = self.b1 * x - self.a1 * y + self.z2;
            let next_z2 = self.b2 * x - self.a2 * y;
            self.z1 = if next_z1.abs() < DENORMAL_EPSILON {
                0.0
            } else {
                next_z1
            };
            self.z2 = if next_z2.abs() < DENORMAL_EPSILON {
                0.0
            } else {
                next_z2
            };
            *sample = y;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::f32::consts::TAU;

    fn sine(freq_hz: f32, amplitude: f32, len: usize) -> Vec<f32> {
        (0..len)
            .map(|i| (TAU * freq_hz * i as f32 / 48_000.0).sin() * amplitude)
            .collect()
    }

    fn rms(samples: &[f32]) -> f32 {
        (samples.iter().map(|s| s * s).sum::<f32>() / samples.len() as f32).sqrt()
    }

    #[test]
    fn rejects_dc_and_sub_bass_while_preserving_voice_band() {
        let mut hpf = HighPassFilter80Hz::new();
        let mut dc = vec![0.5_f32; 4800];
        hpf.process(&mut dc);
        let tail_rms = rms(&dc[2400..]);
        assert!(tail_rms < 1e-3, "DC bias should vanish, rms={tail_rms}");

        // 20 Hz 敲桌/空调低频应被强烈衰减（理论约 -24 dB，增益 < 0.1）。
        hpf.reset();
        let mut rumble = sine(20.0, 0.5, 9600);
        let in_rms = rms(&rumble[4800..]);
        hpf.process(&mut rumble);
        let out_rms = rms(&rumble[4800..]);
        assert!(
            out_rms / in_rms < 0.08,
            "20 Hz rumble attenuation insufficient: ratio={}",
            out_rms / in_rms
        );

        // 80 Hz 截止点接近 -3 dB（幅值约 0.707）。
        hpf.reset();
        let mut cutoff = sine(80.0, 0.5, 9600);
        let in_rms = rms(&cutoff[4800..]);
        hpf.process(&mut cutoff);
        let ratio = rms(&cutoff[4800..]) / in_rms;
        assert!(
            (0.68..0.74).contains(&ratio),
            "80 Hz gain should be ~0.707 (-3 dB), got {ratio}"
        );

        // 300 Hz 与 1 kHz 人声通带保持近乎 1:1 增益。
        for freq in [300.0, 1000.0, 4000.0] {
            hpf.reset();
            let mut voice = sine(freq, 0.5, 9600);
            let in_rms = rms(&voice[4800..]);
            hpf.process(&mut voice);
            let ratio = rms(&voice[4800..]) / in_rms;
            assert!(
                ratio > 0.99,
                "{freq} Hz passband should stay flat, got {ratio}"
            );
        }
    }

    #[test]
    fn sanitizes_non_finite_samples_without_poisoning_state() {
        let mut hpf = HighPassFilter80Hz::new();
        let mut buf = vec![0.2, f32::NAN, f32::INFINITY, -0.2, 0.1, 0.0];
        hpf.process(&mut buf);
        assert!(buf.iter().all(|s| s.is_finite()));
    }
}
