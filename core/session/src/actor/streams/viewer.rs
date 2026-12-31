//! 观看端流协调：加入/离开流、SDP Answer/ICE 交换与观看事件处理。

use std::cell::RefCell;
use std::rc::Rc;

use audio::cues::SoundCueKind;
use tokio::sync::watch;
use tsclient_rs::AbortSignal;
use tsclient_rs::stream::{PeerEvent, StreamError, StreamTransport, WatchOptions};

use super::super::*;
use super::backend::PumpGuard;
use super::*;
use crate::streams::{StreamEndReason, ice_candidate, peer_close_reason, watch_error_reason};

impl Actor {
    pub(in crate::actor) fn join_stream(
        &mut self,
        stream_id: String,
        source_clid: i32,
    ) -> Result<(), SessionError> {
        let result = self.join_stream_inner(stream_id.clone(), source_clid);
        if let Err(err) = &result {
            tracing::warn!(
                target: "session",
                op = "join_stream",
                stream_id = %stream_id,
                source_clid,
                code = stream_error_code(err),
                error = %err,
                "failed to start watching screen share"
            );
        }
        result
    }

    fn join_stream_inner(
        &mut self,
        stream_id: String,
        source_clid: i32,
    ) -> Result<(), SessionError> {
        self.connected()?;
        let source_channel = self.client_channel(source_clid);
        let session = self
            .streams
            .session
            .as_ref()
            .ok_or(SessionError::NotConnected)?;
        if !session.streams.supported() {
            return Err(SessionError::ScreenShareUnsupported);
        }
        let Some(info) = session.get_info(&stream_id) else {
            return Err(SessionError::Stream(
                "this screen share is not in the current channel".into(),
            ));
        };
        if info.client_id != source_clid {
            return Err(SessionError::Stream(
                "publisher does not match this screen share".into(),
            ));
        }
        if self.self_channel_id == 0 || source_channel != Some(self.self_channel_id) {
            return Err(SessionError::Stream(
                "this screen share is not in the current channel".into(),
            ));
        }
        if let Some(StreamTransport::Unknown(mode)) = info.transport {
            return Err(SessionError::Stream(format!(
                "unsupported screen share transport mode: mode={mode}"
            )));
        }
        if let Some(existing) = &session.watch
            && existing.stream_id == stream_id
            && existing.source_clid == source_clid
        {
            return Ok(());
        }

        self.streams
            .end_active_watch_best_effort(StreamEndReason::Left, &self.events);

        let watch_id = self.streams.next_watch_id();
        let abort = AbortSignal::new();
        let task_abort = abort.clone();
        let signals = self.signals.clone();
        let epoch = self.connection_epoch;
        let stream_epoch = self.streams.stream_epoch();
        let target_stream_id = stream_id.clone();
        let (done_tx, done_rx) = watch::channel(false);
        let settled_view: Rc<RefCell<Option<StreamViewHandle>>> = Rc::new(RefCell::new(None));
        let task_settled = Rc::clone(&settled_view);
        let events_for_leave = self.events.clone();

        let Some(session) = self.streams.session.as_mut() else {
            return Err(SessionError::NotConnected);
        };
        let streams = Arc::clone(&session.streams);
        let prev_cleanup = session.pending_watch_cleanups.remove(&stream_id);

        tokio::task::spawn_local(async move {
            if let Some(mut prev_done) = prev_cleanup {
                let _ = prev_done.wait_for(|&finished| finished).await;
            }
            if task_abort.is_aborted() {
                let _ = done_tx.send(true);
                let _ = signals.send(SessionSignal::WatchResolved {
                    epoch,
                    stream_epoch,
                    watch_id,
                    stream_id: target_stream_id,
                    outcome: Err(StreamError::Aborted(None)),
                });
                return;
            }
            let outcome = streams
                .watch(
                    target_stream_id.clone(),
                    WatchOptions {
                        message: String::new(),
                        timeout_ms: None,
                        abort: Some(task_abort.clone()),
                    },
                )
                .await;
            if task_abort.is_aborted() {
                if let Ok(view) = outcome {
                    let mut closed_rx = spawn_best_effort_leave_notifying(view, events_for_leave);
                    let _ = closed_rx.wait_for(|&closed| closed).await;
                }
                let _ = done_tx.send(true);
                let _ = signals.send(SessionSignal::WatchResolved {
                    epoch,
                    stream_epoch,
                    watch_id,
                    stream_id: target_stream_id,
                    outcome: Err(StreamError::Aborted(None)),
                });
                return;
            }
            if let Ok(ref view) = outcome {
                *task_settled.borrow_mut() = Some(view.clone());
            }
            let _ = done_tx.send(true);
            let _ = signals.send(SessionSignal::WatchResolved {
                epoch,
                stream_epoch,
                watch_id,
                stream_id: target_stream_id,
                outcome,
            });
        });

        tracing::info!(
            target: "session",
            stream_id = %stream_id,
            source_clid,
            "started watching screen share"
        );
        session.watch = Some(ActiveWatch {
            id: watch_id,
            stream_id,
            source_clid,
            phase: WatchPhase::Joining {
                abort,
                done: done_rx,
                settled_view,
            },
        });
        self.sync_streams_view();
        Ok(())
    }

