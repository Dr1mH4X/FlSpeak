//! 采集线程状态机与事件循环：驱动麦克风读取、回环延迟、重连恢复与编码发包。

use std::collections::VecDeque;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, AtomicU8, AtomicUsize, Ordering};
use std::time::{Duration, Instant};

use crossbeam_channel::{Receiver, Sender, after, never, select_biased};

use crate::AudioError;
use crate::capture::{CapturePacket, CapturePipeline, VoicePacer};
use crate::device::{CaptureStream, PauseOutcome, start_capture};
use crate::format::VOICE_CODEC;
use crate::level::{SharedMeter, TransmitMeter, rms};
use crate::playback::{LOOPBACK_CLIENT_ID, VoiceFrame};
use crate::recovery::{
    RebuildDecision, RebuildTracker, RecoveryFailure, RecoveryState, StreamError, StreamErrorKind,
};

use super::*;

/// 会话下发的采集控制状态；测试麦克风期间只记录不生效，退出测试时原样恢复。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(super) struct CaptureControls {
    codec: i32,
    bitrate_bps: Option<i32>,
    packet_loss_perc: u8,
    muted: bool,
    deafened: bool,
    ptt_mode: bool,
    ptt_active: bool,
}

impl Default for CaptureControls {
    fn default() -> Self {
        Self {
            codec: VOICE_CODEC,
            bitrate_bps: None,
            packet_loss_perc: crate::codec::DEFAULT_VOICE_PACKET_LOSS_PERC,
            muted: false,
            deafened: false,
            ptt_mode: false,
            ptt_active: false,
        }
    }
}

struct LoopbackPacket {
    due: Instant,
    seq: u16,
    codec: i32,
    data: Vec<u8>,
}

/// 测试麦克风回环的延迟队列：包打上递增序号与到期时间，到期后送入本地播放。
#[derive(Default)]
pub(super) struct LoopbackDelay {
    queue: VecDeque<LoopbackPacket>,
    next_seq: u16,
    stream_open: bool,
}

impl LoopbackDelay {
    fn push(&mut self, packet: CapturePacket, now: Instant) {
        let seq = self.next_seq;
        self.next_seq = seq.wrapping_add(1);
        self.queue.push_back(LoopbackPacket {
            due: now + LOOPBACK_DELAY,
            seq,
            codec: packet.codec,
            data: packet.data,
        });
    }

    pub(super) fn next_due(&self) -> Option<Instant> {
        self.queue.front().map(|packet| packet.due)
    }

    fn release_due(&mut self, now: Instant, playback: &IncomingVoiceSender) {
        while self.queue.front().is_some_and(|packet| packet.due <= now) {
            let Some(packet) = self.queue.pop_front() else {
                break;
            };
            let is_end_of_stream = packet.data.is_empty();
            self.stream_open = !is_end_of_stream;
            playback.send(VoiceFrame {
                client_id: LOOPBACK_CLIENT_ID,
                codec: packet.codec,
                seq: packet.seq,
                received_at: packet.due,
                is_end_of_stream,
                data: packet.data,
            });
        }
    }

    /// 丢弃未到期的包；回环流仍在播放时补一个承接序号的 EOS，播放端据此平滑淡出。
    fn close(&mut self, now: Instant, playback: &IncomingVoiceSender) {
        let eos_seq = self
            .queue
            .front()
            .map_or(self.next_seq, |packet| packet.seq);
        self.queue.clear();
        self.next_seq = eos_seq.wrapping_add(1);
        if std::mem::take(&mut self.stream_open) {
            playback.send(VoiceFrame {
                client_id: LOOPBACK_CLIENT_ID,
                codec: VOICE_CODEC,
                seq: eos_seq,
                received_at: now,
                is_end_of_stream: true,
                data: Vec::new(),
            });
        }
    }
}

