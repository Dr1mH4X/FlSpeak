//! 协议事件按顺序广播，电平只保留最新值，在每个订阅者出口合并。

use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};

use audio::level::LevelReading;
use tokio::sync::{broadcast, watch};

use crate::{SessionEvent, SessionState};

/// 未连接服务器时测试麦克风的电平代次；连接代次从 0 递增，不会与它相撞。
pub(crate) const MIC_TEST_LEVEL_EPOCH: u64 = u64::MAX;

#[derive(Clone)]
pub(crate) struct LevelPublisher {
    sender: watch::Sender<LevelReading>,
    active: Arc<AtomicBool>,
}

pub(crate) fn level_channel() -> (
    LevelPublisher,
    watch::Receiver<LevelReading>,
    Arc<AtomicBool>,
) {
    let (sender, receiver) = watch::channel(LevelReading::default());
    let active = Arc::new(AtomicBool::new(true));
    (
        LevelPublisher {
            sender,
            active: Arc::clone(&active),
        },
        receiver,
        active,
    )
}

impl LevelPublisher {
    pub fn set_active(&self, active: bool) {
        self.active.store(active, Ordering::Release);
    }

    #[cfg(test)]
    pub fn is_active(&self) -> bool {
        self.active.load(Ordering::Acquire)
    }

    pub fn set_epoch(&self, epoch: Option<u64>) {
        let epoch = epoch.unwrap_or(0);
        self.sender.send_if_modified(|latest| {
            if latest.connection_epoch == epoch {
                return false;
            }
            *latest = LevelReading {
                connection_epoch: epoch,
                ..Default::default()
            };
            true
        });
    }

    pub fn publish(&self, reading: LevelReading) {
        if !self.active.load(Ordering::Acquire) {
            return;
        }
        self.sender.send_if_modified(|latest| {
            if reading.connection_epoch == 0 || latest.connection_epoch != reading.connection_epoch
            {
                return false;
            }
            *latest = reading;
            true
        });
    }
}

/// 连接与消息优先，电平按订阅时的当前连接及随后交付的状态校验代次；
/// 未连接时只有测试麦克风期间放行测试代次的电平；低占用休眠期间抑制电平唤醒。
pub struct SessionSubscription {
    events: broadcast::Receiver<SessionEvent>,
    levels: watch::Receiver<LevelReading>,
    levels_active: Arc<AtomicBool>,
    connected_epoch: Option<u64>,
    testing_mic: bool,
}

impl SessionSubscription {
    pub(crate) fn new(
        events: broadcast::Receiver<SessionEvent>,
        levels: watch::Receiver<LevelReading>,
        levels_active: Arc<AtomicBool>,
    ) -> Self {
        let epoch = levels.borrow().connection_epoch;
        let testing_mic = epoch == MIC_TEST_LEVEL_EPOCH;
        Self {
            events,
            levels,
            levels_active,
            connected_epoch: (epoch != 0 && !testing_mic).then_some(epoch),
            testing_mic,
        }
    }

    fn accepts(&self, epoch: u64) -> bool {
        if !self.levels_active.load(Ordering::Acquire) {
            return false;
        }
        match self.connected_epoch {
            Some(connected) => connected == epoch,
            None => self.testing_mic && epoch == MIC_TEST_LEVEL_EPOCH,
        }
    }

