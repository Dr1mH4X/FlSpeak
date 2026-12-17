//! 发送节拍器：空闲复位、稳态按帧步进、落后超限时重定位。

use std::time::{Duration, Instant};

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

impl Default for VoicePacer {
    fn default() -> Self {
        Self::new(Duration::from_millis(crate::format::FRAME_MS))
    }
}
