use std::f32::consts::TAU;
use std::path::PathBuf;

use super::*;
use crate::codec::OpusEncoder;
use crate::format::{FRAME_SAMPLES, FRAME_SAMPLES_PER_CHANNEL, MAX_PACKET_BYTES, MUSIC_CODEC};

fn build_pcm_wav(sample_rate: u32, channels: u16, samples_i16: &[i16]) -> Vec<u8> {
    let data_bytes = (samples_i16.len() * 2) as u32;
    let byte_rate = sample_rate * u32::from(channels) * 2;
    let block_align = channels * 2;
    let riff_size = 36 + data_bytes;
    let mut out = Vec::with_capacity(44 + data_bytes as usize);
    out.extend_from_slice(b"RIFF");
    out.extend_from_slice(&riff_size.to_le_bytes());
    out.extend_from_slice(b"WAVE");
    out.extend_from_slice(b"fmt ");
    out.extend_from_slice(&16u32.to_le_bytes());
    out.extend_from_slice(&1u16.to_le_bytes()); // PCM
    out.extend_from_slice(&channels.to_le_bytes());
    out.extend_from_slice(&sample_rate.to_le_bytes());
    out.extend_from_slice(&byte_rate.to_le_bytes());
    out.extend_from_slice(&block_align.to_le_bytes());
    out.extend_from_slice(&16u16.to_le_bytes());
    out.extend_from_slice(b"data");
    out.extend_from_slice(&data_bytes.to_le_bytes());
    for &sample in samples_i16 {
        out.extend_from_slice(&sample.to_le_bytes());
    }
    out
}

fn ogg_crc(data: &[u8]) -> u32 {
    let mut crc = 0u32;
    for &byte in data {
        crc ^= u32::from(byte) << 24;
        for _ in 0..8 {
            if crc & 0x8000_0000 != 0 {
                crc = (crc << 1) ^ 0x04c1_1db7;
            } else {
                crc <<= 1;
            }
        }
    }
    crc
}

fn push_ogg_page(
    out: &mut Vec<u8>,
    header_type: u8,
    granule_pos: i64,
    serial: u32,
    page_seq: u32,
    packet: &[u8],
) {
    let mut lacing = Vec::new();
    let mut remaining = packet.len();
    while remaining >= 255 {
        lacing.push(255u8);
        remaining -= 255;
    }
    lacing.push(remaining as u8);

    let start = out.len();
    out.extend_from_slice(b"OggS");
    out.push(0); // version
    out.push(header_type);
    out.extend_from_slice(&granule_pos.to_le_bytes());
    out.extend_from_slice(&serial.to_le_bytes());
    out.extend_from_slice(&page_seq.to_le_bytes());
    out.extend_from_slice(&0u32.to_le_bytes()); // CRC placeholder
    out.push(lacing.len() as u8);
    out.extend_from_slice(&lacing);
    out.extend_from_slice(packet);

    let crc = ogg_crc(&out[start..]);
    out[start + 22..start + 26].copy_from_slice(&crc.to_le_bytes());
}

fn build_synthetic_ogg_opus(frame_count: usize, pre_skip: u16) -> Vec<u8> {
    let mut out = Vec::new();
    let serial = 0x1122_3344u32;

    // OpusHead
    let mut head = Vec::with_capacity(19);
    head.extend_from_slice(b"OpusHead");
    head.push(1); // version
    head.push(2); // channels
    head.extend_from_slice(&pre_skip.to_le_bytes());
    head.extend_from_slice(&48_000u32.to_le_bytes());
    head.extend_from_slice(&0i16.to_le_bytes()); // output gain
    head.push(0); // mapping family 0
    push_ogg_page(&mut out, 0x02, 0, serial, 0, &head);

    // OpusTags
    let mut tags = Vec::new();
    tags.extend_from_slice(b"OpusTags");
    tags.extend_from_slice(&4u32.to_le_bytes());
    tags.extend_from_slice(b"test");
    tags.extend_from_slice(&0u32.to_le_bytes());
    push_ogg_page(&mut out, 0x00, 0, serial, 1, &tags);

    let mut encoder = OpusEncoder::new(MUSIC_CODEC).expect("music encoder must construct");
    let mut packet = [0u8; MAX_PACKET_BYTES];
    let mut granule = 0i64;
    for i in 0..frame_count {
        let mut pcm = vec![0.0f32; FRAME_SAMPLES];
        for f in 0..FRAME_SAMPLES_PER_CHANNEL {
            let t = (i * FRAME_SAMPLES_PER_CHANNEL + f) as f32 / 48_000.0;
            let sample = (TAU * 440.0 * t).sin() * 0.3;
            pcm[f * 2] = sample;
            pcm[f * 2 + 1] = sample;
        }
        let written = encoder
            .encode(&pcm, &mut packet)
            .expect("opus encode must succeed");
        granule += FRAME_SAMPLES_PER_CHANNEL as i64;
        let header_type = if i + 1 == frame_count { 0x04 } else { 0x00 };
        push_ogg_page(
            &mut out,
            header_type,
            granule,
            serial,
            (i + 2) as u32,
            &packet[..written],
        );
    }
    out
}

