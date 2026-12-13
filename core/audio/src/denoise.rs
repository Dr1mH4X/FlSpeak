//! 纯 Rust DeepFilterNet3（48 kHz）降噪引擎与异步生命周期控制器。
//!
//! 数学管线（Vorbis 窗 STFT/ISTFT、ERB 滤波器组、指数归一化与复数深滤波）参考
//! Rikorose/DeepFilterNet（MIT / Apache-2.0），见 `docs/THIRD-PARTY.md`。

use std::collections::VecDeque;
use std::io::{Cursor, Read};
use std::sync::Arc;
use std::thread;
use std::time::{Duration, Instant};

use crossbeam_channel::{Receiver, TryRecvError, bounded};
use flate2::read::GzDecoder;
use num_complex::Complex32;
use realfft::{ComplexToReal, RealFftPlanner, RealToComplex};
use tar::Archive;
use tract_onnx::prelude::*;
use tract_onnx::tract_hir::shapefactoid;
use tract_pulse::internal::ToDim;
use tract_pulse::model::{PulsedModel, PulsedModelExt};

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
/// ERB 粗降噪态下连续轻松满足半预算的帧数阈值（150 × 20 ms = 3 秒），达标后自动恢复完整 DF3 并重置 `df_dec`。
pub const RECOVERY_STREAK_LIMIT: usize = 150;

const MEAN_NORM_INIT: [f32; 2] = [-60.0, -90.0];
const UNIT_NORM_INIT: [f32; 2] = [0.001, 0.0001];
/// 纯噪跳步阈值（dB）：低于此值跳过 ERB 与 DF 解码器以省电。
const DEFAULT_MIN_DB_THRESH: f32 = -12.0;
/// 极干净语音直通阈值（dB）：高于此值跳过两级解码器。
const DEFAULT_MAX_DB_ERB_THRESH: f32 = 30.0;
/// 较干净语音阈值（dB）：高于此值仅运行 ERB 掩码，跳过复数深滤波。
const DEFAULT_MAX_DB_DF_THRESH: f32 = 20.0;
/// 数字静音均方功率门限（约 -70 dBFS），远低于极轻动圈麦（-45 dBFS ≈ 1.6e-5）。
const DIGITAL_SILENCE_POWER_THRESH: f32 = 1e-7;
const DIGITAL_SILENCE_SKIP_FRAMES: usize = 5;

type TractPlan = Arc<TypedSimplePlan>;
type TractState = TypedSimpleState;

#[derive(Debug, Clone)]
struct Df3Config {
    sr: usize,
    fft_size: usize,
    hop_size: usize,
    n_freqs: usize,
    nb_erb: usize,
    min_nb_erb_freqs: usize,
    nb_df: usize,
    df_order: usize,
    conv_lookahead: usize,
    lookahead: usize,
    conv_ch: usize,
    alpha: f32,
}

struct Df3Archive {
    config: Df3Config,
    enc: Vec<u8>,
    erb_dec: Vec<u8>,
    df_dec: Vec<u8>,
}

/// 不可变已优化 ONNX 执行计划；多个状态重置复用同一计划，卸载时随 `Arc` 释放全部权重内存。
#[derive(Clone)]
pub(crate) struct Df3Plans {
    config: Df3Config,
    enc_plan: TractPlan,
    erb_dec_plan: TractPlan,
    df_dec_plan: TractPlan,
}

impl Df3Plans {
    pub(crate) fn build_default() -> Result<Self, String> {
        Self::from_tar_gz(df3_weights::DF3_MODEL_TAR_GZ)
    }

    fn from_tar_gz(bytes: &[u8]) -> Result<Self, String> {
        let archive = extract_archive(bytes)?;
        let enc_model = build_encoder(&archive.enc, &archive.config)?;
        let erb_dec_model = build_erb_decoder(&archive.erb_dec, &archive.config)?;
        let df_dec_model = build_df_decoder(&archive.df_dec, &archive.config)?;

        let enc_plan = enc_model
            .into_runnable()
            .map_err(|e| format!("failed to finalize DF3 encoder plan: {e}"))?;
        let erb_dec_plan = erb_dec_model
            .into_runnable()
            .map_err(|e| format!("failed to finalize DF3 ERB decoder plan: {e}"))?;
        let df_dec_plan = df_dec_model
            .into_runnable()
            .map_err(|e| format!("failed to finalize DF3 DF decoder plan: {e}"))?;

        Ok(Self {
            config: archive.config,
            enc_plan,
            erb_dec_plan,
            df_dec_plan,
        })
    }
}

/// 单个采集流持有的 DeepFilterNet3 有状态实时引擎（单声道 48 kHz）。
pub(crate) struct Df3Engine {
    plans: Arc<Df3Plans>,
    enc: TractState,
    erb_dec: TractState,
    df_dec: TractState,
    dsp: DfDspState,
    rolling_spec_y: VecDeque<Vec<Complex32>>,
    rolling_spec_x: VecDeque<Vec<Complex32>>,
    spec_cur: Vec<Complex32>,
    spec_enh: Vec<Complex32>,
    erb_feat: Vec<f32>,
    cplx_feat: Vec<f32>,
    skip_counter: usize,
    min_db_thresh: f32,
    max_db_erb_thresh: f32,
    max_db_df_thresh: f32,
}

impl Df3Engine {
    pub(crate) fn new(plans: Arc<Df3Plans>) -> Result<Self, String> {
        let cfg = &plans.config;
        let enc = plans
            .enc_plan
            .spawn()
            .map_err(|e| format!("failed to create DF3 encoder state: {e}"))?;
        let erb_dec = plans
            .erb_dec_plan
            .spawn()
            .map_err(|e| format!("failed to create DF3 ERB decoder state: {e}"))?;
        let df_dec = plans
            .df_dec_plan
            .spawn()
            .map_err(|e| format!("failed to create DF3 DF decoder state: {e}"))?;

        let mut dsp = DfDspState::new(
            cfg.sr,
            cfg.fft_size,
            cfg.hop_size,
            cfg.nb_erb,
            cfg.min_nb_erb_freqs,
        );
        dsp.init_norm_states(cfg.nb_df);

        let y_cap = cfg.df_order + cfg.conv_lookahead;
        let x_cap = cfg.df_order.max(cfg.lookahead);
        let mut rolling_spec_y = VecDeque::with_capacity(y_cap);
        for _ in 0..y_cap {
            rolling_spec_y.push_back(vec![Complex32::new(0.0, 0.0); cfg.n_freqs]);
        }
        let mut rolling_spec_x = VecDeque::with_capacity(x_cap);
        for _ in 0..x_cap {
            rolling_spec_x.push_back(vec![Complex32::new(0.0, 0.0); cfg.n_freqs]);
        }

        Ok(Self {
            spec_cur: vec![Complex32::new(0.0, 0.0); cfg.n_freqs],
            spec_enh: vec![Complex32::new(0.0, 0.0); cfg.n_freqs],
            erb_feat: vec![0.0; cfg.nb_erb],
            cplx_feat: vec![0.0; cfg.nb_df * 2],
            plans,
            enc,
            erb_dec,
            df_dec,
            dsp,
            rolling_spec_y,
            rolling_spec_x,
            skip_counter: 0,
            min_db_thresh: DEFAULT_MIN_DB_THRESH,
            max_db_erb_thresh: DEFAULT_MAX_DB_ERB_THRESH,
            max_db_df_thresh: DEFAULT_MAX_DB_DF_THRESH,
        })
    }

    pub(crate) fn build_default() -> Result<Self, String> {
        let plans = Arc::new(Df3Plans::build_default()?);
        Self::new(plans)
    }

    /// 仅重置 `df_dec` 循环状态（从 ERB 粗降噪恢复完整 DF3 时调用，消除陈旧隐状态毛刺）。
    pub(crate) fn reset_df_decoder(&mut self) -> Result<(), String> {
        self.df_dec = self
            .plans
            .df_dec_plan
            .spawn()
            .map_err(|e| format!("failed to reset DF3 DF decoder state: {e}"))?;
        Ok(())
    }

    /// 重置全部网络循环状态、归一化状态与 STFT 滑窗。
    pub(crate) fn reset_all(&mut self) -> Result<(), String> {
        self.enc = self
            .plans
            .enc_plan
            .spawn()
            .map_err(|e| format!("failed to reset DF3 encoder state: {e}"))?;
        self.erb_dec = self
            .plans
            .erb_dec_plan
            .spawn()
            .map_err(|e| format!("failed to reset DF3 ERB decoder state: {e}"))?;
        self.df_dec = self
            .plans
            .df_dec_plan
            .spawn()
            .map_err(|e| format!("failed to reset DF3 DF decoder state: {e}"))?;
        self.dsp.reset();
        self.dsp.init_norm_states(self.plans.config.nb_df);
        for slot in &mut self.rolling_spec_y {
            slot.fill(Complex32::new(0.0, 0.0));
        }
        for slot in &mut self.rolling_spec_x {
            slot.fill(Complex32::new(0.0, 0.0));
        }
        self.skip_counter = 0;
        Ok(())
    }

