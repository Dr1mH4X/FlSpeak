//! 音频格式几何：48kHz、20ms 帧，上行声道数由频道 codec 决定。

use std::time::Duration;

/// 协议层语音/音乐两种编码标识。
pub const VOICE_CODEC: i32 = 4;
pub const MUSIC_CODEC: i32 = 5;

/// 48kHz、20ms 的每声道样本数。
pub const FRAME_SAMPLES_PER_CHANNEL: usize = 960;
/// 48kHz、20ms 的立体声交织样本数。
pub const FRAME_SAMPLES: usize = FRAME_SAMPLES_PER_CHANNEL * 2;
/// 协议层语音帧长度。
pub const FRAME_MS: u64 = 20;

/// Opus 单包最长 120ms，解码缓冲按这个上限准备。
pub const MAX_OPUS_SAMPLES_PER_CHANNEL: usize = 5_760;
pub const MAX_OPUS_SAMPLES: usize = MAX_OPUS_SAMPLES_PER_CHANNEL * 2;

/// 上行 Opus 载荷预算：TS 的 500 字节数据报减去 8 字节 tag、5 字节头与 3 字节语音头。
pub const MAX_PACKET_BYTES: usize = 500 - 8 - 5 - 3;

/// VBR 目标平均码率；单帧包长另由 `MAX_PACKET_BYTES` 硬限制。
pub const VOICE_BITRATE_BPS: i32 = 64_000;
pub const MUSIC_BITRATE_BPS: i32 = 128_000;

/// Opus Voice（codec 4）质量档位 0..=10 对应的目标码率表（bps）。
/// 上限锁定在 64 kbps，保证 `rusty-opus` 始终停留在 SILK/Hybrid 模式以维持带内 LBRR FEC。
pub const VOICE_QUALITY_BITRATES_BPS: [i32; 11] = [
    16_000, 20_000, 24_000, 28_000, 32_000, 40_000, 48_000, 52_000, 56_000, 60_000, 64_000,
];

/// Opus Music（codec 5）质量档位 0..=10 对应的目标码率表（bps）。
/// 上限锁定在 128 kbps，为 484 字节载荷上限（193.6 kbps 硬顶）预留充足 VBR 峰值余量。
pub const MUSIC_QUALITY_BITRATES_BPS: [i32; 11] = [
    32_000, 40_000, 48_000, 56_000, 64_000, 76_000, 88_000, 96_000, 108_000, 118_000, 128_000,
];

/// 根据频道 `codec` 与 `codec_quality`（0..=10）计算编码器目标码率；未知质量回退默认上限。
pub fn channel_target_bitrate_bps(codec: i32, codec_quality: Option<i32>) -> Option<i32> {
    match codec {
        VOICE_CODEC => Some(match codec_quality {
            Some(q) => VOICE_QUALITY_BITRATES_BPS[q.clamp(0, 10) as usize],
            None => VOICE_BITRATE_BPS,
        }),
        MUSIC_CODEC => Some(match codec_quality {
            Some(q) => MUSIC_QUALITY_BITRATES_BPS[q.clamp(0, 10) as usize],
            None => MUSIC_BITRATE_BPS,
        }),
        _ => None,
    }
}

/// 将目标码率夹紧在对应频道编码的安全区间内。
pub fn clamp_codec_bitrate_bps(codec: i32, bitrate_bps: i32) -> i32 {
    match codec {
        VOICE_CODEC => bitrate_bps.clamp(
            VOICE_QUALITY_BITRATES_BPS[0],
            VOICE_QUALITY_BITRATES_BPS[10],
        ),
        MUSIC_CODEC => bitrate_bps.clamp(
            MUSIC_QUALITY_BITRATES_BPS[0],
            MUSIC_QUALITY_BITRATES_BPS[10],
        ),
        _ => bitrate_bps,
    }
}

/// 48kHz 立体声：解码与混音的中间格式。
pub const OPUS_STEREO: AudioFormat = AudioFormat {
    sample_rate_hz: 48_000,
    channels: 2,
};

