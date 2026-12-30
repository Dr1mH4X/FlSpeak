//! 音频引擎：采集与播放各占一条线程，cpal 回调只搬 `ArrayQueue`。

mod capture_loop;
mod playback_loop;
#[cfg(test)]
mod tests;

use std::sync::Arc;
use std::sync::atomic::{AtomicBool, AtomicU8, AtomicUsize, Ordering};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

use crossbeam_channel::{Sender, TrySendError, bounded};

use crate::AudioError;
use crate::cues::CueGroup;
use crate::device::{CaptureStream, PlaybackStream};
use crate::format::AudioFormat;
use crate::level::{LevelReading, SharedMeter};
use crate::member_audio::MemberAudioParams;
use crate::playback::VoiceFrame;
use crate::recovery::{RecoveryFailure, RecoveryState, StreamError, StreamErrorKind};
use crate::watcher::{DeviceFlow, DeviceWatcher};

use capture_loop::capture_loop;
#[cfg(test)]
use capture_loop::{CaptureLoopState, next_capture_wait};
use playback_loop::playback_loop;
#[cfg(test)]
use playback_loop::{PlaybackLoopState, next_playback_wait};

const CONTROL_CAPACITY: usize = 64;
const INCOMING_CAPACITY: usize = 256;
const CAPTURE_POLL_MS: u64 = 5;
const PLAYBACK_POLL_MS: u64 = 5;
/// 设备拓扑变化触发失败流唤醒或缩短退避的防抖窗口。
pub const DEVICE_CHANGE_DEBOUNCE: Duration = Duration::from_millis(150);
/// 播放管线排空并推完静音后触发硬件流挂起的连续静默时长。
pub const PLAYBACK_SILENCE_SUSPEND: Duration = Duration::from_secs(12);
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
    /// 宿主音频设备拓扑变化，通知上层刷新设备列表。
    DeviceTopologyChanged,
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
    DeviceChanged,
    Rescope(u64),
    Shutdown,
}

enum PlaybackCommand {
    Start {
        device: Option<String>,
        epoch: u64,
    },
    Stop,
    StopSession,
    SetDevice {
        device: Option<String>,
    },
    GetDevice(Sender<Option<String>>),
    SetDeafened(bool),
    SetPrioritySpeakers(Vec<i32>),
    SetMemberAudio(Vec<(i32, MemberAudioParams)>),
    PlayCue {
        group: CueGroup,
        samples: Arc<[f32]>,
        gain: f32,
        bypass_deafen: bool,
    },
    DeviceChanged,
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
type DeviceExistsFn = Box<dyn Fn(&str) -> bool + Send>;

const CAPTURE_FLAG_INPUT_CHANGE: u8 = 1 << 0;
const CAPTURE_FLAG_TOPOLOGY: u8 = 1 << 1;

pub(super) struct CaptureDeviceChangeSignal {
    pub(super) flags: Arc<AtomicU8>,
    pub(super) drops: Arc<AtomicUsize>,
}

impl From<Arc<AtomicU8>> for CaptureDeviceChangeSignal {
    fn from(flags: Arc<AtomicU8>) -> Self {
        Self {
            flags,
            drops: Arc::new(AtomicUsize::new(0)),
        }
    }
}

pub(super) struct PlaybackDeviceChangeSignal {
    pub(super) queued: Arc<AtomicBool>,
    pub(super) drops: Arc<AtomicUsize>,
}

impl From<Arc<AtomicBool>> for PlaybackDeviceChangeSignal {
    fn from(queued: Arc<AtomicBool>) -> Self {
        Self {
            queued,
            drops: Arc::new(AtomicUsize::new(0)),
        }
    }
}

fn enqueue_capture_device_signal(
    sender: &Sender<CaptureCommand>,
    pending: &AtomicU8,
    bits: u8,
) -> bool {
    if bits == 0 {
        return false;
    }
    let prev = pending.fetch_or(bits, Ordering::AcqRel);
    if prev == 0 && sender.try_send(CaptureCommand::DeviceChanged).is_err() {
        pending.store(0, Ordering::Release);
        return true;
    }
    false
}

fn enqueue_device_change<T>(sender: &Sender<T>, queued: &AtomicBool, command: T) -> bool {
    if !queued.swap(true, Ordering::AcqRel) && sender.try_send(command).is_err() {
        queued.store(false, Ordering::Release);
        return true;
    }
    false
}

fn dispatch_device_change(
    flow: DeviceFlow,
    notify_topology: bool,
    capture: &Sender<CaptureCommand>,
    capture_flags: &AtomicU8,
    playback: &Sender<PlaybackCommand>,
    playback_queued: &AtomicBool,
) -> (bool, bool) {
    let mut capture_bits = 0u8;
    if notify_topology {
        capture_bits |= CAPTURE_FLAG_TOPOLOGY;
    }
    if matches!(flow, DeviceFlow::Input | DeviceFlow::All) {
        capture_bits |= CAPTURE_FLAG_INPUT_CHANGE;
    }
    let capture_dropped = enqueue_capture_device_signal(capture, capture_flags, capture_bits);

    let playback_dropped = if matches!(flow, DeviceFlow::Output | DeviceFlow::All) {
        enqueue_device_change(playback, playback_queued, PlaybackCommand::DeviceChanged)
    } else {
        false
    };
    (capture_dropped, playback_dropped)
}

/// 音频引擎句柄。Drop 时关闭两条线程并等待 cpal 流释放。
pub struct VoiceEngine {
    capture: Sender<CaptureCommand>,
    playback: Sender<PlaybackCommand>,
    incoming: IncomingVoiceSender,
    meter: Arc<SharedMeter>,
    watcher: Option<DeviceWatcher>,
    capture_device_change_flags: Arc<AtomicU8>,
    capture_device_change_drops: Arc<AtomicUsize>,
    playback_device_change_queued: Arc<AtomicBool>,
    playback_device_change_drops: Arc<AtomicUsize>,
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
        let capture_device_change_flags = Arc::new(AtomicU8::new(0));
        let capture_device_change_drops = Arc::new(AtomicUsize::new(0));
        let playback_device_change_queued = Arc::new(AtomicBool::new(false));
        let playback_device_change_drops = Arc::new(AtomicUsize::new(0));

