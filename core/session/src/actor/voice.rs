use super::*;

const MAX_VOICE_QUEUE_DELAY: Duration = Duration::from_millis(100);
pub(super) const VOICE_REPORT_BASE_WINDOW: Duration = Duration::from_millis(600);
pub(super) const VOICE_REPORT_MAX_BACKOFF: Duration = Duration::from_secs(8);
pub(super) const VOICE_REPORT_MAX_FLOOD_RETRIES: u32 = 10;
pub(super) const VOICE_REPORT_MAX_DIRTY_DURATION: Duration = Duration::from_secs(10);

pub(super) type ReportInstant = tokio::time::Instant;

pub(super) const DIRTY_INPUT_MUTED: u8 = 1 << 0;
pub(super) const DIRTY_OUTPUT_MUTED: u8 = 1 << 1;
pub(super) const DIRTY_AWAY: u8 = 1 << 2;
pub(super) const DIRTY_ALL: u8 = DIRTY_INPUT_MUTED | DIRTY_OUTPUT_MUTED | DIRTY_AWAY;

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub(super) struct VoiceFlagsSnapshot {
    pub input_muted: bool,
    pub output_muted: bool,
    pub input_hardware: bool,
    pub output_hardware: bool,
    pub away: bool,
    /// 离开说明；空串表示清空服务器上的离开文案。
    pub away_message: String,
}

impl VoiceFlagsSnapshot {
    pub(super) fn from_voice_state(
        state: &VoiceStateView,
        away_message: &str,
        input_hardware: bool,
        output_hardware: bool,
    ) -> Self {
        let (input, output) = mute_flags(state.muted, state.deafened);
        Self {
            input_muted: input == "1",
            output_muted: output == "1",
            input_hardware,
            output_hardware,
            away: state.away,
            away_message: away_message.to_owned(),
        }
    }

    pub(super) fn to_update_properties(&self) -> tsclient_rs::ClientUpdateProperties {
        tsclient_rs::ClientUpdateProperties {
            input_muted: Some(self.input_muted),
            output_muted: Some(self.output_muted),
            input_hardware: Some(self.input_hardware),
            output_hardware: Some(self.output_hardware),
            away: Some(self.away),
            away_message: Some(self.away_message.clone()),
            ..Default::default()
        }
    }