    /// 处理一个 10 ms（480 样本 @ 48 kHz）单声道子帧，返回本子帧的局部信噪比 `lsnr`（dB）。
    pub(crate) fn process_subframe(
        &mut self,
        input: &[f32],
        output: &mut [f32],
        run_df_stage: bool,
    ) -> Result<f32, String> {
        let cfg = &self.plans.config;
        if input.len() != cfg.hop_size || output.len() != cfg.hop_size {
            return Err(format!(
                "invalid DF3 subframe length: in={}, out={}, expected={}",
                input.len(),
                output.len(),
                cfg.hop_size
            ));
        }

        let mean_sq = input.iter().map(|s| s * s).sum::<f32>() / input.len() as f32;
        if mean_sq < DIGITAL_SILENCE_POWER_THRESH {
            self.skip_counter = self.skip_counter.saturating_add(1);
        } else {
            self.skip_counter = 0;
        }
        if self.skip_counter > DIGITAL_SILENCE_SKIP_FRAMES {
            output.fill(0.0);
            return Ok(-15.0);
        }

        self.dsp.analysis(input, &mut self.spec_cur)?;
        if let Some(mut recycled) = self.rolling_spec_y.pop_front() {
            recycled.copy_from_slice(&self.spec_cur);
            self.rolling_spec_y.push_back(recycled);
        }
        if let Some(mut recycled) = self.rolling_spec_x.pop_front() {
            recycled.copy_from_slice(&self.spec_cur);
            self.rolling_spec_x.push_back(recycled);
        }

        self.dsp
            .feat_erb(&self.spec_cur, cfg.alpha, &mut self.erb_feat);
        let (re_feat, im_feat) = self.cplx_feat.split_at_mut(cfg.nb_df);
        self.dsp
            .feat_cplx(&self.spec_cur[..cfg.nb_df], cfg.alpha, re_feat, im_feat);

        let erb_tensor = Tensor::from_shape(&[1, 1, 1, cfg.nb_erb], &self.erb_feat)
            .map_err(|e| format!("failed to build DF3 ERB tensor: {e}"))?;
        let cplx_tensor = Tensor::from_shape(&[1, 2, 1, cfg.nb_df], &self.cplx_feat)
            .map_err(|e| format!("failed to build DF3 complex tensor: {e}"))?;

        let mut enc_out = self
            .enc
            .run(tvec!(erb_tensor.into(), cplx_tensor.into()))
            .map_err(|e| format!("DF3 encoder inference failed: {e}"))?;

        // 输出顺序：["e0", "e1", "e2", "e3", "emb", "c0", "lsnr"]。
        let lsnr_tv = enc_out
            .pop()
            .ok_or_else(|| "missing DF3 lsnr output".to_string())?;
        let c0 = enc_out
            .pop()
            .ok_or_else(|| "missing DF3 c0 output".to_string())?;
        let emb = enc_out
            .pop()
            .ok_or_else(|| "missing DF3 emb output".to_string())?;
        let e3 = enc_out
            .pop()
            .ok_or_else(|| "missing DF3 e3 output".to_string())?;
        let e2 = enc_out
            .pop()
            .ok_or_else(|| "missing DF3 e2 output".to_string())?;
        let e1 = enc_out
            .pop()
            .ok_or_else(|| "missing DF3 e1 output".to_string())?;
        let e0 = enc_out
            .pop()
            .ok_or_else(|| "missing DF3 e0 output".to_string())?;

        let lsnr_plain = lsnr_tv
            .try_as_plain_ram()
            .map_err(|e| format!("invalid DF3 lsnr storage: {e}"))?;
        let raw_lsnr = *lsnr_plain
            .to_scalar::<f32>()
            .map_err(|e| format!("invalid DF3 lsnr scalar: {e}"))?;
        let lsnr = if raw_lsnr.is_finite() {
            raw_lsnr.clamp(-15.0, 35.0)
        } else {
            -15.0
        };

        let (apply_gains, apply_zero_mask, mut apply_df) = self.select_stages(lsnr);
        if !run_df_stage {
            apply_df = false;
        }

        let target_idx = cfg.df_order - 1;
        if apply_gains {
            let mut erb_out = self
                .erb_dec
                .run(tvec!(emb.clone(), e3, e2, e1, e0))
                .map_err(|e| format!("DF3 ERB decoder inference failed: {e}"))?;
            let mask_tv = erb_out
                .pop()
                .ok_or_else(|| "missing DF3 ERB mask output".to_string())?;
            let mask_plain = mask_tv
                .try_as_plain_ram()
                .map_err(|e| format!("invalid DF3 ERB mask storage: {e}"))?;
            let mask_slice = mask_plain
                .as_slice::<f32>()
                .map_err(|e| format!("invalid DF3 ERB mask slice: {e}"))?;
            if mask_slice.len() < cfg.nb_erb {
                return Err(format!(
                    "DF3 ERB mask length {} < {}",
                    mask_slice.len(),
                    cfg.nb_erb
                ));
            }
            if let Some(spec_y) = self.rolling_spec_y.get_mut(target_idx) {
                self.dsp.apply_mask(spec_y, &mask_slice[..cfg.nb_erb]);
            }
        } else if apply_zero_mask && let Some(spec_y) = self.rolling_spec_y.get_mut(target_idx) {
            spec_y.fill(Complex32::new(0.0, 0.0));
        }

        if let Some(spec_y) = self.rolling_spec_y.get(target_idx) {
            self.spec_enh.copy_from_slice(spec_y);
        }

        if apply_df {
            let mut df_out = self
                .df_dec
                .run(tvec!(emb, c0))
                .map_err(|e| format!("DF3 DF decoder inference failed: {e}"))?;
            let coefs_tv = df_out
                .pop()
                .ok_or_else(|| "missing DF3 DF coefs output".to_string())?;
            let coefs_plain = coefs_tv
                .try_as_plain_ram()
                .map_err(|e| format!("invalid DF3 DF coefs storage: {e}"))?;
            let coefs_slice = coefs_plain
                .as_slice::<f32>()
                .map_err(|e| format!("invalid DF3 DF coefs slice: {e}"))?;
            apply_deep_filter(
                &self.rolling_spec_x,
                coefs_slice,
                cfg.nb_df,
                cfg.df_order,
                &mut self.spec_enh,
            )?;
        }

        self.dsp.synthesis(&mut self.spec_enh, output)?;
        Ok(lsnr)
    }

    fn select_stages(&self, lsnr: f32) -> (bool, bool, bool) {
        if lsnr < self.min_db_thresh {
            (false, true, false)
        } else if lsnr > self.max_db_erb_thresh {
            (false, false, false)
        } else if lsnr > self.max_db_df_thresh {
            (true, false, false)
        } else {
            (true, false, true)
        }
    }
}

/// 复数深滤波：`coefs` 布局为 `[nb_df, df_order, 2]`（实部/虚部交织）。
fn apply_deep_filter(
    rolling_x: &VecDeque<Vec<Complex32>>,
    coefs: &[f32],
    nb_df: usize,
    df_order: usize,
    spec_out: &mut [Complex32],
) -> Result<(), String> {
    let expected = nb_df * df_order * 2;
    if coefs.len() < expected || rolling_x.len() < df_order || spec_out.len() < nb_df {
        return Err(format!(
            "DF3 deep filter shape mismatch: coefs={}, rolling_x={}, spec_out={}",
            coefs.len(),
            rolling_x.len(),
            spec_out.len()
        ));
    }
    for bin in &mut spec_out[..nb_df] {
        *bin = Complex32::new(0.0, 0.0);
    }
    for (t, spec_t) in rolling_x.iter().take(df_order).enumerate() {
        for f in 0..nb_df {
            let base = (f * df_order + t) * 2;
            let c = Complex32::new(coefs[base], coefs[base + 1]);
            spec_out[f] += spec_t[f] * c;
        }
    }
    Ok(())
}

/// 纯 Rust STFT/ISTFT、ERB 滤波器组与在线特征归一化状态。
#[derive(Clone)]
pub(crate) struct DfDspState {
    frame_size: usize,
    window_size: usize,
    fft_forward: Arc<dyn RealToComplex<f32>>,
    fft_inverse: Arc<dyn ComplexToReal<f32>>,
    window: Vec<f32>,
    wnorm: f32,
    erb: Vec<usize>,
    analysis_mem: Vec<f32>,
    synthesis_mem: Vec<f32>,
    fft_time_buf: Vec<f32>,
    analysis_scratch: Vec<Complex32>,
    synthesis_scratch: Vec<Complex32>,
    mean_norm_state: Vec<f32>,
    unit_norm_state: Vec<f32>,
}

