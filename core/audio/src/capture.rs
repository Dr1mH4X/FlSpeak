//! 采集侧六槽流水线：重采样 → 80 Hz 高通 → DF3 + 停顿软门 → 增益与限幅 → 联合 VAD/PTT → Opus。
//!
//! 这里不碰 cpal，也不做线程调度；线程循环在 `engine`，这样流水线可以用合成样本单测。

use std::collections::VecDeque;
use std::time::{Duration, Instant};

use crate::codec::OpusEncoder;
use crate::convert::FormatConverter;
use crate::denoise::{DF3_HOP_SAMPLES, DenoiserRuntimeMode, DenoiserSlot};
use crate::format::{
    AudioFormat, FRAME_SAMPLES_PER_CHANNEL, MAX_PACKET_BYTES, VOICE_CODEC, codec_format,
    frame_samples,
};
use crate::gain::{MicConditioner, soft_ceiling_frame};
use crate::gate::SoftNoiseGate;
use crate::hpf::HighPassFilter80Hz;
use crate::vad::{FrameMeta, HybridVad, Vad};
use crate::{AudioError, CodecError};

/// 采集缓冲上限：约 240ms。超过就丢到两帧，避免延迟累积。
pub const MAX_PENDING_FRAMES: usize = 12;
const RESYNC_FRAMES: usize = 2;
/// 自由发言开麦前保留的预卷帧数：2 帧 × 20ms = 40ms，保住清辅音起音且不触碰发送队列上限。
pub const PREROLL_FRAMES: usize = 2;

/// 开口首帧线性淡入时长：2.5ms @ 48kHz = 120 样本/声道（柔和消爆音且不切爆破辅音）。
pub const FADE_IN_FRAMES_PER_CHANNEL: usize = 120;
/// 停嘴末帧线性淡出时长：7.5ms @ 48kHz = 360 样本/声道（位于 5~10ms 区间）。
pub const FADE_OUT_FRAMES_PER_CHANNEL: usize = 360;
/// 触发编码器重置的连续静默帧阈值：2 秒（100 帧 × 20ms）。
pub const SILENCE_RESET_FRAMES: usize = 100;

/// 一帧待发送的语音包。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CapturePacket {
    pub codec: i32,
    pub data: Vec<u8>,
}

/// 发送节拍：空闲复位、稳态 +20ms、落后超过 200ms 重定位。
pub struct VoicePacer {
    next_send_at: Option<Instant>,
    frame: Duration,
    max_lag: Duration,
}

impl VoicePacer {
    pub fn new(frame: Duration) -> Self {
        Self {
            next_send_at: None,
            frame,
            max_lag: Duration::from_millis(200),
        }
    }

    pub fn is_due(&mut self, now: Instant) -> bool {
        match self.next_send_at {
            None => {
                self.next_send_at = Some(now);
                true
            }
            Some(next) => {
                if now.saturating_duration_since(next) > self.max_lag {
                    self.next_send_at = Some(now);
                    true
                } else {
                    now >= next
                }
            }
        }
    }

    pub fn due(&mut self, now: Instant, has_packet: bool) -> bool {
        if !has_packet {
            self.reset();
            return false;
        }
        self.is_due(now)
    }

    pub fn advance(&mut self) {
        if let Some(next) = self.next_send_at.take() {
            self.next_send_at = Some(next + self.frame);
        }
    }

    pub fn reset(&mut self) {
        self.next_send_at = None;
    }

    pub fn next_due_at(&self) -> Option<Instant> {
        self.next_send_at
    }
}

struct PendingPacket {
    packet: CapturePacket,
    pcm: Vec<f32>,
}

enum PendingEntry {
    Packet(PendingPacket),
    Error(AudioError),
}

fn apply_fade_in(samples: &mut [f32], channels: u16) {
    let ch = (channels as usize).max(1);
    let total_frames = samples.len() / ch;
    let fade_frames = total_frames.min(FADE_IN_FRAMES_PER_CHANNEL);
    for i in 0..fade_frames {
        let gain = i as f32 / fade_frames as f32;
        for c in 0..ch {
            samples[i * ch + c] *= gain;
        }
    }
}

fn apply_fade_out(samples: &mut [f32], channels: u16) {
    let ch = (channels as usize).max(1);
    let total_frames = samples.len() / ch;
    if total_frames == 0 {
        return;
    }
    let fade_frames = total_frames.min(FADE_OUT_FRAMES_PER_CHANNEL);
    let start_frame = total_frames - fade_frames;
    let denom = (fade_frames - 1).max(1) as f32;
    for i in 0..fade_frames {
        let gain = (fade_frames - 1 - i) as f32 / denom;
        let idx = (start_frame + i) * ch;
        for c in 0..ch {
            samples[idx + c] *= gain;
        }
    }
}

trait FrameEncoder {
    fn codec(&self) -> i32;
    fn bitrate_bps(&self) -> i32;
    fn packet_loss_perc(&self) -> u8;
    fn set_packet_loss_perc(&mut self, perc: u8);
    fn set_bitrate_bps(&mut self, bitrate_bps: i32);
    fn reset_count(&self) -> u64;
    fn reset(&mut self) -> Result<(), AudioError>;
    fn encode(&mut self, pcm: &[f32], output: &mut [u8]) -> Result<usize, AudioError>;
}

impl FrameEncoder for OpusEncoder {
    fn codec(&self) -> i32 {
        OpusEncoder::codec(self)
    }

    fn bitrate_bps(&self) -> i32 {
        OpusEncoder::bitrate_bps(self)
    }

    fn packet_loss_perc(&self) -> u8 {
        OpusEncoder::packet_loss_perc(self)
    }

    fn set_packet_loss_perc(&mut self, perc: u8) {
        OpusEncoder::set_packet_loss_perc(self, perc);
    }

    fn set_bitrate_bps(&mut self, bitrate_bps: i32) {
        OpusEncoder::set_bitrate_bps(self, bitrate_bps);
    }

    fn reset_count(&self) -> u64 {
        OpusEncoder::reset_count(self)
    }

    fn reset(&mut self) -> Result<(), AudioError> {
        OpusEncoder::reset(self)
    }

    fn encode(&mut self, pcm: &[f32], output: &mut [u8]) -> Result<usize, AudioError> {
        OpusEncoder::encode(self, pcm, output)
    }
}

pub struct CapturePipeline {
    codec: i32,
    encoder: Box<dyn FrameEncoder>,
    voice_packet_loss_perc: u8,
    hpf: HighPassFilter80Hz,
    denoiser: DenoiserSlot,
    soft_gate: SoftNoiseGate,
    conditioner: MicConditioner,
    noise_suppression: bool,
    target: AudioFormat,
    source: Option<AudioFormat>,
    converter: Option<FormatConverter>,
    converted: Vec<f32>,
    pcm: VecDeque<f32>,
    frame: Vec<f32>,
    preroll: VecDeque<Vec<f32>>,
    pending_packets: VecDeque<PendingEntry>,
    last_sent_frame: Vec<f32>,
    last_frame_faded_out: bool,
    silent_frames: usize,
    encoder_dirty: bool,
    vad: Box<dyn Vad>,
    vad_threshold: f32,
    vad_hangover_frames: usize,
    muted: bool,
    deafened: bool,
    ptt_mode: bool,
    ptt_active: bool,
    speaking: bool,
    enabled: bool,
    received_any: bool,
    too_small_streak: usize,
}

impl CapturePipeline {
    pub fn new(codec: i32) -> Result<Self, AudioError> {
        Self::with_encoder(Box::new(OpusEncoder::new(codec)?))
    }

    fn with_encoder(encoder: Box<dyn FrameEncoder>) -> Result<Self, AudioError> {
        let codec = encoder.codec();
        let target = codec_format(codec).ok_or(AudioError::UnsupportedCodec(codec))?;
        let vad = HybridVad::default();
        let vad_threshold = vad.threshold();
        let vad_hangover_frames = vad.hangover_frames() as usize;
        Ok(Self {
            codec,
            encoder,
            voice_packet_loss_perc: crate::codec::DEFAULT_VOICE_PACKET_LOSS_PERC,
            hpf: HighPassFilter80Hz::new(),
            denoiser: DenoiserSlot::new(false),
            soft_gate: SoftNoiseGate::new(),
            conditioner: MicConditioner::new(),
            noise_suppression: true,
            target,
            source: None,
            converter: None,
            converted: Vec::new(),
            pcm: VecDeque::new(),
            frame: Vec::new(),
            preroll: VecDeque::with_capacity(PREROLL_FRAMES),
            pending_packets: VecDeque::new(),
            last_sent_frame: Vec::new(),
            last_frame_faded_out: false,
            silent_frames: 0,
            encoder_dirty: false,
            vad: Box::new(vad),
            vad_threshold,
            vad_hangover_frames,
            muted: false,
            deafened: false,
            ptt_mode: false,
            ptt_active: false,
            speaking: false,
            enabled: false,
            received_any: false,
            too_small_streak: 0,
        })
    }

    pub fn codec(&self) -> i32 {
        self.codec
    }

    pub fn bitrate_bps(&self) -> i32 {
        self.encoder.bitrate_bps()
    }

    pub fn packet_loss_perc(&self) -> u8 {
        self.encoder.packet_loss_perc()
    }

    pub fn set_packet_loss_perc(&mut self, perc: u8) {
        let clamped = perc.min(100);
        self.voice_packet_loss_perc = clamped;
        self.encoder.set_packet_loss_perc(clamped);
    }

    pub fn set_bitrate_bps(&mut self, bitrate_bps: i32) {
        self.encoder.set_bitrate_bps(bitrate_bps);
    }

    pub fn set_channel_config(
        &mut self,
        codec: i32,
        bitrate_bps: Option<i32>,
    ) -> Result<(), AudioError> {
        self.set_codec(codec)?;
        if let Some(bps) = bitrate_bps {
            self.encoder.set_bitrate_bps(bps);
        }
        Ok(())
    }

    pub fn channels(&self) -> u16 {
        self.target.channels
    }

    fn should_run_denoiser(&self) -> bool {
        self.enabled && self.codec == VOICE_CODEC && self.noise_suppression
    }

    fn sync_denoiser_lifecycle(&mut self, reset_if_active: bool, drop_immediately: bool) {
        let want = self.should_run_denoiser();
        if self.denoiser.is_enabled() != want {
            self.denoiser.set_enabled(want);
            if !want && drop_immediately {
                self.denoiser.reset_for_session(true);
            }
        } else if want && reset_if_active {
            self.denoiser.reset_for_session(drop_immediately);
        }
    }

    pub fn set_noise_suppression(&mut self, enabled: bool) {
        if self.noise_suppression == enabled {
            return;
        }
        self.noise_suppression = enabled;
        self.sync_denoiser_lifecycle(false, !self.is_capturing());
        self.preroll.clear();
    }

    pub fn noise_suppression(&self) -> bool {
        self.noise_suppression
    }

    pub fn denoiser_runtime_mode(&self) -> DenoiserRuntimeMode {
        self.denoiser.runtime_mode()
    }

