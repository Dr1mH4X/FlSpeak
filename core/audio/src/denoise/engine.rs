//! DeepFilterNet3 ONNX 归档解析、`tract-pulse` 模型编译与实时前向推理引擎。

use std::collections::VecDeque;
use std::io::{Cursor, Read};
use std::sync::Arc;

use flate2::read::GzDecoder;
use num_complex::Complex32;
use tar::Archive;
use tract_onnx::prelude::*;
use tract_onnx::tract_hir::shapefactoid;
use tract_pulse::internal::ToDim;
use tract_pulse::model::{PulsedModel, PulsedModelExt};

use super::dsp::{DfDspState, apply_deep_filter, calc_norm_alpha, crossfade_into};
use super::{DF3_HOP_SAMPLES, DF3_SAMPLE_RATE_HZ, DenoiseError, DenoiseStage};

/// 纯数字零静音防呆门限（约 -100 dBFS），远低于所有真实麦克风本底噪声，避免误跳过低电平人声。
const DIGITAL_SILENCE_POWER_THRESH: f32 = 1e-10;
const DIGITAL_SILENCE_SKIP_FRAMES: usize = 10;
/// DF3 固定算法延迟对应的预热子帧数：1 hop STFT + 2 hops `conv_lookahead` = 30 ms。
pub(crate) const DF3_WARMUP_SUBFRAMES: usize = 3;

type TractPlan = Arc<TypedSimplePlan>;
type TractState = TypedSimpleState;
type PlanBuilder = fn(Vec<u8>, &Df3Config) -> Result<TractPlan, DenoiseError>;

#[derive(Debug, Clone)]
pub(crate) struct Df3Config {
    pub(crate) sr: usize,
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

/// 不可变已优化 ONNX 执行计划；多个状态重置复用同一计划，卸载时随 `Arc` 释放全部权重内存。
#[derive(Clone)]
pub(crate) struct Df3Plans {
    pub(crate) config: Df3Config,
    enc_plan: TractPlan,
    erb_dec_plan: TractPlan,
    df_dec_plan: TractPlan,
}

impl Df3Plans {
    pub(crate) fn build_default() -> Result<Self, DenoiseError> {
        Self::from_tar_gz(df3_weights::DF3_MODEL_TAR_GZ)
    }