impl DfDspState {
    pub(crate) fn new(
        sr: usize,
        fft_size: usize,
        hop_size: usize,
        nb_bands: usize,
        min_nb_freqs: usize,
    ) -> Self {
        let mut planner = RealFftPlanner::<f32>::new();
        let fft_forward = planner.plan_fft_forward(fft_size);
        let fft_inverse = planner.plan_fft_inverse(fft_size);
        let analysis_scratch = fft_forward.make_scratch_vec();
        let synthesis_scratch = fft_inverse.make_scratch_vec();

        let half = (fft_size / 2) as f64;
        let pi = std::f64::consts::PI;
        let mut window = vec![0.0_f32; fft_size];
        for (i, w) in window.iter_mut().enumerate() {
            let sin = (0.5 * pi * (i as f64 + 0.5) / half).sin();
            *w = (0.5 * pi * sin * sin).sin() as f32;
        }
        let wnorm = 1.0 / ((fft_size * fft_size) as f32 / (2 * hop_size) as f32);
        let erb = build_erb_fb(sr, fft_size, nb_bands, min_nb_freqs);

        Self {
            frame_size: hop_size,
            window_size: fft_size,
            fft_forward,
            fft_inverse,
            window,
            wnorm,
            erb,
            analysis_mem: vec![0.0; fft_size - hop_size],
            synthesis_mem: vec![0.0; fft_size - hop_size],
            fft_time_buf: vec![0.0; fft_size],
            analysis_scratch,
            synthesis_scratch,
            mean_norm_state: Vec::new(),
            unit_norm_state: Vec::new(),
        }
    }

    pub(crate) fn reset(&mut self) {
        self.analysis_mem.fill(0.0);
        self.synthesis_mem.fill(0.0);
    }

    pub(crate) fn init_norm_states(&mut self, nb_df_freqs: usize) {
        let nb_erb = self.erb.len();
        self.mean_norm_state.clear();
        self.mean_norm_state.reserve(nb_erb);
        let erb_step =
            (MEAN_NORM_INIT[1] - MEAN_NORM_INIT[0]) / (nb_erb.saturating_sub(1)).max(1) as f32;
        for i in 0..nb_erb {
            self.mean_norm_state
                .push(MEAN_NORM_INIT[0] + i as f32 * erb_step);
        }

        self.unit_norm_state.clear();
        self.unit_norm_state.reserve(nb_df_freqs);
        let unit_step =
            (UNIT_NORM_INIT[1] - UNIT_NORM_INIT[0]) / (nb_df_freqs.saturating_sub(1)).max(1) as f32;
        for i in 0..nb_df_freqs {
            self.unit_norm_state
                .push(UNIT_NORM_INIT[0] + i as f32 * unit_step);
        }
    }

    pub(crate) fn analysis(
        &mut self,
        input: &[f32],
        output: &mut [Complex32],
    ) -> Result<(), String> {
        let prefix = self.window_size - self.frame_size;
        for i in 0..prefix {
            self.fft_time_buf[i] = self.analysis_mem[i] * self.window[i];
        }
        for ((dst, &src), &w) in self.fft_time_buf[prefix..prefix + self.frame_size]
            .iter_mut()
            .zip(input.iter())
            .zip(&self.window[prefix..])
        {
            *dst = src * w;
        }

        let split = self.analysis_mem.len() - self.frame_size;
        if split > 0 {
            self.analysis_mem.rotate_left(self.frame_size);
        }
        self.analysis_mem[split..].copy_from_slice(input);

        self.fft_forward
            .process_with_scratch(&mut self.fft_time_buf, output, &mut self.analysis_scratch)
            .map_err(|e| format!("DF3 forward FFT failed: {e}"))?;
        let norm = self.wnorm;
        for bin in output.iter_mut() {
            *bin *= norm;
        }
        Ok(())
    }

    pub(crate) fn synthesis(
        &mut self,
        input: &mut [Complex32],
        output: &mut [f32],
    ) -> Result<(), String> {
        // realfft 要求实信号频谱的直流与奈奎斯特虚部严格为 0。
        if let Some(dc) = input.first_mut() {
            dc.im = 0.0;
        }
        if let Some(nyq) = input.last_mut() {
            nyq.im = 0.0;
        }
        self.fft_inverse
            .process_with_scratch(input, &mut self.fft_time_buf, &mut self.synthesis_scratch)
            .map_err(|e| format!("DF3 inverse FFT failed: {e}"))?;

        for (x, &w) in self.fft_time_buf.iter_mut().zip(self.window.iter()) {
            *x *= w;
        }
        for ((dst, &x), &mem) in output
            .iter_mut()
            .zip(&self.fft_time_buf[..self.frame_size])
            .zip(&self.synthesis_mem[..self.frame_size])
        {
            *dst = x + mem;
        }

        let split = self.synthesis_mem.len() - self.frame_size;
        if split > 0 {
            self.synthesis_mem.rotate_left(self.frame_size);
        }
        for i in 0..split {
            self.synthesis_mem[i] += self.fft_time_buf[self.frame_size + i];
        }
        let tail_len = self.synthesis_mem.len() - split;
        for i in 0..tail_len {
            self.synthesis_mem[split + i] = self.fft_time_buf[self.frame_size + split + i];
        }
        Ok(())
    }

    pub(crate) fn feat_erb(&mut self, spec: &[Complex32], alpha: f32, out: &mut [f32]) {
        let mut cursor = 0usize;
        for ((&band_size, out_b), state_b) in self
            .erb
            .iter()
            .zip(out.iter_mut())
            .zip(self.mean_norm_state.iter_mut())
        {
            let inv = 1.0 / band_size as f32;
            let mut power = 0.0_f32;
            for j in 0..band_size {
                let c = spec[cursor + j];
                power += (c.re * c.re + c.im * c.im) * inv;
            }
            cursor += band_size;
            let log_e = (power + 1e-10).log10() * 10.0;
            *state_b = log_e * (1.0 - alpha) + *state_b * alpha;
            *out_b = (log_e - *state_b) / 40.0;
        }
    }

    pub(crate) fn feat_cplx(
        &mut self,
        spec: &[Complex32],
        alpha: f32,
        out_re: &mut [f32],
        out_im: &mut [f32],
    ) {
        for (((&c, s), re), im) in spec
            .iter()
            .zip(self.unit_norm_state.iter_mut())
            .zip(out_re.iter_mut())
            .zip(out_im.iter_mut())
        {
            *s = c.norm() * (1.0 - alpha) + *s * alpha;
            let inv_sqrt = 1.0 / s.max(1e-12).sqrt();
            *re = c.re * inv_sqrt;
            *im = c.im * inv_sqrt;
        }
    }

    pub(crate) fn apply_mask(&self, spec: &mut [Complex32], gains: &[f32]) {
        let mut cursor = 0usize;
        for (&band_size, &gain) in self.erb.iter().zip(gains.iter()) {
            for j in 0..band_size {
                spec[cursor + j] *= gain;
            }
            cursor += band_size;
        }
    }

    #[cfg(test)]
    pub(crate) fn erb_bands(&self) -> &[usize] {
        &self.erb
    }

    #[cfg(test)]
    pub(crate) fn freq_size(&self) -> usize {
        self.window_size / 2 + 1
    }
}

fn freq2erb(freq_hz: f32) -> f32 {
    9.265 * (freq_hz / (24.7 * 9.265)).ln_1p()
}

fn erb2freq(n_erb: f32) -> f32 {
    24.7 * 9.265 * ((n_erb / 9.265).exp() - 1.0)
}

pub(crate) fn build_erb_fb(
    sr: usize,
    fft_size: usize,
    nb_bands: usize,
    min_nb_freqs: usize,
) -> Vec<usize> {
    let nyq_freq = sr / 2;
    let freq_width = sr as f32 / fft_size as f32;
    let erb_low = freq2erb(0.0);
    let erb_high = freq2erb(nyq_freq as f32);
    let step = (erb_high - erb_low) / nb_bands as f32;
    let min_nb_freqs = min_nb_freqs as i32;
    let mut erb = vec![0usize; nb_bands];
    let mut prev_freq = 0usize;
    let mut freq_over = 0i32;

    for (idx, slot) in erb.iter_mut().enumerate() {
        let f = erb2freq(erb_low + (idx + 1) as f32 * step);
        let fb = (f / freq_width).round() as usize;
        let mut nb_freqs = fb as i32 - prev_freq as i32 - freq_over;
        if nb_freqs < min_nb_freqs {
            freq_over = min_nb_freqs - nb_freqs;
            nb_freqs = min_nb_freqs;
        } else {
            freq_over = 0;
        }
        *slot = nb_freqs.max(1) as usize;
        prev_freq = fb;
    }
    if let Some(last) = erb.last_mut() {
        *last += 1;
    }
    let total: usize = erb.iter().sum();
    let expected = fft_size / 2 + 1;
    if total > expected
        && let Some(last) = erb.last_mut()
    {
        *last = last.saturating_sub(total - expected);
    }
    erb
}

