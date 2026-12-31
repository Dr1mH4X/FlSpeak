//! 播放线程状态机与事件循环：驱动入站语音混音、静默挂起、电平上报与设备恢复。

use std::sync::Arc;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::time::{Duration, Instant};

use crossbeam_channel::{Receiver, after, never, select_biased};

use crate::convert::FormatConverter;
use crate::device::{PauseOutcome, PlaybackStream, start_playback};
use crate::format::OPUS_STEREO;
use crate::level::{LevelMeter, MeterClock, SharedMeter};
use crate::playback::{MIX_SAMPLES_PER_CHANNEL, PlaybackPipeline, VoiceFrame};
use crate::recovery::{
    RebuildDecision, RebuildTracker, RecoveryFailure, RecoveryState, StreamError, StreamErrorKind,
};

use super::*;

pub(super) struct PlaybackLoopState {
    pub(super) pipeline: PlaybackPipeline,
    pub(super) stream: Option<PlaybackStream>,
    pub(super) suspended: bool,
    pub(super) silence_since: Option<Instant>,
    pub(super) last_audible_at: Option<Instant>,
    pub(super) converter: Option<FormatConverter>,
    pub(super) converted: Vec<f32>,
    pub(super) device: Option<String>,
    pub(super) want_active: bool,
    pub(super) permission_denied: bool,
    pub(super) recovery: RecoveryState,
    pub(super) rebuild: RebuildTracker,
    pub(super) sink: EventSink,
    pub(super) levels: LevelSink,
    pub(super) meter: Arc<SharedMeter>,
    pub(super) meter_wake_queued: Arc<AtomicBool>,
    pub(super) device_change_queued: Arc<AtomicBool>,
    pub(super) device_change_drops: Arc<AtomicUsize>,
    pub(super) meter_sync_pending: bool,
    pub(super) meter_tail_ticks: u8,
    pub(super) received_meter: LevelMeter,
    pub(super) received_clock: MeterClock,
    pub(super) last_received_level: f32,
    pub(super) playback_epoch: u64,
    pub(super) priority_speakers: Vec<i32>,
    pub(super) member_audio: Vec<(i32, MemberAudioParams)>,
    pub(super) cue_ephemeral_active: bool,
    pub(super) last_talkers: Vec<i32>,
    pub(super) next_poll: Instant,
    pub(super) open_playback: OpenPlaybackFn,
    pub(super) device_exists: DeviceExistsFn,
}

impl PlaybackLoopState {
    pub(super) fn new(
        sink: EventSink,
        levels: LevelSink,
        meter: Arc<SharedMeter>,
        meter_wake_queued: Arc<AtomicBool>,
        now: Instant,
        open_playback: OpenPlaybackFn,
    ) -> Self {
        Self {
            pipeline: PlaybackPipeline::new(),
            stream: None,
            suspended: false,
            silence_since: None,
            last_audible_at: None,
            converter: None,
            converted: Vec::new(),
            device: None,
            want_active: false,
            permission_denied: false,
            recovery: RecoveryState::default(),
            rebuild: RebuildTracker::default(),
            sink,
            levels,
            meter,
            meter_wake_queued,
            device_change_queued: Arc::new(AtomicBool::new(false)),
            device_change_drops: Arc::new(AtomicUsize::new(0)),
            meter_sync_pending: false,
            meter_tail_ticks: 0,
            received_meter: LevelMeter::default(),
            received_clock: MeterClock::default(),
            last_received_level: 0.0,
            playback_epoch: 0,
            priority_speakers: Vec::new(),
            member_audio: Vec::new(),
            cue_ephemeral_active: false,
            last_talkers: Vec::new(),
            next_poll: now,
            open_playback,
            device_exists: Box::new(crate::device::output_device_exists),
        }
    }

    pub(super) fn with_device_change(
        mut self,
        device_change_queued: Arc<AtomicBool>,
        device_exists: DeviceExistsFn,
    ) -> Self {
        self.device_change_queued = device_change_queued;
        self.device_exists = device_exists;
        self
    }

    pub(super) fn with_device_change_drops(
        mut self,
        device_change_drops: Arc<AtomicUsize>,
    ) -> Self {
        self.device_change_drops = device_change_drops;
        self
    }

