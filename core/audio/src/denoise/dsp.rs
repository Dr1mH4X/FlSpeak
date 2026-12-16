//! 纯 Rust STFT/ISTFT（Vorbis 窗）、ERB 滤波器组、在线特征归一化与复数深滤波。

use std::collections::VecDeque;
use std::sync::Arc;

use num_complex::Complex32;
use realfft::{ComplexToReal, RealFftPlanner, RealToComplex};

use super::DenoiseError;

const MEAN_NORM_INIT: [f32; 2] = [-60.0, -90.0];
const UNIT_NORM_INIT: [f32; 2] = [0.001, 0.0001];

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

    pub(crate) fn synthesis_mem_len(&self) -> usize {
        self.synthesis_mem.len()
    }

    pub(crate) fn copy_synthesis_mem_to(&self, dst: &mut [f32]) {
        dst.copy_from_slice(&self.synthesis_mem);
    }

    pub(crate) fn restore_synthesis_mem_from(&mut self, src: &[f32]) {
        self.synthesis_mem.copy_from_slice(src);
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
    ) -> Result<(), DenoiseError> {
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

        self.fft_forward.process_with_scratch(
            &mut self.fft_time_buf,
            output,
            &mut self.analysis_scratch,
        )?;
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
    ) -> Result<(), DenoiseError> {
        // realfft 要求实信号频谱的直流与奈奎斯特虚部严格为 0。
        if let Some(dc) = input.first_mut() {
            dc.im = 0.0;
        }
        if let Some(nyq) = input.last_mut() {
            nyq.im = 0.0;
        }
        self.fft_inverse.process_with_scratch(
            input,
            &mut self.fft_time_buf,
            &mut self.synthesis_scratch,
        )?;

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

    /// 仅对受 DF3 ERB 解码器监督的高频段（`bin >= start_bin`，即 `>= 4.8 kHz`）套用 ERB 掩码。
    ///
    /// DF3 训练时 `df_dec` 直接从原始噪声谱覆写 `0..nb_df` 低频段，导致 `erb_dec` 低频频带权重未受监督，
    /// 直接套用到低频会对人声核心产生 -12 ~ -17 dB 梳状衰减与水声；只作用于高频可同时保证 Full 与 ErbOnly 无损。
    pub(crate) fn apply_high_band_mask(
        &self,
        spec: &mut [Complex32],
        gains: &[f32],
        start_bin: usize,
    ) {
        let mut cursor = 0usize;
        for (&band_size, &gain) in self.erb.iter().zip(gains.iter()) {
            let band_end = cursor + band_size;
            if band_end > start_bin {
                let from = cursor.max(start_bin);
                for bin in &mut spec[from..band_end] {
                    *bin *= gain;
                }
            }
            cursor = band_end;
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

/// 复数深滤波：`coefs` 布局为 `[nb_df, df_order, 2]`（实部/虚部交织），覆写 `spec_out[..nb_df]`。
pub(crate) fn apply_deep_filter(
    rolling_x: &VecDeque<Vec<Complex32>>,
    coefs: &[f32],
    nb_df: usize,
    df_order: usize,
    spec_out: &mut [Complex32],
) -> Result<(), DenoiseError> {
    let expected = nb_df * df_order * 2;
    if coefs.len() < expected || rolling_x.len() < df_order || spec_out.len() < nb_df {
        return Err(DenoiseError::ShapeMismatch("deep filter coefficients"));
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

pub(crate) fn calc_norm_alpha(sr: usize, hop_size: usize, tau: f32) -> f32 {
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

/// 10 ms（480 样本）线性交叉淡化：`out[i] = old[i] * (1 - alpha) + new[i] * alpha`。
pub(crate) fn crossfade_into(out: &mut [f32], old: &[f32], new: &[f32]) {
    let len = out.len().min(old.len()).min(new.len());
    let denom = len.saturating_sub(1).max(1) as f32;
    for i in 0..len {
        let alpha = i as f32 / denom;
        out[i] = old[i] * (1.0 - alpha) + new[i] * alpha;
    }
}

/// 仅在推理异常回退透传且无旧流可用时，在首 2 ms 内把上一输出边缘平滑过渡到透传样本。
pub(crate) fn crossfade_from_edge_short(out: &mut [f32], prev_edge: f32) {
    let len = out.len().min(96);
    let denom = len.saturating_sub(1).max(1) as f32;
    for (i, sample) in out[..len].iter_mut().enumerate() {
        let alpha = i as f32 / denom;
        *sample = prev_edge * (1.0 - alpha) + *sample * alpha;
    }
}