    /// 先清理本地观看状态再在后台任务通知服务端退出，命令失败也不会残留悬空观看或阻塞 Actor。
    pub(in crate::actor) fn leave_stream(
        &mut self,
        stream_id: String,
        reply: oneshot::Sender<Result<(), SessionError>>,
    ) {
        let stream_epoch = self.streams.stream_epoch();
        let Some(session) = self.streams.session.as_mut() else {
            reply_stream_err(
                "leave_stream",
                &stream_id,
                reply,
                SessionError::Stream("not watching this screen share".into()),
            );
            return;
        };
        let Some(watch) = session.watch.take_if(|watch| watch.stream_id == stream_id) else {
            reply_stream_err(
                "leave_stream",
                &stream_id,
                reply,
                SessionError::Stream("not watching this screen share".into()),
            );
            return;
        };
        tracing::info!(
            target: "session",
            stream_id = %watch.stream_id,
            source_clid = watch.source_clid,
            cause = "user",
            "left screen share"
        );
        let signals = self.signals.clone();
        let epoch = self.connection_epoch;
        match watch.phase {
            WatchPhase::Joining {
                abort,
                done,
                settled_view,
            } => {
                abort.abort();
                if let Some(view) = settled_view.borrow_mut().take() {
                    let (closed_tx, closed_rx) = watch::channel(false);
                    let watch_stream_id = watch.stream_id.clone();
                    session.record_watch_cleanup(&watch.stream_id, closed_rx);
                    self.sync_streams_view();
                    self.emit(SessionEvent::StreamEnded {
                        stream_id: watch.stream_id,
                        reason: StreamEndReason::Left,
                    });
                    self.play_cue(SoundCueKind::StreamStop, false, false);
                    tokio::task::spawn_local(async move {
                        let mut fut = std::pin::pin!(view.leave());
                        let first_res = std::future::poll_fn(|cx| match fut.as_mut().poll(cx) {
                            std::task::Poll::Ready(res) => std::task::Poll::Ready(Some(res)),
                            std::task::Poll::Pending => std::task::Poll::Ready(None),
                        })
                        .await;
                        let _ = closed_tx.send(true);
                        let outcome = match first_res {
                            Some(res) => res,
                            None => fut.await,
                        };
                        let _ = signals.send(SessionSignal::StreamCommandFinished(
                            StreamCommandFinish {
                                op: "leave_stream",
                                stream_id: watch_stream_id,
                                epoch,
                                stream_epoch,
                                require_matching_epoch: false,
                                outcome,
                                reply,
                            },
                        ));
                    });
                    return;
                }
                let mut wait_done = done.clone();
                let watch_stream_id = watch.stream_id.clone();
                session.record_watch_cleanup(&watch.stream_id, done);
                self.sync_streams_view();
                self.emit(SessionEvent::StreamEnded {
                    stream_id: watch.stream_id,
                    reason: StreamEndReason::Left,
                });
                self.play_cue(SoundCueKind::StreamStop, false, false);
                tokio::task::spawn_local(async move {
                    let _ = wait_done.wait_for(|&finished| finished).await;
                    let _ =
                        signals.send(SessionSignal::StreamCommandFinished(StreamCommandFinish {
                            op: "leave_stream",
                            stream_id: watch_stream_id,
                            epoch,
                            stream_epoch,
                            require_matching_epoch: false,
                            outcome: Ok(()),
                            reply,
                        }));
                });
            }
            WatchPhase::Active { view, _task } => {
                drop(_task);
                let (closed_tx, closed_rx) = watch::channel(false);
                let watch_stream_id = watch.stream_id.clone();
                session.record_watch_cleanup(&watch.stream_id, closed_rx);
                self.sync_streams_view();
                self.emit(SessionEvent::StreamEnded {
                    stream_id: watch.stream_id,
                    reason: StreamEndReason::Left,
                });
                self.play_cue(SoundCueKind::StreamStop, false, false);
                tokio::task::spawn_local(async move {
                    let mut fut = std::pin::pin!(view.leave());
                    let first_res = std::future::poll_fn(|cx| match fut.as_mut().poll(cx) {
                        std::task::Poll::Ready(res) => std::task::Poll::Ready(Some(res)),
                        std::task::Poll::Pending => std::task::Poll::Ready(None),
                    })
                    .await;
                    let _ = closed_tx.send(true);
                    let outcome = match first_res {
                        Some(res) => res,
                        None => fut.await,
                    };
                    let _ =
                        signals.send(SessionSignal::StreamCommandFinished(StreamCommandFinish {
                            op: "leave_stream",
                            stream_id: watch_stream_id,
                            epoch,
                            stream_epoch,
                            require_matching_epoch: false,
                            outcome,
                            reply,
                        }));
                });
            }
        }
    }