    #[cfg(test)]
    pub(crate) fn wait_for_denoiser_ready(&mut self, timeout: Duration) -> bool {
        self.denoiser.wait_for_load(timeout)
    }

    pub fn set_mic_gain_db(&mut self, gain_db: i32) {
        self.conditioner.set_gain_db(gain_db);
    }

    pub fn mic_gain_db(&self) -> i32 {
        self.conditioner.gain_db()
    }

    pub fn encoder_reset_count(&self) -> u64 {
        self.encoder.reset_count()
    }

    pub fn last_encoded_pcm(&self) -> &[f32] {
        &self.last_sent_frame
    }

    pub fn has_pending_packets(&self) -> bool {
        !self.pending_packets.is_empty()
    }

    pub fn has_pending_eos(&self) -> bool {
        self.pending_packets.front().is_some_and(
            |pending| matches!(pending, PendingEntry::Packet(p) if p.packet.data.is_empty()),
        )
    }

    pub fn set_vad_config(&mut self, threshold: f32, hangover_frames: usize) {
        let vad = HybridVad::with_frames(threshold, hangover_frames);
        self.vad_threshold = vad.threshold();
        self.vad_hangover_frames = vad.hangover_frames() as usize;
        self.vad = Box::new(vad);
        if !self.ptt_mode && self.speaking {
            self.finish_speaking_with_tail();
        }
    }

    pub fn vad_config(&self) -> (f32, usize) {
        (self.vad_threshold, self.vad_hangover_frames)
    }

    pub fn begin(&mut self) {
        self.pcm.clear();
        self.preroll.clear();
        self.pending_packets.clear();
        self.last_sent_frame.clear();
        self.hpf.reset();
        self.soft_gate.reset();
        self.conditioner.reset();
        self.vad.reset();
        if self.encoder_dirty {
            let _ = self.encoder.reset();
            self.encoder_dirty = false;
        }
        self.speaking = false;
        self.silent_frames = 0;
        self.last_frame_faded_out = false;
        self.enabled = true;
        self.received_any = false;
        self.sync_denoiser_lifecycle(true, true);
    }

    pub fn end(&mut self) {
        self.finish_talkspurt();
        self.enabled = false;
        self.received_any = false;
        self.sync_denoiser_lifecycle(false, true);
    }

    /// 结束当前发言段：未静音时补齐淡出尾帧与单个 EOS 尾包，采集保持开启。
    pub fn finish_talkspurt(&mut self) {
        if self.speaking {
            if self.muted || self.deafened {
                self.discard_queued_audio_for_mute();
            } else {
                self.finish_speaking_with_tail();
            }
        }
        self.reset_talkspurt_state();
    }

    /// 丢弃当前发言段尚未取走的包与缓冲样本，不补尾帧也不补 EOS。
    pub fn discard_talkspurt(&mut self) {
        self.pending_packets.clear();
        self.reset_talkspurt_state();
    }

    fn reset_talkspurt_state(&mut self) {
        self.pcm.clear();
        self.preroll.clear();
        self.denoiser.discard_retiring_backend();
        self.conditioner.reset();
        self.vad.reset();
        self.speaking = false;
        self.silent_frames = 0;
        self.last_frame_faded_out = false;
    }

    pub fn set_codec(&mut self, codec: i32) -> Result<(), AudioError> {
        if codec == self.codec {
            return Ok(());
        }
        let target = codec_format(codec).ok_or(AudioError::UnsupportedCodec(codec))?;
        let mut next_encoder: Box<dyn FrameEncoder> = Box::new(OpusEncoder::new(codec)?);
        if codec == VOICE_CODEC {
            next_encoder.set_packet_loss_perc(self.voice_packet_loss_perc);
        }
        if self.speaking {
            if self.muted || self.deafened {
                self.discard_queued_audio_for_mute();
            } else {
                self.finish_speaking_with_tail();
            }
        }
        self.encoder = next_encoder;
        self.hpf.reset();
        self.soft_gate.reset();
        self.conditioner.reset();
        self.codec = codec;
        self.target = target;
        self.source = None;
        self.converter = None;
        self.pcm.clear();
        self.preroll.clear();
        self.last_sent_frame.clear();
        self.vad.reset();
        self.speaking = false;
        self.silent_frames = 0;
        self.encoder_dirty = false;
        self.last_frame_faded_out = false;
        self.received_any = false;
        self.too_small_streak = 0;
        self.sync_denoiser_lifecycle(true, true);
        Ok(())
    }

    pub fn set_deafened(&mut self, deafened: bool) {
        let was_deafened = self.deafened;
        self.deafened = deafened;
        if deafened {
            self.discard_queued_audio_for_mute();
        } else if was_deafened && !self.muted {
            self.pcm.clear();
            self.preroll.clear();
        }
    }

    pub fn set_muted(&mut self, muted: bool) {
        let was_muted = self.muted;
        self.muted = muted;
        if muted {
            self.discard_queued_audio_for_mute();
        } else if was_muted && !self.deafened {
            self.pcm.clear();
            self.preroll.clear();
        }
    }

    pub fn set_ptt_mode(&mut self, enabled: bool) {
        if self.ptt_mode == enabled {
            return;
        }
        if self.speaking {
            if self.muted || self.deafened {
                self.discard_queued_audio_for_mute();
            } else {
                self.finish_speaking_with_tail();
            }
        }
        self.ptt_mode = enabled;
        self.ptt_active = false;
        self.vad.reset();
        self.pcm.clear();
        self.preroll.clear();
        self.speaking = false;
    }

    pub fn set_ptt_active(&mut self, active: bool) {
        self.ptt_active = active;
        if !active {
            if self.speaking {
                if self.muted || self.deafened {
                    self.discard_queued_audio_for_mute();
                } else {
                    self.finish_speaking_with_tail();
                }
            }
            self.speaking = false;
            self.pcm.clear();
            self.preroll.clear();
        }
    }

    pub fn is_speaking(&self) -> bool {
        self.speaking && !self.muted
    }

    /// 采集链路是否真的在收样本：静音、聋听或未启动时电平应归零。
    pub fn is_capturing(&self) -> bool {
        self.enabled && !self.muted && !self.deafened
    }

    /// 缓冲是否已攒满一帧完整的 20ms PCM，或队列中存在待送出的收尾/Pre-roll 包。
    pub fn has_ready_frame(&self) -> bool {
        !self.pending_packets.is_empty()
            || (self.is_capturing()
                && self.received_any
                && self.pcm.len() >= frame_samples(self.target.channels))
    }

    /// 当前是否正处于主动发包阶段（PTT 按下或 VAD 语音段内）。
    pub fn is_transmitting(&self) -> bool {
        self.is_capturing()
            && if self.ptt_mode {
                self.ptt_active
            } else {
                self.speaking
            }
    }

    /// 追加设备原生格式的采集样本。
    pub fn push_capture(&mut self, samples: &[f32], source: AudioFormat) {
        if !self.enabled || self.muted || self.deafened || samples.is_empty() {
            return;
        }
        if self.source != Some(source) {
            self.source = Some(source);
            self.converter = Some(FormatConverter::new(source, self.target));
            self.converted.clear();
        }
        let Some(converter) = &mut self.converter else {
            return;
        };
        self.converted.clear();
        converter.process(samples, &mut self.converted);
        if self.converted.is_empty() {
            return;
        }
        self.pcm.extend(self.converted.iter().copied());
        self.received_any = true;

        let channels = (self.target.channels as usize).max(1);
        let frame_len = frame_samples(self.target.channels);
        let max = MAX_PENDING_FRAMES * frame_len;
        if self.pcm.len() > max {
            let keep = RESYNC_FRAMES * frame_len;
            let drop = self.pcm.len() - keep;
            let aligned_drop = drop - (drop % channels);
            self.pcm.drain(..aligned_drop);
        }
    }

    fn active_denoiser_lookahead_frames(&self) -> usize {
        if self.codec == VOICE_CODEC {
            self.denoiser.active_lookahead_samples()
        } else {
            0
        }
    }

    /// 固定前段槽位：
    /// - `Codec 4`：拆为两个 10 ms（480 样本）子帧依次执行 80 Hz 高通 → DF3 → 停顿软噪声门，
    ///   20 ms 边界取两个子帧有效 `lsnr` 最大值作为 `FrameMeta`；随后统一经 `MicConditioner` 增益限幅。
    /// - `Codec 5`：自动旁路高通、DF3 与停顿软噪声门，保留 `MicConditioner` 立体声增益与联动限幅。
    fn process_frontend_slots(&mut self, frame: &mut [f32], active_samples: usize) -> FrameMeta {
        let active = active_samples.min(frame.len());
        let meta = if self.codec == VOICE_CODEC {
            let mut first_lsnr = None;
            let mut second_lsnr = None;
            let mut total_elapsed = Duration::ZERO;
            let total_subframes = frame.len() / DF3_HOP_SAMPLES;
            let subframes_needed = active.div_ceil(DF3_HOP_SAMPLES).min(total_subframes);
            for (idx, subframe) in frame
                .as_chunks_mut::<DF3_HOP_SAMPLES>()
                .0
                .iter_mut()
                .take(subframes_needed)
                .enumerate()
            {
                self.hpf.process(subframe);
                let (lsnr, elapsed) = self.denoiser.process_subframe(subframe);
                total_elapsed += elapsed;
                self.soft_gate.process_subframe(subframe, lsnr);
                if idx == 0 {
                    first_lsnr = lsnr;
                } else if idx == 1 {
                    second_lsnr = lsnr;
                }
            }
            if subframes_needed == total_subframes && total_subframes > 0 {
                self.denoiser.record_frame_elapsed(total_elapsed);
            }
            FrameMeta::from_subframe_lsnrs(first_lsnr, second_lsnr)
        } else {
            self.denoiser.poll_loader();
            FrameMeta::default()
        };

        self.conditioner
            .process(&mut frame[..active], self.target.channels);
        meta
    }

    fn encode_pcm_frame(&mut self, frame: &mut [f32]) -> Result<Option<CapturePacket>, AudioError> {
        soft_ceiling_frame(frame, self.target.channels);
        let mut packet = [0u8; MAX_PACKET_BYTES];
        let written = match self.encoder.encode(frame, &mut packet) {
            Ok(written) => {
                self.too_small_streak = 0;
                self.encoder_dirty = true;
                written
            }
            Err(AudioError::Codec(CodecError::BufferTooSmall { capacity: 0, .. })) => {
                crate::log_error!(
                    "encode output buffer capacity is 0, verify capture initialization"
                );
                return Err(AudioError::Codec(CodecError::BufferTooSmall {
                    capacity: 0,
                    max_data_bytes: MAX_PACKET_BYTES,
                }));
            }
            Err(AudioError::Codec(CodecError::BufferTooSmall {
                capacity,
                max_data_bytes,
            })) => {
                crate::log_warn!(capacity = capacity, max_data_bytes = max_data_bytes; "opus frame exceeded budget, degrading");
                self.too_small_streak += 1;
                if self.too_small_streak >= 50 {
                    return Err(AudioError::Codec(CodecError::BufferTooSmall {
                        capacity,
                        max_data_bytes,
                    }));
                }
                return Ok(None);
            }
            Err(err) => return Err(err),
        };
        Ok(Some(CapturePacket {
            codec: self.codec,
            data: packet[..written].to_vec(),
        }))
    }

