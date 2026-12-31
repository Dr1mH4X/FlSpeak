//! 语音状态、静音/离开上报、麦克风测试与 PTT 控制。

mod devices;
#[cfg(test)]
mod tests;
mod tx;

use super::*;

pub(super) use devices::normalize_device_id;
pub(super) use tx::VoiceTxGate;
#[cfg(test)]
pub(super) use tx::{MAX_CLOSING_TAIL_FRAMES, handle_send_voice_error};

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

impl Actor {
    pub(super) fn apply_muted(&mut self, muted: bool) -> Result<(), SessionError> {
        let effective_muted = muted || !self.mic_permitted;
        let changed = self.voice_state.muted != effective_muted;
        if self.audio_enabled {
            self.voice.set_muted(effective_muted)?;
        }
        self.voice_state.muted = effective_muted;
        if !effective_muted {
            self.ensure_capture_started();
        }
        self.finish_local_voice_change(DIRTY_INPUT_MUTED, effective_muted);
        if changed {
            let cue = if effective_muted {
                audio::cues::SoundCueKind::MicMute
            } else {
                audio::cues::SoundCueKind::MicUnmute
            };
            self.play_cue(cue, false, false);
        }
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
        let changed = self.voice_state.deafened != deafened;
        if self.audio_enabled {
            self.voice.set_deafened(deafened)?;
        }
        self.voice_state.deafened = deafened;
        self.finish_local_voice_change(DIRTY_INPUT_MUTED | DIRTY_OUTPUT_MUTED, deafened);
        if changed {
            let cue = if deafened {
                audio::cues::SoundCueKind::SpeakerMute
            } else {
                audio::cues::SoundCueKind::SpeakerUnmute
            };
            // speaker_mute bypasses the deafen gate so it completes after remote voice silences immediately.
            self.play_cue(cue, deafened, false);
        }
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
        self.sync_voice_gate();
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
        let result = match tsclient_rs::update_client(&*client, &props, None).await {
            Ok(()) => Ok(()),
            Err(tsclient_rs::Error::ServerError { code: 0, .. }) => Ok(()),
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
                let is_flood = super::transfers::is_ts_flood_error(&err);
                if is_flood {
                    self.media.pacer.on_flood_524(tokio::time::Instant::now());
                }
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
        self.sync_voice_gate();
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
}

/// 官方客户端的标志语义：deafen 同时置 input 与 output，解除 deafen 后
/// input 恢复用户自己的静音选择。
pub(super) fn mute_flags(muted: bool, deafened: bool) -> (&'static str, &'static str) {
    (
        if muted || deafened { "1" } else { "0" },
        if deafened { "1" } else { "0" },
    )
}
