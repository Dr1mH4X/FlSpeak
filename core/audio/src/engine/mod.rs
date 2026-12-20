//! 音频引擎：采集与播放各占一条线程，cpal 回调只搬 `ArrayQueue`。

mod capture_loop;
mod playback_loop;
#[cfg(test)]
mod tests;

use std::sync::Arc;
use std::sync::atomic::AtomicBool;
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