    fn push_pending_packet(&mut self, packet: CapturePacket, pcm: Vec<f32>) {
        self.pending_packets
            .push_back(PendingEntry::Packet(PendingPacket { packet, pcm }));
    }

    fn push_pending_eos(&mut self) {
        self.pending_packets
            .push_back(PendingEntry::Packet(PendingPacket {
                packet: CapturePacket {
                    codec: self.codec,
                    data: Vec::new(),
                },
                pcm: Vec::new(),
            }));
    }

    fn pop_pending_entry(&mut self) -> Option<Result<CapturePacket, AudioError>> {
        self.pending_packets.pop_front().map(|entry| match entry {
            PendingEntry::Packet(pending) => {
                if !pending.pcm.is_empty() {
                    self.last_sent_frame = pending.pcm;
                }
                Ok(pending.packet)
            }
            PendingEntry::Error(err) => Err(err),
        })
    }

    fn encode_tail_frame(&mut self, tail: &mut [f32]) -> bool {
        match self.encode_pcm_frame(tail) {
            Ok(Some(pkt)) => {
                self.push_pending_packet(pkt, tail.to_vec());
                true
            }
            Ok(None) => true,
            Err(err) => {
                self.pending_packets.push_back(PendingEntry::Error(err));
                false
            }
        }
    }

    fn discard_queued_audio_for_mute(&mut self) {
        let had_eos = self
            .pending_packets
            .iter()
            .any(|entry| matches!(entry, PendingEntry::Packet(p) if p.packet.data.is_empty()));
        self.pending_packets.clear();
        if self.speaking || had_eos {
            self.push_pending_eos();
        }
        self.pcm.clear();
        self.preroll.clear();
        self.denoiser.discard_retiring_backend();
        self.conditioner.reset();
        self.vad.reset();
        self.speaking = false;
        self.silent_frames = 0;
        self.last_frame_faded_out = false;
        self.ptt_active = false;
    }

    fn finish_speaking_with_tail(&mut self) {
        if !self.speaking {
            return;
        }
        self.speaking = false;
        self.silent_frames = 0;
        let was_faded_out = std::mem::replace(&mut self.last_frame_faded_out, false);

        if !was_faded_out {
            let needed = frame_samples(self.target.channels);
            let ch = (self.target.channels as usize).max(1);
            // DF3 稳态输出带有 30 ms 前瞻延迟；松手收尾时需一并补零冲刷前瞻缓冲，保住末音节并平滑淡出。
            let lookahead_frames = self.active_denoiser_lookahead_frames();
            let total_frames = self.pcm.len() / ch + lookahead_frames;
            let full_frames = total_frames / FRAME_SAMPLES_PER_CHANNEL;
            let rem_frames = total_frames % FRAME_SAMPLES_PER_CHANNEL;
            let mut tail = std::mem::take(&mut self.frame);
            let mut encode_ok = true;

            for idx in 0..full_frames {
                tail.clear();
                let available = self.pcm.len().min(needed);
                tail.extend(self.pcm.drain(..available));
                tail.resize(needed, 0.0);
                let len = tail.len();
                let _ = self.process_frontend_slots(&mut tail, len);
                if idx + 1 == full_frames && rem_frames == 0 {
                    apply_fade_out(&mut tail, self.target.channels);
                }
                if !self.encode_tail_frame(&mut tail) {
                    encode_ok = false;
                    break;
                }
            }

            if encode_ok && rem_frames > 0 {
                tail.clear();
                let count = rem_frames * ch;
                let available = self.pcm.len().min(count);
                tail.extend(self.pcm.drain(..available));
                tail.resize(needed, 0.0);
                let _ = self.process_frontend_slots(&mut tail, count);
                tail[count..].fill(0.0);
                apply_fade_out(&mut tail[..count], self.target.channels);
                let _ = self.encode_tail_frame(&mut tail);
            } else if encode_ok && full_frames == 0 {
                let last_sample = self
                    .pending_packets
                    .iter()
                    .rev()
                    .find_map(|entry| match entry {
                        PendingEntry::Packet(p) if !p.pcm.is_empty() => Some(p.pcm.as_slice()),
                        _ => None,
                    })
                    .unwrap_or(self.last_sent_frame.as_slice());
                if last_sample.len() >= ch {
                    tail.clear();
                    tail.resize(needed, 0.0);
                    let base_offset = last_sample.len() - ch;
                    let fade_frames = FADE_OUT_FRAMES_PER_CHANNEL.min(FRAME_SAMPLES_PER_CHANNEL);
                    let denom = (fade_frames - 1).max(1) as f32;
                    for i in 0..fade_frames {
                        let gain = (fade_frames - 1 - i) as f32 / denom;
                        for c in 0..ch {
                            tail[i * ch + c] = last_sample[base_offset + c] * gain;
                        }
                    }
                    let _ = self.encode_tail_frame(&mut tail);
                }
            }

            tail.clear();
            self.frame = tail;
        }

        self.pcm.clear();
        self.preroll.clear();
        self.push_pending_eos();
    }

    /// 产出下一帧完整 20ms 语音包（或收尾 EOS 空包）；样本未凑满 20ms 时等待下一批采集，绝不补零。
    pub fn take_packet(&mut self) -> Result<Option<CapturePacket>, AudioError> {
        if let Some(pending) = self.pop_pending_entry() {
            return pending.map(Some);
        }

        if !self.enabled || self.muted || self.deafened || !self.received_any {
            if self.muted || self.deafened {
                self.pcm.clear();
                self.preroll.clear();
            }
            return Ok(None);
        }

        let needed = frame_samples(self.target.channels);
        if self.pcm.len() < needed {
            return Ok(None);
        }

        let mut frame = std::mem::take(&mut self.frame);
        frame.clear();
        frame.extend(self.pcm.drain(..needed));
        let len = frame.len();
        let meta = self.process_frontend_slots(&mut frame, len);

        let should_send = if self.ptt_mode {
            self.ptt_active
        } else {
            self.vad.is_speech(&frame, meta)
        };

        if !should_send {
            if !self.ptt_mode {
                let mut slot = if self.preroll.len() >= PREROLL_FRAMES {
                    self.preroll.pop_front().unwrap_or_default()
                } else {
                    Vec::with_capacity(needed)
                };
                slot.clear();
                slot.extend_from_slice(&frame);
                self.preroll.push_back(slot);
            }
            let result = if self.speaking {
                self.speaking = false;
                self.silent_frames = 1;
                let was_faded_out = std::mem::replace(&mut self.last_frame_faded_out, false);
                if !was_faded_out {
                    apply_fade_out(&mut frame, self.target.channels);
                    if let Some(pkt) = self.encode_pcm_frame(&mut frame)? {
                        self.push_pending_packet(pkt, frame.clone());
                    }
                }
                self.push_pending_eos();
                match self.pop_pending_entry() {
                    Some(Ok(packet)) => Some(packet),
                    Some(Err(err)) => {
                        frame.clear();
                        self.frame = frame;
                        return Err(err);
                    }
                    None => None,
                }
            } else {
                self.silent_frames = self.silent_frames.saturating_add(1);
                None
            };
            frame.clear();
            self.frame = frame;
            return Ok(result);
        }

        if !self.speaking {
            if self.encoder_dirty && self.silent_frames > SILENCE_RESET_FRAMES {
                self.encoder.reset()?;
            }
            self.speaking = true;
            self.silent_frames = 0;
            self.last_frame_faded_out = false;

            if !self.ptt_mode && !self.preroll.is_empty() {
                let mut preroll_frames = std::mem::take(&mut self.preroll);
                let mut applied_fade_in = false;
                while let Some(mut preroll) = preroll_frames.pop_front() {
                    if preroll.len() != needed {
                        continue;
                    }
                    if !applied_fade_in {
                        apply_fade_in(&mut preroll, self.target.channels);
                        applied_fade_in = true;
                    }
                    if let Some(pkt) = self.encode_pcm_frame(&mut preroll)? {
                        self.push_pending_packet(pkt, preroll);
                    }
                }

                if !applied_fade_in {
                    apply_fade_in(&mut frame, self.target.channels);
                }
                if self.vad.is_last_hangover_frame() {
                    apply_fade_out(&mut frame, self.target.channels);
                    self.last_frame_faded_out = true;
                }
                if let Some(pkt) = self.encode_pcm_frame(&mut frame)? {
                    self.push_pending_packet(pkt, frame.clone());
                }

                frame.clear();
                self.frame = frame;

                return match self.pop_pending_entry() {
                    Some(entry) => entry.map(Some),
                    None => Ok(None),
                };
            }

            self.preroll.clear();
            apply_fade_in(&mut frame, self.target.channels);
            if !self.ptt_mode && self.vad.is_last_hangover_frame() {
                apply_fade_out(&mut frame, self.target.channels);
                self.last_frame_faded_out = true;
            }
            let pkt = self.encode_pcm_frame(&mut frame)?;
            if pkt.is_some() {
                self.last_sent_frame.clear();
                self.last_sent_frame.extend_from_slice(&frame);
            }
            frame.clear();
            self.frame = frame;
            return Ok(pkt);
        }

        if self.last_frame_faded_out {
            apply_fade_in(&mut frame, self.target.channels);
            self.last_frame_faded_out = false;
        }
        if !self.ptt_mode && self.vad.is_last_hangover_frame() {
            apply_fade_out(&mut frame, self.target.channels);
            self.last_frame_faded_out = true;
        }
        let pkt = self.encode_pcm_frame(&mut frame)?;
        if pkt.is_some() {
            self.last_sent_frame.clear();
            self.last_sent_frame.extend_from_slice(&frame);
        }
        frame.clear();
        self.frame = frame;
        Ok(pkt)
    }
}