pub(super) struct CaptureLoopState {
    pub(super) pipeline: CapturePipeline,
    pub(super) stream: Option<CaptureStream>,
    pub(super) suspended: bool,
    pub(super) raw: Vec<f32>,
    pub(super) device: Option<String>,
    pub(super) want_active: bool,
    pub(super) permission_denied: bool,
    pub(super) recovery: RecoveryState,
    pub(super) rebuild: RebuildTracker,
    pub(super) speaking: bool,
    pub(super) capture_epoch: u64,
    pub(super) pacer: VoicePacer,
    pub(super) mic_meter: TransmitMeter,
    pub(super) controls: CaptureControls,
    pub(super) loopback: Option<LoopbackDelay>,
    pub(super) loopback_playback: IncomingVoiceSender,
    pub(super) sink: EventSink,
    pub(super) meter: Arc<SharedMeter>,
    pub(super) playback_wake: Sender<PlaybackCommand>,
    pub(super) playback_wake_queued: Arc<AtomicBool>,
    pub(super) device_change_flags: Arc<AtomicU8>,
    pub(super) device_change_drops: Arc<AtomicUsize>,
    pub(super) last_mic_nonzero: bool,
    pub(super) open_capture: OpenCaptureFn,
    pub(super) device_exists: DeviceExistsFn,
}

impl CaptureLoopState {
    pub(super) fn new(
        pipeline: CapturePipeline,
        sink: EventSink,
        meter: Arc<SharedMeter>,
        loopback_playback: IncomingVoiceSender,
        playback_wake: Sender<PlaybackCommand>,
        playback_wake_queued: Arc<AtomicBool>,
        open_capture: OpenCaptureFn,
    ) -> Self {
        Self {
            pipeline,
            stream: None,
            suspended: false,
            raw: Vec::new(),
            device: None,
            want_active: false,
            permission_denied: false,
            recovery: RecoveryState::default(),
            rebuild: RebuildTracker::default(),
            speaking: false,
            capture_epoch: 0,
            pacer: VoicePacer::default(),
            mic_meter: TransmitMeter::default(),
            controls: CaptureControls::default(),
            loopback: None,
            loopback_playback,
            sink,
            meter,
            playback_wake,
            playback_wake_queued,
            device_change_flags: Arc::new(AtomicU8::new(0)),
            device_change_drops: Arc::new(AtomicUsize::new(0)),
            last_mic_nonzero: false,
            open_capture,
            device_exists: Box::new(crate::device::input_device_exists),
        }
    }