#[test]
fn decodes_all_thirteen_builtin_ogg_opus_assets() {
    let assets_dir = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("..")
        .join("..")
        .join("assets")
        .join("sounds");
    for cue in SoundCueKind::ALL {
        let path = assets_dir.join(format!("{}.ogg", cue.id()));
        let bytes = std::fs::read(&path)
            .unwrap_or_else(|err| panic!("failed to read {}: {err}", path.display()));
        let pcm = decode_cue_bytes(&bytes, Some("ogg"))
            .unwrap_or_else(|err| panic!("failed to decode {}: {err}", cue.id()));
        assert!(
            pcm.len() >= 2 && pcm.len().is_multiple_of(2),
            "cue={}",
            cue.id()
        );
        let frames = pcm.len() / 2;
        assert!(frames <= MAX_CUE_FRAMES, "cue={} frames={frames}", cue.id());
        let peak = pcm.iter().fold(0.0f32, |acc, s| acc.max(s.abs()));
        assert!(
            peak > 0.01 && peak <= CUE_PEAK_CEILING + 1e-5,
            "cue={} peak={peak}",
            cue.id()
        );
        assert!(pcm.iter().all(|s| s.is_finite()), "cue={}", cue.id());
        assert!(pcm[0].abs() <= 0.02 && pcm[pcm.len() - 1].abs() <= 0.02);
    }
}

#[test]
fn decodes_mono_22050_and_stereo_48000_wav_and_applies_peak_limiting() {
    // Mono 22.05 kHz full-scale sine -> resampled to 48 kHz stereo and limited to <= 0.85.
    let mono_frames = 2_205usize; // 0.1 s
    let mono_samples: Vec<i16> = (0..mono_frames)
        .map(|i| ((TAU * 440.0 * i as f32 / 22_050.0).sin() * 32_767.0) as i16)
        .collect();
    let wav_mono = build_pcm_wav(22_050, 1, &mono_samples);
    let decoded_mono = decode_cue_bytes(&wav_mono, Some("wav")).unwrap();
    let frames = decoded_mono.len() / 2;
    assert!((4_750..=4_850).contains(&frames), "frames={frames}");
    let peak = decoded_mono.iter().fold(0.0f32, |acc, s| acc.max(s.abs()));
    assert!(
        peak > 0.80 && peak <= CUE_PEAK_CEILING + 1e-5,
        "peak={peak}"
    );
    // Left and right must match for mono source.
    for pair in decoded_mono.as_chunks::<2>().0 {
        assert!((pair[0] - pair[1]).abs() < 1e-5);
    }

    // Stereo 48 kHz full-scale square wave -> limited to <= CUE_PEAK_CEILING and tapered.
    let mut stereo_samples = Vec::with_capacity(4_800 * 2);
    for i in 0..4_800 {
        let v = if i % 40 < 20 { 32_767i16 } else { -32_767i16 };
        stereo_samples.push(v);
        stereo_samples.push(v);
    }
    let wav_stereo = build_pcm_wav(48_000, 2, &stereo_samples);
    let decoded_stereo = decode_cue_bytes(&wav_stereo, Some("wav")).unwrap();
    assert_eq!(decoded_stereo.len(), 4_800 * 2);
    let stereo_peak = decoded_stereo
        .iter()
        .fold(0.0f32, |acc, s| acc.max(s.abs()));
    assert!(
        (stereo_peak - CUE_PEAK_CEILING).abs() < 1e-3,
        "stereo_peak={stereo_peak}"
    );
    assert!(decoded_stereo[0].abs() < 0.02);
    assert!(decoded_stereo[decoded_stereo.len() - 1].abs() < 0.02);
}

#[test]
fn rejects_overlong_wav_and_ogg_opus_via_streaming_cutoff() {
    // 5.2s stereo 48kHz WAV (~1 MiB, below MAX_CUE_FILE_BYTES, above MAX_CUE_DURATION_SECS).
    let wav_frames = 48_000 * 5 + 9_600;
    let wav_samples = vec![8_000i16; wav_frames]; // 5.2s mono 48kHz (~500 KiB)
    let wav = build_pcm_wav(48_000, 1, &wav_samples);
    assert!(wav.len() < MAX_CUE_FILE_BYTES);
    assert_eq!(
        decode_cue_bytes(&wav, Some("wav")),
        Err(CueDecodeError::TooLong {
            max_secs: MAX_CUE_DURATION_SECS,
        })
    );

    // 5.2s Ogg Opus (260 x 20ms frames).
    let long_ogg = build_synthetic_ogg_opus(260, 312);
    assert!(long_ogg.len() < MAX_CUE_FILE_BYTES);
    assert_eq!(
        decode_cue_bytes(&long_ogg, Some("ogg")),
        Err(CueDecodeError::TooLong {
            max_secs: MAX_CUE_DURATION_SECS,
        })
    );

    // Exact 5.0s Ogg Opus with pre_skip trims cleanly and succeeds.
    let exact_ogg = build_synthetic_ogg_opus(250, 0);
    let decoded = decode_cue_bytes(&exact_ogg, Some("ogg")).unwrap();
    assert_eq!(decoded.len() / 2, MAX_CUE_FRAMES);
}

#[test]
fn rejects_oversized_empty_and_corrupt_inputs() {
    let oversized = vec![0u8; MAX_CUE_FILE_BYTES + 1];
    assert!(matches!(
        decode_cue_bytes(&oversized, Some("wav")),
        Err(CueDecodeError::TooLarge { .. })
    ));
    assert!(matches!(
        decode_cue_bytes(&[], Some("ogg")),
        Err(CueDecodeError::UnsupportedFormat(_))
    ));
    assert!(matches!(
        decode_cue_bytes(b"not an audio file at all", Some("wav")),
        Err(CueDecodeError::UnsupportedFormat(_))
    ));
}