    fn watched_active_view(
        &self,
        stream_id: &str,
        target_clid: i32,
    ) -> Result<StreamViewHandle, SessionError> {
        let watch = self
            .streams
            .session
            .as_ref()
            .and_then(|session| session.watch.as_ref())
            .filter(|watch| watch.stream_id == stream_id)
            .ok_or_else(|| SessionError::Stream("not watching this screen share".into()))?;
        if watch.source_clid != target_clid {
            return Err(SessionError::Stream(
                "signaling target is not the publisher of this share".into(),
            ));
        }
        match &watch.phase {
            WatchPhase::Active { view, .. } => Ok(view.clone()),
            WatchPhase::Joining { .. } => Err(SessionError::Stream(
                "the viewer session has not received the publisher's answer".into(),
            )),
        }
    }

    pub(in crate::actor) fn send_stream_answer(
        &self,
        stream_id: String,
        target_clid: i32,
        sdp: String,
        reply: oneshot::Sender<Result<(), SessionError>>,
    ) {
        if let Err(err) = self.connected() {
            self.emit(SessionEvent::Log {
                level: "warn".into(),
                message: format!(
                    "failed to send Answer: stream_id={stream_id}, target_clid={target_clid}, error={err}"
                ),
            });
            let _ = reply.send(Err(err));
            return;
        }
        let view = match self.watched_active_view(&stream_id, target_clid) {
            Ok(view) => view,
            Err(err) => {
                self.emit(SessionEvent::Log {
                    level: "warn".into(),
                    message: format!(
                        "failed to send Answer: stream_id={stream_id}, target_clid={target_clid}, error={err}"
                    ),
                });
                let _ = reply.send(Err(err));
                return;
            }
        };
        let signals = self.signals.clone();
        let events = self.events.clone();
        let epoch = self.connection_epoch;
        let stream_epoch = self.streams.stream_epoch();
        tokio::task::spawn_local(async move {
            let outcome = view.answer(&sdp).await;
            if outcome.is_ok() {
                tracing::info!(
                    target: "session",
                    stream_id = %stream_id,
                    target_clid,
                    sdp_len = sdp.len(),
                    "screen share answer sent"
                );
            }
            if let Err(ref err) = outcome {
                emit(
                    &events,
                    SessionEvent::Log {
                        level: "warn".into(),
                        message: format!(
                            "failed to send Answer: stream_id={stream_id}, target_clid={target_clid}, error={err}"
                        ),
                    },
                );
            }
            let _ = signals.send(SessionSignal::StreamCommandFinished(StreamCommandFinish {
                op: "send_stream_answer",
                stream_id,
                epoch,
                stream_epoch,
                require_matching_epoch: true,
                outcome,
                reply,
            }));
        });
    }