        let capture_thread = thread::Builder::new()
            .name("voice-capture".into())
            .spawn({
                let sink = Arc::clone(&sink);
                let meter = Arc::clone(&meter);
                let loopback = incoming.clone();
                let playback_wake = playback.clone();
                let meter_wake = Arc::clone(&meter_wake_queued);
                let device_change = CaptureDeviceChangeSignal {
                    flags: Arc::clone(&capture_device_change_flags),
                    drops: Arc::clone(&capture_device_change_drops),
                };
                move || {
                    capture_loop(
                        capture_rx,
                        sink,
                        meter,
                        loopback,
                        playback_wake,
                        meter_wake,
                        device_change,
                    )
                }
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
                let device_change = PlaybackDeviceChangeSignal {
                    queued: Arc::clone(&playback_device_change_queued),
                    drops: Arc::clone(&playback_device_change_drops),
                };
                move || {
                    playback_loop(
                        playback_rx,
                        incoming_rx,
                        sink,
                        levels,
                        meter,
                        meter_wake_queued,
                        device_change,
                    )
                }
            })
            .map_err(|err| {
                crate::log_error!(error = err.to_string(); "failed to spawn playback thread");
                AudioError::Engine(err.to_string())
            })?;

        let watcher = match DeviceWatcher::start({
            let capture = capture.clone();
            let capture_flags = Arc::clone(&capture_device_change_flags);
            let capture_drops = Arc::clone(&capture_device_change_drops);
            let playback = playback.clone();
            let playback_queued = Arc::clone(&playback_device_change_queued);
            let playback_drops = Arc::clone(&playback_device_change_drops);
            move |flow| {
                let (capture_dropped, playback_dropped) = dispatch_device_change(
                    flow,
                    true,
                    &capture,
                    &capture_flags,
                    &playback,
                    &playback_queued,
                );
                if capture_dropped {
                    capture_drops.fetch_add(1, Ordering::Relaxed);
                }
                if playback_dropped {
                    playback_drops.fetch_add(1, Ordering::Relaxed);
                }
            }
        }) {
            Ok(watcher) => Some(watcher),
            Err(err) => {
                crate::log_warn!(
                    error = err.to_string();
                    "failed to start audio device watcher, continuing without hotplug notifications"
                );
                None
            }
        };

