//! Sound cue decoder dispatcher with streaming cutoff, resampling, limiting, and edge taper.

use std::io::{Cursor, ErrorKind};

use symphonia::core::audio::SampleBuffer;
use symphonia::core::codecs::{CODEC_TYPE_NULL, DecoderOptions};
use symphonia::core::errors::Error as SymphoniaError;
use symphonia::core::formats::FormatOptions;
use symphonia::core::io::MediaSourceStream;
use symphonia::core::meta::MetadataOptions;
use symphonia::core::probe::Hint;

use crate::convert::FormatConverter;
use crate::format::{AudioFormat, OPUS_STEREO};

use super::ogg_opus;
use super::{
    CUE_PEAK_CEILING, CueDecodeError, MAX_CUE_DURATION_SECS, MAX_CUE_FILE_BYTES, MAX_CUE_FRAMES,
};

/// 2 ms anti-click linear fade-in / fade-out applied to decoded cue edges at 48 kHz.
pub const CUE_EDGE_TAPER_FRAMES: usize = 96;

const MIN_SAMPLE_RATE_HZ: u32 = 8_000;
const MAX_SAMPLE_RATE_HZ: u32 = 192_000;
const MAX_SOURCE_CHANNELS: u16 = 8;
const RESAMPLER_FLUSH_FRAMES: usize = 16;

/// Decodes custom or built-in cue bytes into 48 kHz interleaved stereo `f32` PCM.
///
/// Enforces `MAX_CUE_FILE_BYTES`, streaming `MAX_CUE_FRAMES` cutoff, finite scrubbing,
/// uniform peak limiting at `CUE_PEAK_CEILING`, and a 2 ms edge taper.
pub fn decode_cue_bytes(
    bytes: &[u8],
    extension_hint: Option<&str>,
) -> Result<Vec<f32>, CueDecodeError> {
    if bytes.len() > MAX_CUE_FILE_BYTES {
        return Err(CueDecodeError::TooLarge {
            size: bytes.len(),
            max: MAX_CUE_FILE_BYTES,
        });
    }
    if bytes.is_empty() {
        return Err(CueDecodeError::UnsupportedFormat("empty audio data".into()));
    }

    let mut pcm = if ogg_opus::is_ogg_opus(bytes) {
        ogg_opus::decode_ogg_opus(bytes)?
    } else {
        decode_with_symphonia(bytes, extension_hint)?
    };
    post_process_cue(&mut pcm)?;
    Ok(pcm)
}