    pub(super) fn with_device_change(
        mut self,
        device_change_flags: Arc<AtomicU8>,
        device_exists: DeviceExistsFn,
    ) -> Self {
        self.device_change_flags = device_change_flags;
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

    pub(super) fn is_ready(&self) -> bool {
        self.stream.is_some() || self.suspended
    }

    pub(super) fn should_suspend(&self) -> bool {
        self.want_active
            && self.loopback.is_none()
            && (self.controls.muted || self.controls.deafened)
    }

    pub(super) fn clear_mic_meter(&mut self) {
        let was_nonzero = self.last_mic_nonzero;
        self.mic_meter.silence();
        self.meter.clear_mic();
        self.last_mic_nonzero = false;
        if was_nonzero && self.meter.is_active() {
            self.notify_playback_meter();
        }
    }

    pub(super) fn notify_playback_meter(&self) {
        if !self.playback_wake_queued.swap(true, Ordering::AcqRel)
            && self
                .playback_wake
                .try_send(PlaybackCommand::SyncMeter)
                .is_err()
        {
            self.playback_wake_queued.store(false, Ordering::Release);
        }
    }

    pub(super) fn suspend_stream(&mut self, now: Instant) {
        if self.suspended {
            return;
        }
        let Some(stream) = self.stream.as_mut() else {
            return;
        };
        match stream.pause() {
            Ok(PauseOutcome::Paused) => {
                self.suspended = true;
                self.pacer.reset();
                self.clear_mic_meter();
            }
            Ok(PauseOutcome::Unsupported) => {
                // 后端不支持暂停采集流时释放硬件流但保留就绪态，取消静音时再重建。
                drop(self.stream.take());
                self.suspended = true;
                self.recovery.reset();
                self.rebuild.reset();
                self.pacer.reset();
                self.clear_mic_meter();
            }
            Err(error) => {
                self.handle_stream_error(error, now);
            }
        }
    }

    pub(super) fn resume_stream(&mut self, now: Instant) {
        if !self.want_active || !self.suspended {
            return;
        }
        self.suspended = false;
        self.pacer.reset();
        self.clear_mic_meter();
        if let Some(stream) = self.stream.as_mut() {
            if let Some(error) = stream.take_error() {
                self.handle_stream_error(error, now);
                return;
            }
            match stream.resume() {
                Ok(()) => {
                    self.pipeline.begin();
                }
                Err(error) => {
                    self.handle_stream_error(error, now);
                }
            }
        } else {
            self.recovery.reset();
            self.rebuild.reset();
            self.open_stream(now);
        }
    }

    pub(super) fn sync_suspension(&mut self, now: Instant) {
        if self.should_suspend() {
            self.suspend_stream(now);
        } else if self.want_active && self.suspended {
            self.resume_stream(now);
        }
    }

    pub(super) fn drain_stream(&mut self) -> Option<StreamError> {
        self.raw.clear();
        let stream = self.stream.as_ref()?;
        let max_drain = (stream.format.sample_rate_hz as usize)
            .saturating_mul(stream.format.channels as usize)
            / 2;
        stream.drain_into(&mut self.raw, max_drain.max(48_000 * 2 / 5));
        if !self.raw.is_empty() {
            self.pipeline.push_capture(&self.raw, stream.format);
        }
        stream.take_error()
    }

    pub(super) fn sync_self_speaking(&mut self) {
        let now_speaking = self.pipeline.is_speaking();
        if now_speaking != self.speaking {
            self.speaking = now_speaking;
            (self.sink)(AudioEvent::SelfSpeaking {
                speaking: now_speaking,
            });
        }
    }

    pub(super) fn meter_outbound(&mut self, is_eos: bool, now: Instant) {
        if !self.meter.is_active() {
            self.mic_meter.silence();
            return;
        }
        if is_eos {
            self.mic_meter.end_of_stream();
        } else {
            let level = rms(self.pipeline.last_encoded_pcm());
            self.mic_meter.packet(now, level);
        }
    }

    /// 测试麦克风期间编码包进入本地延迟队列，否则交给 actor 外发。
    pub(super) fn dispatch_packet(&mut self, packet: CapturePacket, now: Instant) {
        self.meter_outbound(packet.data.is_empty(), now);
        match &mut self.loopback {
            Some(loopback) => loopback.push(packet, now),
            None => (self.sink)(AudioEvent::Outbound {
                codec: packet.codec,
                data: packet.data,
                produced_at: now,
            }),
        }
    }

    pub(super) fn flush_pending_packets(&mut self, now: Instant) {
        while self.pipeline.has_pending_packets() {
            match self.pipeline.take_packet() {
                Ok(Some(packet)) => self.dispatch_packet(packet, now),
                Ok(None) => break,
                Err(err) => {
                    (self.sink)(AudioEvent::Error {
                        stage: AudioStage::Codec,
                        message: err.to_string(),
                    });
                    if !self.pipeline.has_pending_packets() {
                        break;
                    }
                }
            }
        }
        self.pacer.reset();
        self.sync_self_speaking();
    }

    pub(super) fn report_codec_error(&self, err: AudioError) {
        (self.sink)(AudioEvent::Error {
            stage: AudioStage::Codec,
            message: err.to_string(),
        });
    }

    pub(super) fn release_loopback(&mut self, now: Instant) {
        if let Some(loopback) = &mut self.loopback {
            loopback.release_due(now, &self.loopback_playback);
        }
    }

    pub(super) fn close_loopback(&mut self, now: Instant) {
        if let Some(loopback) = &mut self.loopback {
            loopback.close(now, &self.loopback_playback);
        }
    }

    /// 进入回环：先按会话原状态收尾正在外发的发言段（淡出尾帧与 EOS 仍交给 actor），
    /// 再锁定人声编码（音乐编码会旁路降噪）并按自由发言、未静音的状态拾音。
    pub(super) fn enter_loopback(&mut self, now: Instant) {
        if self.loopback.is_some() {
            return;
        }
        self.pipeline.finish_talkspurt();
        self.flush_pending_packets(now);
        if let Err(err) = self
            .pipeline
            .set_channel_config(VOICE_CODEC, Some(crate::format::VOICE_BITRATE_BPS))
        {
            self.report_codec_error(err);
        }
        self.pipeline.set_packet_loss_perc(0);
        self.pipeline.set_deafened(false);
        self.pipeline.set_muted(false);
        self.pipeline.set_ptt_mode(false);
        self.mic_meter.silence();
        self.pacer.reset();
        self.loopback = Some(LoopbackDelay::default());
    }

    /// 退出回环：丢弃未播放的测试音频并让回环流淡出，原样恢复会话的编码与门控状态。
    pub(super) fn exit_loopback(&mut self, now: Instant) {
        if self.loopback.is_none() {
            return;
        }
        self.pipeline.discard_talkspurt();
        self.close_loopback(now);
        self.loopback = None;
        let controls = self.controls;
        if let Err(err) = self
            .pipeline
            .set_channel_config(controls.codec, controls.bitrate_bps)
        {
            self.report_codec_error(err);
        }
        self.pipeline
            .set_packet_loss_perc(controls.packet_loss_perc);
        self.pipeline.set_deafened(controls.deafened);
        self.pipeline.set_muted(controls.muted);
        self.pipeline.set_ptt_mode(controls.ptt_mode);
        self.pipeline.set_ptt_active(controls.ptt_active);
        self.mic_meter.silence();
        self.pacer.reset();
        self.sync_self_speaking();
    }

    pub(super) fn handle_command(&mut self, command: CaptureCommand) -> bool {
        self.handle_command_at(command, Instant::now())
    }

    pub(super) fn handle_command_at(&mut self, command: CaptureCommand, now: Instant) -> bool {
        match command {
            CaptureCommand::Shutdown => return false,
            CaptureCommand::Start { device, epoch } => {
                self.capture_epoch = epoch;
                self.clear_mic_meter();
                self.want_active = true;
                self.permission_denied = false;
                self.suspended = false;
                self.device = device;
                self.recovery.reset();
                self.rebuild.reset();
                self.open_stream(now);
                self.speaking = false;
                self.pacer.reset();
                self.sync_suspension(now);
            }
            CaptureCommand::Stop => {
                self.capture_epoch = 0;
                self.clear_mic_meter();
                self.want_active = false;
                self.permission_denied = false;
                self.suspended = false;
                self.recovery.reset();
                self.rebuild.reset();
                drop(self.stream.take());
                self.pipeline.end();
                self.flush_pending_packets(now);
                self.close_loopback(now);
                (self.sink)(AudioEvent::CaptureState { ready: false });
            }
            CaptureCommand::SetDevice { device } => {
                self.clear_mic_meter();
                self.permission_denied = false;
                self.device = device;
                if self.want_active {
                    self.suspended = false;
                    self.pipeline.end();
                    self.flush_pending_packets(now);
                    self.recovery.reset();
                    self.rebuild.reset();
                    self.open_stream(now);
                    self.speaking = false;
                    self.pacer.reset();
                    self.sync_suspension(now);
                }
            }
            CaptureCommand::GetDevice(reply) => {
                let _ = reply.send(self.device.clone());
            }
            CaptureCommand::SetMuted(next) => {
                self.controls.muted = next;
                if self.loopback.is_none() {
                    self.pipeline.set_muted(next);
                    if next {
                        self.pipeline.finish_talkspurt();
                        self.flush_pending_packets(now);
                    }
                }
                self.sync_suspension(now);
            }
            CaptureCommand::SetDeafened(deafened) => {
                self.controls.deafened = deafened;
                if self.loopback.is_none() {
                    self.pipeline.set_deafened(deafened);
                    if deafened {
                        self.pipeline.finish_talkspurt();
                        self.flush_pending_packets(now);
                    }
                }
                self.sync_suspension(now);
            }
            CaptureCommand::SetPttMode(next) => {
                self.controls.ptt_mode = next;
                self.controls.ptt_active = false;
                if self.loopback.is_none() {
                    self.pipeline.set_ptt_mode(next);
                    self.flush_pending_packets(now);
                }
            }
            CaptureCommand::SetPttActive(next) => {
                let prev_ready = self.is_ready();
                let mut stream_error_handled = false;
                self.controls.ptt_active = next;
                if self.loopback.is_none() {
                    if !next
                        && !self.suspended
                        && self.pipeline.is_capturing()
                        && let Some(error) = self.drain_stream()
                    {
                        self.handle_stream_error(error, now);
                        stream_error_handled = true;
                    }
                    let was_transmitting = self.pipeline.is_transmitting();
                    self.pipeline.set_ptt_active(next);
                    if next && !was_transmitting {
                        self.clear_mic_meter();
                    }
                    if !next {
                        self.flush_pending_packets(now);
                    }
                }
                let ready = self.is_ready();
                if !stream_error_handled && ready != prev_ready {
                    (self.sink)(AudioEvent::CaptureState { ready });
                }
            }
            CaptureCommand::SetCodec(codec) => {
                self.controls.codec = codec;
                self.controls.bitrate_bps = None;
                if self.loopback.is_none() {
                    match self.pipeline.set_channel_config(codec, None) {
                        Ok(()) => self.flush_pending_packets(now),
                        Err(err) => self.report_codec_error(err),
                    }
                }
            }
            CaptureCommand::SetCodecConfig { codec, bitrate_bps } => {
                self.controls.codec = codec;
                self.controls.bitrate_bps = bitrate_bps;
                if self.loopback.is_none() {
                    match self.pipeline.set_channel_config(codec, bitrate_bps) {
                        Ok(()) => self.flush_pending_packets(now),
                        Err(err) => self.report_codec_error(err),
                    }
                }
            }
            CaptureCommand::SetPacketLossPerc(perc) => {
                self.controls.packet_loss_perc = perc;
                if self.loopback.is_none() {
                    self.pipeline.set_packet_loss_perc(perc);
                }
            }
            CaptureCommand::SetNoiseSuppression(enabled) => {
                self.pipeline.set_noise_suppression(enabled);
            }
            CaptureCommand::GetNoiseSuppression(reply) => {
                let _ = reply.send(self.pipeline.noise_suppression());
            }
            CaptureCommand::SetMicGainDb(gain_db) => {
                self.pipeline.set_mic_gain_db(gain_db);
            }
            CaptureCommand::GetMicGainDb(reply) => {
                let _ = reply.send(self.pipeline.mic_gain_db());
            }
            CaptureCommand::SetVad {
                threshold,
                hangover_frames,
            } => {
                self.pipeline.set_vad_config(threshold, hangover_frames);
                self.flush_pending_packets(now);
            }
            CaptureCommand::GetVad(reply) => {
                let _ = reply.send(self.pipeline.vad_config());
            }
            CaptureCommand::SetLoopback(enabled) => {
                if enabled {
                    self.enter_loopback(now);
                } else {
                    self.exit_loopback(now);
                }
                self.sync_suspension(now);
            }
            CaptureCommand::GetLoopback(reply) => {
                let _ = reply.send(self.loopback.is_some());
            }
            CaptureCommand::DeviceChanged => {
                let dropped = self.device_change_drops.swap(0, Ordering::Relaxed);
                if dropped > 0 {
                    crate::log_warn!(
                        dropped = dropped;
                        "capture device change signals dropped due to full control queue"
                    );
                }
                let flags = self.device_change_flags.swap(0, Ordering::AcqRel);
                if flags & CAPTURE_FLAG_TOPOLOGY != 0 {
                    (self.sink)(AudioEvent::DeviceTopologyChanged);
                }
                if flags & CAPTURE_FLAG_INPUT_CHANGE != 0 {
                    self.handle_device_change(now);
                }
            }
            CaptureCommand::Rescope(epoch) => {
                if self.want_active {
                    self.capture_epoch = epoch;
                }
                self.clear_mic_meter();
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
            || self.stream.as_ref().and_then(CaptureStream::take_error),
            self.device.as_deref(),
            |id| (self.device_exists)(id),
        ) {
            DeviceChangeAction::None => {}
            DeviceChangeAction::HandleError(error) => self.handle_stream_error(error, now),
            DeviceChangeAction::FallbackSuspendedStream => {
                crate::log_info!("suspended explicit input device missing, scheduling fallback");
                self.rebuild.reset();
                self.handle_stream_error(
                    StreamError {
                        kind: StreamErrorKind::Disconnected,
                        message: "selected input device removed".into(),
                    },
                    now,
                );
            }
            DeviceChangeAction::FallbackSuspendedDetached => {
                self.device = None;
                crate::log_info!(
                    stage = stage_label(AudioStage::Capture);
                    "selected device missing while suspended, falling back to default device"
                );
                (self.sink)(AudioEvent::DeviceFallback {
                    stage: AudioStage::Capture,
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
                    crate::log_info!("scheduling capture stream recovery after device change");
                }
            }
        }
    }

    pub(super) fn open_stream(&mut self, now: Instant) {
        self.suspended = false;
        drop(self.stream.take());
        match attempt_open_stream(
            &mut self.device,
            AudioStage::Capture,
            &mut self.recovery,
            &self.sink,
            now,
            &mut *self.open_capture,
        ) {
            OpenOutcome::Opened(next) => {
                self.permission_denied = false;
                self.rebuild.on_opened(now);
                let stable_key = next.stable_key.clone();
                self.pipeline.begin();
                self.stream = Some(next);
                if let Some(stable_key) = stable_key {
                    (self.sink)(AudioEvent::CaptureDeviceChanged {
                        stable_key: Some(stable_key),
                    });
                }
                (self.sink)(AudioEvent::CaptureState { ready: true });
            }
            OpenOutcome::Failed { permission_denied } => {
                self.permission_denied = permission_denied;
                self.pipeline.end();
                self.clear_mic_meter();
                (self.sink)(AudioEvent::CaptureState { ready: false });
            }
        }
    }

    pub(super) fn handle_stream_error(&mut self, error: StreamError, now: Instant) {
        let is_device_changed = error.kind == StreamErrorKind::DeviceChanged;
        let error_message = error.message.clone();
        let action = classify_active_stream_error(AudioStage::Capture, error);
        match action {
            ActiveErrorAction::Keep => {
                if is_device_changed && self.device.is_none() {
                    (self.sink)(AudioEvent::CaptureDeviceChanged { stable_key: None });
                }
            }
            ActiveErrorAction::FailPermanent(message) => {
                self.permission_denied = true;
                self.suspended = false;
                drop(self.stream.take());
                self.pipeline.end();
                self.flush_pending_packets(now);
                self.clear_mic_meter();
                self.rebuild.reset();
                self.recovery.on_open_failed(now, false);
                (self.sink)(AudioEvent::CaptureState { ready: false });
                (self.sink)(AudioEvent::Error {
                    stage: AudioStage::Capture,
                    message,
                });
            }
            ActiveErrorAction::Rebuild => {
                self.suspended = false;
                drop(self.stream.take());
                self.pipeline.end();
                self.flush_pending_packets(now);
                self.clear_mic_meter();
                (self.sink)(AudioEvent::CaptureState { ready: false });
                if self.want_active {
                    match self.rebuild.on_disconnect(now, &mut self.recovery) {
                        RebuildDecision::Immediate => {
                            self.open_stream(now);
                            self.sync_suspension(now);
                        }
                        RebuildDecision::Deferred(RecoveryFailure::Scheduled {
                            attempt, ..
                        }) => {
                            crate::log_warn!(
                                stage = stage_label(AudioStage::Capture),
                                attempt = attempt,
                                error = error_message;
                                "capture stream disconnected shortly after opening, retry scheduled with backoff"
                            );
                        }
                        RebuildDecision::Deferred(RecoveryFailure::Exhausted) => {
                            crate::log_warn!(
                                stage = stage_label(AudioStage::Capture),
                                error = error_message;
                                "capture stream kept disconnecting after opening, giving up"
                            );
                            (self.sink)(AudioEvent::Error {
                                stage: AudioStage::Capture,
                                message: error_message,
                            });
                        }
                    }
                } else {
                    self.rebuild.reset();
                }
            }
        }
    }

    pub(super) fn step(&mut self, now: Instant) {
        if self.want_active
            && !self.permission_denied
            && !self.suspended
            && self.stream.is_none()
            && self.recovery.due_for_retry(now)
        {
            self.open_stream(now);
            self.sync_suspension(now);
        }

        self.raw.clear();
        if !self.suspended
            && self.stream.is_some()
            && let Some(error) = self.drain_stream()
        {
            self.handle_stream_error(error, now);
        }

        while self.pipeline.has_ready_frame() {
            if self.pipeline.is_transmitting()
                && !self.pipeline.has_pending_eos()
                && !self.pacer.is_due(now)
            {
                break;
            }
            match self.pipeline.take_packet() {
                Ok(Some(packet)) => {
                    let is_eos = packet.data.is_empty();
                    if !is_eos {
                        let _ = self.pacer.is_due(now);
                    }
                    self.dispatch_packet(packet, now);
                    if is_eos {
                        self.pacer.reset();
                    } else {
                        self.pacer.advance();
                        if !self.pipeline.has_pending_eos() {
                            break;
                        }
                    }
                }
                Ok(None) => {
                    self.pacer.reset();
                }
                Err(err) => {
                    (self.sink)(AudioEvent::Error {
                        stage: AudioStage::Codec,
                        message: err.to_string(),
                    });
                    if !self.pipeline.has_pending_packets() {
                        break;
                    }
                }
            }
        }
        if !self.pipeline.is_capturing() || self.suspended {
            self.pacer.reset();
        }
        self.release_loopback(now);

        if self.meter.is_active() {
            let mic = if !self.suspended && self.stream.is_some() && self.pipeline.is_capturing() {
                self.mic_meter.tick(now)
            } else {
                self.mic_meter.silence()
            };
            // 只是共享给 playback 线程合成事件；跨 FFI 的频率由那边控制。
            self.meter.store_mic(self.capture_epoch, mic);
            let nonzero = mic > 0.0;
            if nonzero && !self.last_mic_nonzero {
                self.notify_playback_meter();
            }
            self.last_mic_nonzero = nonzero;
        } else {
            self.mic_meter.silence();
            self.last_mic_nonzero = false;
        }

        self.sync_self_speaking();
    }
}

pub(super) fn next_capture_wait(state: &CaptureLoopState, now: Instant) -> Option<Duration> {
    let poll_tick = Duration::from_millis(CAPTURE_POLL_MS);
    let catchup_spacing = Duration::from_millis(CATCHUP_PACING_MS);

    let stream_wait = if state.stream.is_some() && !state.suspended {
        if state.pipeline.has_ready_frame()
            && state.pipeline.is_transmitting()
            && !state.pipeline.has_pending_eos()
        {
            Some(match state.pacer.next_due_at() {
                Some(due) if due <= now => catchup_spacing,
                Some(due) => due.saturating_duration_since(now).min(poll_tick),
                None => poll_tick,
            })
        } else {
            Some(poll_tick)
        }
    } else {
        state
            .recovery
            .next_deadline()
            .map(|deadline| deadline.saturating_duration_since(now))
    };

    let loopback_wait = state
        .loopback
        .as_ref()
        .and_then(LoopbackDelay::next_due)
        .map(|due| due.saturating_duration_since(now));

    match (stream_wait, loopback_wait) {
        (Some(a), Some(b)) => Some(a.min(b)),
        (Some(a), None) | (None, Some(a)) => Some(a),
        (None, None) => None,
    }
}

pub(super) fn capture_loop(
    commands: Receiver<CaptureCommand>,
    sink: EventSink,
    meter: Arc<SharedMeter>,
    loopback_playback: IncomingVoiceSender,
    playback_wake: Sender<PlaybackCommand>,
    playback_wake_queued: Arc<AtomicBool>,
    device_change: impl Into<CaptureDeviceChangeSignal>,
) {
    let device_change = device_change.into();
    let pipeline = match CapturePipeline::new(crate::format::VOICE_CODEC) {
        Ok(pipeline) => pipeline,
        Err(err) => {
            crate::log_error!(
                error = err.to_string();
                "failed to create capture pipeline, capture thread exiting"
            );
            sink(AudioEvent::Error {
                stage: AudioStage::Codec,
                message: err.to_string(),
            });
            return;
        }
    };
    let mut state = CaptureLoopState::new(
        pipeline,
        sink,
        meter,
        loopback_playback,
        playback_wake,
        playback_wake_queued,
        Box::new(start_capture),
    )
    .with_device_change(
        device_change.flags,
        Box::new(crate::device::input_device_exists),
    )
    .with_device_change_drops(device_change.drops);

    'capture: loop {
        let now = Instant::now();
        let timer = match next_capture_wait(&state, now) {
            Some(wait) => after(wait),
            None => never(),
        };
        select_biased! {
            recv(commands) -> msg => match msg {
                Ok(command) => {
                    if !state.handle_command(command) {
                        break 'capture;
                    }
                    while let Ok(command) = commands.try_recv() {
                        if !state.handle_command(command) {
                            break 'capture;
                        }
                    }
                }
                Err(_) => break 'capture,
            },
            recv(timer) -> _ => {}
        }

        state.step(Instant::now());
    }

    drop(state.stream.take());
    state.meter.clear_mic();
    (state.sink)(AudioEvent::CaptureState { ready: false });
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::device::TestStreamBehavior;
    use crate::format::OPUS_MONO;
    use crate::recovery::{RECOVERY_BACKOFF, STREAM_STABILITY_WINDOW};

    fn make_state() -> (
        CaptureLoopState,
        Arc<std::sync::Mutex<Vec<AudioEvent>>>,
        Arc<AtomicUsize>,
    ) {
        let events = Arc::new(std::sync::Mutex::new(Vec::new()));
        let sink: EventSink = {
            let events = Arc::clone(&events);
            Arc::new(move |event| events.lock().unwrap().push(event))
        };
        let open_count = Arc::new(AtomicUsize::new(0));
        let opener: OpenCaptureFn = {
            let open_count = Arc::clone(&open_count);
            Box::new(move |_| {
                open_count.fetch_add(1, Ordering::AcqRel);
                let (stream, _) = CaptureStream::with_control(
                    OPUS_MONO,
                    Box::new(crate::device::TestStreamControl::new(
                        TestStreamBehavior::SupportsPause,
                        None,
                    )),
                );
                Ok(stream)
            })
        };
        let (sender, _) = crossbeam_channel::bounded(INCOMING_CAPACITY);
        let (wake, _) = crossbeam_channel::bounded(CONTROL_CAPACITY);
        let pipeline = CapturePipeline::new(VOICE_CODEC).unwrap();
        let state = CaptureLoopState::new(
            pipeline,
            sink,
            Arc::new(SharedMeter::default()),
            IncomingVoiceSender { sender },
            wake,
            Arc::new(AtomicBool::new(false)),
            opener,
        );
        (state, events, open_count)
    }

    #[test]
    fn flapping_capture_stream_backs_off_while_stable_stream_reopens_immediately() {
        let (mut state, events, open_count) = make_state();
        let mut now = Instant::now();

        state.handle_command_at(
            CaptureCommand::Start {
                device: None,
                epoch: 1,
            },
            now,
        );
        assert_eq!(open_count.load(Ordering::Acquire), 1);
        events.lock().unwrap().clear();

        // Immediate disconnect backs off instead of reopening in a tight loop.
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

        // Before deadline: still closed.
        state.step(now + RECOVERY_BACKOFF[0] - Duration::from_millis(1));
        assert_eq!(open_count.load(Ordering::Acquire), 1);

        // At deadline: reopens.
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

    #[test]
    fn ptt_commands_skip_redundant_capture_state_when_ready_is_unchanged() {
        let (mut state, events, _) = make_state();
        let now = Instant::now();

        // Inactive (ready stays false).
        state.handle_command_at(CaptureCommand::SetPttMode(true), now);
        state.handle_command_at(CaptureCommand::SetPttActive(true), now);
        assert!(events.lock().unwrap().is_empty());

        // Active (ready stays true).
        state.handle_command_at(
            CaptureCommand::Start {
                device: None,
                epoch: 1,
            },
            now,
        );
        events.lock().unwrap().clear();

        state.handle_command_at(CaptureCommand::SetPttMode(false), now);
        state.handle_command_at(CaptureCommand::SetPttMode(true), now);
        state.handle_command_at(CaptureCommand::SetPttActive(true), now);
        state.handle_command_at(CaptureCommand::SetPttActive(false), now);
        assert!(
            !events
                .lock()
                .unwrap()
                .iter()
                .any(|ev| matches!(ev, AudioEvent::CaptureState { .. }))
        );
    }
}