    pub(super) fn needs_meter_timer(&self) -> bool {
        self.meter.is_active()
            && self.meter.epoch() != 0
            && (self.meter_sync_pending || self.meter_tail_ticks > 0)
    }

    pub(super) fn handle_command(&mut self, command: PlaybackCommand, now: Instant) -> bool {
        match command {
            PlaybackCommand::Shutdown => return false,
            PlaybackCommand::Start { device, epoch } => {
                self.playback_epoch = epoch;
                self.last_received_level = self.received_meter.silence();
                self.received_clock = MeterClock::default();
                self.pipeline.restart();
                self.cue_ephemeral_active = false;
                self.want_active = true;
                self.permission_denied = false;
                self.suspended = false;
                self.silence_since = None;
                self.last_audible_at = None;
                self.last_talkers.clear();
                self.device = device;
                self.recovery.reset();
                self.rebuild.reset();
                self.open_stream(now);
                self.next_poll = now;
                if self.meter.is_active() && self.meter.epoch() != 0 {
                    self.meter_sync_pending = true;
                }
                if self.stream.is_some()
                    && self.pipeline.is_deafened()
                    && !self.pipeline.has_loopback()
                    && !self.pipeline.has_bypass_deafen_cues()
                {
                    self.suspend_playback(now);
                }
            }
            PlaybackCommand::Stop => {
                self.playback_epoch = 0;
                self.last_received_level = self.received_meter.silence();
                self.want_active = false;
                self.permission_denied = false;
                self.cue_ephemeral_active = false;
                self.suspended = false;
                self.silence_since = None;
                self.last_audible_at = None;
                self.meter_sync_pending = false;
                self.meter_tail_ticks = 0;
                self.last_talkers.clear();
                self.recovery.reset();
                self.rebuild.reset();
                drop(self.stream.take());
                self.converter = None;
                let was_deafened = self.pipeline.is_deafened();
                self.pipeline = PlaybackPipeline::new();
                self.pipeline.set_deafened(was_deafened);
                self.pipeline
                    .set_priority_speakers(self.priority_speakers.iter().copied());
                self.pipeline
                    .set_member_audio(self.member_audio.iter().copied());
                (self.sink)(AudioEvent::PlaybackState { ready: false });
            }
            PlaybackCommand::StopSession => {
                self.playback_epoch = 0;
                self.last_received_level = self.received_meter.silence();
                self.want_active = false;
                self.permission_denied = false;
                self.meter_sync_pending = false;
                self.meter_tail_ticks = 0;
                if !self.last_talkers.is_empty() {
                    self.last_talkers.clear();
                    (self.sink)(AudioEvent::Talkers {
                        client_ids: Vec::new(),
                    });
                }
                self.pipeline.clear_talkers();
                if self.pipeline.has_active_cues() {
                    self.cue_ephemeral_active = true;
                    if self.stream.is_none() {
                        self.recovery.reset();
                        self.rebuild.reset();
                        self.open_stream_with_notify(now, false);
                    } else if self.suspended {
                        self.resume_playback(now);
                    }
                    (self.sink)(AudioEvent::PlaybackState { ready: false });
                } else {
                    self.cue_ephemeral_active = false;
                    self.suspended = false;
                    self.silence_since = None;
                    self.last_audible_at = None;
                    self.recovery.reset();
                    self.rebuild.reset();
                    drop(self.stream.take());
                    self.converter = None;
                    self.reset_idle_pipeline();
                    (self.sink)(AudioEvent::PlaybackState { ready: false });
                }
            }
            PlaybackCommand::SetDevice { device } => {
                self.last_received_level = self.received_meter.silence();
                self.permission_denied = false;
                self.device = device;
                if self.want_active || self.cue_ephemeral_active {
                    self.suspended = false;
                    self.silence_since = None;
                    self.last_audible_at = None;
                    self.recovery.reset();
                    self.rebuild.reset();
                    self.open_stream_with_notify(now, self.want_active);
                    self.next_poll = now;
                    if self.want_active
                        && !self.cue_ephemeral_active
                        && self.stream.is_some()
                        && self.pipeline.is_deafened()
                        && !self.pipeline.has_loopback()
                        && !self.pipeline.has_bypass_deafen_cues()
                    {
                        self.suspend_playback(now);
                    }
                }
            }
            PlaybackCommand::GetDevice(reply) => {
                let _ = reply.send(self.device.clone());
            }
            PlaybackCommand::SetDeafened(deafened) => {
                self.pipeline.set_deafened(deafened);
                if deafened && !self.pipeline.has_loopback() {
                    if !self.last_talkers.is_empty() {
                        self.last_talkers.clear();
                        (self.sink)(AudioEvent::Talkers {
                            client_ids: Vec::new(),
                        });
                    }
                    let had_level = self.last_received_level > 0.0 || self.meter_tail_ticks > 0;
                    self.last_received_level = self.received_meter.silence();
                    if !self.pipeline.has_bypass_deafen_cues() {
                        self.last_audible_at = None;
                        if had_level && self.meter.is_active() && self.meter.epoch() != 0 {
                            self.meter_sync_pending = true;
                        }
                        if self.want_active && self.stream.is_some() && !self.suspended {
                            self.suspend_playback(now);
                        }
                    } else if had_level && self.meter.is_active() && self.meter.epoch() != 0 {
                        self.meter_sync_pending = true;
                    }
                }
            }
            PlaybackCommand::SetPrioritySpeakers(client_ids) => {
                self.priority_speakers = client_ids;
                self.pipeline
                    .set_priority_speakers(self.priority_speakers.iter().copied());
            }
            PlaybackCommand::SetMemberAudio(overrides) => {
                self.member_audio = overrides;
                self.pipeline
                    .set_member_audio(self.member_audio.iter().copied());
            }
            PlaybackCommand::PlayCue {
                group,
                samples,
                gain,
                bypass_deafen,
            } => {
                if self.pipeline.is_deafened() && !bypass_deafen {
                    return true;
                }
                let was_cold = self.stream.is_none() || self.suspended;
                self.pipeline
                    .enqueue_cue(group, samples, gain, bypass_deafen);
                if was_cold && self.pipeline.has_active_cues() {
                    self.pipeline.prime_cue_warmup();
                }
                if self.pipeline.has_active_cues() {
                    if !self.want_active {
                        self.cue_ephemeral_active = true;
                        if self.stream.is_none() {
                            self.recovery.reset();
                            self.rebuild.reset();
                            self.open_stream_with_notify(now, false);
                            self.next_poll = now;
                        }
                    } else if self.stream.is_none()
                        && !self.permission_denied
                        && self.recovery.due_for_retry(now)
                    {
                        self.open_stream(now);
                    }
                }
            }
            PlaybackCommand::DeviceChanged => {
                let dropped = self.device_change_drops.swap(0, Ordering::Relaxed);
                if dropped > 0 {
                    crate::log_warn!(
                        dropped = dropped;
                        "playback device change signals dropped due to full control queue"
                    );
                }
                self.device_change_queued.store(false, Ordering::Release);
                self.handle_device_change(now);
            }
            PlaybackCommand::Rescope(epoch) => {
                if self.want_active {
                    self.playback_epoch = epoch;
                }
                self.last_received_level = self.received_meter.silence();
                if self.meter.is_active() && self.meter.epoch() != 0 {
                    self.meter_sync_pending = true;
                } else {
                    self.meter_sync_pending = false;
                    self.meter_tail_ticks = 0;
                }
            }
            PlaybackCommand::SyncMeter => {
                self.meter_wake_queued.store(false, Ordering::Release);
                if self.meter.is_active() && self.meter.epoch() != 0 {
                    self.meter_sync_pending = true;
                }
            }
        }
        true
    }