fn calc_norm_alpha(sr: usize, hop_size: usize, tau: f32) -> f32 {
    let dt = hop_size as f32 / sr as f32;
    let alpha = (-dt / tau).exp();
    let mut rounded = 1.0_f32;
    let mut precision = 3u32;
    while rounded >= 1.0 && precision < 8 {
        let factor = 10_i32.pow(precision) as f32;
        rounded = (alpha * factor).round() / factor;
        precision += 1;
    }
    rounded
}

fn extract_archive(bytes: &[u8]) -> Result<Df3Archive, String> {
    let decoder = GzDecoder::new(Cursor::new(bytes));
    let mut archive = Archive::new(decoder);
    let mut enc = Vec::new();
    let mut erb_dec = Vec::new();
    let mut df_dec = Vec::new();
    let mut config_ini = String::new();

    let entries = archive
        .entries()
        .map_err(|e| format!("failed to read DF3 tar entries: {e}"))?;
    for entry_res in entries {
        let mut entry = entry_res.map_err(|e| format!("failed to read DF3 tar entry: {e}"))?;
        let path = entry
            .path()
            .map_err(|e| format!("invalid DF3 tar entry path: {e}"))?;
        let name = path
            .file_name()
            .and_then(|n| n.to_str())
            .unwrap_or_default()
            .to_string();
        match name.as_str() {
            "enc.onnx" => {
                entry
                    .read_to_end(&mut enc)
                    .map_err(|e| format!("failed to read enc.onnx: {e}"))?;
            }
            "erb_dec.onnx" => {
                entry
                    .read_to_end(&mut erb_dec)
                    .map_err(|e| format!("failed to read erb_dec.onnx: {e}"))?;
            }
            "df_dec.onnx" => {
                entry
                    .read_to_end(&mut df_dec)
                    .map_err(|e| format!("failed to read df_dec.onnx: {e}"))?;
            }
            "config.ini" => {
                entry
                    .read_to_string(&mut config_ini)
                    .map_err(|e| format!("failed to read config.ini: {e}"))?;
            }
            _ => {}
        }
    }

    if enc.is_empty() || erb_dec.is_empty() || df_dec.is_empty() || config_ini.is_empty() {
        return Err("DF3 archive missing required ONNX or config.ini entries".into());
    }
    let config = parse_config_ini(&config_ini)?;
    Ok(Df3Archive {
        config,
        enc,
        erb_dec,
        df_dec,
    })
}

fn parse_config_ini(raw: &str) -> Result<Df3Config, String> {
    let mut section = String::new();
    let mut model = String::new();
    let mut sr = None;
    let mut fft_size = None;
    let mut hop_size = None;
    let mut nb_erb = None;
    let mut min_nb_erb_freqs = None;
    let mut nb_df = None;
    let mut df_order = None;
    let mut df_lookahead = None;
    let mut conv_lookahead = None;
    let mut conv_ch = None;
    let mut norm_alpha = None;
    let mut norm_tau = None;

    for raw_line in raw.lines() {
        let line = raw_line.trim();
        if line.is_empty() || line.starts_with('#') || line.starts_with(';') {
            continue;
        }
        if let Some(rest) = line.strip_prefix('[')
            && let Some(name) = rest.strip_suffix(']')
        {
            section = name.trim().to_ascii_lowercase();
            continue;
        }
        let Some((k, v)) = line.split_once('=') else {
            continue;
        };
        let key = k.trim().to_ascii_lowercase();
        let val = v.trim();
        match (section.as_str(), key.as_str()) {
            ("train", "model") => model = val.to_ascii_lowercase(),
            ("df", "sr") => sr = val.parse().ok(),
            ("df", "fft_size") => fft_size = val.parse().ok(),
            ("df", "hop_size") => hop_size = val.parse().ok(),
            ("df", "nb_erb") => nb_erb = val.parse().ok(),
            ("df", "min_nb_erb_freqs") => min_nb_erb_freqs = val.parse().ok(),
            ("df", "nb_df") => nb_df = val.parse().ok(),
            ("df", "df_order") | ("deepfilternet", "df_order") if df_order.is_none() => {
                df_order = val.parse().ok();
            }
            ("df", "df_lookahead") | ("deepfilternet", "df_lookahead")
                if df_lookahead.is_none() =>
            {
                df_lookahead = val.parse().ok();
            }
            ("deepfilternet", "conv_lookahead") => conv_lookahead = val.parse().ok(),
            ("deepfilternet", "conv_ch") => conv_ch = val.parse().ok(),
            ("df", "norm_alpha") => norm_alpha = val.parse().ok(),
            ("df", "norm_tau") => norm_tau = val.parse().ok(),
            _ => {}
        }
    }

    if model != "deepfilternet3" {
        return Err(format!("unsupported DF model type: {model}"));
    }
    let sr = sr.ok_or_else(|| "missing df.sr in config.ini".to_string())?;
    let fft_size = fft_size.ok_or_else(|| "missing df.fft_size in config.ini".to_string())?;
    let hop_size = hop_size.ok_or_else(|| "missing df.hop_size in config.ini".to_string())?;
    if sr != DF3_SAMPLE_RATE_HZ || hop_size != DF3_HOP_SAMPLES || hop_size * 2 > fft_size {
        return Err(format!(
            "unsupported DF3 geometry: sr={sr}, fft_size={fft_size}, hop_size={hop_size}"
        ));
    }
    let nb_erb = nb_erb.ok_or_else(|| "missing df.nb_erb in config.ini".to_string())?;
    let min_nb_erb_freqs =
        min_nb_erb_freqs.ok_or_else(|| "missing df.min_nb_erb_freqs in config.ini".to_string())?;
    let nb_df = nb_df.ok_or_else(|| "missing df.nb_df in config.ini".to_string())?;
    let df_order = df_order.ok_or_else(|| "missing df_order in config.ini".to_string())?;
    let df_lookahead =
        df_lookahead.ok_or_else(|| "missing df_lookahead in config.ini".to_string())?;
    let conv_lookahead =
        conv_lookahead.ok_or_else(|| "missing conv_lookahead in config.ini".to_string())?;
    let conv_ch = conv_ch.ok_or_else(|| "missing conv_ch in config.ini".to_string())?;
    let alpha = match (norm_alpha, norm_tau) {
        (Some(a), _) => a,
        (None, Some(tau)) => calc_norm_alpha(sr, hop_size, tau),
        (None, None) => return Err("missing df.norm_alpha/norm_tau in config.ini".into()),
    };

    Ok(Df3Config {
        sr,
        fft_size,
        hop_size,
        n_freqs: fft_size / 2 + 1,
        nb_erb,
        min_nb_erb_freqs,
        nb_df,
        df_order,
        conv_lookahead,
        lookahead: conv_lookahead.max(df_lookahead),
        conv_ch,
        alpha,
    })
}

fn build_encoder(bytes: &[u8], cfg: &Df3Config) -> Result<TypedModel, String> {
    let mut cursor = Cursor::new(bytes);
    let mut model = tract_onnx::onnx()
        .with_ignore_output_shapes(true)
        .model_for_read(&mut cursor)
        .map_err(|e| format!("failed to parse enc.onnx: {e}"))?;
    let s = model.symbols.sym("S");
    let feat_erb = InferenceFact::dt_shape(f32::datum_type(), shapefactoid!(1, 1, s, (cfg.nb_erb)));
    let feat_spec = InferenceFact::dt_shape(f32::datum_type(), shapefactoid!(1, 2, s, (cfg.nb_df)));
    model = model
        .with_input_fact(0, feat_erb)
        .map_err(|e| format!("enc input 0 fact: {e}"))?
        .with_input_fact(1, feat_spec)
        .map_err(|e| format!("enc input 1 fact: {e}"))?
        .with_input_names(["feat_erb", "feat_spec"])
        .map_err(|e| format!("enc input names: {e}"))?
        .with_outputs_by_name(["e0", "e1", "e2", "e3", "emb", "c0", "lsnr"])
        .map_err(|e| format!("enc output names: {e}"))?;
    model
        .analyse(true)
        .map_err(|e| format!("enc analyse: {e}"))?;
    let mut typed = model
        .into_typed()
        .map_err(|e| format!("enc into_typed: {e}"))?;
    typed
        .declutter()
        .map_err(|e| format!("enc declutter: {e}"))?;
    let pulsed = PulsedModel::new(&typed, s, &1.to_dim()).map_err(|e| format!("enc pulse: {e}"))?;
    pulsed
        .into_typed()
        .map_err(|e| format!("enc pulsed into_typed: {e}"))?
        .into_optimized()
        .map_err(|e| format!("enc optimize: {e}"))
}

