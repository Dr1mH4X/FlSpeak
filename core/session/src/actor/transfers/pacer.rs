//! 统一的后台媒体自适应节流器、优先级定义与共用 `524` 洪泛熔断判定。

use std::time::Duration;

use tokio::time::Instant;

/// 稳态下相邻后台媒体协商的最小基础间隔。
pub(crate) const MEDIA_PACER_BASE_INTERVAL: Duration = Duration::from_millis(500);
/// 连续触发 `524` 后 AIMD 放宽的间隔上限。
pub(crate) const MEDIA_PACER_MAX_INTERVAL: Duration = Duration::from_millis(2_000);
/// 建连快照与语音状态初始化完成后，首批后台媒体拉取的静默缓冲期。
pub(crate) const MEDIA_PACER_CONNECT_SETTLE: Duration = Duration::from_millis(500);
/// 收到非媒体交互命令时，为控制面让路的延迟窗口。
pub(crate) const MEDIA_PACER_INTERACTIVE_YIELD: Duration = Duration::from_millis(600);
/// 首次命中服务端 `524` 洪泛保护时的基础熔断暂停时长。
pub(crate) const MEDIA_PACER_FLOOD_BASE_PAUSE: Duration = Duration::from_secs(2);
/// 连续命中服务端 `524` 时熔断暂停上限。
pub(crate) const MEDIA_PACER_FLOOD_MAX_PAUSE: Duration = Duration::from_secs(30);
/// 连续成功若干次协商后，AIMD 下调一步发送间隔。
pub(crate) const MEDIA_PACER_AIMD_RECOVERY_SUCCESSES: u32 = 3;
/// AIMD 单次恢复步长。
pub(crate) const MEDIA_PACER_AIMD_STEP_DOWN: Duration = Duration::from_millis(50);

/// 服务端文件区图片队列优先级（数值越大越优先，同级保持 FIFO）。
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Default)]
pub(crate) enum ImagePriority {
    /// 成员头像（可延迟）。
    Low = 0,
    /// 频道图标（默认）。
    #[default]
    Normal = 1,
    /// 服务器图标（最先展示）。
    High = 2,
}

/// 判定协议错误是否属于 TeamSpeak 洪泛保护（错误码 `524` / `ClientIsFlooding`）。
pub(in crate::actor) fn is_ts_flood_error(err: &tsclient_rs::Error) -> bool {
    matches!(err, tsclient_rs::Error::ServerError { id, .. } if id == "524")
        || err.is_server_error_code(tsclient_rs::ErrorCode::ClientIsFlooding)
}

/// 跨图标、头像与频道图片共享的纯状态机节流器与 `524` 熔断器（无后台线程或空闲定时器）。
#[derive(Debug, Clone)]
pub(in crate::actor) struct MediaPacer {
    next_allowed_at: Option<Instant>,
    flood_pause_until: Option<Instant>,
    current_interval: Duration,
    flood_streak: u32,
    success_streak: u32,
}

impl Default for MediaPacer {
    fn default() -> Self {
        Self::new()
    }
}

impl MediaPacer {
    pub(in crate::actor) fn new() -> Self {
        Self {
            next_allowed_at: None,
            flood_pause_until: None,
            current_interval: MEDIA_PACER_BASE_INTERVAL,
            flood_streak: 0,
            success_streak: 0,
        }
    }

    pub(in crate::actor) fn reset(&mut self) {
        self.next_allowed_at = None;
        self.flood_pause_until = None;
        self.current_interval = MEDIA_PACER_BASE_INTERVAL;
        self.flood_streak = 0;
        self.success_streak = 0;
    }

    pub(in crate::actor) fn on_connected(&mut self, now: Instant) {
        self.next_allowed_at = Some(now + MEDIA_PACER_CONNECT_SETTLE);
    }

    /// 交互命令到达时顺延下一次媒体派发，不清除既有 `524` 熔断与 AIMD 间隔。
    pub(in crate::actor) fn defer_for_interactive(&mut self, now: Instant) {
        let candidate = now + MEDIA_PACER_INTERACTIVE_YIELD;
        self.next_allowed_at = Some(match self.next_allowed_at {
            Some(existing) => existing.max(candidate),
            None => candidate,
        });
    }

    pub(in crate::actor) fn next_ready_at(&self, now: Instant) -> Option<Instant> {
        let deadline = match (self.next_allowed_at, self.flood_pause_until) {
            (Some(a), Some(b)) => a.max(b),
            (Some(a), None) => a,
            (None, Some(b)) => b,
            (None, None) => return None,
        };
        (deadline > now).then_some(deadline)
    }

    pub(in crate::actor) fn can_dispatch(&self, now: Instant) -> bool {
        self.next_ready_at(now).is_none()
    }

    pub(in crate::actor) fn record_dispatch(&mut self, now: Instant) {
        self.next_allowed_at = Some(now + self.current_interval);
    }

    pub(in crate::actor) fn on_success(&mut self) {
        self.flood_streak = 0;
        self.success_streak = self.success_streak.saturating_add(1);
        if self.success_streak >= MEDIA_PACER_AIMD_RECOVERY_SUCCESSES {
            self.success_streak = 0;
            self.current_interval = self
                .current_interval
                .saturating_sub(MEDIA_PACER_AIMD_STEP_DOWN)
                .max(MEDIA_PACER_BASE_INTERVAL);
        }
    }

    pub(in crate::actor) fn on_flood_524(&mut self, now: Instant) -> Duration {
        self.success_streak = 0;
        self.flood_streak = self.flood_streak.saturating_add(1);
        let shift = self.flood_streak.saturating_sub(1).min(4);
        let pause = MEDIA_PACER_FLOOD_BASE_PAUSE
            .saturating_mul(1u32 << shift)
            .min(MEDIA_PACER_FLOOD_MAX_PAUSE);
        let candidate = now + pause;
        self.flood_pause_until = Some(match self.flood_pause_until {
            Some(existing) => existing.max(candidate),
            None => candidate,
        });
        self.current_interval = self
            .current_interval
            .saturating_mul(2)
            .min(MEDIA_PACER_MAX_INTERVAL);
        tracing::warn!(
            target: "session",
            flood_streak = self.flood_streak,
            pause_ms = pause.as_millis() as u64,
            next_interval_ms = self.current_interval.as_millis() as u64,
            "server flood control hit; pausing background media downloads"
        );
        pause
    }

    pub(in crate::actor) fn remaining_pause(&self, now: Instant) -> Duration {
        self.flood_pause_until
            .and_then(|until| until.checked_duration_since(now))
            .unwrap_or(Duration::ZERO)
    }

    #[cfg(test)]
    pub(crate) fn current_interval(&self) -> Duration {
        self.current_interval
    }
}