    fn handle_device_change(&mut self, now: Instant) {
        if self.permission_denied {
            crate::log_debug!("ignoring audio device change while permission denied");
            return;
        }
        match evaluate_device_change(
            self.want_active,
            self.permission_denied,
            self.suspended,
            self.stream.is_some(),
            || self.stream.as_ref().and_then(PlaybackStream::take_error),
            self.device.as_deref(),
            |id| (self.device_exists)(id),
        ) {
            DeviceChangeAction::None => {}
            DeviceChangeAction::HandleError(error) => self.handle_stream_error(error, now),
            DeviceChangeAction::FallbackSuspendedStream => {
                crate::log_info!("suspended explicit output device missing, scheduling fallback");
                self.rebuild.reset();
                self.handle_stream_error(
                    StreamError {
                        kind: StreamErrorKind::Disconnected,
                        message: "selected output device removed".into(),
                    },
                    now,
                );
            }
            DeviceChangeAction::FallbackSuspendedDetached => {
                self.device = None;
                crate::log_info!(
                    stage = stage_label(AudioStage::Playback);
                    "selected device missing while suspended, falling back to default device"
                );
                (self.sink)(AudioEvent::DeviceFallback {
                    stage: AudioStage::Playback,
                });
            }
            DeviceChangeAction::ScheduleRetry => {
                let was_failed = self.recovery == RecoveryState::Failed;
                if self
                    .recovery
                    .schedule_device_change(now + DEVICE_CHANGE_DEBOUNCE)
                {
                    if was_failed {
                        self.rebuild.reset();
                    }
                    crate::log_info!("scheduling playback stream recovery after device change");
                }
            }
        }
    }