    pub(super) fn from_tar_gz(bytes: &[u8]) -> Result<Self, DenoiseError> {
        // 先流式读取并校验 config.ini 与必需条目，不分配任何 ONNX 缓冲。
        let config = extract_config(bytes)?;
        let mut enc_plan = None;
        let mut erb_dec_plan = None;
        let mut df_dec_plan = None;

        // 第二遍按条目顺序逐个解压、编译、转为 runnable 并立即释放原始字节与中间图。
        let decoder = GzDecoder::new(Cursor::new(bytes));
        let mut archive = Archive::new(decoder);
        for entry_res in archive.entries()? {
            let mut entry = entry_res?;
            let name = entry_file_name(&entry)?;
            let (slot, builder): (&mut Option<TractPlan>, PlanBuilder) = match name.as_str() {
                "enc.onnx" => (&mut enc_plan, build_encoder),
                "erb_dec.onnx" => (&mut erb_dec_plan, build_erb_decoder),
                "df_dec.onnx" => (&mut df_dec_plan, build_df_decoder),
                _ => continue,
            };
            let raw = read_entry_bytes(&mut entry)?;
            *slot = Some(builder(raw, &config)?);
        }

        let (Some(enc_plan), Some(erb_dec_plan), Some(df_dec_plan)) =
            (enc_plan, erb_dec_plan, df_dec_plan)
        else {
            return Err(DenoiseError::MissingArchiveEntries);
        };

        Ok(Self {
            config,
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
    spec_alt: Vec<Complex32>,
    synth_mem_backup: Vec<f32>,
    erb_feat: Vec<f32>,
    cplx_feat: Vec<f32>,
    skip_counter: usize,
}

impl Df3Engine {
    pub(crate) fn new(plans: Arc<Df3Plans>) -> Result<Self, DenoiseError> {
        let cfg = &plans.config;
        let enc = plans
            .enc_plan
            .spawn()
            .map_err(|source| DenoiseError::Model {
                stage: "enc spawn",
                source,
            })?;
        let erb_dec = plans
            .erb_dec_plan
            .spawn()
            .map_err(|source| DenoiseError::Model {
                stage: "erb_dec spawn",
                source,
            })?;
        let df_dec = plans
            .df_dec_plan
            .spawn()
            .map_err(|source| DenoiseError::Model {
                stage: "df_dec spawn",
                source,
            })?;

        let mut dsp = DfDspState::new(
            cfg.sr,
            cfg.fft_size,
            cfg.hop_size,
            cfg.nb_erb,
            cfg.min_nb_erb_freqs,
        );
        dsp.init_norm_states(cfg.nb_df);
        let synth_mem_backup = vec![0.0_f32; dsp.synthesis_mem_len()];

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
            spec_alt: vec![Complex32::new(0.0, 0.0); cfg.n_freqs],
            synth_mem_backup,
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
        })
    }

    pub(crate) fn build_default() -> Result<Self, DenoiseError> {
        let plans = Arc::new(Df3Plans::build_default()?);
        Self::new(plans)
    }

    #[cfg(test)]
    pub(crate) fn sample_rate(&self) -> usize {
        self.plans.config.sr
    }

    /// 仅重置 `df_dec` 循环状态（从 ERB 粗降噪恢复完整 DF3 时调用，消除陈旧隐状态毛刺）。
    pub(crate) fn reset_df_decoder(&mut self) -> Result<(), DenoiseError> {
        self.df_dec = self
            .plans
            .df_dec_plan
            .spawn()
            .map_err(|source| DenoiseError::Model {
                stage: "df_dec reset",
                source,
            })?;
        Ok(())
    }

    /// 重置全部网络循环状态、归一化状态与 STFT 滑窗。
    pub(crate) fn reset_all(&mut self) -> Result<(), DenoiseError> {
        self.enc = self
            .plans
            .enc_plan
            .spawn()
            .map_err(|source| DenoiseError::Model {
                stage: "enc reset",
                source,
            })?;
        self.erb_dec = self
            .plans
            .erb_dec_plan
            .spawn()
            .map_err(|source| DenoiseError::Model {
                stage: "erb_dec reset",
                source,
            })?;
        self.df_dec = self
            .plans
            .df_dec_plan
            .spawn()
            .map_err(|source| DenoiseError::Model {
                stage: "df_dec reset",
                source,
            })?;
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
        stage: DenoiseStage,
    ) -> Result<f32, DenoiseError> {
        self.process_subframe_transition(input, output, stage, stage)
    }

    /// 处理一个 10 ms 子帧；当 `from_stage != to_stage` 时在同一次神经网络前向后对两路相位对齐频谱做 10 ms 线性交叉淡化。
    pub(crate) fn process_subframe_transition(
        &mut self,
        input: &[f32],
        output: &mut [f32],
        from_stage: DenoiseStage,
        to_stage: DenoiseStage,
    ) -> Result<f32, DenoiseError> {
        let cfg = &self.plans.config;
        if input.len() != cfg.hop_size || output.len() != cfg.hop_size {
            return Err(DenoiseError::InvalidSubframeLength {
                in_len: input.len(),
                out_len: output.len(),
                expected: cfg.hop_size,
            });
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

        let erb_tensor =
            Tensor::from_shape(&[1, 1, 1, cfg.nb_erb], &self.erb_feat).map_err(|source| {
                DenoiseError::Model {
                    stage: "erb_feat tensor",
                    source,
                }
            })?;
        let cplx_tensor =
            Tensor::from_shape(&[1, 2, 1, cfg.nb_df], &self.cplx_feat).map_err(|source| {
                DenoiseError::Model {
                    stage: "cplx_feat tensor",
                    source,
                }
            })?;

        let mut enc_out = self
            .enc
            .run(tvec!(erb_tensor.into(), cplx_tensor.into()))
            .map_err(|source| DenoiseError::Model {
                stage: "enc run",
                source,
            })?;

        // 输出顺序：["e0", "e1", "e2", "e3", "emb", "c0", "lsnr"]。
        let lsnr_tv = enc_out.pop().ok_or(DenoiseError::MissingOutput("lsnr"))?;
        let c0 = enc_out.pop().ok_or(DenoiseError::MissingOutput("c0"))?;
        let emb = enc_out.pop().ok_or(DenoiseError::MissingOutput("emb"))?;
        let e3 = enc_out.pop().ok_or(DenoiseError::MissingOutput("e3"))?;
        let e2 = enc_out.pop().ok_or(DenoiseError::MissingOutput("e2"))?;
        let e1 = enc_out.pop().ok_or(DenoiseError::MissingOutput("e1"))?;
        let e0 = enc_out.pop().ok_or(DenoiseError::MissingOutput("e0"))?;

        let lsnr_plain = lsnr_tv
            .try_as_plain_ram()
            .map_err(|source| DenoiseError::Model {
                stage: "lsnr storage",
                source,
            })?;
        let raw_lsnr = *lsnr_plain
            .to_scalar::<f32>()
            .map_err(|source| DenoiseError::Model {
                stage: "lsnr scalar",
                source,
            })?;
        let lsnr = if raw_lsnr.is_finite() {
            raw_lsnr.clamp(-15.0, 35.0)
        } else {
            -15.0
        };

        let target_idx = cfg.df_order - 1;
        if let Some(spec_y) = self.rolling_spec_y.get(target_idx) {
            self.spec_enh.copy_from_slice(spec_y);
        }

        // 始终保持 erb_dec 连续运行以维持 GRU 隐状态在线，且仅对 >= nb_df 的受监督高频段施加掩码。
        let mut erb_out = self
            .erb_dec
            .run(tvec!(emb.clone(), e3, e2, e1, e0))
            .map_err(|source| DenoiseError::Model {
                stage: "erb_dec run",
                source,
            })?;
        let mask_tv = erb_out
            .pop()
            .ok_or(DenoiseError::MissingOutput("erb_mask"))?;
        let mask_plain = mask_tv
            .try_as_plain_ram()
            .map_err(|source| DenoiseError::Model {
                stage: "erb_mask storage",
                source,
            })?;
        let mask_slice = mask_plain
            .as_slice::<f32>()
            .map_err(|source| DenoiseError::Model {
                stage: "erb_mask slice",
                source,
            })?;
        if mask_slice.len() < cfg.nb_erb {
            return Err(DenoiseError::ShapeMismatch("erb mask"));
        }
        self.dsp
            .apply_high_band_mask(&mut self.spec_enh, &mask_slice[..cfg.nb_erb], cfg.nb_df);

        let need_df =
            matches!(from_stage, DenoiseStage::Full) || matches!(to_stage, DenoiseStage::Full);

        if from_stage == to_stage {
            if need_df {
                self.run_df_stage(emb, c0)?;
            }
            self.dsp.synthesis(&mut self.spec_enh, output)?;
            return Ok(lsnr);
        }

        // Full ↔ ErbHighBandOnly 切换边界：同一帧内生成两路相位对齐频谱并做 10 ms 真双流交叉淡化。
        self.spec_alt.copy_from_slice(&self.spec_enh);
        if need_df {
            let mut df_out =
                self.df_dec
                    .run(tvec!(emb, c0))
                    .map_err(|source| DenoiseError::Model {
                        stage: "df_dec run",
                        source,
                    })?;
            let coefs_tv = df_out.pop().ok_or(DenoiseError::MissingOutput("coefs"))?;
            let coefs_plain =
                coefs_tv
                    .try_as_plain_ram()
                    .map_err(|source| DenoiseError::Model {
                        stage: "df_coefs storage",
                        source,
                    })?;
            let coefs_slice =
                coefs_plain
                    .as_slice::<f32>()
                    .map_err(|source| DenoiseError::Model {
                        stage: "df_coefs slice",
                        source,
                    })?;
            apply_deep_filter(
                &self.rolling_spec_x,
                coefs_slice,
                cfg.nb_df,
                cfg.df_order,
                &mut self.spec_alt,
            )?;
        }

        let mut old_buf = [0.0_f32; DF3_HOP_SAMPLES];
        let mut new_buf = [0.0_f32; DF3_HOP_SAMPLES];
        self.dsp.copy_synthesis_mem_to(&mut self.synth_mem_backup);
        match from_stage {
            DenoiseStage::ErbHighBandOnly => {
                self.dsp.synthesis(&mut self.spec_enh, &mut old_buf)?
            }
            DenoiseStage::Full => self.dsp.synthesis(&mut self.spec_alt, &mut old_buf)?,
        }
        self.dsp.restore_synthesis_mem_from(&self.synth_mem_backup);
        match to_stage {
            DenoiseStage::ErbHighBandOnly => {
                self.dsp.synthesis(&mut self.spec_enh, &mut new_buf)?
            }
            DenoiseStage::Full => self.dsp.synthesis(&mut self.spec_alt, &mut new_buf)?,
        }
        crossfade_into(output, &old_buf, &new_buf);
        Ok(lsnr)
    }

    fn run_df_stage(&mut self, emb: TValue, c0: TValue) -> Result<(), DenoiseError> {
        let cfg = &self.plans.config;
        let mut df_out = self
            .df_dec
            .run(tvec!(emb, c0))
            .map_err(|source| DenoiseError::Model {
                stage: "df_dec run",
                source,
            })?;
        let coefs_tv = df_out.pop().ok_or(DenoiseError::MissingOutput("coefs"))?;
        let coefs_plain = coefs_tv
            .try_as_plain_ram()
            .map_err(|source| DenoiseError::Model {
                stage: "df_coefs storage",
                source,
            })?;
        let coefs_slice = coefs_plain
            .as_slice::<f32>()
            .map_err(|source| DenoiseError::Model {
                stage: "df_coefs slice",
                source,
            })?;
        apply_deep_filter(
            &self.rolling_spec_x,
            coefs_slice,
            cfg.nb_df,
            cfg.df_order,
            &mut self.spec_enh,
        )
    }
}

fn entry_file_name<R: Read>(entry: &tar::Entry<'_, R>) -> Result<String, DenoiseError> {
    Ok(entry
        .path()?
        .file_name()
        .and_then(|n| n.to_str())
        .unwrap_or_default()
        .to_string())
}

fn read_entry_bytes(
    entry: &mut tar::Entry<'_, GzDecoder<Cursor<&[u8]>>>,
) -> Result<Vec<u8>, DenoiseError> {
    let mut buf = Vec::new();
    entry.read_to_end(&mut buf)?;
    if buf.is_empty() {
        return Err(DenoiseError::MissingArchiveEntries);
    }
    Ok(buf)
}

fn extract_config(bytes: &[u8]) -> Result<Df3Config, DenoiseError> {
    let decoder = GzDecoder::new(Cursor::new(bytes));
    let mut archive = Archive::new(decoder);
    let mut has_enc = false;
    let mut has_erb_dec = false;
    let mut has_df_dec = false;
    let mut config_ini = String::new();

    for entry_res in archive.entries()? {
        let mut entry = entry_res?;
        let name = entry_file_name(&entry)?;
        match name.as_str() {
            "enc.onnx" => {
                has_enc |= entry.size() > 0;
            }
            "erb_dec.onnx" => {
                has_erb_dec |= entry.size() > 0;
            }
            "df_dec.onnx" => {
                has_df_dec |= entry.size() > 0;
            }
            "config.ini" => {
                entry.read_to_string(&mut config_ini)?;
            }
            _ => {}
        }
    }

    if !has_enc || !has_erb_dec || !has_df_dec || config_ini.is_empty() {
        return Err(DenoiseError::MissingArchiveEntries);
    }
    parse_config_ini(&config_ini)
}

fn parse_config_ini(raw: &str) -> Result<Df3Config, DenoiseError> {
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
        return Err(DenoiseError::InvalidConfig(format!(
            "unsupported DF model type: {model}"
        )));
    }
    let missing = |field: &str| DenoiseError::InvalidConfig(format!("missing {field}"));
    let sr = sr.ok_or_else(|| missing("df.sr"))?;
    let fft_size = fft_size.ok_or_else(|| missing("df.fft_size"))?;
    let hop_size = hop_size.ok_or_else(|| missing("df.hop_size"))?;
    if sr != DF3_SAMPLE_RATE_HZ || hop_size != DF3_HOP_SAMPLES || hop_size * 2 > fft_size {
        return Err(DenoiseError::InvalidConfig(format!(
            "unsupported DF3 geometry: sr={sr}, fft_size={fft_size}, hop_size={hop_size}"
        )));
    }
    let nb_erb = nb_erb.ok_or_else(|| missing("df.nb_erb"))?;
    let min_nb_erb_freqs = min_nb_erb_freqs.ok_or_else(|| missing("df.min_nb_erb_freqs"))?;
    let nb_df = nb_df.ok_or_else(|| missing("df.nb_df"))?;
    let df_order = df_order.ok_or_else(|| missing("df_order"))?;
    let df_lookahead = df_lookahead.ok_or_else(|| missing("df_lookahead"))?;
    let conv_lookahead = conv_lookahead.ok_or_else(|| missing("conv_lookahead"))?;
    let conv_ch = conv_ch.ok_or_else(|| missing("conv_ch"))?;
    let alpha = match (norm_alpha, norm_tau) {
        (Some(a), _) => a,
        (None, Some(tau)) => calc_norm_alpha(sr, hop_size, tau),
        (None, None) => return Err(missing("df.norm_alpha/norm_tau")),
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

fn finalize_pulsed_onnx(
    stage: &'static str,
    bytes: Vec<u8>,
    input_names: &[&str],
    output_names: Option<&[&str]>,
    build_facts: impl FnOnce(Symbol) -> Vec<InferenceFact>,
) -> Result<TractPlan, DenoiseError> {
    // 解析完成后立即释放原始 ONNX 字节，避免与后续 analyse/declutter/优化峰值叠加。
    let mut model = {
        let mut cursor = Cursor::new(bytes);
        tract_onnx::onnx()
            .with_ignore_output_shapes(true)
            .model_for_read(&mut cursor)
            .map_err(|source| DenoiseError::Model { stage, source })?
    };
    let s = model.symbols.sym("S");
    for (idx, fact) in build_facts(s.clone()).into_iter().enumerate() {
        model = model
            .with_input_fact(idx, fact)
            .map_err(|source| DenoiseError::Model { stage, source })?;
    }
    model = model
        .with_input_names(input_names.iter().copied())
        .map_err(|source| DenoiseError::Model { stage, source })?;
    if let Some(outputs) = output_names {
        model = model
            .with_outputs_by_name(outputs.iter().copied())
            .map_err(|source| DenoiseError::Model { stage, source })?;
    }
    model
        .analyse(true)
        .map_err(|source| DenoiseError::Model { stage, source })?;
    let mut typed = model
        .into_typed()
        .map_err(|source| DenoiseError::Model { stage, source })?;
    typed
        .declutter()
        .map_err(|source| DenoiseError::Model { stage, source })?;
    let pulsed = PulsedModel::new(&typed, s, &1.to_dim())
        .map_err(|source| DenoiseError::Model { stage, source })?;
    pulsed
        .into_typed()
        .map_err(|source| DenoiseError::Model { stage, source })?
        .into_optimized()
        .map_err(|source| DenoiseError::Model { stage, source })?
        .into_runnable()
        .map_err(|source| DenoiseError::Model { stage, source })
}

fn build_encoder(bytes: Vec<u8>, cfg: &Df3Config) -> Result<TractPlan, DenoiseError> {
    let nb_erb = cfg.nb_erb;
    let nb_df = cfg.nb_df;
    finalize_pulsed_onnx(
        "enc",
        bytes,
        &["feat_erb", "feat_spec"],
        Some(&["e0", "e1", "e2", "e3", "emb", "c0", "lsnr"]),
        |s| {
            vec![
                InferenceFact::dt_shape(f32::datum_type(), shapefactoid!(1, 1, s, nb_erb)),
                InferenceFact::dt_shape(f32::datum_type(), shapefactoid!(1, 2, s, nb_df)),
            ]
        },
    )
}

fn build_erb_decoder(bytes: Vec<u8>, cfg: &Df3Config) -> Result<TractPlan, DenoiseError> {
    let ch = cfg.conv_ch;
    let nb_erb = cfg.nb_erb;
    let n_hidden = ch * nb_erb / 4;
    let e3f = nb_erb / 4;
    let e1f = nb_erb / 2;
    finalize_pulsed_onnx(
        "erb_dec",
        bytes,
        &["emb", "e3", "e2", "e1", "e0"],
        None,
        |s| {
            vec![
                InferenceFact::dt_shape(f32::datum_type(), shapefactoid!(1, s, n_hidden)),
                InferenceFact::dt_shape(f32::datum_type(), shapefactoid!(1, ch, s, e3f)),
                InferenceFact::dt_shape(f32::datum_type(), shapefactoid!(1, ch, s, e3f)),
                InferenceFact::dt_shape(f32::datum_type(), shapefactoid!(1, ch, s, e1f)),
                InferenceFact::dt_shape(f32::datum_type(), shapefactoid!(1, ch, s, nb_erb)),
            ]
        },
    )
}

fn build_df_decoder(bytes: Vec<u8>, cfg: &Df3Config) -> Result<TractPlan, DenoiseError> {
    let ch = cfg.conv_ch;
    let n_hidden = ch * cfg.nb_erb / 4;
    let nb_df = cfg.nb_df;
    finalize_pulsed_onnx("df_dec", bytes, &["emb", "c0"], Some(&["coefs"]), |s| {
        vec![
            InferenceFact::dt_shape(f32::datum_type(), shapefactoid!(1, s, n_hidden)),
            InferenceFact::dt_shape(f32::datum_type(), shapefactoid!(1, ch, s, nb_df)),
        ]
    })
}