fn decode_with_symphonia(
    bytes: &[u8],
    extension_hint: Option<&str>,
) -> Result<Vec<f32>, CueDecodeError> {
    let mss = MediaSourceStream::new(Box::new(Cursor::new(bytes.to_vec())), Default::default());
    let mut hint = Hint::new();
    if let Some(ext) = extension_hint.map(str::trim).filter(|s| !s.is_empty()) {
        hint.with_extension(ext);
    }

    let probed = symphonia::default::get_probe()
        .format(
            &hint,
            mss,
            &FormatOptions::default(),
            &MetadataOptions::default(),
        )
        .map_err(|err| CueDecodeError::UnsupportedFormat(err.to_string()))?;
    let mut format = probed.format;

    let track = format
        .tracks()
        .iter()
        .find(|t| t.codec_params.codec != CODEC_TYPE_NULL)
        .ok_or_else(|| CueDecodeError::UnsupportedFormat("no decodable audio track".into()))?;
    let track_id = track.id;
    let mut decoder = symphonia::default::get_codecs()
        .make(&track.codec_params, &DecoderOptions::default())
        .map_err(|err| CueDecodeError::UnsupportedFormat(err.to_string()))?;

    let mut converter: Option<FormatConverter> = None;
    let mut sample_buf: Option<SampleBuffer<f32>> = None;
    let mut out = Vec::new();
    let mut src_rate = 0u32;
    let mut src_channels = 0u16;
    let mut src_frames_decoded = 0u128;

    loop {
        let packet = match format.next_packet() {
            Ok(packet) => packet,
            Err(SymphoniaError::IoError(err)) if err.kind() == ErrorKind::UnexpectedEof => break,
            Err(SymphoniaError::ResetRequired) => break,
            Err(err) => {
                return Err(CueDecodeError::UnsupportedFormat(err.to_string()));
            }
        };
        if packet.track_id() != track_id {
            continue;
        }
        let decoded = match decoder.decode(&packet) {
            Ok(decoded) => decoded,
            Err(SymphoniaError::DecodeError(_)) => continue,
            Err(err) => return Err(CueDecodeError::UnsupportedFormat(err.to_string())),
        };
        let frames = decoded.frames();
        if frames == 0 {
            continue;
        }
        let spec = *decoded.spec();
        let packet_rate = spec.rate;
        let packet_channels = u16::try_from(spec.channels.count())
            .map_err(|_| CueDecodeError::UnsupportedFormat("invalid channel count".into()))?;
        if !(MIN_SAMPLE_RATE_HZ..=MAX_SAMPLE_RATE_HZ).contains(&packet_rate)
            || packet_channels == 0
            || packet_channels > MAX_SOURCE_CHANNELS
        {
            return Err(CueDecodeError::UnsupportedFormat(
                "unsupported sample rate or channel count".into(),
            ));
        }

        if converter.is_none() || src_rate != packet_rate || src_channels != packet_channels {
            src_rate = packet_rate;
            src_channels = packet_channels;
            converter = Some(FormatConverter::new(
                AudioFormat {
                    sample_rate_hz: packet_rate,
                    channels: packet_channels,
                },
                OPUS_STEREO,
            ));
        }

        src_frames_decoded = src_frames_decoded.saturating_add(frames as u128);
        if src_frames_decoded * u128::from(OPUS_STEREO.sample_rate_hz)
            > (MAX_CUE_FRAMES as u128) * u128::from(src_rate)
        {
            return Err(CueDecodeError::TooLong {
                max_secs: MAX_CUE_DURATION_SECS,
            });
        }

        let buf = match sample_buf {
            Some(ref mut existing)
                if existing.capacity() >= frames * usize::from(packet_channels) =>
            {
                existing
            }
            _ => sample_buf.insert(SampleBuffer::<f32>::new(decoded.capacity() as u64, spec)),
        };
        buf.copy_interleaved_ref(decoded);
        if let Some(conv) = converter.as_mut() {
            conv.process(buf.samples(), &mut out);
        }
        if out.len() / 2 > MAX_CUE_FRAMES {
            return Err(CueDecodeError::TooLong {
                max_secs: MAX_CUE_DURATION_SECS,
            });
        }
    }

    if let Some(mut conv) = converter
        && src_rate != 0
        && src_rate != OPUS_STEREO.sample_rate_hz
        && src_channels > 0
    {
        let flush = vec![0.0_f32; RESAMPLER_FLUSH_FRAMES * usize::from(src_channels)];
        conv.process(&flush, &mut out);
        let expected_frames = ((src_frames_decoded * u128::from(OPUS_STEREO.sample_rate_hz))
            .div_ceil(u128::from(src_rate))) as usize;
        let clamped_frames = expected_frames.min(MAX_CUE_FRAMES);
        if out.len() > clamped_frames * 2 {
            out.truncate(clamped_frames * 2);
        }
    }

    if out.len() / 2 > MAX_CUE_FRAMES {
        return Err(CueDecodeError::TooLong {
            max_secs: MAX_CUE_DURATION_SECS,
        });
    }
    Ok(out)
}

fn post_process_cue(samples: &mut Vec<f32>) -> Result<(), CueDecodeError> {
    if samples.len() < 2 {
        return Err(CueDecodeError::UnsupportedFormat(
            "decoded cue is empty".into(),
        ));
    }
    if !samples.len().is_multiple_of(2) {
        samples.pop();
    }
    let frames = samples.len() / 2;
    if frames > MAX_CUE_FRAMES {
        return Err(CueDecodeError::TooLong {
            max_secs: MAX_CUE_DURATION_SECS,
        });
    }

    let mut peak = 0.0_f32;
    for sample in samples.iter_mut() {
        if !sample.is_finite() {
            *sample = 0.0;
        }
        peak = peak.max(sample.abs());
    }
    if peak > CUE_PEAK_CEILING {
        let scale = CUE_PEAK_CEILING / peak;
        for sample in samples.iter_mut() {
            *sample *= scale;
        }
    }

    if frames >= 4 {
        let taper = CUE_EDGE_TAPER_FRAMES.min(frames / 2);
        for i in 0..taper {
            let fade_in = i as f32 / taper as f32;
            samples[i * 2] *= fade_in;
            samples[i * 2 + 1] *= fade_in;

            let tail_frame = frames - 1 - i;
            let fade_out = i as f32 / taper as f32;
            samples[tail_frame * 2] *= fade_out;
            samples[tail_frame * 2 + 1] *= fade_out;
        }
    }
    Ok(())
}