    pub(in crate::actor) fn send_stream_ice_candidate(
        &self,
        stream_id: String,
        target_clid: i32,
        sdp: String,
        mid: Option<String>,
        m_line: Option<i32>,
        reply: oneshot::Sender<Result<(), SessionError>>,
    ) {
        if let Err(err) = self.connected() {
            self.emit(SessionEvent::Log {
                level: "warn".into(),
                message: format!(
                    "failed to send iceCandidate: stream_id={stream_id}, target_clid={target_clid}, error={err}"
                ),
            });
            let _ = reply.send(Err(err));
            return;
        }
        let view = match self.watched_active_view(&stream_id, target_clid) {
            Ok(view) => view,
            Err(err) => {
                self.emit(SessionEvent::Log {
                    level: "warn".into(),
                    message: format!(
                        "failed to send iceCandidate: stream_id={stream_id}, target_clid={target_clid}, error={err}"
                    ),
                });
                let _ = reply.send(Err(err));
                return;
            }
        };
        let cand = match ice_candidate(sdp, mid, m_line) {
            Ok(cand) => cand,
            Err(err) => {
                self.emit(SessionEvent::Log {
                    level: "warn".into(),
                    message: format!(
                        "failed to send iceCandidate: stream_id={stream_id}, target_clid={target_clid}, error={err}"
                    ),
                });
                let _ = reply.send(Err(err));
                return;
            }
        };
        let signals = self.signals.clone();
        let events = self.events.clone();
        let epoch = self.connection_epoch;
        let stream_epoch = self.streams.stream_epoch();
        tokio::task::spawn_local(async move {
            let outcome = view.send_candidate(&cand).await;
            if let Err(ref err) = outcome {
                emit(
                    &events,
                    SessionEvent::Log {
                        level: "warn".into(),
                        message: format!(
                            "failed to send iceCandidate: stream_id={stream_id}, target_clid={target_clid}, error={err}"
                        ),
                    },
                );
            }
            let _ = signals.send(SessionSignal::StreamCommandFinished(StreamCommandFinish {
                op: "send_stream_ice_candidate",
                stream_id,
                epoch,
                stream_epoch,
                require_matching_epoch: true,
                outcome,
                reply,
            }));
        });
    }

