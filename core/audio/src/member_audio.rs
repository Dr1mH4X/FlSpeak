//! Per-member local playback gain and mute parameters (pure, always compiled).

/// Minimum allowed local volume offset in percent (-100% -> silence / 0.0 linear gain).
pub const MIN_MEMBER_VOLUME_OFFSET: i32 = -100;
/// Maximum allowed local volume offset in percent (+100% -> 2.0 linear gain).
pub const MAX_MEMBER_VOLUME_OFFSET: i32 = 100;
/// Default local volume offset in percent (0% -> unity / 1.0 linear gain).
pub const DEFAULT_MEMBER_VOLUME_OFFSET: i32 = 0;

/// Clamps a local volume offset into `[-100, 100]`.
pub fn clamp_member_volume_offset(offset_percent: i32) -> i32 {
    offset_percent.clamp(MIN_MEMBER_VOLUME_OFFSET, MAX_MEMBER_VOLUME_OFFSET)
}

/// Converts a signed local volume offset (`-100..=100`) to a linear amplitude gain (`0.0..=2.0`).
pub fn member_volume_offset_to_linear(offset_percent: i32) -> f32 {
    let clamped = clamp_member_volume_offset(offset_percent);
    (100 + clamped) as f32 / 100.0
}

/// Runtime local playback override resolved for an active remote `client_id`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct MemberAudioParams {
    pub volume_offset_percent: i32,
    pub muted: bool,
}

impl MemberAudioParams {
    pub fn normalized(volume_offset_percent: i32, muted: bool) -> Self {
        Self {
            volume_offset_percent: clamp_member_volume_offset(volume_offset_percent),
            muted,
        }
    }

    pub fn is_default(self) -> bool {
        self.volume_offset_percent == DEFAULT_MEMBER_VOLUME_OFFSET && !self.muted
    }

    pub fn effective_gain(self) -> f32 {
        if self.muted {
            0.0
        } else {
            member_volume_offset_to_linear(self.volume_offset_percent)
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn offset_clamps_to_signed_bounds() {
        assert_eq!(clamp_member_volume_offset(-250), MIN_MEMBER_VOLUME_OFFSET);
        assert_eq!(clamp_member_volume_offset(250), MAX_MEMBER_VOLUME_OFFSET);
        assert_eq!(clamp_member_volume_offset(0), DEFAULT_MEMBER_VOLUME_OFFSET);
        assert_eq!(clamp_member_volume_offset(-35), -35);
        assert_eq!(clamp_member_volume_offset(42), 42);
    }

    #[test]
    fn linear_gain_maps_minus_hundred_zero_and_plus_hundred() {
        assert!((member_volume_offset_to_linear(-100) - 0.0).abs() < 1e-6);
        assert!((member_volume_offset_to_linear(0) - 1.0).abs() < 1e-6);
        assert!((member_volume_offset_to_linear(100) - 2.0).abs() < 1e-6);
        assert!((member_volume_offset_to_linear(-50) - 0.5).abs() < 1e-6);
        assert!((member_volume_offset_to_linear(50) - 1.5).abs() < 1e-6);
    }

    #[test]
    fn muted_member_resolves_to_zero_gain_and_non_default() {
        let default_params = MemberAudioParams::default();
        assert!(default_params.is_default());
        assert!((default_params.effective_gain() - 1.0).abs() < 1e-6);

        let boosted_muted = MemberAudioParams::normalized(100, true);
        assert!(!boosted_muted.is_default());
        assert_eq!(boosted_muted.effective_gain(), 0.0);

        let quiet_unmuted = MemberAudioParams::normalized(-150, false);
        assert_eq!(quiet_unmuted.volume_offset_percent, -100);
        assert!(!quiet_unmuted.is_default());
        assert_eq!(quiet_unmuted.effective_gain(), 0.0);
    }
}
