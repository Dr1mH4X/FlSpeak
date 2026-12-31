//! Slot 2 异步降噪控制器：后台加载/卸载、过期代次丢弃、预热切入、双流交叉淡化与两级过载看门狗。

use std::sync::Arc;
use std::thread;
use std::time::{Duration, Instant};

use crossbeam_channel::{Receiver, TryRecvError, bounded};

use super::dsp::{crossfade_from_edge_short, crossfade_into};
use super::engine::{DF3_WARMUP_SUBFRAMES, Df3Engine};
use super::{
    DF3_HOP_SAMPLES, DenoiseError, DenoiseStage, DenoiserRuntimeMode, OVERLOAD_BUDGET,
    OVERLOAD_STRIKE_LIMIT, RECOVERY_STREAK_LIMIT,
};

/// 可注入测试替身的降噪后端抽象，生产路径为 `Df3Engine`。
pub(crate) trait DenoiseBackend: Send {
    fn warmup_subframes(&self) -> usize {
        0
    }

    fn process_subframe(
        &mut self,
        input: &[f32],
        output: &mut [f32],
        stage: DenoiseStage,
    ) -> Result<f32, DenoiseError>;

    fn process_subframe_transition(
        &mut self,
        input: &[f32],
        output: &mut [f32],
        from_stage: DenoiseStage,
        to_stage: DenoiseStage,
    ) -> Result<f32, DenoiseError> {
        if from_stage == to_stage {
            return self.process_subframe(input, output, to_stage);
        }
        let mut old_out = [0.0_f32; DF3_HOP_SAMPLES];
        let mut new_out = [0.0_f32; DF3_HOP_SAMPLES];
        let _ = self.process_subframe(input, &mut old_out, from_stage)?;
        let lsnr = self.process_subframe(input, &mut new_out, to_stage)?;
        crossfade_into(output, &old_out, &new_out);
        Ok(lsnr)
    }

    fn reset_df_decoder(&mut self) -> Result<(), DenoiseError>;
    fn reset_all(&mut self) -> Result<(), DenoiseError>;
}

impl DenoiseBackend for Df3Engine {
    fn warmup_subframes(&self) -> usize {
        DF3_WARMUP_SUBFRAMES
    }

    fn process_subframe(
        &mut self,
        input: &[f32],
        output: &mut [f32],
        stage: DenoiseStage,
    ) -> Result<f32, DenoiseError> {
        Df3Engine::process_subframe(self, input, output, stage)
    }

    fn process_subframe_transition(
        &mut self,
        input: &[f32],
        output: &mut [f32],
        from_stage: DenoiseStage,
        to_stage: DenoiseStage,
    ) -> Result<f32, DenoiseError> {
        Df3Engine::process_subframe_transition(self, input, output, from_stage, to_stage)
    }

    fn reset_df_decoder(&mut self) -> Result<(), DenoiseError> {
        Df3Engine::reset_df_decoder(self)
    }

    fn reset_all(&mut self) -> Result<(), DenoiseError> {
        Df3Engine::reset_all(self)
    }
}

pub(crate) type BackendFactory =
    Box<dyn Fn() -> Result<Box<dyn DenoiseBackend>, DenoiseError> + Send + Sync>;
type LoaderMessage = (u64, Result<Box<dyn DenoiseBackend>, DenoiseError>);
type LoaderReceiver = Receiver<LoaderMessage>;

enum SlotState {
    Disabled,
    Loading,
    Active {
        backend: Box<dyn DenoiseBackend>,
        stage: DenoiseStage,
        overload_strikes: usize,
        recovery_streak: usize,
    },
    DegradedPassthrough,
}

enum TransitionKind {
    /// 后台加载完成后先用实时输入预热 `remaining` 个 10 ms 子帧填满 30 ms 滑窗，再与透传做 10 ms 交叉淡化切入。
    WarmingUpToActive { remaining: usize },
    /// 从降噪平滑切回透传（关闭卸载或二级过载退化），完成 10 ms 交叉淡化后异步释放旧模型。
    RetiringToPassthrough {
        backend: Box<dyn DenoiseBackend>,
        stage: DenoiseStage,
    },
    /// 完整 DF3 与高频 ERB 粗降噪之间的 10 ms 同帧双流交叉淡化。
    StageSwitch {
        from: DenoiseStage,
        to: DenoiseStage,
    },
}