    pub(super) fn open_stream(&mut self, now: Instant) {
        self.open_stream_with_notify(now, true);
    }

    pub(super) fn open_stream_with_notify(&mut self, now: Instant, notify: bool) {
        self.suspended = false;
        drop(self.stream.take());
        match attempt_open_stream(
            &mut self.device,
            AudioStage::Playback,
            &mut self.recovery,
            &self.sink,
            now,
            &mut *self.open_playback,
        ) {
            OpenOutcome::Opened(next) => {
                self.permission_denied = false;
                self.rebuild.on_opened(now);
                self.converter = Some(FormatConverter::new(OPUS_STEREO, next.format));
                self.stream = Some(next);
                self.next_poll = now;
                if notify {
                    (self.sink)(AudioEvent::PlaybackState { ready: true });
                }
            }
            OpenOutcome::Failed { permission_denied } => {
                self.permission_denied = permission_denied;
                self.converter = None;
                if notify {
                    (self.sink)(AudioEvent::PlaybackState { ready: false });
                }
            }
        }
    }

    pub(super) fn suspend_playback(&mut self, now: Instant) {
        if self.suspended {
            return;
        }
        let Some(stream) = self.stream.as_mut() else {
            return;
        };
        match stream.pause() {
            Ok(PauseOutcome::Paused) => {
                self.suspended = true;
                self.silence_since = None;
                self.last_audible_at = None;
                self.converter = Some(FormatConverter::new(OPUS_STEREO, stream.format));
            }
            Ok(PauseOutcome::Unsupported) => {
                // 后端不支持暂停输出流时释放硬件流但保留就绪态，来包时再重建。
                drop(self.stream.take());
                self.converter = None;
                self.suspended = true;
                self.silence_since = None;
                self.last_audible_at = None;
                self.recovery.reset();
                self.rebuild.reset();
            }
            Err(error) => {
                self.handle_stream_error(error, now);
            }
        }
    }

    pub(super) fn resume_playback(&mut self, now: Instant) {
        if !(self.want_active || self.cue_ephemeral_active) || !self.suspended {
            return;
        }
        self.suspended = false;
        self.silence_since = None;
        if self.pipeline.has_active_cues() {
            self.pipeline.prime_cue_warmup();
        }
        if let Some(stream) = self.stream.as_ref() {
            if let Some(error) = stream.take_error() {
                self.handle_stream_error(error, now);
                return;
            }
            stream.clear_samples();
            // 先推进首轮混音喂帧再恢复播放流，确保首个硬件回调不欠载、不吞字、无爆音。
            self.poll_playback(now);
            self.next_poll = now + Duration::from_millis(PLAYBACK_POLL_MS);
            if let Some(stream) = self.stream.as_mut()
                && let Err(error) = stream.resume()
            {
                self.handle_stream_error(error, now);
            }
        } else {
            self.recovery.reset();
            self.rebuild.reset();
            self.open_stream_with_notify(now, self.want_active);
            if self.stream.is_some() {
                self.poll_playback(now);
                self.next_poll = now + Duration::from_millis(PLAYBACK_POLL_MS);
            }
        }
    }