    pub async fn recv(&mut self) -> Result<SessionEvent, broadcast::error::RecvError> {
        loop {
            tokio::select! {
                biased;
                event = self.events.recv() => {
                    let event = event?;
                    match &event {
                        SessionEvent::State {
                            state,
                            connection_epoch,
                            ..
                        } => {
                            self.connected_epoch = matches!(state, SessionState::Connected { .. })
                                .then_some(*connection_epoch);
                        }
                        SessionEvent::Voice(voice) => self.testing_mic = voice.testing_mic,
                        _ => {}
                    }
                    return Ok(event);
                }
                changed = self.levels.changed() => {
                    // 发送者由 actor 与音频线程持有；二者退出后订阅随之结束。
                    changed.map_err(|_| broadcast::error::RecvError::Closed)?;
                    let reading = *self.levels.borrow_and_update();
                    if self.accepts(reading.connection_epoch) {
                        return Ok(SessionEvent::Levels { mic: reading.mic, received: reading.received });
                    }
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn meter_pressure_cannot_evict_ordered_session_events() {
        let (events, receiver) = broadcast::channel(4);
        let (publisher, levels, active) = level_channel();
        let mut subscription = SessionSubscription::new(receiver, levels, active);
        publisher.set_epoch(Some(1));
        events
            .send(SessionEvent::State {
                state: SessionState::Connected {
                    client_id: 1,
                    channel_id: 5,
                    screen_share_supported: false,
                },
                connection_epoch: 1,
                connected_identity_id: None,
            })
            .unwrap();
        for index in 0..10_000 {
            publisher.publish(LevelReading {
                connection_epoch: 1,
                mic: index as f32 / 10_000.0,
                received: 0.0,
            });
        }
        events
            .send(SessionEvent::TextMessage(crate::TextMessageView {
                seq: 0,
                history_cursor: 0,
                from: "Peer".into(),
                from_uid: "peer".into(),
                from_id: 2,
                message: "still delivered".into(),
                target_mode: 2,
                target_id: 5,
                peer_uid: String::new(),
                from_self: false,
                at: 1,
            }))
            .unwrap();
        assert!(matches!(
            subscription.recv().await.unwrap(),
            SessionEvent::State { .. }
        ));
        assert!(matches!(
            subscription.recv().await.unwrap(),
            SessionEvent::TextMessage(_)
        ));
        assert!(
            matches!(subscription.recv().await.unwrap(), SessionEvent::Levels { mic, .. } if mic > 0.99)
        );
    }

    #[tokio::test]
    async fn old_samples_cannot_cross_a_reconnect_or_overwrite_the_new_scope() {
        let (events, receiver) = broadcast::channel(4);
        let (publisher, levels, active) = level_channel();
        publisher.set_epoch(Some(1));
        publisher.publish(LevelReading {
            connection_epoch: 1,
            mic: 0.9,
            received: 0.9,
        });
        let mut subscription = SessionSubscription::new(receiver, levels, active);
        publisher.set_epoch(None);
        events
            .send(SessionEvent::State {
                state: SessionState::Disconnected,
                connection_epoch: 2,
                connected_identity_id: None,
            })
            .unwrap();
        publisher.set_epoch(Some(3));
        events
            .send(SessionEvent::State {
                state: SessionState::Connected {
                    client_id: 2,
                    channel_id: 9,
                    screen_share_supported: false,
                },
                connection_epoch: 3,
                connected_identity_id: None,
            })
            .unwrap();
        publisher.publish(LevelReading {
            connection_epoch: 1,
            mic: 0.9,
            received: 0.9,
        });
        assert!(matches!(
            subscription.recv().await.unwrap(),
            SessionEvent::State {
                state: SessionState::Disconnected,
                ..
            }
        ));
        assert!(matches!(
            subscription.recv().await.unwrap(),
            SessionEvent::State {
                state: SessionState::Connected { .. },
                ..
            }
        ));
        assert!(matches!(
            subscription.recv().await.unwrap(),
            SessionEvent::Levels {
                mic: 0.0,
                received: 0.0
            }
        ));
        publisher.publish(LevelReading {
            connection_epoch: 3,
            mic: 0.2,
            received: 0.3,
        });
        assert!(matches!(
            subscription.recv().await.unwrap(),
            SessionEvent::Levels {
                mic: 0.2,
                received: 0.3
            }
        ));
    }

    #[tokio::test]
    async fn actor_shutdown_closes_subscriptions_even_with_a_broadcast_sender_retained() {
        let (_events, receiver) = broadcast::channel(4);
        let (publisher, levels, active) = level_channel();
        let mut subscription = SessionSubscription::new(receiver, levels, active);
        drop(publisher);
        assert!(matches!(
            subscription.recv().await,
            Err(broadcast::error::RecvError::Closed)
        ));
    }

    #[tokio::test]
    async fn inactive_level_publisher_suppresses_levels_until_resumed() {
        let (events, receiver) = broadcast::channel(4);
        let (publisher, levels, active) = level_channel();
        let mut subscription = SessionSubscription::new(receiver, levels, active);
        publisher.set_epoch(Some(1));
        events
            .send(SessionEvent::State {
                state: SessionState::Connected {
                    client_id: 1,
                    channel_id: 5,
                    screen_share_supported: false,
                },
                connection_epoch: 1,
                connected_identity_id: None,
            })
            .unwrap();
        assert!(matches!(
            subscription.recv().await.unwrap(),
            SessionEvent::State { .. }
        ));

        publisher.set_active(false);
        assert!(!publisher.is_active());
        publisher.publish(LevelReading {
            connection_epoch: 1,
            mic: 0.75,
            received: 0.4,
        });
        publisher.set_epoch(Some(2));
        events
            .send(SessionEvent::State {
                state: SessionState::Connected {
                    client_id: 1,
                    channel_id: 5,
                    screen_share_supported: false,
                },
                connection_epoch: 2,
                connected_identity_id: None,
            })
            .unwrap();
        assert!(matches!(
            subscription.recv().await.unwrap(),
            SessionEvent::State {
                connection_epoch: 2,
                ..
            }
        ));
        publisher.publish(LevelReading {
            connection_epoch: 2,
            mic: 0.8,
            received: 0.5,
        });
        events
            .send(SessionEvent::SelfSpeaking { speaking: false })
            .unwrap();
        assert!(matches!(
            subscription.recv().await.unwrap(),
            SessionEvent::SelfSpeaking { speaking: false }
        ));

        publisher.set_active(true);
        publisher.publish(LevelReading {
            connection_epoch: 2,
            mic: 0.3,
            received: 0.6,
        });
        assert!(matches!(
            subscription.recv().await.unwrap(),
            SessionEvent::Levels { mic, received }
                if (mic - 0.3).abs() < 1e-6 && (received - 0.6).abs() < 1e-6
        ));
    }
}