/// 48kHz 单声道：codec 4 的上行格式。
pub const OPUS_MONO: AudioFormat = AudioFormat {
    sample_rate_hz: 48_000,
    channels: 1,
};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct AudioFormat {
    pub sample_rate_hz: u32,
    pub channels: u16,
}

impl AudioFormat {
    pub const fn samples_per_channel(&self, duration: Duration) -> usize {
        (self.sample_rate_hz as u64 * duration.as_millis() as u64 / 1000) as usize
    }

    pub const fn samples(&self, duration: Duration) -> usize {
        self.samples_per_channel(duration) * self.channels as usize
    }

    pub const fn duration_of(&self, samples: usize) -> Duration {
        let frames = samples / self.channels as usize;
        Duration::from_micros((frames as u64 * 1_000_000) / self.sample_rate_hz as u64)
    }
}

pub fn is_supported_codec(codec: i32) -> bool {
    matches!(codec, VOICE_CODEC | MUSIC_CODEC)
}

/// 频道 codec → 上行声道数。未知 codec 返回 `None`。
pub fn codec_channels(codec: i32) -> Option<u16> {
    match codec {
        VOICE_CODEC => Some(1),
        MUSIC_CODEC => Some(2),
        _ => None,
    }
}

/// 频道 codec → 上行格式。
pub fn codec_format(codec: i32) -> Option<AudioFormat> {
    codec_channels(codec).map(|channels| AudioFormat {
        sample_rate_hz: 48_000,
        channels,
    })
}

pub fn frame_samples(channels: u16) -> usize {
    FRAME_SAMPLES_PER_CHANNEL * channels as usize
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn frame_geometry_matches_pcm_geometry() {
        assert_eq!(FRAME_SAMPLES_PER_CHANNEL, 960);
        assert_eq!(FRAME_SAMPLES, 1920);
        assert_eq!(MAX_OPUS_SAMPLES_PER_CHANNEL, 5760);
        assert_eq!(
            OPUS_STEREO.duration_of(FRAME_SAMPLES),
            Duration::from_millis(20)
        );
        assert_eq!(
            OPUS_MONO.duration_of(FRAME_SAMPLES_PER_CHANNEL),
            Duration::from_millis(20)
        );
    }

    #[test]
    fn codec_ids_follow_protocol() {
        assert_eq!(VOICE_CODEC, 4);
        assert_eq!(MUSIC_CODEC, 5);
        assert_eq!(codec_channels(VOICE_CODEC), Some(1));
        assert_eq!(codec_channels(MUSIC_CODEC), Some(2));
        assert_eq!(codec_channels(0), None);
        assert!(is_supported_codec(4));
        assert!(!is_supported_codec(3));
    }

    #[test]
    fn channel_quality_bitrate_curve_is_monotonic_and_bounded() {
        for (codec, table, default_bps) in [
            (VOICE_CODEC, &VOICE_QUALITY_BITRATES_BPS, VOICE_BITRATE_BPS),
            (MUSIC_CODEC, &MUSIC_QUALITY_BITRATES_BPS, MUSIC_BITRATE_BPS),
        ] {
            assert_eq!(channel_target_bitrate_bps(codec, None), Some(default_bps));
            assert_eq!(channel_target_bitrate_bps(codec, Some(-5)), Some(table[0]));
            assert_eq!(channel_target_bitrate_bps(codec, Some(99)), Some(table[10]));
            for q in 0..=10 {
                assert_eq!(
                    channel_target_bitrate_bps(codec, Some(q)),
                    Some(table[q as usize])
                );
                if q > 0 {
                    assert!(table[q as usize] > table[(q - 1) as usize]);
                }
            }
        }
        assert_eq!(channel_target_bitrate_bps(3, Some(6)), None);
        assert_eq!(clamp_codec_bitrate_bps(VOICE_CODEC, 96_000), 64_000);
        assert_eq!(clamp_codec_bitrate_bps(VOICE_CODEC, 6_000), 16_000);
        assert_eq!(clamp_codec_bitrate_bps(MUSIC_CODEC, 200_000), 128_000);
    }
}