fn build_erb_decoder(bytes: &[u8], cfg: &Df3Config) -> Result<TypedModel, String> {
    let mut cursor = Cursor::new(bytes);
    let mut model = tract_onnx::onnx()
        .with_ignore_output_shapes(true)
        .model_for_read(&mut cursor)
        .map_err(|e| format!("failed to parse erb_dec.onnx: {e}"))?;
    let s = model.symbols.sym("S");
    let ch = cfg.conv_ch;
    let n_hidden = ch * cfg.nb_erb / 4;
    let e3f = cfg.nb_erb / 4;
    let e1f = cfg.nb_erb / 2;

    let emb = InferenceFact::dt_shape(f32::datum_type(), shapefactoid!(1, s, n_hidden));
    let e3 = InferenceFact::dt_shape(f32::datum_type(), shapefactoid!(1, ch, s, e3f));
    let e2 = InferenceFact::dt_shape(f32::datum_type(), shapefactoid!(1, ch, s, e3f));
    let e1 = InferenceFact::dt_shape(f32::datum_type(), shapefactoid!(1, ch, s, e1f));
    let e0 = InferenceFact::dt_shape(f32::datum_type(), shapefactoid!(1, ch, s, (cfg.nb_erb)));

    model = model
        .with_input_fact(0, emb)
        .map_err(|e| format!("erb_dec input 0 fact: {e}"))?
        .with_input_fact(1, e3)
        .map_err(|e| format!("erb_dec input 1 fact: {e}"))?
        .with_input_fact(2, e2)
        .map_err(|e| format!("erb_dec input 2 fact: {e}"))?
        .with_input_fact(3, e1)
        .map_err(|e| format!("erb_dec input 3 fact: {e}"))?
        .with_input_fact(4, e0)
        .map_err(|e| format!("erb_dec input 4 fact: {e}"))?
        .with_input_names(["emb", "e3", "e2", "e1", "e0"])
        .map_err(|e| format!("erb_dec input names: {e}"))?;
    model
        .analyse(true)
        .map_err(|e| format!("erb_dec analyse: {e}"))?;
    let mut typed = model
        .into_typed()
        .map_err(|e| format!("erb_dec into_typed: {e}"))?;
    typed
        .declutter()
        .map_err(|e| format!("erb_dec declutter: {e}"))?;
    let pulsed =
        PulsedModel::new(&typed, s, &1.to_dim()).map_err(|e| format!("erb_dec pulse: {e}"))?;
    pulsed
        .into_typed()
        .map_err(|e| format!("erb_dec pulsed into_typed: {e}"))?
        .into_optimized()
        .map_err(|e| format!("erb_dec optimize: {e}"))
}

fn build_df_decoder(bytes: &[u8], cfg: &Df3Config) -> Result<TypedModel, String> {
    let mut cursor = Cursor::new(bytes);
    let mut model = tract_onnx::onnx()
        .with_ignore_output_shapes(true)
        .model_for_read(&mut cursor)
        .map_err(|e| format!("failed to parse df_dec.onnx: {e}"))?;
    let s = model.symbols.sym("S");
    let ch = cfg.conv_ch;
    let n_hidden = ch * cfg.nb_erb / 4;

    let emb = InferenceFact::dt_shape(f32::datum_type(), shapefactoid!(1, s, n_hidden));
    let c0 = InferenceFact::dt_shape(f32::datum_type(), shapefactoid!(1, ch, s, (cfg.nb_df)));

    model = model
        .with_input_fact(0, emb)
        .map_err(|e| format!("df_dec input 0 fact: {e}"))?
        .with_input_fact(1, c0)
        .map_err(|e| format!("df_dec input 1 fact: {e}"))?
        .with_input_names(["emb", "c0"])
        .map_err(|e| format!("df_dec input names: {e}"))?
        .with_outputs_by_name(["coefs"])
        .map_err(|e| format!("df_dec output names: {e}"))?;
    model
        .analyse(true)
        .map_err(|e| format!("df_dec analyse: {e}"))?;
    let mut typed = model
        .into_typed()
        .map_err(|e| format!("df_dec into_typed: {e}"))?;
    typed
        .declutter()
        .map_err(|e| format!("df_dec declutter: {e}"))?;
    let pulsed =
        PulsedModel::new(&typed, s, &1.to_dim()).map_err(|e| format!("df_dec pulse: {e}"))?;
    pulsed
        .into_typed()
        .map_err(|e| format!("df_dec pulsed into_typed: {e}"))?
        .into_optimized()
        .map_err(|e| format!("df_dec optimize: {e}"))
}

/// 降噪引擎内部工作模式（供状态查询与测试验证）。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DenoiserRuntimeMode {
    Disabled,
    Loading,
    Full,
    ErbOnly,
    DegradedPassthrough,
}

/// 可注入测试替身的降噪后端抽象，生产路径为 `Df3Engine`。
pub(crate) trait DenoiseBackend: Send {
    fn process_subframe(
        &mut self,
        input: &[f32],
        output: &mut [f32],
        run_df_stage: bool,
    ) -> Result<f32, String>;
    fn reset_df_decoder(&mut self) -> Result<(), String>;
    fn reset_all(&mut self) -> Result<(), String>;
}

impl DenoiseBackend for Df3Engine {
    fn process_subframe(
        &mut self,
        input: &[f32],
        output: &mut [f32],
        run_df_stage: bool,
    ) -> Result<f32, String> {
        Df3Engine::process_subframe(self, input, output, run_df_stage)
    }

    fn reset_df_decoder(&mut self) -> Result<(), String> {
        Df3Engine::reset_df_decoder(self)
    }

    fn reset_all(&mut self) -> Result<(), String> {
        Df3Engine::reset_all(self)
    }
}

type BackendFactory = Box<dyn Fn() -> Result<Box<dyn DenoiseBackend>, String> + Send + Sync>;
type LoaderMessage = (u64, Result<Box<dyn DenoiseBackend>, String>);
type LoaderReceiver = Receiver<LoaderMessage>;

enum SlotState {
    Disabled,
    Loading,
    Active {
        backend: Box<dyn DenoiseBackend>,
        erb_only: bool,
        overload_strikes: usize,
        recovery_streak: usize,
    },
    DegradedPassthrough,
}

enum TransitionKind {
    /// 从透传平滑切入降噪输出（异步加载完成）。
    PassthroughToActive,
    /// 从降噪平滑切回透传（关闭卸载或退化透传），完成本子帧交叉淡化后异步释放旧模型。
    RetiringToPassthrough(Box<dyn DenoiseBackend>, bool),
    /// ERB 粗降噪与完整 DF3 之间切换（保留旧模式样本做 10 ms 交叉淡化）。
    BlendFromPrevSample(f32),
}

/// Slot 2 降噪控制器：管理异步加载/卸载、10 ms 交叉淡化与两级实时过载看门狗。
pub(crate) struct DenoiserSlot {
    enabled: bool,
    generation: u64,
    state: SlotState,
    loader_rx: Option<LoaderReceiver>,
    transition: Option<TransitionKind>,
    last_output_sample: f32,
    factory: Arc<BackendFactory>,
    budget: Duration,
    strike_limit: usize,
    recovery_streak_limit: usize,
    subframe_buf: [f32; DF3_HOP_SAMPLES],
    alt_buf: [f32; DF3_HOP_SAMPLES],
}

impl DenoiserSlot {
    pub(crate) fn new(enabled: bool) -> Self {
        let factory: Arc<BackendFactory> = Arc::new(Box::new(|| {
            Df3Engine::build_default().map(|engine| Box::new(engine) as Box<dyn DenoiseBackend>)
        }));
        Self::with_factory(enabled, factory, OVERLOAD_BUDGET, OVERLOAD_STRIKE_LIMIT)
    }

    pub(crate) fn with_factory(
        enabled: bool,
        factory: Arc<BackendFactory>,
        budget: Duration,
        strike_limit: usize,
    ) -> Self {
        Self::with_factory_and_recovery(
            enabled,
            factory,
            budget,
            strike_limit,
            RECOVERY_STREAK_LIMIT,
        )
    }