        Ok(Self {
            capture,
            playback,
            incoming,
            meter,
            watcher,
            capture_device_change_flags,
            capture_device_change_drops,
            playback_device_change_queued,
            playback_device_change_drops,
            capture_thread: Some(capture_thread),
            playback_thread: Some(playback_thread),
        })
    }

    pub fn notify_device_change(&self, flow: DeviceFlow) {
        let (capture_dropped, playback_dropped) = dispatch_device_change(
            flow,
            false,
            &self.capture,
            &self.capture_device_change_flags,
            &self.playback,
            &self.playback_device_change_queued,
        );
        if capture_dropped {
            self.capture_device_change_drops
                .fetch_add(1, Ordering::Relaxed);
        }
        if playback_dropped {
            self.playback_device_change_drops
                .fetch_add(1, Ordering::Relaxed);
        }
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

    /// Stops capture and ends the active voice session while allowing an in-flight
    /// disconnect cue to finish playing on the existing playback stream.
    pub fn stop_session(&self) -> Result<(), AudioError> {
        self.stop_capture()?;
        self.playback
            .try_send(PlaybackCommand::StopSession)
            .map_err(send_error)
    }

    pub fn set_member_audio(
        &self,
        overrides: Vec<(i32, MemberAudioParams)>,
    ) -> Result<(), AudioError> {
        self.playback
            .try_send(PlaybackCommand::SetMemberAudio(overrides))
            .map_err(send_error)
    }

    pub fn play_cue(
        &self,
        group: CueGroup,
        samples: Arc<[f32]>,
        gain: f32,
        bypass_deafen: bool,
    ) -> Result<(), AudioError> {
        self.playback
            .try_send(PlaybackCommand::PlayCue {
                group,
                samples,
                gain,
                bypass_deafen,
            })
            .map_err(send_error)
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
        drop(self.watcher.take());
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

#[derive(Debug, PartialEq, Eq)]
enum OpenOutcome<S> {
    Opened(S),
    Failed { permission_denied: bool },
}

fn attempt_open_stream<S, F>(
    device: &mut Option<String>,
    stage: AudioStage,
    recovery: &mut RecoveryState,
    sink: &EventSink,
    now: Instant,
    mut open: F,
) -> OpenOutcome<S>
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
            OpenOutcome::Opened(stream)
        }
        Err(err) => {
            let permission_denied = matches!(err, AudioError::PermissionDenied(_));
            let retryable = !permission_denied;
            if permission_denied {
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
            OpenOutcome::Failed { permission_denied }
        }
    }
}

enum DeviceChangeAction {
    None,
    HandleError(StreamError),
    FallbackSuspendedStream,
    FallbackSuspendedDetached,
    ScheduleRetry,
}

fn evaluate_device_change<E, F>(
    want_active: bool,
    permission_denied: bool,
    suspended: bool,
    has_stream: bool,
    take_stream_error: E,
    device: Option<&str>,
    device_exists: F,
) -> DeviceChangeAction
where
    E: FnOnce() -> Option<StreamError>,
    F: FnOnce(&str) -> bool,
{
    if !want_active || permission_denied {
        return DeviceChangeAction::None;
    }
    if has_stream {
        if let Some(error) = take_stream_error() {
            return DeviceChangeAction::HandleError(error);
        }
        if suspended && device.is_some_and(|id| !device_exists(id)) {
            DeviceChangeAction::FallbackSuspendedStream
        } else {
            DeviceChangeAction::None
        }
    } else if suspended {
        if device.is_some_and(|id| !device_exists(id)) {
            DeviceChangeAction::FallbackSuspendedDetached
        } else {
            DeviceChangeAction::None
        }
    } else {
        DeviceChangeAction::ScheduleRetry
    }
}

fn stage_label(stage: AudioStage) -> &'static str {
    match stage {
        AudioStage::Capture => "capture",
        AudioStage::Playback => "playback",
        AudioStage::Codec => "codec",
    }
}