    fn reset_idle_pipeline(&mut self) {
        let was_deafened = self.pipeline.is_deafened();
        self.pipeline = PlaybackPipeline::new();
        self.pipeline.set_deafened(was_deafened);
        self.pipeline
            .set_priority_speakers(self.priority_speakers.iter().copied());
        self.pipeline
            .set_member_audio(self.member_audio.iter().copied());
        self.converted.clear();
        self.converted.shrink_to_fit();
    }

    pub(super) fn maybe_suspend_playback(&mut self, now: Instant) {
        if self.cue_ephemeral_active {
            if self.suspended || self.stream.is_none() || !self.pipeline.is_idle() {
                return;
            }
            let tail_drained = self.last_audible_at.is_none_or(|audible_at| {
                now.saturating_duration_since(audible_at) >= PLAYBACK_DEAFEN_TAIL_DRAIN
            });
            let silence_elapsed = self.silence_since.is_some_and(|since| {
                now.saturating_duration_since(since) >= PLAYBACK_SILENCE_SUSPEND
            });
            if tail_drained || silence_elapsed {
                self.cue_ephemeral_active = false;
                self.suspended = false;
                self.silence_since = None;
                self.last_audible_at = None;
                drop(self.stream.take());
                self.converter = None;
                self.recovery.reset();
                self.rebuild.reset();
                self.reset_idle_pipeline();
            }
            return;
        }
        if !self.want_active || self.suspended || self.stream.is_none() || !self.pipeline.is_idle()
        {
            return;
        }
        if self.pipeline.is_deafened() && !self.pipeline.has_loopback() {
            let tail_drained = self.last_audible_at.is_none_or(|audible_at| {
                now.saturating_duration_since(audible_at) >= PLAYBACK_DEAFEN_TAIL_DRAIN
            });
            if tail_drained {
                self.suspend_playback(now);
                return;
            }
        }
        if self
            .silence_since
            .is_some_and(|since| now.saturating_duration_since(since) >= PLAYBACK_SILENCE_SUSPEND)
        {
            self.suspend_playback(now);
        }
    }

    pub(super) fn publish_levels(&mut self, now: Instant) {
        if !self.meter.is_active() {
            self.last_received_level = self.received_meter.silence();
            self.meter_sync_pending = false;
            self.meter_tail_ticks = 0;
            return;
        }
        let epoch = self.meter.epoch();
        if epoch == 0 {
            self.meter_sync_pending = false;
            self.meter_tail_ticks = 0;
            return;
        }
        if !self.received_clock.due(now) {
            return;
        }
        self.meter_wake_queued.store(false, Ordering::Release);
        let received = if epoch == self.playback_epoch {
            self.last_received_level
        } else {
            0.0
        };
        if let Some(reading) = self.meter.reading(epoch, received) {
            if reading.mic > 0.0 || reading.received > 0.0 {
                self.meter_tail_ticks = METER_SILENCE_TAIL_TICKS;
                self.meter_sync_pending = false;
                (self.levels)(reading);
            } else if self.meter_tail_ticks > 0 {
                self.meter_tail_ticks -= 1;
                self.meter_sync_pending = false;
                (self.levels)(reading);
            } else if self.meter_sync_pending {
                self.meter_sync_pending = false;
                (self.levels)(reading);
            }
        } else {
            self.meter_sync_pending = false;
            self.meter_tail_ticks = 0;
        }
    }