    pub(crate) fn with_factory_and_recovery(
        enabled: bool,
        factory: Arc<BackendFactory>,
        budget: Duration,
        strike_limit: usize,
        recovery_streak_limit: usize,
    ) -> Self {
        let mut slot = Self {
            enabled: false,
            generation: 0,
            state: SlotState::Disabled,
            loader_rx: None,
            transition: None,
            last_output_sample: 0.0,
            factory,
            budget,
            strike_limit: strike_limit.max(1),
            recovery_streak_limit: recovery_streak_limit.max(1),
            subframe_buf: [0.0; DF3_HOP_SAMPLES],
            alt_buf: [0.0; DF3_HOP_SAMPLES],
        };
        if enabled {
            slot.set_enabled(true);
        }
        slot
    }

    pub(crate) fn is_enabled(&self) -> bool {
        self.enabled
    }

    pub(crate) fn runtime_mode(&self) -> DenoiserRuntimeMode {
        match &self.state {
            SlotState::Disabled => DenoiserRuntimeMode::Disabled,
            SlotState::Loading => DenoiserRuntimeMode::Loading,
            SlotState::Active {
                erb_only: false, ..
            } => DenoiserRuntimeMode::Full,
            SlotState::Active { erb_only: true, .. } => DenoiserRuntimeMode::ErbOnly,
            SlotState::DegradedPassthrough => DenoiserRuntimeMode::DegradedPassthrough,
        }
    }

    /// 开关降噪：开启时后台异步加载模型；关闭时安排 10 ms 淡出并在后台释放内存。
    pub(crate) fn set_enabled(&mut self, enabled: bool) {
        if self.enabled == enabled {
            return;
        }
        self.enabled = enabled;
        self.generation = self.generation.wrapping_add(1);
        self.discard_pending_transition_backend();

        if enabled {
            self.state = SlotState::Loading;
            self.ensure_loader_spawned();
        } else {
            let prev = std::mem::replace(&mut self.state, SlotState::Disabled);
            if let SlotState::Active {
                backend, erb_only, ..
            } = prev
            {
                self.transition = Some(TransitionKind::RetiringToPassthrough(backend, !erb_only));
            }
        }
    }

    /// 会话重启或编解码切换时重置模型内部状态；若此前处于过载退化态则尝试恢复完整 DF3。
    pub(crate) fn reset_for_session(&mut self, drop_immediately: bool) {
        self.poll_loader();
        if drop_immediately {
            self.discard_pending_transition_backend();
        }
        if !self.enabled {
            self.last_output_sample = 0.0;
            return;
        }
        match &mut self.state {
            SlotState::Active {
                backend,
                erb_only,
                overload_strikes,
                recovery_streak,
            } => {
                *overload_strikes = 0;
                *recovery_streak = 0;
                let was_erb_only = *erb_only;
                if let Err(err) = backend.reset_all() {
                    crate::log_warn!(error = err; "failed to reset DF3 state; degrading to passthrough");
                    self.transition_active_to_passthrough(drop_immediately);
                } else if was_erb_only {
                    *erb_only = false;
                    self.transition =
                        Some(TransitionKind::BlendFromPrevSample(self.last_output_sample));
                }
            }
            SlotState::DegradedPassthrough => {
                self.generation = self.generation.wrapping_add(1);
                self.state = SlotState::Loading;
                self.ensure_loader_spawned();
            }
            SlotState::Loading | SlotState::Disabled => {}
        }
        self.last_output_sample = 0.0;
    }

    /// 从 ERB 粗降噪恢复至完整 DF3：重置 `df_dec` 状态并触发 10 ms 短交叉淡化。
    pub(crate) fn recover_full_stage(&mut self) -> bool {
        self.poll_loader();
        let SlotState::Active {
            backend,
            erb_only,
            overload_strikes,
            recovery_streak,
        } = &mut self.state
        else {
            return false;
        };
        if !*erb_only {
            return false;
        }
        match backend.reset_df_decoder() {
            Ok(()) => {
                *erb_only = false;
                *overload_strikes = 0;
                *recovery_streak = 0;
                self.transition =
                    Some(TransitionKind::BlendFromPrevSample(self.last_output_sample));
                crate::log_info!("DF3 recovered from ERB-only stage to full deep filtering");
                true
            }
            Err(err) => {
                crate::log_warn!(error = err; "failed to reset DF3 df_dec state; degrading to passthrough");
                self.transition_active_to_passthrough(false);
                false
            }
        }
    }

    /// 轮询后台加载结果（非阻塞）；就绪后立即切入并安排 10 ms 交叉淡化。
    pub(crate) fn poll_loader(&mut self) {
        let Some(rx) = &self.loader_rx else {
            return;
        };
        match rx.try_recv() {
            Ok((generation, result)) => {
                self.loader_rx = None;
                self.finish_loader_result(generation, result);
            }
            Err(TryRecvError::Empty) => {}
            Err(TryRecvError::Disconnected) => {
                self.loader_rx = None;
                if self.enabled && matches!(self.state, SlotState::Loading) {
                    crate::log_warn!(
                        "DF3 background loader exited unexpectedly; degrading to passthrough"
                    );
                    self.state = SlotState::DegradedPassthrough;
                }
            }
        }
    }

    #[cfg(test)]
    pub(crate) fn wait_for_load(&mut self, timeout: Duration) -> bool {
        let Some(rx) = self.loader_rx.take() else {
            return matches!(self.state, SlotState::Active { .. });
        };
        match rx.recv_timeout(timeout) {
            Ok((generation, result)) => {
                self.finish_loader_result(generation, result);
                matches!(self.state, SlotState::Active { .. })
            }
            Err(_) => {
                self.loader_rx = Some(rx);
                false
            }
        }
    }

    fn finish_loader_result(&mut self, _gen: u64, result: Result<Box<dyn DenoiseBackend>, String>) {
        if !self.enabled {
            if let Ok(backend) = result {
                drop_backend_async(backend);
            }
            return;
        }
        match result {
            Ok(backend) => {
                // 即使期间经历过快速关/开连点，只要当前仍需开启，复用刚构建好的实例可免去重复编译。
                self.state = SlotState::Active {
                    backend,
                    erb_only: false,
                    overload_strikes: 0,
                    recovery_streak: 0,
                };
                self.transition = Some(TransitionKind::PassthroughToActive);
            }
            Err(err) => {
                crate::log_warn!(error = err; "DF3 model initialization failed; degrading to passthrough");
                self.state = SlotState::DegradedPassthrough;
            }
        }
    }

    fn ensure_loader_spawned(&mut self) {
        if self.loader_rx.is_some() {
            return;
        }
        let (tx, rx) = bounded(1);
        let factory = Arc::clone(&self.factory);
        let generation = self.generation;
        match thread::Builder::new()
            .name("voice-df3-loader".into())
            .spawn(move || {
                let result = (factory)();
                let _ = tx.send((generation, result));
            }) {
            Ok(_) => {
                self.loader_rx = Some(rx);
            }
            Err(err) => {
                crate::log_warn!(error = err.to_string(); "failed to spawn DF3 loader thread; degrading to passthrough");
                self.state = SlotState::DegradedPassthrough;
            }
        }
    }

    fn discard_pending_transition_backend(&mut self) {
        if let Some(TransitionKind::RetiringToPassthrough(backend, _)) = self.transition.take() {
            drop_backend_async(backend);
        }
    }

    fn transition_active_to_passthrough(&mut self, drop_immediately: bool) {
        let prev = std::mem::replace(&mut self.state, SlotState::DegradedPassthrough);
        if let SlotState::Active {
            backend, erb_only, ..
        } = prev
        {
            if drop_immediately {
                drop_backend_async(backend);
            } else {
                self.transition = Some(TransitionKind::RetiringToPassthrough(backend, !erb_only));
            }
        }
    }