    /// 自身成员行展示用：空文案视为没有离开说明。
    pub(super) fn row_away_message(&self) -> Option<String> {
        (!self.away_message.is_empty()).then(|| self.away_message.clone())
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum VoiceReportMode {
    Leading,
    Timer { seq: u64 },
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(super) enum VoiceReportDecision {
    SendNow {
        coalesced: u32,
        window: Duration,
    },
    ScheduleTrailing {
        wait: Duration,
        seq: u64,
        coalesced: u32,
        window: Duration,
    },
    AlreadyScheduled {
        coalesced: u32,
        window: Duration,
    },
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(super) enum VoiceFailureOutcome {
    FloodBackoff {
        wait: Duration,
        seq: u64,
        retry: u32,
        coalesced: u32,
    },
    GiveUp {
        notify_ui: bool,
        retries: u32,
    },
}

/// 自身静音/聋听/离开标志上报状态机：Leading + Trailing 快照合并与 524 指数退避。
pub(super) struct VoiceReportState {
    pub(super) window: Duration,
    pub(super) last_attempt: Option<ReportInstant>,
    pub(super) trailing_scheduled: bool,
    pub(super) timer_seq: u64,
    pub(super) coalesced_count: u32,
    pub(super) flood_retries: u32,
    pub(super) dirty_mask: u8,
    pub(super) dirty_since: Option<ReportInstant>,
    pub(super) unconfirmed: bool,
    pub(super) notified_unconfirmed: bool,
    pub(super) server_confirmed: VoiceFlagsSnapshot,
}

impl Default for VoiceReportState {
    fn default() -> Self {
        Self::new()
    }
}

impl VoiceReportState {
    pub(super) fn new() -> Self {
        Self {
            window: VOICE_REPORT_BASE_WINDOW,
            last_attempt: None,
            trailing_scheduled: false,
            timer_seq: 0,
            coalesced_count: 0,
            flood_retries: 0,
            dirty_mask: 0,
            dirty_since: None,
            unconfirmed: false,
            notified_unconfirmed: false,
            server_confirmed: VoiceFlagsSnapshot::default(),
        }
    }

    pub(super) fn mark_dirty(&mut self, mask: u8, now: ReportInstant) {
        if self.dirty_mask == 0 || self.unconfirmed {
            self.dirty_since = Some(now);
        }
        self.dirty_mask |= mask;
        if self.unconfirmed {
            self.unconfirmed = false;
            self.notified_unconfirmed = false;
            self.flood_retries = 0;
        }
    }

    pub(super) fn try_begin(
        &mut self,
        mode: VoiceReportMode,
        now: ReportInstant,
    ) -> Option<VoiceReportDecision> {
        match mode {
            VoiceReportMode::Timer { seq } => {
                if !self.trailing_scheduled || self.timer_seq != seq {
                    return None;
                }
                self.trailing_scheduled = false;
                let coalesced = std::mem::take(&mut self.coalesced_count);
                self.last_attempt = Some(now);
                Some(VoiceReportDecision::SendNow {
                    coalesced,
                    window: self.window,
                })
            }
            VoiceReportMode::Leading => {
                if self.trailing_scheduled {
                    self.coalesced_count = self.coalesced_count.saturating_add(1);
                    return Some(VoiceReportDecision::AlreadyScheduled {
                        coalesced: self.coalesced_count,
                        window: self.window,
                    });
                }
                if let Some(last) = self.last_attempt {
                    let elapsed = now.saturating_duration_since(last);
                    if elapsed < self.window {
                        self.trailing_scheduled = true;
                        self.timer_seq = self.timer_seq.wrapping_add(1);
                        self.coalesced_count = self.coalesced_count.saturating_add(1);
                        return Some(VoiceReportDecision::ScheduleTrailing {
                            wait: self.window - elapsed,
                            seq: self.timer_seq,
                            coalesced: self.coalesced_count,
                            window: self.window,
                        });
                    }
                }
                let coalesced = std::mem::take(&mut self.coalesced_count);
                self.last_attempt = Some(now);
                Some(VoiceReportDecision::SendNow {
                    coalesced,
                    window: self.window,
                })
            }
        }
    }

    pub(super) fn record_success(
        &mut self,
        sent: VoiceFlagsSnapshot,
        current_local: &VoiceFlagsSnapshot,
    ) {
        if !self.trailing_scheduled {
            if sent.input_muted == current_local.input_muted {
                self.dirty_mask &= !DIRTY_INPUT_MUTED;
            }
            if sent.output_muted == current_local.output_muted {
                self.dirty_mask &= !DIRTY_OUTPUT_MUTED;
            }
            if sent.away == current_local.away && sent.away_message == current_local.away_message {
                self.dirty_mask &= !DIRTY_AWAY;
            }
            if self.dirty_mask == 0 {
                self.dirty_since = None;
            }
        }
        self.server_confirmed = sent;
        self.window = VOICE_REPORT_BASE_WINDOW;
        self.flood_retries = 0;
        self.unconfirmed = false;
        self.notified_unconfirmed = false;
    }

    pub(super) fn record_failure(
        &mut self,
        is_flood: bool,
        now: ReportInstant,
    ) -> VoiceFailureOutcome {
        if is_flood {
            self.flood_retries = self.flood_retries.saturating_add(1);
            let dirty_elapsed = self
                .dirty_since
                .map_or(Duration::ZERO, |t| now.saturating_duration_since(t));
            if self.flood_retries >= VOICE_REPORT_MAX_FLOOD_RETRIES
                || dirty_elapsed >= VOICE_REPORT_MAX_DIRTY_DURATION
            {
                self.trailing_scheduled = false;
                self.timer_seq = self.timer_seq.wrapping_add(1);
                self.unconfirmed = true;
                let notify_ui = !std::mem::replace(&mut self.notified_unconfirmed, true);
                return VoiceFailureOutcome::GiveUp {
                    notify_ui,
                    retries: self.flood_retries,
                };
            }
            self.window = (self.window * 2).min(VOICE_REPORT_MAX_BACKOFF);
            self.last_attempt = Some(now);
            self.trailing_scheduled = true;
            self.timer_seq = self.timer_seq.wrapping_add(1);
            return VoiceFailureOutcome::FloodBackoff {
                wait: self.window,
                seq: self.timer_seq,
                retry: self.flood_retries,
                coalesced: self.coalesced_count,
            };
        }

        self.trailing_scheduled = false;
        self.timer_seq = self.timer_seq.wrapping_add(1);
        self.unconfirmed = true;
        let notify_ui = !std::mem::replace(&mut self.notified_unconfirmed, true);
        VoiceFailureOutcome::GiveUp {
            notify_ui,
            retries: self.flood_retries,
        }
    }

    pub(super) fn resolve_self_flags(
        &mut self,
        local: &VoiceFlagsSnapshot,
        server_input: Option<bool>,
        server_output: Option<bool>,
        server_away: Option<bool>,
        server_away_message: Option<&str>,
    ) -> VoiceFlagsSnapshot {
        if let Some(v) = server_input {
            self.server_confirmed.input_muted = v;
            if !self.trailing_scheduled && v == local.input_muted {
                self.dirty_mask &= !DIRTY_INPUT_MUTED;
            }
        }
        if let Some(v) = server_output {
            self.server_confirmed.output_muted = v;
            if !self.trailing_scheduled && v == local.output_muted {
                self.dirty_mask &= !DIRTY_OUTPUT_MUTED;
            }
        }
        match server_away_message {
            Some(message) => self.server_confirmed.away_message = message.to_owned(),
            // 服务器回显取消离开却没带文案时，视为文案已清空。
            None if server_away == Some(false) => self.server_confirmed.away_message.clear(),
            None => {}
        }
        if let Some(v) = server_away {
            self.server_confirmed.away = v;
        }
        if (server_away.is_some() || server_away_message.is_some())
            && !self.trailing_scheduled
            && self.server_confirmed.away == local.away
            && self.server_confirmed.away_message == local.away_message
        {
            self.dirty_mask &= !DIRTY_AWAY;
        }
        if self.dirty_mask == 0 {
            self.dirty_since = None;
            self.unconfirmed = false;
            self.notified_unconfirmed = false;
        }
        let away_source = if (self.dirty_mask & DIRTY_AWAY) != 0 {
            local
        } else {
            &self.server_confirmed
        };
        VoiceFlagsSnapshot {
            input_muted: local.input_muted,
            output_muted: local.output_muted,
            input_hardware: local.input_hardware,
            output_hardware: local.output_hardware,
            away: away_source.away,
            away_message: away_source.away_message.clone(),
        }
    }

    pub(super) fn reset(&mut self) {
        self.window = VOICE_REPORT_BASE_WINDOW;
        self.last_attempt = None;
        self.trailing_scheduled = false;
        self.timer_seq = self.timer_seq.wrapping_add(1);
        self.coalesced_count = 0;
        self.flood_retries = 0;
        self.dirty_mask = 0;
        self.dirty_since = None;
        self.unconfirmed = false;
        self.notified_unconfirmed = false;
        self.server_confirmed = VoiceFlagsSnapshot::default();
    }
}

fn is_flood_error(err: &tsclient_rs::Error) -> bool {
    matches!(err, tsclient_rs::Error::ServerError { id, .. } if id == "524")
}

impl Actor {
    pub(super) fn apply_muted(&mut self, muted: bool) -> Result<(), SessionError> {
        let effective_muted = muted || !self.mic_permitted;
        if self.audio_enabled {
            self.voice.set_muted(effective_muted)?;
        }
        self.voice_state.muted = effective_muted;
        if !effective_muted {
            self.ensure_capture_started();
        }
        self.finish_local_voice_change(DIRTY_INPUT_MUTED, effective_muted);
        Ok(())
    }

    pub(super) fn set_mic_permitted(&mut self, granted: bool) -> Result<(), SessionError> {
        if self.mic_permitted == granted {
            return Ok(());
        }
        self.mic_permitted = granted;
        tracing::info!(target: "session", granted, "microphone permission changed");
        if !granted {
            if self.audio_enabled && self.capture_active {
                let _ = self.voice.stop_capture();
            }
            self.capture_active = false;
            self.voice_state.input_ready = false;
            self.sync_voice_gate();
            self.emit_voice_state();
        } else {
            if self.audio_enabled
                && (self.known_input_keys.is_empty() || self.default_input_stable_key.is_none())
            {
                self.schedule_refresh_known_input_keys(false, false);
                self.sync_active_input_key_and_gain(false);
            }
            self.voice_state.message = None;
            self.ensure_capture_started();
            self.emit_voice_state();
        }
        Ok(())
    }

    pub(super) fn apply_deafened(&mut self, deafened: bool) -> Result<(), SessionError> {
        if self.audio_enabled {
            self.voice.set_deafened(deafened)?;
        }
        self.voice_state.deafened = deafened;
        self.finish_local_voice_change(DIRTY_INPUT_MUTED | DIRTY_OUTPUT_MUTED, deafened);
        Ok(())
    }

    /// 离开只是服务器上的标志，不影响本地音频采集与播放。
    pub(super) fn apply_away(&mut self, away: bool) {
        self.manual_away = away;
        self.refresh_effective_away();
        self.voice_report
            .mark_dirty(DIRTY_AWAY, ReportInstant::now());
        self.emit_voice_state();
        self.sync_self_voice_to_snapshot();
    }

    /// 已连接服务器时测试麦克风对外声明离开，并带上当前语言的测试文案。
    fn mic_test_away_active(&self) -> bool {
        self.voice_state.testing_mic && self.client.is_some()
    }

    pub(super) fn local_away_message(&self) -> &str {
        if self.mic_test_away_active() {
            &self.mic_test_away_message
        } else {
            ""
        }
    }

    pub(super) fn local_voice_flags(&self) -> VoiceFlagsSnapshot {
        VoiceFlagsSnapshot::from_voice_state(
            &self.voice_state,
            self.local_away_message(),
            self.voice_state.input_ready || self.capture_active,
            self.voice_state.output_ready || self.playback_active,
        )
    }

    /// 按操作者的手动离开意图与测试状态刷新对外有效的离开标志，返回是否变化。
    pub(super) fn refresh_effective_away(&mut self) -> bool {
        let away = self.manual_away || self.mic_test_away_active();
        let changed = self.voice_state.away != away;
        self.voice_state.away = away;
        changed
    }

    /// 电平代次：已连接用连接代次；未连接但在测试麦克风时用独立的测试代次。
    pub(super) fn level_scope(&self) -> Option<u64> {
        match self.state {
            SessionState::Connected { .. } => Some(self.connection_epoch),
            _ => self.mic_test_level_scope(),
        }
    }

    pub(super) fn mic_test_level_scope(&self) -> Option<u64> {
        self.voice_state
            .testing_mic
            .then_some(crate::events::MIC_TEST_LEVEL_EPOCH)
    }

    pub(super) fn apply_level_scope(&self, scope: Option<u64>) {
        if let Err(err) = self.voice.set_meter_epoch(scope) {
            crate::log_warn!(error = err.to_string(); "failed to update level scope");
        }
        self.levels.set_epoch(scope);
    }

    /// 测试麦克风：本地回环试听真实的降噪与语音门限效果，不向服务器发送语音。
    /// 返回是否需要向服务器上报离开状态。
    pub(super) fn set_mic_test(
        &mut self,
        enabled: bool,
        away_message: Option<String>,
    ) -> Result<bool, SessionError> {
        let message_changed = match away_message {
            Some(message) if message != self.mic_test_away_message => {
                self.mic_test_away_message = message;
                true
            }
            _ => false,
        };
        if enabled == self.voice_state.testing_mic {
            if !(enabled && message_changed && self.mic_test_away_active()) {
                return Ok(false);
            }
            self.voice_report
                .mark_dirty(DIRTY_AWAY, ReportInstant::now());
            self.sync_self_voice_to_snapshot();
            return Ok(true);
        }

        if self.audio_enabled {
            self.voice.set_loopback_test(enabled)?;
        }
        self.voice_state.testing_mic = enabled;
        tracing::info!(
            target: "session",
            enabled,
            connected = self.client.is_some(),
            "microphone test toggled"
        );
        self.audio_since = Instant::now();
        // 门控先于引擎关闭：开启前正在发言时，淡出尾帧与单个 EOS 仍经收尾段发出。
        self.sync_voice_gate();
        self.apply_level_scope(self.level_scope());
        if enabled {
            if self.audio_enabled
                && self.client.is_none()
                && let Err(err) = self.voice.start_playback(self.output_device.clone())
            {
                crate::log_warn!(error = err.to_string(); "failed to start audio playback");
                self.voice_state.message = Some(crate::notices::VOICE_OUTPUT_UNAVAILABLE.into());
            }
            self.ensure_capture_started();
        } else if self.client.is_none() {
            if self.audio_enabled {
                let _ = self.voice.stop();
            }
            self.capture_active = false;
            self.playback_active = false;
            self.voice_state.input_ready = false;
            self.voice_state.output_ready = false;
        } else if !self.session_wants_capture() && self.capture_active {
            let _ = self.voice.stop_capture();
            self.capture_active = false;
        }

        let connected = self.client.is_some();
        self.refresh_effective_away();
        if connected {
            self.voice_report
                .mark_dirty(DIRTY_AWAY, ReportInstant::now());
            self.sync_self_voice_to_snapshot();
        }
        self.emit_self_speaking(false);
        self.emit_voice_state();
        Ok(connected)
    }

    /// 会话离开时（`Actor::teardown`）停止测试麦克风，不上报服务器。
    pub(super) fn stop_mic_test_for_teardown(&mut self) {
        if !self.voice_state.testing_mic {
            return;
        }
        if self.audio_enabled {
            let _ = self.voice.set_loopback_test(false);
        }
        self.voice_state.testing_mic = false;
        self.refresh_effective_away();
        self.apply_level_scope(self.level_scope());
        self.emit_voice_state();
    }

    fn finish_local_voice_change(&mut self, dirty_mask: u8, close_ptt: bool) {
        self.audio_since = Instant::now();
        if close_ptt {
            self.emit_self_speaking(false);
            self.voice_state.ptt_active = false;
            if self.audio_enabled {
                let _ = self.voice.set_ptt_active(false);
            }
        }
        self.voice_report
            .mark_dirty(dirty_mask, ReportInstant::now());
        self.emit_voice_state();
        self.sync_self_voice_to_snapshot();
    }

    fn sync_self_voice_to_snapshot(&mut self) {
        let Some(self_id) = self.self_client_id else {
            return;
        };
        let flags = self.local_voice_flags();
        self.directory.update_client_flags(
            self_id,
            ClientFlagsPatch {
                input_muted: Some(flags.input_muted),
                output_muted: Some(flags.output_muted),
                has_input_hardware: Some(flags.input_hardware),
                has_output_hardware: Some(flags.output_hardware),
                away: Some(flags.away),
                away_message: Some(&flags.away_message),
            },
        );
        let mut row = self
            .directory
            .known_client_row(self_id)
            .unwrap_or_else(|| ClientView {
                id: self_id,
                nickname: self
                    .reconnect
                    .last_nickname()
                    .map(str::to_string)
                    .unwrap_or_default(),
                uid: self.self_uid.clone().unwrap_or_default(),
                channel_id: self.self_channel_id,
                ..ClientView::default()
            });
        row.input_muted = Some(flags.input_muted);
        row.output_muted = Some(flags.output_muted);
        row.has_input_hardware = Some(flags.input_hardware);
        row.has_output_hardware = Some(flags.output_hardware);
        row.away = Some(flags.away);
        row.away_message = Some(flags.away_message);
        self.enrich_client(&mut row);
        self.emit_ui_directory_event(SessionEvent::ClientUpdated(row));
    }

    fn schedule_voice_report_signal(&self, delay: Duration, seq: u64) {
        let epoch = self.connection_epoch;
        let signals = self.signals.clone();
        tokio::spawn(async move {
            tokio::time::sleep(delay).await;
            let _ = signals.send(SessionSignal::ReportVoiceFlags { epoch, seq });
        });
    }

    /// 把自己的静音/聋听/离开状态经节流合并后上报给服务器，其他客户端才能看到标志。
    /// 本地门控已经生效，上报失败只记日志并在彻底失败时提示用户，不回滚本地状态。
    pub(super) async fn request_state_update(&mut self) {
        self.report_voice_flags_step(VoiceReportMode::Leading).await;
    }

    pub(super) async fn report_voice_flags_step(&mut self, mode: VoiceReportMode) {
        let Some(client) = self.client.clone() else {
            return;
        };
        let now = ReportInstant::now();
        match self.voice_report.try_begin(mode, now) {
            None => return,
            Some(VoiceReportDecision::ScheduleTrailing {
                wait,
                seq,
                coalesced,
                window,
            }) => {
                self.emit(SessionEvent::Log {
                    level: "debug".into(),
                    message: format!(
                        "state report entered the throttle window; scheduled trailing coalesce: coalesced={coalesced}, wait_ms={}, window_ms={}",
                        wait.as_millis(),
                        window.as_millis()
                    ),
                });
                self.schedule_voice_report_signal(wait, seq);
                return;
            }
            Some(VoiceReportDecision::AlreadyScheduled { coalesced, window }) => {
                self.emit(SessionEvent::Log {
                    level: "debug".into(),
                    message: format!(
                        "state report merged into the pending window: coalesced={coalesced}, window_ms={}",
                        window.as_millis()
                    ),
                });
                return;
            }
            Some(VoiceReportDecision::SendNow { coalesced, window }) => {
                if coalesced > 0 {
                    self.emit(SessionEvent::Log {
                        level: "debug".into(),
                        message: format!(
                            "sending coalesced state snapshot: coalesced={coalesced}, window_ms={}",
                            window.as_millis()
                        ),
                    });
                }
            }
        }

        let sent = self.local_voice_flags();
        let props = sent.to_update_properties();
        let result = match tsclient_rs::update_client(&client, &props).await {
            Ok(()) => Ok(()),
            Err(tsclient_rs::Error::ServerError { ref id, .. }) if id == "0" => Ok(()),
            Err(err) => Err(err),
        };
        match result {
            Ok(()) => {
                let current_local = self.local_voice_flags();
                let was_backed_off = self.voice_report.flood_retries > 0;
                self.voice_report.record_success(sent, &current_local);
                if was_backed_off {
                    self.emit(SessionEvent::Log {
                        level: "debug".into(),
                        message: format!(
                            "state reporting recovered; backoff window reset to {} ms",
                            VOICE_REPORT_BASE_WINDOW.as_millis()
                        ),
                    });
                }
            }
            Err(err) => {
                let is_flood = is_flood_error(&err);
                match self
                    .voice_report
                    .record_failure(is_flood, ReportInstant::now())
                {
                    VoiceFailureOutcome::FloodBackoff {
                        wait,
                        seq,
                        retry,
                        coalesced,
                    } => {
                        self.emit(SessionEvent::Log {
                            level: "debug".into(),
                            message: format!(
                                "state report hit 524; backing off: retry={retry}, backoff_ms={}, coalesced={coalesced}, error={err}",
                                wait.as_millis()
                            ),
                        });
                        self.schedule_voice_report_signal(wait, seq);
                    }
                    VoiceFailureOutcome::GiveUp { notify_ui, retries } => {
                        self.emit(SessionEvent::Log {
                            level: "warn".into(),
                            message: format!(
                                "state report failed (retries={retries}, unconfirmed=true): {err}"
                            ),
                        });
                        if notify_ui {
                            self.emit(SessionEvent::Failed {
                                message: crate::notices::VOICE_SYNC_FAILED.into(),
                            });
                        }
                    }
                }
            }
        }
    }

    pub(super) fn set_ptt_mode(&mut self, enabled: bool) -> Result<(), SessionError> {
        if self.audio_enabled {
            self.voice.set_ptt_mode(enabled)?;
        }
        self.voice_state.ptt_mode = enabled;
        self.audio_since = Instant::now();
        if enabled && !self.voice_state.ptt_active {
            self.emit_self_speaking(false);
        }
        if !enabled {
            self.voice_state.ptt_active = false;
        }
        self.emit_voice_state();
        Ok(())
    }

    pub(super) fn set_ptt_active(&mut self, active: bool) -> Result<(), SessionError> {
        if !self.voice_state.ptt_mode {
            return Ok(());
        }
        let active = active && !self.voice_state.muted && !self.voice_state.deafened;
        let prev_active = self.voice_state.ptt_active;
        let prev_audio_since = self.audio_since;

        self.voice_state.ptt_active = active;
        if active {
            self.audio_since = Instant::now();
        }
        self.sync_voice_gate();

        if self.audio_enabled
            && let Err(err) = self.voice.set_ptt_active(active)
        {
            self.voice_state.ptt_active = prev_active;
            self.audio_since = prev_audio_since;
            self.sync_voice_gate();
            return Err(err.into());
        }

        if !active {
            self.emit_self_speaking(false);
        }
        self.emit_voice_state();
        Ok(())
    }

    /// 已连接服务器或正在测试麦克风时，音频引擎流处于运行期，设备变更需实时下发。
    fn voice_engine_active(&self) -> bool {
        self.client.is_some() || self.voice_state.testing_mic
    }

    pub(super) fn set_audio_devices(
        &mut self,
        input: Option<String>,
        output: Option<String>,
    ) -> Result<(), SessionError> {
        let input = normalize_device_id(input);
        let output = normalize_device_id(output);
        if self.input_device == input && self.output_device == output {
            return Ok(());
        }
        let prev_input = self.input_device.clone();
        let prev_output = self.output_device.clone();
        self.input_device = input;
        self.output_device = output;
        if let Err(err) = self.persist_audio_devices() {
            self.input_device = prev_input;
            self.output_device = prev_output;
            return Err(err);
        }
        tracing::info!(
            target: "session",
            input_changed = self.input_device != prev_input,
            output_changed = self.output_device != prev_output,
            input = self.input_device.as_deref().unwrap_or("default"),
            output = self.output_device.as_deref().unwrap_or("default"),
            "audio devices switched"
        );
        if self.input_device != prev_input {
            let needs_refresh = match self.input_device.as_deref() {
                Some(id) => !self.known_input_keys.contains_key(id),
                None => self.default_input_stable_key.is_none(),
            };
            if needs_refresh {
                self.schedule_refresh_known_input_keys(false, true);
            }
            self.sync_active_input_key_and_gain(true);
        }
        if self.audio_enabled && self.voice_engine_active() {
            if self.input_device != prev_input {
                self.voice.set_input_device(self.input_device.clone())?;
            }
            if self.output_device != prev_output {
                self.voice.set_output_device(self.output_device.clone())?;
            }
        }
        Ok(())
    }

    pub(super) fn set_mic_gain(&mut self, gain_db: i32, persist: bool) -> Result<(), SessionError> {
        let clamped = audio::gain::clamp_mic_gain_db(gain_db);
        let prev_gains = self.mic_gains.clone();
        let prev_dirty = self.mic_gain_dirty;
        let prev_gain_db = self.voice_state.mic_gain_db;

        AudioSettings::upsert_mic_gain(&mut self.mic_gains, &self.active_input_stable_key, clamped);
        if persist {
            if !self.store_path.as_os_str().is_empty()
                && let Err(err) = SettingsManager::update_mic_gains(self.mic_gains.clone())
                    .map_err(SessionError::Storage)
            {
                self.mic_gains = prev_gains;
                self.mic_gain_dirty = prev_dirty;
                return Err(err);
            }
            self.mic_gain_dirty = false;
        } else {
            self.mic_gain_dirty = true;
        }

        self.voice_state.mic_gain_db = clamped;
        let _ = self.voice.set_mic_gain_db(clamped);
        if prev_gain_db != clamped || persist {
            self.emit_voice_state();
        }
        Ok(())
    }

    fn resolve_selected_input_stable_key(&self) -> String {
        match self.input_device.as_deref() {
            Some(id) => self.known_input_keys.get(id).cloned().unwrap_or_else(|| {
                audio::recovery::stable_device_memory_key(id, id, None, None, None)
            }),
            None => self
                .default_input_stable_key
                .clone()
                .unwrap_or_else(|| audio::recovery::DEFAULT_DEVICE_MEMORY_KEY.to_string()),
        }
    }

    fn sync_active_input_key_and_gain(&mut self, emit_event: bool) {
        let next_key = self.resolve_selected_input_stable_key();
        self.apply_resolved_input_stable_key(next_key, emit_event);
    }

    fn apply_resolved_input_stable_key(&mut self, next_key: String, emit_event: bool) {
        let normalized = AudioSettings::normalize_device_key(&next_key).to_string();
        let next_gain = AudioSettings::lookup_mic_gain(&self.mic_gains, &normalized);
        let gain_changed = self.voice_state.mic_gain_db != next_gain;
        let key_changed = self.active_input_stable_key != normalized;
        if key_changed {
            self.active_input_stable_key = normalized;
            self.mic_gain_dirty = false;
        }
        if gain_changed || key_changed {
            self.voice_state.mic_gain_db = next_gain;
            let _ = self.voice.set_mic_gain_db(next_gain);
        }
        if emit_event && gain_changed {
            self.emit_voice_state();
        }
    }

    fn persist_audio_devices(&self) -> Result<(), SessionError> {
        if self.store_path.as_os_str().is_empty() {
            return Ok(());
        }
        SettingsManager::update_audio_devices(self.input_device.clone(), self.output_device.clone())
            .map_err(SessionError::Storage)
    }

    pub(super) fn reconcile_audio_devices(
        &mut self,
        inputs: &[AudioDeviceView],
        outputs: &[AudioDeviceView],
    ) {
        self.reconcile_audio_device_options(Some(inputs), Some(outputs));
    }

    fn reconcile_audio_device_options(
        &mut self,
        inputs: Option<&[AudioDeviceView]>,
        outputs: Option<&[AudioDeviceView]>,
    ) {
        let reset_input = inputs.is_some_and(|list| {
            self.input_device
                .as_ref()
                .is_some_and(|id| !list.iter().any(|device| &device.id == id))
        });
        let reset_output = outputs.is_some_and(|list| {
            self.output_device
                .as_ref()
                .is_some_and(|id| !list.iter().any(|device| &device.id == id))
        });
        if !reset_input && !reset_output {
            return;
        }
        if reset_input {
            self.input_device = None;
        }
        if reset_output {
            self.output_device = None;
        }
        if let Err(err) = self.persist_audio_devices() {
            crate::log_warn!(
                error = err.to_string();
                "failed to persist fallback audio devices"
            );
        }
        if self.audio_enabled && self.voice_engine_active() {
            if reset_input {
                let _ = self.voice.set_input_device(None);
            }
            if reset_output {
                let _ = self.voice.set_output_device(None);
            }
        }
        self.emit(SessionEvent::AudioDevicesReset {
            input: reset_input,
            output: reset_output,
        });
    }

    fn record_input_device_keys(
        &mut self,
        keyed_inputs: Vec<(AudioDeviceView, String)>,
    ) -> Vec<AudioDeviceView> {
        self.known_input_keys.clear();
        let mut default_key: Option<String> = None;
        let mut first_key: Option<String> = None;
        let mut inputs = Vec::with_capacity(keyed_inputs.len());
        for (view, key) in keyed_inputs {
            let normalized_key = AudioSettings::normalize_device_key(&key).to_string();
            if first_key.is_none() && normalized_key != audio::recovery::DEFAULT_DEVICE_MEMORY_KEY {
                first_key = Some(normalized_key.clone());
            }
            if view.is_default && normalized_key != audio::recovery::DEFAULT_DEVICE_MEMORY_KEY {
                default_key = Some(normalized_key.clone());
            }
            self.known_input_keys
                .insert(view.id.clone(), normalized_key);
            inputs.push(view);
        }
        self.default_input_stable_key = default_key.or(first_key);
        inputs
    }

    pub(super) fn schedule_startup_audio_devices(&self) {
        if !self.audio_enabled {
            return;
        }
        let Ok(handle) = tokio::runtime::Handle::try_current() else {
            return;
        };
        let include_outputs = self.output_device.is_some();
        let signals = self.signals.clone();
        handle.spawn_blocking(move || {
            let keyed_inputs = audio::device::input_devices().ok().map(|entries| {
                entries
                    .into_iter()
                    .map(|info| {
                        let key = info.stable_key.clone();
                        (AudioDeviceView::from(info), key)
                    })
                    .collect()
            });
            let outputs = if include_outputs {
                audio::device::output_devices()
                    .ok()
                    .map(|entries| entries.into_iter().map(AudioDeviceView::from).collect())
            } else {
                None
            };
            let _ = signals.send(SessionSignal::StartupAudioDevicesLoaded {
                keyed_inputs,
                outputs,
            });
        });
    }

    pub(super) fn schedule_refresh_known_input_keys(
        &mut self,
        clear_default_on_error: bool,
        emit_voice_state: bool,
    ) {
        if !self.audio_enabled {
            return;
        }
        let Ok(handle) = tokio::runtime::Handle::try_current() else {
            return;
        };
        self.input_keys_refresh_gen = self.input_keys_refresh_gen.wrapping_add(1);
        let generation = self.input_keys_refresh_gen;
        let signals = self.signals.clone();
        handle.spawn_blocking(move || {
            let keyed_inputs = audio::device::input_devices().ok().map(|entries| {
                entries
                    .into_iter()
                    .map(|info| {
                        let key = info.stable_key.clone();
                        (AudioDeviceView::from(info), key)
                    })
                    .collect()
            });
            let _ = signals.send(SessionSignal::InputDeviceKeysRefreshed {
                generation,
                keyed_inputs,
                clear_default_on_error,
                emit_voice_state,
            });
        });
    }

    pub(super) fn handle_input_device_keys_refreshed(
        &mut self,
        generation: u64,
        keyed_inputs: Option<Vec<(AudioDeviceView, String)>>,
        clear_default_on_error: bool,
        emit_voice_state: bool,
    ) {
        if generation != self.input_keys_refresh_gen {
            return;
        }
        match keyed_inputs {
            Some(entries) => {
                let _ = self.record_input_device_keys(entries);
            }
            None if clear_default_on_error && self.input_device.is_none() => {
                self.default_input_stable_key = None;
            }
            None => {}
        }
        self.sync_active_input_key_and_gain(emit_voice_state);
    }

    /// 启动阶段统一记录输入设备稳定指纹、校验已保存设备是否存在，并同步当前激活设备的麦克风增益记忆。
    pub(super) fn reconcile_startup_audio_devices(
        &mut self,
        keyed_inputs: Option<Vec<(AudioDeviceView, String)>>,
        outputs: Option<Vec<AudioDeviceView>>,
    ) {
        let inputs = keyed_inputs.map(|entries| self.record_input_device_keys(entries));
        self.reconcile_audio_device_options(inputs.as_deref(), outputs.as_deref());
        if inputs.is_some() {
            self.sync_active_input_key_and_gain(true);
        }
    }

    #[cfg(test)]
    pub(super) fn finish_list_audio_devices(
        &mut self,
        inputs: Vec<AudioDeviceView>,
        outputs: Vec<AudioDeviceView>,
    ) -> AudioDevicesView {
        let keyed_inputs: Vec<(AudioDeviceView, String)> = inputs
            .into_iter()
            .map(|view| {
                let key = audio::recovery::stable_device_memory_key(
                    &view.id, &view.name, None, None, None,
                );
                (view, key)
            })
            .collect();
        self.finish_list_audio_devices_with_keys(keyed_inputs, outputs)
    }

    pub(super) fn finish_list_audio_devices_with_keys(
        &mut self,
        keyed_inputs: Vec<(AudioDeviceView, String)>,
        outputs: Vec<AudioDeviceView>,
    ) -> AudioDevicesView {
        let inputs = self.record_input_device_keys(keyed_inputs);
        self.reconcile_audio_devices(&inputs, &outputs);
        self.sync_active_input_key_and_gain(true);
        AudioDevicesView {
            inputs,
            outputs,
            current_input_id: self.input_device.clone(),
            current_output_id: self.output_device.clone(),
        }
    }

    pub(super) fn spawn_list_audio_devices(
        &self,
        reply: oneshot::Sender<Result<AudioDevicesView, SessionError>>,
    ) {
        let signals = self.signals.clone();
        let Ok(handle) = tokio::runtime::Handle::try_current() else {
            let _ = reply.send(Err(SessionError::Closed));
            return;
        };
        handle.spawn_blocking(move || {
            let result = (|| {
                let keyed_inputs: Vec<(AudioDeviceView, String)> = audio::device::input_devices()
                    .map_err(SessionError::Audio)?
                    .into_iter()
                    .map(|info| {
                        let key = info.stable_key.clone();
                        (AudioDeviceView::from(info), key)
                    })
                    .collect();
                let outputs: Vec<AudioDeviceView> = audio::device::output_devices()
                    .map_err(SessionError::Audio)?
                    .into_iter()
                    .map(AudioDeviceView::from)
                    .collect();
                Ok((keyed_inputs, outputs))
            })();
            let _ = signals.send(SessionSignal::AudioDevicesListed { result, reply });
        });
    }

    pub(super) fn handle_audio_devices_listed(
        &mut self,
        result: AudioDeviceEnumeration,
        reply: oneshot::Sender<Result<AudioDevicesView, SessionError>>,
    ) {
        if let Err(err) = &result {
            tracing::warn!(target: "session", error = %err, "failed to enumerate audio devices");
        }
        let view = result.map(|(keyed_inputs, outputs)| {
            self.finish_list_audio_devices_with_keys(keyed_inputs, outputs)
        });
        let _ = reply.send(view);
    }

    pub(super) fn apply_self_channel(
        &mut self,
        channel_id: u64,
        codec: Option<i32>,
        codec_quality: Option<i32>,
    ) {
        if self.self_channel_id == channel_id {
            self.apply_channel_codec(codec, codec_quality);
            self.sync_priority_speakers();
            self.sync_streams_view();
            return;
        }
        let prev_channel = self.self_channel_id;
        self.self_channel_id = channel_id;
        self.audio_since = Instant::now();
        if let SessionState::Connected { client_id, .. } = self.state.clone() {
            self.set_state(SessionState::Connected {
                client_id,
                channel_id,
            });
        }
        if channel_id == 0 {
            if self.capture_active && !self.voice_state.testing_mic {
                let _ = self.voice.stop_capture();
                self.capture_active = false;
            }
            self.current_codec_quality = None;
            self.clear_priority_speakers();
            self.sync_voice_gate();
            self.on_stream_self_channel_changed(prev_channel, channel_id);
            return;
        }
        self.apply_channel_codec(codec, codec_quality);
        self.sync_priority_speakers();
        self.on_stream_self_channel_changed(prev_channel, channel_id);
    }

    pub(super) fn apply_channel_codec(&mut self, codec: Option<i32>, codec_quality: Option<i32>) {
        let Some(codec) = codec else {
            self.current_codec = 0;
            self.current_codec_quality = None;
            self.sync_voice_gate();
            if self.audio_enabled {
                crate::log_warn!("channel codec is unavailable");
                self.stop_capture_with_message(crate::notices::VOICE_CODEC_UNAVAILABLE);
            }
            return;
        };
        if !is_supported_codec(codec) {
            self.current_codec = codec;
            self.current_codec_quality = None;
            self.sync_voice_gate();
            if self.audio_enabled {
                crate::log_warn!(codec = codec; "unsupported channel codec");
                self.stop_capture_with_message(crate::notices::VOICE_CODEC_UNSUPPORTED);
            }
            return;
        }
        let codec_changed = self.current_codec != codec;
        let quality_changed = self.current_codec_quality != codec_quality;
        if self.audio_enabled
            && (codec_changed || quality_changed || !self.capture_active)
            && let Err(err) = self.voice.set_channel_codec_config(codec, codec_quality)
        {
            crate::log_warn!(error = err.to_string(); "failed to set channel codec");
            self.voice_state.message = Some(crate::notices::VOICE_CODEC_FAILED.into());
            self.emit_voice_state();
            return;
        }
        self.current_codec_quality = codec_quality;
        if codec_changed {
            self.current_codec = codec;
            self.audio_since = Instant::now();
            self.sync_voice_gate();
            if codec != VOICE_CODEC {
                self.reset_adaptive_fec();
            } else {
                self.update_adaptive_fec();
            }
        }
        if !self.audio_enabled {
            return;
        }
        self.voice_state.message = None;
        self.ensure_capture_started();
        self.emit_voice_state();
    }

    /// 同步当前频道内远端优先发言人清单到播放混音层，仅集合变化时下发。
    pub(super) fn sync_priority_speakers(&mut self) {
        let mut next: Vec<i32> = if self.client.is_some() && self.self_channel_id != 0 {
            let (_, clients) = self.directory.snapshot_slices();
            clients
                .iter()
                .filter(|client| {
                    client.channel_id == self.self_channel_id
                        && Some(client.id) != self.self_client_id
                        && client.is_priority_speaker == Some(true)
                })
                .map(|client| client.id)
                .collect()
        } else {
            Vec::new()
        };
        next.sort_unstable();
        next.dedup();
        if next != self.last_priority_speakers {
            self.last_priority_speakers = next.clone();
            let _ = self.voice.set_priority_speakers(next);
        }
    }

    pub(super) fn clear_priority_speakers(&mut self) {
        if !self.last_priority_speakers.is_empty() {
            self.last_priority_speakers.clear();
            let _ = self.voice.set_priority_speakers(Vec::new());
        }
    }

    pub(super) fn reset_adaptive_fec(&mut self) {
        if let Some(perc) = self.adaptive_fec.reset() {
            let _ = self.voice.set_packet_loss_perc(perc);
        }
    }

    pub(super) fn update_adaptive_fec(&mut self) {
        if self.current_codec != VOICE_CODEC {
            self.reset_adaptive_fec();
            return;
        }
        let Some(monitor) = &self.network_monitor else {
            return;
        };
        let (server_outbound, local_keepalive, local_total) = monitor.fec_loss_inputs();
        if let Some(next_perc) = self.adaptive_fec.observe(
            server_outbound,
            local_keepalive,
            local_total,
            self.connection_info_denied,
        ) {
            // 仅在档位变化时才会走到这里，不会逐周期刷屏。
            tracing::debug!(
                target: "session",
                packet_loss_perc = next_perc,
                server_denied = self.connection_info_denied,
                "adaptive FEC tier changed"
            );
            if let Err(err) = self.voice.set_packet_loss_perc(next_perc) {
                tracing::debug!(
                    target: "session",
                    packet_loss_perc = next_perc,
                    error = %err,
                    "failed to apply adaptive FEC tier"
                );
            }
        }
    }

    /// 会话语音本身是否需要采集：已连接、在频道中且频道编码可用。
    fn session_wants_capture(&self) -> bool {
        self.client.is_some() && self.self_channel_id != 0 && is_supported_codec(self.current_codec)
    }

    fn ensure_capture_started(&mut self) {
        if !self.audio_enabled
            || !self.mic_permitted
            || !(self.session_wants_capture() || self.voice_state.testing_mic)
        {
            if !self.mic_permitted {
                self.capture_active = false;
            }
            self.sync_voice_gate();
            return;
        }
        if self.capture_active {
            return;
        }
        self.sync_persisted_vad();
        let _ = self.voice.set_muted(self.voice_state.muted);
        let _ = self.voice.set_deafened(self.voice_state.deafened);
        let _ = self.voice.set_ptt_mode(self.voice_state.ptt_mode);
        let _ = self.voice.set_ptt_active(self.voice_state.ptt_active);
        if let Err(err) = self.voice.start_capture(self.input_device.clone()) {
            crate::log_warn!(error = err.to_string(); "failed to start audio capture");
            self.voice_state.message = Some(crate::notices::VOICE_INPUT_UNAVAILABLE.into());
            self.capture_active = false;
        } else {
            self.capture_active = true;
        }
        self.sync_voice_gate();
    }

    fn stop_capture_with_message(&mut self, notice: &str) {
        // 测试麦克风固定使用人声编码，频道编码不可用时仍保留测试采集。
        if self.capture_active && !self.voice_state.testing_mic {
            let _ = self.voice.stop_capture();
            self.capture_active = false;
        }
        self.voice_state.message = Some(notice.to_string());
        self.emit_voice_state();
    }
    pub(super) fn handle_audio(&mut self, event: AudioEvent) -> bool {
        match event {
            AudioEvent::Outbound {
                codec,
                data,
                produced_at,
            } => {
                self.sync_voice_gate();
                self.voice_tx_gate.borrow_mut().dispatch_outbound(
                    codec,
                    data,
                    produced_at,
                    Instant::now(),
                );
                false
            }
            AudioEvent::Talkers { client_ids } => {
                self.emit_speaking(client_ids);
                false
            }
            AudioEvent::SelfSpeaking { speaking } => {
                let effective = speaking && self.voice_gate_open();
                self.emit_self_speaking(effective);
                false
            }
            AudioEvent::CaptureState { ready } => {
                let prev = self.voice_state.input_ready || self.capture_active;
                self.voice_state.input_ready = ready;
                if ready {
                    self.voice_state.message = None;
                }
                self.capture_active = ready;
                self.sync_voice_gate();
                self.emit_voice_state();
                let next = self.voice_state.input_ready || self.capture_active;
                if prev != next && self.client.is_some() {
                    self.sync_self_voice_to_snapshot();
                    true
                } else {
                    false
                }
            }
            AudioEvent::CaptureDeviceChanged { stable_key } => {
                match stable_key {
                    Some(key) => {
                        let normalized = AudioSettings::normalize_device_key(&key).to_string();
                        if let Some(id) = self.input_device.as_ref() {
                            self.known_input_keys.insert(id.clone(), normalized.clone());
                        } else if normalized != audio::recovery::DEFAULT_DEVICE_MEMORY_KEY {
                            self.default_input_stable_key = Some(normalized.clone());
                        }
                        self.apply_resolved_input_stable_key(normalized, true);
                    }
                    None => {
                        if self.input_device.is_none() {
                            if self.audio_enabled {
                                self.schedule_refresh_known_input_keys(true, true);
                            }
                            self.sync_active_input_key_and_gain(true);
                        }
                    }
                }
                false
            }
            AudioEvent::PlaybackState { ready } => {
                let prev = self.voice_state.output_ready || self.playback_active;
                self.voice_state.output_ready = ready;
                self.playback_active = ready;
                if ready {
                    self.voice_state.message = None;
                }
                self.emit_voice_state();
                let next = self.voice_state.output_ready || self.playback_active;
                if prev != next && self.client.is_some() {
                    self.sync_self_voice_to_snapshot();
                    true
                } else {
                    false
                }
            }
            AudioEvent::DeviceFallback { stage } => {
                match stage {
                    AudioStage::Capture => {
                        tracing::info!(
                            target: "session",
                            stage = "capture",
                            "audio device unavailable; fell back to the system default"
                        );
                        self.input_device = None;
                        if let Err(err) = self.persist_audio_devices() {
                            crate::log_warn!(
                                error = err.to_string();
                                "failed to persist fallback input device"
                            );
                        }
                        if self.audio_enabled {
                            self.schedule_refresh_known_input_keys(true, true);
                        }
                        self.sync_active_input_key_and_gain(true);
                        self.emit(SessionEvent::AudioDevicesReset {
                            input: true,
                            output: false,
                        });
                    }
                    AudioStage::Playback => {
                        tracing::info!(
                            target: "session",
                            stage = "playback",
                            "audio device unavailable; fell back to the system default"
                        );
                        self.output_device = None;
                        if let Err(err) = self.persist_audio_devices() {
                            crate::log_warn!(
                                error = err.to_string();
                                "failed to persist fallback output device"
                            );
                        }
                        self.emit(SessionEvent::AudioDevicesReset {
                            input: false,
                            output: true,
                        });
                    }
                    AudioStage::Codec => {}
                }
                false
            }
            AudioEvent::Error { stage, message } => {
                crate::log_warn!(
                    stage = format!("{stage:?}"),
                    error = message;
                    "audio pipeline error"
                );
                let notice = match stage {
                    AudioStage::Capture => crate::notices::VOICE_CAPTURE_FAILED,
                    AudioStage::Playback => crate::notices::VOICE_PLAYBACK_FAILED,
                    AudioStage::Codec => crate::notices::VOICE_CODEC_FAILED,
                };
                self.voice_state.message = Some(notice.into());
                self.emit_voice_state();
                false
            }
        }
    }

    pub(super) fn voice_tx_snapshot(&self) -> VoiceTxGate {
        VoiceTxGate {
            client: self.client.clone(),
            connected: matches!(self.state, SessionState::Connected { .. }),
            self_channel_id: self.self_channel_id,
            capture_active: self.capture_active,
            muted: self.voice_state.muted,
            deafened: self.voice_state.deafened,
            ptt_mode: self.voice_state.ptt_mode,
            ptt_active: self.voice_state.ptt_active,
            testing_mic: self.voice_state.testing_mic,
            current_codec: self.current_codec,
            audio_since: self.audio_since,
            active_eos_pending: false,
            closing: None,
        }
    }

    pub(super) fn sync_voice_gate(&self) {
        self.voice_tx_gate
            .borrow_mut()
            .update_from(self.voice_tx_snapshot());
    }

    pub(super) fn voice_gate_open(&self) -> bool {
        self.voice_tx_snapshot().voice_gate_open()
    }

    #[cfg(test)]
    pub(super) fn can_send_voice(&self, codec: i32, produced_at: Instant, now: Instant) -> bool {
        self.voice_tx_snapshot()
            .can_send_voice(codec, produced_at, now)
    }

    pub(super) fn apply_audio_settings(&mut self, audio: &AudioSettings) {
        let _ = self
            .voice
            .set_vad_config(audio.vad_threshold, audio.vad_hangover_frames);
        let _ = self.voice.set_noise_suppression(audio.noise_suppression);
        let next_input = normalize_device_id(audio.input_device_id.clone());
        let input_changed = self.input_device != next_input;
        self.input_device = next_input;
        self.output_device = normalize_device_id(audio.output_device_id.clone());
        if input_changed {
            let needs_refresh = match self.input_device.as_deref() {
                Some(id) => !self.known_input_keys.contains_key(id),
                None => self.default_input_stable_key.is_none(),
            };
            if needs_refresh {
                self.schedule_refresh_known_input_keys(false, true);
            }
        }
        if !self.mic_gain_dirty {
            let mut normalized = audio.clone();
            normalized.normalize_mic_gains();
            self.mic_gains = normalized.mic_gains;
            self.sync_active_input_key_and_gain(true);
        }
    }

    pub(super) fn sync_persisted_vad(&mut self) {
        if self.store_path.as_os_str().is_empty() {
            return;
        }
        if let Ok(audio) = SettingsManager::with(|s| s.audio.clone()) {
            self.apply_audio_settings(&audio);
        }
    }

    pub(super) fn start_voice(&mut self) {
        if !self.audio_enabled {
            return;
        }
        self.sync_persisted_vad();
        let _ = self.voice.set_muted(self.voice_state.muted);
        let _ = self.voice.set_deafened(self.voice_state.deafened);
        let _ = self.voice.set_ptt_mode(self.voice_state.ptt_mode);
        let _ = self.voice.set_ptt_active(self.voice_state.ptt_active);
        if let Err(err) = self.voice.start_playback(self.output_device.clone()) {
            crate::log_warn!(error = err.to_string(); "failed to start audio playback");
            self.voice_state.message = Some(crate::notices::VOICE_OUTPUT_UNAVAILABLE.into());
            self.playback_active = false;
        } else {
            self.playback_active = true;
        }
        self.capture_active = false;
        self.ensure_capture_started();
    }

    pub(super) fn stop_voice(&mut self) {
        // 测试麦克风跨越断开继续进行，本地采集与播放保留到操作者停止测试。
        if !self.voice_state.testing_mic {
            if self.audio_enabled {
                let _ = self.voice.stop();
            }
            self.capture_active = false;
            self.playback_active = false;
        }
        self.sync_voice_gate();
    }

    async fn toggle_headless_voice_flag(&mut self, which: HeadlessVoiceToggle) {
        if !matches!(self.state, SessionState::Connected { .. }) {
            return;
        }
        let changed = match which {
            HeadlessVoiceToggle::Mic => {
                let target = !self.voice_state.muted;
                self.apply_muted(target).is_ok()
            }
            HeadlessVoiceToggle::Speaker => {
                let target = !self.voice_state.deafened;
                self.apply_deafened(target).is_ok()
            }
            HeadlessVoiceToggle::Away => {
                let target = !self.voice_state.away;
                self.apply_away(target);
                true
            }
        };
        if changed {
            let (toggle, enabled) = match which {
                HeadlessVoiceToggle::Mic => ("mic_muted", self.voice_state.muted),
                HeadlessVoiceToggle::Speaker => ("speaker_deafened", self.voice_state.deafened),
                HeadlessVoiceToggle::Away => ("away", self.voice_state.away),
            };
            tracing::info!(target: "session", toggle, enabled, "headless voice flag toggled");
            self.request_state_update().await;
        }
    }

    pub(super) async fn handle_headless_hotkey(
        &mut self,
        action: crate::HeadlessHotkeyAction,
        pressed: bool,
    ) {
        match action {
            crate::HeadlessHotkeyAction::PushToTalk => {
                if pressed {
                    if matches!(self.state, SessionState::Connected { .. })
                        && self.voice_state.ptt_mode
                    {
                        // 按住说话每次发言都会触发，只记 DEBUG，失败记 WARN。
                        tracing::debug!(target: "session", pressed, "headless push-to-talk");
                        if let Err(err) = self.set_ptt_active(true) {
                            tracing::warn!(target: "session", pressed, error = %err, "headless push-to-talk failed");
                        }
                    }
                } else {
                    tracing::debug!(target: "session", pressed, "headless push-to-talk");
                    if let Err(err) = self.set_ptt_active(false) {
                        tracing::warn!(target: "session", pressed, error = %err, "headless push-to-talk failed");
                    }
                }
            }
            crate::HeadlessHotkeyAction::ToggleMic => {
                if pressed {
                    self.toggle_headless_voice_flag(HeadlessVoiceToggle::Mic)
                        .await;
                }
            }
            crate::HeadlessHotkeyAction::ToggleSpeaker => {
                if pressed {
                    self.toggle_headless_voice_flag(HeadlessVoiceToggle::Speaker)
                        .await;
                }
            }
            crate::HeadlessHotkeyAction::ToggleAway => {
                if pressed {
                    self.toggle_headless_voice_flag(HeadlessVoiceToggle::Away)
                        .await;
                }
            }
            crate::HeadlessHotkeyAction::ToggleVoiceMode => {
                if pressed && matches!(self.state, SessionState::Connected { .. }) {
                    let target = !self.voice_state.ptt_mode;
                    match self.set_ptt_mode(target) {
                        Ok(()) => tracing::info!(
                            target: "session",
                            ptt_mode = target,
                            "headless voice mode toggled"
                        ),
                        Err(err) => tracing::warn!(
                            target: "session",
                            ptt_mode = target,
                            error = %err,
                            "headless voice mode toggle failed"
                        ),
                    }
                }
            }
        }
    }

    pub(super) async fn handle_headless_tray_action(&mut self, action: crate::HeadlessTrayAction) {
        match action {
            crate::HeadlessTrayAction::ToggleMic => {
                self.toggle_headless_voice_flag(HeadlessVoiceToggle::Mic)
                    .await;
            }
            crate::HeadlessTrayAction::ToggleSpeaker => {
                self.toggle_headless_voice_flag(HeadlessVoiceToggle::Speaker)
                    .await;
            }
            crate::HeadlessTrayAction::ToggleAway => {
                self.toggle_headless_voice_flag(HeadlessVoiceToggle::Away)
                    .await;
            }
            crate::HeadlessTrayAction::Disconnect => {
                if matches!(
                    self.state,
                    SessionState::Connected { .. } | SessionState::Reconnecting { .. }
                ) {
                    tracing::info!(target: "session", "headless tray requested disconnect");
                    if let Err(err) = self.disconnect().await {
                        tracing::warn!(
                            target: "session",
                            code = command_error_code(&err),
                            error = %err,
                            "headless tray disconnect failed"
                        );
                    }
                }
            }
        }
    }
}

enum HeadlessVoiceToggle {
    Mic,
    Speaker,
    Away,
}

pub(super) const MAX_CLOSING_TAIL_FRAMES: u8 = audio::capture::MAX_PENDING_FRAMES as u8 + 2;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) struct ClosingTalkspurt {
    pub codec: i32,
    pub since: Instant,
    pub tail_frames_remaining: u8,
    pub eos_pending: bool,
}

#[derive(Clone)]
pub(super) struct VoiceTxGate {
    pub client: Option<Arc<Client>>,
    pub connected: bool,
    pub self_channel_id: u64,
    pub capture_active: bool,
    pub muted: bool,
    pub deafened: bool,
    pub ptt_mode: bool,
    pub ptt_active: bool,
    /// 测试麦克风期间上行门控关闭：只放行收尾段的淡出尾帧与 EOS。
    pub testing_mic: bool,
    pub current_codec: i32,
    pub audio_since: Instant,
    pub active_eos_pending: bool,
    pub closing: Option<ClosingTalkspurt>,
}

impl Default for VoiceTxGate {
    fn default() -> Self {
        Self {
            client: None,
            connected: false,
            self_channel_id: 0,
            capture_active: false,
            muted: false,
            deafened: false,
            ptt_mode: false,
            ptt_active: false,
            testing_mic: false,
            current_codec: VOICE_CODEC,
            audio_since: Instant::now(),
            active_eos_pending: false,
            closing: None,
        }
    }
}

impl VoiceTxGate {
    pub(super) fn update_from(&mut self, snapshot: VoiceTxGate) {
        let was_open = self.voice_gate_open();
        let prev_since = self.audio_since;
        let prev_codec = self.current_codec;
        let prev_channel = self.self_channel_id;

        self.client = snapshot.client;
        self.connected = snapshot.connected;
        self.self_channel_id = snapshot.self_channel_id;
        self.capture_active = snapshot.capture_active;
        self.muted = snapshot.muted;
        self.deafened = snapshot.deafened;
        self.ptt_mode = snapshot.ptt_mode;
        self.ptt_active = snapshot.ptt_active;
        self.testing_mic = snapshot.testing_mic;
        self.current_codec = snapshot.current_codec;
        self.audio_since = snapshot.audio_since;

        let now_open = self.voice_gate_open();
        if !self.connected || self.self_channel_id == 0 || prev_channel != self.self_channel_id {
            self.active_eos_pending = false;
            self.closing = None;
            return;
        }

        if self.muted || self.deafened || !self.capture_active {
            // 静音、聋听或停采后立即禁止任何非空音频尾帧，只保留尚未发出的单个 EOS。
            if let Some(closing) = &mut self.closing {
                closing.tail_frames_remaining = 0;
            }
            if was_open {
                self.closing = Some(ClosingTalkspurt {
                    codec: prev_codec,
                    since: prev_since,
                    tail_frames_remaining: 0,
                    eos_pending: self.active_eos_pending,
                });
                self.active_eos_pending = false;
            }
            return;
        }

        if was_open
            && (!now_open || prev_codec != self.current_codec || prev_since != self.audio_since)
        {
            self.closing = Some(ClosingTalkspurt {
                codec: prev_codec,
                since: prev_since,
                tail_frames_remaining: MAX_CLOSING_TAIL_FRAMES,
                eos_pending: true,
            });
            self.active_eos_pending = false;
        }
    }

    pub(super) fn voice_gate_open(&self) -> bool {
        self.connected
            && self.self_channel_id != 0
            && self.capture_active
            && !self.muted
            && !self.deafened
            && !self.testing_mic
            && (!self.ptt_mode || self.ptt_active)
    }

    pub(super) fn can_send_voice(&self, codec: i32, produced_at: Instant, now: Instant) -> bool {
        self.voice_gate_open()
            && codec == self.current_codec
            && produced_at >= self.audio_since
            && now.saturating_duration_since(produced_at) <= MAX_VOICE_QUEUE_DELAY
    }

    pub(super) fn dispatch_outbound(
        &mut self,
        codec: i32,
        data: Vec<u8>,
        produced_at: Instant,
        now: Instant,
    ) -> bool {
        if !self.connected
            || self.self_channel_id == 0
            || now.saturating_duration_since(produced_at) > MAX_VOICE_QUEUE_DELAY
        {
            return false;
        }
        if data.is_empty() {
            if let Some(closing) = self.closing
                && closing.eos_pending
                && codec == closing.codec
                && produced_at >= closing.since
            {
                self.closing = None;
                if let Some(client) = &self.client {
                    send_voice_packet(client, data, codec);
                }
                return true;
            }
            if self.voice_gate_open()
                && self.active_eos_pending
                && codec == self.current_codec
                && produced_at >= self.audio_since
            {
                self.active_eos_pending = false;
                if let Some(client) = &self.client {
                    send_voice_packet(client, data, codec);
                }
                return true;
            }
            return false;
        }
        if data.len() > MAX_PACKET_BYTES {
            crate::log_error!(
                size = data.len(),
                max = MAX_PACKET_BYTES;
                "encoding layer constraint violated: packet exceeds budget"
            );
            return false;
        }
        if self.can_send_voice(codec, produced_at, now) {
            self.closing = None;
            self.active_eos_pending = true;
        } else if let Some(closing) = &mut self.closing
            && closing.tail_frames_remaining > 0
            && codec == closing.codec
            && produced_at >= closing.since
        {
            closing.tail_frames_remaining -= 1;
            closing.eos_pending = true;
        } else {
            return false;
        }
        if let Some(client) = &self.client {
            send_voice_packet(client, data, codec);
        }
        true
    }
}

fn send_voice_packet(client: &Client, data: Vec<u8>, codec: i32) {
    if let Err(err) = client.send_voice(data, codec) {
        handle_send_voice_error(err);
    }
}

pub(super) fn handle_send_voice_error(err: tsclient_rs::Error) {
    match err {
        tsclient_rs::Error::NotConnected => {}
        tsclient_rs::Error::VoiceFrameTooLarge { size, max_size } => {
            tracing::warn!(
                target: "session",
                size,
                max_size,
                "voice frame exceeded transport limit; dropped"
            );
        }
        other => {
            tracing::debug!(
                target: "session",
                error = %other,
                "failed to send voice packet"
            );
        }
    }
}

pub(super) fn normalize_device_id(id: Option<String>) -> Option<String> {
    id.filter(|value| !value.trim().is_empty())
}

impl From<audio::device::DeviceInfo> for AudioDeviceView {
    fn from(info: audio::device::DeviceInfo) -> Self {
        Self {
            id: info.id,
            name: info.name,
            is_default: info.is_default,
        }
    }
}
/// 官方客户端的标志语义：deafen 同时置 input 与 output，解除 deafen 后
/// input 恢复用户自己的静音选择。
pub(super) fn mute_flags(muted: bool, deafened: bool) -> (&'static str, &'static str) {
    (
        if muted || deafened { "1" } else { "0" },
        if deafened { "1" } else { "0" },
    )
}

#[cfg(test)]
mod tests {
    use std::collections::VecDeque;

    use super::*;
    use crate::actor::test_support::*;

    #[test]
    fn queued_voice_requires_fresh_data_and_an_open_gate() {
        let mut actor = audio_actor();
        let at = actor.audio_since;
        let now = at + Duration::from_millis(20);
        assert!(actor.can_send_voice(VOICE_CODEC, at, now));
        assert!(!actor.can_send_voice(
            VOICE_CODEC,
            at,
            at + MAX_VOICE_QUEUE_DELAY + Duration::from_millis(1)
        ));
        actor.audio_since = at + Duration::from_millis(1);
        assert!(!actor.can_send_voice(VOICE_CODEC, at, now));
        actor.audio_since = at;
        actor.voice_state.muted = true;
        assert!(!actor.can_send_voice(VOICE_CODEC, at, now));
        actor.voice_state.muted = false;
        actor.voice_state.ptt_mode = true;
        assert!(!actor.can_send_voice(VOICE_CODEC, at, now));
        actor.voice_state.ptt_active = true;
        assert!(actor.can_send_voice(VOICE_CODEC, at, now));
        actor.voice_state.deafened = true;
        assert!(!actor.can_send_voice(VOICE_CODEC, at, now));
        actor.voice_state.deafened = false;
        actor.capture_active = false;
        assert!(!actor.can_send_voice(VOICE_CODEC, at, now));
    }

    #[test]
    fn outbound_voice_guard_uses_the_encoder_budget() {
        let mut actor = audio_actor();
        let mut events = actor.events.subscribe();
        actor.handle_audio(AudioEvent::Outbound {
            codec: VOICE_CODEC,
            data: vec![0; MAX_PACKET_BYTES],
            produced_at: Instant::now(),
        });
        assert!(events.try_recv().is_err());
        assert!(actor.voice_state.message.is_none());

        actor.handle_audio(AudioEvent::Outbound {
            codec: VOICE_CODEC,
            data: vec![0; MAX_PACKET_BYTES + 1],
            produced_at: Instant::now(),
        });
        // 防御性拦截超限包：断言未发出且未污染 UI message 状态
        assert!(events.try_recv().is_err());
        assert!(actor.voice_state.message.is_none());
    }

    #[test]
    fn mute_cycle_discards_already_queued_voice_and_readiness_preserves_ptt_intent() {
        let mut actor = audio_actor();
        let queued = Instant::now();
        actor.apply_muted(true).unwrap();
        actor.apply_muted(false).unwrap();
        assert!(!actor.can_send_voice(VOICE_CODEC, queued, Instant::now()));
        actor.voice_state.ptt_mode = true;
        actor.voice_state.ptt_active = false;
        actor.handle_audio(AudioEvent::CaptureState { ready: true });
        assert!(actor.voice_state.input_ready);
        assert!(actor.voice_state.ptt_mode);
        assert!(!actor.voice_state.ptt_active);
        let mut events = actor.events.subscribe();
        actor.handle_audio(AudioEvent::SelfSpeaking { speaking: true });
        assert!(matches!(
            events.try_recv(),
            Ok(SessionEvent::SelfSpeaking { speaking: false })
        ));
    }

    #[test]
    fn mute_flags_follow_official_deafen_semantics() {
        assert_eq!(mute_flags(false, false), ("0", "0"));
        assert_eq!(mute_flags(true, false), ("1", "0"));
        // deafen 同时置两个标志，覆盖用户当前的静音选择。
        assert_eq!(mute_flags(false, true), ("1", "1"));
        assert_eq!(mute_flags(true, true), ("1", "1"));
    }

    #[test]
    fn voice_report_state_coalesces_burst_and_fires_trailing_idempotently() {
        let mut state = VoiceReportState::new();
        let t0 = ReportInstant::now();

        state.mark_dirty(DIRTY_INPUT_MUTED, t0);
        assert_eq!(
            state.try_begin(VoiceReportMode::Leading, t0),
            Some(VoiceReportDecision::SendNow {
                coalesced: 0,
                window: VOICE_REPORT_BASE_WINDOW,
            })
        );

        // 窗口内连续切换 9 次（含切回原状态），仅首次调度尾随，后续合并计数递增。
        for i in 1..=9 {
            let at = t0 + Duration::from_millis(i * 50);
            state.mark_dirty(DIRTY_INPUT_MUTED, at);
            let decision = state.try_begin(VoiceReportMode::Leading, at);
            if i == 1 {
                assert_eq!(
                    decision,
                    Some(VoiceReportDecision::ScheduleTrailing {
                        wait: VOICE_REPORT_BASE_WINDOW - Duration::from_millis(50),
                        seq: 1,
                        coalesced: 1,
                        window: VOICE_REPORT_BASE_WINDOW,
                    })
                );
            } else {
                assert_eq!(
                    decision,
                    Some(VoiceReportDecision::AlreadyScheduled {
                        coalesced: i as u32,
                        window: VOICE_REPORT_BASE_WINDOW,
                    })
                );
            }
        }

        // 过期序号定时器被忽略；匹配序号在窗口末发送合并后的最终状态。
        let t_end = t0 + VOICE_REPORT_BASE_WINDOW;
        assert_eq!(
            state.try_begin(VoiceReportMode::Timer { seq: 99 }, t_end),
            None
        );
        assert_eq!(
            state.try_begin(VoiceReportMode::Timer { seq: 1 }, t_end),
            Some(VoiceReportDecision::SendNow {
                coalesced: 9,
                window: VOICE_REPORT_BASE_WINDOW,
            })
        );
    }

    #[test]
    fn voice_report_state_backs_off_on_524_and_resets_on_success_or_stops_at_cap() {
        let mut state = VoiceReportState::new();
        let t0 = ReportInstant::now();
        state.mark_dirty(DIRTY_INPUT_MUTED, t0);
        assert!(state.try_begin(VoiceReportMode::Leading, t0).is_some());

        let expected_waits = [
            Duration::from_millis(1200),
            Duration::from_millis(2400),
            Duration::from_millis(4800),
            Duration::from_secs(8),
            Duration::from_secs(8),
        ];
        let mut now = t0;
        for (idx, expected_wait) in expected_waits.iter().enumerate() {
            let outcome = state.record_failure(true, now);
            assert_eq!(
                outcome,
                VoiceFailureOutcome::FloodBackoff {
                    wait: *expected_wait,
                    seq: (idx + 1) as u64,
                    retry: (idx + 1) as u32,
                    coalesced: 0,
                }
            );
            now += Duration::from_millis(500);
            assert!(
                state
                    .try_begin(
                        VoiceReportMode::Timer {
                            seq: (idx + 1) as u64
                        },
                        now
                    )
                    .is_some()
            );
        }

        // 成功一次后退避窗口立刻回到 600ms，失败计数归零。
        let ok_snap = VoiceFlagsSnapshot {
            input_muted: true,
            output_muted: false,
            away: false,
            away_message: String::new(),
            ..VoiceFlagsSnapshot::default()
        };
        state.record_success(ok_snap.clone(), &ok_snap);
        assert_eq!(state.window, VOICE_REPORT_BASE_WINDOW);
        assert_eq!(state.flood_retries, 0);
        assert_eq!(state.dirty_mask, 0);
        assert!(!state.unconfirmed);

        // 连续 524 达到次数上限时放弃重试并仅通知一次，后续再操作时重新激活。
        let t_retry = now + Duration::from_secs(1);
        state.mark_dirty(DIRTY_AWAY, t_retry);
        for attempt in 1..=VOICE_REPORT_MAX_FLOOD_RETRIES {
            let outcome = state.record_failure(true, t_retry);
            if attempt < VOICE_REPORT_MAX_FLOOD_RETRIES {
                assert!(matches!(outcome, VoiceFailureOutcome::FloodBackoff { .. }));
            } else {
                assert_eq!(
                    outcome,
                    VoiceFailureOutcome::GiveUp {
                        notify_ui: true,
                        retries: VOICE_REPORT_MAX_FLOOD_RETRIES,
                    }
                );
            }
        }
        assert!(state.unconfirmed);
        assert!(!state.trailing_scheduled);
        // 非 524 错误在同一失败串内不重复弹通知。
        assert_eq!(
            state.record_failure(false, t_retry),
            VoiceFailureOutcome::GiveUp {
                notify_ui: false,
                retries: VOICE_REPORT_MAX_FLOOD_RETRIES,
            }
        );

        // 下一次用户操作清除 unconfirmed 并允许重新调度。
        let t_next = t_retry + Duration::from_secs(20);
        state.mark_dirty(DIRTY_AWAY, t_next);
        assert!(!state.unconfirmed);
        assert_eq!(
            state.record_failure(false, t_next),
            VoiceFailureOutcome::GiveUp {
                notify_ui: true,
                retries: 0,
            }
        );
    }

    #[test]
    fn voice_report_state_resolve_self_flags_respects_dirty_bits_and_server_updates() {
        let mut state = VoiceReportState::new();
        let t0 = ReportInstant::now();
        let local_muted = VoiceFlagsSnapshot {
            input_muted: true,
            output_muted: false,
            away: false,
            away_message: String::new(),
            ..VoiceFlagsSnapshot::default()
        };
        state.mark_dirty(DIRTY_INPUT_MUTED, t0);
        assert!(state.try_begin(VoiceReportMode::Leading, t0).is_some());
        state.mark_dirty(DIRTY_INPUT_MUTED, t0 + Duration::from_millis(50));
        assert!(matches!(
            state.try_begin(VoiceReportMode::Leading, t0 + Duration::from_millis(50)),
            Some(VoiceReportDecision::ScheduleTrailing { .. })
        ));

        // 尾随调度仍在挂起时，旧回显不能覆盖本地 dirty 字段，但可更新非 dirty 的 away 字段。
        let resolved_pending = state.resolve_self_flags(
            &VoiceFlagsSnapshot::default(),
            Some(true),
            Some(false),
            Some(true),
            None,
        );
        assert!(!resolved_pending.input_muted);
        assert!(resolved_pending.away);
        assert_ne!(state.dirty_mask & DIRTY_INPUT_MUTED, 0);

        // 尾随定时触发并上报成功后，dirty 位清除。
        assert!(
            state
                .try_begin(
                    VoiceReportMode::Timer { seq: 1 },
                    t0 + VOICE_REPORT_BASE_WINDOW
                )
                .is_some()
        );
        state.record_success(local_muted.clone(), &local_muted);
        assert_eq!(state.dirty_mask, 0);
        let settled =
            state.resolve_self_flags(&local_muted, Some(true), Some(false), Some(false), None);
        assert_eq!(settled, local_muted);
    }

    struct RecordingClientUpdateMiddleware {
        calls: Arc<std::sync::Mutex<Vec<String>>>,
        next_result: Arc<std::sync::Mutex<VecDeque<Result<(), tsclient_rs::Error>>>>,
    }

    impl tsclient_rs::CommandMiddleware for RecordingClientUpdateMiddleware {
        fn wrap(&self, _: TestCommandHandler) -> TestCommandHandler {
            let calls = Arc::clone(&self.calls);
            let next_result = Arc::clone(&self.next_result);
            Arc::new(move |command| {
                let calls = Arc::clone(&calls);
                let next_result = Arc::clone(&next_result);
                Box::pin(async move {
                    if command.starts_with("clientupdate") {
                        calls.lock().unwrap().push(command);
                        return next_result.lock().unwrap().pop_front().unwrap_or_else(|| {
                            Err(tsclient_rs::Error::ServerError {
                                id: "0".into(),
                                server_message: "ok".into(),
                                extra_message: None,
                            })
                        });
                    }
                    Err(tsclient_rs::Error::ServerError {
                        id: "0".into(),
                        server_message: "ok".into(),
                        extra_message: None,
                    })
                })
            })
        }
    }

    #[tokio::test]
    async fn rapid_mute_toggles_coalesce_client_update_calls_and_keep_local_voice_instant() {
        tokio::task::LocalSet::new()
            .run_until(async {
                let calls = Arc::new(std::sync::Mutex::new(Vec::new()));
                let client = Client::new(
                    tsclient_rs::generateIdentity(0),
                    "127.0.0.1:9987".into(),
                    "test".into(),
                    tsclient_rs::ClientOptions {
                        command_middleware: vec![Box::new(RecordingClientUpdateMiddleware {
                            calls: Arc::clone(&calls),
                            next_result: Arc::new(std::sync::Mutex::new(VecDeque::new())),
                        })],
                        ..Default::default()
                    },
                );
                client.mark_connected();

                let mut actor = audio_actor();
                actor.self_client_id = Some(1);
                actor.client = Some(Arc::new(client));
                let mut events = actor.events.subscribe();

                let mut voice_events = Vec::new();
                for i in 0..10 {
                    actor.apply_muted(i % 2 == 0).unwrap();
                    actor.request_state_update().await;
                    while let Ok(ev) = events.try_recv() {
                        if let SessionEvent::Voice(v) = ev {
                            voice_events.push(v.muted);
                        }
                    }
                }

                // 本地 Voice 事件 10 次切换均有即时输出，但期间仅发了 1 次 Leading clientupdate。
                assert_eq!(voice_events.len(), 10);
                assert!(!actor.voice_state.muted);
                assert_eq!(calls.lock().unwrap().len(), 1);
                assert!(calls.lock().unwrap()[0].contains("client_input_muted=1"));

                // 到达基础窗口末后，尾随合并再发 1 次最终状态（共计 2 次）。
                let signal = tokio::time::timeout(Duration::from_secs(2), actor.signal_rx.recv())
                    .await
                    .expect("trailing report timer")
                    .expect("trailing report signal");
                actor.handle_signal(signal).await;

                let recorded = calls.lock().unwrap().clone();
                assert_eq!(recorded.len(), 2);
                assert!(recorded[1].contains("client_input_muted=0"));
            })
            .await;
    }

    #[tokio::test]
    async fn flood_524_triggers_backoff_without_warn_and_non_524_notifies_once() {
        tokio::task::LocalSet::new()
            .run_until(async {
                let calls = Arc::new(std::sync::Mutex::new(Vec::new()));
                let results = Arc::new(std::sync::Mutex::new(VecDeque::from([
                    Err(tsclient_rs::Error::ServerError {
                        id: "524".into(),
                        server_message: "client is flooding".into(),
                        extra_message: None,
                    }),
                    Err(tsclient_rs::Error::ServerError {
                        id: "0".into(),
                        server_message: "ok".into(),
                        extra_message: None,
                    }),
                    Err(tsclient_rs::Error::ServerError {
                        id: "2568".into(),
                        server_message: "insufficient client permissions".into(),
                        extra_message: None,
                    }),
                ])));
                let client = Client::new(
                    tsclient_rs::generateIdentity(0),
                    "127.0.0.1:9987".into(),
                    "test".into(),
                    tsclient_rs::ClientOptions {
                        command_middleware: vec![Box::new(RecordingClientUpdateMiddleware {
                            calls: Arc::clone(&calls),
                            next_result: results,
                        })],
                        ..Default::default()
                    },
                );
                client.mark_connected();

                let mut actor = audio_actor();
                actor.self_client_id = Some(1);
                actor.client = Some(Arc::new(client));
                let mut events = actor.events.subscribe();

                actor.apply_muted(true).unwrap();
                actor.request_state_update().await;

                // 524 进入退避（debug 日志直通 tracing 而不入广播通道），不发 warn 或 Failed 弹窗。
                assert_eq!(actor.voice_report.flood_retries, 1);
                assert_eq!(actor.voice_report.window, Duration::from_millis(1200));
                assert!(actor.voice_report.trailing_scheduled);
                let first_round: Vec<SessionEvent> =
                    std::iter::from_fn(|| events.try_recv().ok()).collect();
                assert!(!first_round.iter().any(|ev| matches!(
                    ev,
                    SessionEvent::Log { level, .. } if level == "warn"
                ) || matches!(
                    ev,
                    SessionEvent::Failed { .. }
                )));

                // 1200ms 退避后重试成功，基础窗口恢复为 600ms。
                let signal = tokio::time::timeout(Duration::from_secs(3), actor.signal_rx.recv())
                    .await
                    .expect("backoff timer")
                    .expect("backoff signal");
                actor.handle_signal(signal).await;
                assert_eq!(actor.voice_report.window, VOICE_REPORT_BASE_WINDOW);
                assert_eq!(calls.lock().unwrap().len(), 2);

                // 模拟冷却窗口已过后新操作遇非 524 错误：停重试、记 warn、触发一次 Failed 提示，本地仍保持状态。
                actor.voice_report.last_attempt =
                    Some(ReportInstant::now() - VOICE_REPORT_BASE_WINDOW);
                actor.apply_away(true);
                actor.request_state_update().await;
                assert!(actor.voice_state.away);
                assert!(actor.voice_report.unconfirmed);

                let second_round: Vec<SessionEvent> =
                    std::iter::from_fn(|| events.try_recv().ok()).collect();
                assert!(second_round.iter().any(|ev| matches!(
                    ev,
                    SessionEvent::Log { level, .. } if level == "warn"
                )));
                assert_eq!(
                    second_round
                        .iter()
                        .filter(|ev| matches!(ev, SessionEvent::Failed { .. }))
                        .count(),
                    1
                );
            })
            .await;
    }

    #[test]
    fn device_fallback_resets_actor_device_and_emits_event() {
        let mut actor = audio_actor();
        actor.input_device = Some("aaudio:10".into());
        actor.output_device = Some("aaudio:20".into());
        let mut events = actor.events.subscribe();

        actor.handle_audio(AudioEvent::DeviceFallback {
            stage: AudioStage::Playback,
        });
        assert_eq!(actor.output_device, None);
        assert_eq!(actor.input_device.as_deref(), Some("aaudio:10"));
        assert!(matches!(
            events.try_recv(),
            Ok(SessionEvent::AudioDevicesReset {
                input: false,
                output: true
            })
        ));
    }

    #[test]
    fn denied_mic_permission_keeps_muted_and_clears_capture_state() {
        let mut actor = audio_actor();
        actor.voice_state.input_ready = true;
        actor.set_mic_permitted(false).unwrap();
        assert!(!actor.mic_permitted);
        assert!(!actor.capture_active);
        assert!(!actor.voice_state.input_ready);

        // 无麦克风权限时不能解静音。
        actor.apply_muted(false).unwrap();
        assert!(actor.voice_state.muted);

        // 授予权限后允许解静音。
        actor.set_mic_permitted(true).unwrap();
        actor.apply_muted(false).unwrap();
        assert!(!actor.voice_state.muted);
    }

    #[tokio::test]
    async fn audio_settings_vad_parameters_reach_voice_engine() {
        tokio::task::LocalSet::new()
            .run_until(async {
                let mut actor = audio_actor();
                // 默认取 AudioSettings::default()（0.015, 15, noise_suppression=true）。
                assert_eq!(actor.voice.vad_config().unwrap(), (0.015, 15));
                assert!(actor.voice.noise_suppression().unwrap());

                let custom = AudioSettings {
                    vad_threshold: 0.045,
                    vad_hangover_frames: 6,
                    noise_suppression: false,
                    ..AudioSettings::default()
                };
                assert!(
                    actor
                        .handle(SessionCommand::SyncAudioSettings(custom))
                        .await
                );
                assert_eq!(actor.voice.vad_config().unwrap(), (0.045, 6));
                assert!(!actor.voice.noise_suppression().unwrap());
            })
            .await;
    }

    #[test]
    fn voice_tx_gate_allows_closing_tail_on_ptt_release_and_blocks_audio_immediately_on_mute() {
        // 1. PTT 松开后仍放行受限的收尾淡出帧与 1 个 0 字节 EOS 尾包，随后彻底关闭门控。
        let mut actor = audio_actor();
        actor.set_ptt_mode(true).unwrap();
        actor.set_ptt_active(true).unwrap();
        let start_ts = actor.audio_since;
        assert!(actor.voice_tx_gate.borrow_mut().dispatch_outbound(
            VOICE_CODEC,
            vec![1, 2],
            start_ts,
            Instant::now(),
        ));

        actor.set_ptt_active(false).unwrap();
        for idx in 0..MAX_CLOSING_TAIL_FRAMES {
            assert!(actor.voice_tx_gate.borrow_mut().dispatch_outbound(
                VOICE_CODEC,
                vec![idx, idx + 1],
                start_ts,
                Instant::now(),
            ));
        }
        assert!(!actor.voice_tx_gate.borrow_mut().dispatch_outbound(
            VOICE_CODEC,
            vec![99, 100],
            start_ts,
            Instant::now(),
        ));
        assert!(actor.voice_tx_gate.borrow_mut().dispatch_outbound(
            VOICE_CODEC,
            vec![],
            Instant::now(),
            Instant::now(),
        ));
        assert!(!actor.voice_tx_gate.borrow_mut().dispatch_outbound(
            VOICE_CODEC,
            vec![],
            Instant::now(),
            Instant::now(),
        ));

        // 2. 静音或聋听切换后立即拒绝所有非空音频包，仅放行 1 个 EOS 包，不放行重复 EOS 或后续语音。
        for use_deafen in [false, true] {
            let mut mute_actor = audio_actor();
            let mute_start = mute_actor.audio_since;
            assert!(mute_actor.voice_tx_gate.borrow_mut().dispatch_outbound(
                VOICE_CODEC,
                vec![1, 2],
                mute_start,
                Instant::now(),
            ));
            if use_deafen {
                mute_actor.apply_deafened(true).unwrap();
            } else {
                mute_actor.apply_muted(true).unwrap();
            }
            assert!(!mute_actor.voice_tx_gate.borrow_mut().dispatch_outbound(
                VOICE_CODEC,
                vec![3, 4],
                mute_start,
                Instant::now(),
            ));
            assert!(mute_actor.voice_tx_gate.borrow_mut().dispatch_outbound(
                VOICE_CODEC,
                vec![],
                mute_start,
                Instant::now(),
            ));
            assert!(!mute_actor.voice_tx_gate.borrow_mut().dispatch_outbound(
                VOICE_CODEC,
                vec![],
                mute_start,
                Instant::now(),
            ));
            assert!(!mute_actor.voice_tx_gate.borrow_mut().dispatch_outbound(
                VOICE_CODEC,
                vec![5, 6],
                Instant::now(),
                Instant::now(),
            ));
        }
    }

    #[test]
    fn voice_tx_gate_preserves_closing_tail_across_reopen_and_rejects_stale_eos_in_new_talkspurt() {
        let mut actor = audio_actor();
        actor.set_ptt_mode(true).unwrap();
        actor.set_ptt_active(true).unwrap();
        let first_ts = Instant::now() - Duration::from_millis(10);
        actor.audio_since = first_ts;
        actor.sync_voice_gate();
        assert!(actor.voice_tx_gate.borrow_mut().dispatch_outbound(
            VOICE_CODEC,
            vec![1, 2],
            first_ts,
            Instant::now(),
        ));

        // 结束第一段发言后立刻再次按下 PTT（新一段在旧尾包尚未派发前打开）。
        actor.set_ptt_active(false).unwrap();
        actor.set_ptt_active(true).unwrap();
        let second_ts = actor.audio_since;
        let first_tail_ts = first_ts + Duration::from_millis(2);
        assert!(first_tail_ts >= first_ts && first_tail_ts < second_ts);

        // 先到达的第一段收尾帧与 EOS 仍应被正常放行，不破坏淡出与结束标记。
        assert!(actor.voice_tx_gate.borrow_mut().dispatch_outbound(
            VOICE_CODEC,
            vec![3, 4],
            first_tail_ts,
            Instant::now(),
        ));
        assert!(actor.voice_tx_gate.borrow_mut().dispatch_outbound(
            VOICE_CODEC,
            vec![],
            first_tail_ts,
            Instant::now(),
        ));

        // 新一段开始发包后，任何迟到的旧段过期 EOS 不得打断新一段发言。
        assert!(actor.voice_tx_gate.borrow_mut().dispatch_outbound(
            VOICE_CODEC,
            vec![5, 6],
            second_ts,
            Instant::now(),
        ));
        assert!(!actor.voice_tx_gate.borrow_mut().dispatch_outbound(
            VOICE_CODEC,
            vec![],
            first_tail_ts,
            Instant::now(),
        ));
        // 新一段自己的 EOS 仍可正常放行。
        assert!(actor.voice_tx_gate.borrow_mut().dispatch_outbound(
            VOICE_CODEC,
            vec![],
            second_ts,
            Instant::now(),
        ));
    }

    #[test]
    fn voice_tx_gate_preserves_old_codec_tail_and_eos_across_repeated_syncs() {
        use audio::format::MUSIC_CODEC;

        let mut actor = audio_actor();
        actor.audio_enabled = true;
        let old_ts = actor.audio_since;
        assert!(actor.voice_tx_gate.borrow_mut().dispatch_outbound(
            VOICE_CODEC,
            vec![1, 2],
            old_ts,
            Instant::now(),
        ));

        actor.apply_channel_codec(Some(MUSIC_CODEC), Some(10));
        // 模拟伴随的状态/快照再次触发同步门控。
        actor.sync_voice_gate();
        actor.emit_voice_state();

        // 旧编码尾帧与旧编码 EOS 仍可发出，不被后续同步覆盖为 MUSIC_CODEC。
        assert!(actor.voice_tx_gate.borrow_mut().dispatch_outbound(
            VOICE_CODEC,
            vec![3, 4],
            old_ts,
            Instant::now(),
        ));
        assert!(actor.voice_tx_gate.borrow_mut().dispatch_outbound(
            VOICE_CODEC,
            vec![],
            old_ts,
            Instant::now(),
        ));
        // 新编码音频包正常通过。
        assert!(actor.voice_tx_gate.borrow_mut().dispatch_outbound(
            MUSIC_CODEC,
            vec![7, 8],
            actor.audio_since,
            Instant::now(),
        ));
    }

    #[test]
    fn set_ptt_active_updates_audio_since_and_gate_before_capture_command() {
        let mut actor = audio_actor();
        actor.audio_enabled = true;
        actor.set_ptt_mode(true).unwrap();
        let stale_ts = actor.audio_since - Duration::from_millis(5);

        actor.set_ptt_active(true).unwrap();
        assert!(actor.voice_state.ptt_active);
        assert!(actor.voice_tx_gate.borrow().ptt_active);
        assert_eq!(actor.voice_tx_gate.borrow().audio_since, actor.audio_since);
        assert!(!actor.voice_tx_gate.borrow_mut().dispatch_outbound(
            VOICE_CODEC,
            vec![1, 2],
            stale_ts,
            Instant::now(),
        ));
        assert!(actor.voice_tx_gate.borrow_mut().dispatch_outbound(
            VOICE_CODEC,
            vec![1, 2],
            actor.audio_since,
            Instant::now(),
        ));
    }

    fn sample_client(id: i32, uid: &str, channel_id: u64) -> ClientView {
        ClientView {
            id,
            nickname: format!("User-{id}"),
            uid: uid.into(),
            channel_id,
            ..ClientView::default()
        }
    }

    #[tokio::test]
    async fn resolve_self_flags_and_client_events_maintain_authoritative_state() {
        let mut report = VoiceReportState::new();
        report.mark_dirty(DIRTY_ALL, ReportInstant::now());
        let local = VoiceFlagsSnapshot {
            input_muted: true,
            output_muted: true,
            away: true,
            away_message: String::new(),
            ..VoiceFlagsSnapshot::default()
        };
        let lagged = report.resolve_self_flags(&local, Some(false), Some(false), Some(false), None);
        assert_eq!(lagged, local);
        assert_eq!(report.dirty_mask, DIRTY_ALL);

        let confirmed = report.resolve_self_flags(&local, Some(true), Some(true), Some(true), None);
        assert_eq!(confirmed, local);
        assert_eq!(report.dirty_mask, 0);

        let server_cleared_away =
            report.resolve_self_flags(&local, Some(false), Some(false), Some(false), None);
        assert!(server_cleared_away.input_muted);
        assert!(server_cleared_away.output_muted);
        assert!(!server_cleared_away.away);

        let mut actor = audio_actor();
        let mut events = actor.events.subscribe();
        actor.connection_epoch = 4;
        actor.self_client_id = Some(1);
        actor.self_channel_id = 5;
        actor.voice_state.muted = true;
        actor.voice_state.away = true;
        actor
            .voice_report
            .mark_dirty(DIRTY_INPUT_MUTED | DIRTY_AWAY, ReportInstant::now());

        let mut self_row = sample_client(1, "self-uid", 5);
        self_row.input_muted = Some(false);
        self_row.away = Some(false);
        actor.apply_self_voice_flags_to_row(&mut self_row);
        assert_eq!(self_row.input_muted, Some(true));
        assert_eq!(self_row.output_muted, Some(false));
        assert_eq!(self_row.away, Some(true));

        let mut peer_bot = sample_client(2, "bot-uid", 5);
        peer_bot.input_muted = Some(true);
        peer_bot.client_type = ClientType::Bot;
        peer_bot.app_name = Some("MusicBot".into());
        peer_bot.bot_command_prefix = Some("!".into());
        peer_bot.capabilities = vec!["chat:slash_commands".into()];
        actor.directory.upsert_client(peer_bot);

        actor
            .handle_signal(SessionSignal::ClientMoved {
                epoch: 4,
                id: 2,
                channel_id: 9,
            })
            .await;
        let moved = events.try_recv().unwrap();
        match moved {
            SessionEvent::ClientMoved(client) => {
                assert_eq!(client.id, 2);
                assert_eq!(client.channel_id, 9);
                assert_eq!(client.input_muted, Some(true));
                assert_eq!(client.client_type, ClientType::Bot);
                assert_eq!(client.app_name.as_deref(), Some("MusicBot"));
                assert_eq!(client.bot_command_prefix.as_deref(), Some("!"));
                assert_eq!(client.capabilities, vec!["chat:slash_commands"]);
            }
            other => panic!("expected ClientMoved, got {other:?}"),
        }

        let mut streamer = sample_client(9, "uid-9", 5);
        streamer.is_streaming = true;
        actor
            .handle_signal(SessionSignal::ClientJoined {
                epoch: 4,
                client: streamer,
                avatar_hash: None,
            })
            .await;
        assert!(matches!(
            events.try_recv().unwrap(),
            SessionEvent::ClientJoined(c) if c.id == 9 && c.is_streaming
        ));

        let stale_join = sample_client(9, "uid-9", 5);
        actor
            .handle_signal(SessionSignal::ClientJoined {
                epoch: 4,
                client: stale_join,
                avatar_hash: None,
            })
            .await;
        assert!(matches!(
            events.try_recv().unwrap(),
            SessionEvent::ClientJoined(c) if c.id == 9 && c.is_streaming
        ));

        actor
            .handle_signal(SessionSignal::ClientLeft { epoch: 4, id: 9 })
            .await;
        assert!(matches!(
            events.try_recv().unwrap(),
            SessionEvent::ClientLeft { id: 9 }
        ));
        let rejoin = sample_client(9, "uid-9", 5);
        actor
            .handle_signal(SessionSignal::ClientJoined {
                epoch: 4,
                client: rejoin,
                avatar_hash: None,
            })
            .await;
        assert!(matches!(
            events.try_recv().unwrap(),
            SessionEvent::ClientJoined(c) if c.id == 9 && !c.is_streaming
        ));
    }

    fn recording_client(calls: &Arc<std::sync::Mutex<Vec<String>>>) -> Client {
        let client = Client::new(
            tsclient_rs::generateIdentity(0),
            "127.0.0.1:9987".into(),
            "test".into(),
            tsclient_rs::ClientOptions {
                command_middleware: vec![Box::new(RecordingClientUpdateMiddleware {
                    calls: Arc::clone(calls),
                    next_result: Arc::new(std::sync::Mutex::new(VecDeque::new())),
                })],
                ..Default::default()
            },
        );
        client.mark_connected();
        client
    }

    async fn send_mic_test(actor: &mut Actor, enabled: bool, away_message: &str) {
        // 跳过节流窗口，让每次切换都立即上报。
        actor.voice_report.last_attempt = Some(ReportInstant::now() - VOICE_REPORT_BASE_WINDOW);
        let (reply, result) = oneshot::channel();
        assert!(
            actor
                .handle(SessionCommand::SetMicTest {
                    enabled,
                    away_message: Some(away_message.into()),
                    reply,
                })
                .await
        );
        result.await.unwrap().unwrap();
    }

    fn self_updates(
        events: &mut broadcast::Receiver<SessionEvent>,
    ) -> Vec<(Option<bool>, Option<String>)> {
        std::iter::from_fn(|| events.try_recv().ok())
            .filter_map(|event| match event {
                SessionEvent::ClientUpdated(client) if client.id == 1 => {
                    Some((client.away, client.away_message))
                }
                _ => None,
            })
            .collect()
    }

    #[tokio::test]
    async fn offline_mic_test_publishes_levels_and_follows_connection_without_auto_stop() {
        let (events, _) = broadcast::channel(64);
        let (commands, _) = mpsc::unbounded_channel();
        let (_, audio) = mpsc::channel(16);
        let voice = VoiceEngine::spawn(|_| {}, |_| {}).unwrap();
        let (levels, level_rx, levels_active) = crate::events::level_channel();
        let publisher = levels.clone();
        let mut subscription =
            crate::events::SessionSubscription::new(events.subscribe(), level_rx, levels_active);
        let mut actor = Actor::new(
            PathBuf::new(),
            ServerRegistry::new(),
            events,
            commands,
            SessionAudio {
                voice,
                events: audio,
                levels,
                enabled: false,
            },
        );
        let test_reading = |mic: f32| audio::level::LevelReading {
            connection_epoch: crate::events::MIC_TEST_LEVEL_EPOCH,
            mic,
            received: 0.0,
        };

        // 未连接也未测试时，测试代次的电平不会被采纳。
        publisher.publish(test_reading(0.9));
        assert!(
            !actor
                .set_mic_test(true, Some("Testing microphone".into()))
                .unwrap()
        );
        assert!(actor.voice_state.testing_mic);
        assert!(!actor.voice_state.away);
        assert_eq!(
            actor.level_scope(),
            Some(crate::events::MIC_TEST_LEVEL_EPOCH)
        );
        loop {
            match subscription.recv().await.unwrap() {
                SessionEvent::Voice(voice) => {
                    assert!(voice.testing_mic);
                    break;
                }
                SessionEvent::SelfSpeaking { speaking: false } => {}
                other => panic!("unexpected event before voice state: {other:?}"),
            }
        }
        publisher.publish(test_reading(0.6));
        assert!(matches!(
            subscription.recv().await.unwrap(),
            SessionEvent::Levels { mic, .. } if mic == 0.6
        ));

        // 测试中连上服务器：对外声明离开并带测试文案；断开后测试继续，离开恢复为手动意图。
        let calls = Arc::new(std::sync::Mutex::new(Vec::new()));
        actor.client = Some(Arc::new(recording_client(&calls)));
        actor.self_client_id = Some(1);
        actor.set_state(SessionState::Connected {
            client_id: 1,
            channel_id: 5,
        });
        assert!(actor.voice_state.away);
        assert_eq!(actor.local_voice_flags().away_message, "Testing microphone");
        assert_eq!(actor.level_scope(), Some(actor.connection_epoch));

        actor.client = None;
        actor.self_client_id = None;
        actor.set_state(SessionState::Disconnected);
        assert!(actor.voice_state.testing_mic);
        assert!(!actor.voice_state.away);
        assert_eq!(actor.local_voice_flags().away_message, "");
        assert_eq!(
            actor.level_scope(),
            Some(crate::events::MIC_TEST_LEVEL_EPOCH)
        );

        // 停止测试且未连接：电平代次归零，迟到的测试电平被丢弃。
        assert!(!actor.set_mic_test(false, None).unwrap());
        assert!(!actor.voice_state.testing_mic);
        assert_eq!(actor.level_scope(), None);
        publisher.publish(test_reading(0.8));
        let mut stopped = false;
        while let Ok(Ok(event)) =
            tokio::time::timeout(Duration::from_millis(50), subscription.recv()).await
        {
            match event {
                SessionEvent::Voice(voice) if !voice.testing_mic => stopped = true,
                SessionEvent::Levels { mic, .. } => {
                    assert!(
                        !stopped,
                        "levels must stop after the offline test ends, got {mic}"
                    )
                }
                _ => {}
            }
        }
        assert!(stopped);
    }

    #[tokio::test]
    async fn teardown_stops_mic_test() {
        let mut actor = audio_actor();
        actor.state = SessionState::Disconnected;
        actor
            .set_mic_test(true, Some("Testing microphone".into()))
            .unwrap();
        actor.teardown().await;
        assert!(!actor.voice_state.testing_mic);
        assert_eq!(actor.level_scope(), None);
    }

    #[tokio::test]
    async fn connected_mic_test_closes_uplink_reports_away_message_and_restores() {
        tokio::task::LocalSet::new()
            .run_until(async {
                let calls = Arc::new(std::sync::Mutex::new(Vec::new()));
                let mut actor = audio_actor();
                actor.audio_enabled = true;
                actor.self_client_id = Some(1);
                actor.client = Some(Arc::new(recording_client(&calls)));
                actor
                    .directory
                    .upsert_client(sample_client(1, "self-uid", 5));
                actor.sync_voice_gate();
                let mut events = actor.events.subscribe();

                // 开启前正在自由发言。
                let talkspurt = actor.audio_since;
                assert!(actor.voice_tx_gate.borrow_mut().dispatch_outbound(
                    VOICE_CODEC,
                    vec![1, 2],
                    talkspurt,
                    Instant::now(),
                ));

                send_mic_test(&mut actor, true, "Mic test").await;
                assert!(actor.voice_state.testing_mic);
                assert!(actor.voice_state.away);
                assert!(actor.voice.loopback_test().unwrap());

                // 收尾段放行淡出尾帧与单个 EOS，随后彻底阻断上行。
                assert!(actor.voice_tx_gate.borrow_mut().dispatch_outbound(
                    VOICE_CODEC,
                    vec![3, 4],
                    talkspurt,
                    Instant::now(),
                ));
                assert!(actor.voice_tx_gate.borrow_mut().dispatch_outbound(
                    VOICE_CODEC,
                    vec![],
                    talkspurt,
                    Instant::now(),
                ));
                assert!(!actor.voice_tx_gate.borrow_mut().dispatch_outbound(
                    VOICE_CODEC,
                    vec![],
                    talkspurt,
                    Instant::now(),
                ));
                assert!(!actor.voice_tx_gate.borrow_mut().dispatch_outbound(
                    VOICE_CODEC,
                    vec![5, 6],
                    Instant::now(),
                    Instant::now(),
                ));
                actor.handle_audio(AudioEvent::SelfSpeaking { speaking: true });

                let recorded = calls.lock().unwrap().clone();
                assert_eq!(recorded.len(), 1);
                assert!(recorded[0].contains("client_away=1"), "{}", recorded[0]);
                assert!(
                    recorded[0].contains(r"client_away_message=Mic\stest"),
                    "{}",
                    recorded[0]
                );
                let updates = self_updates(&mut events);
                assert!(updates.contains(&(Some(true), Some("Mic test".into()))));

                // 测试中切换语言，离开文案随之更新。
                send_mic_test(&mut actor, true, "Testing microphone").await;
                let recorded = calls.lock().unwrap().clone();
                assert_eq!(recorded.len(), 2);
                assert!(
                    recorded[1].contains(r"client_away_message=Testing\smicrophone"),
                    "{}",
                    recorded[1]
                );
                assert!(
                    self_updates(&mut events)
                        .contains(&(Some(true), Some("Testing microphone".into())))
                );

                // 停止测试：恢复手动离开意图并清空服务器与本地缓存的离开文案。
                send_mic_test(&mut actor, false, "Testing microphone").await;
                assert!(!actor.voice_state.testing_mic);
                assert!(!actor.voice_state.away);
                assert!(!actor.voice.loopback_test().unwrap());
                let recorded = calls.lock().unwrap().clone();
                assert_eq!(recorded.len(), 3);
                assert!(recorded[2].contains("client_away=0"), "{}", recorded[2]);
                assert!(
                    recorded[2]
                        .split(' ')
                        .any(|param| param == "client_away_message="),
                    "{}",
                    recorded[2]
                );
                assert!(self_updates(&mut events).contains(&(Some(false), Some(String::new()))));
                let row = actor.directory.known_client_row(1).unwrap();
                assert_eq!(row.away, Some(false));
                assert_eq!(row.away_message.as_deref(), Some(""));

                // 服务器回显取消离开而未带文案时，自身成员行同样不残留测试文案。
                actor
                    .handle_signal(SessionSignal::ClientUpdated {
                        epoch: actor.connection_epoch,
                        event: Box::new(tsclient_rs::ClientUpdatedEvent {
                            id: 1,
                            changes: tsclient_rs::ClientChanges {
                                away: tsclient_rs::Patch::Set(false),
                                ..Default::default()
                            },
                            current: Some(ClientInfo {
                                uid: Some("self-uid".into()),
                                away: Some(false),
                                ..client_info(1, 5, "User-1")
                            }),
                            invoker_id: 0,
                            invoker_name: String::new(),
                            invoker_uid: String::new(),
                        }),
                    })
                    .await;
                assert!(self_updates(&mut events).contains(&(Some(false), Some(String::new()))));
                let row = actor.directory.known_client_row(1).unwrap();
                assert_eq!(row.away, Some(false));
                assert_eq!(row.away_message.as_deref(), Some(""));

                // 上行门控按会话原状态恢复，测试前排队的旧包不会补发。
                assert!(!actor.voice_tx_gate.borrow_mut().dispatch_outbound(
                    VOICE_CODEC,
                    vec![7, 8],
                    talkspurt,
                    Instant::now(),
                ));
                assert!(actor.voice_tx_gate.borrow_mut().dispatch_outbound(
                    VOICE_CODEC,
                    vec![7, 8],
                    actor.audio_since,
                    Instant::now(),
                ));
            })
            .await;
    }

    #[test]
    fn mic_test_keeps_manual_away_and_restores_it_on_stop() {
        let mut actor = audio_actor();
        actor.client = Some(Arc::new(Client::new(
            tsclient_rs::generateIdentity(0),
            "127.0.0.1:9987".into(),
            "test".into(),
            tsclient_rs::ClientOptions::default(),
        )));
        actor.apply_away(true);
        assert!(
            actor
                .set_mic_test(true, Some("Testing microphone".into()))
                .unwrap()
        );
        assert!(actor.voice_state.away);
        // 测试期间操作者取消离开：对外仍是离开，停止后按最新意图恢复。
        actor.apply_away(false);
        assert!(actor.voice_state.away);
        assert!(actor.set_mic_test(false, None).unwrap());
        assert!(!actor.voice_state.away);
        assert_eq!(actor.local_voice_flags().away_message, "");

        actor.apply_away(true);
        actor.set_mic_test(true, None).unwrap();
        actor.set_mic_test(false, None).unwrap();
        assert!(actor.voice_state.away);
    }

    #[test]
    fn offline_mic_test_forwards_device_selection_and_reconcile_to_voice_engine() {
        let mut actor = audio_actor();
        actor.state = SessionState::Disconnected;
        actor.self_channel_id = 0;
        actor.capture_active = false;
        actor.audio_enabled = true;

        // 未连接且未测试时只更新持久化内存字段，不下发给空闲引擎。
        actor
            .set_audio_devices(Some("mic-idle".into()), Some("out-idle".into()))
            .unwrap();
        assert_eq!(actor.voice.input_device().unwrap(), None);
        assert_eq!(actor.voice.output_device().unwrap(), None);

        // 未连接但处于测试麦克风期间，切换与校准输入输出设备立即转发给引擎。
        actor.voice_state.testing_mic = true;
        actor
            .set_audio_devices(Some("mic-live".into()), Some("out-live".into()))
            .unwrap();
        let selected_in = actor.voice.input_device().unwrap();
        let selected_out = actor.voice.output_device().unwrap();
        assert_eq!(selected_in.as_deref(), Some("mic-live"));
        assert_eq!(selected_out.as_deref(), Some("out-live"));

        actor.reconcile_audio_devices(&[], &[]);
        assert_eq!(actor.input_device, None);
        assert_eq!(actor.output_device, None);
        assert_eq!(actor.voice.input_device().unwrap(), None);
        assert_eq!(actor.voice.output_device().unwrap(), None);
    }

    #[test]
    fn audio_device_persistence_restores_on_restart_and_reconciles_missing_devices() {
        let _guard = crate::settings::manager::TEST_SETTINGS_LOCK.blocking_lock();
        let dir =
            std::env::temp_dir().join(format!("flspeak-audio-persist-{:x}", rand::random::<u64>()));
        let store_path = dir.join("preferences.json");
        let _ = std::fs::create_dir_all(&dir);

        SettingsManager::init(store_path.clone()).unwrap();

        let make_actor = |path: PathBuf| {
            let (events, _) = broadcast::channel(64);
            let (commands, cmd_rx) = mpsc::unbounded_channel();
            let (_audio_tx, audio_rx) = mpsc::channel(16);
            let voice = VoiceEngine::spawn(|_| {}, |_| {}).unwrap();
            let (levels, _, _) = crate::events::level_channel();
            let actor = Actor::new(
                path,
                ServerRegistry::new(),
                events,
                commands,
                SessionAudio {
                    voice,
                    events: audio_rx,
                    levels,
                    enabled: false,
                },
            );
            (actor, cmd_rx)
        };

        let (mut actor, _rx1) = make_actor(store_path.clone());
        actor
            .set_audio_devices(Some("mic-1".into()), Some("out-1".into()))
            .unwrap();
        let saved = SettingsManager::with(|s| {
            (
                s.audio.input_device_id.clone(),
                s.audio.output_device_id.clone(),
            )
        })
        .unwrap();
        assert_eq!(saved, (Some("mic-1".into()), Some("out-1".into())));
        drop(actor);

        let (mut restarted, _rx2) = make_actor(store_path.clone());
        assert_eq!(restarted.input_device.as_deref(), Some("mic-1"));
        assert_eq!(restarted.output_device.as_deref(), Some("out-1"));

        let mut events = restarted.events.subscribe();
        let view = restarted.finish_list_audio_devices(
            vec![AudioDeviceView {
                id: "mic-1".into(),
                name: "Studio Mic".into(),
                is_default: true,
            }],
            vec![AudioDeviceView {
                id: "other-out".into(),
                name: "Other Out".into(),
                is_default: true,
            }],
        );
        assert_eq!(view.current_input_id.as_deref(), Some("mic-1"));
        assert_eq!(view.current_output_id, None);
        assert!(matches!(
            events.try_recv().unwrap(),
            SessionEvent::AudioDevicesReset {
                input: false,
                output: true,
            }
        ));
        let reconciled = SettingsManager::with(|s| {
            (
                s.audio.input_device_id.clone(),
                s.audio.output_device_id.clone(),
            )
        })
        .unwrap();
        assert_eq!(reconciled, (Some("mic-1".into()), None));

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn per_device_mic_gain_tracks_default_device_android_renumbering_and_persists_cleanly() {
        let dir =
            std::env::temp_dir().join(format!("flspeak-mic-gain-{:x}", rand::random::<u64>()));
        let store_path = dir.join("preferences.json");
        let _ = std::fs::create_dir_all(&dir);

        SettingsManager::init(store_path.clone()).unwrap();

        let make_actor = |path: PathBuf| {
            let (events, _) = broadcast::channel(64);
            let (commands, cmd_rx) = mpsc::unbounded_channel();
            let (_audio_tx, audio_rx) = mpsc::channel(16);
            let voice = VoiceEngine::spawn(|_| {}, |_| {}).unwrap();
            let (levels, _, _) = crate::events::level_channel();
            let actor = Actor::new(
                path,
                ServerRegistry::new(),
                events,
                commands,
                SessionAudio {
                    voice,
                    events: audio_rx,
                    levels,
                    enabled: false,
                },
            );
            (actor, cmd_rx)
        };

        let (mut actor, _rx1) = make_actor(store_path.clone());
        // 1. 处于「系统默认」(None) 时，枚举到的默认物理麦克风为内置麦，拖动增益（persist=false）实时作用于引擎但不写盘。
        actor.finish_list_audio_devices_with_keys(
            vec![
                (
                    AudioDeviceView {
                        id: "builtin-mic".into(),
                        name: "Built-in Mic".into(),
                        is_default: true,
                    },
                    "builtin-mic".into(),
                ),
                (
                    AudioDeviceView {
                        id: "usb-mic".into(),
                        name: "USB Condenser".into(),
                        is_default: false,
                    },
                    "usb-mic".into(),
                ),
            ],
            Vec::new(),
        );
        actor.set_mic_gain(6, false).unwrap();
        assert_eq!(actor.voice_state.mic_gain_db, 6);
        assert_eq!(actor.voice.mic_gain_db().unwrap(), 6);
        assert!(
            SettingsManager::with(|s| s.audio.mic_gains.is_empty()).unwrap(),
            "live drag with persist=false must not write to disk yet"
        );

        // 松手持久化（persist=true），随后前端经 update_audio_from_json 切换降噪开关不得覆盖增益表。
        actor.set_mic_gain(8, true).unwrap();
        SettingsManager::update_audio_from_json(r#"{"noiseSuppression":false}"#).unwrap();
        assert_eq!(
            SettingsManager::with(|s| s.audio.mic_gain_for("builtin-mic")).unwrap(),
            8
        );

        // 2. 显式选中内置麦时复用同一物理设备记忆（+8 dB）；切到 USB 电容麦则自动回 0 dB 并可单独记为 -10 dB。
        actor
            .set_audio_devices(Some("builtin-mic".into()), None)
            .unwrap();
        assert_eq!(actor.voice_state.mic_gain_db, 8);

        actor
            .set_audio_devices(Some("usb-mic".into()), None)
            .unwrap();
        assert_eq!(actor.voice_state.mic_gain_db, 0);
        assert_eq!(actor.voice.mic_gain_db().unwrap(), 0);
        actor.set_mic_gain(-10, true).unwrap();
        assert_eq!(actor.voice_state.mic_gain_db, -10);

        // 3. USB 麦拔出触发 DeviceFallback 回退至系统默认（内置麦）：立即切回内置麦的 +8 dB，且保留 USB 麦记忆。
        actor.handle_audio(AudioEvent::DeviceFallback {
            stage: AudioStage::Capture,
        });
        assert_eq!(actor.input_device, None);
        assert_eq!(actor.voice_state.mic_gain_db, 8);
        assert_eq!(actor.voice.mic_gain_db().unwrap(), 8);

        // 4. Android 蓝牙耳麦以 `aaudio:14` 接入并设 +14 dB，重连后变为 `aaudio:27` 但稳定指纹相同，记忆自动命中。
        let bt_key = "android:bluetooth:headset:AA:BB:CC:AirPods".to_string();
        actor.handle_audio(AudioEvent::CaptureDeviceChanged {
            stable_key: Some(bt_key.clone()),
        });
        assert_eq!(actor.voice_state.mic_gain_db, 0);
        actor.set_mic_gain(14, true).unwrap();
        drop(actor);

        let (mut restarted, _rx2) = make_actor(store_path);
        restarted.finish_list_audio_devices_with_keys(
            vec![(
                AudioDeviceView {
                    id: "aaudio:27".into(),
                    name: "AirPods".into(),
                    is_default: true,
                },
                bt_key,
            )],
            Vec::new(),
        );
        assert_eq!(restarted.voice_state.mic_gain_db, 14);
        assert_eq!(restarted.voice.mic_gain_db().unwrap(), 14);

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[tokio::test]
    async fn update_client_reports_local_mute_and_hardware_flags() {
        let calls = Arc::new(std::sync::Mutex::new(Vec::new()));
        let client = Client::new(
            tsclient_rs::generateIdentity(0),
            "127.0.0.1:9987".into(),
            "Self".into(),
            tsclient_rs::ClientOptions {
                command_middleware: vec![Box::new(RecordingClientUpdateMiddleware {
                    calls: Arc::clone(&calls),
                    next_result: Arc::new(std::sync::Mutex::new(VecDeque::new())),
                })],
                ..Default::default()
            },
        );
        client.mark_connected();

        let mut actor = audio_actor();
        actor.client = Some(Arc::new(client));
        actor.self_client_id = Some(1);
        actor.voice_state.muted = true;
        actor.voice_state.deafened = false;
        actor.voice_state.input_ready = true;
        actor.capture_active = true;
        actor.voice_state.output_ready = false;
        actor.playback_active = false;

        actor.request_state_update().await;

        let recorded = calls.lock().unwrap().clone();
        assert_eq!(recorded.len(), 1);
        assert!(recorded[0].contains("client_input_muted=1"));
        assert!(recorded[0].contains("client_output_muted=0"));
        assert!(recorded[0].contains("client_input_hardware=1"));
        assert!(recorded[0].contains("client_output_hardware=0"));
    }

    #[test]
    fn send_voice_errors_do_not_set_voice_state_message() {
        let mut actor = audio_actor();
        let client = Client::new(
            tsclient_rs::generateIdentity(0),
            "127.0.0.1:9987".into(),
            "Self".into(),
            tsclient_rs::ClientOptions::default(),
        );
        // Client is disconnected: send_voice returns Err(Error::NotConnected) and must be ignored.
        actor.client = Some(Arc::new(client));
        actor.voice_state.message = None;
        actor.sync_voice_gate();
        let now = Instant::now();
        actor.audio_since = now;
        actor.sync_voice_gate();
        assert!(actor.voice_tx_gate.borrow_mut().dispatch_outbound(
            VOICE_CODEC,
            vec![1, 2, 3, 4],
            now,
            now
        ));
        assert!(actor.voice_state.message.is_none());

        // VoiceFrameTooLarge is logged via tracing::warn! only and never pollutes voice_state.message.
        handle_send_voice_error(tsclient_rs::Error::VoiceFrameTooLarge {
            size: 2048,
            max_size: 487,
        });
        assert!(actor.voice_state.message.is_none());
    }

    #[tokio::test]
    async fn headless_hotkey_gating_respects_connection_ptt_mode_and_unconditional_release() {
        let mut actor = audio_actor();
        actor.state = SessionState::Disconnected;
        actor.voice_state.ptt_mode = true;

        // 1. 断线状态按下按住说话与切换快捷键均不生效。
        actor
            .handle_headless_hotkey(crate::HeadlessHotkeyAction::PushToTalk, true)
            .await;
        assert!(!actor.voice_state.ptt_active);
        actor
            .handle_headless_hotkey(crate::HeadlessHotkeyAction::ToggleMic, true)
            .await;
        actor
            .handle_headless_hotkey(crate::HeadlessHotkeyAction::ToggleSpeaker, true)
            .await;
        actor
            .handle_headless_hotkey(crate::HeadlessHotkeyAction::ToggleAway, true)
            .await;
        actor
            .handle_headless_hotkey(crate::HeadlessHotkeyAction::ToggleVoiceMode, true)
            .await;
        assert!(!actor.voice_state.muted);
        assert!(!actor.voice_state.deafened);
        assert!(!actor.voice_state.away);
        assert!(actor.voice_state.ptt_mode);

        // 2. 已连接但未开启按住说话模式时，按住说话按下无效；切换语音模式在 pressed=true 时切换。
        actor.state = SessionState::Connected {
            client_id: 1,
            channel_id: 5,
        };
        actor.voice_state.ptt_mode = false;
        actor
            .handle_headless_hotkey(crate::HeadlessHotkeyAction::PushToTalk, true)
            .await;
        assert!(!actor.voice_state.ptt_active);
        actor
            .handle_headless_hotkey(crate::HeadlessHotkeyAction::ToggleVoiceMode, false)
            .await;
        assert!(!actor.voice_state.ptt_mode);
        actor
            .handle_headless_hotkey(crate::HeadlessHotkeyAction::ToggleVoiceMode, true)
            .await;
        assert!(actor.voice_state.ptt_mode);

        // 3. 已连接且开启按住说话时按下生效；即使随后断线，松开键仍无条件释放。
        actor
            .handle_headless_hotkey(crate::HeadlessHotkeyAction::PushToTalk, true)
            .await;
        assert!(actor.voice_state.ptt_active);
        actor.state = SessionState::Disconnected;
        actor
            .handle_headless_hotkey(crate::HeadlessHotkeyAction::PushToTalk, false)
            .await;
        assert!(!actor.voice_state.ptt_active);

        // 4. 麦克风、扬声器与离开开关仅在已连接且按下时切换。
        actor.state = SessionState::Connected {
            client_id: 1,
            channel_id: 5,
        };
        actor
            .handle_headless_hotkey(crate::HeadlessHotkeyAction::ToggleMic, false)
            .await;
        assert!(!actor.voice_state.muted);
        actor
            .handle_headless_hotkey(crate::HeadlessHotkeyAction::ToggleMic, true)
            .await;
        assert!(actor.voice_state.muted);
        actor
            .handle_headless_hotkey(crate::HeadlessHotkeyAction::ToggleSpeaker, true)
            .await;
        assert!(actor.voice_state.deafened);
        actor
            .handle_headless_hotkey(crate::HeadlessHotkeyAction::ToggleAway, true)
            .await;
        assert!(actor.voice_state.away);
    }

    #[tokio::test]
    async fn headless_tray_actions_toggle_voice_and_disconnect_active_session() {
        let mut actor = audio_actor();
        actor.state = SessionState::Disconnected;

        actor
            .handle_headless_tray_action(crate::HeadlessTrayAction::ToggleMic)
            .await;
        assert!(!actor.voice_state.muted);

        actor.state = SessionState::Connected {
            client_id: 1,
            channel_id: 5,
        };
        actor.active_server_id = Some("srv.example.com:9987".into());
        actor
            .handle_headless_tray_action(crate::HeadlessTrayAction::ToggleMic)
            .await;
        actor
            .handle_headless_tray_action(crate::HeadlessTrayAction::ToggleSpeaker)
            .await;
        actor
            .handle_headless_tray_action(crate::HeadlessTrayAction::ToggleAway)
            .await;
        assert!(actor.voice_state.muted);
        assert!(actor.voice_state.deafened);
        assert!(actor.voice_state.away);

        actor
            .handle_headless_tray_action(crate::HeadlessTrayAction::Disconnect)
            .await;
        assert!(matches!(actor.state, SessionState::Disconnected));
        assert!(actor.active_server_id.is_none());

        // 重连态也可由托盘执行断开。
        actor.state = SessionState::Reconnecting {
            attempt: 2,
            delay_ms: 2000,
        };
        actor.active_server_id = Some("srv.example.com:9987".into());
        actor
            .handle_headless_tray_action(crate::HeadlessTrayAction::Disconnect)
            .await;
        assert!(matches!(actor.state, SessionState::Disconnected));
        assert!(actor.active_server_id.is_none());
    }

    #[test]
    fn startup_reconciliation_matches_saved_mic_gain_for_default_and_android_devices() {
        let _guard = crate::settings::manager::TEST_SETTINGS_LOCK.blocking_lock();
        let dir = std::env::temp_dir().join(format!(
            "flspeak-startup-mic-gain-{:x}",
            rand::random::<u64>()
        ));
        let store_path = dir.join("preferences.json");
        let _ = std::fs::create_dir_all(&dir);

        SettingsManager::init(store_path.clone()).unwrap();
        let usb_key = "coreaudio:usb-mic".to_string();
        let bt_key = "android:bluetooth:headset:AA:BB:AirPods".to_string();
        let builtin_key = "android:built_in:mic::Built-in Mic".to_string();
        let mut gains = Vec::new();
        AudioSettings::upsert_mic_gain(&mut gains, &usb_key, 7);
        AudioSettings::upsert_mic_gain(&mut gains, &bt_key, 13);
        AudioSettings::upsert_mic_gain(&mut gains, &builtin_key, -4);
        SettingsManager::update_mic_gains(gains).unwrap();

        let make_actor = |path: PathBuf| {
            let (events, _) = broadcast::channel(64);
            let (commands, cmd_rx) = mpsc::unbounded_channel();
            let (_audio_tx, audio_rx) = mpsc::channel(16);
            let voice = VoiceEngine::spawn(|_| {}, |_| {}).unwrap();
            let (levels, _, _) = crate::events::level_channel();
            let actor = Actor::new(
                path,
                ServerRegistry::new(),
                events,
                commands,
                SessionAudio {
                    voice,
                    events: audio_rx,
                    levels,
                    enabled: false,
                },
            );
            (actor, cmd_rx)
        };

        // Case 1: System Default (None) startup matches physical default device's saved gain.
        SettingsManager::update_audio_devices(None, None).unwrap();
        let (mut default_actor, _rx1) = make_actor(store_path.clone());
        let mut default_events = default_actor.events.subscribe();
        assert_eq!(default_actor.voice_state.mic_gain_db, 0);
        default_actor.reconcile_startup_audio_devices(
            Some(vec![(
                AudioDeviceView {
                    id: "coreaudio:usb-mic".into(),
                    name: "USB Mic".into(),
                    is_default: true,
                },
                usb_key.clone(),
            )]),
            None,
        );
        assert_eq!(default_actor.active_input_stable_key, usb_key);
        assert_eq!(default_actor.voice_state.mic_gain_db, 7);
        assert_eq!(default_actor.voice.mic_gain_db().unwrap(), 7);
        assert!(matches!(
            default_events.try_recv().unwrap(),
            SessionEvent::Voice(view) if view.mic_gain_db == 7
        ));
        drop(default_actor);

        // Case 2: Android explicit aaudio:14 present at startup resolves its real fingerprint key.
        SettingsManager::update_audio_devices(Some("aaudio:14".into()), None).unwrap();
        let (mut android_actor, _rx2) = make_actor(store_path.clone());
        assert_eq!(android_actor.input_device.as_deref(), Some("aaudio:14"));
        assert_eq!(android_actor.voice_state.mic_gain_db, 0);
        android_actor.reconcile_startup_audio_devices(
            Some(vec![
                (
                    AudioDeviceView {
                        id: "aaudio:7".into(),
                        name: "Built-in Mic".into(),
                        is_default: true,
                    },
                    builtin_key.clone(),
                ),
                (
                    AudioDeviceView {
                        id: "aaudio:14".into(),
                        name: "AirPods".into(),
                        is_default: false,
                    },
                    bt_key.clone(),
                ),
            ]),
            None,
        );
        assert_eq!(android_actor.input_device.as_deref(), Some("aaudio:14"));
        assert_eq!(android_actor.active_input_stable_key, bt_key);
        assert_eq!(android_actor.voice_state.mic_gain_db, 13);
        assert_eq!(android_actor.voice.mic_gain_db().unwrap(), 13);
        drop(android_actor);

        // Case 3: Android explicit aaudio:14 vanished and renumbered to default aaudio:27 at startup.
        let (mut renumbered_actor, _rx3) = make_actor(store_path);
        let mut renumbered_events = renumbered_actor.events.subscribe();
        renumbered_actor.reconcile_startup_audio_devices(
            Some(vec![(
                AudioDeviceView {
                    id: "aaudio:27".into(),
                    name: "AirPods".into(),
                    is_default: true,
                },
                bt_key.clone(),
            )]),
            None,
        );
        assert_eq!(renumbered_actor.input_device, None);
        assert_eq!(renumbered_actor.active_input_stable_key, bt_key);
        assert_eq!(renumbered_actor.voice_state.mic_gain_db, 13);
        assert_eq!(renumbered_actor.voice.mic_gain_db().unwrap(), 13);
        let emitted: Vec<_> = std::iter::from_fn(|| renumbered_events.try_recv().ok()).collect();
        assert!(emitted.iter().any(|ev| matches!(
            ev,
            SessionEvent::AudioDevicesReset {
                input: true,
                output: false
            }
        )));
        assert!(
            emitted
                .iter()
                .any(|ev| matches!(ev, SessionEvent::Voice(view) if view.mic_gain_db == 13))
        );

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn async_input_device_key_refresh_ignores_stale_generations() {
        let mut actor = audio_actor();
        actor.input_keys_refresh_gen = 5;

        // Stale generation (4 < 5) must be ignored without overwriting known keys.
        actor.handle_input_device_keys_refreshed(
            4,
            Some(vec![(
                AudioDeviceView {
                    id: "old-mic".into(),
                    name: "Old Mic".into(),
                    is_default: true,
                },
                "key-old".into(),
            )]),
            false,
            false,
        );
        assert!(actor.known_input_keys.is_empty());
        assert_eq!(actor.default_input_stable_key, None);

        // Matching generation applies cleanly.
        actor.handle_input_device_keys_refreshed(
            5,
            Some(vec![(
                AudioDeviceView {
                    id: "new-mic".into(),
                    name: "New Mic".into(),
                    is_default: true,
                },
                "key-new".into(),
            )]),
            false,
            false,
        );
        assert_eq!(
            actor.known_input_keys.get("new-mic").map(String::as_str),
            Some("key-new")
        );
        assert_eq!(actor.default_input_stable_key.as_deref(), Some("key-new"));
    }
}
