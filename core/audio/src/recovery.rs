//! 音频流错误分类、退避恢复状态机与虚拟默认设备推断。
//!
//! 纯逻辑不依赖 `cpal`，确保无 `audio` feature 时也可完整编译与单测。

use std::time::{Duration, Instant};

pub const RECOVERY_BACKOFF: [Duration; 4] = [
    Duration::from_millis(200),
    Duration::from_millis(500),
    Duration::from_millis(1_000),
    Duration::from_millis(2_000),
];

/// Minimum uptime after a stream opens before a disconnect resets rebuild backoff.
pub const STREAM_STABILITY_WINDOW: Duration = Duration::from_secs(2);

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum StreamErrorKind {
    /// 后端已自动重路由到新的默认设备，现有流仍有效，无需重建。
    DeviceChanged,
    /// 设备断开或流已失效，必须关闭并重建。
    Disconnected,
    /// 系统拒绝权限，不应自动重试。
    PermissionDenied,
    /// 欠载/过载或实时调度提示等非致命信息，忽略即可。
    NonFatal,
    /// 其他错误，按断流做有限次重建尝试。
    Other,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct StreamError {
    pub kind: StreamErrorKind,
    pub message: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RecoveryFailure {
    Scheduled { next_at: Instant, attempt: u32 },
    Exhausted,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum RecoveryState {
    #[default]
    Idle,
    Active,
    RetryPending {
        next_at: Instant,
        attempt: u32,
    },
    Failed,
}

impl RecoveryState {
    pub fn reset(&mut self) {
        *self = Self::Idle;
    }

    pub fn on_open_succeeded(&mut self) {
        *self = Self::Active;
    }

    pub fn on_open_failed(&mut self, now: Instant, retryable: bool) -> RecoveryFailure {
        if !retryable {
            *self = Self::Failed;
            return RecoveryFailure::Exhausted;
        }
        let attempt = match *self {
            Self::RetryPending { attempt, .. } => attempt,
            Self::Idle | Self::Active | Self::Failed => 0,
        };
        self.schedule_backoff(now, attempt)
    }

    pub fn schedule_backoff(&mut self, now: Instant, attempt: u32) -> RecoveryFailure {
        let Some(&delay) = RECOVERY_BACKOFF.get(attempt as usize) else {
            *self = Self::Failed;
            return RecoveryFailure::Exhausted;
        };
        let next_attempt = attempt + 1;
        let next_at = now + delay;
        *self = Self::RetryPending {
            next_at,
            attempt: next_attempt,
        };
        RecoveryFailure::Scheduled {
            next_at,
            attempt: next_attempt,
        }
    }

    pub fn next_deadline(&self) -> Option<Instant> {
        match *self {
            Self::RetryPending { next_at, .. } => Some(next_at),
            Self::Idle | Self::Active | Self::Failed => None,
        }
    }

    pub fn due_for_retry(&self, now: Instant) -> bool {
        matches!(*self, Self::RetryPending { next_at, .. } if now >= next_at)
    }

    /// Wakes a failed stream on device topology change, or pulls a long pending backoff closer
    /// without resetting `attempt` to avoid rapid unplug/replug retry storms.
    pub fn schedule_device_change(&mut self, next_at: Instant) -> bool {
        match *self {
            Self::Failed => {
                *self = Self::RetryPending {
                    next_at,
                    attempt: 0,
                };
                true
            }
            Self::RetryPending {
                next_at: existing,
                attempt,
            } if next_at < existing => {
                *self = Self::RetryPending { next_at, attempt };
                true
            }
            Self::Idle | Self::Active | Self::RetryPending { .. } => false,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RebuildDecision {
    Immediate,
    Deferred(RecoveryFailure),
}

/// Tracks stream uptime so flapping streams back off instead of rebuilding in a tight loop.
#[derive(Debug, Clone, Copy, Default)]
pub struct RebuildTracker {
    opened_at: Option<Instant>,
    attempt: u32,
}

impl RebuildTracker {
    pub fn reset(&mut self) {
        self.opened_at = None;
        self.attempt = 0;
    }

    pub fn on_opened(&mut self, now: Instant) {
        self.opened_at = Some(now);
    }

    pub fn on_disconnect(&mut self, now: Instant, recovery: &mut RecoveryState) -> RebuildDecision {
        if let Some(opened_at) = self.opened_at.take()
            && now.saturating_duration_since(opened_at) < STREAM_STABILITY_WINDOW
        {
            let outcome = recovery.schedule_backoff(now, self.attempt);
            if let RecoveryFailure::Scheduled { attempt, .. } = outcome {
                self.attempt = attempt;
            } else {
                self.attempt = 0;
            }
            return RebuildDecision::Deferred(outcome);
        }
        self.attempt = 0;
        recovery.reset();
        RebuildDecision::Immediate
    }
}

/// 无可用输入设备或无法解析物理设备指纹时的回退记忆键。
pub const DEFAULT_DEVICE_MEMORY_KEY: &str = "default";

/// 判断设备 ID 是否指向虚拟默认设备占位（如 Android AAudio 的 `-1` / `aaudio:-1`）。
pub fn is_virtual_default_device_id(id: &str) -> bool {
    let device_part = id.split_once(':').map_or(id, |(_, rest)| rest);
    device_part == "-1"
}

/// 生成跨会话稳定的设备记忆键：桌面端保留非虚拟 `cpal` 端点 ID，
/// Android AAudio 规避易变数字编号，改用「接口 + 设备类型 + 地址 + 名称」组合指纹。
pub fn stable_device_memory_key(
    id: &str,
    name: &str,
    kind_tag: Option<&str>,
    interface_tag: Option<&str>,
    address: Option<&str>,
) -> String {
    let trimmed_id = id.trim();
    if trimmed_id.is_empty() || is_virtual_default_device_id(trimmed_id) {
        return DEFAULT_DEVICE_MEMORY_KEY.to_string();
    }
    if trimmed_id.starts_with("aaudio:") {
        let iface = interface_tag
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .unwrap_or("unknown");
        let kind = kind_tag
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .unwrap_or("unknown");
        let addr = address.map(str::trim).unwrap_or("");
        let clean_name = name.trim();
        let effective_name = if clean_name.is_empty() || clean_name == trimmed_id {
            ""
        } else {
            clean_name
        };
        if addr.is_empty() && effective_name.is_empty() {
            return format!("android:{iface}:{kind}");
        }
        return format!("android:{iface}:{kind}:{addr}:{effective_name}");
    }
    trimmed_id.to_string()
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct DeviceCandidate {
    pub is_builtin: bool,
    pub is_speaker: bool,
    pub is_microphone: bool,
}

/// 当系统的 `default_*_device()` 返回虚拟占位 ID、无法在具体设备列表里直接匹配时，
/// 根据设备描述推断默认的内置扬声器或内置麦克风索引。
pub fn pick_fallback_default_index(input: bool, candidates: &[DeviceCandidate]) -> Option<usize> {
    if input {
        candidates
            .iter()
            .position(|c| c.is_builtin && c.is_microphone)
            .or_else(|| candidates.iter().position(|c| c.is_microphone))
            .or_else(|| candidates.iter().position(|c| c.is_builtin))
    } else {
        candidates
            .iter()
            .position(|c| c.is_builtin && c.is_speaker)
            .or_else(|| candidates.iter().position(|c| c.is_speaker))
            .or_else(|| candidates.iter().position(|c| c.is_builtin))
    }
}

/// 用于过滤与去重 Android 音频设备的精简设备类别。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DeviceKind {
    Speaker,
    Microphone,
    Earpiece,
    Virtual,
    Tuner,
    Unknown,
    Other,
}

/// 用于过滤与去重 Android 音频设备的接口来源。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DeviceInterfaceKind {
    BuiltIn,
    Virtual,
    Unknown,
    Other,
}

/// Android 枚举候选设备元数据。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct AndroidDeviceCandidate<'a> {
    pub kind: DeviceKind,
    pub interface: DeviceInterfaceKind,
    pub is_default: bool,
    pub is_virtual_default: bool,
    pub address: Option<&'a str>,
}

/// 过滤 Android 虚拟/系统内部路由端点，并对多颗物理内置麦克风（或重复内置扬声器）
/// 只保留主设备，返回应保留的原始候选索引（按原顺序）。
pub fn select_android_device_indices(
    input: bool,
    candidates: &[AndroidDeviceCandidate<'_>],
) -> Vec<usize> {
    let target_kind = if input {
        DeviceKind::Microphone
    } else {
        DeviceKind::Speaker
    };

    let mut primary_builtin: Option<((u8, usize), usize)> = None;
    let mut eligible = vec![false; candidates.len()];

    for (index, candidate) in candidates.iter().enumerate() {
        if candidate.is_virtual_default
            || candidate.kind == DeviceKind::Virtual
            || candidate.interface == DeviceInterfaceKind::Virtual
            || (matches!(candidate.kind, DeviceKind::Unknown | DeviceKind::Tuner)
                && candidate.interface == DeviceInterfaceKind::Unknown)
        {
            continue;
        }

        if candidate.kind == target_kind && candidate.interface == DeviceInterfaceKind::BuiltIn {
            let priority = if candidate.is_default {
                0
            } else if input
                && candidate
                    .address
                    .is_some_and(|addr| addr.trim().eq_ignore_ascii_case("bottom"))
            {
                1
            } else if candidate.address.is_none_or(|addr| addr.trim().is_empty()) {
                2
            } else {
                3
            };
            let rank = (priority, index);
            if primary_builtin.is_none_or(|(best_rank, _)| rank < best_rank) {
                primary_builtin = Some((rank, index));
            }
            continue;
        }

        eligible[index] = true;
    }

    if let Some((_, winner_index)) = primary_builtin {
        eligible[winner_index] = true;
    }

    eligible
        .into_iter()
        .enumerate()
        .filter_map(|(index, keep)| keep.then_some(index))
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn recovery_schedules_backoff_then_exhausts() {
        let mut state = RecoveryState::default();
        let t0 = Instant::now();

        for (idx, expected_delay) in RECOVERY_BACKOFF.iter().enumerate() {
            let outcome = state.on_open_failed(t0, true);
            assert_eq!(
                outcome,
                RecoveryFailure::Scheduled {
                    next_at: t0 + *expected_delay,
                    attempt: (idx + 1) as u32,
                }
            );
            assert!(!state.due_for_retry(t0 + *expected_delay - Duration::from_millis(1)));
            assert!(state.due_for_retry(t0 + *expected_delay));
        }

        assert_eq!(state.on_open_failed(t0, true), RecoveryFailure::Exhausted);
        assert_eq!(state, RecoveryState::Failed);
        assert_eq!(state.next_deadline(), None);
    }

    #[test]
    fn non_retryable_error_fails_immediately_and_open_resets() {
        let mut state = RecoveryState::default();
        let t0 = Instant::now();
        assert_eq!(state.on_open_failed(t0, false), RecoveryFailure::Exhausted);
        assert_eq!(state, RecoveryState::Failed);

        state.on_open_succeeded();
        assert_eq!(state, RecoveryState::Active);
        assert_eq!(
            state.on_open_failed(t0, true),
            RecoveryFailure::Scheduled {
                next_at: t0 + RECOVERY_BACKOFF[0],
                attempt: 1,
            }
        );

        state.reset();
        assert_eq!(state, RecoveryState::Idle);
    }

    #[test]
    fn schedule_device_change_wakes_failed_and_pulls_pending_closer_without_resetting_attempt() {
        let t0 = Instant::now();

        let mut failed = RecoveryState::Failed;
        let wake_at = t0 + Duration::from_millis(150);
        assert!(failed.schedule_device_change(wake_at));
        assert_eq!(
            failed,
            RecoveryState::RetryPending {
                next_at: wake_at,
                attempt: 0,
            }
        );

        let mut pending = RecoveryState::RetryPending {
            next_at: t0 + Duration::from_secs(2),
            attempt: 3,
        };
        let earlier = t0 + Duration::from_millis(150);
        assert!(pending.schedule_device_change(earlier));
        assert_eq!(
            pending,
            RecoveryState::RetryPending {
                next_at: earlier,
                attempt: 3,
            }
        );

        // Equal or later deadline must keep the existing earlier deadline.
        assert!(!pending.schedule_device_change(earlier));
        assert!(!pending.schedule_device_change(earlier + Duration::from_millis(50)));
        assert_eq!(
            pending,
            RecoveryState::RetryPending {
                next_at: earlier,
                attempt: 3,
            }
        );

        let mut idle = RecoveryState::Idle;
        assert!(!idle.schedule_device_change(wake_at));
        assert_eq!(idle, RecoveryState::Idle);

        let mut active = RecoveryState::Active;
        assert!(!active.schedule_device_change(wake_at));
        assert_eq!(active, RecoveryState::Active);
    }

    #[test]
    fn virtual_default_id_and_builtin_fallback_heuristics() {
        assert!(is_virtual_default_device_id("-1"));
        assert!(is_virtual_default_device_id("aaudio:-1"));
        assert!(!is_virtual_default_device_id("aaudio:2"));
        assert!(!is_virtual_default_device_id(
            "coreaudio:BuiltInSpeakerDevice"
        ));

        let outputs = [
            DeviceCandidate {
                is_builtin: true,
                is_speaker: false,
                is_microphone: false,
            },
            DeviceCandidate {
                is_builtin: true,
                is_speaker: true,
                is_microphone: false,
            },
            DeviceCandidate {
                is_builtin: false,
                is_speaker: true,
                is_microphone: false,
            },
        ];
        assert_eq!(pick_fallback_default_index(false, &outputs), Some(1));

        let inputs = [
            DeviceCandidate {
                is_builtin: false,
                is_speaker: false,
                is_microphone: true,
            },
            DeviceCandidate {
                is_builtin: true,
                is_speaker: false,
                is_microphone: true,
            },
        ];
        assert_eq!(pick_fallback_default_index(true, &inputs), Some(1));
    }

    #[test]
    fn stable_device_memory_key_handles_desktop_virtual_and_android_renumbering() {
        assert_eq!(
            stable_device_memory_key(
                "coreaudio:BuiltInMicrophoneDevice",
                "MacBook Pro Microphone",
                Some("microphone"),
                Some("builtin"),
                None,
            ),
            "coreaudio:BuiltInMicrophoneDevice"
        );
        assert_eq!(
            stable_device_memory_key("", "", None, None, None),
            DEFAULT_DEVICE_MEMORY_KEY
        );
        assert_eq!(
            stable_device_memory_key("aaudio:-1", "Default", None, None, None),
            DEFAULT_DEVICE_MEMORY_KEY
        );

        // Android 蓝牙耳麦重连后 AAudio 数字编号从 14 变为 27，稳定键必须完全一致。
        let first = stable_device_memory_key(
            "aaudio:14",
            "AirPods Pro",
            Some("headset"),
            Some("bluetooth"),
            Some("AA:BB:CC:DD:EE:FF"),
        );
        let reconnected = stable_device_memory_key(
            "aaudio:27",
            "AirPods Pro",
            Some("headset"),
            Some("bluetooth"),
            Some("AA:BB:CC:DD:EE:FF"),
        );
        assert_eq!(
            first,
            "android:bluetooth:headset:AA:BB:CC:DD:EE:FF:AirPods Pro"
        );
        assert_eq!(first, reconnected);

        // 描述缺失导致回退名称等于原始 `aaudio:<id>` 时，不得将易变编号拼入稳定键。
        assert_eq!(
            stable_device_memory_key(
                "aaudio:9",
                "aaudio:9",
                Some("microphone"),
                Some("usb"),
                None
            ),
            "android:usb:microphone"
        );
    }

    #[test]
    fn android_input_filter_keeps_single_primary_mic_and_drops_virtual_and_internal_unknown() {
        let candidates = [
            // (1) Built-in mic (back/secondary) listed first
            AndroidDeviceCandidate {
                kind: DeviceKind::Microphone,
                interface: DeviceInterfaceKind::BuiltIn,
                is_default: false,
                is_virtual_default: false,
                address: Some("back"),
            },
            // (2) Internal system source (Telephony / EchoReference -> Unknown + Unknown)
            AndroidDeviceCandidate {
                kind: DeviceKind::Unknown,
                interface: DeviceInterfaceKind::Unknown,
                is_default: false,
                is_virtual_default: false,
                address: None,
            },
            // (3) Built-in primary mic (bottom)
            AndroidDeviceCandidate {
                kind: DeviceKind::Microphone,
                interface: DeviceInterfaceKind::BuiltIn,
                is_default: false,
                is_virtual_default: false,
                address: Some("bottom"),
            },
            // (4) RemoteSubmix (Virtual)
            AndroidDeviceCandidate {
                kind: DeviceKind::Virtual,
                interface: DeviceInterfaceKind::Virtual,
                is_default: false,
                is_virtual_default: false,
                address: None,
            },
        ];

        assert_eq!(select_android_device_indices(true, &candidates), vec![2]);
    }

    #[test]
    fn android_input_filter_retains_external_usb_headset_and_bluetooth_mics() {
        let candidates = [
            AndroidDeviceCandidate {
                kind: DeviceKind::Virtual,
                interface: DeviceInterfaceKind::Virtual,
                is_default: false,
                is_virtual_default: true,
                address: None,
            },
            AndroidDeviceCandidate {
                kind: DeviceKind::Microphone,
                interface: DeviceInterfaceKind::BuiltIn,
                is_default: false,
                is_virtual_default: false,
                address: None,
            },
            AndroidDeviceCandidate {
                kind: DeviceKind::Microphone,
                interface: DeviceInterfaceKind::BuiltIn,
                is_default: false,
                is_virtual_default: false,
                address: Some("top"),
            },
            // cpal maps Android UsbDevice to DeviceType::Unknown + InterfaceType::Usb
            AndroidDeviceCandidate {
                kind: DeviceKind::Unknown,
                interface: DeviceInterfaceKind::Other,
                is_default: false,
                is_virtual_default: false,
                address: None,
            },
            AndroidDeviceCandidate {
                kind: DeviceKind::Other, // Headset
                interface: DeviceInterfaceKind::Other,
                is_default: false,
                is_virtual_default: false,
                address: None,
            },
            AndroidDeviceCandidate {
                kind: DeviceKind::Tuner,
                interface: DeviceInterfaceKind::Unknown,
                is_default: false,
                is_virtual_default: false,
                address: None,
            },
        ];

        assert_eq!(
            select_android_device_indices(true, &candidates),
            vec![1, 3, 4]
        );
    }

    #[test]
    fn android_output_filter_retains_earpiece_single_speaker_and_external_outputs() {
        let candidates = [
            AndroidDeviceCandidate {
                kind: DeviceKind::Earpiece,
                interface: DeviceInterfaceKind::BuiltIn,
                is_default: false,
                is_virtual_default: false,
                address: None,
            },
            AndroidDeviceCandidate {
                kind: DeviceKind::Speaker,
                interface: DeviceInterfaceKind::BuiltIn,
                is_default: false,
                is_virtual_default: false,
                address: None,
            },
            // Duplicate BuiltinSpeakerSafe
            AndroidDeviceCandidate {
                kind: DeviceKind::Speaker,
                interface: DeviceInterfaceKind::BuiltIn,
                is_default: false,
                is_virtual_default: false,
                address: Some("safe"),
            },
            // Telephony output
            AndroidDeviceCandidate {
                kind: DeviceKind::Unknown,
                interface: DeviceInterfaceKind::Unknown,
                is_default: false,
                is_virtual_default: false,
                address: None,
            },
            // RemoteSubmix output
            AndroidDeviceCandidate {
                kind: DeviceKind::Virtual,
                interface: DeviceInterfaceKind::Virtual,
                is_default: false,
                is_virtual_default: false,
                address: None,
            },
            // Bluetooth A2DP (cpal maps to DeviceType::Unknown + InterfaceType::Bluetooth)
            AndroidDeviceCandidate {
                kind: DeviceKind::Unknown,
                interface: DeviceInterfaceKind::Other,
                is_default: false,
                is_virtual_default: false,
                address: Some("AA:BB:CC:DD:EE:FF"),
            },
        ];

        assert_eq!(
            select_android_device_indices(false, &candidates),
            vec![0, 1, 5]
        );
    }

    #[test]
    fn rebuild_tracker_backs_off_on_rapid_disconnects_and_resets_after_stability_window() {
        let mut recovery = RecoveryState::default();
        let mut tracker = RebuildTracker::default();
        let mut now = Instant::now();

        for (idx, expected_delay) in RECOVERY_BACKOFF.iter().enumerate() {
            tracker.on_opened(now);
            recovery.on_open_succeeded();
            now += Duration::from_millis(50);
            assert_eq!(
                tracker.on_disconnect(now, &mut recovery),
                RebuildDecision::Deferred(RecoveryFailure::Scheduled {
                    next_at: now + *expected_delay,
                    attempt: (idx + 1) as u32,
                })
            );
            assert_eq!(recovery.next_deadline(), Some(now + *expected_delay));
            now += *expected_delay;
        }

        // Fifth rapid flap exhausts backoff and marks recovery Failed.
        tracker.on_opened(now);
        recovery.on_open_succeeded();
        now += Duration::from_millis(50);
        assert_eq!(
            tracker.on_disconnect(now, &mut recovery),
            RebuildDecision::Deferred(RecoveryFailure::Exhausted)
        );
        assert_eq!(recovery, RecoveryState::Failed);

        // Once a stream stays open past STREAM_STABILITY_WINDOW, disconnect resets and reopens immediately.
        tracker.on_opened(now);
        recovery.on_open_succeeded();
        now += STREAM_STABILITY_WINDOW;
        assert_eq!(
            tracker.on_disconnect(now, &mut recovery),
            RebuildDecision::Immediate
        );
        assert_eq!(recovery, RecoveryState::Idle);
    }
}