    /// 处理一个 10 ms（480 样本）子帧并累积计时（供整 20 ms 帧看门狗判定），返回本子帧 `lsnr`。
    pub(crate) fn process_subframe(&mut self, subframe: &mut [f32]) -> (Option<f32>, Duration) {
        self.poll_loader();
        if subframe.len() != DF3_HOP_SAMPLES {
            return (None, Duration::ZERO);
        }

        // 若有待退出的旧模型，在本 10 ms 子帧完成「旧降噪 → 透传」交叉淡化后异步释放内存。
        if matches!(
            self.transition,
            Some(TransitionKind::RetiringToPassthrough(..))
        ) && let Some(TransitionKind::RetiringToPassthrough(mut retiring, run_df)) =
            self.transition.take()
        {
            self.alt_buf.copy_from_slice(subframe);
            if retiring
                .process_subframe(&self.alt_buf, &mut self.subframe_buf, run_df)
                .is_ok()
            {
                crossfade_into(subframe, &self.subframe_buf, &self.alt_buf);
            } else {
                crossfade_from_edge(subframe, self.last_output_sample);
            }
            drop_backend_async(retiring);
            self.last_output_sample = subframe[DF3_HOP_SAMPLES - 1];
            return (None, Duration::ZERO);
        }

        let SlotState::Active {
            backend, erb_only, ..
        } = &mut self.state
        else {
            self.last_output_sample = subframe[DF3_HOP_SAMPLES - 1];
            return (None, Duration::ZERO);
        };

        let run_df = !*erb_only;
        self.alt_buf.copy_from_slice(subframe);
        let started = Instant::now();
        let outcome = backend.process_subframe(&self.alt_buf, &mut self.subframe_buf, run_df);
        let elapsed = started.elapsed();

        match outcome {
            Ok(lsnr) => {
                match self.transition.take() {
                    Some(TransitionKind::PassthroughToActive) => {
                        crossfade_into(subframe, &self.alt_buf, &self.subframe_buf);
                    }
                    Some(TransitionKind::BlendFromPrevSample(prev_sample)) => {
                        subframe.copy_from_slice(&self.subframe_buf);
                        crossfade_from_edge(subframe, prev_sample);
                    }
                    Some(TransitionKind::RetiringToPassthrough(b, _)) => {
                        drop_backend_async(b);
                        subframe.copy_from_slice(&self.subframe_buf);
                    }
                    None => {
                        subframe.copy_from_slice(&self.subframe_buf);
                    }
                }
                self.last_output_sample = subframe[DF3_HOP_SAMPLES - 1];
                (Some(lsnr), elapsed)
            }
            Err(err) => {
                crate::log_warn!(error = err; "DF3 subframe inference failed; degrading to passthrough");
                crossfade_from_edge(subframe, self.last_output_sample);
                self.last_output_sample = subframe[DF3_HOP_SAMPLES - 1];
                self.transition_active_to_passthrough(true);
                (None, elapsed)
            }
        }
    }

    /// 在 20 ms 帧边界记录推理耗时并执行两级过载退化与自动恢复看门狗。
    pub(crate) fn record_frame_elapsed(&mut self, frame_elapsed: Duration) {
        let should_recover = {
            let SlotState::Active {
                erb_only,
                overload_strikes,
                recovery_streak,
                ..
            } = &mut self.state
            else {
                return;
            };

            if frame_elapsed > self.budget {
                *recovery_streak = 0;
                *overload_strikes = overload_strikes.saturating_add(1);
                if *overload_strikes >= self.strike_limit {
                    if !*erb_only {
                        *erb_only = true;
                        *overload_strikes = 0;
                        self.transition =
                            Some(TransitionKind::BlendFromPrevSample(self.last_output_sample));
                        crate::log_warn!(
                            elapsed_ms = frame_elapsed.as_millis() as u64;
                            "DF3 inference exceeded real-time budget; degrading to ERB-only stage"
                        );
                    } else {
                        crate::log_warn!(
                            elapsed_ms = frame_elapsed.as_millis() as u64;
                            "DF3 ERB-only stage exceeded real-time budget; degrading to passthrough"
                        );
                        self.transition_active_to_passthrough(false);
                    }
                }
                false
            } else {
                *overload_strikes = 0;
                if *erb_only && frame_elapsed <= self.budget / 2 {
                    *recovery_streak = recovery_streak.saturating_add(1);
                    *recovery_streak >= self.recovery_streak_limit
                } else {
                    *recovery_streak = 0;
                    false
                }
            }
        };

        if should_recover {
            let _ = self.recover_full_stage();
        }
    }
}

impl Drop for DenoiserSlot {
    fn drop(&mut self) {
        self.discard_pending_transition_backend();
        let prev = std::mem::replace(&mut self.state, SlotState::Disabled);
        if let SlotState::Active { backend, .. } = prev {
            drop_backend_async(backend);
        }
    }
}

fn drop_backend_async(backend: Box<dyn DenoiseBackend>) {
    // 线程创建失败时闭包本身会随返回值在当前线程立即销毁，同样安全释放 `backend`。
    let _ = thread::Builder::new()
        .name("voice-df3-drop".into())
        .spawn(move || drop(backend));
}

/// 10 ms（480 样本）线性交叉淡化：`out[i] = old[i] * (1 - alpha) + new[i] * alpha`。
fn crossfade_into(out: &mut [f32], old: &[f32], new: &[f32]) {
    let len = out.len().min(old.len()).min(new.len());
    let denom = len.saturating_sub(1).max(1) as f32;
    for i in 0..len {
        let alpha = i as f32 / denom;
        out[i] = old[i] * (1.0 - alpha) + new[i] * alpha;
    }
}

/// 在无法运行旧后端的突变边界，从上一输出边缘样本平滑过渡到当前新信号（10 ms）。
fn crossfade_from_edge(out: &mut [f32], prev_edge: f32) {
    let len = out.len();
    let denom = len.saturating_sub(1).max(1) as f32;
    for (i, sample) in out.iter_mut().enumerate() {
        let alpha = i as f32 / denom;
        *sample = prev_edge * (1.0 - alpha) + *sample * alpha;
    }
}

#[cfg(test)]
pub(crate) fn shared_test_df3_plans() -> Arc<Df3Plans> {
    use std::sync::OnceLock;
    static PLANS: OnceLock<Arc<Df3Plans>> = OnceLock::new();
    Arc::clone(
        PLANS.get_or_init(|| {
            Arc::new(Df3Plans::build_default().expect("embedded DF3 model must load"))
        }),
    )
}

#[cfg(test)]
pub(crate) fn new_test_df3_slot(enabled: bool) -> DenoiserSlot {
    let factory: Arc<BackendFactory> = Arc::new(Box::new(|| {
        Df3Engine::new(shared_test_df3_plans())
            .map(|engine| Box::new(engine) as Box<dyn DenoiseBackend>)
    }));
    DenoiserSlot::with_factory(enabled, factory, OVERLOAD_BUDGET, OVERLOAD_STRIKE_LIMIT)
}

#[cfg(test)]
pub(crate) fn synthetic_speech_stream(num_subframes: usize, amplitude: f32) -> Vec<f32> {
    tests::synthetic_speech_stream(num_subframes, amplitude)
}

#[cfg(test)]
mod tests {
    use super::*;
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