    pub(in crate::actor) fn handle_watch_resolved(
        &mut self,
        watch_id: u64,
        stream_id: String,
        outcome: Result<StreamViewHandle, StreamError>,
    ) {
        let is_current = self
            .streams
            .session
            .as_ref()
            .and_then(|session| session.watch.as_ref())
            .is_some_and(|watch| watch.id == watch_id);
        if !is_current {
            if let Ok(view) = outcome
                && !view.closed()
            {
                let _ = spawn_best_effort_leave_notifying(view, self.events.clone());
            }
            return;
        }

        match outcome {
            Ok(view) => {
                let mut sub = view.subscribe();
                let signals = self.signals.clone();
                let epoch = self.connection_epoch;
                let stream_epoch = self.streams.stream_epoch();
                let view_stream_id = view.stream_id().to_string();
                let source_client_id = view.client_id();
                let sdp = view.offer().to_string();
                tracing::info!(
                    target: "session",
                    stream_id = %stream_id,
                    source_clid = source_client_id,
                    sdp_len = sdp.len(),
                    "screen share offer received"
                );
                let peer_task = tokio::task::spawn_local(async move {
                    while let Some(event) = sub.recv().await {
                        if signals
                            .send(SessionSignal::ViewerPeerEvent {
                                epoch,
                                stream_epoch,
                                watch_id,
                                stream_id: view_stream_id.clone(),
                                event,
                            })
                            .is_err()
                        {
                            break;
                        }
                    }
                });
                let mut watch_activated = false;
                if let Some(session) = self.streams.session.as_mut()
                    && let Some(watch) = session.watch.as_mut()
                    && watch.id == watch_id
                {
                    watch.phase = WatchPhase::Active {
                        view,
                        _task: PumpGuard(peer_task),
                    };
                    watch_activated = true;
                }
                if watch_activated {
                    self.play_cue(SoundCueKind::StreamJoin, false, false);
                }
                self.emit(SessionEvent::StreamOffer {
                    stream_id,
                    source_client_id,
                    sdp,
                });
            }
            Err(err) => {
                if let Some(session) = self.streams.session.as_mut() {
                    session.watch = None;
                }
                self.sync_streams_view();
                if !matches!(err, StreamError::Aborted(_)) {
                    tracing::warn!(
                        target: "session",
                        op = "join_stream",
                        stream_id = %stream_id,
                        error = %err,
                        "failed to watch screen share"
                    );
                    self.emit(SessionEvent::Log {
                        level: "warn".into(),
                        message: format!("failed to watch screen share {stream_id}: {err}"),
                    });
                }
                self.emit(SessionEvent::StreamEnded {
                    stream_id,
                    reason: watch_error_reason(&err),
                });
            }
        }
    }

    pub(in crate::actor) fn handle_viewer_peer_event(
        &mut self,
        watch_id: u64,
        stream_id: String,
        event: PeerEvent,
    ) {
        let Some(source_clid) = self
            .streams
            .session
            .as_ref()
            .and_then(|session| session.watch.as_ref())
            .filter(|watch| watch.id == watch_id)
            .map(|watch| watch.source_clid)
        else {
            return;
        };

        match event {
            PeerEvent::Offer(sdp) => {
                tracing::info!(
                    target: "session",
                    stream_id = %stream_id,
                    source_clid,
                    sdp_len = sdp.len(),
                    "screen share offer received"
                );
                self.emit(SessionEvent::StreamOffer {
                    stream_id,
                    source_client_id: source_clid,
                    sdp,
                });
            }
            PeerEvent::Candidate(cand) => {
                self.emit(SessionEvent::StreamIceCandidate {
                    stream_id,
                    source_client_id: source_clid,
                    sdp: cand.candidate,
                    mid: cand.sdp_mid,
                    m_line: cand.sdp_m_line_index.map(i32::from),
                });
            }
            PeerEvent::Closed(closed) => {
                if let Some(session) = self.streams.session.as_mut() {
                    session.watch = None;
                }
                self.sync_streams_view();
                let reason = peer_close_reason(closed.cause);
                tracing::info!(
                    target: "session",
                    stream_id = %stream_id,
                    source_clid,
                    cause = ?closed.cause,
                    reason = ?reason,
                    "screen share closed by remote"
                );
                self.emit(SessionEvent::StreamEnded { stream_id, reason });
                self.play_cue(SoundCueKind::StreamStop, false, false);
            }
            PeerEvent::Answer(_) | PeerEvent::Signal(_) => {}
        }
    }
}