/// Slot 2 降噪控制器：管理异步加载/卸载、10 ms 交叉淡化与两级实时过载看门狗。
pub(crate) struct DenoiserSlot {
    enabled: bool,
    generation: u64,
    state: SlotState,
    loader: Option<(u64, LoaderReceiver)>,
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
            loader: None,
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

    /// 当前处于稳态降噪输出时返回算法前瞻延迟样本数（DF3 为 30 ms = 1440 样本）；
    /// 关闭、加载中、预热透传期间或退化透传态返回 `0`。
    pub(crate) fn active_lookahead_samples(&self) -> usize {
        if matches!(
            self.transition,
            Some(TransitionKind::WarmingUpToActive { .. })
        ) {
            return 0;
        }
        match &self.state {
            SlotState::Active { backend, .. } => backend.warmup_subframes() * DF3_HOP_SAMPLES,
            SlotState::Disabled | SlotState::Loading | SlotState::DegradedPassthrough => 0,
        }
    }

    /// 立即异步释放正在淡出退出的旧模型（例如静音或聋听中断采集时），不干扰活跃预热/切级过渡。
    pub(crate) fn discard_retiring_backend(&mut self) {
        if matches!(
            self.transition,
            Some(TransitionKind::RetiringToPassthrough { .. })
        ) {
            self.discard_pending_transition_backend();
        }
    }

    #[cfg(test)]
    pub(crate) fn has_retiring_backend(&self) -> bool {
        matches!(
            self.transition,
            Some(TransitionKind::RetiringToPassthrough { .. })
        )
    }

    pub(crate) fn runtime_mode(&self) -> DenoiserRuntimeMode {
        match &self.state {
            SlotState::Disabled => DenoiserRuntimeMode::Disabled,
            SlotState::Loading => DenoiserRuntimeMode::Loading,
            SlotState::Active {
                stage: DenoiseStage::Full,
                ..
            } => DenoiserRuntimeMode::Full,
            SlotState::Active {
                stage: DenoiseStage::ErbHighBandOnly,
                ..
            } => DenoiserRuntimeMode::ErbOnly,
            SlotState::DegradedPassthrough => DenoiserRuntimeMode::DegradedPassthrough,
        }
    }

    /// 开关降噪：开启时按新代次后台加载；关闭时立即解绑旧加载并安排 10 ms 淡出后异步释放内存。
    pub(crate) fn set_enabled(&mut self, enabled: bool) {
        if self.enabled == enabled {
            return;
        }
        self.enabled = enabled;
        self.generation = self.generation.wrapping_add(1);
        self.discard_pending_transition_backend();
        // 丢弃旧代次通道接收端：后台线程发送失败后会在其自身线程释放模型，绝不污染新代次或阻塞采集线程。
        self.loader = None;

        if enabled {
            self.state = SlotState::Loading;
            self.spawn_loader_for_current_gen();
        } else {
            let prev = std::mem::replace(&mut self.state, SlotState::Disabled);
            if let SlotState::Active { backend, stage, .. } = prev {
                self.transition = Some(TransitionKind::RetiringToPassthrough { backend, stage });
            }
        }
    }

