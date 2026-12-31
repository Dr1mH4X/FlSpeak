//! 采集侧六槽流水线：重采样 → 80 Hz 高通 → DF3 + 停顿软门 → 增益与限幅 → 联合 VAD/PTT → Opus。
//!
//! 这里不碰 cpal，也不做线程调度；线程循环在 `engine`，这样流水线可以用合成样本单测。

mod pacer;
#[cfg(test)]
mod tests;

pub use pacer::VoicePacer;

use std::collections::VecDeque;
use std::time::Duration;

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
        self.is_capturing() && self.codec == VOICE_CODEC && self.noise_suppression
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
        self.sync_denoiser_lifecycle(false, true);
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
        self.sync_denoiser_lifecycle(false, true);
    }

    fn reset_active_frontend_for_ptt_idle(&mut self) {
        self.hpf.reset();
        self.soft_gate.reset();
        self.conditioner.reset();
        self.denoiser.reset_active_state();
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
        if enabled && !self.muted && !self.deafened {
            self.reset_active_frontend_for_ptt_idle();
        }
    }

    pub fn set_ptt_active(&mut self, active: bool) {
        self.ptt_active = active;
        if !active {
            let had_speaking = self.speaking;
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
            // 必须在 finish_speaking_with_tail 完成 30 ms lookahead 冲刷后再重置 DF3。
            if self.ptt_mode && had_speaking && !self.muted && !self.deafened {
                self.reset_active_frontend_for_ptt_idle();
            }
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

        // PTT 未按下且不在发言收尾段时，跳过前端推理并释放待退出后端，避免 100 Hz 后台空转。
        if self.ptt_mode && !self.ptt_active && !self.speaking {
            self.denoiser.poll_loader();
            self.denoiser.discard_retiring_backend();
            self.pcm.drain(..needed);
            self.silent_frames = self.silent_frames.saturating_add(1);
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
