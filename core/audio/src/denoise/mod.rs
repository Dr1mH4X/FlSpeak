//! 纯 Rust DeepFilterNet3（48 kHz）降噪引擎与异步生命周期控制器。
//!
//! 数学管线（Vorbis 窗 STFT/ISTFT、ERB 滤波器组、指数归一化与复数深滤波）参考
//! Rikorose/DeepFilterNet（MIT / Apache-2.0），见 `assets/THIRD_PARTY_NOTICES.txt`。

mod dsp;
mod engine;
mod slot;

use std::time::Duration;

#[cfg(test)]
use engine::Df3Engine;
pub(crate) use slot::DenoiserSlot;
#[cfg(test)]
pub(crate) use slot::{BackendFactory, DenoiseBackend};

/// DF3 原生采样率（Hz）。
pub const DF3_SAMPLE_RATE_HZ: usize = 48_000;
/// DF3 原生帧移（10 ms @ 48 kHz）。
pub const DF3_HOP_SAMPLES: usize = 480;
/// 过渡交叉淡化长度：10 ms @ 48 kHz（480 样本）。
pub const CROSSFADE_SAMPLES: usize = DF3_HOP_SAMPLES;

/// 单 20 ms 语音帧（2 × 10 ms 子帧）的实时推理预算，为 Opus 与调度预留 2 ms 余量。
pub const OVERLOAD_BUDGET: Duration = Duration::from_millis(18);
/// 连续超时帧数阈值（5 × 20 ms = 100 ms），过滤偶发系统调度抖动。
pub const OVERLOAD_STRIKE_LIMIT: usize = 5;
/// 高频 ERB 退化态下连续满足半预算的帧数阈值（150 × 20 ms = 3 秒），达标后自动恢复完整 DF3 并重置 `df_dec`。
pub const RECOVERY_STREAK_LIMIT: usize = 150;

/// 降噪引擎内部工作模式（供状态查询与测试验证）。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DenoiserRuntimeMode {
    Disabled,
    Loading,
    Full,
    ErbOnly,
    DegradedPassthrough,
}

/// DF3 活跃推理阶段。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum DenoiseStage {
    /// 完整两级增强：`erb_dec` 高频掩码（>= 4.8 kHz）+ `df_dec` 复数深滤波（0–4.8 kHz）。
    Full,
    /// 一级过载退化：跳过 `df_dec`，仅对 >= 4.8 kHz 受监督高频施加 `erb_dec` 掩码，低频透传无损。
    ErbHighBandOnly,
}

