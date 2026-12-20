//! Pure-Rust Ogg Opus demuxer and streaming decoder backed by `rusty-opus`.

use crate::codec::OpusDecoder;
use crate::format::{MAX_OPUS_SAMPLES, MAX_OPUS_SAMPLES_PER_CHANNEL};

use super::{CueDecodeError, MAX_CUE_DURATION_SECS, MAX_CUE_FILE_BYTES, MAX_CUE_FRAMES};

const OGG_PAGE_HEADER_LEN: usize = 27;
const OGG_FLAG_CONTINUED: u8 = 0x01;
const OGG_FLAG_BOS: u8 = 0x02;
const OGG_FLAG_EOS: u8 = 0x04;
const OPUS_HEAD_MIN_LEN: usize = 19;

struct OggPage<'a> {
    header_type: u8,
    granule_pos: i64,
    serial: u32,
    lacing: &'a [u8],
    payload: &'a [u8],
    next_offset: usize,
}

fn parse_ogg_page(bytes: &[u8], offset: usize) -> Result<OggPage<'_>, CueDecodeError> {
    let header_end = offset
        .checked_add(OGG_PAGE_HEADER_LEN)
        .filter(|&end| end <= bytes.len())
        .ok_or_else(|| CueDecodeError::UnsupportedFormat("truncated Ogg page header".into()))?;
    if &bytes[offset..offset + 4] != b"OggS" || bytes[offset + 4] != 0 {
        return Err(CueDecodeError::UnsupportedFormat(
            "invalid Ogg page signature or version".into(),
        ));
    }
    let header_type = bytes[offset + 5];
    let granule_pos =
        i64::from_le_bytes(bytes[offset + 6..offset + 14].try_into().map_err(|_| {
            CueDecodeError::UnsupportedFormat("invalid Ogg granule position".into())
        })?);
    let serial = u32::from_le_bytes(
        bytes[offset + 14..offset + 18]
            .try_into()
            .map_err(|_| CueDecodeError::UnsupportedFormat("invalid Ogg serial number".into()))?,
    );
    let segment_count = usize::from(bytes[offset + 26]);
    let lacing_end = header_end
        .checked_add(segment_count)
        .filter(|&end| end <= bytes.len())
        .ok_or_else(|| CueDecodeError::UnsupportedFormat("truncated Ogg segment table".into()))?;
    let lacing = &bytes[header_end..lacing_end];
    let payload_len: usize = lacing.iter().map(|&b| usize::from(b)).sum();
    let payload_end = lacing_end
        .checked_add(payload_len)
        .filter(|&end| end <= bytes.len())
        .ok_or_else(|| CueDecodeError::UnsupportedFormat("truncated Ogg page payload".into()))?;
    Ok(OggPage {
        header_type,
        granule_pos,
        serial,
        lacing,
        payload: &bytes[lacing_end..payload_end],
        next_offset: payload_end,
    })
}

/// Returns `true` when the first Ogg page starts with an `OpusHead` identification header.
pub(super) fn is_ogg_opus(bytes: &[u8]) -> bool {
    if bytes.len() < OGG_PAGE_HEADER_LEN || &bytes[..4] != b"OggS" {
        return false;
    }
    let Ok(page) = parse_ogg_page(bytes, 0) else {
        return false;
    };
    (page.header_type & OGG_FLAG_BOS) != 0 && page.payload.starts_with(b"OpusHead")
}

struct OpusStreamHeader {
    serial: u32,
    pre_skip: usize,
    output_gain: f32,
}

fn parse_opus_head(serial: u32, packet: &[u8]) -> Result<OpusStreamHeader, CueDecodeError> {
    if packet.len() < OPUS_HEAD_MIN_LEN || !packet.starts_with(b"OpusHead") {
        return Err(CueDecodeError::UnsupportedFormat(
            "invalid OpusHead header".into(),
        ));
    }
    let version = packet[8];
    if version & 0xF0 != 0 {
        return Err(CueDecodeError::UnsupportedFormat(
            "unsupported OpusHead version".into(),
        ));
    }
    let channels = packet[9];
    if !matches!(channels, 1 | 2) {
        return Err(CueDecodeError::UnsupportedFormat(
            "only mono or stereo Opus cues are supported".into(),
        ));
    }
    let mapping_family = packet[18];
    if mapping_family != 0 {
        return Err(CueDecodeError::UnsupportedFormat(
            "unsupported Opus channel mapping family".into(),
        ));
    }
    let pre_skip = usize::from(u16::from_le_bytes([packet[10], packet[11]]));
    let output_gain_q8 = i16::from_le_bytes([packet[16], packet[17]]);
    let output_gain = if output_gain_q8 == 0 {
        1.0
    } else {
        10.0_f32.powf(f32::from(output_gain_q8) / (20.0 * 256.0))
    };
    Ok(OpusStreamHeader {
        serial,
        pre_skip,
        output_gain,
    })
}

