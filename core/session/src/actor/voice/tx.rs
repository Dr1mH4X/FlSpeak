//! 音频引擎事件处理、上行发射门控与无头热键/托盘语音控制。

use super::super::*;
use super::*;

impl Actor {
    /// 会话语音本身是否需要采集：已连接、在频道中且频道编码可用。
    pub(super) fn session_wants_capture(&self) -> bool {
        self.client.is_some() && self.self_channel_id != 0 && is_supported_codec(self.current_codec)
    }

    pub(super) fn ensure_capture_started(&mut self) {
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
            let notice = crate::notices::VOICE_INPUT_UNAVAILABLE.to_string();
            self.voice_state.message = Some(notice.clone());
            self.hydration.update(|snap| {
                snap.voice.message = Some(notice);
            });
            self.capture_active = false;
        } else {
            self.capture_active = true;
        }
        self.sync_voice_gate();
    }

    pub(super) fn stop_capture_with_message(&mut self, notice: &str) {
        // 测试麦克风固定使用人声编码，频道编码不可用时仍保留测试采集。
        if self.capture_active && !self.voice_state.testing_mic {
            let _ = self.voice.stop_capture();
            self.capture_active = false;
            self.sync_voice_gate();
        }
        self.voice_state.message = Some(notice.to_string());
        self.emit_voice_state();
    }
    pub(in crate::actor) fn handle_audio(&mut self, event: AudioEvent) -> bool {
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
            AudioEvent::DeviceTopologyChanged => {
                self.schedule_audio_topology_changed(false);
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

    pub(in crate::actor) fn voice_tx_snapshot(&self) -> VoiceTxGate {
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

    pub(in crate::actor) fn sync_voice_gate(&self) {
        self.voice_tx_gate
            .borrow_mut()
            .update_from(self.voice_tx_snapshot());
    }

    pub(in crate::actor) fn voice_gate_open(&self) -> bool {
        self.voice_tx_snapshot().voice_gate_open()
    }

    #[cfg(test)]
    pub(in crate::actor) fn can_send_voice(
        &self,
        codec: i32,
        produced_at: Instant,
        now: Instant,
    ) -> bool {
        self.voice_tx_snapshot()
            .can_send_voice(codec, produced_at, now)
    }

    pub(in crate::actor) fn start_voice(&mut self) {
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
            let notice = crate::notices::VOICE_OUTPUT_UNAVAILABLE.to_string();
            self.voice_state.message = Some(notice.clone());
            self.hydration.update(|snap| {
                snap.voice.message = Some(notice);
            });
            self.playback_active = false;
        } else {
            self.playback_active = true;
        }
        self.capture_active = false;
        self.ensure_capture_started();
    }

    pub(in crate::actor) fn stop_voice(&mut self) {
        // 测试麦克风跨越断开继续进行，本地采集与播放保留到操作者停止测试。
        if !self.voice_state.testing_mic {
            if self.audio_enabled {
                let _ = self.voice.stop_session();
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

    pub(in crate::actor) async fn handle_headless_hotkey(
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
            crate::HeadlessHotkeyAction::Disconnect => {
                if pressed
                    && matches!(
                        self.state,
                        SessionState::Connected { .. }
                            | SessionState::Connecting
                            | SessionState::Reconnecting { .. }
                    )
                {
                    match self.disconnect().await {
                        Ok(()) => {
                            tracing::info!(target: "session", "headless hotkey disconnected");
                        }
                        Err(err) => {
                            tracing::warn!(
                                target: "session",
                                error = %err,
                                "headless hotkey disconnect failed"
                            );
                        }
                    }
                }
            }
        }
    }

    pub(in crate::actor) async fn handle_headless_tray_action(
        &mut self,
        action: crate::HeadlessTrayAction,
    ) {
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
                    SessionState::Connected { .. }
                        | SessionState::Connecting
                        | SessionState::Reconnecting { .. }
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

pub(in crate::actor) const MAX_CLOSING_TAIL_FRAMES: u8 =
    audio::capture::MAX_PENDING_FRAMES as u8 + 2;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(in crate::actor) struct ClosingTalkspurt {
    pub codec: i32,
    pub since: Instant,
    pub tail_frames_remaining: u8,
    pub eos_pending: bool,
}

#[derive(Clone)]
pub(in crate::actor) struct VoiceTxGate {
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
    pub(in crate::actor) fn update_from(&mut self, snapshot: VoiceTxGate) {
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

    pub(in crate::actor) fn voice_gate_open(&self) -> bool {
        self.connected
            && self.self_channel_id != 0
            && self.capture_active
            && !self.muted
            && !self.deafened
            && !self.testing_mic
            && (!self.ptt_mode || self.ptt_active)
    }

    pub(in crate::actor) fn can_send_voice(
        &self,
        codec: i32,
        produced_at: Instant,
        now: Instant,
    ) -> bool {
        self.voice_gate_open()
            && codec == self.current_codec
            && produced_at >= self.audio_since
            && now.saturating_duration_since(produced_at) <= MAX_VOICE_QUEUE_DELAY
    }

    pub(in crate::actor) fn dispatch_outbound(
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

pub(in crate::actor) fn handle_send_voice_error(err: tsclient_rs::Error) {
    match err {
        tsclient_rs::Error::NotConnected(_) => {}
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