impl Default for VoicePacer {
    fn default() -> Self {
        Self::new(Duration::from_millis(crate::format::FRAME_MS))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::format::{
        FRAME_SAMPLES_PER_CHANNEL, MUSIC_CODEC, OPUS_MONO, OPUS_STEREO, VOICE_CODEC,
    };
    use std::sync::{Arc, Mutex};

    #[derive(Default)]
    struct TestEncoderState {
        fail_next: bool,
        budget: Option<usize>,
    }

    struct TestEncoder {
        inner: OpusEncoder,
        state: Arc<Mutex<TestEncoderState>>,
    }

    impl TestEncoder {
        fn new(codec: i32) -> (Self, Arc<Mutex<TestEncoderState>>) {
            let state = Arc::new(Mutex::new(TestEncoderState::default()));
            (
                Self {
                    inner: OpusEncoder::new(codec).unwrap(),
                    state: Arc::clone(&state),
                },
                state,
            )
        }
    }

    impl FrameEncoder for TestEncoder {
        fn codec(&self) -> i32 {
            self.inner.codec()
        }

        fn bitrate_bps(&self) -> i32 {
            self.inner.bitrate_bps()
        }

        fn packet_loss_perc(&self) -> u8 {
            self.inner.packet_loss_perc()
        }

        fn set_packet_loss_perc(&mut self, perc: u8) {
            self.inner.set_packet_loss_perc(perc);
        }

        fn set_bitrate_bps(&mut self, bitrate_bps: i32) {
            self.inner.set_bitrate_bps(bitrate_bps);
        }

        fn reset_count(&self) -> u64 {
            self.inner.reset_count()
        }

        fn reset(&mut self) -> Result<(), AudioError> {
            self.inner.reset()
        }

        fn encode(&mut self, pcm: &[f32], output: &mut [u8]) -> Result<usize, AudioError> {
            let (fail_next, budget) = {
                let mut state = match self.state.lock() {
                    Ok(guard) => guard,
                    Err(poisoned) => poisoned.into_inner(),
                };
                let fail_next = state.fail_next;
                state.fail_next = false;
                (fail_next, state.budget)
            };
            if fail_next {
                return Err(CodecError::Opus("injected encode failure".into()).into());
            }
            match budget {
                Some(limit) => {
                    let capped = limit.min(output.len());
                    self.inner.encode(pcm, &mut output[..capped])
                }
                None => self.inner.encode(pcm, output),
            }
        }
    }

    fn speech_wave(channels: u16, amplitude: f32) -> Vec<f32> {
        let ch = channels as usize;
        let mut out = Vec::with_capacity(FRAME_SAMPLES_PER_CHANNEL * ch);
        for i in 0..FRAME_SAMPLES_PER_CHANNEL {
            let t = i as f32 / 48_000.0;
            let base = (2.0 * std::f32::consts::PI * 180.0 * t).sin()
                + 0.55 * (2.0 * std::f32::consts::PI * 360.0 * t).sin()
                + 0.3 * (2.0 * std::f32::consts::PI * 540.0 * t).sin();
            let sample = (base * 0.55 * amplitude).clamp(-1.0, 1.0);
            for _ in 0..ch {
                out.push(sample);
            }
        }
        out
    }

    fn loud_frame(channels: u16) -> Vec<f32> {
        speech_wave(channels, 0.55)
    }

    fn passthrough_voice_pipeline() -> CapturePipeline {
        let mut pipeline = CapturePipeline::new(VOICE_CODEC).unwrap();
        pipeline.set_noise_suppression(false);
        pipeline
    }

    #[test]
    fn pacer_idle_reset_and_relocate() {
        let mut pacer = VoicePacer::default();
        let t0 = Instant::now();
        assert!(pacer.due(t0, true));
        pacer.advance();
        assert!(!pacer.due(t0 + Duration::from_millis(5), true));
        assert!(!pacer.due(t0 + Duration::from_millis(5), false));
        assert!(pacer.due(t0 + Duration::from_millis(10), true));
        pacer.advance();
        let late = t0 + Duration::from_millis(250);
        assert!(pacer.due(late, true));
    }

    #[test]
    fn voice_pipeline_encodes_one_frame() {
        let mut pipeline = passthrough_voice_pipeline();
        pipeline.begin();
        pipeline.push_capture(&loud_frame(1), OPUS_MONO);
        let packet = pipeline
            .take_packet()
            .unwrap()
            .expect("should produce a voice packet");
        assert_eq!(packet.codec, VOICE_CODEC);
        assert!(!packet.data.is_empty());
        assert!(packet.data.len() < MAX_PACKET_BYTES);
    }

    #[test]
    fn music_pipeline_encodes_stereo() {
        let mut pipeline = CapturePipeline::new(MUSIC_CODEC).unwrap();
        pipeline.begin();
        pipeline.push_capture(&loud_frame(2), OPUS_STEREO);
        let packet = pipeline
            .take_packet()
            .unwrap()
            .expect("should produce a music packet");
        assert_eq!(packet.codec, MUSIC_CODEC);
    }

    #[test]
    fn music_talkspurts_fit_transport_and_decode_after_ptt_resets() {
        let mut pipeline = CapturePipeline::new(MUSIC_CODEC).unwrap();
        pipeline.begin();
        pipeline.set_ptt_mode(true);
        let samples: Vec<f32> = (0..frame_samples(2))
            .map(|index| (index as f32 * 0.0007).sin() * 0.92)
            .collect();
        let mut decoder = crate::codec::OpusDecoder::new().unwrap();
        let mut decoded = vec![0.0f32; crate::format::MAX_OPUS_SAMPLES];
        for _ in 0..3 {
            pipeline.set_ptt_active(true);
            pipeline.push_capture(&samples, OPUS_STEREO);
            let packet = pipeline.take_packet().unwrap().unwrap();
            assert!(packet.data.len() <= 484);
            assert_eq!(
                decoder.decode_normal(&packet.data, &mut decoded).unwrap(),
                FRAME_SAMPLES_PER_CHANNEL
            );
            pipeline.set_ptt_active(false);
            let tail = pipeline
                .take_packet()
                .unwrap()
                .expect("should produce a fade-out tail frame");
            assert!(tail.data.len() <= 484);
            assert_eq!(
                decoder.decode_normal(&tail.data, &mut decoded).unwrap(),
                FRAME_SAMPLES_PER_CHANNEL
            );
            let eos = pipeline
                .take_packet()
                .unwrap()
                .expect("should produce an EOS tail packet");
            assert!(eos.data.is_empty());
            assert!(pipeline.take_packet().unwrap().is_none());
        }
    }

    #[test]
    fn muted_pipeline_does_not_send() {
        let mut pipeline = passthrough_voice_pipeline();
        pipeline.begin();
        pipeline.push_capture(&loud_frame(1), OPUS_MONO);
        pipeline.set_muted(true);
        assert!(pipeline.take_packet().unwrap().is_none());
        pipeline.set_muted(false);
        // 解静音后必须等新样本，不能补发静音期间的音频。
        assert!(pipeline.take_packet().unwrap().is_none());
        pipeline.push_capture(&loud_frame(1), OPUS_MONO);
        assert!(pipeline.take_packet().unwrap().is_some());
    }

    #[test]
    fn deafen_blocks_transmit() {
        let mut pipeline = passthrough_voice_pipeline();
        pipeline.begin();
        pipeline.push_capture(&loud_frame(1), OPUS_MONO);
        pipeline.set_deafened(true);
        assert!(pipeline.take_packet().unwrap().is_none());
        pipeline.set_deafened(false);
        pipeline.push_capture(&loud_frame(1), OPUS_MONO);
        assert!(pipeline.take_packet().unwrap().is_some());
    }

    #[test]
    fn ptt_mode_ignores_vad_until_pressed() {
        let mut pipeline = passthrough_voice_pipeline();
        pipeline.begin();
        pipeline.set_ptt_mode(true);
        pipeline.push_capture(&loud_frame(1), OPUS_MONO);
        assert!(pipeline.take_packet().unwrap().is_none());

        pipeline.set_ptt_active(true);
        pipeline.push_capture(&loud_frame(1), OPUS_MONO);
        assert!(pipeline.take_packet().unwrap().is_some());
    }

    #[test]
    fn codec_switch_rebuilds_encoder_and_target() {
        let mut pipeline = passthrough_voice_pipeline();
        assert_eq!(pipeline.channels(), 1);
        pipeline.set_codec(MUSIC_CODEC).unwrap();
        assert_eq!(pipeline.channels(), 2);
        assert_eq!(pipeline.codec(), MUSIC_CODEC);
        pipeline.begin();
        pipeline.push_capture(&loud_frame(2), OPUS_STEREO);
        assert!(pipeline.take_packet().unwrap().is_some());
    }

    #[test]
    fn unsupported_codec_is_rejected() {
        assert!(matches!(
            CapturePipeline::new(3),
            Err(AudioError::UnsupportedCodec(3))
        ));
    }

    #[test]
    fn buffer_is_bounded() {
        let mut pipeline = passthrough_voice_pipeline();
        pipeline.begin();
        pipeline.set_ptt_mode(true);
        pipeline.set_ptt_active(true);
        for _ in 0..40 {
            pipeline.push_capture(&loud_frame(1), OPUS_MONO);
        }
        let mut emitted = 0;
        while let Some(pkt) = pipeline.take_packet().unwrap() {
            if !pkt.data.is_empty() {
                emitted += 1;
            }
        }
        assert!(
            (1..=12).contains(&emitted),
            "a 40-frame burst must stay bounded to ~240 ms of buffered audio, emitted={emitted}"
        );
    }

    #[test]
    fn partial_frames_wait_without_zero_padding_and_keep_phase() {
        let mut pipeline = passthrough_voice_pipeline();
        pipeline.begin();
        pipeline.set_ptt_mode(true);
        pipeline.set_ptt_active(true);

        // 模拟 512 样本回调（约 10.67ms），不足 960 样本时绝不补零发包。
        let first_half: Vec<f32> = (0..512).map(|i| (i as f32 * 0.03).sin() * 0.5).collect();
        pipeline.push_capture(&first_half, OPUS_MONO);
        assert!(!pipeline.has_ready_frame());
        assert!(pipeline.take_packet().unwrap().is_none());

        // 第二批到达后，512 + 512 = 1024 >= 960，产出完整 20ms 包且保留余下 64 样本。
        let second_half: Vec<f32> = (512..1024).map(|i| (i as f32 * 0.03).sin() * 0.5).collect();
        pipeline.push_capture(&second_half, OPUS_MONO);
        assert!(pipeline.has_ready_frame());
        let packet = pipeline
            .take_packet()
            .unwrap()
            .expect("should produce a packet after 20 ms");

        // The remaining 64 samples plus 896 new samples complete exactly one more frame.
        let continuation: Vec<f32> = (1024..1920)
            .map(|i| (i as f32 * 0.03).sin() * 0.5)
            .collect();
        pipeline.push_capture(&continuation, OPUS_MONO);
        assert!(pipeline.has_ready_frame());
        assert!(pipeline.take_packet().unwrap().is_some());
        assert!(pipeline.take_packet().unwrap().is_none());

        let mut decoder = crate::codec::OpusDecoder::new().unwrap();
        let mut decoded = vec![0.0f32; crate::format::MAX_OPUS_SAMPLES];
        let decoded_samples = decoder.decode_normal(&packet.data, &mut decoded).unwrap();
        assert_eq!(decoded_samples, FRAME_SAMPLES_PER_CHANNEL);
    }

    #[test]
    fn silent_frame_does_not_discard_samples_of_next_frame() {
        let mut pipeline = passthrough_voice_pipeline();
        pipeline.begin();
        // 推入 960 个静音 + 960 个有效语音：第一帧静音不应清空第二帧样本。
        let mut samples = vec![0.0; FRAME_SAMPLES_PER_CHANNEL];
        samples.extend(loud_frame(1));
        pipeline.push_capture(&samples, OPUS_MONO);

        assert!(pipeline.take_packet().unwrap().is_none());
        // The speech frame triggers VAD and emits the retained preroll plus the trigger frame.
        assert!(pipeline.take_packet().unwrap().is_some());
        assert!(pipeline.take_packet().unwrap().is_some());
        assert!(pipeline.take_packet().unwrap().is_none());
    }

    #[test]
    fn vad_config_updates_threshold_and_hangover_frames() {
        let mut pipeline = passthrough_voice_pipeline();
        pipeline.set_noise_suppression(false);
        pipeline.begin();
        // 提高门限到 0.5、hangover 为 2 帧：使用 400 Hz 语音频带信号避免被 80 Hz 高通滤除。
        pipeline.set_vad_config(0.5, 2);
        let tone = |amp: f32| -> Vec<f32> {
            (0..FRAME_SAMPLES_PER_CHANNEL)
                .map(|i| (std::f32::consts::TAU * 400.0 * i as f32 / 48_000.0).sin() * amp)
                .collect()
        };
        let below = tone(0.4); // 平均绝对振幅约 0.255 < 0.5
        let above = tone(0.95); // 平均绝对振幅约 0.605 > 0.5
        let quiet = vec![0.0; FRAME_SAMPLES_PER_CHANNEL];

        pipeline.push_capture(&below, OPUS_MONO);
        assert!(pipeline.take_packet().unwrap().is_none());

        pipeline.push_capture(&above, OPUS_MONO);
        let preroll = pipeline.take_packet().unwrap().expect("pre-roll frame");
        assert!(!preroll.data.is_empty());
        let trigger = pipeline.take_packet().unwrap().expect("trigger frame");
        assert!(!trigger.data.is_empty());
        assert!(pipeline.take_packet().unwrap().is_none());

        pipeline.push_capture(&quiet, OPUS_MONO);
        let h1 = pipeline.take_packet().unwrap().expect("hangover 1");
        assert!(!h1.data.is_empty());

        pipeline.push_capture(&quiet, OPUS_MONO);
        let h2 = pipeline.take_packet().unwrap().expect("hangover 2");
        assert!(!h2.data.is_empty());

        pipeline.push_capture(&quiet, OPUS_MONO);
        let eos = pipeline.take_packet().unwrap().expect("EOS after hangover");
        assert!(eos.data.is_empty());
        assert!(pipeline.take_packet().unwrap().is_none());
    }

    #[test]
    fn vad_ptt_and_mute_emit_fade_out_tail_and_single_eos_packet() {
        // 1. VAD 挂断：末帧做线性淡出，随后紧跟 1 个 0 字节 EOS 尾包。
        let mut vad_pipeline = passthrough_voice_pipeline();
        vad_pipeline.begin();
        vad_pipeline.set_vad_config(0.015, 1);
        let quiet = vec![0.0; FRAME_SAMPLES_PER_CHANNEL];
        vad_pipeline.push_capture(&loud_frame(1), OPUS_MONO);
        assert!(vad_pipeline.take_packet().unwrap().is_some());

        let mut vad_packets = Vec::new();
        let mut last_non_eos_pcm = Vec::new();
        for _ in 0..5 {
            vad_pipeline.push_capture(&quiet, OPUS_MONO);
            while let Some(pkt) = vad_pipeline.take_packet().unwrap() {
                if !pkt.data.is_empty() {
                    last_non_eos_pcm = vad_pipeline.last_encoded_pcm().to_vec();
                }
                let is_eos = pkt.data.is_empty();
                vad_packets.push(pkt);
                if is_eos {
                    break;
                }
            }
            if vad_packets.last().is_some_and(|p| p.data.is_empty()) {
                break;
            }
        }
        assert!(
            vad_packets.len() >= 2,
            "should produce a hang-up fade-out tail and an EOS packet"
        );
        assert!(
            vad_packets.last().is_some_and(|p| p.data.is_empty()),
            "should produce a zero-byte EOS tail packet"
        );
        assert!(
            last_non_eos_pcm[FRAME_SAMPLES_PER_CHANNEL - 1].abs() < 1e-5,
            "the VAD hang-up tail should fade to zero"
        );
        assert!(vad_pipeline.take_packet().unwrap().is_none());

        // 2. PTT 松开（包含已采入缓冲的 1 帧和队列无剩余样本两种情况）。
        let mut ptt_pipeline = passthrough_voice_pipeline();
        ptt_pipeline.begin();
        ptt_pipeline.set_ptt_mode(true);
        ptt_pipeline.set_ptt_active(true);
        ptt_pipeline.push_capture(&loud_frame(1), OPUS_MONO);
        ptt_pipeline.push_capture(&loud_frame(1), OPUS_MONO);
        let first = ptt_pipeline
            .take_packet()
            .unwrap()
            .expect("PTT first packet");
        assert!(!first.data.is_empty());

        ptt_pipeline.set_ptt_active(false);
        let ptt_tail = ptt_pipeline
            .take_packet()
            .unwrap()
            .expect("PTT fade-out tail frame");
        assert!(!ptt_tail.data.is_empty());
        assert!(
            ptt_pipeline.last_encoded_pcm()[FRAME_SAMPLES_PER_CHANNEL - 1].abs() < 1e-5,
            "the PTT fade-out tail should decay to zero"
        );
        let ptt_eos = ptt_pipeline
            .take_packet()
            .unwrap()
            .expect("PTT EOS tail packet");
        assert!(ptt_eos.data.is_empty());
        assert!(ptt_pipeline.take_packet().unwrap().is_none());

        // 缓冲为空时松开 PTT 仍应补发淡出尾帧与 1 个 EOS 包。
        ptt_pipeline.set_ptt_active(true);
        ptt_pipeline.push_capture(&loud_frame(1), OPUS_MONO);
        assert!(ptt_pipeline.take_packet().unwrap().is_some());
        ptt_pipeline.set_ptt_active(false);
        let synth_tail = ptt_pipeline
            .take_packet()
            .unwrap()
            .expect("synthesized fade-out tail frame");
        assert!(!synth_tail.data.is_empty());
        assert!(ptt_pipeline.last_encoded_pcm()[FRAME_SAMPLES_PER_CHANNEL - 1].abs() < 1e-5);
        let synth_eos = ptt_pipeline
            .take_packet()
            .unwrap()
            .expect("EOS packet after synthesis");
        assert!(synth_eos.data.is_empty());
        assert!(ptt_pipeline.take_packet().unwrap().is_none());

        // 3. 静音或聋听打断通话：立即丢弃待编码的 PCM 与预录缓冲，只输出单个 0 字节 EOS 包。
        for use_deafen in [false, true] {
            let mut mute_pipeline = passthrough_voice_pipeline();
            mute_pipeline.begin();
            mute_pipeline.push_capture(&loud_frame(1), OPUS_MONO);
            assert!(mute_pipeline.take_packet().unwrap().is_some());
            mute_pipeline.push_capture(&loud_frame(1), OPUS_MONO);
            if use_deafen {
                mute_pipeline.set_deafened(true);
            } else {
                mute_pipeline.set_muted(true);
            }
            let mute_eos = mute_pipeline
                .take_packet()
                .unwrap()
                .expect("muted input should emit only an EOS packet");
            assert!(mute_eos.data.is_empty());
            assert!(mute_pipeline.take_packet().unwrap().is_none());
        }
    }

    #[test]
    fn ptt_release_encodes_all_buffered_frames_and_partial_tail_before_eos() {
        let mut pipeline = passthrough_voice_pipeline();
        pipeline.begin();
        pipeline.set_ptt_mode(true);
        pipeline.set_ptt_active(true);

        // 推入 3 个完整帧 + 半帧残留（480 样本），只先取出第 1 帧，保留 2.5 帧在缓冲中。
        let mut partial = loud_frame(1);
        partial.truncate(FRAME_SAMPLES_PER_CHANNEL / 2);
        for _ in 0..3 {
            pipeline.push_capture(&loud_frame(1), OPUS_MONO);
        }
        pipeline.push_capture(&partial, OPUS_MONO);
        assert!(pipeline.take_packet().unwrap().is_some());

        pipeline.set_ptt_active(false);
        let mut emitted = Vec::new();
        while let Some(pkt) = pipeline.take_packet().unwrap() {
            emitted.push(pkt);
        }
        // 剩余 2 个完整帧 + 1 个部分尾帧 + 1 个 EOS。
        assert_eq!(emitted.len(), 4);
        assert!(emitted[..3].iter().all(|p| !p.data.is_empty()));
        assert!(emitted[3].data.is_empty());
    }

    #[test]
    fn vad_reconfigure_drains_buffered_speech_without_replaying_after_eos() {
        let mut pipeline = passthrough_voice_pipeline();
        pipeline.set_noise_suppression(false);
        pipeline.begin();
        pipeline.set_vad_config(0.015, 2);

        for _ in 0..3 {
            pipeline.push_capture(&loud_frame(1), OPUS_MONO);
        }
        assert!(pipeline.take_packet().unwrap().is_some());
        pipeline.set_vad_config(0.02, 2);

        let mut packets = Vec::new();
        while let Some(pkt) = pipeline.take_packet().unwrap() {
            packets.push(pkt);
        }
        assert_eq!(packets.len(), 3);
        assert!(!packets[0].data.is_empty());
        assert!(!packets[1].data.is_empty());
        assert!(packets[2].data.is_empty());
        assert!(pipeline.take_packet().unwrap().is_none());
    }

    #[test]
    fn end_and_codec_switch_emit_faded_tail_before_eos() {
        let mut end_pipeline = passthrough_voice_pipeline();
        end_pipeline.begin();
        end_pipeline.set_ptt_mode(true);
        end_pipeline.set_ptt_active(true);
        end_pipeline.push_capture(&loud_frame(1), OPUS_MONO);
        assert!(end_pipeline.take_packet().unwrap().is_some());
        end_pipeline.push_capture(&loud_frame(1), OPUS_MONO);
        end_pipeline.end();
        let end_tail = end_pipeline
            .take_packet()
            .unwrap()
            .expect("stopping capture should first emit a fade-out tail frame");
        assert!(!end_tail.data.is_empty());
        assert!(end_pipeline.last_encoded_pcm()[FRAME_SAMPLES_PER_CHANNEL - 1].abs() < 1e-5);
        let end_eos = end_pipeline
            .take_packet()
            .unwrap()
            .expect("stopping capture should emit EOS");
        assert!(end_eos.data.is_empty());

        let mut codec_pipeline = passthrough_voice_pipeline();
        codec_pipeline.begin();
        codec_pipeline.set_ptt_mode(true);
        codec_pipeline.set_ptt_active(true);
        codec_pipeline.push_capture(&loud_frame(1), OPUS_MONO);
        assert!(codec_pipeline.take_packet().unwrap().is_some());
        codec_pipeline.push_capture(&loud_frame(1), OPUS_MONO);
        codec_pipeline.set_codec(MUSIC_CODEC).unwrap();
        let old_tail = codec_pipeline
            .take_packet()
            .unwrap()
            .expect("switching codecs should first emit a fade-out tail in the old codec");
        assert_eq!(old_tail.codec, VOICE_CODEC);
        assert!(!old_tail.data.is_empty());
        let old_eos = codec_pipeline
            .take_packet()
            .unwrap()
            .expect("switching codecs should emit EOS in the old codec");
        assert_eq!(old_eos.codec, VOICE_CODEC);
        assert!(old_eos.data.is_empty());
    }

    #[test]
    fn tail_encode_error_is_surfaced_before_eos() {
        let (encoder, encoder_state) = TestEncoder::new(VOICE_CODEC);
        let mut pipeline = CapturePipeline::with_encoder(Box::new(encoder)).unwrap();
        pipeline.set_noise_suppression(false);
        pipeline.begin();
        pipeline.set_ptt_mode(true);
        pipeline.set_ptt_active(true);
        pipeline.push_capture(&loud_frame(1), OPUS_MONO);
        assert!(pipeline.take_packet().unwrap().is_some());

        pipeline.push_capture(&loud_frame(1), OPUS_MONO);
        encoder_state.lock().unwrap().fail_next = true;
        pipeline.set_ptt_active(false);

        assert!(pipeline.take_packet().is_err());
        let eos = pipeline
            .take_packet()
            .unwrap()
            .expect("an error should still emit EOS so the peer does not trigger PLC");
        assert!(eos.data.is_empty());
        assert!(pipeline.take_packet().unwrap().is_none());
    }

    #[test]
    fn short_pause_keeps_opus_encoder_and_long_silence_resets() {
        let mut pipeline = passthrough_voice_pipeline();
        pipeline.set_noise_suppression(false);
        pipeline.begin();
        pipeline.set_vad_config(0.015, 1);
        let quiet = vec![0.0; FRAME_SAMPLES_PER_CHANNEL];

        pipeline.push_capture(&loud_frame(1), OPUS_MONO);
        assert!(pipeline.take_packet().unwrap().is_some());
        assert_eq!(pipeline.encoder_reset_count(), 0);

        // 短停顿 20 帧（400ms < 2s）：走完 hangover 与 EOS 后继续发言，不重建编码器。
        for _ in 0..20 {
            pipeline.push_capture(&quiet, OPUS_MONO);
            while pipeline.take_packet().unwrap().is_some() {}
        }
        pipeline.push_capture(&loud_frame(1), OPUS_MONO);
        while pipeline.take_packet().unwrap().is_some() {}
        assert_eq!(pipeline.encoder_reset_count(), 0);

        // 长静默 105 帧（2.1s > 2s）：再次发言时重置编码器。
        for _ in 0..105 {
            pipeline.push_capture(&quiet, OPUS_MONO);
            while pipeline.take_packet().unwrap().is_some() {}
        }
        pipeline.push_capture(&loud_frame(1), OPUS_MONO);
        assert!(pipeline.take_packet().unwrap().is_some());
        assert_eq!(pipeline.encoder_reset_count(), 1);
    }

    #[test]
    fn vad_preroll_prepends_up_to_two_frames_with_fade_in() {
        let mut pipeline = passthrough_voice_pipeline();
        pipeline.set_noise_suppression(false);
        pipeline.begin();
        pipeline.set_vad_config(0.05, 2);

        // 连续推入 3 帧低能量（< 0.05）起音缓冲：只保留最近 2 帧（40 ms）作为 pre-roll。
        for amp in [0.015_f32, 0.025, 0.035] {
            let soft_onset = speech_wave(1, amp);
            pipeline.push_capture(&soft_onset, OPUS_MONO);
            assert!(pipeline.take_packet().unwrap().is_none());
        }

        // 第 4 帧触发 VAD：一次产出 2 帧 pre-roll + 触发帧共 3 包，仅首包前 2.5ms 线性淡入。
        pipeline.push_capture(&loud_frame(1), OPUS_MONO);
        let preroll_first = pipeline
            .take_packet()
            .unwrap()
            .expect("should emit oldest kept pre-roll first");
        assert!(!preroll_first.data.is_empty());
        let first_pcm = pipeline.last_encoded_pcm().to_vec();
        assert_eq!(first_pcm[0], 0.0);
        assert!(
            first_pcm[FADE_IN_FRAMES_PER_CHANNEL..]
                .iter()
                .any(|s| s.abs() > 1e-4),
            "the trailing pre-roll should keep valid audio"
        );
        assert!(
            first_pcm[1..FADE_IN_FRAMES_PER_CHANNEL]
                .iter()
                .map(|s| s.abs())
                .sum::<f32>()
                < first_pcm[FADE_IN_FRAMES_PER_CHANNEL..FADE_IN_FRAMES_PER_CHANNEL * 2]
                    .iter()
                    .map(|s| s.abs())
                    .sum::<f32>(),
            "the first 2.5 ms should be inside the fade-in envelope"
        );

        assert!(pipeline.has_ready_frame());
        let preroll_second = pipeline
            .take_packet()
            .unwrap()
            .expect("should emit second pre-roll frame");
        assert!(!preroll_second.data.is_empty());
        let second_pcm = pipeline.last_encoded_pcm().to_vec();
        assert!(
            second_pcm[..FADE_IN_FRAMES_PER_CHANNEL]
                .iter()
                .any(|s| s.abs() > 0.01),
            "second pre-roll frame must not receive a redundant fade-in"
        );

        assert!(pipeline.has_ready_frame());
        let trigger_pkt = pipeline
            .take_packet()
            .unwrap()
            .expect("should emit the trigger frame third");
        assert!(!trigger_pkt.data.is_empty());
        assert!(pipeline.take_packet().unwrap().is_none());
    }

    #[test]
    fn df3_six_slot_pipeline_suppresses_noise_preserves_speech_and_bypasses_music_codec() {
        fn rms_of(pcm: &[f32]) -> f32 {
            (pcm.iter().map(|s| s * s).sum::<f32>() / pcm.len() as f32).sqrt()
        }

        fn broadband_noise(seed: &mut u32, amplitude: f32) -> Vec<f32> {
            (0..FRAME_SAMPLES_PER_CHANNEL)
                .map(|_| {
                    *seed ^= *seed << 13;
                    *seed ^= *seed >> 17;
                    *seed ^= *seed << 5;
                    ((*seed as i16) as f32 / 32768.0) * amplitude
                })
                .collect()
        }

        // VOICE_CODEC：启用 DF3 与停顿软噪声门时应大幅压制底噪，同时保留带噪拟真音节人声能量。
        let mut voice = CapturePipeline::new(VOICE_CODEC).unwrap();
        voice.set_noise_suppression(true);
        assert!(voice.noise_suppression());
        voice.begin();
        assert!(voice.wait_for_denoiser_ready(Duration::from_secs(5)));
        assert_eq!(voice.denoiser_runtime_mode(), DenoiserRuntimeMode::Full);
        voice.set_ptt_mode(true);
        voice.set_ptt_active(true);

        let mut bypassed = CapturePipeline::new(VOICE_CODEC).unwrap();
        bypassed.set_noise_suppression(false);
        bypassed.begin();
        assert_eq!(
            bypassed.denoiser_runtime_mode(),
            DenoiserRuntimeMode::Disabled
        );
        bypassed.set_ptt_mode(true);
        bypassed.set_ptt_active(true);

        let mut seed_a = 0x1357_2468u32;
        let mut seed_b = 0x1357_2468u32;
        let speech_stream = crate::denoise::synthetic_speech_stream(120, 0.9);

        // 1. 含噪人声段：DF3 保留清晰语音能量。
        let mut voice_rms_sum = 0.0_f32;
        for (idx, chunk) in speech_stream
            .as_chunks::<FRAME_SAMPLES_PER_CHANNEL>()
            .0
            .iter()
            .enumerate()
        {
            let n_a = broadband_noise(&mut seed_a, 0.05);
            let n_b = broadband_noise(&mut seed_b, 0.05);
            let noisy_a: Vec<f32> = chunk.iter().zip(&n_a).map(|(v, n)| v + n).collect();
            let noisy_b: Vec<f32> = chunk.iter().zip(&n_b).map(|(v, n)| v + n).collect();
            voice.push_capture(&noisy_a, OPUS_MONO);
            bypassed.push_capture(&noisy_b, OPUS_MONO);
            assert!(voice.take_packet().unwrap().is_some());
            assert!(bypassed.take_packet().unwrap().is_some());
            if idx >= 10 {
                voice_rms_sum += rms_of(voice.last_encoded_pcm());
            }
        }
        let avg_voice_rms = voice_rms_sum / 50.0;
        assert!(
            avg_voice_rms > 0.04,
            "DF3 should keep noisy speech clearly audible, avg_rms={avg_voice_rms}"
        );

        // 2. 纯背景噪声段（含软噪声门 200 ms hold + 平滑释放）：即使后置 +20 dB 增益，
        //    停顿残余底噪也必须远低于未降噪基线。
        voice.set_mic_gain_db(20);
        for _ in 0..40 {
            let n_a = broadband_noise(&mut seed_a, 0.06);
            let n_b = broadband_noise(&mut seed_b, 0.06);
            voice.push_capture(&n_a, OPUS_MONO);
            bypassed.push_capture(&n_b, OPUS_MONO);
            assert!(voice.take_packet().unwrap().is_some());
            assert!(bypassed.take_packet().unwrap().is_some());
        }
        let denoised_boosted_noise_rms = rms_of(voice.last_encoded_pcm());
        let bypassed_noise_rms = rms_of(bypassed.last_encoded_pcm());
        assert!(
            denoised_boosted_noise_rms < bypassed_noise_rms * 0.25,
            "DF3 + soft gate before +20 dB gain should keep pause noise tiny: denoised_boosted={denoised_boosted_noise_rms}, bypassed={bypassed_noise_rms}"
        );

        // 3. 自由发言模式：后置 +20 dB 增益下的稳态宽带底噪不得误触发联合 VAD。
        let mut free_talk = CapturePipeline::new(VOICE_CODEC).unwrap();
        free_talk.set_noise_suppression(true);
        free_talk.set_mic_gain_db(20);
        free_talk.begin();
        assert!(free_talk.wait_for_denoiser_ready(Duration::from_secs(5)));
        let mut free_seed = 0x2468_ACEDu32;
        let mut false_opens = 0usize;
        for idx in 0..45 {
            let noise = broadband_noise(&mut free_seed, 0.05);
            free_talk.push_capture(&noise, OPUS_MONO);
            if idx >= 15
                && let Some(pkt) = free_talk.take_packet().unwrap()
                && !pkt.data.is_empty()
            {
                false_opens += 1;
            } else {
                let _ = free_talk.take_packet().unwrap();
            }
        }
        assert_eq!(
            false_opens, 0,
            "steady broadband noise with +20 dB post-gain must not falsely open hybrid VAD"
        );

        // 4. MUSIC_CODEC：即使 noise_suppression=true 也必须自动旁路高通、DF3 与软门，0 dB 逐位保真。
        let mut music = CapturePipeline::new(MUSIC_CODEC).unwrap();
        music.begin();
        assert_eq!(music.denoiser_runtime_mode(), DenoiserRuntimeMode::Disabled);
        music.set_ptt_mode(true);
        music.set_ptt_active(true);
        let stereo = loud_frame(2);
        music.push_capture(&stereo, OPUS_STEREO);
        assert!(music.take_packet().unwrap().is_some());
        music.push_capture(&stereo, OPUS_STEREO);
        assert!(music.take_packet().unwrap().is_some());
        assert_eq!(music.last_encoded_pcm(), stereo.as_slice());
    }

    #[test]
    fn muted_and_deafened_skip_push_capture_without_accumulating_stale_pcm() {
        let mut pipeline = passthrough_voice_pipeline();
        pipeline.begin();

        pipeline.set_muted(true);
        for _ in 0..10 {
            pipeline.push_capture(&loud_frame(1), OPUS_MONO);
        }
        pipeline.set_muted(false);
        assert!(pipeline.take_packet().unwrap().is_none());

        pipeline.set_deafened(true);
        for _ in 0..10 {
            pipeline.push_capture(&loud_frame(1), OPUS_MONO);
        }
        pipeline.set_deafened(false);
        assert!(pipeline.take_packet().unwrap().is_none());
    }

    #[test]
    fn post_df3_mic_gain_unlocks_vad_for_quiet_speech_and_blocks_boosted_dc_bias() {
        let base = crate::denoise::synthetic_speech_stream(120, 1.0);
        let base_rms = (base.iter().map(|s| s * s).sum::<f32>() / base.len() as f32).sqrt();
        // 缩放到约 -45 dBFS（RMS ≈ 0.0056），低于默认 VAD 门限 0.012。
        let quiet_stream: Vec<f32> = base.iter().map(|&s| s * (0.0056 / base_rms)).collect();

        // 0 dB 下微弱人声幅值低于默认 VAD 门限，自由发言无法触发发包。
        let mut unboosted = CapturePipeline::new(VOICE_CODEC).unwrap();
        unboosted.set_noise_suppression(true);
        unboosted.begin();
        assert!(unboosted.wait_for_denoiser_ready(Duration::from_secs(5)));
        for chunk in quiet_stream.as_chunks::<FRAME_SAMPLES_PER_CHANNEL>().0 {
            unboosted.push_capture(chunk, OPUS_MONO);
            assert!(unboosted.take_packet().unwrap().is_none());
        }

        // +18 dB 后置增益将经 DF3 净化后的微弱人声抬升越过联合 VAD 门限。
        let mut boosted = CapturePipeline::new(VOICE_CODEC).unwrap();
        boosted.set_noise_suppression(true);
        boosted.set_mic_gain_db(18);
        assert_eq!(boosted.mic_gain_db(), 18);
        boosted.begin();
        assert!(boosted.wait_for_denoiser_ready(Duration::from_secs(5)));
        let mut emitted = false;
        for chunk in quiet_stream.as_chunks::<FRAME_SAMPLES_PER_CHANNEL>().0 {
            boosted.push_capture(chunk, OPUS_MONO);
            while let Some(pkt) = boosted.take_packet().unwrap() {
                if !pkt.data.is_empty() {
                    emitted = true;
                }
            }
        }
        assert!(
            emitted,
            "+18 dB post-DF3 gain should lift quiet speech across hybrid VAD"
        );

        // 关闭降噪时，+20 dB 增益不得把声卡稳态直流偏置放大越过 VAD 门限。
        let mut dc_pipeline = CapturePipeline::new(VOICE_CODEC).unwrap();
        dc_pipeline.set_noise_suppression(true);
        dc_pipeline.set_noise_suppression(false);
        dc_pipeline.set_mic_gain_db(20);
        dc_pipeline.begin();
        let dc_bias = vec![0.01_f32; FRAME_SAMPLES_PER_CHANNEL];
        for _ in 0..4 {
            dc_pipeline.push_capture(&dc_bias, OPUS_MONO);
            assert!(
                dc_pipeline.take_packet().unwrap().is_none(),
                "boosted DC offset must not falsely trigger VAD"
            );
        }

        // MUSIC_CODEC 立体声在 +20 dB 过载下同样生效且保持左右 2:1 声像比与 [-1, 1] 边界。
        let mut music = CapturePipeline::new(MUSIC_CODEC).unwrap();
        music.set_mic_gain_db(20);
        music.begin();
        music.set_ptt_mode(true);
        music.set_ptt_active(true);
        let mut stereo = Vec::with_capacity(FRAME_SAMPLES_PER_CHANNEL * 2);
        for i in 0..FRAME_SAMPLES_PER_CHANNEL {
            let wave = (std::f32::consts::TAU * 300.0 * i as f32 / 48_000.0).sin();
            stereo.push(wave * 0.36);
            stereo.push(wave * 0.18);
        }
        // 首帧含 2.5ms 线性淡入，推第二帧验证稳态双声道联动限幅。
        music.push_capture(&stereo, OPUS_STEREO);
        assert!(music.take_packet().unwrap().is_some());
        music.push_capture(&stereo, OPUS_STEREO);
        assert!(music.take_packet().unwrap().is_some());
        for &[l, r] in music.last_encoded_pcm().as_chunks::<2>().0 {
            assert!(l.abs() <= 1.0 && r.abs() <= 1.0);
            if r.abs() > 1e-4 {
                assert!(((l / r) - 2.0).abs() < 1e-3);
            }
        }
    }

    #[test]
    fn disabling_noise_suppression_crossfades_and_unloads_without_blocking() {
        let mut pipeline = CapturePipeline::new(VOICE_CODEC).unwrap();
        pipeline.set_noise_suppression(true);
        pipeline.begin();
        assert!(pipeline.wait_for_denoiser_ready(Duration::from_secs(5)));
        assert_eq!(pipeline.denoiser_runtime_mode(), DenoiserRuntimeMode::Full);
        pipeline.set_ptt_mode(true);
        pipeline.set_ptt_active(true);

        // 预热几帧稳态语音，再运行中关闭降噪：立即切回 Disabled 状态并经过 10 ms 过渡帧平滑切回透传。
        let speech = crate::denoise::synthetic_speech_stream(16, 0.7);
        for chunk in speech
            .as_chunks::<FRAME_SAMPLES_PER_CHANNEL>()
            .0
            .iter()
            .take(4)
        {
            pipeline.push_capture(chunk, OPUS_MONO);
            assert!(pipeline.take_packet().unwrap().is_some());
        }
        pipeline.set_noise_suppression(false);
        assert_eq!(
            pipeline.denoiser_runtime_mode(),
            DenoiserRuntimeMode::Disabled
        );
        for chunk in speech
            .as_chunks::<FRAME_SAMPLES_PER_CHANNEL>()
            .0
            .iter()
            .skip(4)
            .take(4)
        {
            pipeline.push_capture(chunk, OPUS_MONO);
            let pkt = pipeline
                .take_packet()
                .unwrap()
                .expect("should keep emitting frames smoothly while unloading DF3");
            assert!(!pkt.data.is_empty());
            assert!(
                pipeline.last_encoded_pcm().iter().all(|s| s.is_finite()),
                "crossfaded samples must stay finite"
            );
        }
    }

    #[test]
    fn post_pause_soft_onset_preserved_and_keyboard_mashing_blocked_in_free_talk() {
        fn rms_of(pcm: &[f32]) -> f32 {
            (pcm.iter().map(|s| s * s).sum::<f32>() / pcm.len().max(1) as f32).sqrt()
        }

        fn broadband_noise(seed: &mut u32, amp: f32, len: usize) -> Vec<f32> {
            (0..len)
                .map(|_| {
                    *seed ^= *seed << 13;
                    *seed ^= *seed >> 17;
                    *seed ^= *seed << 5;
                    ((*seed as i16) as f32 / 32768.0) * amp
                })
                .collect()
        }

        // 1. 强机械键盘敲击（每 100 ms 一次 3 ms 宽带开关咔嗒 + 塑料键帽高频短促冲击）在自由发言默认 0.015 门限下不得误开麦。
        let mut kb_pipe = CapturePipeline::new(VOICE_CODEC).unwrap();
        kb_pipe.set_noise_suppression(true);
        kb_pipe.set_vad_config(0.015, 13);
        kb_pipe.begin();
        assert!(kb_pipe.wait_for_denoiser_ready(Duration::from_secs(5)));

        let mut seed = 0x1122_3344u32;
        // 先输入 1.0 秒室内底噪让 DF3 与软门收敛至停顿底噪态。
        for _ in 0..50 {
            let n = broadband_noise(&mut seed, 0.012, FRAME_SAMPLES_PER_CHANNEL);
            kb_pipe.push_capture(&n, OPUS_MONO);
            while kb_pipe.take_packet().unwrap().is_some() {}
        }
        let mut kb_emitted = 0usize;
        for f_idx in 0..50 {
            let mut frame = broadband_noise(&mut seed, 0.012, FRAME_SAMPLES_PER_CHANNEL);
            if f_idx % 5 == 0 {
                for (i, sample) in frame[..360].iter_mut().enumerate() {
                    let t = i as f32 / 48_000.0;
                    let click_env = (-t / 0.0018).exp();
                    let cap_env = (-t / 0.0035).exp();
                    seed ^= seed << 13;
                    seed ^= seed >> 17;
                    seed ^= seed << 5;
                    let n = ((seed as i16) as f32) / 32768.0;
                    let click = n * 0.75 * click_env;
                    let cap = ((std::f32::consts::TAU * 2600.0 * t).sin() * 0.25
                        + (std::f32::consts::TAU * 4300.0 * t).sin() * 0.20)
                        * cap_env;
                    *sample = (*sample + click + cap).clamp(-1.0, 1.0);
                }
            }
            kb_pipe.push_capture(&frame, OPUS_MONO);
            while let Some(pkt) = kb_pipe.take_packet().unwrap() {
                if !pkt.data.is_empty() {
                    kb_emitted += 1;
                }
            }
        }
        assert_eq!(
            kb_emitted, 0,
            "mechanical keyboard mashing should not falsely trigger free-talk hybrid VAD"
        );

        // 2. 1 秒底噪停顿后突然起音：含轻辅音起音的首 200 ms 音节必须迅速触发并保留清晰能量。
        let speech = crate::denoise::synthetic_speech_stream(60, 0.55); // 600 ms
        let mut onset_pipe = CapturePipeline::new(VOICE_CODEC).unwrap();
        onset_pipe.set_noise_suppression(true);
        onset_pipe.set_vad_config(0.015, 13);
        onset_pipe.begin();
        assert!(onset_pipe.wait_for_denoiser_ready(Duration::from_secs(5)));

        let mut onset_seed = 0x55AA_1234u32;
        for _ in 0..50 {
            let n = broadband_noise(&mut onset_seed, 0.012, FRAME_SAMPLES_PER_CHANNEL);
            onset_pipe.push_capture(&n, OPUS_MONO);
            while onset_pipe.take_packet().unwrap().is_some() {}
        }

        let mut first_emit_frame = None;
        let mut emitted_pcm = Vec::new();
        for (f_idx, clean_chunk) in speech
            .as_chunks::<FRAME_SAMPLES_PER_CHANNEL>()
            .0
            .iter()
            .enumerate()
        {
            let n = broadband_noise(&mut onset_seed, 0.012, FRAME_SAMPLES_PER_CHANNEL);
            let mix: Vec<f32> = clean_chunk.iter().zip(&n).map(|(v, x)| v + x).collect();
            onset_pipe.push_capture(&mix, OPUS_MONO);
            while let Some(pkt) = onset_pipe.take_packet().unwrap() {
                if !pkt.data.is_empty() {
                    if first_emit_frame.is_none() {
                        first_emit_frame = Some(f_idx);
                    }
                    emitted_pcm.extend_from_slice(onset_pipe.last_encoded_pcm());
                }
            }
        }
        let first_frame = first_emit_frame.expect("post-pause speech must trigger VAD");
        assert!(
            first_frame <= 3,
            "speech onset should trigger within 60 ms (3 frames), triggered at frame {first_frame}"
        );
        let first_200ms_clean = rms_of(&speech[..9_600]);
        let first_200ms_out = rms_of(&emitted_pcm[..emitted_pcm.len().min(9_600)]);
        assert!(
            first_200ms_out > first_200ms_clean * 0.55,
            "first 200 ms syllable must not be swallowed: clean={first_200ms_clean}, out={first_200ms_out}"
        );
    }

    #[test]
    fn opus_buffer_too_small_degrades_gracefully_before_escalating() {
        let (encoder, encoder_state) = TestEncoder::new(VOICE_CODEC);
        let mut pipeline = CapturePipeline::with_encoder(Box::new(encoder)).unwrap();
        pipeline.set_noise_suppression(false);
        pipeline.set_ptt_mode(true);
        pipeline.set_ptt_active(true);
        pipeline.begin();

        let speech = crate::denoise::synthetic_speech_stream(4, 0.5);
        let speech_frame = &speech[..FRAME_SAMPLES_PER_CHANNEL];

        // Non-zero undersized budget must reach the graceful degradation branch (49 frames -> Ok(None)).
        encoder_state.lock().unwrap().budget = Some(1);
        for idx in 0..49 {
            pipeline.push_capture(speech_frame, OPUS_MONO);
            let res = pipeline
                .take_packet()
                .unwrap_or_else(|err| panic!("frame {idx} should degrade instead of error: {err}"));
            assert!(res.is_none(), "frame {idx} should drop packet gracefully");
        }
        // 50th consecutive budget overflow escalates to CodecError::BufferTooSmall with real capacity.
        pipeline.push_capture(speech_frame, OPUS_MONO);
        let escalated = pipeline.take_packet().unwrap_err();
        assert!(matches!(
            escalated,
            AudioError::Codec(CodecError::BufferTooSmall { capacity: 1, .. })
        ));

        // Restoring normal budget encodes cleanly and resets the degradation streak.
        encoder_state.lock().unwrap().budget = None;
        pipeline.push_capture(speech_frame, OPUS_MONO);
        assert!(pipeline.take_packet().unwrap().is_some());
        encoder_state.lock().unwrap().budget = Some(1);
        pipeline.push_capture(speech_frame, OPUS_MONO);
        assert!(pipeline.take_packet().unwrap().is_none());
        encoder_state.lock().unwrap().budget = None;
        pipeline.push_capture(speech_frame, OPUS_MONO);
        assert!(pipeline.take_packet().unwrap().is_some());

        // Zero capacity remains an immediate fatal error without degrading.
        encoder_state.lock().unwrap().budget = Some(0);
        pipeline.push_capture(speech_frame, OPUS_MONO);
        let zero_err = pipeline.take_packet().unwrap_err();
        assert!(matches!(
            zero_err,
            AudioError::Codec(CodecError::BufferTooSmall { capacity: 0, .. })
        ));
    }

    #[test]
    fn begin_reenters_denoiser_warmup_and_noise_suppression_toggle_keeps_output_flowing() {
        fn drain_tail_frames(pipeline: &mut CapturePipeline) -> usize {
            let mut tails = 0;
            while let Some(pkt) = pipeline.take_packet().unwrap() {
                if pkt.data.is_empty() {
                    break;
                }
                tails += 1;
            }
            tails
        }

        let mut pipeline = CapturePipeline::new(VOICE_CODEC).unwrap();
        pipeline.set_noise_suppression(true);
        pipeline.set_ptt_mode(true);
        pipeline.set_ptt_active(true);
        pipeline.begin();
        assert!(pipeline.wait_for_denoiser_ready(Duration::from_secs(5)));

        // Warm up past the 30 ms DF3 lookahead so PTT release flushes 20 ms + 10 ms tails.
        for _ in 0..4 {
            pipeline.push_capture(&loud_frame(1), OPUS_MONO);
            let pkt = pipeline.take_packet().unwrap().expect("active PTT frame");
            assert!(!pkt.data.is_empty());
        }
        pipeline.set_ptt_active(false);
        assert_eq!(
            drain_tail_frames(&mut pipeline),
            2,
            "active DF3 lookahead must flush a 20 ms + 10 ms tail before EOS"
        );

        // Re-starting capture re-enters 30 ms warmup passthrough; releasing after a single
        // frame must only synthesize one fade-out tail instead of flushing lookahead.
        pipeline.begin();
        pipeline.set_ptt_active(true);
        pipeline.push_capture(&loud_frame(1), OPUS_MONO);
        let warmup_pkt = pipeline.take_packet().unwrap().expect("warmup PTT frame");
        assert!(!warmup_pkt.data.is_empty());
        pipeline.set_ptt_active(false);
        assert_eq!(
            drain_tail_frames(&mut pipeline),
            1,
            "warmup passthrough must not flush a lookahead tail"
        );

        // Completing warmup restores the two-frame lookahead flush.
        pipeline.set_ptt_active(true);
        for _ in 0..2 {
            pipeline.push_capture(&loud_frame(1), OPUS_MONO);
            let pkt = pipeline.take_packet().unwrap().expect("warmed PTT frame");
            assert!(!pkt.data.is_empty());
        }
        pipeline.set_ptt_active(false);
        assert_eq!(drain_tail_frames(&mut pipeline), 2);

        // Disabling noise suppression switches to passthrough while still emitting finite audio.
        pipeline.set_ptt_active(true);
        pipeline.set_noise_suppression(false);
        assert_eq!(
            pipeline.denoiser_runtime_mode(),
            DenoiserRuntimeMode::Disabled
        );
        pipeline.push_capture(&loud_frame(1), OPUS_MONO);
        let passthrough = pipeline
            .take_packet()
            .unwrap()
            .expect("passthrough frame after disabling noise suppression");
        assert!(!passthrough.data.is_empty());
        assert!(pipeline.last_encoded_pcm().iter().all(|s| s.is_finite()));
        assert!(pipeline.take_packet().unwrap().is_none());

        // Re-enabling while unmuted, muting, and toggling again keeps capture output flowing.
        pipeline.set_noise_suppression(true);
        assert!(pipeline.wait_for_denoiser_ready(Duration::from_secs(5)));
        pipeline.set_muted(true);
        pipeline.set_noise_suppression(false);
        assert_eq!(
            pipeline.denoiser_runtime_mode(),
            DenoiserRuntimeMode::Disabled
        );
        pipeline.set_muted(false);
        pipeline.set_noise_suppression(true);
        assert!(pipeline.wait_for_denoiser_ready(Duration::from_secs(5)));
        while pipeline.take_packet().unwrap().is_some() {}
        pipeline.set_ptt_active(true);
        pipeline.push_capture(&loud_frame(1), OPUS_MONO);
        let reenabled = pipeline
            .take_packet()
            .unwrap()
            .expect("PTT frame after re-enabling noise suppression");
        assert!(!reenabled.data.is_empty());
        pipeline.set_noise_suppression(false);
        assert_eq!(
            pipeline.denoiser_runtime_mode(),
            DenoiserRuntimeMode::Disabled
        );
        pipeline.push_capture(&loud_frame(1), OPUS_MONO);
        let crossfaded = pipeline
            .take_packet()
            .unwrap()
            .expect("crossfade passthrough frame");
        assert!(!crossfaded.data.is_empty());
        assert!(pipeline.last_encoded_pcm().iter().all(|s| s.is_finite()));
    }

    #[test]
    fn ptt_release_flushes_df3_30ms_lookahead_tail_with_fadeout_before_eos() {
        fn rms_of(pcm: &[f32]) -> f32 {
            (pcm.iter().map(|s| s * s).sum::<f32>() / pcm.len().max(1) as f32).sqrt()
        }

        let mut pipeline = CapturePipeline::new(VOICE_CODEC).unwrap();
        pipeline.set_noise_suppression(true);
        pipeline.set_ptt_mode(true);
        pipeline.set_mic_gain_db(6);
        pipeline.begin();
        assert!(pipeline.wait_for_denoiser_ready(Duration::from_secs(5)));

        // Warm up DF3 past 30 ms warmup + 10 ms crossfade before PTT press.
        let silence = vec![0.0_f32; FRAME_SAMPLES_PER_CHANNEL];
        for _ in 0..4 {
            pipeline.push_capture(&silence, OPUS_MONO);
            assert!(pipeline.take_packet().unwrap().is_none());
        }
        // Press PTT and speak 120 ms (6 frames) of speech; align on frame boundary so the input
        // and the final 30 ms syllable sits exclusively inside DF3's 30 ms lookahead buffer.
        pipeline.set_ptt_active(true);
        let speech = crate::denoise::synthetic_speech_stream(12, 0.35); // 120 ms = 6 frames
        for chunk in speech.as_chunks::<FRAME_SAMPLES_PER_CHANNEL>().0 {
            pipeline.push_capture(chunk, OPUS_MONO);
            let pkt = pipeline.take_packet().unwrap().expect("active PTT frame");
            assert!(!pkt.data.is_empty());
        }
        // Release PTT and drain every pending packet until EOS.
        pipeline.set_ptt_active(false);
        let mut tail_pcms = Vec::new();
        let mut saw_eos = false;
        while let Some(pkt) = pipeline.take_packet().unwrap() {
            if pkt.data.is_empty() {
                saw_eos = true;
                break;
            }
            tail_pcms.push(pipeline.last_encoded_pcm().to_vec());
        }
        assert!(saw_eos, "PTT release must emit an EOS packet");
        assert_eq!(
            tail_pcms.len(),
            2,
            "30 ms DF3 lookahead must flush as 20 ms + 10 ms tail frames before EOS"
        );
        let flushed_rms = rms_of(&tail_pcms[0]);
        assert!(
            flushed_rms > 0.05,
            "flushed DF3 lookahead tail must preserve speech energy, got rms={flushed_rms}"
        );
        let final_frame = &tail_pcms[1];
        // Second frame has 480 active samples (10 ms) faded smoothly to zero, followed by 480 zero-pad samples.
        assert!(
            final_frame[479].abs() < 1e-3,
            "final active tail sample must fade smoothly to zero, got {}",
            final_frame[479]
        );
        assert!(final_frame[480..].iter().all(|&s| s == 0.0));
    }
}
