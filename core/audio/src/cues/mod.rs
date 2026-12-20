//! Local event sound cue identifiers, limits, and decoding.

#[cfg(feature = "audio")]
mod decode;
#[cfg(feature = "audio")]
mod ogg_opus;
#[cfg(all(test, feature = "audio"))]
mod tests;

#[cfg(feature = "audio")]
pub use decode::{CUE_EDGE_TAPER_FRAMES, decode_cue_bytes};

/// Maximum accepted custom cue file size in bytes (2 MiB).
pub const MAX_CUE_FILE_BYTES: usize = 2 * 1024 * 1024;
/// Maximum accepted cue duration in seconds.
pub const MAX_CUE_DURATION_SECS: usize = 5;
/// Maximum decoded cue length in 48 kHz frames (`48_000 * 5`).
pub const MAX_CUE_FRAMES: usize = 48_000 * MAX_CUE_DURATION_SECS;
/// Peak ceiling enforced on decoded cue PCM to prevent harsh clipping when mixed.
pub const CUE_PEAK_CEILING: f32 = 0.85;

/// Mutual-exclusion group for local sound cues.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum CueGroup {
    Connection,
    Channel,
    Poke,
    DirectMessage,
    Microphone,
    Speaker,
    ScreenShare,
}

/// Built-in and user-replaceable local event sound cue identifiers.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum SoundCueKind {
    Connect,
    Disconnect,
    ChannelJoin,
    ChannelLeave,
    Poke,
    DmReceive,
    MicUnmute,
    MicMute,
    SpeakerUnmute,
    SpeakerMute,
    StreamStart,
    StreamJoin,
    StreamStop,
}

impl SoundCueKind {
    pub const ALL: [Self; 13] = [
        Self::Connect,
        Self::Disconnect,
        Self::ChannelJoin,
        Self::ChannelLeave,
        Self::Poke,
        Self::DmReceive,
        Self::MicUnmute,
        Self::MicMute,
        Self::SpeakerUnmute,
        Self::SpeakerMute,
        Self::StreamStart,
        Self::StreamJoin,
        Self::StreamStop,
    ];

    pub const fn id(self) -> &'static str {
        match self {
            Self::Connect => "connect",
            Self::Disconnect => "disconnect",
            Self::ChannelJoin => "channel_join",
            Self::ChannelLeave => "channel_leave",
            Self::Poke => "poke",
            Self::DmReceive => "dm_receive",
            Self::MicUnmute => "mic_unmute",
            Self::MicMute => "mic_mute",
            Self::SpeakerUnmute => "speaker_unmute",
            Self::SpeakerMute => "speaker_mute",
            Self::StreamStart => "stream_start",
            Self::StreamJoin => "stream_join",
            Self::StreamStop => "stream_stop",
        }
    }

    pub fn from_id(id: &str) -> Option<Self> {
        match id {
            "connect" => Some(Self::Connect),
            "disconnect" => Some(Self::Disconnect),
            "channel_join" => Some(Self::ChannelJoin),
            "channel_leave" => Some(Self::ChannelLeave),
            "poke" => Some(Self::Poke),
            "dm_receive" => Some(Self::DmReceive),
            "mic_unmute" => Some(Self::MicUnmute),
            "mic_mute" => Some(Self::MicMute),
            "speaker_unmute" => Some(Self::SpeakerUnmute),
            "speaker_mute" => Some(Self::SpeakerMute),
            "stream_start" => Some(Self::StreamStart),
            "stream_join" => Some(Self::StreamJoin),
            "stream_stop" => Some(Self::StreamStop),
            _ => None,
        }
    }

    pub const fn group(self) -> CueGroup {
        match self {
            Self::Connect | Self::Disconnect => CueGroup::Connection,
            Self::ChannelJoin | Self::ChannelLeave => CueGroup::Channel,
            Self::Poke => CueGroup::Poke,
            Self::DmReceive => CueGroup::DirectMessage,
            Self::MicUnmute | Self::MicMute => CueGroup::Microphone,
            Self::SpeakerUnmute | Self::SpeakerMute => CueGroup::Speaker,
            Self::StreamStart | Self::StreamJoin | Self::StreamStop => CueGroup::ScreenShare,
        }
    }
}

/// Errors produced when validating or decoding sound cue audio data.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum CueDecodeError {
    #[error("sound cue exceeds maximum file size ({size} > {max} bytes)")]
    TooLarge { size: usize, max: usize },

    #[error("sound cue exceeds maximum duration of {max_secs} seconds")]
    TooLong { max_secs: usize },

    #[error("unsupported or invalid sound cue format: {0}")]
    UnsupportedFormat(String),
}

#[cfg(test)]
mod pure_tests {
    use super::*;

    #[test]
    fn sound_cue_ids_round_trip_and_cover_seven_groups() {
        assert_eq!(SoundCueKind::ALL.len(), 13);
        for cue in SoundCueKind::ALL {
            assert_eq!(SoundCueKind::from_id(cue.id()), Some(cue));
        }
        assert_eq!(SoundCueKind::from_id("ptt_start"), None);
        assert_eq!(SoundCueKind::from_id("ptt_stop"), None);
        assert_eq!(SoundCueKind::Connect.group(), CueGroup::Connection);
        assert_eq!(SoundCueKind::Disconnect.group(), CueGroup::Connection);
        assert_eq!(SoundCueKind::ChannelJoin.group(), CueGroup::Channel);
        assert_eq!(SoundCueKind::ChannelLeave.group(), CueGroup::Channel);
        assert_eq!(SoundCueKind::Poke.group(), CueGroup::Poke);
        assert_eq!(SoundCueKind::DmReceive.group(), CueGroup::DirectMessage);
        assert_eq!(SoundCueKind::MicUnmute.group(), CueGroup::Microphone);
        assert_eq!(SoundCueKind::MicMute.group(), CueGroup::Microphone);
        assert_eq!(SoundCueKind::SpeakerUnmute.group(), CueGroup::Speaker);
        assert_eq!(SoundCueKind::SpeakerMute.group(), CueGroup::Speaker);
        assert_eq!(SoundCueKind::StreamStart.group(), CueGroup::ScreenShare);
        assert_eq!(SoundCueKind::StreamJoin.group(), CueGroup::ScreenShare);
        assert_eq!(SoundCueKind::StreamStop.group(), CueGroup::ScreenShare);
    }
}