    pub(super) fn poll_playback(&mut self, now: Instant) -> usize {
        let mut ticks = 0;
        let meter_active = self.meter.is_active();
        if let (Some(stream), Some(converter)) = (&self.stream, &mut self.converter) {
            let target_watermark = playback_watermark_samples(stream.format);
            while ticks < MAX_PLAYBACK_TICKS_PER_WAKE
                && stream.buffered_samples() < target_watermark
            {
                let tick = self.pipeline.tick_ref(now, MIX_SAMPLES_PER_CHANNEL);
                let has_audio = tick.has_audio;
                let remote_rms = tick.remote_rms;
                let talkers_empty = tick.talkers.is_empty();
                let talkers_changed = tick.talkers != self.last_talkers.as_slice();
                if talkers_changed {
                    self.last_talkers.clear();
                    self.last_talkers.extend_from_slice(tick.talkers);
                }
                self.converted.clear();
                converter.process(tick.samples, &mut self.converted);
                for sample in &mut self.converted {
                    *sample = sample.clamp(-1.0, 1.0);
                }
                stream.push(&self.converted);

                if has_audio {
                    self.last_audible_at = Some(now);
                    self.silence_since = None;
                } else if self.pipeline.is_idle() && self.silence_since.is_none() {
                    self.silence_since = Some(now);
                }
                self.last_received_level = if meter_active && !talkers_empty {
                    self.received_meter.update(remote_rms)
                } else {
                    self.received_meter.silence()
                };
                if talkers_changed {
                    (self.sink)(AudioEvent::Talkers {
                        client_ids: self.last_talkers.clone(),
                    });
                }
                ticks += 1;
            }
            if !self.pipeline.is_idle() {
                self.silence_since = None;
            }
            if let Some(error) = stream.take_error() {
                self.handle_stream_error(error, now);
            }
        } else {
            self.last_received_level = self.received_meter.silence();
        }

        self.publish_levels(now);
        ticks
    }

    pub(super) fn step(&mut self, now: Instant) {
        if (self.want_active || self.cue_ephemeral_active)
            && !self.permission_denied
            && !self.suspended
            && self.stream.is_none()
            && self.recovery.due_for_retry(now)
        {
            self.open_stream_with_notify(now, self.want_active);
            if self.want_active
                && !self.cue_ephemeral_active
                && self.stream.is_some()
                && self.pipeline.is_deafened()
                && !self.pipeline.has_loopback()
                && !self.pipeline.has_bypass_deafen_cues()
            {
                self.suspend_playback(now);
            }
        }
        if self.cue_ephemeral_active
            && self.stream.is_none()
            && self.recovery.next_deadline().is_none()
        {
            self.cue_ephemeral_active = false;
            self.pipeline.clear_cues();
        }

        if (self.want_active || self.cue_ephemeral_active)
            && self.suspended
            && !self.pipeline.is_idle()
        {
            self.resume_playback(now);
        }

        if !self.suspended && self.stream.is_some() {
            let poll_tick = Duration::from_millis(PLAYBACK_POLL_MS);
            if now >= self.next_poll {
                self.next_poll += poll_tick;
                if self.next_poll <= now {
                    self.next_poll = now + poll_tick;
                }
                self.poll_playback(now);
            }
            self.maybe_suspend_playback(now);
        } else if self.meter_sync_pending || self.meter_tail_ticks > 0 {
            self.publish_levels(now);
        }
    }

    pub(super) fn drain_incoming(&mut self, incoming: &Receiver<VoiceFrame>, now: Instant) {
        let mut drained = 0;
        while drained < INCOMING_CAPACITY {
            match incoming.try_recv() {
                Ok(frame) => {
                    self.pipeline.push_incoming(frame, now);
                    drained += 1;
                }
                Err(_) => break,
            }
        }
    }

