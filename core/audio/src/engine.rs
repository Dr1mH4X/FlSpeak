//! 音频引擎：采集与播放各占一条线程，cpal 回调只搬 `ArrayQueue`。

use std::collections::VecDeque;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

use crossbeam_channel::{Receiver, Sender, TrySendError, after, bounded, never, select_biased};

use crate::AudioError;
use crate::capture::{CapturePacket, CapturePipeline, VoicePacer};
use crate::convert::FormatConverter;
use crate::device::{CaptureStream, PauseOutcome, PlaybackStream, start_capture, start_playback};
use crate::format::{AudioFormat, OPUS_STEREO, VOICE_CODEC};
use crate::level::{LevelMeter, LevelReading, MeterClock, SharedMeter, TransmitMeter, rms};
use crate::playback::{LOOPBACK_CLIENT_ID, MIX_SAMPLES_PER_CHANNEL, PlaybackPipeline, VoiceFrame};
use crate::recovery::{RecoveryFailure, RecoveryState, StreamError, StreamErrorKind};

const CONTROL_CAPACITY: usize = 64;
const INCOMING_CAPACITY: usize = 256;
const CAPTURE_POLL_MS: u64 = 5;
const PLAYBACK_POLL_MS: u64 = 5;
/// 播放管线排空并推完静音后触发硬件流挂起的连续静默时长。
pub const PLAYBACK_SILENCE_SUSPEND: Duration = Duration::from_secs(3);
/// 电平归零后继续按 50Hz 推送零值的尾帧数（覆盖前端 24 格历史波形并留出合并余量），推平后彻底停表。
pub const METER_SILENCE_TAIL_TICKS: u8 = 30;
/// 禁听前若刚刚混入回环尾音，等待底层输出缓冲排空后再暂停的最大时长。
const PLAYBACK_DEAFEN_TAIL_DRAIN: Duration =
    Duration::from_millis(crate::device::PLAYBACK_QUEUE_MS);
/// 测试麦克风回环的舒适延迟：编码包在本地保留 200ms 后才送入播放解码。
pub const LOOPBACK_DELAY: Duration = Duration::from_millis(200);
#[cfg(target_os = "android")]
pub const PLAYBACK_TARGET_WATERMARK_MS: u64 = 40;
#[cfg(not(target_os = "android"))]
pub const PLAYBACK_TARGET_WATERMARK_MS: u64 = 25;

#[cfg(target_os = "android")]
const MAX_PLAYBACK_TICKS_PER_WAKE: usize = 4;
#[cfg(not(target_os = "android"))]
const MAX_PLAYBACK_TICKS_PER_WAKE: usize = 2;
const CATCHUP_PACING_MS: u64 = 2;

