//! 音频设备枚举、对齐、增益、频道编码器、优先发言人与自适应 FEC。

use super::super::*;

impl Actor {
    pub(in crate::actor) fn set_audio_devices(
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

    pub(in crate::actor) fn set_mic_gain(
        &mut self,
        gain_db: i32,
        persist: bool,
    ) -> Result<(), SessionError> {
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

    pub(super) fn sync_active_input_key_and_gain(&mut self, emit_event: bool) {
        let next_key = self.resolve_selected_input_stable_key();
        self.apply_resolved_input_stable_key(next_key, emit_event);
    }

    pub(super) fn apply_resolved_input_stable_key(&mut self, next_key: String, emit_event: bool) {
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
        if gain_changed {
            if emit_event {
                self.emit_voice_state();
            } else {
                self.hydration.update(|snap| {
                    snap.voice.mic_gain_db = next_gain;
                });
            }
        }
    }

    pub(super) fn persist_audio_devices(&self) -> Result<(), SessionError> {
        if self.store_path.as_os_str().is_empty() {
            return Ok(());
        }
        SettingsManager::update_audio_devices(self.input_device.clone(), self.output_device.clone())
            .map_err(SessionError::Storage)
    }

    pub(in crate::actor) fn reconcile_audio_devices(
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

    pub(in crate::actor) fn schedule_startup_audio_devices(&self) {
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

    pub(in crate::actor) fn schedule_refresh_known_input_keys(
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

    pub(in crate::actor) fn handle_input_device_keys_refreshed(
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
    pub(in crate::actor) fn reconcile_startup_audio_devices(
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
    pub(in crate::actor) fn finish_list_audio_devices(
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

    pub(in crate::actor) fn finish_list_audio_devices_with_keys(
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

    pub(in crate::actor) fn spawn_list_audio_devices(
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

    pub(in crate::actor) fn handle_audio_devices_listed(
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

    pub(in crate::actor) fn schedule_audio_topology_changed(&mut self, notify_engine: bool) {
        self.audio_topology_debounce_until =
            Some(tokio::time::Instant::now() + AUDIO_TOPOLOGY_DEBOUNCE);
        self.audio_topology_notify_engine |= notify_engine;
    }

    pub(in crate::actor) fn handle_audio_devices_topology_changed(&mut self) {
        let notify_engine = std::mem::take(&mut self.audio_topology_notify_engine);
        self.audio_topology_debounce_until = None;
        if !self.audio_enabled {
            return;
        }
        let engine_active = self.voice_engine_active();
        tracing::info!(
            target: "session",
            notify_engine,
            engine_active,
            "audio device topology changed"
        );
        if notify_engine && engine_active {
            self.voice
                .notify_device_change(audio::watcher::DeviceFlow::All);
        }
        self.schedule_refresh_known_input_keys(true, true);
        self.emit(SessionEvent::AudioDevicesChanged);
    }

    pub(in crate::actor) fn apply_self_channel(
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
        if let SessionState::Connected {
            client_id,
            screen_share_supported,
            ..
        } = self.state.clone()
        {
            self.set_state(SessionState::Connected {
                client_id,
                channel_id,
                screen_share_supported,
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

    pub(in crate::actor) fn apply_channel_codec(
        &mut self,
        codec: Option<i32>,
        codec_quality: Option<i32>,
    ) {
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
    pub(in crate::actor) fn sync_priority_speakers(&mut self) {
        let mut next: Vec<i32> = if self.client.is_some() && self.self_channel_id != 0 {
            let (_, clients) = self.directory.snapshot_slices();
            clients
                .iter()
                .filter(|client| {
                    client.channel_id == self.self_channel_id
                        && Some(client.id) != self.self_client_id
                        && !client.is_server_query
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

    pub(in crate::actor) fn clear_priority_speakers(&mut self) {
        if !self.last_priority_speakers.is_empty() {
            self.last_priority_speakers.clear();
            let _ = self.voice.set_priority_speakers(Vec::new());
        }
    }

    pub(in crate::actor) fn reset_adaptive_fec(&mut self) {
        if let Some(perc) = self.adaptive_fec.reset() {
            let _ = self.voice.set_packet_loss_perc(perc);
        }
    }

    pub(in crate::actor) fn update_adaptive_fec(&mut self) {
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

    pub(in crate::actor) fn apply_audio_settings(&mut self, audio: &AudioSettings) {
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
        if !self.member_audio_dirty {
            let mut normalized = audio.clone();
            normalized.normalize_member_audio();
            self.member_audio = normalized.member_audio;
            self.sync_member_audio_overrides();
        }
        if !self.sound_cues_dirty {
            let mut normalized = audio.clone();
            normalized.normalize_sound_cues();
            let custom_changed = self.sound_cues.custom_files != normalized.sound_cues.custom_files;
            self.sound_cues = normalized.sound_cues;
            if custom_changed {
                self.sound_cue_store.invalidate_all_sources();
            } else if !self.sound_cues.enabled {
                self.sound_cue_store.clear_decoded_cache();
            }
        }
        let member_audio = self.member_audio.clone();
        let sound_cues = self.sound_cues.clone();
        self.hydration.update(|snap| {
            snap.member_audio = member_audio;
            snap.sound_cues = sound_cues;
        });
    }

    pub(in crate::actor) fn sync_persisted_vad(&mut self) {
        if self.store_path.as_os_str().is_empty() {
            return;
        }
        if let Ok(audio) = SettingsManager::with(|s| s.audio.clone()) {
            self.apply_audio_settings(&audio);
        }
    }
}

pub(in crate::actor) fn normalize_device_id(id: Option<String>) -> Option<String> {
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