    pub(super) fn handle_stream_error(&mut self, error: StreamError, now: Instant) {
        let error_message = error.message.clone();
        let action = classify_active_stream_error(AudioStage::Playback, error);
        match action {
            ActiveErrorAction::Keep => {}
            ActiveErrorAction::FailPermanent(message) => {
                let was_want_active = self.want_active;
                self.permission_denied = true;
                self.cue_ephemeral_active = false;
                self.suspended = false;
                self.silence_since = None;
                self.last_audible_at = None;
                drop(self.stream.take());
                self.converter = None;
                self.last_received_level = self.received_meter.silence();
                if !was_want_active {
                    self.pipeline.clear_cues();
                }
                self.rebuild.reset();
                self.recovery.on_open_failed(now, false);
                if was_want_active {
                    (self.sink)(AudioEvent::PlaybackState { ready: false });
                    (self.sink)(AudioEvent::Error {
                        stage: AudioStage::Playback,
                        message,
                    });
                }
            }
            ActiveErrorAction::Rebuild => {
                let was_want_active = self.want_active;
                let was_suspended = self.suspended;
                self.suspended = false;
                self.silence_since = None;
                self.last_audible_at = None;
                drop(self.stream.take());
                self.converter = None;
                self.last_received_level = self.received_meter.silence();
                if was_want_active {
                    (self.sink)(AudioEvent::PlaybackState { ready: false });
                    match self.rebuild.on_disconnect(now, &mut self.recovery) {
                        RebuildDecision::Immediate => {
                            self.open_stream(now);
                            if self.stream.is_some()
                                && ((was_suspended && self.pipeline.is_idle())
                                    || (self.pipeline.is_deafened()
                                        && !self.pipeline.has_loopback()
                                        && !self.pipeline.has_bypass_deafen_cues()))
                            {
                                self.suspend_playback(now);
                            }
                        }
                        RebuildDecision::Deferred(RecoveryFailure::Scheduled {
                            attempt, ..
                        }) => {
                            crate::log_warn!(
                                stage = stage_label(AudioStage::Playback),
                                attempt = attempt,
                                error = error_message;
                                "playback stream disconnected shortly after opening, retry scheduled with backoff"
                            );
                        }
                        RebuildDecision::Deferred(RecoveryFailure::Exhausted) => {
                            crate::log_warn!(
                                stage = stage_label(AudioStage::Playback),
                                error = error_message;
                                "playback stream kept disconnecting after opening, giving up"
                            );
                            (self.sink)(AudioEvent::Error {
                                stage: AudioStage::Playback,
                                message: error_message,
                            });
                        }
                    }
                } else {
                    self.cue_ephemeral_active = false;
                    self.pipeline.clear_cues();
                    self.rebuild.reset();
                }
            }
        }
    }
}

pub(super) fn next_playback_wait(state: &PlaybackLoopState, now: Instant) -> Option<Duration> {
    let poll_tick = Duration::from_millis(PLAYBACK_POLL_MS);
    let mut wait = state
        .recovery
        .next_deadline()
        .map(|deadline| deadline.saturating_duration_since(now));

    let mut consider = |candidate: Duration| {
        wait = Some(match wait {
            Some(existing) => existing.min(candidate),
            None => candidate,
        });
    };

    if state.stream.is_some() && !state.suspended {
        consider(
            state
                .next_poll
                .saturating_duration_since(now)
                .min(poll_tick),
        );
    } else if state.needs_meter_timer() {
        consider(state.received_clock.remaining(now));
    }

    wait
}