    /// 会话重启或编解码切换时重置模型内部状态；若此前处于过载退化态则重新后台加载完整 DF3。
    pub(crate) fn reset_for_session(&mut self, drop_immediately: bool) {
        self.poll_loader();
        if drop_immediately {
            self.discard_pending_transition_backend();
        }
        if !self.enabled {
            self.last_output_sample = 0.0;
            return;
        }
        enum ResetOutcome {
            None,
            ResetOk { warmup: usize },
            ResetErr(DenoiseError),
        }

        let outcome = match &mut self.state {
            SlotState::Active {
                backend,
                stage,
                overload_strikes,
                recovery_streak,
            } => {
                *overload_strikes = 0;
                *recovery_streak = 0;
                match backend.reset_all() {
                    Ok(()) => {
                        *stage = DenoiseStage::Full;
                        ResetOutcome::ResetOk {
                            warmup: backend.warmup_subframes(),
                        }
                    }
                    Err(err) => ResetOutcome::ResetErr(err),
                }
            }
            SlotState::DegradedPassthrough => {
                self.generation = self.generation.wrapping_add(1);
                self.loader = None;
                self.state = SlotState::Loading;
                self.spawn_loader_for_current_gen();
                ResetOutcome::None
            }
            SlotState::Loading | SlotState::Disabled => ResetOutcome::None,
        };
        match outcome {
            ResetOutcome::ResetOk { warmup } => {
                self.discard_pending_transition_backend();
                // `reset_all` 已清空内部 30 ms STFT/前瞻滑窗，无论此前阶段或是否立即清过渡都必须重新预热。
                self.transition = Some(TransitionKind::WarmingUpToActive { remaining: warmup });
            }
            ResetOutcome::ResetErr(err) => {
                crate::log_warn!(
                    error = err.to_string();
                    "failed to reset DF3 state; degrading to passthrough"
                );
                self.transition_active_to_passthrough(drop_immediately);
            }
            ResetOutcome::None => {}
        }
        self.last_output_sample = 0.0;
    }

    /// 仅重置活跃后端内部状态并重新进入 30 ms 预热，保留当前退化阶段与过载/恢复计数；
    /// 非活跃态（`Disabled` / `Loading` / `DegradedPassthrough`）不触发重载。
    pub(crate) fn reset_active_state(&mut self) {
        self.poll_loader();
        self.discard_pending_transition_backend();
        enum ResetOutcome {
            None,
            ResetOk { warmup: usize },
            ResetErr(DenoiseError),
        }
        let outcome = match &mut self.state {
            SlotState::Active { backend, .. } => match backend.reset_all() {
                Ok(()) => ResetOutcome::ResetOk {
                    warmup: backend.warmup_subframes(),
                },
                Err(err) => ResetOutcome::ResetErr(err),
            },
            SlotState::Disabled | SlotState::Loading | SlotState::DegradedPassthrough => {
                ResetOutcome::None
            }
        };
        match outcome {
            ResetOutcome::ResetOk { warmup } => {
                self.transition = Some(TransitionKind::WarmingUpToActive { remaining: warmup });
            }
            ResetOutcome::ResetErr(err) => {
                crate::log_warn!(
                    error = err.to_string();
                    "failed to reset DF3 state; degrading to passthrough"
                );
                self.transition_active_to_passthrough(true);
            }
            ResetOutcome::None => {}
        }
        self.last_output_sample = 0.0;
    }

    /// 从高频 ERB 粗降噪恢复至完整 DF3：重置 `df_dec` 循环状态并安排 10 ms 双流交叉淡化。
    pub(crate) fn recover_full_stage(&mut self) -> bool {
        self.poll_loader();
        let SlotState::Active {
            backend,
            stage,
            overload_strikes,
            recovery_streak,
        } = &mut self.state
        else {
            return false;
        };
        if *stage != DenoiseStage::ErbHighBandOnly {
            return false;
        }
        match backend.reset_df_decoder() {
            Ok(()) => {
                *stage = DenoiseStage::Full;
                *overload_strikes = 0;
                *recovery_streak = 0;
                self.transition = Some(TransitionKind::StageSwitch {
                    from: DenoiseStage::ErbHighBandOnly,
                    to: DenoiseStage::Full,
                });
                crate::log_info!("DF3 recovered from ERB-only stage to full deep filtering");
                true
            }
            Err(err) => {
                crate::log_warn!(
                    error = err.to_string();
                    "failed to reset DF3 df_dec state; degrading to passthrough"
                );
                self.transition_active_to_passthrough(false);
                false
            }
        }
    }