    /// 合成相位连续的拟真音节人声流（含声门脉冲谐波、F1/F2/F3 共振峰与辅音气音），用于离线单测。
    pub(crate) fn synthetic_speech_stream(num_subframes: usize, amplitude: f32) -> Vec<f32> {
        let total = num_subframes * DF3_HOP_SAMPLES;
        let mut out = Vec::with_capacity(total);
        // 3 个共振峰一阶/二阶简易谐振器状态（2 极点带通），由相位连续的锯齿声门波 + 轻气音激励。
        let mut phase = 0.0_f64;
        let mut rng = 0x9E37_79B9_u32;
        let mut y1 = [0.0_f64; 3];
        let mut y2 = [0.0_f64; 3];

        for i in 0..total {
            let t_sec = i as f64 / 48_000.0;
            // 每 0.36 s 一个音节：前 0.04 s 轻气音起音，0.04..0.24 s 浊音元音，0.24..0.36 s 短停顿。
            let cyc = t_sec % 0.36;
            let syl = (t_sec / 0.36) as usize;
            let f0 = 130.0 + 22.0 * ((syl as f64) * 1.1).sin() + 18.0 * (cyc / 0.36 - 0.5);
            phase += f0 / 48_000.0;
            if phase >= 1.0 {
                phase -= 1.0;
            }
            // Rosenberg 近似声门波（富含 100 Hz – 5 kHz 谐波）。
            let glottal = if phase < 0.4 {
                0.5 * (1.0 - (std::f64::consts::PI * phase / 0.4).cos())
            } else if phase < 0.56 {
                (std::f64::consts::PI * (phase - 0.4) / 0.32).cos()
            } else {
                0.0
            };
            // 声门辐射差分强调高频谐波。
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

            // 音节间动态切换元音 F1 / F2 / F3 / F4 共振峰，叠加轻度直通声门谱斜率模拟真实人声宽带谐波。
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
        // Vorbis 窗 STFT/ISTFT 有固定 480 样本（1 hop）分析合成延迟。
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

        // 1. 稳态宽带底噪段应被大幅压制，同时返回负值 lsnr。
        let mut noise_out_rms = 0.0_f32;
        let mut noise_in_rms = 0.0_f32;
        let mut last_noise_lsnr = 0.0_f32;
        for idx in 0..40 {
            let noise = broadband_noise(&mut seed, 0.08, DF3_HOP_SAMPLES);
            let lsnr = engine.process_subframe(&noise, &mut out, true).unwrap();
            if idx >= 20 {
                noise_in_rms += rms(&noise);
                noise_out_rms += rms(&out);
                last_noise_lsnr = lsnr;
            }
        }
        assert!(
            noise_out_rms < noise_in_rms * 0.2,
            "DF3 should crush broadband noise: in={noise_in_rms}, out={noise_out_rms}"
        );
        assert!(
            last_noise_lsnr < 0.0,
            "pure noise should yield negative lsnr, got {last_noise_lsnr}"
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
            let _ = engine.process_subframe(input, &mut out, true).unwrap();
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
            let lsnr = engine.process_subframe(&noisy, &mut out, true).unwrap();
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
    fn real_df3_preserves_quiet_dynamic_microphone_at_minus_45_dbfs() {
        let mut engine = Df3Engine::new(shared_test_df3_plans()).unwrap();
        let mut out = [0.0_f32; DF3_HOP_SAMPLES];
        let base = synthetic_speech_stream(120, 1.0);
        let base_rms = rms(&base);
        // 精确缩放到约 -45 dBFS（RMS ≈ 0.0056）模拟极轻动圈耳麦。
        let scale = 0.0056 / base_rms.max(1e-6);
        let quiet: Vec<f32> = base.iter().map(|&s| s * scale).collect();

        let mut out_rms_sum = 0.0_f32;
        let mut in_rms_sum = 0.0_f32;
        let mut max_lsnr = -15.0_f32;
        for (idx, chunk) in quiet.as_chunks::<DF3_HOP_SAMPLES>().0.iter().enumerate() {
            let lsnr = engine.process_subframe(chunk, &mut out, true).unwrap();
            if idx >= 10 {
                in_rms_sum += rms(chunk);
                out_rms_sum += rms(&out);
                max_lsnr = max_lsnr.max(lsnr);
            }
        }
        assert!(
            out_rms_sum > in_rms_sum * 0.65,
            "quiet -45 dBFS speech should survive DF3 without being swallowed: in={in_rms_sum}, out={out_rms_sum}"
        );
        assert!(
            max_lsnr > 5.0,
            "quiet -45 dBFS speech should still yield positive lsnr, got {max_lsnr}"
        );

        // 同时验证默认构造路径（无测试缓存）在关闭态零开销实例化。
        let idle_slot = DenoiserSlot::new(false);
        assert_eq!(idle_slot.runtime_mode(), DenoiserRuntimeMode::Disabled);
        let default_engine = Df3Engine::build_default().unwrap();
        assert_eq!(default_engine.plans.config.sr, DF3_SAMPLE_RATE_HZ);
    }

    struct StubBackend {
        gain_full: f32,
        gain_erb: f32,
        df_resets: Arc<AtomicUsize>,
        all_resets: Arc<AtomicUsize>,
        last_run_df: Arc<AtomicUsize>,
    }

    impl DenoiseBackend for StubBackend {
        fn process_subframe(
            &mut self,
            input: &[f32],
            output: &mut [f32],
            run_df_stage: bool,
        ) -> Result<f32, String> {
            self.last_run_df
                .store(usize::from(run_df_stage), Ordering::SeqCst);
            let g = if run_df_stage {
                self.gain_full
            } else {
                self.gain_erb
            };
            for (dst, &src) in output.iter_mut().zip(input.iter()) {
                *dst = src * g;
            }
            Ok(if run_df_stage { 12.0 } else { 8.0 })
        }

        fn reset_df_decoder(&mut self) -> Result<(), String> {
            self.df_resets.fetch_add(1, Ordering::SeqCst);
            Ok(())
        }

        fn reset_all(&mut self) -> Result<(), String> {
            self.all_resets.fetch_add(1, Ordering::SeqCst);
            Ok(())
        }
    }

    #[test]
    fn two_stage_overload_watchdog_degrades_recovers_and_crossfades_smoothly() {
        let df_resets = Arc::new(AtomicUsize::new(0));
        let all_resets = Arc::new(AtomicUsize::new(0));
        let last_run_df = Arc::new(AtomicUsize::new(9));

        let factory: Arc<BackendFactory> = {
            let df_resets = Arc::clone(&df_resets);
            let all_resets = Arc::clone(&all_resets);
            let last_run_df = Arc::clone(&last_run_df);
            Arc::new(Box::new(move || {
                Ok(Box::new(StubBackend {
                    gain_full: 0.2,
                    gain_erb: 0.5,
                    df_resets: Arc::clone(&df_resets),
                    all_resets: Arc::clone(&all_resets),
                    last_run_df: Arc::clone(&last_run_df),
                }) as Box<dyn DenoiseBackend>)
            }))
        };

        let mut slot =
            DenoiserSlot::with_factory_and_recovery(true, factory, Duration::from_millis(18), 3, 4);
        assert!(slot.wait_for_load(Duration::from_secs(2)));
        assert_eq!(slot.runtime_mode(), DenoiserRuntimeMode::Full);

        // 切入首帧应执行 10 ms 交叉淡化：首样本接近原始 1.0，末样本接近降噪 0.2。
        let mut frame = vec![1.0_f32; DF3_HOP_SAMPLES];
        let (lsnr, _) = slot.process_subframe(&mut frame);
        assert_eq!(lsnr, Some(12.0));
        assert!((frame[0] - 1.0).abs() < 1e-3);
        assert!((frame[DF3_HOP_SAMPLES - 1] - 0.2).abs() < 1e-3);

        // 连续 3 帧超时触发一级退化：Full -> ErbOnly。
        for _ in 0..3 {
            slot.record_frame_elapsed(Duration::from_millis(25));
        }
        assert_eq!(slot.runtime_mode(), DenoiserRuntimeMode::ErbOnly);
        let mut erb_frame = vec![1.0_f32; DF3_HOP_SAMPLES];
        let (lsnr_erb, _) = slot.process_subframe(&mut erb_frame);
        assert_eq!(lsnr_erb, Some(8.0));
        assert_eq!(last_run_df.load(Ordering::SeqCst), 0);

        // 连续 4 帧低于半预算自动从 ERB 粗降噪恢复完整 DF3，同时必须重置 df_dec 状态并施加短交叉淡化。
        for _ in 0..4 {
            slot.record_frame_elapsed(Duration::from_millis(4));
        }
        assert_eq!(slot.runtime_mode(), DenoiserRuntimeMode::Full);
        assert_eq!(df_resets.load(Ordering::SeqCst), 1);

        // 再次一级退化后继续连续 3 帧超时触发二级退化：ErbOnly -> DegradedPassthrough。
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

        // 退化透传首子帧应从旧 ERB 输出（0.5）平滑交叉淡化到透传（1.0）且 lsnr = None。
        let mut retire_frame = vec![1.0_f32; DF3_HOP_SAMPLES];
        let (lsnr_retire, _) = slot.process_subframe(&mut retire_frame);
        assert_eq!(lsnr_retire, None);
        assert!((retire_frame[0] - 0.5).abs() < 1e-3);
        assert!((retire_frame[DF3_HOP_SAMPLES - 1] - 1.0).abs() < 1e-3);

        // 会话重置恢复重新加载完整 DF3。
        slot.reset_for_session(false);
        assert_eq!(slot.runtime_mode(), DenoiserRuntimeMode::Loading);
        assert!(slot.wait_for_load(Duration::from_secs(2)));
        assert_eq!(slot.runtime_mode(), DenoiserRuntimeMode::Full);
    }

    #[test]
    fn rapid_toggle_and_init_failure_degrade_safely() {
        let factory: Arc<BackendFactory> =
            Arc::new(Box::new(|| Err("simulated init error".into())));
        let mut slot = DenoiserSlot::with_factory(true, factory, OVERLOAD_BUDGET, 3);
        assert!(!slot.wait_for_load(Duration::from_secs(2)));
        assert_eq!(
            slot.runtime_mode(),
            DenoiserRuntimeMode::DegradedPassthrough
        );

        // 透传不得破坏原始样本，且 lsnr = None。
        let mut buf = vec![0.42_f32; DF3_HOP_SAMPLES];
        let (lsnr, _) = slot.process_subframe(&mut buf);
        assert_eq!(lsnr, None);
        assert_eq!(buf, vec![0.42_f32; DF3_HOP_SAMPLES]);

        // 关闭开关立即进入 Disabled。
        slot.set_enabled(false);
        assert_eq!(slot.runtime_mode(), DenoiserRuntimeMode::Disabled);
    }
}