/// DF3 降噪模块结构化错误类型。
#[derive(Debug, thiserror::Error)]
pub enum DenoiseError {
    #[error("DF3 archive I/O failed: {0}")]
    Io(#[from] std::io::Error),

    #[error("DF3 archive missing required ONNX or config.ini entries")]
    MissingArchiveEntries,

    #[error("DF3 configuration invalid: {0}")]
    InvalidConfig(String),

    #[error("DF3 ONNX model error ({stage}): {source}")]
    Model {
        stage: &'static str,
        #[source]
        source: tract_onnx::prelude::TractError,
    },

    #[error("DF3 FFT error: {0}")]
    Fft(#[from] realfft::FftError),

    #[error("DF3 invalid subframe length: in={in_len}, out={out_len}, expected={expected}")]
    InvalidSubframeLength {
        in_len: usize,
        out_len: usize,
        expected: usize,
    },

    #[error("DF3 tensor shape mismatch: {0}")]
    ShapeMismatch(&'static str),

    #[error("DF3 missing output tensor: {0}")]
    MissingOutput(&'static str),
}

#[cfg(test)]
pub(crate) fn shared_test_df3_plans() -> std::sync::Arc<engine::Df3Plans> {
    use std::sync::{Arc, OnceLock};
    static PLANS: OnceLock<Arc<engine::Df3Plans>> = OnceLock::new();
    Arc::clone(PLANS.get_or_init(|| {
        Arc::new(engine::Df3Plans::build_default().expect("embedded DF3 model must load"))
    }))
}

#[cfg(test)]
pub(crate) fn synthetic_speech_stream(num_subframes: usize, amplitude: f32) -> Vec<f32> {
    tests::synthetic_speech_stream(num_subframes, amplitude)
}

#[cfg(test)]
mod tests {
    use super::dsp::DfDspState;
    use super::slot::{BackendFactory, DenoiseBackend};
    use super::*;
    use num_complex::Complex32;
    use std::sync::Arc;
    use std::sync::atomic::{AtomicUsize, Ordering};

    fn rms(samples: &[f32]) -> f32 {
        (samples.iter().map(|s| s * s).sum::<f32>() / samples.len() as f32).sqrt()
    }

    fn broadband_noise(seed: &mut u32, amplitude: f32, len: usize) -> Vec<f32> {
        (0..len)
            .map(|_| {
                *seed ^= *seed << 13;
                *seed ^= *seed >> 17;
                *seed ^= *seed << 5;
                ((*seed as i16) as f32 / 32768.0) * amplitude
            })
            .collect()
    }

    fn aligned_snr_db(clean: &[f32], enhanced: &[f32], lag: usize) -> (f32, f32) {
        let len = clean.len().min(enhanced.len().saturating_sub(lag));
        let mut dot = 0.0_f64;
        let mut er = 0.0_f64;
        let mut et = 0.0_f64;
        let mut err = 0.0_f64;
        for i in 0..len {
            let r = clean[i] as f64;
            let t = enhanced[i + lag] as f64;
            dot += r * t;
            er += r * r;
            et += t * t;
            let d = r - t;
            err += d * d;
        }
        let corr = (dot / (er.sqrt() * et.sqrt() + 1e-12)) as f32;
        let snr = (10.0 * ((er + 1e-12) / (err + 1e-12)).log10()) as f32;
        (corr, snr)
    }

    /// 合成相位连续的拟真音节人声流（含声门脉冲谐波、F1/F2/F3 共振峰与辅音气音），用于离线单测。
    pub(crate) fn synthetic_speech_stream(num_subframes: usize, amplitude: f32) -> Vec<f32> {
        let total = num_subframes * DF3_HOP_SAMPLES;
        let mut out = Vec::with_capacity(total);
        let mut phase = 0.0_f64;
        let mut rng = 0x9E37_79B9_u32;
        let mut y1 = [0.0_f64; 3];
        let mut y2 = [0.0_f64; 3];

        for i in 0..total {
            let t_sec = i as f64 / 48_000.0;
            let cyc = t_sec % 0.36;
            let syl = (t_sec / 0.36) as usize;
            let f0 = 130.0 + 22.0 * ((syl as f64) * 1.1).sin() + 18.0 * (cyc / 0.36 - 0.5);
            phase += f0 / 48_000.0;
            if phase >= 1.0 {
                phase -= 1.0;
            }
            let glottal = if phase < 0.4 {
                0.5 * (1.0 - (std::f64::consts::PI * phase / 0.4).cos())
            } else if phase < 0.56 {
                (std::f64::consts::PI * (phase - 0.4) / 0.32).cos()
            } else {
                0.0
            };
            let prev_phase = (phase - f0 / 48_000.0).rem_euclid(1.0);
            let prev_glottal = if prev_phase < 0.4 {
                0.5 * (1.0 - (std::f64::consts::PI * prev_phase / 0.4).cos())
            } else if prev_phase < 0.56 {
                (std::f64::consts::PI * (prev_phase - 0.4) / 0.32).cos()
            } else {
                0.0
            };
            let voiced_exc = (glottal - prev_glottal) * 14.0;

            rng ^= rng << 13;
            rng ^= rng >> 17;
            rng ^= rng << 5;
            let white = ((rng as i16) as f64) / 32768.0;

            let (voiced_env, asp_env) = if cyc < 0.03 {
                ((cyc / 0.03), 0.12)
            } else if cyc < 0.22 {
                (1.0, 0.03)
            } else if cyc < 0.26 {
                ((0.26 - cyc) / 0.04, 0.02)
            } else {
                (0.0, 0.0)
            };
            let exc = voiced_exc * voiced_env + white * asp_env;

            let (f1, f2, f3) = match syl % 4 {
                0 => (650.0, 1250.0, 2650.0),
                1 => (420.0, 2100.0, 2900.0),
                2 => (520.0, 950.0, 2450.0),
                _ => (720.0, 1650.0, 2750.0),
            };
            let formants = [(f1, 160.0, 0.55), (f2, 240.0, 0.40), (f3, 340.0, 0.25)];
            let mut sample = voiced_exc * voiced_env * 0.08 + white * asp_env * 0.35;
            for (k, &(freq, bw, gain)) in formants.iter().enumerate() {
                let r = (-std::f64::consts::PI * bw / 48_000.0).exp();
                let a1 = -2.0 * r * (std::f64::consts::TAU * freq / 48_000.0).cos();
                let a2 = r * r;
                let y = (1.0 - r) * exc - a1 * y1[k] - a2 * y2[k];
                y2[k] = y1[k];
                y1[k] = y;
                sample += y * gain;
            }
            out.push((sample as f32 * amplitude).clamp(-1.0, 1.0));
        }
        out
    }

    #[test]
    fn stft_istft_perfect_reconstruction_and_erb_band_partition() {
        let mut dsp = DfDspState::new(48_000, 960, 480, 32, 2);
        assert_eq!(dsp.erb_bands().len(), 32);
        assert_eq!(dsp.erb_bands().iter().sum::<usize>(), dsp.freq_size());
        assert!(dsp.erb_bands().iter().all(|&b| b >= 2));

        let mut spec = vec![Complex32::new(0.0, 0.0); 481];
        let mut out = vec![0.0_f32; 480];
        let inputs = synthetic_speech_stream(12, 0.5);
        let mut outputs = Vec::with_capacity(inputs.len());
        for block in inputs.as_chunks::<480>().0 {
            dsp.analysis(block, &mut spec).unwrap();
            dsp.synthesis(&mut spec, &mut out).unwrap();
            outputs.extend_from_slice(&out);
        }
        let mut max_err = 0.0_f32;
        for i in 480..inputs.len() - 480 {
            max_err = max_err.max((outputs[i + 480] - inputs[i]).abs());
        }
        assert!(
            max_err < 1e-4,
            "STFT/ISTFT reconstruction error too large: {max_err}"
        );
    }

    #[test]
    fn real_df3_suppresses_stationary_and_transient_noise_while_keeping_speech() {
        let mut engine = Df3Engine::new(shared_test_df3_plans()).unwrap();
        let mut seed = 0x1357_2468u32;
        let mut out = [0.0_f32; DF3_HOP_SAMPLES];

        // 1. 稳态宽带底噪段在不硬切零的前提下仍被大幅压制，同时返回深负 lsnr。
        let mut noise_out_rms = 0.0_f32;
        let mut noise_in_rms = 0.0_f32;
        let mut max_noise_lsnr = f32::NEG_INFINITY;
        for idx in 0..40 {
            let noise = broadband_noise(&mut seed, 0.08, DF3_HOP_SAMPLES);
            let lsnr = engine
                .process_subframe(&noise, &mut out, DenoiseStage::Full)
                .unwrap();
            if idx >= 20 {
                noise_in_rms += rms(&noise);
                noise_out_rms += rms(&out);
                max_noise_lsnr = max_noise_lsnr.max(lsnr);
            }
        }
        assert!(
            noise_out_rms < noise_in_rms * 0.05,
            "DF3 should deeply suppress broadband noise without hard zeroing: in={noise_in_rms}, out={noise_out_rms}"
        );
        assert!(
            max_noise_lsnr < -11.0,
            "pure noise should yield deep negative lsnr, got {max_noise_lsnr}"
        );

        // 2. 模拟机械键盘短暂高频敲击脉冲（5 ms 冲击）应显著衰减。
        let mut click = vec![0.0_f32; DF3_HOP_SAMPLES];
        for (i, sample) in click[..200].iter_mut().enumerate() {
            let env = (-(i as f32) / 45.0).exp();
            *sample = (((i * 7) % 13) as f32 / 6.5 - 1.0) * 0.35 * env;
        }
        let click_in_rms = rms(&click);
        let mut click_out_peak = 0.0_f32;
        for idx in 0..6 {
            let input = if idx == 0 {
                click.as_slice()
            } else {
                &[0.0_f32; DF3_HOP_SAMPLES]
            };
            let _ = engine
                .process_subframe(input, &mut out, DenoiseStage::Full)
                .unwrap();
            click_out_peak = click_out_peak.max(rms(&out));
        }
        assert!(
            click_out_peak < click_in_rms * 0.5,
            "transient click should be suppressed: in={click_in_rms}, out={click_out_peak}"
        );

        // 3. 含噪人声段应保留清晰能量并输出正向 lsnr。
        let speech_stream = synthetic_speech_stream(120, 0.9);
        let mut speech_in_rms = 0.0_f32;
        let mut speech_out_rms = 0.0_f32;
        let mut max_speech_lsnr = -15.0_f32;
        for (idx, voice) in speech_stream
            .as_chunks::<DF3_HOP_SAMPLES>()
            .0
            .iter()
            .enumerate()
        {
            let noise = broadband_noise(&mut seed, 0.04, DF3_HOP_SAMPLES);
            let noisy: Vec<f32> = voice.iter().zip(&noise).map(|(v, n)| v + n).collect();
            let lsnr = engine
                .process_subframe(&noisy, &mut out, DenoiseStage::Full)
                .unwrap();
            if idx >= 20 {
                speech_in_rms += rms(voice);
                speech_out_rms += rms(&out);
                max_speech_lsnr = max_speech_lsnr.max(lsnr);
            }
        }
        assert!(
            speech_out_rms > speech_in_rms * 0.45,
            "DF3 must preserve noisy speech energy: clean_in={speech_in_rms}, out={speech_out_rms}"
        );
        assert!(
            max_speech_lsnr > 5.0,
            "noisy speech should produce strongly positive lsnr, got {max_speech_lsnr}"
        );
    }

    #[test]
    fn full_and_erb_high_band_preserve_moderate_snr_speech_without_watery_holes() {
        // 回归测试：室内轻噪（lsnr 落在 20..30 dB）不得出现低频 ERB 未监督衰减导致的水声与音量空洞。
        let clean = synthetic_speech_stream(150, 0.75);
        let mut seed = 0x2468_ACE0u32;
        let noise = broadband_noise(&mut seed, 0.015, clean.len());
        let noisy: Vec<f32> = clean.iter().zip(&noise).map(|(v, n)| v + n).collect();

        let mut full_eng = Df3Engine::new(shared_test_df3_plans()).unwrap();
        let mut erb_eng = Df3Engine::new(shared_test_df3_plans()).unwrap();
        let mut full_out = Vec::with_capacity(noisy.len());
        let mut erb_out = Vec::with_capacity(noisy.len());
        let mut buf = [0.0_f32; DF3_HOP_SAMPLES];

        for chunk in noisy.as_chunks::<DF3_HOP_SAMPLES>().0 {
            let _ = full_eng
                .process_subframe(chunk, &mut buf, DenoiseStage::Full)
                .unwrap();
            full_out.extend_from_slice(&buf);
            let _ = erb_eng
                .process_subframe(chunk, &mut buf, DenoiseStage::ErbHighBandOnly)
                .unwrap();
            erb_out.extend_from_slice(&buf);
        }

        // 跳过前 200 ms 预热段，在固定 30 ms（1440 样本）对齐处核验高保真相关性与信噪比。
        let start = 9_600;
        let (full_corr, full_snr) = aligned_snr_db(&clean[start..], &full_out[start..], 1_440);
        let (erb_corr, erb_snr) = aligned_snr_db(&clean[start..], &erb_out[start..], 1_440);
        assert!(
            full_corr > 0.95 && full_snr > 12.0,
            "Full DF3 must keep high fidelity on moderate-SNR room speech: corr={full_corr}, snr={full_snr} dB"
        );
        assert!(
            erb_corr > 0.95 && erb_snr > 12.0,
            "ErbHighBandOnly fallback must not corrupt 0-4.8 kHz voice core: corr={erb_corr}, snr={erb_snr} dB"
        );
    }

    #[test]
    fn real_df3_preserves_quiet_dynamic_microphone_at_minus_45_dbfs() {
        let mut engine = Df3Engine::new(shared_test_df3_plans()).unwrap();
        let mut out = [0.0_f32; DF3_HOP_SAMPLES];
        let base = synthetic_speech_stream(120, 1.0);
        let base_rms = rms(&base);
        let scale = 0.0056 / base_rms.max(1e-6);
        let quiet: Vec<f32> = base.iter().map(|&s| s * scale).collect();

        let mut out_rms_sum = 0.0_f32;
        let mut in_rms_sum = 0.0_f32;
        let mut max_lsnr = -15.0_f32;
        for (idx, chunk) in quiet.as_chunks::<DF3_HOP_SAMPLES>().0.iter().enumerate() {
            let lsnr = engine
                .process_subframe(chunk, &mut out, DenoiseStage::Full)
                .unwrap();
            if idx >= 10 {
                in_rms_sum += rms(chunk);
                out_rms_sum += rms(&out);
                max_lsnr = max_lsnr.max(lsnr);
            }
        }
        assert!(
            out_rms_sum > in_rms_sum * 0.70,
            "quiet -45 dBFS speech should survive DF3 without being swallowed: in={in_rms_sum}, out={out_rms_sum}"
        );
        assert!(
            max_lsnr > 5.0,
            "quiet -45 dBFS speech should still yield positive lsnr, got {max_lsnr}"
        );

        let idle_slot = DenoiserSlot::new(false);
        assert_eq!(idle_slot.runtime_mode(), DenoiserRuntimeMode::Disabled);
        let default_engine = Df3Engine::build_default().unwrap();
        assert_eq!(default_engine.sample_rate(), DF3_SAMPLE_RATE_HZ);
    }

    struct StubBackend {
        warmup: usize,
        gain_full: f32,
        gain_erb: f32,
        df_resets: Arc<AtomicUsize>,
        all_resets: Arc<AtomicUsize>,
        last_stage: Arc<AtomicUsize>,
    }

    impl DenoiseBackend for StubBackend {
        fn warmup_subframes(&self) -> usize {
            self.warmup
        }

        fn process_subframe(
            &mut self,
            input: &[f32],
            output: &mut [f32],
            stage: DenoiseStage,
        ) -> Result<f32, DenoiseError> {
            self.last_stage
                .store(usize::from(stage == DenoiseStage::Full), Ordering::SeqCst);
            let g = match stage {
                DenoiseStage::Full => self.gain_full,
                DenoiseStage::ErbHighBandOnly => self.gain_erb,
            };
            for (dst, &src) in output.iter_mut().zip(input.iter()) {
                *dst = src * g;
            }
            Ok(match stage {
                DenoiseStage::Full => 12.0,
                DenoiseStage::ErbHighBandOnly => 8.0,
            })
        }

        fn reset_df_decoder(&mut self) -> Result<(), DenoiseError> {
            self.df_resets.fetch_add(1, Ordering::SeqCst);
            Ok(())
        }

        fn reset_all(&mut self) -> Result<(), DenoiseError> {
            self.all_resets.fetch_add(1, Ordering::SeqCst);
            Ok(())
        }
    }

    #[test]
    fn warmup_then_crossfade_watchdog_degrades_recovers_and_blends_smoothly() {
        let df_resets = Arc::new(AtomicUsize::new(0));
        let all_resets = Arc::new(AtomicUsize::new(0));
        let last_stage = Arc::new(AtomicUsize::new(9));

        let factory: Arc<BackendFactory> = {
            let df_resets = Arc::clone(&df_resets);
            let all_resets = Arc::clone(&all_resets);
            let last_stage = Arc::clone(&last_stage);
            Arc::new(Box::new(move || {
                Ok(Box::new(StubBackend {
                    warmup: 3,
                    gain_full: 0.2,
                    gain_erb: 0.5,
                    df_resets: Arc::clone(&df_resets),
                    all_resets: Arc::clone(&all_resets),
                    last_stage: Arc::clone(&last_stage),
                }) as Box<dyn DenoiseBackend>)
            }))
        };

        let mut slot =
            DenoiserSlot::with_factory_and_recovery(true, factory, Duration::from_millis(18), 3, 4);
        assert!(slot.wait_for_load(Duration::from_secs(2)));
        assert_eq!(slot.runtime_mode(), DenoiserRuntimeMode::Full);

        // 1. 刚加载完成的前 3 个 10 ms 预热子帧保持透传不掉音且 lsnr = None。
        for _ in 0..3 {
            let mut warmup_frame = vec![1.0_f32; DF3_HOP_SAMPLES];
            let (lsnr, _) = slot.process_subframe(&mut warmup_frame);
            assert_eq!(lsnr, None);
            assert_eq!(warmup_frame[0], 1.0);
            assert_eq!(warmup_frame[DF3_HOP_SAMPLES - 1], 1.0);
        }

        // 2. 第 4 个子帧执行透传 (1.0) → 降噪 (0.2) 的 10 ms 线性交叉淡化。
        let mut frame = vec![1.0_f32; DF3_HOP_SAMPLES];
        let (lsnr, _) = slot.process_subframe(&mut frame);
        assert_eq!(lsnr, Some(12.0));
        assert!((frame[0] - 1.0).abs() < 1e-3);
        assert!((frame[DF3_HOP_SAMPLES - 1] - 0.2).abs() < 1e-3);

        // 3. 连续 3 帧超时触发一级退化：Full (0.2) -> ErbOnly (0.5)，首帧真双流交叉淡化。
        for _ in 0..3 {
            slot.record_frame_elapsed(Duration::from_millis(25));
        }
        assert_eq!(slot.runtime_mode(), DenoiserRuntimeMode::ErbOnly);
        let mut erb_frame = vec![1.0_f32; DF3_HOP_SAMPLES];
        let (lsnr_erb, _) = slot.process_subframe(&mut erb_frame);
        assert_eq!(lsnr_erb, Some(8.0));
        assert_eq!(last_stage.load(Ordering::SeqCst), 0);
        assert!((erb_frame[0] - 0.2).abs() < 1e-3);
        assert!((erb_frame[DF3_HOP_SAMPLES - 1] - 0.5).abs() < 1e-3);

        // 4. 连续 4 帧低于半预算自动恢复 Full，必须重置 df_dec 且从 0.5 交叉淡化至 0.2。
        for _ in 0..4 {
            slot.record_frame_elapsed(Duration::from_millis(4));
        }
        assert_eq!(slot.runtime_mode(), DenoiserRuntimeMode::Full);
        assert_eq!(df_resets.load(Ordering::SeqCst), 1);
        let mut recover_frame = vec![1.0_f32; DF3_HOP_SAMPLES];
        let (lsnr_rec, _) = slot.process_subframe(&mut recover_frame);
        assert_eq!(lsnr_rec, Some(12.0));
        assert!((recover_frame[0] - 0.5).abs() < 1e-3);
        assert!((recover_frame[DF3_HOP_SAMPLES - 1] - 0.2).abs() < 1e-3);

        // 5. 再次两级超时触发退化透传：从旧 ERB 输出 (0.5) 平滑交叉淡化至透传 (1.0)。
        for _ in 0..3 {
            slot.record_frame_elapsed(Duration::from_millis(25));
        }
        assert_eq!(slot.runtime_mode(), DenoiserRuntimeMode::ErbOnly);
        for _ in 0..3 {
            slot.record_frame_elapsed(Duration::from_millis(25));
        }
        assert_eq!(
            slot.runtime_mode(),
            DenoiserRuntimeMode::DegradedPassthrough
        );
        let mut retire_frame = vec![1.0_f32; DF3_HOP_SAMPLES];
        let (lsnr_retire, _) = slot.process_subframe(&mut retire_frame);
        assert_eq!(lsnr_retire, None);
        assert!((retire_frame[0] - 0.5).abs() < 1e-3);
        assert!((retire_frame[DF3_HOP_SAMPLES - 1] - 1.0).abs() < 1e-3);

        // 6. 会话重置重新加载完整 DF3。
        slot.reset_for_session(false);
        assert_eq!(slot.runtime_mode(), DenoiserRuntimeMode::Loading);
        assert!(slot.wait_for_load(Duration::from_secs(2)));
        assert_eq!(slot.runtime_mode(), DenoiserRuntimeMode::Full);
    }

    #[test]
    fn rapid_toggle_discards_stale_generation_error_and_loads_latest() {
        let attempts = Arc::new(AtomicUsize::new(0));
        let (gate_tx, gate_rx) = crossbeam_channel::bounded::<()>(1);
        let (started_tx, started_rx) = crossbeam_channel::bounded::<()>(1);
        let factory: Arc<BackendFactory> = {
            let attempts = Arc::clone(&attempts);
            Arc::new(Box::new(move || {
                let n = attempts.fetch_add(1, Ordering::SeqCst);
                if n == 0 {
                    let _ = started_tx.send(());
                    // 第 1 代次慢速失败：等待主线程连点关/开后再返回错误，验证不会污染最新代次。
                    let _ = gate_rx.recv_timeout(Duration::from_secs(2));
                    Err(DenoiseError::InvalidConfig("stale gen 1 failure".into()))
                } else {
                    Ok(Box::new(StubBackend {
                        warmup: 0,
                        gain_full: 0.5,
                        gain_erb: 0.8,
                        df_resets: Arc::new(AtomicUsize::new(0)),
                        all_resets: Arc::new(AtomicUsize::new(0)),
                        last_stage: Arc::new(AtomicUsize::new(0)),
                    }) as Box<dyn DenoiseBackend>)
                }
            }))
        };

        let mut slot = DenoiserSlot::with_factory(true, factory, OVERLOAD_BUDGET, 3);
        assert_eq!(slot.runtime_mode(), DenoiserRuntimeMode::Loading);
        // 确保第 1 代次任务已进入工厂，避免调度抖动让最新代次抢到慢速失败分支。
        assert!(started_rx.recv_timeout(Duration::from_secs(5)).is_ok());

        // 快速关 → 开连点：解绑旧代次任务并启动最新代次加载。
        slot.set_enabled(false);
        assert_eq!(slot.runtime_mode(), DenoiserRuntimeMode::Disabled);
        slot.set_enabled(true);
        assert_eq!(slot.runtime_mode(), DenoiserRuntimeMode::Loading);

        // 放行旧代次失败任务，同时等待最新代次加载成功，不得被旧失败拖入 DegradedPassthrough。
        let _ = gate_tx.send(());
        assert!(slot.wait_for_load(Duration::from_secs(2)));
        assert_eq!(slot.runtime_mode(), DenoiserRuntimeMode::Full);
        assert!(attempts.load(Ordering::SeqCst) >= 2);
    }

    #[test]
    fn init_failure_degrades_safely_and_disables_cleanly() {
        let factory: Arc<BackendFactory> = Arc::new(Box::new(|| {
            Err(DenoiseError::InvalidConfig("simulated init error".into()))
        }));
        let mut slot = DenoiserSlot::with_factory(true, factory, OVERLOAD_BUDGET, 3);
        assert!(!slot.wait_for_load(Duration::from_secs(2)));
        assert_eq!(
            slot.runtime_mode(),
            DenoiserRuntimeMode::DegradedPassthrough
        );

        let mut buf = vec![0.42_f32; DF3_HOP_SAMPLES];
        let (lsnr, _) = slot.process_subframe(&mut buf);
        assert_eq!(lsnr, None);
        assert_eq!(buf, vec![0.42_f32; DF3_HOP_SAMPLES]);

        slot.set_enabled(false);
        assert_eq!(slot.runtime_mode(), DenoiserRuntimeMode::Disabled);
    }

    #[test]
    fn reset_for_session_reenters_30ms_warmup_even_when_already_full() {
        let df_resets = Arc::new(AtomicUsize::new(0));
        let all_resets = Arc::new(AtomicUsize::new(0));
        let last_stage = Arc::new(AtomicUsize::new(0));
        let factory: Arc<BackendFactory> = {
            let df_resets = Arc::clone(&df_resets);
            let all_resets = Arc::clone(&all_resets);
            let last_stage = Arc::clone(&last_stage);
            Arc::new(Box::new(move || {
                Ok(Box::new(StubBackend {
                    warmup: 3,
                    gain_full: 0.2,
                    gain_erb: 0.5,
                    df_resets: Arc::clone(&df_resets),
                    all_resets: Arc::clone(&all_resets),
                    last_stage: Arc::clone(&last_stage),
                }) as Box<dyn DenoiseBackend>)
            }))
        };

        let mut slot = DenoiserSlot::with_factory(true, factory, OVERLOAD_BUDGET, 3);
        assert!(slot.wait_for_load(Duration::from_secs(2)));
        // Finish initial 30 ms warmup + 10 ms crossfade to enter steady Full state.
        for _ in 0..4 {
            let mut buf = vec![1.0_f32; DF3_HOP_SAMPLES];
            let _ = slot.process_subframe(&mut buf);
        }
        assert_eq!(slot.active_lookahead_samples(), 3 * DF3_HOP_SAMPLES);

        // Both drop_immediately=true and drop_immediately=false must re-enter 30 ms warmup.
        for (idx, drop_immediately) in [true, false].into_iter().enumerate() {
            slot.reset_for_session(drop_immediately);
            assert_eq!(all_resets.load(Ordering::SeqCst), idx + 1);
            assert_eq!(slot.active_lookahead_samples(), 0);

            for _ in 0..3 {
                let mut warmup_frame = vec![0.75_f32; DF3_HOP_SAMPLES];
                let (lsnr, _) = slot.process_subframe(&mut warmup_frame);
                assert_eq!(lsnr, None);
                assert!((warmup_frame[0] - 0.75).abs() < 1e-6);
                assert!((warmup_frame[DF3_HOP_SAMPLES - 1] - 0.75).abs() < 1e-6);
            }

            let mut xfade_frame = vec![1.0_f32; DF3_HOP_SAMPLES];
            let (lsnr, _) = slot.process_subframe(&mut xfade_frame);
            assert_eq!(lsnr, Some(12.0));
            assert!((xfade_frame[0] - 1.0).abs() < 1e-3);
            assert!((xfade_frame[DF3_HOP_SAMPLES - 1] - 0.2).abs() < 1e-3);
            assert_eq!(slot.active_lookahead_samples(), 3 * DF3_HOP_SAMPLES);
        }
    }

    #[test]
    fn disabling_immediately_or_discarding_retiring_backend_releases_model_without_frames() {
        struct DropTrackingBackend {
            dropped_tx: Option<crossbeam_channel::Sender<()>>,
        }

        impl Drop for DropTrackingBackend {
            fn drop(&mut self) {
                if let Some(tx) = self.dropped_tx.take() {
                    let _ = tx.send(());
                }
            }
        }

        impl DenoiseBackend for DropTrackingBackend {
            fn warmup_subframes(&self) -> usize {
                3
            }

            fn process_subframe(
                &mut self,
                input: &[f32],
                output: &mut [f32],
                _stage: DenoiseStage,
            ) -> Result<f32, DenoiseError> {
                output.copy_from_slice(input);
                Ok(10.0)
            }

            fn reset_df_decoder(&mut self) -> Result<(), DenoiseError> {
                Ok(())
            }

            fn reset_all(&mut self) -> Result<(), DenoiseError> {
                Ok(())
            }
        }

        // Case 1: disabling followed by reset_for_session(true) (muted/deafened path) drops immediately.
        let (drop_tx1, drop_rx1) = crossbeam_channel::bounded::<()>(1);
        let factory1: Arc<BackendFactory> = Arc::new(Box::new(move || {
            Ok(Box::new(DropTrackingBackend {
                dropped_tx: Some(drop_tx1.clone()),
            }) as Box<dyn DenoiseBackend>)
        }));
        let mut slot1 = DenoiserSlot::with_factory(true, factory1, OVERLOAD_BUDGET, 3);
        assert!(slot1.wait_for_load(Duration::from_secs(2)));
        slot1.set_enabled(false);
        slot1.reset_for_session(true);
        assert!(!slot1.has_retiring_backend());
        assert!(
            drop_rx1.recv_timeout(Duration::from_secs(2)).is_ok(),
            "backend must drop asynchronously without waiting for audio frames"
        );

        // Case 2: unmuted disable creates retiring backend, then mute calls discard_retiring_backend.
        let (drop_tx2, drop_rx2) = crossbeam_channel::bounded::<()>(1);
        let factory2: Arc<BackendFactory> = Arc::new(Box::new(move || {
            Ok(Box::new(DropTrackingBackend {
                dropped_tx: Some(drop_tx2.clone()),
            }) as Box<dyn DenoiseBackend>)
        }));
        let mut slot2 = DenoiserSlot::with_factory(true, factory2, OVERLOAD_BUDGET, 3);
        assert!(slot2.wait_for_load(Duration::from_secs(2)));
        slot2.set_enabled(false);
        assert!(slot2.has_retiring_backend());
        assert!(drop_rx2.try_recv().is_err());

        slot2.discard_retiring_backend();
        assert!(!slot2.has_retiring_backend());
        assert!(
            drop_rx2.recv_timeout(Duration::from_secs(2)).is_ok(),
            "discard_retiring_backend must release retired backend promptly"
        );
    }

    fn build_test_tar_gz(entries: &[(&str, &[u8])]) -> Vec<u8> {
        use flate2::Compression;
        use flate2::write::GzEncoder;

        let encoder = GzEncoder::new(Vec::new(), Compression::fast());
        let mut builder = tar::Builder::new(encoder);
        for &(name, data) in entries {
            let mut header = tar::Header::new_gnu();
            header.set_size(data.len() as u64);
            header.set_mode(0o644);
            header.set_cksum();
            builder.append_data(&mut header, name, data).unwrap();
        }
        builder.into_inner().unwrap().finish().unwrap()
    }

    #[test]
    fn tar_gz_archive_rejects_missing_entries_and_invalid_config() {
        let valid_config = "\
[train]
model = deepfilternet3
[df]
sr = 48000
fft_size = 960
hop_size = 480
nb_erb = 32
min_nb_erb_freqs = 2
nb_df = 96
norm_alpha = 0.99
[deepfilternet]
df_order = 5
df_lookahead = 2
conv_lookahead = 2
conv_ch = 64
";

        let missing_df = build_test_tar_gz(&[
            ("config.ini", valid_config.as_bytes()),
            ("enc.onnx", b"enc"),
            ("erb_dec.onnx", b"erb"),
        ]);
        assert!(matches!(
            engine::Df3Plans::from_tar_gz(&missing_df),
            Err(DenoiseError::MissingArchiveEntries)
        ));

        let empty_df = build_test_tar_gz(&[
            ("config.ini", valid_config.as_bytes()),
            ("enc.onnx", b"enc"),
            ("erb_dec.onnx", b"erb"),
            ("df_dec.onnx", b""),
        ]);
        assert!(matches!(
            engine::Df3Plans::from_tar_gz(&empty_df),
            Err(DenoiseError::MissingArchiveEntries)
        ));

        let missing_config = build_test_tar_gz(&[
            ("enc.onnx", b"enc"),
            ("erb_dec.onnx", b"erb"),
            ("df_dec.onnx", b"df"),
        ]);
        assert!(matches!(
            engine::Df3Plans::from_tar_gz(&missing_config),
            Err(DenoiseError::MissingArchiveEntries)
        ));

        let invalid_config = build_test_tar_gz(&[
            ("config.ini", b"[train]\nmodel = unknown\n"),
            ("enc.onnx", b"enc"),
            ("erb_dec.onnx", b"erb"),
            ("df_dec.onnx", b"df"),
        ]);
        assert!(matches!(
            engine::Df3Plans::from_tar_gz(&invalid_config),
            Err(DenoiseError::InvalidConfig(_))
        ));
    }
}