pub(super) fn playback_loop(
    commands: Receiver<PlaybackCommand>,
    incoming: Receiver<VoiceFrame>,
    sink: EventSink,
    levels: LevelSink,
    meter: Arc<SharedMeter>,
    meter_wake_queued: Arc<AtomicBool>,
    device_change: impl Into<PlaybackDeviceChangeSignal>,
) {
    let device_change = device_change.into();
    let mut state = PlaybackLoopState::new(
        sink,
        levels,
        meter,
        meter_wake_queued,
        Instant::now(),
        Box::new(start_playback),
    )
    .with_device_change(
        device_change.queued,
        Box::new(crate::device::output_device_exists),
    )
    .with_device_change_drops(device_change.drops);
    let never_incoming = never::<VoiceFrame>();
    let mut incoming_closed = false;

    'playback: loop {
        let now = Instant::now();
        let timer = match next_playback_wait(&state, now) {
            Some(wait) => after(wait),
            None => never(),
        };
        let incoming_rx = if incoming_closed {
            &never_incoming
        } else {
            &incoming
        };
        let mut drained_incoming = false;

        select_biased! {
            recv(commands) -> msg => match msg {
                Ok(command) => {
                    if !state.handle_command(command, now) {
                        break 'playback;
                    }
                    while let Ok(command) = commands.try_recv() {
                        if !state.handle_command(command, Instant::now()) {
                            break 'playback;
                        }
                    }
                }
                Err(_) => break 'playback,
            },
            recv(incoming_rx) -> msg => match msg {
                Ok(frame) => {
                    let recv_now = Instant::now();
                    state.pipeline.push_incoming(frame, recv_now);
                    let mut drained = 1;
                    while drained < INCOMING_CAPACITY {
                        match incoming.try_recv() {
                            Ok(frame) => {
                                state.pipeline.push_incoming(frame, recv_now);
                                drained += 1;
                            }
                            Err(_) => break,
                        }
                    }
                    drained_incoming = true;
                }
                Err(_) => {
                    incoming_closed = true;
                }
            },
            recv(timer) -> _ => {}
        }

        let now = Instant::now();
        if !drained_incoming && !incoming_closed {
            state.drain_incoming(&incoming, now);
        }
        state.step(now);
    }

    drop(state.stream.take());
    (state.sink)(AudioEvent::PlaybackState { ready: false });
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::device::TestStreamBehavior;
    use crate::recovery::{RECOVERY_BACKOFF, STREAM_STABILITY_WINDOW};

    fn make_state(
        now: Instant,
    ) -> (
        PlaybackLoopState,
        Arc<std::sync::Mutex<Vec<AudioEvent>>>,
        Arc<AtomicUsize>,
    ) {
        let events = Arc::new(std::sync::Mutex::new(Vec::new()));
        let sink: EventSink = {
            let events = Arc::clone(&events);
            Arc::new(move |event| events.lock().unwrap().push(event))
        };
        let open_count = Arc::new(AtomicUsize::new(0));
        let opener: OpenPlaybackFn = {
            let open_count = Arc::clone(&open_count);
            Box::new(move |_| {
                open_count.fetch_add(1, Ordering::AcqRel);
                let (stream, _) = PlaybackStream::with_control(
                    OPUS_STEREO,
                    Box::new(crate::device::TestStreamControl::new(
                        TestStreamBehavior::SupportsPause,
                        None,
                    )),
                );
                Ok(stream)
            })
        };
        let state = PlaybackLoopState::new(
            sink,
            Arc::new(|_| {}),
            Arc::new(SharedMeter::default()),
            Arc::new(AtomicBool::new(false)),
            now,
            opener,
        );
        (state, events, open_count)
    }

    #[test]
    fn flapping_playback_stream_backs_off_while_stable_stream_reopens_immediately() {
        let mut now = Instant::now();
        let (mut state, events, open_count) = make_state(now);

        state.handle_command(
            PlaybackCommand::Start {
                device: None,
                epoch: 1,
            },
            now,
        );
        assert_eq!(open_count.load(Ordering::Acquire), 1);

        // Immediate disconnect backs off instead of reopening immediately.
        now += Duration::from_millis(20);
        state.handle_stream_error(
            StreamError {
                kind: StreamErrorKind::Disconnected,
                message: "flapped".into(),
            },
            now,
        );
        assert_eq!(open_count.load(Ordering::Acquire), 1);
        assert!(state.stream.is_none());
        assert_eq!(
            state.recovery.next_deadline(),
            Some(now + RECOVERY_BACKOFF[0])
        );
        assert!(
            !events
                .lock()
                .unwrap()
                .iter()
                .any(|ev| matches!(ev, AudioEvent::Error { .. }))
        );

        state.step(now + RECOVERY_BACKOFF[0] - Duration::from_millis(1));
        assert_eq!(open_count.load(Ordering::Acquire), 1);

        now += RECOVERY_BACKOFF[0];
        state.step(now);
        assert_eq!(open_count.load(Ordering::Acquire), 2);
        assert!(state.stream.is_some());

        // Second rapid disconnect escalates to RECOVERY_BACKOFF[1].
        now += Duration::from_millis(10);
        state.handle_stream_error(
            StreamError {
                kind: StreamErrorKind::Disconnected,
                message: "flapped again".into(),
            },
            now,
        );
        assert_eq!(open_count.load(Ordering::Acquire), 2);
        assert_eq!(
            state.recovery.next_deadline(),
            Some(now + RECOVERY_BACKOFF[1])
        );

        // Reopen after backoff and stay healthy past STREAM_STABILITY_WINDOW.
        now += RECOVERY_BACKOFF[1];
        state.step(now);
        assert_eq!(open_count.load(Ordering::Acquire), 3);

        now += STREAM_STABILITY_WINDOW;
        state.handle_stream_error(
            StreamError {
                kind: StreamErrorKind::Disconnected,
                message: "hotplug".into(),
            },
            now,
        );
        assert_eq!(open_count.load(Ordering::Acquire), 4);
        assert!(state.stream.is_some());
    }
}