pub fn playback_watermark_samples(format: AudioFormat) -> usize {
    let frames =
        ((format.sample_rate_hz as u64 * PLAYBACK_TARGET_WATERMARK_MS) / 1000).max(1) as usize;
    frames * (format.channels as usize).max(1)
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum AudioStage {
    Capture,
    Playback,
    Codec,
}

#[derive(Debug, Clone)]
pub enum AudioEvent {
    /// 已编码的语音包，由 actor 串行调用 `Client::send_voice`。
    Outbound {
        codec: i32,
        data: Vec<u8>,
        produced_at: Instant,
    },
    /// 本端 VAD/PTT 是否在发送，低频。
    SelfSpeaking {
        speaking: bool,
    },
    /// 远端活跃说话人集合变化。
    Talkers {
        client_ids: Vec<i32>,
    },
    CaptureState {
        ready: bool,
    },
    /// 采集流打开了具体物理设备，或宿主在系统默认路由下自动切换了底层输入设备（`stable_key == None`）。
    CaptureDeviceChanged {
        stable_key: Option<String>,
    },
    PlaybackState {
        ready: bool,
    },
    /// 用户指定的设备在重连或断流时已不存在，已回退为系统默认设备。
    DeviceFallback {
        stage: AudioStage,
    },
    Error {
        stage: AudioStage,
        message: String,
    },
}

enum CaptureCommand {
    Start {
        device: Option<String>,
        epoch: u64,
    },
    Stop,
    SetDevice {
        device: Option<String>,
    },
    GetDevice(Sender<Option<String>>),
    SetMuted(bool),
    SetDeafened(bool),
    SetPttMode(bool),
    SetPttActive(bool),
    SetCodec(i32),
    SetCodecConfig {
        codec: i32,
        bitrate_bps: Option<i32>,
    },
    SetPacketLossPerc(u8),
    SetNoiseSuppression(bool),
    GetNoiseSuppression(Sender<bool>),
    SetMicGainDb(i32),
    GetMicGainDb(Sender<i32>),
    SetVad {
        threshold: f32,
        hangover_frames: usize,
    },
    GetVad(Sender<(f32, usize)>),
    SetLoopback(bool),
    GetLoopback(Sender<bool>),
    Rescope(u64),
    Shutdown,
}

enum PlaybackCommand {
    Start { device: Option<String>, epoch: u64 },
    Stop,
    SetDevice { device: Option<String> },
    GetDevice(Sender<Option<String>>),
    SetDeafened(bool),
    SetPrioritySpeakers(Vec<i32>),
    Rescope(u64),
    SyncMeter,
    Shutdown,
}

/// 接收侧处理器持有的句柄：只做 try_send，满了就丢包。
#[derive(Clone)]
pub struct IncomingVoiceSender {
    sender: Sender<VoiceFrame>,
}

impl IncomingVoiceSender {
    pub fn send(&self, frame: VoiceFrame) {
        let _ = self.sender.try_send(frame);
    }
}

type EventSink = Arc<dyn Fn(AudioEvent) + Send + Sync>;
type LevelSink = Arc<dyn Fn(LevelReading) + Send + Sync>;
type OpenCaptureFn = Box<dyn FnMut(Option<&str>) -> Result<CaptureStream, AudioError> + Send>;
type OpenPlaybackFn = Box<dyn FnMut(Option<&str>) -> Result<PlaybackStream, AudioError> + Send>;

/// 音频引擎句柄。Drop 时关闭两条线程并等待 cpal 流释放。
pub struct VoiceEngine {
    capture: Sender<CaptureCommand>,
    playback: Sender<PlaybackCommand>,
    incoming: IncomingVoiceSender,
    meter: Arc<SharedMeter>,
    capture_thread: Option<JoinHandle<()>>,
    playback_thread: Option<JoinHandle<()>>,
}

impl VoiceEngine {
    pub fn spawn(
        sink: impl Fn(AudioEvent) + Send + Sync + 'static,
        levels: impl Fn(LevelReading) + Send + Sync + 'static,
    ) -> Result<Self, AudioError> {
        let sink: EventSink = Arc::new(sink);
        let levels: LevelSink = Arc::new(levels);
        let meter = Arc::new(SharedMeter::default());
        let (capture, capture_rx) = bounded(CONTROL_CAPACITY);
        let (playback, playback_rx) = bounded(CONTROL_CAPACITY);
        let (incoming_tx, incoming_rx) = bounded(INCOMING_CAPACITY);
        let incoming = IncomingVoiceSender {
            sender: incoming_tx,
        };
        let meter_wake_queued = Arc::new(AtomicBool::new(false));

        let capture_thread = thread::Builder::new()
            .name("voice-capture".into())
            .spawn({
                let sink = Arc::clone(&sink);
                let meter = Arc::clone(&meter);
                let loopback = incoming.clone();
                let playback_wake = playback.clone();
                let meter_wake = Arc::clone(&meter_wake_queued);
                move || capture_loop(capture_rx, sink, meter, loopback, playback_wake, meter_wake)
            })
            .map_err(|err| {
                crate::log_error!(error = err.to_string(); "failed to spawn capture thread");
                AudioError::Engine(err.to_string())
            })?;
        let playback_thread = thread::Builder::new()
            .name("voice-playback".into())
            .spawn({
                let sink = Arc::clone(&sink);
                let meter = Arc::clone(&meter);
                move || {
                    playback_loop(
                        playback_rx,
                        incoming_rx,
                        sink,
                        levels,
                        meter,
                        meter_wake_queued,
                    )
                }
            })
            .map_err(|err| {
                crate::log_error!(error = err.to_string(); "failed to spawn playback thread");
                AudioError::Engine(err.to_string())
            })?;

        Ok(Self {
            capture,
            playback,
            incoming,
            meter,
            capture_thread: Some(capture_thread),
            playback_thread: Some(playback_thread),
        })
    }

    pub fn incoming_sender(&self) -> IncomingVoiceSender {
        self.incoming.clone()
    }

    /// 控制电平计算与发布开关：低占用休眠期间关闭，恢复前台后立即开启，
    /// 不影响语音采集、编解码、混音与播放。
    pub fn set_meter_active(&self, active: bool) {
        self.meter.set_active(active);
    }

    /// 由会话状态控制指标发布；指标不排入协议 actor 的音频事件队列。
    /// 代次变化时同步给正在运行的采集与播放流，旧代次的读数随之清零。
    pub fn set_meter_epoch(&self, epoch: Option<u64>) -> Result<(), AudioError> {
        if !self.meter.set_epoch(epoch) {
            return Ok(());
        }
        let next = epoch.unwrap_or(0);
        self.capture
            .try_send(CaptureCommand::Rescope(next))
            .map_err(send_error)?;
        self.playback
            .try_send(PlaybackCommand::Rescope(next))
            .map_err(send_error)
    }

    /// 测试麦克风回环：开启期间采集包不外发，经 200ms 延迟送入本地播放；
    /// 测试期间锁定人声编码并按自由发言拾音，关闭时恢复会话原有控制状态。
    pub fn set_loopback_test(&self, enabled: bool) -> Result<(), AudioError> {
        self.capture
            .try_send(CaptureCommand::SetLoopback(enabled))
            .map_err(send_error)
    }

    pub fn loopback_test(&self) -> Result<bool, AudioError> {
        let (tx, rx) = bounded(1);
        self.capture
            .try_send(CaptureCommand::GetLoopback(tx))
            .map_err(send_error)?;
        rx.recv()
            .map_err(|_| AudioError::Engine("audio thread has stopped".into()))
    }

    pub fn start_playback(&self, device: Option<String>) -> Result<(), AudioError> {
        self.playback
            .try_send(PlaybackCommand::Start {
                device,
                epoch: self.meter.epoch(),
            })
            .map_err(send_error)
    }

    pub fn stop_playback(&self) -> Result<(), AudioError> {
        self.playback
            .try_send(PlaybackCommand::Stop)
            .map_err(send_error)
    }

    pub fn start_capture(&self, device: Option<String>) -> Result<(), AudioError> {
        self.capture
            .try_send(CaptureCommand::Start {
                device,
                epoch: self.meter.epoch(),
            })
            .map_err(send_error)
    }

    pub fn stop_capture(&self) -> Result<(), AudioError> {
        self.meter.clear_mic();
        self.capture
            .try_send(CaptureCommand::Stop)
            .map_err(send_error)
    }

    pub fn stop(&self) -> Result<(), AudioError> {
        self.stop_capture()?;
        self.stop_playback()
    }

    pub fn set_input_device(&self, device: Option<String>) -> Result<(), AudioError> {
        self.capture
            .try_send(CaptureCommand::SetDevice { device })
            .map_err(send_error)
    }

    pub fn set_output_device(&self, device: Option<String>) -> Result<(), AudioError> {
        self.playback
            .try_send(PlaybackCommand::SetDevice { device })
            .map_err(send_error)
    }

    pub fn input_device(&self) -> Result<Option<String>, AudioError> {
        let (tx, rx) = bounded(1);
        self.capture
            .try_send(CaptureCommand::GetDevice(tx))
            .map_err(send_error)?;
        rx.recv()
            .map_err(|_| AudioError::Engine("audio thread has stopped".into()))
    }

    pub fn output_device(&self) -> Result<Option<String>, AudioError> {
        let (tx, rx) = bounded(1);
        self.playback
            .try_send(PlaybackCommand::GetDevice(tx))
            .map_err(send_error)?;
        rx.recv()
            .map_err(|_| AudioError::Engine("audio thread has stopped".into()))
    }

    pub fn set_muted(&self, muted: bool) -> Result<(), AudioError> {
        self.capture
            .try_send(CaptureCommand::SetMuted(muted))
            .map_err(send_error)
    }

    pub fn set_ptt_mode(&self, enabled: bool) -> Result<(), AudioError> {
        self.capture
            .try_send(CaptureCommand::SetPttMode(enabled))
            .map_err(send_error)
    }

    pub fn set_ptt_active(&self, active: bool) -> Result<(), AudioError> {
        self.capture
            .try_send(CaptureCommand::SetPttActive(active))
            .map_err(send_error)
    }

    pub fn set_channel_codec(&self, codec: i32) -> Result<(), AudioError> {
        self.capture
            .try_send(CaptureCommand::SetCodec(codec))
            .map_err(send_error)
    }

    pub fn set_channel_codec_config(
        &self,
        codec: i32,
        codec_quality: Option<i32>,
    ) -> Result<(), AudioError> {
        let bitrate_bps = crate::format::channel_target_bitrate_bps(codec, codec_quality);
        self.capture
            .try_send(CaptureCommand::SetCodecConfig { codec, bitrate_bps })
            .map_err(send_error)
    }

    pub fn set_packet_loss_perc(&self, perc: u8) -> Result<(), AudioError> {
        self.capture
            .try_send(CaptureCommand::SetPacketLossPerc(perc.min(100)))
            .map_err(send_error)
    }

    pub fn set_priority_speakers(&self, client_ids: Vec<i32>) -> Result<(), AudioError> {
        self.playback
            .try_send(PlaybackCommand::SetPrioritySpeakers(client_ids))
            .map_err(send_error)
    }

    pub fn set_noise_suppression(&self, enabled: bool) -> Result<(), AudioError> {
        self.capture
            .try_send(CaptureCommand::SetNoiseSuppression(enabled))
            .map_err(send_error)
    }

    pub fn noise_suppression(&self) -> Result<bool, AudioError> {
        let (tx, rx) = bounded(1);
        self.capture
            .try_send(CaptureCommand::GetNoiseSuppression(tx))
            .map_err(send_error)?;
        rx.recv()
            .map_err(|_| AudioError::Engine("audio thread has stopped".into()))
    }

    pub fn set_mic_gain_db(&self, gain_db: i32) -> Result<(), AudioError> {
        self.capture
            .try_send(CaptureCommand::SetMicGainDb(gain_db))
            .map_err(send_error)
    }

    pub fn mic_gain_db(&self) -> Result<i32, AudioError> {
        let (tx, rx) = bounded(1);
        self.capture
            .try_send(CaptureCommand::GetMicGainDb(tx))
            .map_err(send_error)?;
        rx.recv()
            .map_err(|_| AudioError::Engine("audio thread has stopped".into()))
    }

    pub fn set_vad_config(&self, threshold: f32, hangover_frames: usize) -> Result<(), AudioError> {
        self.capture
            .try_send(CaptureCommand::SetVad {
                threshold,
                hangover_frames,
            })
            .map_err(send_error)
    }

    pub fn vad_config(&self) -> Result<(f32, usize), AudioError> {
        let (tx, rx) = bounded(1);
        self.capture
            .try_send(CaptureCommand::GetVad(tx))
            .map_err(send_error)?;
        rx.recv()
            .map_err(|_| AudioError::Engine("audio thread has stopped".into()))
    }

    pub fn set_deafened(&self, deafened: bool) -> Result<(), AudioError> {
        self.capture
            .try_send(CaptureCommand::SetDeafened(deafened))
            .map_err(send_error)?;
        self.playback
            .try_send(PlaybackCommand::SetDeafened(deafened))
            .map_err(send_error)
    }
}

impl Drop for VoiceEngine {
    fn drop(&mut self) {
        let _ = self.capture.try_send(CaptureCommand::Shutdown);
        let _ = self.playback.try_send(PlaybackCommand::Shutdown);
        if let Some(thread) = self.capture_thread.take() {
            let _ = thread.join();
        }
        if let Some(thread) = self.playback_thread.take() {
            let _ = thread.join();
        }
    }
}

fn send_error<T>(err: TrySendError<T>) -> AudioError {
    match err {
        TrySendError::Full(_) => AudioError::Engine("audio command queue is full".into()),
        TrySendError::Disconnected(_) => AudioError::Engine("audio thread has stopped".into()),
    }
}

/// 会话下发的采集控制状态；测试麦克风期间只记录不生效，退出测试时原样恢复。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct CaptureControls {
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
struct LoopbackDelay {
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

    fn next_due(&self) -> Option<Instant> {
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

struct CaptureLoopState {
    pipeline: CapturePipeline,
    stream: Option<CaptureStream>,
    suspended: bool,
    raw: Vec<f32>,
    device: Option<String>,
    want_active: bool,
    recovery: RecoveryState,
    speaking: bool,
    capture_epoch: u64,
    pacer: VoicePacer,
    mic_meter: TransmitMeter,
    controls: CaptureControls,
    loopback: Option<LoopbackDelay>,
    loopback_playback: IncomingVoiceSender,
    sink: EventSink,
    meter: Arc<SharedMeter>,
    playback_wake: Sender<PlaybackCommand>,
    playback_wake_queued: Arc<AtomicBool>,
    last_mic_nonzero: bool,
    open_capture: OpenCaptureFn,
}

impl CaptureLoopState {
    fn new(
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
            recovery: RecoveryState::default(),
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
            last_mic_nonzero: false,
            open_capture,
        }
    }

    fn is_ready(&self) -> bool {
        self.stream.is_some() || self.suspended
    }

    fn should_suspend(&self) -> bool {
        self.want_active
            && self.loopback.is_none()
            && (self.controls.muted || self.controls.deafened)
    }

    fn clear_mic_meter(&mut self) {
        let was_nonzero = self.last_mic_nonzero;
        self.mic_meter.silence();
        self.meter.clear_mic();
        self.last_mic_nonzero = false;
        if was_nonzero && self.meter.is_active() {
            self.notify_playback_meter();
        }
    }

    fn notify_playback_meter(&self) {
        if !self.playback_wake_queued.swap(true, Ordering::AcqRel)
            && self
                .playback_wake
                .try_send(PlaybackCommand::SyncMeter)
                .is_err()
        {
            self.playback_wake_queued.store(false, Ordering::Release);
        }
    }

    fn suspend_stream(&mut self, now: Instant) {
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
                self.pacer.reset();
                self.clear_mic_meter();
            }
            Err(error) => {
                self.handle_stream_error(error, now);
            }
        }
    }

    fn resume_stream(&mut self, now: Instant) {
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
            self.open_stream(now);
        }
    }

    fn sync_suspension(&mut self, now: Instant) {
        if self.should_suspend() {
            self.suspend_stream(now);
        } else if self.want_active && self.suspended {
            self.resume_stream(now);
        }
    }

    fn drain_stream(&mut self) -> Option<StreamError> {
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

    fn sync_self_speaking(&mut self) {
        let now_speaking = self.pipeline.is_speaking();
        if now_speaking != self.speaking {
            self.speaking = now_speaking;
            (self.sink)(AudioEvent::SelfSpeaking {
                speaking: now_speaking,
            });
        }
    }

    fn meter_outbound(&mut self, is_eos: bool, now: Instant) {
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
    fn dispatch_packet(&mut self, packet: CapturePacket, now: Instant) {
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

    fn flush_pending_packets(&mut self, now: Instant) {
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

    fn report_codec_error(&self, err: AudioError) {
        (self.sink)(AudioEvent::Error {
            stage: AudioStage::Codec,
            message: err.to_string(),
        });
    }

    fn release_loopback(&mut self, now: Instant) {
        if let Some(loopback) = &mut self.loopback {
            loopback.release_due(now, &self.loopback_playback);
        }
    }

    fn close_loopback(&mut self, now: Instant) {
        if let Some(loopback) = &mut self.loopback {
            loopback.close(now, &self.loopback_playback);
        }
    }

    /// 进入回环：先按会话原状态收尾正在外发的发言段（淡出尾帧与 EOS 仍交给 actor），
    /// 再锁定人声编码（音乐编码会旁路降噪）并按自由发言、未静音的状态拾音。
    fn enter_loopback(&mut self, now: Instant) {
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
    fn exit_loopback(&mut self, now: Instant) {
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
        self.pipeline.set_ptt_mode(controls.ptt_mode);
        self.pipeline.set_ptt_active(controls.ptt_active);
        self.pipeline.set_deafened(controls.deafened);
        self.pipeline.set_muted(controls.muted);
        self.mic_meter.silence();
        self.pacer.reset();
        self.sync_self_speaking();
    }

    fn handle_command(&mut self, command: CaptureCommand) -> bool {
        self.handle_command_at(command, Instant::now())
    }

    fn handle_command_at(&mut self, command: CaptureCommand, now: Instant) -> bool {
        match command {
            CaptureCommand::Shutdown => return false,
            CaptureCommand::Start { device, epoch } => {
                self.capture_epoch = epoch;
                self.clear_mic_meter();
                self.want_active = true;
                self.suspended = false;
                self.device = device;
                self.recovery.reset();
                self.open_stream(now);
                self.speaking = false;
                self.pacer.reset();
                self.sync_suspension(now);
            }
            CaptureCommand::Stop => {
                self.capture_epoch = 0;
                self.clear_mic_meter();
                self.want_active = false;
                self.suspended = false;
                self.recovery.reset();
                drop(self.stream.take());
                self.pipeline.end();
                self.flush_pending_packets(now);
                self.close_loopback(now);
                (self.sink)(AudioEvent::CaptureState { ready: false });
            }
            CaptureCommand::SetDevice { device } => {
                self.clear_mic_meter();
                self.device = device;
                if self.want_active {
                    self.suspended = false;
                    self.pipeline.end();
                    self.flush_pending_packets(now);
                    self.recovery.reset();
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
                (self.sink)(AudioEvent::CaptureState {
                    ready: self.is_ready(),
                });
            }
            CaptureCommand::SetPttActive(next) => {
                self.controls.ptt_active = next;
                if self.loopback.is_none() {
                    if !next
                        && !self.suspended
                        && self.pipeline.is_capturing()
                        && let Some(error) = self.drain_stream()
                    {
                        self.handle_stream_error(error, now);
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
                (self.sink)(AudioEvent::CaptureState {
                    ready: self.is_ready(),
                });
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
            CaptureCommand::Rescope(epoch) => {
                if self.want_active {
                    self.capture_epoch = epoch;
                }
                self.clear_mic_meter();
            }
        }
        true
    }

    fn open_stream(&mut self, now: Instant) {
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
            Some(next) => {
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
            None => {
                self.pipeline.end();
                self.clear_mic_meter();
                (self.sink)(AudioEvent::CaptureState { ready: false });
            }
        }
    }

    fn handle_stream_error(&mut self, error: StreamError, now: Instant) {
        let is_device_changed = error.kind == StreamErrorKind::DeviceChanged;
        let action = classify_active_stream_error(AudioStage::Capture, error);
        match action {
            ActiveErrorAction::Keep => {
                if is_device_changed && self.device.is_none() {
                    (self.sink)(AudioEvent::CaptureDeviceChanged { stable_key: None });
                }
            }
            ActiveErrorAction::FailPermanent(message) => {
                self.suspended = false;
                drop(self.stream.take());
                self.pipeline.end();
                self.flush_pending_packets(now);
                self.clear_mic_meter();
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
                    self.recovery.reset();
                    self.open_stream(now);
                    self.sync_suspension(now);
                }
            }
        }
    }

    fn step(&mut self, now: Instant) {
        if self.want_active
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

fn next_capture_wait(state: &CaptureLoopState, now: Instant) -> Option<Duration> {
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

fn capture_loop(
    commands: Receiver<CaptureCommand>,
    sink: EventSink,
    meter: Arc<SharedMeter>,
    loopback_playback: IncomingVoiceSender,
    playback_wake: Sender<PlaybackCommand>,
    playback_wake_queued: Arc<AtomicBool>,
) {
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
    );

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

struct PlaybackLoopState {
    pipeline: PlaybackPipeline,
    stream: Option<PlaybackStream>,
    suspended: bool,
    silence_since: Option<Instant>,
    last_audible_at: Option<Instant>,
    converter: Option<FormatConverter>,
    converted: Vec<f32>,
    device: Option<String>,
    want_active: bool,
    recovery: RecoveryState,
    sink: EventSink,
    levels: LevelSink,
    meter: Arc<SharedMeter>,
    meter_wake_queued: Arc<AtomicBool>,
    meter_sync_pending: bool,
    meter_tail_ticks: u8,
    received_meter: LevelMeter,
    received_clock: MeterClock,
    last_received_level: f32,
    playback_epoch: u64,
    priority_speakers: Vec<i32>,
    last_talkers: Vec<i32>,
    next_poll: Instant,
    open_playback: OpenPlaybackFn,
}

impl PlaybackLoopState {
    fn new(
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
            recovery: RecoveryState::default(),
            sink,
            levels,
            meter,
            meter_wake_queued,
            meter_sync_pending: false,
            meter_tail_ticks: 0,
            received_meter: LevelMeter::default(),
            received_clock: MeterClock::default(),
            last_received_level: 0.0,
            playback_epoch: 0,
            priority_speakers: Vec::new(),
            last_talkers: Vec::new(),
            next_poll: now,
            open_playback,
        }
    }

    fn needs_meter_timer(&self) -> bool {
        self.meter.is_active()
            && self.meter.epoch() != 0
            && (self.meter_sync_pending || self.meter_tail_ticks > 0)
    }

    fn handle_command(&mut self, command: PlaybackCommand, now: Instant) -> bool {
        match command {
            PlaybackCommand::Shutdown => return false,
            PlaybackCommand::Start { device, epoch } => {
                self.playback_epoch = epoch;
                self.last_received_level = self.received_meter.silence();
                self.received_clock = MeterClock::default();
                self.pipeline.restart();
                self.want_active = true;
                self.suspended = false;
                self.silence_since = None;
                self.last_audible_at = None;
                self.last_talkers.clear();
                self.device = device;
                self.recovery.reset();
                self.open_stream(now);
                self.next_poll = now;
                if self.meter.is_active() && self.meter.epoch() != 0 {
                    self.meter_sync_pending = true;
                }
                if self.stream.is_some()
                    && self.pipeline.is_deafened()
                    && !self.pipeline.has_loopback()
                {
                    self.suspend_playback(now);
                }
            }
            PlaybackCommand::Stop => {
                self.playback_epoch = 0;
                self.last_received_level = self.received_meter.silence();
                self.want_active = false;
                self.suspended = false;
                self.silence_since = None;
                self.last_audible_at = None;
                self.meter_sync_pending = false;
                self.meter_tail_ticks = 0;
                self.last_talkers.clear();
                self.recovery.reset();
                drop(self.stream.take());
                self.converter = None;
                self.pipeline = PlaybackPipeline::new();
                self.pipeline
                    .set_priority_speakers(self.priority_speakers.iter().copied());
                (self.sink)(AudioEvent::PlaybackState { ready: false });
            }
            PlaybackCommand::SetDevice { device } => {
                self.last_received_level = self.received_meter.silence();
                self.device = device;
                if self.want_active {
                    self.suspended = false;
                    self.silence_since = None;
                    self.last_audible_at = None;
                    self.recovery.reset();
                    self.open_stream(now);
                    self.next_poll = now;
                    if self.stream.is_some()
                        && self.pipeline.is_deafened()
                        && !self.pipeline.has_loopback()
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
                    self.last_audible_at = None;
                    if had_level && self.meter.is_active() && self.meter.epoch() != 0 {
                        self.meter_sync_pending = true;
                    }
                    if self.want_active && self.stream.is_some() && !self.suspended {
                        self.suspend_playback(now);
                    }
                }
            }
            PlaybackCommand::SetPrioritySpeakers(client_ids) => {
                self.priority_speakers = client_ids;
                self.pipeline
                    .set_priority_speakers(self.priority_speakers.iter().copied());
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

    fn open_stream(&mut self, now: Instant) {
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
            Some(next) => {
                self.converter = Some(FormatConverter::new(OPUS_STEREO, next.format));
                self.stream = Some(next);
                self.next_poll = now;
                (self.sink)(AudioEvent::PlaybackState { ready: true });
            }
            None => {
                self.converter = None;
                (self.sink)(AudioEvent::PlaybackState { ready: false });
            }
        }
    }

    fn suspend_playback(&mut self, now: Instant) {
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
            }
            Err(error) => {
                self.handle_stream_error(error, now);
            }
        }
    }

    fn resume_playback(&mut self, now: Instant) {
        if !self.want_active || !self.suspended {
            return;
        }
        self.suspended = false;
        self.silence_since = None;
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
            self.open_stream(now);
            if self.stream.is_some() {
                self.poll_playback(now);
                self.next_poll = now + Duration::from_millis(PLAYBACK_POLL_MS);
            }
        }
    }

    fn maybe_suspend_playback(&mut self, now: Instant) {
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

    fn publish_levels(&mut self, now: Instant) {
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

    fn poll_playback(&mut self, now: Instant) -> usize {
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

    fn step(&mut self, now: Instant) {
        if self.want_active
            && !self.suspended
            && self.stream.is_none()
            && self.recovery.due_for_retry(now)
        {
            self.open_stream(now);
            if self.stream.is_some() && self.pipeline.is_deafened() && !self.pipeline.has_loopback()
            {
                self.suspend_playback(now);
            }
        }

        if self.want_active && self.suspended && !self.pipeline.is_idle() {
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

    fn drain_incoming(&mut self, incoming: &Receiver<VoiceFrame>, now: Instant) {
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

    fn handle_stream_error(&mut self, error: StreamError, now: Instant) {
        let action = classify_active_stream_error(AudioStage::Playback, error);
        match action {
            ActiveErrorAction::Keep => {}
            ActiveErrorAction::FailPermanent(message) => {
                self.suspended = false;
                self.silence_since = None;
                self.last_audible_at = None;
                drop(self.stream.take());
                self.converter = None;
                self.last_received_level = self.received_meter.silence();
                self.recovery.on_open_failed(now, false);
                (self.sink)(AudioEvent::PlaybackState { ready: false });
                (self.sink)(AudioEvent::Error {
                    stage: AudioStage::Playback,
                    message,
                });
            }
            ActiveErrorAction::Rebuild => {
                self.suspended = false;
                self.silence_since = None;
                self.last_audible_at = None;
                drop(self.stream.take());
                self.converter = None;
                self.last_received_level = self.received_meter.silence();
                (self.sink)(AudioEvent::PlaybackState { ready: false });
                if self.want_active {
                    self.recovery.reset();
                    self.open_stream(now);
                    if self.stream.is_some()
                        && self.pipeline.is_deafened()
                        && !self.pipeline.has_loopback()
                    {
                        self.suspend_playback(now);
                    }
                }
            }
        }
    }
}

fn next_playback_wait(state: &PlaybackLoopState, now: Instant) -> Option<Duration> {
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

fn playback_loop(
    commands: Receiver<PlaybackCommand>,
    incoming: Receiver<VoiceFrame>,
    sink: EventSink,
    levels: LevelSink,
    meter: Arc<SharedMeter>,
    meter_wake_queued: Arc<AtomicBool>,
) {
    let mut state = PlaybackLoopState::new(
        sink,
        levels,
        meter,
        meter_wake_queued,
        Instant::now(),
        Box::new(start_playback),
    );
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

enum ActiveErrorAction {
    Keep,
    Rebuild,
    FailPermanent(String),
}

fn classify_active_stream_error(stage: AudioStage, error: StreamError) -> ActiveErrorAction {
    match error.kind {
        StreamErrorKind::DeviceChanged => {
            match stage {
                AudioStage::Capture => {
                    crate::log_info!("capture stream automatically rerouted by host");
                }
                AudioStage::Playback => {
                    crate::log_info!("playback stream automatically rerouted by host");
                }
                AudioStage::Codec => {}
            }
            ActiveErrorAction::Keep
        }
        StreamErrorKind::NonFatal => ActiveErrorAction::Keep,
        StreamErrorKind::PermissionDenied => {
            crate::log_warn!(
                stage = stage_label(stage);
                "audio stream permission denied, not retrying"
            );
            ActiveErrorAction::FailPermanent(error.message)
        }
        StreamErrorKind::Disconnected | StreamErrorKind::Other => {
            match stage {
                AudioStage::Capture => {
                    crate::log_warn!("capture stream disconnected, scheduling rebuild");
                }
                AudioStage::Playback => {
                    crate::log_warn!("playback stream disconnected, scheduling rebuild");
                }
                AudioStage::Codec => {}
            }
            ActiveErrorAction::Rebuild
        }
    }
}

fn attempt_open_stream<S, F>(
    device: &mut Option<String>,
    stage: AudioStage,
    recovery: &mut RecoveryState,
    sink: &EventSink,
    now: Instant,
    mut open: F,
) -> Option<S>
where
    F: FnMut(Option<&str>) -> Result<S, AudioError>,
{
    let first = open(device.as_deref());
    let result = match first {
        Err(AudioError::DeviceNotFound(_)) if device.is_some() => {
            *device = None;
            crate::log_info!(
                stage = stage_label(stage);
                "selected device missing, falling back to default device"
            );
            sink(AudioEvent::DeviceFallback { stage });
            open(None)
        }
        other => other,
    };
    match result {
        Ok(stream) => {
            recovery.on_open_succeeded();
            crate::log_info!(
                stage = stage_label(stage),
                default_device = device.is_none();
                "audio stream opened"
            );
            Some(stream)
        }
        Err(err) => {
            let retryable = !matches!(err, AudioError::PermissionDenied(_));
            if !retryable {
                crate::log_warn!(
                    stage = stage_label(stage),
                    error = err.to_string();
                    "audio device permission denied"
                );
            }
            match recovery.on_open_failed(now, retryable) {
                RecoveryFailure::Scheduled { attempt, .. } => {
                    crate::log_warn!(
                        stage = stage_label(stage),
                        attempt = attempt,
                        error = err.to_string();
                        "failed to open audio stream, retry scheduled with backoff"
                    );
                }
                RecoveryFailure::Exhausted => {
                    crate::log_warn!(
                        stage = stage_label(stage),
                        retryable = retryable,
                        error = err.to_string();
                        "failed to open audio stream, giving up"
                    );
                    sink(AudioEvent::Error {
                        stage,
                        message: err.to_string(),
                    });
                }
            }
            None
        }
    }
}

fn stage_label(stage: AudioStage) -> &'static str {
    match stage {
        AudioStage::Capture => "capture",
        AudioStage::Playback => "playback",
        AudioStage::Codec => "codec",
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn passthrough_pipeline() -> CapturePipeline {
        let mut pipeline = CapturePipeline::new(VOICE_CODEC).unwrap();
        pipeline.set_noise_suppression(false);
        pipeline
    }

    #[test]
    fn level_reporting_does_not_wait_for_the_control_event_consumer() {
        let (control, pending) = bounded(1);
        control
            .try_send(AudioEvent::SelfSpeaking { speaking: false })
            .unwrap();
        let (levels, readings) = crossbeam_channel::unbounded();
        let engine = VoiceEngine::spawn(
            move |event| {
                let _ = control.try_send(event);
            },
            move |reading| {
                let _ = levels.send((reading.mic, reading.received));
            },
        )
        .unwrap();
        engine.set_meter_epoch(Some(1)).unwrap();

        // 控制事件始终未被消费；未启动任何输入或输出设备。
        assert_eq!(
            readings.recv_timeout(Duration::from_secs(2)),
            Ok((0.0, 0.0))
        );
        assert!(matches!(
            pending.try_recv(),
            Ok(AudioEvent::SelfSpeaking { speaking: false })
        ));
    }

    #[test]
    fn active_stream_error_classification_keeps_reroute_and_xruns() {
        assert!(matches!(
            classify_active_stream_error(
                AudioStage::Playback,
                StreamError {
                    kind: StreamErrorKind::DeviceChanged,
                    message: "rerouted".into(),
                }
            ),
            ActiveErrorAction::Keep
        ));
        assert!(matches!(
            classify_active_stream_error(
                AudioStage::Capture,
                StreamError {
                    kind: StreamErrorKind::NonFatal,
                    message: "xrun".into(),
                }
            ),
            ActiveErrorAction::Keep
        ));
        assert!(matches!(
            classify_active_stream_error(
                AudioStage::Playback,
                StreamError {
                    kind: StreamErrorKind::Disconnected,
                    message: "disconnected".into(),
                }
            ),
            ActiveErrorAction::Rebuild
        ));
        assert!(matches!(
            classify_active_stream_error(
                AudioStage::Capture,
                StreamError {
                    kind: StreamErrorKind::PermissionDenied,
                    message: "denied".into(),
                }
            ),
            ActiveErrorAction::FailPermanent(_)
        ));
    }

    #[test]
    fn open_stream_falls_back_from_missing_device_and_retries_before_emitting_error() {
        let events = Arc::new(std::sync::Mutex::new(Vec::<AudioEvent>::new()));
        let sink: EventSink = {
            let events = Arc::clone(&events);
            Arc::new(move |event| events.lock().unwrap().push(event))
        };

        let mut device = Some("aaudio:99".to_string());
        let mut recovery = RecoveryState::default();
        let t0 = Instant::now();
        let opened = attempt_open_stream(
            &mut device,
            AudioStage::Playback,
            &mut recovery,
            &sink,
            t0,
            |dev| match dev {
                Some(id) => Err(AudioError::DeviceNotFound(id.to_string())),
                None => Ok(42),
            },
        );
        assert_eq!(opened, Some(42));
        assert_eq!(device, None);
        assert_eq!(recovery, RecoveryState::Active);
        {
            let recorded = events.lock().unwrap();
            assert_eq!(recorded.len(), 1);
            assert!(matches!(
                recorded[0],
                AudioEvent::DeviceFallback {
                    stage: AudioStage::Playback
                }
            ));
        }

        // 瞬态失败在重试耗尽前不发 Error，耗尽后仅发一次。
        events.lock().unwrap().clear();
        recovery.reset();
        for attempt in 0..=crate::recovery::RECOVERY_BACKOFF.len() {
            let result: Option<i32> = attempt_open_stream(
                &mut device,
                AudioStage::Playback,
                &mut recovery,
                &sink,
                t0,
                |_| Err(AudioError::Device("busy".into())),
            );
            assert_eq!(result, None);
            let error_count = events
                .lock()
                .unwrap()
                .iter()
                .filter(|ev| matches!(ev, AudioEvent::Error { .. }))
                .count();
            if attempt < crate::recovery::RECOVERY_BACKOFF.len() {
                assert_eq!(error_count, 0);
            } else {
                assert_eq!(error_count, 1);
            }
        }

        // 权限拒绝立即失败，不排入重试。
        events.lock().unwrap().clear();
        recovery.reset();
        let result: Option<i32> = attempt_open_stream(
            &mut device,
            AudioStage::Capture,
            &mut recovery,
            &sink,
            t0,
            |_| Err(AudioError::PermissionDenied("denied".into())),
        );
        assert_eq!(result, None);
        assert_eq!(recovery, RecoveryState::Failed);
        assert_eq!(events.lock().unwrap().len(), 1);
        assert!(matches!(
            events.lock().unwrap()[0],
            AudioEvent::Error {
                stage: AudioStage::Capture,
                ..
            }
        ));
    }

    fn capture_state_with_pipeline(pipeline: CapturePipeline) -> CaptureLoopState {
        let (sender, _) = bounded(INCOMING_CAPACITY);
        let (playback_wake, _) = bounded(CONTROL_CAPACITY);
        let mut state = CaptureLoopState::new(
            pipeline,
            Arc::new(|_| {}),
            Arc::new(SharedMeter::default()),
            IncomingVoiceSender { sender },
            playback_wake,
            Arc::new(AtomicBool::new(false)),
            Box::new(|_| Err(AudioError::Device("unused in unit test".into()))),
        );
        state.capture_epoch = 1;
        state
    }

    #[test]
    fn transmit_level_follows_outbound_packets_and_ignores_input_without_packets() {
        let mut state = capture_state_with_pipeline(passthrough_pipeline());
        state.pipeline.begin();
        state.pipeline.set_ptt_mode(true);
        state.pipeline.set_ptt_active(true);

        let samples: Vec<f32> = (0..crate::format::FRAME_SAMPLES_PER_CHANNEL)
            .map(|index| (index as f32 * 0.05).sin() * 0.5)
            .collect();
        state
            .pipeline
            .push_capture(&samples, crate::format::OPUS_MONO);
        let packet = state
            .pipeline
            .take_packet()
            .unwrap()
            .expect("PTT should encode a packet");
        assert!(!packet.data.is_empty());
        assert_eq!(state.mic_meter.level(), 0.0);

        state.meter_outbound(false, Instant::now());
        assert!(state.mic_meter.level() > 0.0);

        // 松开 PTT 后仍持续采到同样的原始输入；没有包就没有电平。
        state.pipeline.set_ptt_active(false);
        while let Some(packet) = state.pipeline.take_packet().unwrap() {
            state.meter_outbound(packet.data.is_empty(), Instant::now());
        }
        assert_eq!(state.mic_meter.level(), 0.0);

        state
            .pipeline
            .push_capture(&samples, crate::format::OPUS_MONO);
        assert!(state.pipeline.take_packet().unwrap().is_none());
        assert_eq!(state.mic_meter.tick(Instant::now()), 0.0);
    }

    type RecordedEvents = Arc<std::sync::Mutex<Vec<AudioEvent>>>;

    fn loopback_state() -> (CaptureLoopState, Receiver<VoiceFrame>, RecordedEvents) {
        let events: RecordedEvents = Arc::new(std::sync::Mutex::new(Vec::new()));
        let sink: EventSink = {
            let events = Arc::clone(&events);
            Arc::new(move |event| events.lock().unwrap().push(event))
        };
        let (sender, incoming) = bounded(INCOMING_CAPACITY);
        let (playback_wake, _) = bounded(CONTROL_CAPACITY);
        let mut state = CaptureLoopState::new(
            passthrough_pipeline(),
            sink,
            Arc::new(SharedMeter::default()),
            IncomingVoiceSender { sender },
            playback_wake,
            Arc::new(AtomicBool::new(false)),
            Box::new(|_| Err(AudioError::Device("unused in unit test".into()))),
        );
        state.capture_epoch = 1;
        state.pipeline.begin();
        (state, incoming, events)
    }

    /// 连续相位的类人声谐波帧（20ms 单声道）。
    fn speech_frame(index: usize, amplitude: f32) -> Vec<f32> {
        let frame = crate::format::FRAME_SAMPLES_PER_CHANNEL;
        (0..frame)
            .map(|i| {
                let t = (index * frame + i) as f32 / 48_000.0;
                let tau = 2.0 * std::f32::consts::PI;
                ((tau * 180.0 * t).sin()
                    + 0.55 * (tau * 360.0 * t).sin()
                    + 0.3 * (tau * 540.0 * t).sin())
                    * amplitude
            })
            .collect()
    }

    fn broadband_noise(seed: &mut u32, amplitude: f32) -> Vec<f32> {
        (0..crate::format::FRAME_SAMPLES_PER_CHANNEL)
            .map(|_| {
                *seed ^= *seed << 13;
                *seed ^= *seed >> 17;
                *seed ^= *seed << 5;
                ((*seed as i16) as f32 / 32768.0) * amplitude
            })
            .collect()
    }

    /// 模拟采集线程的一次推进：喂入一帧并把产出的包交给分发；返回非 EOS 包的编码前 RMS。
    fn pump(state: &mut CaptureLoopState, samples: &[f32], now: Instant) -> Vec<f32> {
        state
            .pipeline
            .push_capture(samples, crate::format::OPUS_MONO);
        let mut levels = Vec::new();
        while state.pipeline.has_ready_frame() {
            if let Some(packet) = state.pipeline.take_packet().unwrap() {
                let is_eos = packet.data.is_empty();
                state.dispatch_packet(packet, now);
                if !is_eos {
                    levels.push(rms(state.pipeline.last_encoded_pcm()));
                }
            }
        }
        levels
    }

    fn drain_loopback_frames(incoming: &Receiver<VoiceFrame>) -> Vec<VoiceFrame> {
        std::iter::from_fn(|| incoming.try_recv().ok()).collect()
    }

    fn outbound_count(events: &RecordedEvents) -> usize {
        events
            .lock()
            .unwrap()
            .iter()
            .filter(|event| matches!(event, AudioEvent::Outbound { .. }))
            .count()
    }

    #[test]
    fn loopback_test_decodes_after_200ms_without_outbound_or_talkers() {
        let (mut state, incoming, events) = loopback_state();
        // 会话处于音乐编码、按住说话、开关麦克风静音与开关扬声器静音。
        state.handle_command(CaptureCommand::SetCodec(crate::format::MUSIC_CODEC));
        state.handle_command(CaptureCommand::SetPttMode(true));
        state.handle_command(CaptureCommand::SetMuted(true));
        state.handle_command(CaptureCommand::SetDeafened(true));
        state.handle_command(CaptureCommand::SetLoopback(true));
        assert_eq!(state.pipeline.codec(), VOICE_CODEC);
        assert!(state.pipeline.is_capturing());

        let t0 = Instant::now();
        let mut produced = 0;
        for index in 0..12 {
            let now = t0 + Duration::from_millis(20 * index as u64);
            produced += pump(&mut state, &speech_frame(index, 0.5), now).len();
        }
        assert!(
            produced >= 10,
            "free-talk VAD should pass speech, got {produced}"
        );
        assert!(state.mic_meter.level() > 0.0);
        assert_eq!(outbound_count(&events), 0);

        state.release_loopback(t0 + LOOPBACK_DELAY - Duration::from_millis(1));
        assert!(drain_loopback_frames(&incoming).is_empty());

        state.release_loopback(t0 + LOOPBACK_DELAY + Duration::from_millis(20 * 12));
        let frames = drain_loopback_frames(&incoming);
        assert_eq!(frames.len(), produced);
        for (expected_seq, frame) in frames.iter().enumerate() {
            assert_eq!(frame.client_id, LOOPBACK_CLIENT_ID);
            assert_eq!(frame.codec, VOICE_CODEC);
            assert_eq!(frame.seq, expected_seq as u16);
            assert!(frame.received_at >= t0 + LOOPBACK_DELAY);
        }

        // 扬声器静音时远端语音被丢弃，回环流仍解码出声，且不进入说话人集合与接收电平。
        let mut playback = PlaybackPipeline::new();
        playback.set_deafened(true);
        let first_due = frames[0].received_at;
        for frame in frames {
            let at = frame.received_at;
            playback.push_incoming(frame, at);
        }
        let remote = VoiceFrame {
            client_id: 7,
            codec: VOICE_CODEC,
            seq: 0,
            received_at: first_due,
            is_end_of_stream: false,
            data: vec![0xF8, 0xFF, 0xFE],
        };
        playback.push_incoming(remote, first_due);
        let mut audible = false;
        for step in 0..40 {
            let tick = playback.tick(
                first_due + Duration::from_millis(10 * step),
                MIX_SAMPLES_PER_CHANNEL,
            );
            assert!(tick.talkers.is_empty());
            assert_eq!(tick.remote_rms, 0.0);
            audible |= tick.samples.iter().any(|sample| sample.abs() > 0.001);
        }
        assert!(audible, "loopback stream should be decoded and mixed");
        assert_eq!(outbound_count(&events), 0);
    }

    #[test]
    fn entering_loopback_finishes_outbound_talkspurt_with_tail_and_single_eos() {
        let (mut state, incoming, events) = loopback_state();
        let t0 = Instant::now();
        for index in 0..4 {
            pump(&mut state, &speech_frame(index, 0.5), t0);
        }
        assert!(state.pipeline.is_speaking());
        let before = outbound_count(&events);
        assert!(before > 0);

        state.handle_command(CaptureCommand::SetLoopback(true));
        let recorded = events.lock().unwrap();
        let tail: Vec<&AudioEvent> = recorded[..]
            .iter()
            .filter(|event| matches!(event, AudioEvent::Outbound { .. }))
            .skip(before)
            .collect();
        assert!(matches!(
            tail.last(),
            Some(AudioEvent::Outbound { data, .. }) if data.is_empty()
        ));
        assert_eq!(
            tail.iter()
                .filter(
                    |event| matches!(event, AudioEvent::Outbound { data, .. } if data.is_empty())
                )
                .count(),
            1
        );
        drop(recorded);
        assert!(drain_loopback_frames(&incoming).is_empty());

        let after_enter = outbound_count(&events);
        let produced = pump(&mut state, &speech_frame(4, 0.5), t0).len();
        assert!(produced > 0);
        assert_eq!(outbound_count(&events), after_enter);
        assert!(state.loopback.as_ref().unwrap().next_due().is_some());
    }

    #[test]
    fn disabling_loopback_clears_queue_fades_stream_and_restores_session_controls() {
        let (mut state, incoming, events) = loopback_state();
        state.handle_command(CaptureCommand::SetCodec(crate::format::MUSIC_CODEC));
        state.handle_command(CaptureCommand::SetPttMode(true));
        state.handle_command(CaptureCommand::SetLoopback(true));
        // 测试期间会话改为开关麦克风静音：只记录，不影响拾音。
        state.handle_command(CaptureCommand::SetMuted(true));
        assert!(state.pipeline.is_capturing());

        let t0 = Instant::now();
        for index in 0..6 {
            pump(
                &mut state,
                &speech_frame(index, 0.5),
                t0 + Duration::from_millis(20 * index as u64),
            );
        }
        // 只放出前两包，其余仍在延迟队列中。
        state.release_loopback(t0 + LOOPBACK_DELAY + Duration::from_millis(20));
        let delivered = drain_loopback_frames(&incoming);
        assert_eq!(delivered.len(), 2);
        assert!(state.loopback.as_ref().unwrap().next_due().is_some());

        state.handle_command(CaptureCommand::SetLoopback(false));
        let closing = drain_loopback_frames(&incoming);
        assert_eq!(closing.len(), 1);
        assert!(closing[0].is_end_of_stream);
        assert_eq!(closing[0].client_id, LOOPBACK_CLIENT_ID);
        assert_eq!(closing[0].seq, 2);
        assert!(state.loopback.is_none());

        state.release_loopback(t0 + Duration::from_secs(5));
        assert!(drain_loopback_frames(&incoming).is_empty());
        assert_eq!(state.pipeline.codec(), crate::format::MUSIC_CODEC);
        assert!(!state.pipeline.is_capturing());
        assert_eq!(outbound_count(&events), 0);

        // 未放出任何包就关闭时不补 EOS。
        state.handle_command(CaptureCommand::SetMuted(false));
        state.handle_command(CaptureCommand::SetLoopback(true));
        pump(&mut state, &speech_frame(0, 0.5), t0);
        state.handle_command(CaptureCommand::SetLoopback(false));
        assert!(drain_loopback_frames(&incoming).is_empty());
    }

    #[test]
    fn noise_suppression_toggle_takes_effect_on_loopback_output() {
        let (mut state, _incoming, events) = loopback_state();
        state.handle_command(CaptureCommand::SetNoiseSuppression(false));
        state.handle_command(CaptureCommand::SetLoopback(true));

        let mut seed = 0x2468_1357u32;
        let t0 = Instant::now();
        let bypassed: Vec<f32> = (0..20)
            .flat_map(|_| pump(&mut state, &broadband_noise(&mut seed, 0.06), t0))
            .collect();
        assert!(bypassed.len() >= 15, "noise should open the free-talk gate");
        let bypassed_energy: f32 = bypassed.iter().sum();

        state.handle_command(CaptureCommand::SetNoiseSuppression(true));
        assert!(
            state
                .pipeline
                .wait_for_denoiser_ready(Duration::from_secs(5))
        );
        for _ in 0..50 {
            pump(&mut state, &broadband_noise(&mut seed, 0.06), t0);
        }
        let denoised_energy: f32 = (0..20)
            .flat_map(|_| pump(&mut state, &broadband_noise(&mut seed, 0.06), t0))
            .sum();
        assert!(
            denoised_energy < bypassed_energy * 0.25,
            "DF3 should suppress loopback noise, denoised={denoised_energy}, bypassed={bypassed_energy}"
        );

        // 测试中再次关闭降噪，回环输出立即回到未降噪的底噪水平。
        state.handle_command(CaptureCommand::SetNoiseSuppression(false));
        let restored_energy: f32 = (0..20)
            .flat_map(|_| pump(&mut state, &broadband_noise(&mut seed, 0.06), t0))
            .sum();
        assert!(
            restored_energy > denoised_energy * 1.3,
            "disabling noise suppression should restore raw noise, restored={restored_energy}, denoised={denoised_energy}"
        );
        assert_eq!(outbound_count(&events), 0);
    }

    #[test]
    fn playback_loop_watermark_caps_queue_depth_and_burst_ticks() {
        let format = OPUS_STEREO;
        assert_eq!(playback_watermark_samples(format), 2_400);

        let (events, sink) = record_events();
        let (opener, opened) =
            mock_playback_opener(crate::device::TestStreamBehavior::SupportsPause);
        let mut now = Instant::now();
        let mut state = PlaybackLoopState::new(
            sink,
            Arc::new(|_| {}),
            Arc::new(SharedMeter::default()),
            Arc::new(AtomicBool::new(false)),
            now,
            opener,
        );
        state.handle_command(
            PlaybackCommand::Start {
                device: None,
                epoch: 1,
            },
            now,
        );
        assert!(matches!(
            take_events(&events).as_slice(),
            [AudioEvent::PlaybackState { ready: true }]
        ));
        let (queue, _) = opened_stream(&opened, 0);

        // 空队列首次唤醒：低于 25ms 水位，受单次最多 2 帧上限约束，输出 20ms（1920 样本）。
        state.step(now);
        assert_eq!(queue.len(), 1_920);

        // 第二次唤醒再补 1 帧达到 30ms（2880 >= 2400），不再继续堆积。
        now += Duration::from_millis(PLAYBACK_POLL_MS);
        state.step(now);
        assert_eq!(queue.len(), 2_880);

        // 未被声卡消费时连续多次 5ms 轮询均跳过解码，零延迟堆积。
        for _ in 0..10 {
            now += Duration::from_millis(PLAYBACK_POLL_MS);
            state.step(now);
            assert_eq!(queue.len(), 2_880);
        }

        // 模拟声卡消费 10ms（960 样本）跌破水位（1920 < 2400），立刻补回 1 帧。
        for _ in 0..960 {
            assert!(queue.pop().is_some());
        }
        now += Duration::from_millis(PLAYBACK_POLL_MS);
        state.step(now);
        assert_eq!(queue.len(), 2_880);
    }

    type SharedQueue = Arc<crossbeam_queue::ArrayQueue<f32>>;
    type SharedStats = Arc<std::sync::Mutex<crate::device::TestStreamStats>>;
    type OpenedStreams = Arc<std::sync::Mutex<Vec<(SharedQueue, SharedStats)>>>;

    fn fake_control(
        behavior: crate::device::TestStreamBehavior,
        stats: Option<SharedStats>,
    ) -> Box<dyn crate::device::StreamControl> {
        Box::new(crate::device::TestStreamControl::new(behavior, stats))
    }

    fn encode_speech_packet(index: usize, amplitude: f32) -> Vec<u8> {
        let Ok(mut encoder) = crate::codec::OpusEncoder::new(VOICE_CODEC) else {
            panic!("voice encoder must construct in test");
        };
        let pcm = speech_frame(index, amplitude);
        let mut out = [0u8; crate::format::MAX_PACKET_BYTES];
        let Ok(written) = encoder.encode(&pcm, &mut out) else {
            panic!("speech frame encode must succeed in test");
        };
        out[..written].to_vec()
    }

    fn record_events() -> (RecordedEvents, EventSink) {
        let events: RecordedEvents = Arc::new(std::sync::Mutex::new(Vec::new()));
        let sink: EventSink = {
            let events = Arc::clone(&events);
            Arc::new(move |event| {
                if let Ok(mut guard) = events.lock() {
                    guard.push(event);
                }
            })
        };
        (events, sink)
    }

    fn take_events(events: &RecordedEvents) -> Vec<AudioEvent> {
        match events.lock() {
            Ok(mut guard) => std::mem::take(&mut *guard),
            Err(_) => panic!("event lock poisoned"),
        }
    }

    fn read_stats(stats: &SharedStats) -> crate::device::TestStreamStats {
        let Ok(guard) = stats.lock() else {
            panic!("stats lock poisoned");
        };
        guard.clone()
    }

    fn opened_stream(opened: &OpenedStreams, index: usize) -> (SharedQueue, SharedStats) {
        let Ok(guard) = opened.lock() else {
            panic!("opened lock poisoned");
        };
        let (queue, stats) = guard
            .get(index)
            .unwrap_or_else(|| panic!("expected opened stream at index {index}"));
        (Arc::clone(queue), Arc::clone(stats))
    }

    fn opened_count(opened: &OpenedStreams) -> usize {
        let Ok(guard) = opened.lock() else {
            panic!("opened lock poisoned");
        };
        guard.len()
    }

    fn mock_capture_opener(
        behavior: crate::device::TestStreamBehavior,
    ) -> (OpenCaptureFn, OpenedStreams) {
        let opened = Arc::new(std::sync::Mutex::new(Vec::new()));
        let opened_ref = Arc::clone(&opened);
        let opener: OpenCaptureFn = Box::new(move |_| {
            let stats = Arc::new(std::sync::Mutex::new(
                crate::device::TestStreamStats::default(),
            ));
            let (stream, queue) = CaptureStream::with_control(
                crate::format::OPUS_MONO,
                fake_control(behavior, Some(Arc::clone(&stats))),
            );
            if let Ok(mut guard) = opened_ref.lock() {
                guard.push((queue, stats));
            }
            Ok(stream)
        });
        (opener, opened)
    }

    fn mock_playback_opener(
        behavior: crate::device::TestStreamBehavior,
    ) -> (OpenPlaybackFn, OpenedStreams) {
        let opened = Arc::new(std::sync::Mutex::new(Vec::new()));
        let opened_ref = Arc::clone(&opened);
        let opener: OpenPlaybackFn = Box::new(move |_| {
            let stats = Arc::new(std::sync::Mutex::new(
                crate::device::TestStreamStats::default(),
            ));
            let (stream, queue) = PlaybackStream::with_control(
                OPUS_STEREO,
                fake_control(behavior, Some(Arc::clone(&stats))),
            );
            if let Ok(mut guard) = opened_ref.lock() {
                guard.push((queue, stats));
            }
            Ok(stream)
        });
        (opener, opened)
    }

    #[test]
    fn capture_idle_mute_deafen_suspend_and_loopback_transitions_keep_ready_state() {
        let (events, sink) = record_events();
        let (sender, _) = bounded(INCOMING_CAPACITY);
        let (playback_wake, _) = bounded(CONTROL_CAPACITY);
        let (opener, opened) =
            mock_capture_opener(crate::device::TestStreamBehavior::SupportsPause);
        let pipeline = passthrough_pipeline();
        let mut state = CaptureLoopState::new(
            pipeline,
            sink,
            Arc::new(SharedMeter::default()),
            IncomingVoiceSender { sender },
            playback_wake,
            Arc::new(AtomicBool::new(false)),
            opener,
        );

        let mut now = Instant::now();
        // 未启动采集前处于完全阻塞等待（0 Hz）且没有打开硬件流。
        assert_eq!(next_capture_wait(&state, now), None);
        assert_eq!(opened_count(&opened), 0);

        state.handle_command_at(
            CaptureCommand::Start {
                device: None,
                epoch: 1,
            },
            now,
        );
        assert_eq!(
            next_capture_wait(&state, now),
            Some(Duration::from_millis(CAPTURE_POLL_MS))
        );
        assert!(matches!(
            take_events(&events).as_slice(),
            [AudioEvent::CaptureState { ready: true }]
        ));
        let (cap_queue, cap_stats) = opened_stream(&opened, 0);

        // 推入语音样本进入活跃发言段，再闭麦挂起，核验发送单枚 EOS 尾包且就绪态不误翻。
        for &sample in &speech_frame(0, 0.5) {
            assert!(cap_queue.push(sample).is_ok());
        }
        state.step(now);
        let before_mute = take_events(&events);
        assert!(
            before_mute
                .iter()
                .any(|ev| matches!(ev, AudioEvent::Outbound { data, .. } if !data.is_empty()))
        );

        now += Duration::from_millis(20);
        state.handle_command_at(CaptureCommand::SetMuted(true), now);
        let mute_events = take_events(&events);
        assert_eq!(
            mute_events
                .iter()
                .filter(|ev| matches!(ev, AudioEvent::Outbound { data, .. } if data.is_empty()))
                .count(),
            1,
            "muting active speech must flush one EOS packet"
        );
        assert!(
            !mute_events
                .iter()
                .any(|ev| matches!(ev, AudioEvent::Outbound { data, .. } if !data.is_empty())),
            "muting must discard unencoded audio without emitting tail frames"
        );
        assert!(
            !mute_events
                .iter()
                .any(|ev| matches!(ev, AudioEvent::CaptureState { ready: false })),
            "power-saving suspend must not report capture unavailable"
        );
        // 底层硬件流被暂停且未释放，采集循环切回 0 Hz 阻塞等待。
        assert!(read_stats(&cap_stats).paused);
        assert!(!read_stats(&cap_stats).dropped);
        assert_eq!(opened_count(&opened), 1);
        assert_eq!(next_capture_wait(&state, now), None);

        // 挂起期间切换按住说话状态时，不得误报设备不可用，且保持 0 Hz 阻塞等待。
        state.handle_command_at(CaptureCommand::SetPttMode(true), now);
        state.handle_command_at(CaptureCommand::SetPttActive(false), now);
        let hold_to_talk_events = take_events(&events);
        assert!(
            hold_to_talk_events
                .iter()
                .all(|ev| matches!(ev, AudioEvent::CaptureState { ready: true }))
        );
        assert_eq!(next_capture_wait(&state, now), None);

        // 挂起状态下即使测试队列残留样本，推进 step 也不会消费或外发。
        for &sample in &speech_frame(1, 0.5) {
            assert!(cap_queue.push(sample).is_ok());
        }
        state.step(now);
        assert!(take_events(&events).is_empty());

        // 同时处于禁听态时，仅解除麦克风闭麦仍应保持采集挂起，不恢复硬件流。
        state.handle_command_at(CaptureCommand::SetDeafened(true), now);
        state.handle_command_at(CaptureCommand::SetMuted(false), now);
        assert!(read_stats(&cap_stats).paused);
        assert_eq!(next_capture_wait(&state, now), None);

        // 在禁听态开启麦克风回环测试时立即恢复采集流；退出后继续恢复为挂起。
        state.handle_command_at(CaptureCommand::SetLoopback(true), now);
        assert!(!read_stats(&cap_stats).paused);
        assert!(next_capture_wait(&state, now).is_some());

        state.handle_command_at(CaptureCommand::SetLoopback(false), now);
        assert!(read_stats(&cap_stats).paused);
        assert_eq!(next_capture_wait(&state, now), None);
        assert!(
            !take_events(&events)
                .iter()
                .any(|ev| matches!(ev, AudioEvent::CaptureState { ready: false }))
        );

        // 解除禁听后恢复为活跃采集，手动 Stop 才释放流并上报 ready=false。
        state.handle_command_at(CaptureCommand::SetDeafened(false), now);
        assert!(!read_stats(&cap_stats).paused);
        assert!(next_capture_wait(&state, now).is_some());

        state.handle_command_at(CaptureCommand::Stop, now);
        assert_eq!(next_capture_wait(&state, now), None);
        assert!(read_stats(&cap_stats).dropped);
        assert!(
            take_events(&events)
                .iter()
                .any(|ev| matches!(ev, AudioEvent::CaptureState { ready: false }))
        );
    }

    #[test]
    fn capture_unsupported_pause_releases_and_rebuilds_stream_without_losing_ready_state() {
        let (events, sink) = record_events();
        let (sender, _) = bounded(INCOMING_CAPACITY);
        let (playback_wake, _) = bounded(CONTROL_CAPACITY);
        let (opener, opened) =
            mock_capture_opener(crate::device::TestStreamBehavior::UnsupportedPause);
        let pipeline = passthrough_pipeline();
        let mut state = CaptureLoopState::new(
            pipeline,
            sink,
            Arc::new(SharedMeter::default()),
            IncomingVoiceSender { sender },
            playback_wake,
            Arc::new(AtomicBool::new(false)),
            opener,
        );

        let now = Instant::now();
        state.handle_command_at(
            CaptureCommand::Start {
                device: None,
                epoch: 1,
            },
            now,
        );
        take_events(&events);

        // 平台不支持 pause（如 Android 输入流）时主动释放硬件流，但保留就绪态并进入 0 Hz 阻塞。
        state.handle_command_at(CaptureCommand::SetMuted(true), now);
        assert_eq!(next_capture_wait(&state, now), None);
        let (_, first_stats) = opened_stream(&opened, 0);
        assert!(read_stats(&first_stats).dropped);
        assert_eq!(opened_count(&opened), 1);
        assert!(
            !take_events(&events)
                .iter()
                .any(|ev| matches!(ev, AudioEvent::CaptureState { ready: false }))
        );

        // 在流已释放挂起期间调整按住说话模式，仍不得向会话上报 ready=false。
        state.handle_command_at(CaptureCommand::SetPttMode(true), now);
        assert!(matches!(
            take_events(&events).as_slice(),
            [AudioEvent::CaptureState { ready: true }]
        ));

        // 取消闭麦时自动重建采集流。
        state.handle_command_at(CaptureCommand::SetMuted(false), now);
        assert!(next_capture_wait(&state, now).is_some());
        assert_eq!(opened_count(&opened), 2);
        let (_, rebuilt_stats) = opened_stream(&opened, 1);
        assert!(!read_stats(&rebuilt_stats).dropped);

        // 暂停或恢复时若底层流返回断流错误，走重建流程而非卡死挂起态。
        let (fail_events, fail_sink) = record_events();
        let (fail_sender, _) = bounded(INCOMING_CAPACITY);
        let (fail_wake, _) = bounded(CONTROL_CAPACITY);
        let (fail_opener, fail_opened) = mock_capture_opener(
            crate::device::TestStreamBehavior::FailResume(StreamErrorKind::Disconnected),
        );
        let fail_pipeline = passthrough_pipeline();
        let mut fail_state = CaptureLoopState::new(
            fail_pipeline,
            fail_sink,
            Arc::new(SharedMeter::default()),
            IncomingVoiceSender {
                sender: fail_sender,
            },
            fail_wake,
            Arc::new(AtomicBool::new(false)),
            fail_opener,
        );
        fail_state.handle_command_at(
            CaptureCommand::Start {
                device: None,
                epoch: 1,
            },
            now,
        );
        fail_state.handle_command_at(CaptureCommand::SetMuted(true), now);
        let (_, failed_pause_stats) = opened_stream(&fail_opened, 0);
        assert!(read_stats(&failed_pause_stats).paused);
        take_events(&fail_events);

        fail_state.handle_command_at(CaptureCommand::SetMuted(false), now);
        assert_eq!(opened_count(&fail_opened), 2);
        let (_, rebuilt_after_fail_stats) = opened_stream(&fail_opened, 1);
        assert!(read_stats(&failed_pause_stats).dropped);
        assert!(!read_stats(&rebuilt_after_fail_stats).paused);
        let rebuild_events = take_events(&fail_events);
        assert!(
            rebuild_events
                .iter()
                .any(|ev| matches!(ev, AudioEvent::CaptureState { ready: true }))
        );
    }

    #[test]
    fn capture_recovery_backoff_uses_exact_deadline_and_never_when_exhausted() {
        let (events, sink) = record_events();
        let (sender, _) = bounded(INCOMING_CAPACITY);
        let (playback_wake, _) = bounded(CONTROL_CAPACITY);
        let pipeline = passthrough_pipeline();
        let mut state = CaptureLoopState::new(
            pipeline,
            sink,
            Arc::new(SharedMeter::default()),
            IncomingVoiceSender { sender },
            playback_wake,
            Arc::new(AtomicBool::new(false)),
            Box::new(|_| Err(AudioError::Device("busy".into()))),
        );

        let mut now = Instant::now();
        state.handle_command_at(
            CaptureCommand::Start {
                device: None,
                epoch: 1,
            },
            now,
        );
        let retry_deadlines = crate::recovery::RECOVERY_BACKOFF;
        for (idx, &backoff) in retry_deadlines.iter().enumerate() {
            assert_eq!(next_capture_wait(&state, now), Some(backoff));
            assert!(
                !take_events(&events)
                    .iter()
                    .any(|ev| matches!(ev, AudioEvent::Error { .. })),
                "transient retry {idx} must not emit an error before the budget is exhausted"
            );
            now += backoff;
            state.step(now);
        }
        let exhausted_events = take_events(&events);
        assert_eq!(
            exhausted_events
                .iter()
                .filter(|ev| matches!(
                    ev,
                    AudioEvent::Error {
                        stage: AudioStage::Capture,
                        ..
                    }
                ))
                .count(),
            1,
            "exhausting retries must surface exactly one capture error"
        );
        assert_eq!(next_capture_wait(&state, now), None);
    }

    #[test]
    fn playback_idle_deafen_and_silence_suspend_and_wakeup_without_losing_ready_or_clipping() {
        let (events, sink) = record_events();
        let level_readings = Arc::new(std::sync::Mutex::new(Vec::<LevelReading>::new()));
        let levels: LevelSink = {
            let level_readings = Arc::clone(&level_readings);
            Arc::new(move |reading| {
                if let Ok(mut guard) = level_readings.lock() {
                    guard.push(reading);
                }
            })
        };
        let meter = Arc::new(SharedMeter::default());
        meter.set_epoch(Some(1));
        let (opener, opened) =
            mock_playback_opener(crate::device::TestStreamBehavior::SupportsPause);
        let mut now = Instant::now();
        let mut state = PlaybackLoopState::new(
            sink,
            levels,
            Arc::clone(&meter),
            Arc::new(AtomicBool::new(false)),
            now,
            opener,
        );

        // 未启动播放前处于 0 Hz 阻塞等待且没有打开硬件流。
        assert_eq!(next_playback_wait(&state, now), None);
        assert_eq!(opened_count(&opened), 0);

        state.handle_command(
            PlaybackCommand::Start {
                device: None,
                epoch: 1,
            },
            now,
        );
        state.step(now);
        assert!(matches!(
            take_events(&events).as_slice(),
            [AudioEvent::PlaybackState { ready: true }]
        ));
        let (play_queue, play_stats) = opened_stream(&opened, 0);
        assert!(!read_stats(&play_stats).paused);
        assert!(!play_queue.is_empty());

        // 连续静默未满 3 秒时不挂起，满 3 秒后暂停底层播放流并切回 never() 阻塞。
        while play_queue.pop().is_some() {}
        now += PLAYBACK_SILENCE_SUSPEND - Duration::from_millis(1);
        state.step(now);
        assert!(!read_stats(&play_stats).paused);

        while play_queue.pop().is_some() {}
        now += Duration::from_millis(1);
        state.step(now);
        assert!(read_stats(&play_stats).paused);
        assert!(!read_stats(&play_stats).dropped);
        assert_eq!(opened_count(&opened), 1);
        assert_eq!(next_playback_wait(&state, now), None);
        assert!(
            !take_events(&events)
                .iter()
                .any(|ev| matches!(ev, AudioEvent::PlaybackState { ready: false }))
        );

        // 处于禁听态时远端语音被丢弃，不唤醒播放流；但本地回环帧会立即唤醒并先喂入首轮帧。
        state.handle_command(PlaybackCommand::SetDeafened(true), now);
        let remote_pkt = encode_speech_packet(0, 0.5);
        state.pipeline.push_incoming(
            VoiceFrame {
                client_id: 7,
                codec: VOICE_CODEC,
                seq: 0,
                received_at: now,
                is_end_of_stream: false,
                data: remote_pkt.clone(),
            },
            now,
        );
        state.step(now);
        assert!(read_stats(&play_stats).paused);
        assert_eq!(opened_count(&opened), 1);

        for seq in 0..3u16 {
            let pkt = encode_speech_packet(seq as usize, 0.5);
            state.pipeline.push_incoming(
                VoiceFrame {
                    client_id: LOOPBACK_CLIENT_ID,
                    codec: VOICE_CODEC,
                    seq,
                    received_at: now + Duration::from_millis(u64::from(seq) * 20),
                    is_end_of_stream: false,
                    data: pkt,
                },
                now,
            );
        }
        state.step(now);
        assert!(!read_stats(&play_stats).paused);
        assert_eq!(opened_count(&opened), 1);
        assert!(
            !play_queue.is_empty(),
            "first mix ticks must be pushed before resuming stream"
        );
        let mut loopback_audible = false;
        while let Some(sample) = play_queue.pop() {
            if sample.abs() > 0.001 {
                loopback_audible = true;
            }
        }
        assert!(loopback_audible, "loopback wakeup must produce audible PCM");

        // 结束回环流并等排空后，由于仍处于禁听态，应自动重新挂起。
        state.pipeline.push_incoming(
            VoiceFrame {
                client_id: LOOPBACK_CLIENT_ID,
                codec: VOICE_CODEC,
                seq: 3,
                received_at: now + Duration::from_millis(60),
                is_end_of_stream: true,
                data: Vec::new(),
            },
            now,
        );
        for _ in 0..10 {
            while play_queue.pop().is_some() {}
            now += Duration::from_millis(PLAYBACK_POLL_MS);
            state.step(now);
        }
        now += PLAYBACK_DEAFEN_TAIL_DRAIN;
        while play_queue.pop().is_some() {}
        state.step(now);
        assert!(read_stats(&play_stats).paused);
        assert_eq!(next_playback_wait(&state, now), None);

        // 退出禁听但无待播数据时保持挂起，直到收到远端新语音帧才瞬时恢复并推送首帧。
        state.handle_command(PlaybackCommand::SetDeafened(false), now);
        state.step(now);
        assert!(read_stats(&play_stats).paused);
        assert_eq!(next_playback_wait(&state, now), None);

        for seq in 0..3u16 {
            let pkt = encode_speech_packet(seq as usize, 0.5);
            state.pipeline.push_incoming(
                VoiceFrame {
                    client_id: 7,
                    codec: VOICE_CODEC,
                    seq,
                    received_at: now + Duration::from_millis(u64::from(seq) * 20),
                    is_end_of_stream: false,
                    data: pkt,
                },
                now,
            );
        }
        state.step(now);
        assert!(!read_stats(&play_stats).paused);
        assert!(next_playback_wait(&state, now).is_some());
        let mut remote_audible = false;
        while let Some(sample) = play_queue.pop() {
            if sample.abs() > 0.001 {
                remote_audible = true;
            }
        }
        assert!(
            remote_audible,
            "incoming voice wakeup must immediately mix audible PCM"
        );
        let talker_events = take_events(&events);
        assert!(
            talker_events.iter().any(
                |ev| matches!(ev, AudioEvent::Talkers { client_ids } if client_ids == &vec![7])
            )
        );

        // 远端说话过程中点击禁听：立即清空说话人与输出缓冲并挂起流，且 ready 不误翻。
        now += Duration::from_millis(PLAYBACK_POLL_MS);
        state.handle_command(PlaybackCommand::SetDeafened(true), now);
        assert!(read_stats(&play_stats).paused);
        assert_eq!(play_queue.len(), 0);
        let deafen_events = take_events(&events);
        assert!(
            deafen_events.iter().any(
                |ev| matches!(ev, AudioEvent::Talkers { client_ids } if client_ids.is_empty())
            )
        );
        assert!(
            !deafen_events
                .iter()
                .any(|ev| matches!(ev, AudioEvent::PlaybackState { ready: false }))
        );
    }

    #[test]
    fn playback_unsupported_pause_releases_and_rebuilds_on_incoming_voice() {
        let (events, sink) = record_events();
        let (opener, opened) =
            mock_playback_opener(crate::device::TestStreamBehavior::UnsupportedPause);
        let now = Instant::now();
        let mut state = PlaybackLoopState::new(
            sink,
            Arc::new(|_| {}),
            Arc::new(SharedMeter::default()),
            Arc::new(AtomicBool::new(false)),
            now,
            opener,
        );

        state.handle_command(
            PlaybackCommand::Start {
                device: None,
                epoch: 1,
            },
            now,
        );
        take_events(&events);

        // 后端不支持 pause 时释放输出流但保留就绪态，收到远端语音帧后自动重建并立即混音。
        state.handle_command(PlaybackCommand::SetDeafened(true), now);
        assert_eq!(next_playback_wait(&state, now), None);
        let (_, first_stats) = opened_stream(&opened, 0);
        assert!(read_stats(&first_stats).dropped);
        assert_eq!(opened_count(&opened), 1);
        assert!(
            !take_events(&events)
                .iter()
                .any(|ev| matches!(ev, AudioEvent::PlaybackState { ready: false }))
        );

        state.handle_command(PlaybackCommand::SetDeafened(false), now);
        state.step(now);
        assert_eq!(next_playback_wait(&state, now), None);
        assert_eq!(opened_count(&opened), 1);

        for seq in 0..3u16 {
            let pkt = encode_speech_packet(seq as usize, 0.5);
            state.pipeline.push_incoming(
                VoiceFrame {
                    client_id: 9,
                    codec: VOICE_CODEC,
                    seq,
                    received_at: now + Duration::from_millis(u64::from(seq) * 20),
                    is_end_of_stream: false,
                    data: pkt,
                },
                now,
            );
        }
        state.step(now);
        assert_eq!(opened_count(&opened), 2);
        let (queue, rebuilt_stats) = opened_stream(&opened, 1);
        assert!(!read_stats(&rebuilt_stats).dropped);
        assert!(!read_stats(&rebuilt_stats).paused);
        assert!(!queue.is_empty());
        assert!(next_playback_wait(&state, now).is_some());
    }

    #[test]
    fn playback_loop_selects_commands_before_full_incoming_queue() {
        let (cmd_tx, cmd_rx) = bounded(CONTROL_CAPACITY);
        let (inc_tx, inc_rx) = bounded(INCOMING_CAPACITY);
        let inc_probe = inc_rx.clone();
        let now = Instant::now();

        // 在进入 playback_loop 前先将 incoming 写满，确定性验证有界隔离与命令优先级。
        for seq in 0..INCOMING_CAPACITY {
            assert!(
                inc_tx
                    .try_send(VoiceFrame {
                        client_id: 1,
                        codec: VOICE_CODEC,
                        seq: seq as u16,
                        received_at: now,
                        is_end_of_stream: false,
                        data: vec![0xF8, 0xFF, 0xFE],
                    })
                    .is_ok()
            );
        }
        assert!(matches!(
            inc_tx.try_send(VoiceFrame {
                client_id: 1,
                codec: VOICE_CODEC,
                seq: 999,
                received_at: now,
                is_end_of_stream: false,
                data: vec![0xF8, 0xFF, 0xFE],
            }),
            Err(TrySendError::Full(_))
        ));

        let (dev_tx, dev_rx) = bounded(1);
        assert!(cmd_tx.try_send(PlaybackCommand::GetDevice(dev_tx)).is_ok());
        assert!(cmd_tx.try_send(PlaybackCommand::Shutdown).is_ok());

        playback_loop(
            cmd_rx,
            inc_rx,
            Arc::new(|_| {}),
            Arc::new(|_| {}),
            Arc::new(SharedMeter::default()),
            Arc::new(AtomicBool::new(false)),
        );

        assert_eq!(dev_rx.try_recv(), Ok(None));
        assert_eq!(
            inc_probe.len(),
            INCOMING_CAPACITY,
            "select_biased! must handle queued commands before draining incoming frames"
        );
    }

    #[test]
    fn playback_loop_prioritizes_commands_over_incoming_flood_and_wakes_for_mic_meter() {
        let (cmd_tx, cmd_rx) = bounded(CONTROL_CAPACITY);
        let (inc_tx, inc_rx) = bounded(INCOMING_CAPACITY);
        let meter = Arc::new(SharedMeter::default());
        meter.set_epoch(Some(1));
        let wake_queued = Arc::new(AtomicBool::new(false));
        let (levels_tx, levels_rx) = bounded(16);

        let handle = thread::Builder::new()
            .name("test-playback".into())
            .spawn({
                let meter = Arc::clone(&meter);
                let wake_queued = Arc::clone(&wake_queued);
                move || {
                    playback_loop(
                        cmd_rx,
                        inc_rx,
                        Arc::new(|_| {}),
                        Arc::new(move |reading| {
                            let _ = levels_tx.try_send(reading);
                        }),
                        meter,
                        wake_queued,
                    );
                }
            })
            .unwrap_or_else(|err| panic!("failed to spawn test playback thread: {err}"));

        // 1. 无设备启动且无活跃电平时处于阻塞等待；收到 SyncMeter 后瞬时唤醒并上报非零麦克风电平。
        meter.store_mic(1, 0.42);
        assert!(cmd_tx.try_send(PlaybackCommand::SyncMeter).is_ok());
        let reading = levels_rx
            .recv_timeout(Duration::from_secs(2))
            .unwrap_or_else(|err| panic!("expected meter reading after SyncMeter: {err}"));
        assert_eq!(reading.connection_epoch, 1);
        assert!((reading.mic - 0.42).abs() < 1e-6);

        // 2. 在持续 incoming 洪峰下，控制通道上的查询与停机指令仍不被阻塞或饿死。
        let flood_stop = Arc::new(AtomicBool::new(false));
        let (flood_ready_tx, flood_ready_rx) = bounded(1);
        let flood_handle = thread::Builder::new()
            .name("test-incoming-flood".into())
            .spawn({
                let flood_stop = Arc::clone(&flood_stop);
                move || {
                    let now = Instant::now();
                    let mut seq: u16 = 0;
                    let mut sent: usize = 0;
                    let mut notified = false;
                    while !flood_stop.load(Ordering::Acquire) {
                        let frame = VoiceFrame {
                            client_id: 1,
                            codec: VOICE_CODEC,
                            seq,
                            received_at: now,
                            is_end_of_stream: false,
                            data: vec![0xF8, 0xFF, 0xFE],
                        };
                        seq = seq.wrapping_add(1);
                        if inc_tx.send(frame).is_err() {
                            break;
                        }
                        sent += 1;
                        if !notified && sent >= INCOMING_CAPACITY {
                            let _ = flood_ready_tx.try_send(());
                            notified = true;
                        }
                    }
                }
            })
            .unwrap_or_else(|err| panic!("failed to spawn test incoming flood thread: {err}"));

        assert!(
            flood_ready_rx.recv_timeout(Duration::from_secs(2)).is_ok(),
            "incoming flood producer failed to saturate channel"
        );

        for _ in 0..8 {
            let (dev_tx, dev_rx) = bounded(1);
            assert!(cmd_tx.try_send(PlaybackCommand::GetDevice(dev_tx)).is_ok());
            assert_eq!(
                dev_rx
                    .recv_timeout(Duration::from_secs(2))
                    .unwrap_or_else(|err| {
                        panic!("control command starved by incoming flood: {err}")
                    }),
                None
            );
        }

        assert!(cmd_tx.try_send(PlaybackCommand::Shutdown).is_ok());
        assert!(handle.join().is_ok());
        flood_stop.store(true, Ordering::Release);
        assert!(flood_handle.join().is_ok());
    }

    #[test]
    fn suspended_playback_drains_mic_meter_silence_tail_before_parking() {
        let level_readings = Arc::new(std::sync::Mutex::new(Vec::<LevelReading>::new()));
        let levels: LevelSink = {
            let level_readings = Arc::clone(&level_readings);
            Arc::new(move |reading| {
                if let Ok(mut guard) = level_readings.lock() {
                    guard.push(reading);
                }
            })
        };
        let meter = Arc::new(SharedMeter::default());
        meter.set_epoch(Some(1));
        let (opener, opened) =
            mock_playback_opener(crate::device::TestStreamBehavior::SupportsPause);
        let mut now = Instant::now();
        let mut state = PlaybackLoopState::new(
            Arc::new(|_| {}),
            levels,
            Arc::clone(&meter),
            Arc::new(AtomicBool::new(false)),
            now,
            opener,
        );

        state.handle_command(
            PlaybackCommand::Start {
                device: None,
                epoch: 1,
            },
            now,
        );
        state.step(now);
        let (play_queue, play_stats) = opened_stream(&opened, 0);
        while play_queue.pop().is_some() {}
        now += PLAYBACK_SILENCE_SUSPEND;
        state.step(now);
        assert!(read_stats(&play_stats).paused);
        assert_eq!(next_playback_wait(&state, now), None);
        if let Ok(mut guard) = level_readings.lock() {
            guard.clear();
        }

        // 播放流已静默挂起时，麦克风突发输入随后立刻停止：必须持续推送完整零值尾帧把前端历史波形推平后再回 0 Hz。
        now += crate::level::METER_INTERVAL;
        meter.store_mic(1, 0.75);
        state.handle_command(PlaybackCommand::SyncMeter, now);
        state.step(now);
        assert!(
            next_playback_wait(&state, now).is_some(),
            "meter tail must schedule wakeups"
        );

        meter.store_mic(1, 0.0);
        for tick in 0..30 {
            assert!(
                next_playback_wait(&state, now).is_some(),
                "must keep waking until silence tail drains (tick {tick})"
            );
            now += crate::level::METER_INTERVAL;
            state.step(now);
        }

        assert_eq!(next_playback_wait(&state, now), None);
        let captured = match level_readings.lock() {
            Ok(guard) => guard.clone(),
            Err(_) => panic!("readings lock poisoned"),
        };
        assert_eq!(captured.len(), 31);
        assert!((captured[0].mic - 0.75).abs() < 1e-6);
        assert!(
            captured[1..]
                .iter()
                .all(|r| r.mic == 0.0 && r.received == 0.0)
        );
    }

    #[test]
    fn capture_reports_opened_stable_key_reroute_and_updates_mic_gain() {
        let (events, sink) = record_events();
        let (sender, _) = bounded(INCOMING_CAPACITY);
        let (playback_wake, _) = bounded(CONTROL_CAPACITY);
        let opener: OpenCaptureFn = Box::new(|_| {
            let (stream, _) = CaptureStream::with_control_and_stable_key(
                crate::format::OPUS_MONO,
                Some("android:bluetooth:headset:AA:BB:AirPods".into()),
                fake_control(crate::device::TestStreamBehavior::SupportsPause, None),
            );
            Ok(stream)
        });
        let pipeline = passthrough_pipeline();
        let mut state = CaptureLoopState::new(
            pipeline,
            sink,
            Arc::new(SharedMeter::default()),
            IncomingVoiceSender { sender },
            playback_wake,
            Arc::new(AtomicBool::new(false)),
            opener,
        );
        let now = Instant::now();

        state.handle_command_at(CaptureCommand::SetMicGainDb(11), now);
        let (reply_tx, reply_rx) = bounded(1);
        state.handle_command_at(CaptureCommand::GetMicGainDb(reply_tx), now);
        assert_eq!(reply_rx.try_recv(), Ok(11));

        state.handle_command_at(
            CaptureCommand::Start {
                device: None,
                epoch: 1,
            },
            now,
        );
        let start_events = take_events(&events);
        assert!(matches!(
            start_events.as_slice(),
            [
                AudioEvent::CaptureDeviceChanged {
                    stable_key: Some(key)
                },
                AudioEvent::CaptureState { ready: true }
            ] if key == "android:bluetooth:headset:AA:BB:AirPods"
        ));

        // 系统默认路由下宿主自动重路由输入流时，通知会话层重新解析默认物理麦克风。
        state.handle_stream_error(
            StreamError {
                kind: StreamErrorKind::DeviceChanged,
                message: "rerouted".into(),
            },
            now,
        );
        assert!(matches!(
            take_events(&events).as_slice(),
            [AudioEvent::CaptureDeviceChanged { stable_key: None }]
        ));
    }

    #[test]
    fn two_frame_preroll_three_packet_burst_passes_pacer_and_loopback_without_drops() {
        let (mut state, incoming, events) = loopback_state();
        let t0 = Instant::now();
        state.handle_command_at(CaptureCommand::SetNoiseSuppression(false), t0);
        state.handle_command_at(
            CaptureCommand::SetVad {
                threshold: 0.05,
                hangover_frames: 2,
            },
            t0,
        );

        // 1. 常规外发路径：3 帧低幅值起音（保留最近 2 帧 preroll）+ 1 帧触发 + 2 帧续说 + 3 帧静默。
        //    每次推进 20 ms 调用真实 `step()`，验证 VoicePacer 平滑按 20 ms 节拍逐包送出全部 2(preroll)+3(speech)+2(hangover)+1(EOS) 共 8 包零丢包。
        let mut now = t0;
        let step_dt = Duration::from_millis(20);
        for i in 0..3 {
            state
                .pipeline
                .push_capture(&speech_frame(i, 0.02), crate::format::OPUS_MONO);
            state.step(now);
            now += step_dt;
        }
        assert_eq!(outbound_count(&events), 0);

        for i in 3..6 {
            state
                .pipeline
                .push_capture(&speech_frame(i, 0.25), crate::format::OPUS_MONO);
            state.step(now);
            now += step_dt;
        }
        let quiet = vec![0.0_f32; crate::format::FRAME_SAMPLES_PER_CHANNEL];
        for _ in 0..6 {
            state
                .pipeline
                .push_capture(&quiet, crate::format::OPUS_MONO);
            state.step(now);
            now += step_dt;
        }

        let outbound: Vec<Vec<u8>> = events
            .lock()
            .unwrap()
            .iter()
            .filter_map(|ev| match ev {
                AudioEvent::Outbound { data, .. } => Some(data.clone()),
                _ => None,
            })
            .collect();
        let audio_packets = outbound.iter().filter(|d| !d.is_empty()).count();
        let eos_packets = outbound.iter().filter(|d| d.is_empty()).count();
        assert_eq!(
            audio_packets, 7,
            "expected 2 preroll + 3 speech + 2 hangover = 7 non-empty packets without drops, got {audio_packets}"
        );
        assert_eq!(eos_packets, 1, "expected 1 EOS packet at talkspurt end");

        // 2. 测试麦克风回环路径：同样经 2 帧 preroll + 触发突发，验证回环序号严格连续零缺口。
        state.enter_loopback(now);
        state.pipeline.set_noise_suppression(false);
        state.pipeline.set_vad_config(0.05, 2);
        for i in 0..2 {
            state
                .pipeline
                .push_capture(&speech_frame(i, 0.02), crate::format::OPUS_MONO);
            state.step(now);
            now += step_dt;
        }
        state
            .pipeline
            .push_capture(&speech_frame(2, 0.25), crate::format::OPUS_MONO);
        for _ in 0..3 {
            state.step(now);
            now += step_dt;
        }
        state.step(now + LOOPBACK_DELAY + step_dt);
        let frames = drain_loopback_frames(&incoming);
        assert_eq!(
            frames.len(),
            3,
            "loopback must deliver all 2 preroll + 1 trigger packets intact"
        );
        for (expected_seq, frame) in frames.iter().enumerate() {
            assert_eq!(frame.seq, expected_seq as u16);
            assert!(!frame.is_end_of_stream);
        }
    }
}