/// Decodes an Ogg Opus bitstream to 48 kHz interleaved stereo `f32`, aborting if
/// the decoded audio exceeds `MAX_CUE_FRAMES`.
pub(super) fn decode_ogg_opus(bytes: &[u8]) -> Result<Vec<f32>, CueDecodeError> {
    let mut decoder =
        OpusDecoder::new().map_err(|err| CueDecodeError::UnsupportedFormat(err.to_string()))?;
    let mut decode_buf = vec![0.0_f32; MAX_OPUS_SAMPLES];
    let mut out = Vec::new();
    let mut pending_packet = Vec::new();
    let mut header: Option<OpusStreamHeader> = None;
    let mut saw_tags = false;
    let mut pre_skip_remaining = 0usize;
    let mut offset = 0usize;

    while offset < bytes.len() {
        let page = parse_ogg_page(bytes, offset)?;
        offset = page.next_offset;

        if let Some(ref stream) = header {
            if page.serial != stream.serial {
                continue;
            }
        } else if (page.header_type & OGG_FLAG_BOS) == 0 {
            return Err(CueDecodeError::UnsupportedFormat(
                "missing Ogg BOS page".into(),
            ));
        }

        if (page.header_type & OGG_FLAG_CONTINUED) == 0 && !pending_packet.is_empty() {
            return Err(CueDecodeError::UnsupportedFormat(
                "broken Ogg packet continuation".into(),
            ));
        }

        let is_eos = (page.header_type & OGG_FLAG_EOS) != 0;
        let mut payload_pos = 0usize;
        for &seg in page.lacing {
            let seg_len = usize::from(seg);
            let seg_end = payload_pos + seg_len;
            if pending_packet.len() + seg_len > MAX_CUE_FILE_BYTES {
                return Err(CueDecodeError::UnsupportedFormat(
                    "Ogg packet exceeds size limit".into(),
                ));
            }
            pending_packet.extend_from_slice(&page.payload[payload_pos..seg_end]);
            payload_pos = seg_end;

            if seg < 255 {
                if header.is_none() {
                    let parsed = parse_opus_head(page.serial, &pending_packet)?;
                    pre_skip_remaining = parsed.pre_skip;
                    header = Some(parsed);
                } else if !saw_tags {
                    if !pending_packet.starts_with(b"OpusTags") {
                        return Err(CueDecodeError::UnsupportedFormat(
                            "missing OpusTags packet".into(),
                        ));
                    }
                    saw_tags = true;
                } else if !pending_packet.is_empty() {
                    let frames = decoder
                        .decode_normal(&pending_packet, &mut decode_buf)
                        .map_err(|err| CueDecodeError::UnsupportedFormat(err.to_string()))?;
                    let skip = frames.min(pre_skip_remaining);
                    pre_skip_remaining -= skip;
                    let keep = frames - skip;
                    if keep > 0 {
                        let gain = header.as_ref().map_or(1.0, |h| h.output_gain);
                        let start = skip * 2;
                        let end = frames * 2;
                        if gain == 1.0 {
                            out.extend_from_slice(&decode_buf[start..end]);
                        } else {
                            out.extend(decode_buf[start..end].iter().map(|&s| s * gain));
                        }
                        let total_kept_frames = out.len() / 2;
                        // Abort strictly while decoding; only allow single-frame overshoot on the
                        // EOS page where granule_position can trim trailing Opus padding.
                        let hard_limit = if is_eos {
                            MAX_CUE_FRAMES + MAX_OPUS_SAMPLES_PER_CHANNEL
                        } else {
                            MAX_CUE_FRAMES
                        };
                        if total_kept_frames > hard_limit {
                            return Err(CueDecodeError::TooLong {
                                max_secs: MAX_CUE_DURATION_SECS,
                            });
                        }
                    }
                }
                pending_packet.clear();
            }
        }

        if is_eos && let Some(ref stream) = header {
            if page.granule_pos >= 0 {
                let total_valid = usize::try_from(page.granule_pos).unwrap_or(usize::MAX);
                let trimmed_frames = total_valid.saturating_sub(stream.pre_skip);
                let trimmed_samples = trimmed_frames.saturating_mul(2);
                if trimmed_samples < out.len() {
                    out.truncate(trimmed_samples);
                }
            }
            if out.len() / 2 > MAX_CUE_FRAMES {
                return Err(CueDecodeError::TooLong {
                    max_secs: MAX_CUE_DURATION_SECS,
                });
            }
            break;
        }
    }

    if header.is_none() || !saw_tags {
        return Err(CueDecodeError::UnsupportedFormat(
            "incomplete Ogg Opus headers".into(),
        ));
    }
    if out.len() / 2 > MAX_CUE_FRAMES {
        return Err(CueDecodeError::TooLong {
            max_secs: MAX_CUE_DURATION_SECS,
        });
    }
    Ok(out)
}