    /// 非阻塞轮询后台加载结果；代次不匹配的任务直接丢弃。
    pub(crate) fn poll_loader(&mut self) {
        let Some((expected_gen, rx)) = &self.loader else {
            return;
        };
        let expected_gen = *expected_gen;
        match rx.try_recv() {
            Ok((loaded_gen, result)) => {
                self.loader = None;
                self.finish_loader_result(loaded_gen, result);
            }
            Err(TryRecvError::Empty) => {}
            Err(TryRecvError::Disconnected) => {
                self.loader = None;
                if self.enabled
                    && expected_gen == self.generation
                    && matches!(self.state, SlotState::Loading)
                {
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
        let Some((expected_gen, rx)) = self.loader.take() else {
            return matches!(self.state, SlotState::Active { .. });
        };
        match rx.recv_timeout(timeout) {
            Ok((loaded_gen, result)) => {
                self.finish_loader_result(loaded_gen, result);
                matches!(self.state, SlotState::Active { .. })
            }
            Err(_) => {
                self.loader = Some((expected_gen, rx));
                false
            }
        }
    }

    fn finish_loader_result(
        &mut self,
        loaded_gen: u64,
        result: Result<Box<dyn DenoiseBackend>, DenoiseError>,
    ) {
        if !self.enabled || loaded_gen != self.generation {
            if let Ok(backend) = result {
                drop_backend_async(backend);
            }
            return;
        }
        match result {
            Ok(backend) => {
                let warmup = backend.warmup_subframes();
                crate::log_info!(warmup_subframes = warmup; "DF3 denoise model loaded");
                self.state = SlotState::Active {
                    backend,
                    stage: DenoiseStage::Full,
                    overload_strikes: 0,
                    recovery_streak: 0,
                };
                self.transition = Some(TransitionKind::WarmingUpToActive { remaining: warmup });
            }
            Err(err) => {
                crate::log_warn!(
                    error = err.to_string();
                    "DF3 model initialization failed; degrading to passthrough"
                );
                self.state = SlotState::DegradedPassthrough;
            }
        }
    }

    fn spawn_loader_for_current_gen(&mut self) {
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
                self.loader = Some((generation, rx));
            }
            Err(err) => {
                crate::log_warn!(
                    error = err.to_string();
                    "failed to spawn DF3 loader thread; degrading to passthrough"
                );
                self.state = SlotState::DegradedPassthrough;
            }
        }
    }

    fn discard_pending_transition_backend(&mut self) {
        if let Some(TransitionKind::RetiringToPassthrough { backend, .. }) = self.transition.take()
        {
            drop_backend_async(backend);
        }
    }

    fn transition_active_to_passthrough(&mut self, drop_immediately: bool) {
        let prev = std::mem::replace(&mut self.state, SlotState::DegradedPassthrough);
        if let SlotState::Active { backend, stage, .. } = prev {
            if drop_immediately {
                drop_backend_async(backend);
            } else {
                self.transition = Some(TransitionKind::RetiringToPassthrough { backend, stage });
            }
        }
    }

    /// 处理一个 10 ms（480 样本）子帧并返回本子帧 `lsnr` 与推理耗时。
    pub(crate) fn process_subframe(&mut self, subframe: &mut [f32]) -> (Option<f32>, Duration) {
        self.poll_loader();
        if subframe.len() != DF3_HOP_SAMPLES {
            return (None, Duration::ZERO);
        }

        // 若有待退出的旧模型，在本 10 ms 子帧完成「旧降噪 → 透传」交叉淡化后异步释放内存。
        if matches!(
            self.transition,
            Some(TransitionKind::RetiringToPassthrough { .. })
        ) && let Some(TransitionKind::RetiringToPassthrough { mut backend, stage }) =
            self.transition.take()
        {
            self.alt_buf.copy_from_slice(subframe);
            if backend
                .process_subframe(&self.alt_buf, &mut self.subframe_buf, stage)
                .is_ok()
            {
                crossfade_into(subframe, &self.subframe_buf, &self.alt_buf);
            } else {
                crossfade_from_edge_short(subframe, self.last_output_sample);
            }
            drop_backend_async(backend);
            self.last_output_sample = subframe[DF3_HOP_SAMPLES - 1];
            return (None, Duration::ZERO);
        }

        let SlotState::Active { backend, stage, .. } = &mut self.state else {
            self.last_output_sample = subframe[DF3_HOP_SAMPLES - 1];
            return (None, Duration::ZERO);
        };

        let active_stage = *stage;
        self.alt_buf.copy_from_slice(subframe);

        // 刚异步就绪的新实例先用实时输入跑满 30 ms 内部滑窗（期间保持透传、不掉音），随后在首有效帧做 10 ms 交叉淡化。
        if let Some(TransitionKind::WarmingUpToActive { remaining }) = &mut self.transition
            && *remaining > 0
        {
            *remaining -= 1;
            let started = Instant::now();
            let warmup_res =
                backend.process_subframe(&self.alt_buf, &mut self.subframe_buf, active_stage);
            let elapsed = started.elapsed();
            if let Err(err) = warmup_res {
                crate::log_warn!(
                    error = err.to_string();
                    "DF3 warmup subframe failed; degrading to passthrough"
                );
                self.transition = None;
                self.transition_active_to_passthrough(true);
            }
            self.last_output_sample = subframe[DF3_HOP_SAMPLES - 1];
            return (None, elapsed);
        }

        let pending_transition = self.transition.take();
        let started = Instant::now();
        let outcome =
            match &pending_transition {
                Some(TransitionKind::StageSwitch { from, to }) => backend
                    .process_subframe_transition(&self.alt_buf, &mut self.subframe_buf, *from, *to),
                _ => backend.process_subframe(&self.alt_buf, &mut self.subframe_buf, active_stage),
            };
        let elapsed = started.elapsed();

        match outcome {
            Ok(lsnr) => {
                match pending_transition {
                    Some(TransitionKind::WarmingUpToActive { .. }) => {
                        crossfade_into(subframe, &self.alt_buf, &self.subframe_buf);
                    }
                    Some(TransitionKind::RetiringToPassthrough { backend: b, .. }) => {
                        drop_backend_async(b);
                        subframe.copy_from_slice(&self.subframe_buf);
                    }
                    Some(TransitionKind::StageSwitch { .. }) | None => {
                        subframe.copy_from_slice(&self.subframe_buf);
                    }
                }
                self.last_output_sample = subframe[DF3_HOP_SAMPLES - 1];
                (Some(lsnr), elapsed)
            }
            Err(err) => {
                crate::log_warn!(
                    error = err.to_string();
                    "DF3 subframe inference failed; degrading to passthrough"
                );
                crossfade_from_edge_short(subframe, self.last_output_sample);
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
                stage,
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
                    if *stage == DenoiseStage::Full {
                        *stage = DenoiseStage::ErbHighBandOnly;
                        *overload_strikes = 0;
                        self.transition = Some(TransitionKind::StageSwitch {
                            from: DenoiseStage::Full,
                            to: DenoiseStage::ErbHighBandOnly,
                        });
                        crate::log_warn!(
                            elapsed_ms = frame_elapsed.as_millis() as u64;
                            "DF3 inference exceeded real-time budget; degrading to high-band ERB stage"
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
                if *stage == DenoiseStage::ErbHighBandOnly && frame_elapsed <= self.budget / 2 {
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
        self.loader = None;
        self.discard_pending_transition_backend();
        let prev = std::mem::replace(&mut self.state, SlotState::Disabled);
        if let SlotState::Active { backend, .. } = prev {
            drop_backend_async(backend);
        }
    }
}

fn drop_backend_async(backend: Box<dyn DenoiseBackend>) {
    // 线程创建失败时闭包随返回值在当前线程立即销毁，安全释放 `backend`。
    let _ = thread::Builder::new()
        .name("voice-df3-drop".into())
        .spawn(move || drop(backend));
}
